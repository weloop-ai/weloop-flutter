import 'dart:async';
import 'dart:convert';

import 'package:flutter/widgets.dart';
import 'package:webview_flutter_platform_interface/webview_flutter_platform_interface.dart';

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
  int loads = 0;

  /// Whether the widget answers `open` at once. A slow phone takes seconds.
  bool opensAtOnce = true;

  /// Thrown by every script, as by a WebView that is gone.
  Object? scriptError;

  /// Holds every script once recorded, until it completes, as a WebView
  /// that hangs.
  Completer<void>? hold;
  String? _url;
  bool _hasWidgetApi = false;
  late FakeNavigationDelegate _delegate;
  late void Function(JavaScriptMessage) _onMessage;

  Iterable<String> calls(String method) =>
      scripts.where((script) => script.startsWith('weloop("$method"'));

  void post(String event, [Object? payload]) => _onMessage(
    JavaScriptMessage(
      message: jsonEncode({'event': event, 'payload': ?payload}),
    ),
  );

  /// Reloads the page without a request from the app.
  void restart() {
    _delegate.onStarted(_url!);
    _delegate.onFinished(_url!);
  }

  void failMainFrame({int errorCode = -1009}) => _delegate.onError(
    WebResourceError(
      errorCode: errorCode,
      description: 'failed',
      isForMainFrame: true,
    ),
  );

  @override
  Future<void> loadRequest(LoadRequestParams params) async {
    _url = params.uri.toString();
    _hasWidgetApi = false;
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
    // iOS reports an error thrown by the script.
    if (!_hasWidgetApi) {
      throw StateError("Can't find variable: weloop");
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
  }

  @override
  Future<Object> runJavaScriptReturningResult(String javaScript) async =>
      _hasWidgetApi ? '"function"' : '"undefined"';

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
  Widget build(BuildContext context) => const SizedBox.expand();
}

class _FakeCookieManager extends PlatformWebViewCookieManager {
  _FakeCookieManager(super.params) : super.implementation();

  @override
  Future<bool> clearCookies() async => true;
}
