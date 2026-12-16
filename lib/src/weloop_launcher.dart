import 'package:flutter/widgets.dart';

import 'weloop.dart';

/// A floating button that opens the widget, badged with the number of
/// conversations with an unread reply.
///
/// Use it as a `Scaffold.floatingActionButton`. To open the widget from
/// your own UI instead, call [Weloop.open] and read [Weloop.unreadCount].
///
/// It reads no theme, so it looks the same whichever Material library your
/// app uses: pass your colors.
class WeloopLauncher extends StatelessWidget {
  /// Creates the button for [weloop].
  const WeloopLauncher({
    super.key,
    required this.weloop,
    required this.tooltip,
    // `Icons.feedback_outlined`, without a Material import.
    this.icon = const Icon(IconData(0xf04f, fontFamily: 'MaterialIcons')),
    this.backgroundColor = const Color(0xFF14141F),
    this.foregroundColor = const Color(0xFFFFFFFF),
    this.screen,
  });

  /// The widget the button opens.
  final Weloop weloop;

  /// The button's accessible name, in your app's language, for example
  /// "Feedback".
  final String tooltip;

  /// The button's icon.
  final Widget icon;

  /// The button's color.
  final Color backgroundColor;

  /// The color of [icon].
  final Color foregroundColor;

  /// The screen the widget opens on. Defaults to the widget's home screen.
  final WeloopScreen? screen;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      label: tooltip,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () => weloop.open(context, screen: screen),
        child: Container(
          width: 56,
          height: 56,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: backgroundColor,
            borderRadius: BorderRadius.circular(16),
            boxShadow: const [
              BoxShadow(
                color: Color(0x40000000),
                blurRadius: 8,
                offset: Offset(0, 3),
              ),
            ],
          ),
          child: Stack(
            clipBehavior: Clip.none,
            children: [
              IconTheme(
                data: IconThemeData(color: foregroundColor, size: 24),
                child: icon,
              ),
              PositionedDirectional(
                top: -8,
                start: 12,
                child: ValueListenableBuilder<int>(
                  valueListenable: weloop.unreadCount,
                  builder: (_, count, _) => count > 0
                      ? _UnreadBadge(count: count)
                      : const SizedBox.shrink(),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _UnreadBadge extends StatelessWidget {
  const _UnreadBadge({required this.count});

  final int count;

  @override
  Widget build(BuildContext context) {
    return Container(
      constraints: const BoxConstraints(minWidth: 16),
      height: 16,
      padding: const EdgeInsets.symmetric(horizontal: 4),
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: const Color(0xFFB3261E),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Text(
        count > 999 ? '999+' : '$count',
        textScaler: TextScaler.noScaling,
        style: const TextStyle(
          inherit: false,
          color: Color(0xFFFFFFFF),
          fontSize: 11,
          fontWeight: FontWeight.w500,
          height: 1,
          textBaseline: TextBaseline.alphabetic,
        ),
      ),
    );
  }
}
