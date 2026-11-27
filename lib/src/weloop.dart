import 'dart:async';
import 'dart:convert';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:webview_flutter/webview_flutter.dart';
import 'package:webview_flutter_android/webview_flutter_android.dart';
import 'package:webview_flutter_wkwebview/webview_flutter_wkwebview.dart';

import 'weloop_panel.dart';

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

  /// `ready`, `open`, `close`, `submit` or `unread`. Later widget releases
  /// may add names: ignore the ones you do not handle.
  final String name;

  /// The event's JSON payload. `submit` carries `{feedbackId, kind}`,
  /// `unread` carries `{count}`, the others carry nothing.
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
    Uri? scriptOrigin,
  }) : scriptOrigin = scriptOrigin ?? Uri.parse('https://js.weloop.ai');

  /// The project ID shown under **Project settings** > **Developer** >
  /// **Install**.
  final String projectId;

  /// Called on every sign-in for a new token. See [WeloopTokenProvider].
  final WeloopTokenProvider tokenProvider;

  /// The origin `host.html` and `widget.js` are served from.
  final Uri scriptOrigin;

  /// The page the WebView loads.
  Uri get hostUrl => scriptOrigin.resolve('/v1/$projectId/host.html');

  final StreamController<WeloopEvent> _events =
      StreamController<WeloopEvent>.broadcast();
  final ValueNotifier<int> _unreadCount = ValueNotifier<int>(0);

  WebViewController? _controller;
  Future<WebViewController>? _starting;
  Route<void>? _panel;
  bool _isIdentifyingThisLoad = false;
  bool _hasLoadFailed = false;

  /// Every widget event. Errors carry a failed [tokenProvider] call or a
  /// page that could not load.
  Stream<WeloopEvent> get events => _events.stream;

  /// Conversations with a reply the user has not read. Updates while the
  /// panel is closed, as long as [start] or [open] ran.
  ValueListenable<int> get unreadCount => _unreadCount;

  /// Whether the panel is on screen.
  bool get isOpen => _panel != null;

  /// Loads the widget and signs the user in, without showing it. Call it
  /// after sign-in so [unreadCount] is live and [open] is instant. Safe to
  /// call more than once.
  Future<void> start() async {
    await _ensureStarted();
  }

  /// Shows the widget full screen, on [screen].
  ///
  /// [message] prefills the feedback form, and [tags] adds tags to it.
  /// Completes when the panel closes.
  Future<void> open(
    BuildContext context, {
    WeloopScreen? screen,
    String? message,
    List<String>? tags,
  }) async {
    final navigator = Navigator.of(context);
    final controller = await _ensureStarted();
    await _call('open', [openOptions(screen, message, tags)]);
    if (_panel != null) {
      return;
    }
    final route = weloopPanelRoute(
      controller: controller,
      events: events,
      hasLoadFailed: _hasLoadFailed,
      onDismissed: () => _call('close'),
    );
    _panel = route;
    try {
      await navigator.push(route);
    } finally {
      _panel = null;
    }
  }

  /// Closes the panel.
  Future<void> close() => _call('close');

  /// Raises the survey trigger [event], copied from the survey's setup step
  /// in the dashboard. A survey due for the user then appears on the
  /// widget's home screen.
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
    _controller = null;
    _starting = null;
    _unreadCount.value = 0;
    if (_panel case final panel?) {
      panel.navigator?.removeRoute(panel);
      _panel = null;
    }
    await WebViewCookieManager().clearCookies();
    if (controller != null) {
      await controller.clearLocalStorage();
      await controller.clearCache();
      await controller.loadRequest(Uri.parse('about:blank'));
    }
  }

  /// Releases the streams. The instance cannot be used afterwards.
  void dispose() {
    _controller = null;
    _starting = null;
    unawaited(_events.close());
    _unreadCount.dispose();
  }

  /// Reads a message `host.html` posted on the channel. Anything else is
  /// dropped: any script in the page can post there.
  @visibleForTesting
  void handleMessage(String raw) {
    final event = parseWeloopEvent(raw);
    if (event == null || _events.isClosed) {
      return;
    }
    if (event case WeloopEvent(
      name: 'unread',
      payload: {'count': final num count},
    )) {
      _unreadCount.value = count.toInt();
    }
    _events.add(event);
  }

  Future<WebViewController> _ensureStarted() =>
      _starting ??= _createController();

  Future<WebViewController> _createController() async {
    final controller = WebViewController.fromPlatformCreationParams(
      _creationParams(),
    );
    final firstLoad = Completer<void>();
    await controller.setJavaScriptMode(JavaScriptMode.unrestricted);
    await controller.setBackgroundColor(Colors.transparent);
    await controller.addJavaScriptChannel(
      weloopChannelName,
      onMessageReceived: (message) => handleMessage(message.message),
    );
    await controller.setNavigationDelegate(
      NavigationDelegate(
        onNavigationRequest: _onNavigationRequest,
        onPageStarted: (_) {
          _isIdentifyingThisLoad = false;
          _hasLoadFailed = false;
        },
        onPageFinished: (url) async {
          // onPageFinished can fire more than once for one load, and every
          // token signs in once: identify a single time per load.
          if (!_isIdentifyingThisLoad && _isHostPage(url)) {
            _isIdentifyingThisLoad = true;
            await _identify(controller);
          }
          if (!firstLoad.isCompleted) {
            firstLoad.complete();
          }
        },
        onWebResourceError: (error) {
          if (error.isForMainFrame ?? true) {
            _hasLoadFailed = true;
            _addError(error);
            if (!firstLoad.isCompleted) {
              firstLoad.complete();
            }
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
    _controller = controller;
    await controller.loadRequest(hostUrl);
    await firstLoad.future;
    return controller;
  }

  Future<void> _identify(WebViewController controller) async {
    final String token;
    try {
      token = await tokenProvider();
    } on Object catch (error, stackTrace) {
      // The widget stays usable signed out, with the sign-in methods the
      // project allows.
      _addError(error, stackTrace);
      return;
    }
    // The page can change while the token is fetched: never hand the token
    // to anything but the host page.
    if (identical(controller, _controller) &&
        _isHostPage(await controller.currentUrl())) {
      await controller.runJavaScript(
        weloopCallScript('identify', [
          {'token': token},
        ]),
      );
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

  Future<void> _call(
    String method, [
    List<Object?> arguments = const [],
  ]) async {
    final controller = await _ensureStarted();
    await controller.runJavaScript(weloopCallScript(method, arguments));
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
      // Android WebView shows no file picker unless the app provides one.
      // Without it, adding an attachment in the widget does nothing.
      await platform.setOnShowFileSelector(_pickFiles);
    }
    if (platform is WebKitWebViewController && kDebugMode) {
      // iOS 16.4+: lets Safari's Develop menu attach to the WebView.
      await platform.setInspectable(true);
    }
  }

  static Future<List<String>> _pickFiles(FileSelectorParams params) async {
    final typeGroups = [
      XTypeGroup(
        label: 'files',
        mimeTypes: params.acceptTypes.where((type) => type.isNotEmpty).toList(),
      ),
    ];
    final files = params.mode == FileSelectorMode.openMultiple
        ? await openFiles(acceptedTypeGroups: typeGroups)
        : [?await openFile(acceptedTypeGroups: typeGroups)];
    // file_selector copies each pick into the app cache; the WebView reads
    // it back through a file URI.
    return files.map((file) => Uri.file(file.path).toString()).toList();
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
String weloopCallScript(String method, List<Object?> arguments) {
  // jsonEncode produces valid JavaScript literals, so no value can break
  // out of the call.
  final literals = [method, ...arguments].map(jsonEncode).join(', ');
  return 'weloop($literals);';
}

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
