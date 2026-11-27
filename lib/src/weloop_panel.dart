import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:webview_flutter/webview_flutter.dart';

import 'weloop.dart';

/// The full-screen route that shows the widget's WebView.
///
/// It pops itself when the widget closes, and calls [onDismissed] when the
/// user leaves it another way (back button, swipe) so the widget closes too.
Route<void> weloopPanelRoute({
  required WebViewController controller,
  required Stream<WeloopEvent> events,
  required bool hasLoadFailed,
  required VoidCallback onDismissed,
}) {
  return MaterialPageRoute<void>(
    fullscreenDialog: true,
    builder: (_) => _WeloopPanel(
      controller: controller,
      events: events,
      hasLoadFailed: hasLoadFailed,
      onDismissed: onDismissed,
    ),
  );
}

class _WeloopPanel extends StatefulWidget {
  const _WeloopPanel({
    required this.controller,
    required this.events,
    required this.hasLoadFailed,
    required this.onDismissed,
  });

  final WebViewController controller;
  final Stream<WeloopEvent> events;
  final bool hasLoadFailed;
  final VoidCallback onDismissed;

  @override
  State<_WeloopPanel> createState() => _WeloopPanelState();
}

class _WeloopPanelState extends State<_WeloopPanel> {
  StreamSubscription<WeloopEvent>? _subscription;
  bool _isClosedByWidget = false;

  @override
  void initState() {
    super.initState();
    _subscription = widget.events.listen(
      (event) {
        if (event.name == 'close' && mounted) {
          _isClosedByWidget = true;
          Navigator.of(context).maybePop();
        }
      },
      // Errors are for the app's own listeners.
      onError: (_) {},
    );
  }

  @override
  void dispose() {
    unawaited(_subscription?.cancel());
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return PopScope<void>(
      onPopInvokedWithResult: (didPop, _) {
        if (didPop && !_isClosedByWidget) {
          widget.onDismissed();
        }
      },
      child: Scaffold(
        backgroundColor: Theme.of(context).colorScheme.surface,
        body: SafeArea(
          child: widget.hasLoadFailed
              ? const _LoadFailed()
              : WebViewWidget(controller: widget.controller),
        ),
      ),
    );
  }
}

// The page could not load, so the widget's own close button is missing:
// offer one. No text, so the package ships no strings to translate.
class _LoadFailed extends StatelessWidget {
  const _LoadFailed();

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            Icons.cloud_off_outlined,
            size: 48,
            color: Theme.of(context).colorScheme.outline,
          ),
          const SizedBox(height: 16),
          const CloseButton(),
        ],
      ),
    );
  }
}
