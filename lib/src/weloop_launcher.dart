import 'package:material_ui/material_ui.dart';

import 'weloop.dart';

/// A floating button that opens the widget, badged with the number of
/// conversations with an unread reply.
///
/// Use it as a `Scaffold.floatingActionButton`. To open the widget from
/// your own UI instead, call [Weloop.open] and read [Weloop.unreadCount].
class WeloopLauncher extends StatelessWidget {
  /// Creates the button for [weloop].
  const WeloopLauncher({
    super.key,
    required this.weloop,
    required this.tooltip,
    this.icon = const Icon(Icons.feedback_outlined),
    this.screen,
  });

  /// The widget the button opens.
  final Weloop weloop;

  /// The button's accessible name, in your app's language, for example
  /// "Feedback".
  final String tooltip;

  /// The button's icon.
  final Widget icon;

  /// The screen the widget opens on. Defaults to the widget's home screen.
  final WeloopScreen? screen;

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<int>(
      valueListenable: weloop.unreadCount,
      builder: (context, count, _) => FloatingActionButton(
        tooltip: tooltip,
        onPressed: () => weloop.open(context, screen: screen),
        child: Badge.count(
          count: count,
          isLabelVisible: count > 0,
          child: icon,
        ),
      ),
    );
  }
}
