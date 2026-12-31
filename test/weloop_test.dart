import 'dart:convert';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:weloop_flutter/src/weloop.dart';
import 'package:weloop_flutter/weloop_flutter.dart';

Weloop _weloop() =>
    Weloop(projectId: 'abcdefghijkl', tokenProvider: () async => 't');

void main() {
  group('weloopCallScript', () {
    test('embeds every argument as an escaped literal', () {
      const hostile = 'abc"); alert(1); ("\n ';
      final script = weloopCallScript('identify', [
        {'token': hostile},
      ]);
      expect(script, 'weloop("identify", ${jsonEncode({'token': hostile})});');
      expect(script, isNot(contains('alert(1); ("\n')));
      expect(
        weloopSurveyCallScript('show', ['"); steal("']),
        r'weloopNativeSurveys.show("\"); steal(\"");',
      );
    });

    test('calls with no arguments', () {
      expect(weloopCallScript('close', []), 'weloop("close");');
    });
  });

  group('openOptions', () {
    test('drops what is empty', () {
      expect(openOptions(null, '', const []), isEmpty);
    });

    test('maps the screen and the prefill', () {
      expect(openOptions(WeloopScreen.feedback, 'Hi', ['bug']), {
        'view': 'feedback',
        'prefill': {
          'message': 'Hi',
          'tags': ['bug'],
        },
      });
    });
  });

  group('parseWeloopEvent', () {
    test('reads an event', () {
      expect(
        parseWeloopEvent('{"event":"submit","payload":{"feedbackId":"f1"}}'),
        const WeloopEvent('submit', {'feedbackId': 'f1'}),
      );
    });

    test('ignores anything else', () {
      expect(parseWeloopEvent('not json'), isNull);
      expect(parseWeloopEvent('[1]'), isNull);
      expect(parseWeloopEvent('{"event":""}'), isNull);
      expect(parseWeloopEvent('{"event":42}'), isNull);
    });
  });

  group('isWeloopHostPage', () {
    final host = Uri.parse('https://js.weloop.ai/v1/abc/host.html');

    test('accepts the host page, with or without a query or fragment', () {
      expect(isWeloopHostPage(host, host), isTrue);
      expect(
        isWeloopHostPage(Uri.parse('$host?a=1#weloop=feedback'), host),
        isTrue,
      );
    });

    test('rejects other pages, origins and look-alikes', () {
      for (final url in [
        'https://js.weloop.ai/v1/other/host.html',
        'https://js.weloop.ai/v1/abc/widget.js',
        'http://js.weloop.ai/v1/abc/host.html',
        'https://js.weloop.ai:8443/v1/abc/host.html',
        'https://js.weloop.ai.example.com/v1/abc/host.html',
        'https://example.com/v1/abc/host.html',
      ]) {
        expect(isWeloopHostPage(Uri.parse(url), host), isFalse, reason: url);
      }
    });
  });

  test('builds the host page URL', () {
    expect(
      _weloop().hostUrl.toString(),
      'https://js.weloop.ai/v1/abcdefghijkl/host.html',
    );
    expect(
      Weloop(
        projectId: 'p',
        tokenProvider: () async => 't',
        scriptOrigin: Uri.parse('https://weloop.example.com'),
      ).hostUrl.toString(),
      'https://weloop.example.com/v1/p/host.html',
    );
  });

  test('tracks the unread count and forwards events', () async {
    final weloop = _weloop();
    final events = <WeloopEvent>[];
    weloop.events.listen(events.add);
    weloop
      ..handleMessage('{"event":"unread","payload":{"count":3}}')
      ..handleMessage('{"event":"unread","payload":"bad"}')
      ..handleMessage('garbage');
    await Future<void>.delayed(Duration.zero);
    expect(weloop.unreadCount.value, 3);
    expect(events.map((event) => event.name), ['unread', 'unread']);
  });

  test('keeps the height of a survey card to itself', () async {
    final weloop = _weloop();
    final events = <WeloopEvent>[];
    weloop.events.listen(events.add);
    weloop
      ..handleMessage(
        '{"event":"survey-card","payload":{"id":"s1","height":312}}',
      )
      ..handleMessage('{"event":"survey-card","payload":"bad"}');
    await Future<void>.delayed(Duration.zero);
    expect(events, isEmpty);
  });

  testWidgets('the launcher shows the unread badge', (tester) async {
    final weloop = _weloop();
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          floatingActionButton: WeloopLauncher(
            weloop: weloop,
            tooltip: 'Feedback',
          ),
        ),
      ),
    );
    expect(find.text('2'), findsNothing);
    weloop.handleMessage('{"event":"unread","payload":{"count":2}}');
    await tester.pump();
    expect(find.text('2'), findsOneWidget);
    expect(find.bySemanticsLabel(RegExp('Feedback')), findsOneWidget);
  });
}
