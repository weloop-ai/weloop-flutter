import 'dart:async';
import 'dart:convert';

import 'package:flutter/widgets.dart';
import 'package:webview_flutter_platform_interface/webview_flutter_platform_interface.dart';
import 'package:weloop_flutter/src/weloop_survey_script.dart';

/// What a page load does in [FakeWebViewPlatform].
enum FakePage {
  /// `host.html` loads and the widget reports `ready`.
  widget,

  /// `host.html` loads, but the widget behind it never answers.
  widgetBlocked,

  /// The request fails, as with no network.
  networkError,

  /// The server answers with an error page.
  httpError,

  /// Nothing answers.
  hangs,
}

/// The payload of `identify-error` for a token used twice.
const Map<String, Object?> tokenRefused = {
  'code': 'WIDGET_JWT_REPLAYED',
  'message': 'Token already used',
  'status': 401,
};

/// A WebView with no platform behind it.
class FakeWebViewPlatform extends WebViewPlatform {
  FakePage page = FakePage.widget;

  /// Whether Weloop refuses each token, before `identify` returns.
  bool refusesTokens = false;
  final List<FakeWebViewController> controllers = [];

  FakeWebViewController get controller => controllers.single;

  @override
  PlatformWebViewController createPlatformWebViewController(
    PlatformWebViewControllerCreationParams params,
  ) {
    final controller = FakeWebViewController(params, this);
    controllers.add(controller);
    return controller;
  }

  @override
  PlatformNavigationDelegate createPlatformNavigationDelegate(
    PlatformNavigationDelegateCreationParams params,
  ) => FakeNavigationDelegate(params);

  @override
  PlatformWebViewWidget createPlatformWebViewWidget(
    PlatformWebViewWidgetCreationParams params,
  ) => _FakeWebViewWidget(params);

  @override
  PlatformWebViewCookieManager createPlatformCookieManager(
    PlatformWebViewCookieManagerCreationParams params,
  ) => _FakeCookieManager(params);
}

class FakeWebViewController extends PlatformWebViewController {
  FakeWebViewController(super.params, this._platform) : super.implementation();

  final FakeWebViewPlatform _platform;
  final List<String> scripts = [];

  /// Every call to the page, even one that it refuses.
  int received = 0;
  int loads = 0;

  /// Whether the widget answers `open` at once. A slow phone takes seconds.
  bool opensAtOnce = true;

  /// Whether the widget has `weloop("back")`. Older releases ignore the call.
  bool hasBack = true;

  /// Thrown by every call to the widget, as by a WebView that is gone.
  Object? scriptError;

  /// Thrown by the survey script, as by a browser too old for it.
  Object? surveyScriptError;

  /// Holds every script once recorded, until it completes, as a WebView
  /// that hangs.
  Completer<void>? hold;

  /// Whether the page sleeps a second after the last call, as iOS does with
  /// a page that is in no window. What it posts then waits for the next call.
  bool sleeps = false;
  Timer? _untilSleep;
  final List<JavaScriptMessage> _heldMessages = [];

  /// The height of a survey's card. Null while the card loads.
  double? cardHeight = 300;

  /// The survey whose card is in the page.
  String? shownSurvey;

  /// The surveys the user refused, as Weloop counts them.
  final List<String> refusedSurveys = [];

  /// How many times the platform view was created: a page that moves to
  /// another place keeps its view.
  int views = 0;
  bool _hasView = false;
  String? _url;
  bool _hasWidgetApi = false;
  bool _hasSurveyScript = false;
  final Set<String> _dueSurveys = {};
  late FakeNavigationDelegate _delegate;
  late void Function(JavaScriptMessage) _onMessage;

  Iterable<String> calls(String method) =>
      scripts.where((script) => script.startsWith('weloop("$method"'));

  /// The names of the calls to `weloopNativeSurveys`, in order.
  Iterable<String> get surveyCalls => scripts
      .where((script) => script.startsWith('weloopNativeSurveys.'))
      .map((script) => script.split(RegExp(r'[.(]'))[1]);

  void post(String event, [Object? payload]) {
    final message = JavaScriptMessage(
      message: jsonEncode({'event': event, 'payload': ?payload}),
    );
    if (sleeps && !_hasView && !(_untilSleep?.isActive ?? false)) {
      _heldMessages.add(message);
    } else {
      _onMessage(message);
    }
  }

  void _wakeUp() {
    if (sleeps) {
      _untilSleep?.cancel();
      _untilSleep = Timer(const Duration(seconds: 1), () {});
      _heldMessages
        ..forEach(_onMessage)
        ..clear();
    }
  }

  /// The widget finds a survey due. Without the survey script, the page has
  /// nobody to hand it to.
  void deliverSurvey(String id, {String kind = 'nps'}) {
    if (_hasSurveyScript) {
      _dueSurveys.add(id);
      post('survey', {'id': id, 'kind': kind});
    }
  }

  /// The card changes height, for its first time or after an answer.
  void resizeCard(double height) =>
      post('survey-card', {'id': shownSurvey, 'height': height});

  /// The user leaves by the card's cross, or has read its thanks.
  void closeCard() {
    final id = shownSurvey;
    _dueSurveys.remove(id);
    shownSurvey = null;
    post('survey-card', {'id': id, 'height': null});
  }

  // What the survey script does.
  void _callSurveys(String method, String? id) {
    switch (method) {
      case 'show' when !_dueSurveys.contains(id):
        post('survey-card', {'id': id, 'height': null});
      case 'show':
        shownSurvey = id;
        // The page can measure the card once it is laid out in the window.
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (cardHeight case final height?
              when _hasView && shownSurvey == id) {
            resizeCard(height);
          }
        });
      case 'dismiss' when shownSurvey != null:
        refusedSurveys.add(shownSurvey!);
        _dueSurveys.remove(shownSurvey);
        shownSurvey = null;
      case 'hide':
        shownSurvey = null;
    }
  }

  /// Reloads the page without a request from the app.
  void restart() {
    _loseDocument();
    _delegate.onStarted(_url!);
    _delegate.onFinished(_url!);
  }

  void _loseDocument() {
    _hasSurveyScript = false;
    _dueSurveys.clear();
    shownSurvey = null;
  }

  void failMainFrame({int errorCode = -1009}) {
    _hasWidgetApi = false;
    _loseDocument();
    _delegate.onError(
      WebResourceError(
        errorCode: errorCode,
        description: 'failed',
        isForMainFrame: true,
      ),
    );
  }

  @override
  Future<void> loadRequest(LoadRequestParams params) async {
    _url = params.uri.toString();
    _hasWidgetApi = false;
    _loseDocument();
    if (_url == 'about:blank') {
      return;
    }
    loads++;
    final page = _platform.page;
    if (page == FakePage.hangs) {
      return;
    }
    _delegate.onStarted(_url!);
    if (page == FakePage.networkError) {
      failMainFrame();
      return;
    }
    _hasWidgetApi = page != FakePage.httpError;
    _delegate.onFinished(_url!);
    // Android can report the end of one load twice.
    _delegate.onFinished(_url!);
    if (page == FakePage.widget) {
      post('ready');
    }
  }

  @override
  Future<void> runJavaScript(String javaScript) async {
    received++;
    _wakeUp();
    // iOS reports an error thrown by the script.
    if (!_hasWidgetApi) {
      throw StateError("Can't find variable: weloop");
    }
    if (javaScript == weloopSurveyScript) {
      if (surveyScriptError case final error?) {
        throw error;
      }
      _hasSurveyScript = true;
      return;
    }
    if (scriptError case final error?) {
      throw error;
    }
    scripts.add(javaScript);
    await hold?.future;
    if (javaScript.startsWith('weloop("identify"') && _platform.refusesTokens) {
      post('identify-error', tokenRefused);
    }
    if (javaScript.startsWith('weloop("open"') && opensAtOnce) {
      post('open');
    }
    if (javaScript == 'weloop("close");') {
      post('close');
    }
    final surveyCall = RegExp(r'^weloopNativeSurveys\.(\w+)\((?:"(.*)")?\);$')
        .firstMatch(javaScript);
    if (surveyCall != null) {
      if (!_hasSurveyScript) {
        throw StateError("Can't find variable: weloopNativeSurveys");
      }
      _callSurveys(surveyCall[1]!, surveyCall[2]);
    }
  }

  @override
  Future<Object> runJavaScriptReturningResult(String javaScript) async =>
      _hasWidgetApi && (hasBack || javaScript != 'typeof weloop.back')
      ? '"function"'
      : '"undefined"';

  @override
  Future<String?> currentUrl() async => _url;

  @override
  Future<void> setPlatformNavigationDelegate(
    PlatformNavigationDelegate handler,
  ) async => _delegate = handler as FakeNavigationDelegate;

  @override
  Future<void> addJavaScriptChannel(JavaScriptChannelParams params) async =>
      _onMessage = params.onMessageReceived;

  @override
  Future<void> setJavaScriptMode(JavaScriptMode javaScriptMode) async {}

  @override
  Future<void> setBackgroundColor(Color color) async {}

  @override
  Future<void> setOnConsoleMessage(
    void Function(JavaScriptConsoleMessage consoleMessage) onConsoleMessage,
  ) async {}

  @override
  Future<void> clearCache() async {}

  @override
  Future<void> clearLocalStorage() async {}
}

class FakeNavigationDelegate extends PlatformNavigationDelegate {
  FakeNavigationDelegate(super.params) : super.implementation();

  late PageEventCallback onStarted;
  late PageEventCallback onFinished;
  late WebResourceErrorCallback onError;

  @override
  Future<void> setOnPageStarted(PageEventCallback onPageStarted) async =>
      onStarted = onPageStarted;

  @override
  Future<void> setOnPageFinished(PageEventCallback onPageFinished) async =>
      onFinished = onPageFinished;

  @override
  Future<void> setOnWebResourceError(
    WebResourceErrorCallback onWebResourceError,
  ) async => onError = onWebResourceError;

  @override
  Future<void> setOnNavigationRequest(
    NavigationRequestCallback onNavigationRequest,
  ) async {}
}

class _FakeWebViewWidget extends PlatformWebViewWidget {
  _FakeWebViewWidget(super.params) : super.implementation();

  @override
  Widget build(BuildContext context) =>
      _FakeView(params.controller as FakeWebViewController);
}

class _FakeView extends StatefulWidget {
  const _FakeView(this.controller);

  final FakeWebViewController controller;

  @override
  State<_FakeView> createState() => _FakeViewState();
}

class _FakeViewState extends State<_FakeView> {
  @override
  void initState() {
    super.initState();
    if (widget.controller._hasView) {
      // As on Android, where the second view then stays blank.
      throw StateError('The WebView already has a parent');
    }
    widget.controller._hasView = true;
    widget.controller.views++;
  }

  @override
  void dispose() {
    widget.controller._hasView = false;
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => const SizedBox.expand();
}

class _FakeCookieManager extends PlatformWebViewCookieManager {
  _FakeCookieManager(super.params) : super.implementation();

  @override
  Future<bool> clearCookies() async => true;
}
