import 'dart:convert';
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:weloop_flutter/weloop_flutter.dart';

/// Your project ID, passed with `--dart-define=WELOOP_PROJECT_ID=...`.
const String projectId = String.fromEnvironment('WELOOP_PROJECT_ID');

/// Your backend endpoint that returns `{ "token": "<jwt>" }` for the signed-in
/// user, passed with `--dart-define=WELOOP_TOKEN_URL=...`.
const String tokenUrl = String.fromEnvironment('WELOOP_TOKEN_URL');

/// Only for a self-hosted Weloop: the origin that serves `widget.js`.
const String scriptOrigin = String.fromEnvironment('WELOOP_SCRIPT_ORIGIN');

void main() {
  runApp(const ExampleApp());
}

class ExampleApp extends StatelessWidget {
  const ExampleApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Weloop Flutter example',
      theme: ThemeData(colorSchemeSeed: const Color(0xFF7B3FFF)),
      home: projectId.isEmpty || tokenUrl.isEmpty
          ? const _MissingConfiguration()
          : const HomeScreen(),
    );
  }
}

class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key});

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  // In a real app, create it once your user has signed in, and call
  // `reset()` then `dispose()` when they sign out.
  late final Weloop _weloop = Weloop(
    projectId: projectId,
    tokenProvider: () => fetchWeloopToken(Uri.parse(tokenUrl)),
    scriptOrigin: scriptOrigin.isEmpty ? null : Uri.parse(scriptOrigin),
  );

  @override
  void initState() {
    super.initState();
    _weloop.events.listen((event) {
      debugPrint('Weloop event: $event');
      // A survey delivered as "Embedded in a page" is due: show it now. A real
      // app can wait for a better time.
      if (event
          case WeloopEvent(name: 'survey', payload: {'id': final String id})
          when mounted) {
        _weloop.showSurvey(context, id);
      }
    }, onError: (Object error) => debugPrint('Weloop error: $error'));
    // Loads the widget in the background, so the unread badge is live.
    _weloop.start();
  }

  @override
  void dispose() {
    _weloop.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Weloop Flutter example'),
        actions: [
          // Your own entry point: open the widget on its news.
          IconButton(
            tooltip: 'News',
            icon: const Icon(Icons.campaign_outlined),
            onPressed: () =>
                _weloop.open(context, screen: WeloopScreen.announcements),
          ),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.all(24),
        children: [
          const Text('Your app content goes here.'),
          const SizedBox(height: 24),
          OutlinedButton(
            onPressed: () => _weloop.open(
              context,
              screen: WeloopScreen.feedback,
              message: 'The checkout page ',
            ),
            child: const Text('Report a problem with checkout'),
          ),
          const SizedBox(height: 12),
          OutlinedButton(
            // The trigger ID from a survey's setup step in the dashboard.
            onPressed: () => _weloop.triggerSurvey('order-completed'),
            child: const Text('Complete an order (survey trigger)'),
          ),
        ],
      ),
      // The ready-made launcher, badged with unread replies. Remove it to
      // keep only your own entry points.
      floatingActionButton: WeloopLauncher(
        weloop: _weloop,
        tooltip: 'Feedback',
      ),
    );
  }
}

class _MissingConfiguration extends StatelessWidget {
  const _MissingConfiguration();

  @override
  Widget build(BuildContext context) {
    return const Scaffold(
      body: Center(
        child: Padding(
          padding: EdgeInsets.all(24),
          child: Text(
            'Run the app with --dart-define=WELOOP_PROJECT_ID=... and '
            '--dart-define=WELOOP_TOKEN_URL=... (see README).',
            textAlign: TextAlign.center,
          ),
        ),
      ),
    );
  }
}

/// Asks your backend for a Weloop token for the signed-in user.
///
/// In a real app, authenticate this request as your user (session cookie or
/// bearer token) so the backend knows whom to sign the token for.
Future<String> fetchWeloopToken(Uri url) async {
  final client = HttpClient();
  try {
    final request = await client.getUrl(url);
    final response = await request.close();
    final body = await response.transform(utf8.decoder).join();
    if (response.statusCode != HttpStatus.ok) {
      throw HttpException('HTTP ${response.statusCode}', uri: url);
    }
    final token = (jsonDecode(body) as Map<String, Object?>)['token'];
    if (token is! String || token.isEmpty) {
      throw const FormatException('The response has no "token" field.');
    }
    return token;
  } finally {
    client.close();
  }
}
