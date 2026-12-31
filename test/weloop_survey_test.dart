import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:webview_flutter/webview_flutter.dart' show WebViewWidget;
import 'package:webview_flutter_platform_interface/webview_flutter_platform_interface.dart'
    show WebViewPlatform;
import 'package:weloop_flutter/src/weloop.dart' show answerTimeout;
import 'package:weloop_flutter/src/weloop_survey_sheet.dart';
import 'package:weloop_flutter/weloop_flutter.dart';

import 'fake_webview.dart';

void main() {
  late FakeWebViewPlatform platform;
  late Weloop weloop;
  late List<WeloopEvent> events;
  late List<Object> errors;
  late int orders;
  late int tokens;
  Completer<String>? heldToken;

  setUp(() {
    platform = FakeWebViewPlatform();
    WebViewPlatform.instance = platform;
    events = [];
    errors = [];
    orders = 0;
    tokens = 0;
    heldToken = null;
    weloop = Weloop(
      projectId: 'p',
      tokenProvider: () {
        tokens++;
        return heldToken?.future ?? Future.value('token');
      },
    );
    weloop.events.listen(events.add, onError: errors.add);
  });

  tearDown(() => weloop.dispose());

  Iterable<WeloopEvent> surveys() =>
      events.where((event) => event.name == 'survey');

  Finder card() => find.byType(WebViewWidget);

  // The app's page, over an earlier one, so that a back too many shows.
  Finder page() => find.text('Order');

  void usePhone(WidgetTester tester) {
    tester.view
      ..devicePixelRatio = 1
      ..physicalSize = const Size(390, 844)
      ..padding = const FakeViewPadding(top: 47, bottom: 34)
      ..viewPadding = const FakeViewPadding(top: 47, bottom: 34);
    addTearDown(tester.view.reset);
  }

  NavigatorState navigator(WidgetTester tester) =>
      tester.state<NavigatorState>(find.byType(Navigator).first);

  // Signs in, with one survey due, in an app two pages deep.
  Future<void> pumpApp(WidgetTester tester) async {
    usePhone(tester);
    await tester.pumpWidget(const MaterialApp(home: Text('First page')));
    unawaited(
      navigator(tester).push(
        MaterialPageRoute<void>(
          builder: (_) => Scaffold(
            body: ListView(
              children: [
                const SizedBox(height: 100),
                TextButton(
                  onPressed: () => orders++,
                  child: const Text('Order'),
                ),
                const TextField(),
              ],
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await weloop.start();
    platform.controller.deliverSurvey('s1');
  }

  // Calls `showSurvey` as the app does. What it returns, once it has.
  List<bool> showSurvey(WidgetTester tester, [String id = 's1']) {
    final results = <bool>[];
    unawaited(weloop.showSurvey(tester.element(page()), id).then(results.add));
    return results;
  }

  group('a due survey', () {
    testWidgets('comes as an event, with its ID and kind', (tester) async {
      await weloop.start();
      platform.controller.deliverSurvey('s1', kind: 'csat');
      await tester.pump();
      expect(surveys(), const [
        WeloopEvent('survey', {'id': 's1', 'kind': 'csat'}),
      ]);
    });

    testWidgets('comes again when the page reloads on its own', (tester) async {
      await weloop.start();
      platform.controller
        ..restart()
        ..post('ready');
      await tester.pump();
      platform.controller.deliverSurvey('s1');
      await tester.pump();
      expect(surveys(), hasLength(1));
    });

    testWidgets('comes when it can be shown, not before the sign-in', (
      tester,
    ) async {
      usePhone(tester);
      await tester.pumpWidget(const MaterialApp(home: Text('Order')));
      final context = tester.element(page());
      weloop.events.listen((event) {
        if (event case WeloopEvent(
          name: 'survey',
          payload: {'id': final String id},
        )) {
          unawaited(weloop.showSurvey(context, id));
        }
      });
      heldToken = Completer();
      unawaited(weloop.start());
      await tester.pump();
      // The page remembers the user from the last run of the app.
      platform.controller.deliverSurvey('s1');
      await tester.pumpAndSettle();
      expect(surveys(), isEmpty);

      heldToken!.complete('token');
      await tester.pumpAndSettle();
      expect(surveys(), hasLength(1));
      expect(card(), findsOneWidget);
    });

    testWidgets('does not come after reset', (tester) async {
      heldToken = Completer();
      unawaited(weloop.start());
      await tester.pump();
      platform.controller.deliverSurvey('s1');
      await weloop.reset();
      heldToken!.complete('token');
      await tester.pump();
      expect(surveys(), isEmpty);
    });

    testWidgets('is lost on a page that refuses the script, not the sign-in', (
      tester,
    ) async {
      final started = weloop.start();
      platform.controller.surveyScriptError = StateError('ResizeObserver');
      await started;
      await tester.pump(); // Delivers the stream's error.
      expect(errors, [isA<StateError>()]);
      expect(platform.controller.calls('identify'), hasLength(1));
    });
  });

  group('showSurvey', () {
    testWidgets('opens a sheet as tall as the card', (tester) async {
      await pumpApp(tester);
      final results = showSurvey(tester);
      await tester.pumpAndSettle();
      // 34 is the phone's home indicator.
      expect(tester.getRect(card()), const Rect.fromLTRB(0, 510, 390, 810));
      expect(results, isEmpty, reason: 'the sheet is still up');

      platform.controller.closeCard();
      await tester.pumpAndSettle();
      expect(results, [true]);
      expect(card(), findsNothing);
      expect(page(), findsOneWidget);
      expect(platform.controller.refusedSurveys, isEmpty);
      expect(platform.controller.surveyCalls, ['show']);
      expect(errors, isEmpty);
    });

    testWidgets('leaves the screen below alone while the card loads', (
      tester,
    ) async {
      await pumpApp(tester);
      platform.controller.cardHeight = null;
      showSurvey(tester);
      await tester.pumpAndSettle();
      // In the window, or iOS puts the page to sleep, and at its real width.
      expect(tester.getRect(card()).topLeft, const Offset(0, 844));
      expect(tester.getSize(card()).width, 390);
      await tester.tap(page());
      expect(orders, 1);

      platform.controller.resizeCard(200);
      await tester.pumpAndSettle();
      expect(tester.getSize(card()), const Size(390, 200));
    });

    testWidgets('moves the WebView without making another', (tester) async {
      await pumpApp(tester);
      showSurvey(tester);
      await tester.pumpAndSettle();
      expect(platform.controller.views, 1);
      expect(platform.controller.loads, 1);
    });

    testWidgets('covers the tab bar of an app with one navigator per tab', (
      tester,
    ) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Column(
            children: [
              Expanded(
                child: Navigator(
                  onGenerateRoute: (_) => MaterialPageRoute<void>(
                    builder: (_) => const Text('Order'),
                  ),
                ),
              ),
              const SizedBox(height: 80, child: Text('Tabs')),
            ],
          ),
        ),
      );
      await weloop.start();
      platform.controller.deliverSurvey('s1');
      showSurvey(tester);
      await tester.pumpAndSettle();
      expect(tester.getRect(card()).bottom, 600);
    });

    testWidgets('completes once the sheet is off the screen', (tester) async {
      await pumpApp(tester);
      final results = showSurvey(tester);
      await tester.pumpAndSettle();
      await tester.tapAt(const Offset(195, 200));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      expect(card(), findsOneWidget);
      expect(results, isEmpty);
      await tester.pumpAndSettle();
      expect(results, [true]);
    });

    testWidgets('can be called again as soon as it gives up', (tester) async {
      await pumpApp(tester);
      platform.controller.cardHeight = null;
      final context = tester.element(page());
      unawaited(
        weloop
            .showSurvey(context, 's1')
            .then((_) => weloop.showSurvey(context, 's1')),
      );
      await tester.pumpAndSettle();
      unawaited(weloop.close());
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      platform.controller.resizeCard(300);
      await tester.pumpAndSettle();
      expect(card(), findsOneWidget);
    });

    testWidgets('can be called again after a close before its first frame', (
      tester,
    ) async {
      await pumpApp(tester);
      platform.controller.cardHeight = null;
      final context = tester.element(page());
      unawaited(
        weloop
            .showSurvey(context, 's1')
            .then((_) => weloop.showSurvey(context, 's1')),
      );
      await tester.pumpAndSettle();
      platform.controller.resizeCard(300);
      await tester.idle();
      unawaited(weloop.close());
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      platform.controller.resizeCard(300);
      await tester.pumpAndSettle();
      expect(card(), findsOneWidget);
    });

    testWidgets('gives up on a card that does not load', (tester) async {
      await pumpApp(tester);
      platform.controller.cardHeight = null;
      final results = showSurvey(tester);
      await tester.pump(cardTimeout - const Duration(milliseconds: 1));
      expect(results, isEmpty);
      await tester.pump(const Duration(milliseconds: 1));
      await tester.pumpAndSettle();
      expect(results, [false]);
      expect(card(), findsNothing);
      expect(platform.controller.shownSurvey, isNull);
      expect(platform.controller.refusedSurveys, isEmpty);
    });

    testWidgets('gives up on a page that does not answer', (tester) async {
      await pumpApp(tester);
      platform.controller.scriptError = StateError('The WebView is gone');
      final results = showSurvey(tester);
      await tester.pumpAndSettle();
      expect(results, [false]);
      expect(card(), findsNothing);
      expect(errors, [isA<StateError>()]);
    });

    testWidgets('gives up when the user has left the screen', (tester) async {
      await pumpApp(tester);
      platform.controller.cardHeight = null;
      final results = showSurvey(tester);
      await tester.pumpAndSettle();
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.text('First page'), findsOneWidget);

      platform.controller.resizeCard(300);
      await tester.pumpAndSettle();
      expect(results, [false]);
      expect(card(), findsNothing);
      expect(platform.controller.shownSurvey, isNull);
      expect(platform.controller.refusedSurveys, isEmpty);
    });

    testWidgets('gives up when the user is typing', (tester) async {
      await pumpApp(tester);
      platform.controller.cardHeight = null;
      final results = showSurvey(tester);
      await tester.pumpAndSettle();
      await tester.showKeyboard(find.byType(TextField));
      tester.view.viewInsets = const FakeViewPadding(bottom: 300);
      await tester.pumpAndSettle();

      platform.controller.resizeCard(300);
      await tester.pumpAndSettle();
      expect(results, [false]);
      expect(card(), findsNothing);
      expect(tester.testTextInput.isVisible, isTrue);
      expect(platform.controller.refusedSurveys, isEmpty);
    });

    testWidgets('has nothing to show for a survey the page does not have', (
      tester,
    ) async {
      await pumpApp(tester);
      final results = showSurvey(tester, 'other');
      await tester.pumpAndSettle();
      expect(results, [false]);
      expect(card(), findsNothing);
    });

    testWidgets('shows one survey at a time', (tester) async {
      await pumpApp(tester);
      platform.controller.deliverSurvey('s2');
      final first = showSurvey(tester);
      final second = showSurvey(tester, 's2');
      await tester.pumpAndSettle();
      expect(second, [false]);
      expect(platform.controller.shownSurvey, 's1');
      platform.controller.closeCard();
      await tester.pumpAndSettle();
      expect(first, [true]);

      showSurvey(tester, 's2');
      await tester.pumpAndSettle();
      expect(platform.controller.shownSurvey, 's2');
      expect(card(), findsOneWidget);
    });

    testWidgets('shows nothing before the page has loaded', (tester) async {
      usePhone(tester);
      await tester.pumpWidget(
        const MaterialApp(home: Scaffold(body: Text('Order'))),
      );
      final results = showSurvey(tester);
      await tester.pumpAndSettle();
      expect(results, [false]);
      expect(platform.controllers, isEmpty);
    });

    testWidgets('shows nothing over the open panel', (tester) async {
      await pumpApp(tester);
      unawaited(weloop.open(tester.element(page())));
      await tester.pumpAndSettle();
      final results = <bool>[];
      unawaited(
        weloop.showSurvey(navigator(tester).context, 's1').then(results.add),
      );
      await tester.pumpAndSettle();
      expect(results, [false]);
      expect(platform.controller.surveyCalls, isEmpty);
    });

    testWidgets('waits for the panel to leave the screen', (tester) async {
      await pumpApp(tester);
      unawaited(weloop.open(tester.element(page())));
      await tester.pumpAndSettle();
      platform.controller.post('close');
      await tester.pump(); // The panel slides out.
      await tester.pump(const Duration(milliseconds: 50));
      expect(weloop.isOpen, isFalse);
      showSurvey(tester);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(tester.getSize(card()), const Size(390, 300));
    });

    testWidgets('loads nothing when close comes first', (tester) async {
      await pumpApp(tester);
      unawaited(weloop.open(tester.element(page())));
      await tester.pumpAndSettle();
      platform.controller.post('close');
      await tester.pump(); // The panel slides out.
      await tester.pump(const Duration(milliseconds: 50));
      final results = showSurvey(tester);
      unawaited(weloop.close());
      await tester.pumpAndSettle();
      expect(results, [false]);
      expect(
        platform.controller.surveyCalls,
        isEmpty,
        reason: 'a card that loads counts a view',
      );
    });
  });

  group('the user refuses the survey', () {
    testWidgets('by a tap beside the sheet', (tester) async {
      await pumpApp(tester);
      final results = showSurvey(tester);
      await tester.pumpAndSettle();
      await tester.tapAt(const Offset(195, 200));
      await tester.pumpAndSettle();
      expect(results, [true]);
      expect(card(), findsNothing);
      expect(page(), findsOneWidget);
      expect(orders, 0);
      expect(platform.controller.refusedSurveys, ['s1']);
      expect(platform.controller.surveyCalls, ['show', 'dismiss']);
    });

    testWidgets('by the back button', (tester) async {
      await pumpApp(tester);
      final results = showSurvey(tester);
      await tester.pumpAndSettle();
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(results, [true]);
      expect(card(), findsNothing);
      expect(page(), findsOneWidget);
      expect(platform.controller.refusedSurveys, ['s1']);
      expect(platform.controller.surveyCalls, ['show', 'dismiss']);
    });

    testWidgets('not by a tap as the sheet comes in', (tester) async {
      await pumpApp(tester);
      showSurvey(tester);
      await tester.pump(); // Loads the card.
      await tester.pump(); // Opens the sheet.
      await tester.pump(const Duration(milliseconds: 50));
      expect(tester.getRect(card()).top, greaterThan(510));
      // Meant for the button, which the sheet has just covered.
      await tester.tapAt(tester.getCenter(page()));
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(platform.controller.refusedSurveys, isEmpty);
      expect(tester.getRect(card()).top, 510);
    });
  });

  group('the survey stays due', () {
    // Shows the survey, runs [leave], and expects it can be shown again.
    void staysDueAfter(
      String cause,
      FutureOr<void> Function(WidgetTester tester) leave,
    ) => testWidgets('after $cause', (tester) async {
      await pumpApp(tester);
      final results = showSurvey(tester);
      await tester.pumpAndSettle();
      await leave(tester);
      await tester.pumpAndSettle();
      expect(results, [true]);
      expect(card(), findsNothing);
      expect(platform.controller.shownSurvey, isNull);
      expect(platform.controller.refusedSurveys, isEmpty);

      // From the page the app is on now.
      unawaited(weloop.showSurvey(navigator(tester).context, 's1'));
      await tester.pumpAndSettle();
      expect(card(), findsOneWidget);
      expect(errors, isEmpty);
    });

    staysDueAfter('close', (_) => weloop.close());

    // As an app that opens the panel, then goes to another screen at once.
    staysDueAfter('open then close, without the panel', (tester) {
      unawaited(weloop.open(tester.element(page())));
      return weloop.close();
    });

    testWidgets('after close, from the change of route itself', (tester) async {
      usePhone(tester);
      await tester.pumpWidget(
        MaterialApp(
          navigatorObservers: [_OnPagePush(weloop.close)],
          home: const Text('Order'),
        ),
      );
      await weloop.start();
      platform.controller.deliverSurvey('s1');
      final results = showSurvey(tester);
      await tester.pumpAndSettle();
      unawaited(
        navigator(
          tester,
        ).push(MaterialPageRoute<void>(builder: (_) => const Text('Details'))),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(results, [true]);
      expect(find.text('Details'), findsOneWidget);
      expect(card(), findsNothing);
      expect(platform.controller.refusedSurveys, isEmpty);
    });

    // As an app that closes its own page once a request is done.
    staysDueAfter(
      'the app popped the sheet',
      (tester) => navigator(tester).pop(),
    );

    staysDueAfter(
      'the app went to another screen',
      (tester) => unawaited(
        navigator(tester).pushAndRemoveUntil(
          MaterialPageRoute<void>(builder: (_) => const Text('Sign in')),
          (_) => false,
        ),
      ),
    );

    testWidgets('after open, which shows the panel instead', (tester) async {
      await pumpApp(tester);
      final results = showSurvey(tester);
      await tester.pumpAndSettle();
      // Twice, as a user who taps twice.
      for (var tap = 0; tap < 2; tap++) {
        unawaited(
          weloop.open(
            tester.element(page()),
            screen: WeloopScreen.feedback,
            message: 'Hi',
            tags: ['a'],
          ),
        );
      }
      await tester.pumpAndSettle();
      const call =
          'weloop("open", '
          '{"view":"feedback","prefill":{"message":"Hi","tags":["a"]}});';
      expect(platform.controller.calls('open'), [call, call]);
      expect(tester.takeException(), isNull);
      expect(results, [true]);
      expect(weloop.isOpen, isTrue);
      expect(card(), findsOneWidget);
      expect(tester.getSize(card()).height, 844 - 47 - 34);
      expect(platform.controller.surveyCalls, ['show', 'hide']);
      expect(platform.controller.refusedSurveys, isEmpty);

      platform.controller.post('close');
      await tester.pumpAndSettle();
      expect(card(), findsNothing, reason: 'one panel, not two');
    });

    testWidgets('after open while the card loads', (tester) async {
      await pumpApp(tester);
      platform.controller.cardHeight = null;
      final results = showSurvey(tester);
      await tester.pumpAndSettle();
      unawaited(weloop.open(tester.element(page())));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(results, [false]);
      expect(weloop.isOpen, isTrue);
      expect(platform.controller.shownSurvey, isNull);
    });
  });

  group('open while the sheet slides out', () {
    // Calls `open` as the sheet leaves, then [act]. What `open` completes with.
    Future<List<void>> openThen(
      WidgetTester tester, [
      FutureOr<void> Function()? act,
    ]) async {
      await pumpApp(tester);
      showSurvey(tester);
      await tester.pumpAndSettle();
      await tester.tapAt(const Offset(195, 200));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      final opened = <void>[];
      unawaited(weloop.open(tester.element(page())).then(opened.add));
      await act?.call();
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      return opened;
    }

    testWidgets('waits for it', (tester) async {
      final opened = await openThen(tester);
      expect(weloop.isOpen, isTrue);
      expect(card(), findsOneWidget);
      expect(opened, isEmpty);
    });

    testWidgets('gives up after dispose', (tester) async {
      final opened = await openThen(tester, () => weloop.dispose());
      expect(card(), findsNothing);
      expect(opened, hasLength(1));
      weloop = Weloop(projectId: 'p', tokenProvider: () async => 'token');
    });

    testWidgets('gives up when the app replaces its whole tree', (
      tester,
    ) async {
      final opened = await openThen(
        tester,
        () => tester.pumpWidget(
          MaterialApp(key: UniqueKey(), home: const Text('Sign in')),
        ),
      );
      expect(weloop.isOpen, isFalse);
      expect(opened, hasLength(1));
    });
  });

  group('the sheet leaves with its page', () {
    testWidgets('on reset', (tester) async {
      await pumpApp(tester);
      final results = showSurvey(tester);
      await tester.pumpAndSettle();
      await weloop.reset();
      await tester.pumpAndSettle();
      expect(results, [true]);
      expect(card(), findsNothing);
      expect(platform.controller.surveyCalls, ['show']);
      expect(errors, isEmpty);
    });

    testWidgets('on reset, and no panel signs the user back in', (
      tester,
    ) async {
      await pumpApp(tester);
      showSurvey(tester);
      await tester.pumpAndSettle();
      unawaited(weloop.open(tester.element(page())));
      await weloop.reset();
      await tester.pumpAndSettle();
      expect(weloop.isOpen, isFalse);
      expect(tokens, 1);

      // The next one is for the next user.
      unawaited(weloop.open(tester.element(page())));
      await tester.pumpAndSettle();
      expect(weloop.isOpen, isTrue);
    });

    testWidgets('when the page crashes', (tester) async {
      await pumpApp(tester);
      final results = showSurvey(tester);
      await tester.pumpAndSettle();
      platform.controller.failMainFrame(errorCode: 2);
      await tester.pumpAndSettle();
      expect(results, [true]);
      expect(card(), findsNothing);
      expect(errors, hasLength(1), reason: 'the crash, and nothing more');
    });

    testWidgets('when the page reloads on its own', (tester) async {
      await pumpApp(tester);
      platform.controller.cardHeight = null;
      final results = showSurvey(tester);
      await tester.pumpAndSettle();
      platform.controller
        ..restart()
        ..post('ready');
      await tester.pumpAndSettle();
      expect(results, [false]);
      expect(card(), findsNothing);
      expect(platform.controller.surveyCalls, ['show']);
      expect(errors, isEmpty);
    });

    testWidgets('on dispose, from the dispose of the app screen', (
      tester,
    ) async {
      usePhone(tester);
      final own = Weloop(projectId: 'p', tokenProvider: () async => 'token');
      final isSignedIn = ValueNotifier(true);
      addTearDown(isSignedIn.dispose);
      await tester.pumpWidget(
        MaterialApp(
          home: ValueListenableBuilder<bool>(
            valueListenable: isSignedIn,
            builder: (_, isSignedIn, _) => isSignedIn
                ? _OnDispose(own.dispose, child: const Text('Order'))
                : const Text('Sign in'),
          ),
        ),
      );
      await own.start();
      platform.controller.deliverSurvey('s1');
      final results = <bool>[];
      unawaited(own.showSurvey(tester.element(page()), 's1').then(results.add));
      await tester.pumpAndSettle();
      expect(card(), findsOneWidget);

      isSignedIn.value = false;
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(results, [true]);
      expect(card(), findsNothing);
      expect(find.text('Sign in'), findsOneWidget);
    });
  });

  testWidgets('a card that closes under another page takes only its sheet', (
    tester,
  ) async {
    await pumpApp(tester);
    final results = showSurvey(tester);
    await tester.pumpAndSettle();
    unawaited(
      navigator(tester)
          .push(MaterialPageRoute<void>(builder: (_) => const Text('Over'))),
    );
    await tester.pumpAndSettle();
    platform.controller.closeCard();
    await tester.pumpAndSettle();
    expect(results, [true]);
    expect(find.text('Over'), findsOneWidget);
    navigator(tester).pop();
    await tester.pumpAndSettle();
    expect(card(), findsNothing);
    expect(page(), findsOneWidget);
  });

  testWidgets('ignores the card of another survey', (tester) async {
    await pumpApp(tester);
    final results = showSurvey(tester);
    await tester.pumpAndSettle();
    platform.controller
      ..post('survey-card', {'id': 's0', 'height': 100})
      ..post('survey-card', {'id': 's0', 'height': null});
    await tester.pumpAndSettle();
    expect(results, isEmpty);
    expect(tester.getSize(card()), const Size(390, 300));
  });

  group('the size of the sheet', () {
    testWidgets('follows the card', (tester) async {
      await pumpApp(tester);
      showSurvey(tester);
      await tester.pumpAndSettle();
      platform.controller.resizeCard(420);
      await tester.pumpAndSettle();
      expect(tester.getRect(card()), const Rect.fromLTRB(0, 390, 390, 810));
    });

    testWidgets('leaves a strip to tap above a long card', (tester) async {
      await pumpApp(tester);
      platform.controller.cardHeight = 3000;
      showSurvey(tester);
      await tester.pumpAndSettle();
      expect(tester.getRect(card()).top, 47 + sheetWayOut);
      expect(tester.getRect(card()).bottom, 844 - 34);

      // The keyboard takes room from the card, not from the strip.
      tester.view.viewInsets = const FakeViewPadding(bottom: 336);
      await tester.pumpAndSettle();
      expect(tester.getRect(card()).top, 47 + sheetWayOut);
      expect(tester.getRect(card()).bottom, 844 - 336);

      await tester.tapAt(const Offset(195, 60));
      await tester.pumpAndSettle();
      expect(card(), findsNothing);
    });

    testWidgets('fits a screen with no room left', (tester) async {
      await pumpApp(tester);
      showSurvey(tester);
      await tester.pumpAndSettle();
      // A phone on its side, with the keyboard up.
      tester.view
        ..physicalSize = const Size(667, 320)
        ..viewInsets = const FakeViewPadding(bottom: 280);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(tester.getSize(card()).height, 0);
    });

    testWidgets('stays that of a phone on a tablet', (tester) async {
      await pumpApp(tester);
      tester.view.physicalSize = const Size(1024, 1366);
      await tester.pumpAndSettle();
      platform.controller.cardHeight = null;
      showSurvey(tester);
      await tester.pumpAndSettle();
      final loading = tester.getSize(card()).width;
      platform.controller.resizeCard(300);
      await tester.pumpAndSettle();
      expect(tester.getRect(card()).left, 192);
      expect(tester.getSize(card()).width, 640);
      expect(loading, 640, reason: 'the height depends on the width');
    });
  });

  group('a page out of the window', () {
    const iOS = TargetPlatformVariant({TargetPlatform.iOS});

    testWidgets('hears a late answer to a trigger on iOS', (tester) async {
      await weloop.start();
      await tester.pump(const Duration(minutes: 2));
      platform.controller.sleeps = true;
      await weloop.triggerSurvey('order');
      await tester.pump(const Duration(seconds: 25));
      platform.controller.deliverSurvey('s1');
      await tester.pump();
      expect(surveys(), hasLength(1));
      await tester.pump(const Duration(minutes: 2)); // Lets the timers end.
    }, variant: iOS);

    testWidgets('hears a late answer to the sign-in on iOS', (tester) async {
      final started = weloop.start();
      platform.controller.sleeps = true;
      await started;
      await tester.pump(const Duration(seconds: 25));
      platform.controller.post('unread', {'count': 2});
      await tester.pump();
      expect(weloop.unreadCount.value, 2);
      await tester.pump(const Duration(minutes: 2)); // Lets the timers end.
    }, variant: iOS);

    testWidgets('is left to sleep once no answer can come', (tester) async {
      await weloop.start();
      await weloop.triggerSurvey('order');
      await tester.pump(answerTimeout + const Duration(seconds: 1));
      final calls = platform.controller.scripts.length;
      await tester.pump(const Duration(minutes: 2));
      expect(platform.controller.scripts, hasLength(calls));
    }, variant: iOS);

    testWidgets('is left alone after reset', (tester) async {
      await weloop.start();
      await weloop.triggerSurvey('order');
      await weloop.reset();
      final calls = platform.controller.received;
      await tester.pump(const Duration(minutes: 2));
      expect(platform.controller.received, calls);
    }, variant: iOS);

    testWidgets('reports nothing once it is gone', (tester) async {
      await weloop.start();
      platform.controller.scriptError = StateError('The WebView is gone');
      await tester.pump(const Duration(minutes: 2));
      expect(tester.takeException(), isNull);
      expect(errors, isEmpty);
    }, variant: iOS);

    testWidgets('needs no call on Android, where it does not sleep', (
      tester,
    ) async {
      await weloop.start();
      await weloop.triggerSurvey('order');
      final calls = platform.controller.scripts.length;
      await tester.pump(const Duration(minutes: 2));
      expect(platform.controller.scripts, hasLength(calls));
    });
  });

  // The color of the sheet, around the card.
  Color background(WidgetTester tester) => tester
      .widgetList<ColoredBox>(
        find.ancestor(of: card(), matching: find.byType(ColoredBox)),
      )
      .first
      .color;

  testWidgets('the sheet is dark on a dark device', (tester) async {
    await pumpApp(tester);
    showSurvey(tester);
    await tester.pumpAndSettle();
    expect(background(tester), const Color(0xFFFFFFFF));
    tester.platformDispatcher.platformBrightnessTestValue = Brightness.dark;
    addTearDown(tester.platformDispatcher.clearPlatformBrightnessTestValue);
    await tester.pumpAndSettle();
    expect(background(tester), const Color(0xFF14141F));
  });

  testWidgets('the sheet takes the color and the label of the app', (
    tester,
  ) async {
    weloop.dispose();
    weloop = Weloop(
      projectId: 'p',
      tokenProvider: () async => 'token',
      closeLabel: 'Fermer',
      backgroundColor: const Color(0xFF123456),
    );
    await pumpApp(tester);
    showSurvey(tester);
    await tester.pumpAndSettle();
    expect(background(tester), const Color(0xFF123456));
    expect(find.bySemanticsLabel('Fermer'), findsOneWidget);
  });
}

class _OnPagePush extends NavigatorObserver {
  _OnPagePush(this.onPush);

  final VoidCallback onPush;

  @override
  void didPush(Route<Object?> route, Route<Object?>? previousRoute) {
    if (route is PageRoute<Object?>) {
      onPush();
    }
  }
}

class _OnDispose extends StatefulWidget {
  const _OnDispose(this.onDispose, {required this.child});

  final VoidCallback onDispose;
  final Widget child;

  @override
  State<_OnDispose> createState() => _OnDisposeState();
}

class _OnDisposeState extends State<_OnDispose> {
  @override
  void dispose() {
    widget.onDispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
