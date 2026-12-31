import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:webview_flutter/webview_flutter.dart';

import 'weloop.dart';

/// How long a back call can wait for the widget before the next back leaves
/// the panel.
@visibleForTesting
const Duration stuckBackDelay = Duration(seconds: 1);

/// What the panel shows over the WebView.
enum WeloopPanelState {
  /// The widget is loading, signing the user in or opening: a progress
  /// indicator.
  loading,

  /// The widget is open: nothing covers it.
  ready,

  /// The widget could not load: an icon.
  failed,
}

/// The full-screen route that shows the widget's WebView.
///
/// It pops itself when the widget closes, and calls [onDismissed] when the
/// user leaves it another way (back button, the panel's own close button) so
/// the widget closes too.
///
/// While the widget is open, the back button calls [onBack] instead, which
/// moves the widget back one step and completes with false when the call did
/// not reach it. The widget closes itself from its first screen. A back while
/// an earlier call has waited [stuckBackDelay] leaves the panel.
///
/// Built with `widgets.dart` only. The app can use `flutter/material.dart`,
/// `material_ui` or neither, and a theme or localizations lookup would fail
/// in the apps that use another library than the package.
TransitionRoute<void> weloopPanelRoute({
  required Future<WebViewController> controller,
  required ValueListenable<WeloopPanelState> state,
  required Stream<WeloopEvent> events,
  required String closeLabel,
  required Color? backgroundColor,
  required VoidCallback onDismissed,
  required Future<bool> Function() onBack,
}) {
  return PageRouteBuilder<void>(
    fullscreenDialog: true,
    transitionDuration: const Duration(milliseconds: 300),
    reverseTransitionDuration: const Duration(milliseconds: 250),
    pageBuilder: (_, _, _) => _WeloopPanel(
      controller: controller,
      state: state,
      events: events,
      closeLabel: closeLabel,
      backgroundColor: backgroundColor,
      onDismissed: onDismissed,
      onBack: onBack,
    ),
    transitionsBuilder: (_, animation, _, child) => SlideTransition(
      position: Tween<Offset>(
        begin: const Offset(0, 1),
        end: Offset.zero,
      ).animate(CurvedAnimation(parent: animation, curve: Curves.easeOutCubic)),
      child: child,
    ),
  );
}

/// The color behind the widget: [color], or one that fits the device's light
/// or dark mode.
Color weloopBackground(BuildContext context, Color? color) =>
    color ??
    (MediaQuery.platformBrightnessOf(context) == Brightness.dark
        ? const Color(0xFF14141F)
        : const Color(0xFFFFFFFF));

/// Takes [route] off the screen and nothing else: when it is already on its
/// way out, or under another one, popping the navigator would remove a page of
/// the app.
void leaveRoute(Route<void> route) {
  if (!route.isActive) {
    return;
  }
  if (route.isCurrent) {
    route.navigator!.pop();
  } else {
    route.navigator!.removeRoute(route);
  }
}

class _WeloopPanel extends StatefulWidget {
  const _WeloopPanel({
    required this.controller,
    required this.state,
    required this.events,
    required this.closeLabel,
    required this.backgroundColor,
    required this.onDismissed,
    required this.onBack,
  });

  final Future<WebViewController> controller;
  final ValueListenable<WeloopPanelState> state;
  final Stream<WeloopEvent> events;
  final String closeLabel;
  final Color? backgroundColor;
  final VoidCallback onDismissed;
  final Future<bool> Function() onBack;

  @override
  State<_WeloopPanel> createState() => _WeloopPanelState();
}

class _WeloopPanelState extends State<_WeloopPanel> {
  StreamSubscription<WeloopEvent>? _subscription;
  bool _isClosedByWidget = false;

  // One timer per back call that waits for the widget. A timer that has run
  // marks a call that has waited [stuckBackDelay].
  final Set<Timer> _backCalls = {};

  @override
  void initState() {
    super.initState();
    _subscription = widget.events.listen(
      (event) {
        if (event.name == 'close' && mounted) {
          _isClosedByWidget = true;
          _leave();
        }
      },
      // Errors are for the app's own listeners.
      onError: (_) {},
    );
  }

  @override
  void dispose() {
    unawaited(_subscription?.cancel());
    for (final call in _backCalls) {
      call.cancel();
    }
    super.dispose();
  }

  // Removes this panel and nothing else. The widget answers with `close` when
  // the panel is already on its way out, after the back button or the close
  // button: popping the navigator then would remove the app's page below.
  // `pop`, not `maybePop`: `close` reaches here before the frame that lets
  // the back button through again.
  void _leave() {
    if (ModalRoute.of(context) case final route?) {
      leaveRoute(route);
    }
  }

  void _onPopInvoked(bool didPop, void _) {
    if (didPop) {
      if (!_isClosedByWidget) {
        widget.onDismissed();
      }
      return;
    }
    // A call that has waited that long means a WebView that no longer
    // answers: the user must not wait for it. A quicker second back goes back
    // one more step, as on a slow phone the user goes back two screens.
    if (_backCalls.any((call) => !call.isActive)) {
      _leave();
      return;
    }
    unawaited(_goBack());
  }

  Future<void> _goBack() async {
    final call = Timer(stuckBackDelay, () {});
    _backCalls.add(call);
    final wentBack = await widget.onBack();
    call.cancel();
    _backCalls.remove(call);
    if (!wentBack && mounted) {
      _leave();
    }
  }

  @override
  Widget build(BuildContext context) {
    final background = weloopBackground(context, widget.backgroundColor);
    final foreground = background.computeLuminance() < 0.5
        ? const Color(0xFFFFFFFF)
        : const Color(0xFF14141F);
    return ValueListenableBuilder<WeloopPanelState>(
      valueListenable: widget.state,
      builder: (_, state, child) => PopScope<void>(
        // From `open` to `close` the back button belongs to the widget, as
        // `host.html` asks: it closes a dialog or returns to the previous
        // screen. Until then, it leaves at once, like the close button.
        canPop: state != WeloopPanelState.ready,
        onPopInvokedWithResult: _onPopInvoked,
        child: child!,
      ),
      child: ColoredBox(
        color: background,
        child: Padding(
          // Keeps the message box above the keyboard.
          padding: EdgeInsets.only(
            bottom: MediaQuery.viewInsetsOf(context).bottom,
          ),
          child: SafeArea(
            child: Stack(
              fit: StackFit.expand,
              children: [
                FutureBuilder<WebViewController>(
                  future: widget.controller,
                  builder: (_, snapshot) => switch (snapshot.data) {
                    final controller? => WebViewWidget(controller: controller),
                    null => const SizedBox.shrink(),
                  },
                ),
                ValueListenableBuilder<WeloopPanelState>(
                  valueListenable: widget.state,
                  builder: (context, state, _) =>
                      state == WeloopPanelState.ready
                      ? const SizedBox.shrink()
                      : _Cover(
                          hasFailed: state == WeloopPanelState.failed,
                          background: background,
                          foreground: foreground,
                          closeLabel: widget.closeLabel,
                          onClose: _leave,
                        ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

// Hides the page until the widget draws its own close button, and offers one
// meanwhile: iOS has no back button, so without it the user is stuck.
class _Cover extends StatelessWidget {
  const _Cover({
    required this.hasFailed,
    required this.background,
    required this.foreground,
    required this.closeLabel,
    required this.onClose,
  });

  final bool hasFailed;
  final Color background;
  final Color foreground;
  final String closeLabel;
  final VoidCallback onClose;

  @override
  Widget build(BuildContext context) {
    return ColoredBox(
      color: background,
      child: Stack(
        children: [
          Center(
            child: hasFailed
                // `Icons.cloud_off_outlined`, without a Material import.
                ? Icon(
                    const IconData(0xef61, fontFamily: 'MaterialIcons'),
                    size: 48,
                    color: foreground.withValues(alpha: 0.5),
                  )
                : _Spinner(color: foreground.withValues(alpha: 0.5)),
          ),
          PositionedDirectional(
            top: 4,
            end: 4,
            child: Semantics(
              button: true,
              label: closeLabel,
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: onClose,
                child: CustomPaint(
                  size: const Size.square(48),
                  painter: _CrossPainter(foreground),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

// Drawn rather than taken from an icon font, so the way out shows even in an
// app that does not bundle MaterialIcons.
class _CrossPainter extends CustomPainter {
  const _CrossPainter(this.color);

  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = color
      ..strokeWidth = 2
      ..strokeCap = StrokeCap.round;
    final center = size.center(Offset.zero);
    const arm = 7.0;
    canvas
      ..drawLine(
        center + const Offset(-arm, -arm),
        center + const Offset(arm, arm),
        paint,
      )
      ..drawLine(
        center + const Offset(arm, -arm),
        center + const Offset(-arm, arm),
        paint,
      );
  }

  @override
  bool shouldRepaint(_CrossPainter oldDelegate) => oldDelegate.color != color;
}

class _Spinner extends StatefulWidget {
  const _Spinner({required this.color});

  final Color color;

  @override
  State<_Spinner> createState() => _SpinnerState();
}

class _SpinnerState extends State<_Spinner>
    with SingleTickerProviderStateMixin {
  late final AnimationController _turns = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 900),
  )..repeat();

  @override
  void dispose() {
    _turns.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return RotationTransition(
      turns: _turns,
      child: CustomPaint(
        size: const Size.square(32),
        painter: _ArcPainter(widget.color),
      ),
    );
  }
}

class _ArcPainter extends CustomPainter {
  const _ArcPainter(this.color);

  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.drawArc(
      (Offset.zero & size).deflate(2),
      0,
      math.pi * 1.5,
      false,
      Paint()
        ..color = color
        ..style = PaintingStyle.stroke
        ..strokeWidth = 3
        ..strokeCap = StrokeCap.round,
    );
  }

  @override
  bool shouldRepaint(_ArcPainter oldDelegate) => oldDelegate.color != color;
}
