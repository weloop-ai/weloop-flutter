import 'dart:async';

// The app's library, on purpose: the package must work in an app that uses
// `flutter/material.dart` and in one that uses `material_ui`. Flutter 3.50
// deprecates the first, and apps still use it.
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:webview_flutter/webview_flutter.dart' show WebViewWidget;
import 'package:webview_flutter_platform_interface/webview_flutter_platform_interface.dart'
    show WebViewPlatform;
import 'package:weloop_flutter/src/weloop.dart';
import 'package:weloop_flutter/src/weloop_panel.dart' show stuckBackDelay;
import 'package:weloop_flutter/weloop_flutter.dart';

import 'fake_webview.dart';

void main() {
  late FakeWebViewPlatform platform;
  late Weloop weloop;
  late List<Object> errors;
  late Future<String> Function() provideToken;
  var tokens = 0;

  setUp(() {
    platform = FakeWebViewPlatform();
    WebViewPlatform.instance = platform;
    tokens = 0;
    errors = [];
    provideToken = () async => 'token-${++tokens}';
    weloop = Weloop(projectId: 'p', tokenProvider: () => provideToken());
    weloop.events.listen((_) {}, onError: errors.add);
  });

  tearDown(() => weloop.dispose());

  Finder closeButton() => find.bySemanticsLabel('Close');

  Future<void> pumpApp(WidgetTester tester, {Widget? home}) =>
      tester.pumpWidget(
        MaterialApp(
          home:
              home ??
              Scaffold(
                floatingActionButton: WeloopLauncher(
                  weloop: weloop,
                  tooltip: 'Feedback',
                ),
              ),
        ),
      );

  // `pumpAndSettle` never ends while the progress indicator turns.
  Future<void> settle(WidgetTester tester) async {
    for (var frame = 0; frame < 5; frame++) {
      await tester.pump(const Duration(milliseconds: 200));
    }
  }

  Future<void> tapLauncher(WidgetTester tester) async {
    await tester.tap(find.byType(WeloopLauncher));
    await settle(tester);
  }

  // An app page the user opened before the panel.
  Finder pageBelow() => find.text('Details');

  Future<void> pumpPushedPage(WidgetTester tester) async {
    await pumpApp(tester, home: const SizedBox.shrink());
    unawaited(
      tester
          .state<NavigatorState>(find.byType(Navigator))
          .push(
            MaterialPageRoute<void>(
              builder: (_) => Scaffold(
                body: const Text('Details'),
                floatingActionButton: WeloopLauncher(
                  weloop: weloop,
                  tooltip: 'Feedback',
                ),
              ),
            ),
          ),
    );
    await settle(tester);
  }

  testWidgets('opens the widget signed in, with nothing over it', (
    tester,
  ) async {
    await pumpApp(tester);
    await tapLauncher(tester);
    final controller = platform.controller;
    expect(find.byType(WebViewWidget), findsOneWidget);
    expect(closeButton(), findsNothing);
    expect(controller.scripts.map((script) => script.split('"')[1]), [
      'identify',
      'open',
    ]);
    controller.post('close');
    await settle(tester);
    expect(weloop.isOpen, isFalse);
    expect(find.byType(WebViewWidget), findsNothing);
    expect(tokens, 1);
    expect(errors, isEmpty);
  });

  testWidgets('opens at once on a slow load, and can be left', (tester) async {
    platform.page = FakePage.hangs;
    await pumpApp(tester);
    await tapLauncher(tester);
    expect(weloop.isOpen, isTrue);
    await tester.tap(closeButton());
    await settle(tester);
    expect(weloop.isOpen, isFalse);
    expect(closeButton(), findsNothing);
    await tester.pump(loadTimeout); // Lets the timer end.
  });

  testWidgets('can be left while a loaded widget is slow to open', (
    tester,
  ) async {
    await pumpApp(tester);
    await weloop.start();
    platform.controller.opensAtOnce = false;
    await tapLauncher(tester);
    expect(closeButton(), findsOneWidget);
    platform.controller.post('open');
    await settle(tester);
    expect(closeButton(), findsNothing);
  });

  testWidgets('a slow token does not hold the panel back', (tester) async {
    final token = Completer<String>();
    provideToken = () => token.future;
    await pumpApp(tester);
    await tapLauncher(tester);
    expect(closeButton(), findsOneWidget);
    token.complete('late');
    await settle(tester);
    expect(closeButton(), findsNothing);
    expect(platform.controller.calls('open'), hasLength(1));
  });

  testWidgets('does not open the widget after the user left', (tester) async {
    final token = Completer<String>();
    provideToken = () => token.future;
    await pumpApp(tester);
    await tapLauncher(tester);
    await tester.tap(closeButton());
    await settle(tester);
    token.complete('late');
    await settle(tester);
    expect(platform.controller.calls('open'), isEmpty);
  });

  for (final page in [FakePage.networkError, FakePage.httpError]) {
    testWidgets('loads again after a failure: ${page.name}', (tester) async {
      platform.page = page;
      await pumpApp(tester);
      await weloop.start();
      await tester.pump(); // Delivers the stream's error.
      expect(errors, hasLength(1));

      await tapLauncher(tester);
      expect(errors, hasLength(2));
      expect(tester.takeException(), isNull);
      await tester.tap(closeButton());
      await settle(tester);
      expect(weloop.isOpen, isFalse);

      platform.page = FakePage.widget;
      await tapLauncher(tester);
      expect(closeButton(), findsNothing);
      expect(platform.controller.loads, 3);
      expect(platform.controller.calls('open'), hasLength(1));
    });
  }

  for (final page in [FakePage.hangs, FakePage.widgetBlocked]) {
    testWidgets('gives up after the timeout: ${page.name}', (tester) async {
      platform.page = page;
      await pumpApp(tester);
      await tapLauncher(tester);
      await tester.pump(loadTimeout);
      expect(errors, [isA<TimeoutException>()]);
      expect(closeButton(), findsOneWidget);

      // Opening again while the failure shows tries again too.
      platform.page = FakePage.widget;
      unawaited(weloop.open(tester.element(find.byType(WebViewWidget))));
      await settle(tester);
      expect(closeButton(), findsNothing);
    });
  }

  testWidgets('coming back to a stuck load starts it over', (tester) async {
    platform.page = FakePage.widgetBlocked;
    await pumpApp(tester);
    await tapLauncher(tester);
    await tester.tap(closeButton());
    await tester.pump(stuckLoadDelay);
    await settle(tester);

    platform.page = FakePage.widget;
    await tapLauncher(tester);
    expect(closeButton(), findsNothing);
    expect(platform.controller.loads, 2);
    expect(errors, isEmpty);
  });

  testWidgets('signs in again on the next open after a token failure', (
    tester,
  ) async {
    final working = provideToken;
    provideToken = () async => throw StateError('offline');
    await pumpApp(tester);
    await weloop.start();
    expect(errors, hasLength(1));
    expect(platform.controller.calls('identify'), isEmpty);

    provideToken = working;
    await tapLauncher(tester);
    expect(platform.controller.calls('identify'), hasLength(1));
    expect(platform.controller.loads, 1);
    platform.controller.post('close');
    await settle(tester);
    await tapLauncher(tester);
    expect(tokens, 1, reason: 'a signed-in user needs no other token');
  });

  testWidgets('gives up on a token that never comes', (tester) async {
    provideToken = () => Completer<String>().future;
    await pumpApp(tester);
    await tapLauncher(tester);
    await tester.pump(tokenTimeout);
    await settle(tester);
    expect(errors, [isA<TimeoutException>()]);
    expect(closeButton(), findsNothing);
    expect(platform.controller.calls('open'), hasLength(1));
  });

  testWidgets('signs in again on the next start after a refused token', (
    tester,
  ) async {
    final events = <WeloopEvent>[];
    weloop.events.listen(events.add);
    await pumpApp(tester);
    await weloop.start();
    platform.controller.post('identify-error', tokenRefused);
    await tester.pump();
    expect(events.last, const WeloopEvent('identify-error', tokenRefused));
    expect(errors, isEmpty);

    await weloop.start();
    expect(platform.controller.calls('identify'), hasLength(2));
    expect(platform.controller.loads, 1);
    await weloop.start();
    expect(tokens, 2, reason: 'a signed-in user needs no other token');
  });

  testWidgets('signs in again after a token refused during sign-in', (
    tester,
  ) async {
    platform.refusesTokens = true;
    await pumpApp(tester);
    await weloop.start();
    expect(tokens, 1);

    platform.refusesTokens = false;
    await weloop.start();
    await weloop.start();
    expect(tokens, 2);
    expect(platform.controller.loads, 1);
  });

  testWidgets('signs in again when opened over a refused token', (
    tester,
  ) async {
    await pumpApp(tester);
    await tapLauncher(tester);
    platform.controller.post('identify-error', tokenRefused);
    await settle(tester);
    expect(weloop.isOpen, isTrue);

    unawaited(weloop.open(tester.element(find.byType(WebViewWidget))));
    await settle(tester);
    expect(tokens, 2);
    expect(platform.controller.calls('identify'), hasLength(2));
    expect(platform.controller.calls('open'), hasLength(2));
    expect(closeButton(), findsNothing);
  });

  testWidgets('signs in again behind a widget already open', (tester) async {
    await pumpApp(tester);
    await tapLauncher(tester);
    platform.controller.post('identify-error', tokenRefused);
    await settle(tester);

    final token = Completer<String>();
    provideToken = () => token.future;
    unawaited(weloop.start());
    await settle(tester);
    // Any event updates the panel while the token is awaited.
    platform.controller.post('unread', {'count': 2});
    await settle(tester);
    expect(closeButton(), findsNothing, reason: 'the open widget stays usable');
    expect(platform.controller.calls('identify'), hasLength(1));

    token.complete('second');
    await settle(tester);
    expect(platform.controller.calls('identify'), hasLength(2));
    expect(closeButton(), findsNothing);
  });

  testWidgets('signs in again after the identify call fails', (tester) async {
    final started = weloop.start();
    platform.controller.scriptError = StateError('The WebView is gone');
    await started;
    await tester.pump(); // Delivers the stream's error.
    expect(errors, [isA<StateError>()]);
    expect(tokens, 1);

    platform.controller.scriptError = null;
    await weloop.start();
    expect(tokens, 2);
    expect(platform.controller.calls('identify'), hasLength(1));
    await weloop.start();
    expect(tokens, 2, reason: 'a signed-in user needs no other token');
  });

  testWidgets('reset after a refused token signs in once on the new page', (
    tester,
  ) async {
    await pumpApp(tester);
    await weloop.start();
    platform.controller.post('identify-error', tokenRefused);
    await weloop.reset();
    await weloop.start();
    expect(platform.controllers, hasLength(2));
    expect(tokens, 2);
  });

  testWidgets('signs in again when the page reloads on its own', (
    tester,
  ) async {
    await pumpApp(tester);
    await weloop.start();
    platform.controller
      ..restart()
      ..post('ready');
    await settle(tester);
    expect(platform.controller.calls('identify'), hasLength(2));
    expect(tokens, 2);
  });

  testWidgets('a crashed page can be left, then loads again', (tester) async {
    await pumpApp(tester);
    await tapLauncher(tester);
    platform.controller.failMainFrame(errorCode: 2);
    await settle(tester);
    await tester.tap(closeButton());
    await settle(tester);
    await tapLauncher(tester);
    expect(closeButton(), findsNothing);
    expect(platform.controller.loads, 2);
  });

  testWidgets('ignores the "cancelled" error of a replaced load', (
    tester,
  ) async {
    await pumpApp(tester);
    await weloop.start();
    platform.controller.failMainFrame(errorCode: -999);
    expect(errors, isEmpty);
  });

  testWidgets('covers the tab bar of an app with one navigator per tab', (
    tester,
  ) async {
    await pumpApp(
      tester,
      home: Scaffold(
        bottomNavigationBar: const SizedBox(height: 60, child: Text('Tabs')),
        body: Navigator(
          onGenerateRoute: (_) => MaterialPageRoute<void>(
            builder: (_) => Center(
              child: WeloopLauncher(weloop: weloop, tooltip: 'Feedback'),
            ),
          ),
        ),
      ),
    );
    expect(find.text('Tabs').hitTestable(), findsOneWidget);
    await tapLauncher(tester);
    expect(find.text('Tabs').hitTestable(), findsNothing);
  });

  testWidgets('close leaves a panel whose page never loaded', (tester) async {
    platform.page = FakePage.hangs;
    await pumpApp(tester);
    await tapLauncher(tester);
    await weloop.close();
    await settle(tester);
    expect(weloop.isOpen, isFalse);
    expect(closeButton(), findsNothing);
    await tester.pump(loadTimeout); // Lets the timer end.
  });

  testWidgets('the back button goes back in the open widget', (tester) async {
    await pumpPushedPage(tester);
    await tapLauncher(tester);
    await tester.binding.handlePopRoute();
    await settle(tester);
    expect(platform.controller.calls('back'), hasLength(1));
    expect(weloop.isOpen, isTrue);
    expect(find.byType(WebViewWidget), findsOneWidget);

    // Back on the widget's first screen.
    platform.controller.post('close');
    await settle(tester);
    expect(weloop.isOpen, isFalse);
    expect(platform.controller.calls('close'), isEmpty);
    expect(pageBelow(), findsOneWidget);
    expect(errors, isEmpty);
  });

  testWidgets('the back button leaves at once until the widget is open', (
    tester,
  ) async {
    await pumpPushedPage(tester);
    await weloop.start();
    platform.controller.opensAtOnce = false;
    await tapLauncher(tester);
    await tester.binding.handlePopRoute();
    await settle(tester);
    expect(weloop.isOpen, isFalse);
    expect(platform.controller.calls('back'), isEmpty);
    expect(platform.controller.calls('close'), hasLength(1));
    expect(pageBelow(), findsOneWidget);
  });

  testWidgets('the back button leaves a widget that does not answer', (
    tester,
  ) async {
    await pumpPushedPage(tester);
    await tapLauncher(tester);
    platform.controller.scriptError = StateError('The WebView is gone');
    await tester.binding.handlePopRoute();
    await settle(tester);
    expect(weloop.isOpen, isFalse);
    expect(pageBelow(), findsOneWidget);
    expect(errors.first, isA<StateError>());
  });

  testWidgets('the back button leaves a widget too old to go back', (
    tester,
  ) async {
    await pumpPushedPage(tester);
    await tapLauncher(tester);
    platform.controller.hasBack = false;
    await tester.binding.handlePopRoute();
    await settle(tester);
    expect(weloop.isOpen, isFalse);
    expect(platform.controller.calls('back'), isEmpty);
    expect(platform.controller.calls('close'), hasLength(1));
    expect(pageBelow(), findsOneWidget);
    expect(errors, isEmpty);
  });

  testWidgets('a second back leaves a WebView that hangs', (tester) async {
    await pumpPushedPage(tester);
    await tapLauncher(tester);
    final hold = platform.controller.hold = Completer<void>();
    await tester.binding.handlePopRoute();
    await tester.pump(stuckBackDelay);
    expect(weloop.isOpen, isTrue);
    await tester.binding.handlePopRoute();
    await settle(tester);
    expect(weloop.isOpen, isFalse);
    expect(platform.controller.calls('back'), hasLength(1));
    expect(pageBelow(), findsOneWidget);

    hold.complete();
    await settle(tester);
    expect(pageBelow(), findsOneWidget);
  });

  testWidgets('a quick second back on a slow WebView goes back again', (
    tester,
  ) async {
    await pumpPushedPage(tester);
    await tapLauncher(tester);
    final hold = platform.controller.hold = Completer<void>();
    await tester.binding.handlePopRoute();
    await tester.pump(const Duration(milliseconds: 150));
    await tester.binding.handlePopRoute();
    await tester.pump();
    expect(platform.controller.calls('back'), hasLength(2));
    expect(weloop.isOpen, isTrue);

    hold.complete();
    await settle(tester);
    expect(weloop.isOpen, isTrue);
    expect(find.byType(WebViewWidget), findsOneWidget);
    expect(errors, isEmpty);
  });

  testWidgets('a slow back that answered does not count as stuck', (
    tester,
  ) async {
    await pumpPushedPage(tester);
    await tapLauncher(tester);
    final hold = platform.controller.hold = Completer<void>();
    await tester.binding.handlePopRoute();
    await tester.pump(const Duration(milliseconds: 1500));
    hold.complete();
    await tester.pump();

    await tester.binding.handlePopRoute();
    await settle(tester);
    expect(platform.controller.calls('back'), hasLength(2));
    expect(weloop.isOpen, isTrue);
    expect(find.byType(WebViewWidget), findsOneWidget);
  });

  testWidgets('the widget closing during a back call leaves no timer', (
    tester,
  ) async {
    await pumpPushedPage(tester);
    await tapLauncher(tester);
    platform.controller.hold = Completer<void>();
    await tester.binding.handlePopRoute();
    await tester.pump(const Duration(milliseconds: 200));
    platform.controller.post('close');
    // Under `stuckBackDelay` in all: the back call's timer has not run.
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(weloop.isOpen, isFalse);
    expect(find.byType(WebViewWidget), findsNothing);
    expect(pageBelow(), findsOneWidget);
  });

  testWidgets('the back button still goes back while signing in again', (
    tester,
  ) async {
    await pumpApp(tester);
    await tapLauncher(tester);
    platform.controller.post('identify-error', tokenRefused);
    await settle(tester);
    final token = Completer<String>();
    provideToken = () => token.future;
    unawaited(weloop.start());
    await settle(tester);

    await tester.binding.handlePopRoute();
    await settle(tester);
    expect(platform.controller.calls('back'), hasLength(1));
    expect(weloop.isOpen, isTrue);

    token.complete('second');
    await settle(tester);
    expect(platform.controller.calls('identify'), hasLength(2));
    expect(weloop.isOpen, isTrue);
  });

  testWidgets('the widget closing leaves the page below', (tester) async {
    await pumpPushedPage(tester);
    await tapLauncher(tester);
    platform.controller.post('close');
    await settle(tester);
    expect(weloop.isOpen, isFalse);
    expect(pageBelow(), findsOneWidget);
  });

  testWidgets('the close button leaves the page below', (tester) async {
    await pumpPushedPage(tester);
    await weloop.start();
    platform.controller.opensAtOnce = false;
    await tapLauncher(tester);
    await tester.tap(closeButton());
    await settle(tester);
    expect(weloop.isOpen, isFalse);
    expect(platform.controller.calls('close'), hasLength(1));
    expect(pageBelow(), findsOneWidget);
  });

  testWidgets('opens again while the last panel slides out', (tester) async {
    await pumpApp(tester);
    await tapLauncher(tester);
    platform.controller.post('close');
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(weloop.isOpen, isFalse);
    expect(find.byType(WebViewWidget), findsOneWidget);
    await tapLauncher(tester);
    expect(tester.takeException(), isNull);
    expect(weloop.isOpen, isTrue);
    expect(find.byType(WebViewWidget), findsOneWidget);
  });

  testWidgets('opens again in an app that replaced its whole tree', (
    tester,
  ) async {
    await pumpApp(tester);
    await tapLauncher(tester);
    await tester.pumpWidget(const SizedBox.shrink());
    await pumpApp(tester);
    expect(weloop.isOpen, isFalse);
    await tapLauncher(tester);
    expect(weloop.isOpen, isTrue);
    expect(find.byType(WebViewWidget), findsOneWidget);
  });

  testWidgets('the widget closing under another route removes only the panel', (
    tester,
  ) async {
    await pumpApp(tester);
    await tapLauncher(tester);
    unawaited(
      tester
          .state<NavigatorState>(find.byType(Navigator))
          .push(MaterialPageRoute<void>(builder: (_) => const Text('Over'))),
    );
    await settle(tester);

    platform.controller.post('close');
    await settle(tester);
    expect(weloop.isOpen, isFalse);
    expect(find.byType(WebViewWidget), findsNothing);
    expect(find.text('Over'), findsOneWidget);
  });

  testWidgets('reset while the page loads asks for no new token', (
    tester,
  ) async {
    platform.page = FakePage.hangs;
    await pumpApp(tester);
    await tapLauncher(tester);
    platform.page = FakePage.widget;
    await weloop.reset();
    await settle(tester);
    expect(weloop.isOpen, isFalse);
    expect(platform.controllers, hasLength(1));
    expect(tokens, 0);
  });

  testWidgets('reset while the token is fetched drops that token', (
    tester,
  ) async {
    final slow = Completer<String>();
    provideToken = () {
      tokens++;
      return slow.future;
    };
    await pumpApp(tester);
    await tapLauncher(tester);
    await weloop.reset();
    slow.complete('signed-out-user');
    await settle(tester);
    expect(platform.controllers, hasLength(1));
    expect(platform.controller.calls('identify'), isEmpty);
    expect(tokens, 1);
  });

  testWidgets('reset right after start asks for no token', (tester) async {
    final started = weloop.start();
    final reset = weloop.reset();
    await settle(tester);
    await Future.wait([started, reset]);
    expect(platform.controllers, hasLength(1));
    expect(tokens, 0);
  });

  testWidgets('reset then start signs in on a new page', (tester) async {
    await pumpApp(tester);
    await weloop.start();
    await weloop.reset();
    await weloop.start();
    expect(platform.controllers, hasLength(2));
    expect(tokens, 2);
    expect(errors, isEmpty);
  });
}
