import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:webview_flutter/webview_flutter.dart';
import 'package:webview_flutter_android/webview_flutter_android.dart';
import 'package:webview_flutter_wkwebview/webview_flutter_wkwebview.dart';

import 'weloop_panel.dart';
import 'weloop_survey_script.dart';
import 'weloop_survey_sheet.dart';

/// Returns a new widget token for the signed-in user, signed by your backend
/// with the project's identify secret.
///
/// A token signs in once, so this is called again on every sign-in. Never
/// cache the result.
typedef WeloopTokenProvider = Future<String> Function();

/// Name of the JavaScript channel `host.html` posts events to.
///
/// Not `weloop`: on iOS the channel is installed as `window.<name>`, which
/// would replace the widget's own API.
@visibleForTesting
const String weloopChannelName = 'WeloopNative';

/// The Android file picker, in `WeloopPlugin.kt`.
@visibleForTesting
const MethodChannel filesChannel = MethodChannel(
  'ai.weloop.weloop_flutter/files',
);

/// How long the page has to load and the widget to report `ready`.
@visibleForTesting
const Duration loadTimeout = Duration(seconds: 30);

/// How long a load can go on before a new [Weloop.open] starts it over.
@visibleForTesting
const Duration stuckLoadDelay = Duration(seconds: 10);

/// How long the app's token provider has to answer.
@visibleForTesting
const Duration tokenTimeout = Duration(seconds: 15);

/// How long the page stays awake on iOS for the answer to a sign-in or
/// another call.
@visibleForTesting
const Duration answerTimeout = Duration(seconds: 30);

/// `NSURLErrorCancelled`.
const int _cancelledErrorCode = -999;

/// A screen of the widget that [Weloop.open] can land on.
enum WeloopScreen {
  /// The widget's home screen, with the surveys due for the user.
  home,

  /// The form to send a new piece of feedback.
  feedback,

  /// The project's news.
  announcements,

  /// The user's notifications.
  notifications,
}

/// An event from the widget.
@immutable
class WeloopEvent {
  /// Creates an event. The package creates them; use it in tests.
  const WeloopEvent(this.name, [this.payload]);

  /// `ready`, `open`, `close`, `submit`, `unread`, `identify-error` or
  /// `survey`. Later releases may add names: ignore the ones you do not
  /// handle.
  final String name;

  /// The event's JSON payload. `submit` carries `{feedbackId, kind}`,
  /// `unread` carries `{count}`, `identify-error` carries
  /// `{code, message, status}`, `survey` carries `{id, kind}`, the others
  /// carry nothing.
  ///
  /// In `identify-error`, `status` is 0 when Weloop could not be reached, and
  /// `code` and `message` are null when Weloop answered without them, as with
  /// an error page that is not JSON.
  ///
  /// In `survey`, `id` is the one [Weloop.showSurvey] takes, and `kind` is
  /// `nps`, `csat` or `custom`.
  final Object? payload;

  @override
  bool operator ==(Object other) =>
      other is WeloopEvent &&
      other.name == name &&
      jsonEncode(other.payload) == jsonEncode(payload);

  @override
  int get hashCode => Object.hash(name, jsonEncode(payload));

  @override
  String toString() => 'WeloopEvent($name, $payload)';
}

/// The Weloop widget for one project, in a WebView that stays alive while
/// your app runs.
///
/// Create one after your user signs in, keep it for the session, and call
/// [dispose] when they sign out (after [reset]).
///
/// ```dart
/// final weloop = Weloop(
///   projectId: '<PROJECT_ID>',
///   tokenProvider: () => api.fetchWeloopToken(),
/// );
/// await weloop.start(); // optional: loads the widget ahead of time
/// ```
class Weloop {
  /// Creates the widget for [projectId]. Nothing loads until [start] or
  /// [open].
  ///
  /// [scriptOrigin] is `https://js.weloop.ai` on Weloop's cloud. A
  /// self-hosted install passes the origin it serves `widget.js` from.
  Weloop({
    required this.projectId,
    required this.tokenProvider,
    this.closeLabel = 'Close',
    this.backgroundColor,
    Uri? scriptOrigin,
  }) : scriptOrigin = scriptOrigin ?? Uri.parse('https://js.weloop.ai');

  /// The project ID shown under **Project settings** > **Developer** >
  /// **Install**.
  final String projectId;

  /// Called on every sign-in for a new token. See [WeloopTokenProvider].
  final WeloopTokenProvider tokenProvider;

  /// The accessible name of the close button shown while the widget loads, and
  /// of the space beside a survey's sheet, in your app's language. Screen
  /// readers announce it.
  final String closeLabel;

  /// The color behind the widget or a survey: around it, and while it loads.
  /// Defaults to white, or to a dark color when the device uses dark mode.
  final Color? backgroundColor;

  /// The origin `host.html` and `widget.js` are served from.
  final Uri scriptOrigin;

  /// The page the WebView loads.
  Uri get hostUrl => scriptOrigin.resolve('/v1/$projectId/host.html');

  final StreamController<WeloopEvent> _events =
      StreamController<WeloopEvent>.broadcast();
  final ValueNotifier<int> _unreadCount = ValueNotifier<int>(0);

  final ValueNotifier<WeloopPanelState> _panelState =
      ValueNotifier<WeloopPanelState>(WeloopPanelState.loading);

  Future<WebViewController>? _controller;
  _PageLoad? _load;
  Route<void>? _panel;

  // Completes when the last panel has let go of the WebView.
  Future<void>? _panelGone;
  WeloopSurveySheet? _survey;
  Timer? _awake;
  bool _isDisposed = false;

  /// Every widget event. Errors carry a failed [tokenProvider] call or a
  /// page that could not load.
  ///
  /// Listen before [start]: an event that nobody hears is lost.
  Stream<WeloopEvent> get events => _events.stream;

  /// Conversations with a reply the user has not read. Updates while the
  /// panel is closed, as long as [start] or [open] ran.
  ValueListenable<int> get unreadCount => _unreadCount;

  /// Whether the panel is on screen.
  bool get isOpen => _panel != null;

  /// Loads the widget and signs the user in, without showing it. Call it
  /// after sign-in so [unreadCount] is live and [open] is instant.
  ///
  /// Completes when the page has loaded or failed to: a failure is reported
  /// on [events]. Safe to call more than once. It loads the page again after
  /// a failed load, and asks for a new token after a failed sign-in.
  Future<void> start() async {
    await _ensureLoaded(shouldSignIn: true);
  }

  /// Shows the widget full screen, on [screen].
  ///
  /// The panel opens at once, over the whole app, with a progress indicator
  /// and a close button until the widget is ready. Like [start], it tries a
  /// failed load or sign-in again.
  ///
  /// [message] prefills the feedback form, and [tags] adds tags to it.
  /// Completes when the panel closes.
  Future<void> open(
    BuildContext context, {
    WeloopScreen? screen,
    String? message,
    List<String>? tags,
  }) async {
    if (_isDisposed) {
      return;
    }
    final options = openOptions(screen, message, tags);
    if (_panel case final panel?) {
      await _ensureLoaded(shouldSignIn: true);
      await _showScreen(panel, options);
      return;
    }
    // The root navigator: in an app with one navigator per tab, the nearest
    // one would leave the tab bar over the panel, and a tab change would hide
    // the panel while it is still open.
    final navigator = Navigator.of(context, rootNavigator: true);
    // A phone that lost its network can hold a cached page whose widget never
    // answers. The user who comes back expects a new try, not the end of the
    // first one's timeout.
    if (_load case final load? when load.isStuck) {
      load.fail();
    }
    // Starts the load first, so the panel never shows the last failure.
    final loaded = _ensureLoaded(shouldSignIn: true);
    late final TransitionRoute<void> route;
    route = weloopPanelRoute(
      controller: _controller!,
      state: _panelState,
      events: events,
      closeLabel: closeLabel,
      backgroundColor: backgroundColor,
      onDismissed: () {
        if (identical(_panel, route)) {
          _panel = null;
        }
        unawaited(_closeWidget());
      },
      onBack: _goBack,
    );
    _panel = route;
    try {
      // Android leaves the panel blank while the WebView is still elsewhere.
      await _survey?.remove();
      await _panelGone;
      // `close`, `reset` or `dispose` can have come meanwhile.
      if (_isDisposed || !identical(_panel, route) || !navigator.mounted) {
        return;
      }
      _panelGone = route.completed;
      unawaited(loaded.then((_) => _showScreen(route, options)));
      // An app that replaces its whole tree never completes the push.
      await Future.any([navigator.push(route), route.completed]);
    } finally {
      if (identical(_panel, route)) {
        _panel = null;
      }
    }
  }

  Future<void> _showScreen(
    Route<void> panel,
    Map<String, Object> options,
  ) async {
    // `reset` removed the panel: loading again here would sign the user back
    // in.
    if (!identical(_panel, panel)) {
      return;
    }
    final controller = await _ensureLoaded(retries: false);
    // The user can leave the panel while the page loads.
    if (controller != null && identical(_panel, panel)) {
      await _run(controller, 'open', [options]);
    }
  }

  /// Shows one survey on its own, in a sheet over the whole app.
  ///
  /// [surveyId] comes from a `survey` event, which tells that a survey
  /// delivered as **Embedded in a page** is due for the user. The sheet opens
  /// once the survey has loaded, at its height. The user leaves it by the
  /// survey's close button, a tap beside the sheet or the Android back button:
  /// without an answer, Weloop counts a refusal.
  ///
  /// Completes with true once the sheet has left the screen, whether the user
  /// answered or not. Completes with false when there was nothing to show, or
  /// when it was not a good time: the survey is not due, the page is not
  /// loaded, the panel or another survey is open, the survey has not loaded
  /// after 5 seconds, the root navigator has meanwhile changed screen, the
  /// keyboard is open, or the app has called [close], [open] or [reset]. A due
  /// survey stays due, and you can call this again later. After [reset], wait
  /// for a new `survey` event.
  Future<bool> showSurvey(BuildContext context, String surveyId) async {
    final load = _load;
    final controller = _controller;
    if (load == null ||
        !load.isUsable ||
        controller == null ||
        _panel != null ||
        _survey != null) {
      return false;
    }
    final survey = WeloopSurveySheet(
      surveyId: surveyId,
      navigator: Navigator.of(context, rootNavigator: true),
      closeLabel: closeLabel,
      backgroundColor: backgroundColor,
      callPage: (method, [arguments = const []]) async =>
          // A page that is gone took the card with it.
          identical(load, _load) &&
          load.isUsable &&
          await _runScript(
            await controller,
            weloopSurveyCallScript(method, arguments),
          ),
    );
    // Before any `await`, so that a second call finds it.
    _survey = survey;
    try {
      await _panelGone;
      return await survey.show(await controller);
    } finally {
      _survey = null;
    }
  }

  /// Closes the panel, or the sheet of [showSurvey]. The survey stays due.
  Future<void> close() async {
    unawaited(_survey?.remove());
    final panel = _panel;
    if (panel == null || _panelState.value == WeloopPanelState.ready) {
      await _closeWidget();
      return;
    }
    // The widget is not there to answer with its `close` event.
    _panel = null;
    panel.navigator?.removeRoute(panel);
    await _closeWidget();
  }

  // Never loads the page: a widget that is not loaded is closed already.
  Future<void> _closeWidget() async {
    final load = _load;
    final controller = _controller;
    if (load != null && load.isUsable && controller != null) {
      await _run(await controller, 'close');
    }
  }

  // Moves the open widget back one step: it closes a dialog, returns to the
  // previous screen, or closes from its first screen. False when the call did
  // not reach the widget, so the panel closes rather than trap the user.
  Future<bool> _goBack() async {
    final load = _load;
    final controller = _controller;
    if (load == null || !load.isUsable || controller == null) {
      return false;
    }
    final webView = await controller;
    // A self-hosted install can serve a widget older than `back`. It ignores
    // the call without an error, which would leave the back button dead.
    if (!await _isFunction(webView, 'weloop.back')) {
      return false;
    }
    return _run(webView, 'back');
  }

  /// Raises the survey trigger [event], copied from the survey's setup step
  /// in the dashboard. A survey due for the user then appears on the
  /// widget's home screen. One delivered as **Embedded in a page** also comes
  /// as a `survey` event: see [showSurvey].
  Future<void> triggerSurvey(String event) => _call('triggerSurvey', [
    {'event': event},
  ]);

  /// Tells the widget which value the user works with right now, per
  /// sign-in attribute, for example `{'subsidiary': 'Singapore'}`. Each
  /// call replaces the previous one; `{}` clears it.
  Future<void> setAttributes(Map<String, String> attributes) =>
      _call('setAttributes', [attributes]);

  /// Signs the user out of the widget: clears the WebView's cookies, local
  /// storage and cache, and unloads the page. Call it when your user signs
  /// out. The next [start] or [open] signs in again with a new token.
  ///
  /// The cookies of every WebView in your app are cleared: the platforms
  /// offer no per-site removal.
  Future<void> reset() async {
    final controller = _controller;
    _dropLoad();
    _unreadCount.value = 0;
    if (_panel case final panel?) {
      panel.navigator?.removeRoute(panel);
      _panel = null;
    }
    await WebViewCookieManager().clearCookies();
    if (controller != null) {
      final webView = await controller;
      await webView.clearLocalStorage();
      await webView.clearCache();
      await webView.loadRequest(Uri.parse('about:blank'));
    }
  }

  /// Releases the streams. The instance cannot be used afterwards.
  void dispose() {
    _isDisposed = true;
    _dropLoad();
    unawaited(_events.close());
    _unreadCount.dispose();
    _panelState.dispose();
  }

  void _dropLoad() {
    final load = _load;
    _load = null;
    _controller = null;
    _awake?.cancel();
    load?.end();
    _updatePanelState();
    unawaited(_survey?.remove());
  }

  /// Reads a message `host.html` posted on the channel. Anything else is
  /// dropped: any script in the page can post there.
  @visibleForTesting
  void handleMessage(String raw) {
    final event = parseWeloopEvent(raw);
    if (event == null || _events.isClosed) {
      return;
    }
    if (event.name == 'survey-card') {
      if (event.payload case {
        'id': final String id,
        'height': final num? height,
      }) {
        _survey?.onCard(id, height?.toDouble());
      }
      return;
    }
    if (_load case final load? when event.name == 'survey' && !load.isSettled) {
      // `showSurvey` cannot show it yet, and Weloop sends it only once.
      unawaited(
        load.settled.then((_) {
          if (identical(load, _load)) {
            handleMessage(raw);
          }
        }),
      );
      return;
    }
    if (event case WeloopEvent(
      name: 'unread',
      payload: {'count': final num count},
    )) {
      _unreadCount.value = count.toInt();
    }
    switch (event.name) {
      case 'ready':
        _load?.markReady();
      case 'open':
        _load?.isOpen = true;
      case 'close':
        _load?.isOpen = false;
      case 'identify-error':
        // The user could not be signed in (token refused, no session, or
        // Weloop out of reach): the widget is signed out, and the next start
        // or open signs in with a new token.
        _load?.isIdentified = false;
    }
    _updatePanelState();
    _events.add(event);
  }

  /// The WebView once its page has loaded, or null when it could not.
  ///
  /// Loads the page when it never loaded, and again when the last load
  /// failed unless [retries] is false. With [shouldSignIn], also asks for a
  /// new token when the last one could not be handed to the widget.
  Future<WebViewController?> _ensureLoaded({
    bool retries = true,
    bool shouldSignIn = false,
  }) async {
    if (_isDisposed) {
      return null;
    }
    var load = _load;
    if (load == null || (load.hasFailed && retries)) {
      load = _startLoad();
      unawaited(_requestPage(load));
    }
    final controllerFuture = _controller!;
    // A load under way signs in by itself: asking again right after it
    // failed would make the user wait twice.
    final shouldRetrySignIn = shouldSignIn && load.isSettled;
    await load.settled;
    if (!identical(load, _load) || load.hasFailed) {
      return null;
    }
    final controller = await controllerFuture;
    if (shouldRetrySignIn) {
      await _identify(load, controller);
    }
    return identical(load, _load) && !load.hasFailed ? controller : null;
  }

  _PageLoad _startLoad() {
    final load = _PageLoad();
    _load = load;
    _controller ??= _createController();
    load.startTimer(
      loadTimeout,
      () => _fail(
        load,
        TimeoutException('The Weloop widget did not load', loadTimeout),
      ),
    );
    _updatePanelState();
    unawaited(_survey?.remove());
    return load;
  }

  Future<void> _requestPage(_PageLoad load) async {
    final WebViewController controller;
    try {
      controller = await _controller!;
    } on Object catch (error, stackTrace) {
      if (identical(load, _load)) {
        // The next try creates another WebView.
        _controller = null;
      }
      _fail(load, error, stackTrace);
      return;
    }
    try {
      if (identical(load, _load)) {
        await controller.loadRequest(hostUrl);
      }
    } on Object catch (error, stackTrace) {
      _fail(load, error, stackTrace);
    }
  }

  void _fail(_PageLoad load, Object error, [StackTrace? stackTrace]) {
    if (!identical(load, _load) || load.hasFailed) {
      return;
    }
    load.fail();
    _updatePanelState();
    unawaited(_survey?.remove());
    _addError(error, stackTrace);
  }

  void _updatePanelState() {
    if (_isDisposed) {
      return;
    }
    final load = _load;
    _panelState.value = switch (load) {
      _PageLoad(hasFailed: true) => WeloopPanelState.failed,
      // `ready` alone is not enough: the widget loads behind the app, and
      // the page stays blank until it opens. Once it is open, nothing covers
      // it again: a new sign-in after a failed one runs while the user still
      // sees the widget.
      _PageLoad(isUsable: true, isReady: true, isOpen: true) =>
        WeloopPanelState.ready,
      _ => WeloopPanelState.loading,
    };
  }

  Future<WebViewController> _createController() async {
    final controller = WebViewController.fromPlatformCreationParams(
      _creationParams(),
    );
    await controller.setJavaScriptMode(JavaScriptMode.unrestricted);
    await controller.setBackgroundColor(const Color(0x00000000));
    await controller.addJavaScriptChannel(
      weloopChannelName,
      onMessageReceived: (message) => handleMessage(message.message),
    );
    await controller.setNavigationDelegate(
      NavigationDelegate(
        onNavigationRequest: _onNavigationRequest,
        onPageStarted: (url) {
          // The WebView can reload the page on its own. The new document is
          // signed out, so it counts as a new load.
          final load = _load;
          if (load != null && load.isSettled && _isHostPage(url)) {
            _startLoad();
          }
        },
        onPageFinished: (url) => _onPageFinished(controller, url),
        onWebResourceError: (error) {
          final load = _load;
          // A load replaced by a newer one reports "cancelled" on iOS.
          if (load != null &&
              (error.isForMainFrame ?? true) &&
              error.errorCode != _cancelledErrorCode) {
            _fail(load, error);
          }
        },
      ),
    );
    if (kDebugMode) {
      // Shows `[weloop] widget identify failed: …` in the Flutter logs.
      await controller.setOnConsoleMessage(
        (message) => debugPrint('[weloop webview] ${message.message}'),
      );
    }
    await _configurePlatform(controller);
    return controller;
  }

  Future<void> _onPageFinished(WebViewController controller, String url) async {
    final load = _load;
    // This can fire more than once for one load, and every token signs in
    // once: sign in a single time per load.
    if (load == null ||
        load.isSettled ||
        load.hasFinished ||
        !_isHostPage(url)) {
      return;
    }
    load.hasFinished = true;
    // An HTTP error page finishes loading like the real one, without the
    // widget's API.
    if (!await _isFunction(controller, 'weloop')) {
      _fail(load, StateError('$hostUrl is not a Weloop widget page'));
      return;
    }
    await _runScript(controller, weloopSurveyScript);
    await _identify(load, controller);
    load.settle();
    _updatePanelState();
  }

  Future<bool> _isFunction(WebViewController controller, String name) async {
    try {
      final type = await controller.runJavaScriptReturningResult(
        'typeof $name',
      );
      // Android returns the string with its JSON quotes.
      return type.toString().replaceAll('"', '') == 'function';
    } on Object {
      return false;
    }
  }

  // Hands a token to the widget, unless this load already has one or `reset`
  // ended it: a signed-out app must not be asked for a token.
  Future<void> _identify(_PageLoad load, WebViewController controller) async {
    if (load.isIdentified || !identical(load, _load)) {
      return;
    }
    final identifying = load.identifying ??= _requestIdentify(load, controller);
    await identifying;
    load.identifying = null;
  }

  Future<void> _requestIdentify(
    _PageLoad load,
    WebViewController controller,
  ) async {
    try {
      final token = await tokenProvider().timeout(tokenTimeout);
      final url = await controller.currentUrl();
      // The page can change while the token is fetched: never hand the token
      // to anything but the host page, nor after `reset`.
      if (identical(load, _load) && !load.hasFailed && _isHostPage(url)) {
        // Set first: `identify-error` can arrive before the call returns.
        load.isIdentified = true;
        try {
          await controller.runJavaScript(
            weloopCallScript('identify', [
              {'token': token},
            ]),
          );
          _keepAwake(controller);
        } on Object {
          load.isIdentified = false;
          rethrow;
        }
      }
    } on Object catch (error, stackTrace) {
      // The widget stays usable signed out, with the sign-in methods the
      // project allows. The next start or open tries again.
      _addError(error, stackTrace);
    }
  }

  bool _isHostPage(String? url) {
    final uri = url == null ? null : Uri.tryParse(url);
    return uri != null && isWeloopHostPage(uri, hostUrl);
  }

  // Only the host page may load in the WebView: it holds the sign-in token
  // and the app's JavaScript channel. Links that would replace it, such as a
  // link in a news post, open in the user's browser instead. Frames inside
  // the page, like the widget itself, load as usual.
  FutureOr<NavigationDecision> _onNavigationRequest(NavigationRequest request) {
    final uri = Uri.tryParse(request.url);
    if (!request.isMainFrame ||
        request.url == 'about:blank' ||
        (uri != null && isWeloopHostPage(uri, hostUrl))) {
      return NavigationDecision.navigate;
    }
    if (uri != null &&
        const {'https', 'http', 'mailto', 'tel'}.contains(uri.scheme)) {
      unawaited(
        launchUrl(uri, mode: LaunchMode.externalApplication).catchError((
          Object error,
        ) {
          _addError(error);
          return false;
        }),
      );
    }
    return NavigationDecision.prevent;
  }

  Future<void> _call(String method, List<Object?> arguments) async {
    final controller = await _ensureLoaded();
    if (controller != null && await _run(controller, method, arguments)) {
      _keepAwake(controller);
    }
  }

  // iOS puts a page that is in no window to sleep about a second after the
  // last call to it. An answer that Weloop sends later, such as a survey due
  // after a trigger, would wait for the next call.
  void _keepAwake(WebViewController controller) {
    if (_load == null || defaultTargetPlatform != TargetPlatform.iOS) {
      return;
    }
    const pause = Duration(milliseconds: 500);
    _awake?.cancel();
    _awake = Timer.periodic(pause, (timer) {
      if (pause * timer.tick >= answerTimeout) {
        timer.cancel();
      }
      unawaited(controller.runJavaScript('0').catchError((Object _) {}));
    });
  }

  Future<bool> _run(
    WebViewController controller,
    String method, [
    List<Object?> arguments = const [],
  ]) => _runScript(controller, weloopCallScript(method, arguments));

  // Whether the script reached the page. A failure is reported on [events].
  Future<bool> _runScript(WebViewController controller, String script) async {
    try {
      await controller.runJavaScript(script);
      return true;
    } on Object catch (error, stackTrace) {
      _addError(error, stackTrace);
      return false;
    }
  }

  void _addError(Object error, [StackTrace? stackTrace]) {
    if (!_events.isClosed) {
      _events.addError(error, stackTrace);
    }
  }

  PlatformWebViewControllerCreationParams _creationParams() {
    if (WebViewPlatform.instance is WebKitWebViewPlatform) {
      return WebKitWebViewControllerCreationParams(
        allowsInlineMediaPlayback: true,
      );
    }
    return const PlatformWebViewControllerCreationParams();
  }

  Future<void> _configurePlatform(WebViewController controller) async {
    final platform = controller.platform;
    if (platform is AndroidWebViewController) {
      // Debug builds only: lets chrome://inspect attach to the WebView.
      await AndroidWebViewController.enableDebugging(kDebugMode);
      // Nothing here loads `file://` pages, and picked files are `content://`
      // links. Android leaves this on for apps that target API 29 or lower.
      await platform.setAllowFileAccess(false);
      // Android WebView shows no file picker unless the app provides one.
      // Without it, adding an attachment in the widget does nothing.
      await platform.setOnShowFileSelector(pickFiles);
    }
    if (platform is WebKitWebViewController && kDebugMode) {
      // iOS 16.4+: lets Safari's Develop menu attach to the WebView.
      await platform.setInspectable(true);
    }
  }

  /// Answers the file picker of the widget's page on Android, with the URI of
  /// each picked file.
  @visibleForTesting
  Future<List<String>> pickFiles(FileSelectorParams params) async {
    try {
      final uris = await filesChannel.invokeListMethod<String>('pick', {
        'types': params.acceptTypes.where((type) => type.isNotEmpty).toList(),
        'multiple': params.mode == FileSelectorMode.openMultiple,
        'camera': params.isCaptureEnabled,
      });
      return uris ?? const [];
    } on Object catch (error, stackTrace) {
      // The WebView opens no other picker until this one answers, so a
      // failure counts as no file picked.
      _addError(error, stackTrace);
      return const [];
    }
  }
}

/// One load of `host.html`, from the request to the widget's `ready` event.
class _PageLoad {
  final Completer<void> _settled = Completer<void>();
  Timer? _timer;
  Timer? _stuckTimer;

  /// The widget has not reported `ready` after [stuckLoadDelay].
  bool isStuck = false;

  /// The page reported that it finished loading, whatever it holds.
  bool hasFinished = false;
  bool hasFailed = false;
  bool isReady = false;

  /// The widget is on screen, with its own close button.
  bool isOpen = false;

  /// A token was sent to the widget, and no `identify-error` came back.
  bool isIdentified = false;

  /// The sign-in under way.
  Future<void>? identifying;

  /// Completes when the page takes calls, or failed to load.
  Future<void> get settled => _settled.future;

  bool get isSettled => _settled.isCompleted;

  bool get isUsable => isSettled && !hasFailed;

  void startTimer(Duration timeout, void Function() onTimeout) {
    _timer = Timer(timeout, onTimeout);
    _stuckTimer = Timer(stuckLoadDelay, () => isStuck = true);
  }

  void markReady() {
    isReady = true;
    isStuck = false;
    _cancelTimers();
  }

  void _cancelTimers() {
    _timer?.cancel();
    _stuckTimer?.cancel();
  }

  void settle() {
    if (!isSettled) {
      _settled.complete();
    }
  }

  void fail() {
    hasFailed = true;
    end();
  }

  void end() {
    _cancelTimers();
    settle();
  }
}

/// The `open` options the snippet reads, without the empty ones.
@visibleForTesting
Map<String, Object> openOptions(
  WeloopScreen? screen,
  String? message,
  List<String>? tags,
) {
  final prefill = <String, Object>{
    if (message != null && message.isNotEmpty) 'message': message,
    if (tags != null && tags.isNotEmpty) 'tags': tags,
  };
  return {
    if (screen != null) 'view': screen.name,
    if (prefill.isNotEmpty) 'prefill': prefill,
  };
}

/// JavaScript that calls `weloop(method, ...arguments)` in `host.html`.
///
/// The page's stub queues calls made before `widget.js` loads, so the call
/// is safe at any point of the load.
@visibleForTesting
String weloopCallScript(String method, List<Object?> arguments) =>
    'weloop(${_literals([method, ...arguments])});';

/// JavaScript that calls a method that `weloopSurveyScript` added to the page.
@visibleForTesting
String weloopSurveyCallScript(String method, List<Object?> arguments) =>
    'weloopNativeSurveys.$method(${_literals(arguments)});';

// jsonEncode produces valid JavaScript literals, so no value can break out of
// the call.
String _literals(List<Object?> arguments) =>
    arguments.map(jsonEncode).join(', ');

/// Whether [url] is the host page at [hostUrl], ignoring its query and
/// fragment.
@visibleForTesting
bool isWeloopHostPage(Uri url, Uri hostUrl) =>
    url.scheme == hostUrl.scheme &&
    url.host == hostUrl.host &&
    url.port == hostUrl.port &&
    url.path == hostUrl.path;

/// Reads a message posted by `host.html`: the JSON string
/// `{"event": <name>, "payload": <JSON or null>}`. Returns null for
/// anything else.
@visibleForTesting
WeloopEvent? parseWeloopEvent(String raw) {
  final Object? decoded;
  try {
    decoded = jsonDecode(raw);
  } on FormatException {
    return null;
  }
  if (decoded case {'event': final String name} when name.isNotEmpty) {
    return WeloopEvent(name, (decoded as Map<String, Object?>)['payload']);
  }
  return null;
}
