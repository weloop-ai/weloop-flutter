import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:webview_flutter/webview_flutter.dart';

import 'weloop_panel.dart';

/// How long a survey's card has to load.
@visibleForTesting
const Duration cardTimeout = Duration(seconds: 5);

/// The strip a sheet leaves free above it, so that a tap beside the longest
/// survey still closes it.
@visibleForTesting
const double sheetWayOut = 48;

/// The width of a sheet on a tablet.
const double _maxWidth = 640;

/// One survey's card, alone over the app.
///
/// The card loads out of sight first, just under the bottom edge of the
/// screen: its height depends on its real width, and iOS puts a page that is
/// in no window to sleep. The sheet then opens at the right height, or not at
/// all when the user has moved on.
class WeloopSurveySheet {
  /// Creates the sheet. Nothing is on screen until [show].
  WeloopSurveySheet({
    required this.surveyId,
    required this.navigator,
    required this.closeLabel,
    required this.backgroundColor,
    required this.callPage,
  });

  /// The survey whose card it shows.
  final String surveyId;

  /// Where the sheet opens.
  final NavigatorState navigator;

  /// The accessible name of the space beside the sheet, which closes it.
  final String closeLabel;

  /// The color around the card. See [weloopBackground].
  final Color? backgroundColor;

  /// Calls a method of `weloopNativeSurveys`. Completes with false when the
  /// call did not reach the page.
  final Future<bool> Function(String method, [List<Object?> arguments])
  callPage;

  final ValueNotifier<double> _height = ValueNotifier<double>(0);
  final Completer<bool> _loaded = Completer<bool>();
  final Completer<void> _gone = Completer<void>();
  RawDialogRoute<void>? _sheet;
  bool _isCardInPage = false;
  bool _isRemoved = false;

  /// Completes once the card has left the screen, with whether it was on it.
  Future<bool> show(WebViewController controller) async {
    final isShown = await _load(controller);
    if (isShown) {
      await _sheet!.completed;
    }
    // Neither the card nor the user closed the survey: it stays due.
    if (_isCardInPage) {
      _isCardInPage = false;
      unawaited(callPage('hide'));
    }
    // The frame that takes the WebView out of the tree.
    await WidgetsBinding.instance.endOfFrame;
    _height.dispose();
    _gone.complete();
    return isShown;
  }

  /// Reads the card's height from the page. Null when the card has closed.
  void onCard(String id, double? height) {
    if (id != surveyId) {
      return;
    }
    if (height == null) {
      _isCardInPage = false;
      _settle(false);
      _leave();
    } else {
      _height.value = height;
      _settle(true);
    }
  }

  /// Takes the survey off the screen without refusing it. Completes once the
  /// WebView can go to another place.
  Future<void> remove() {
    _isRemoved = true;
    _settle(false);
    // An app often disposes its `Weloop` in a `State.dispose`, where the
    // navigator cannot change.
    scheduleMicrotask(() {
      if (_sheet case final sheet? when sheet.isActive) {
        navigator.removeRoute(sheet);
      }
    });
    return _gone.future;
  }

  // Loads the card, then opens the sheet. False when there is nothing to
  // show, or no longer a good time.
  Future<bool> _load(WebViewController controller) async {
    if (_isRemoved || !navigator.mounted) {
      return false;
    }
    final screen = _topRoute;
    // With one key in both places, the WebView moves instead of loading its
    // page again.
    final card = WebViewWidget(key: GlobalKey(), controller: controller);
    // Not a route: even out of sight, one would take the taps and the back
    // button from the screen the user is still on.
    final waitingRoom = OverlayEntry(
      builder: (context) {
        final screenSize = MediaQuery.sizeOf(context);
        final width = _cardWidth(context);
        return Positioned(
          left: (screenSize.width - width) / 2,
          top: screenSize.height,
          width: width,
          height: _cardRoom(context),
          child: ExcludeSemantics(child: IgnorePointer(child: card)),
        );
      },
    );
    navigator.overlay!.insert(waitingRoom);
    final timer = Timer(cardTimeout, () => _settle(false));
    _isCardInPage = true;
    unawaited(
      callPage('show', [surveyId]).then((isCalled) {
        if (!isCalled) {
          _isCardInPage = false;
          _settle(false);
        }
      }),
    );
    final hasLoaded = await _loaded.future;
    timer.cancel();
    waitingRoom
      ..remove()
      ..dispose();
    if (!hasLoaded ||
        _isRemoved ||
        !navigator.mounted ||
        !identical(_topRoute, screen) ||
        View.of(navigator.context).viewInsets.bottom > 0) {
      return false;
    }
    final sheet = _sheet = _createSheet(card);
    unawaited(navigator.push(sheet));
    return true;
  }

  RawDialogRoute<void> _createSheet(Widget card) => RawDialogRoute<void>(
    barrierLabel: closeLabel,
    transitionDuration: const Duration(milliseconds: 250),
    transitionBuilder: (_, _, _, child) => child,
    pageBuilder: (_, animation, _) => PopScope<void>(
      // A tap beside the sheet and the Android back button come here with
      // false, by `maybePop`, and refuse the survey. True is the app leaving
      // the screen.
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        // Not while it slides in: that tap was meant for the screen below.
        if (!didPop && animation.isCompleted) {
          _refuse();
        }
      },
      child: _Sheet(
        animation: animation,
        height: _height,
        backgroundColor: backgroundColor,
        child: card,
      ),
    ),
  );

  void _refuse() {
    if (_isCardInPage) {
      _isCardInPage = false;
      unawaited(callPage('dismiss'));
    }
    _leave();
  }

  void _leave() {
    if (_sheet case final sheet?) {
      leaveRoute(sheet);
    }
  }

  void _settle(bool hasLoaded) {
    if (!_loaded.isCompleted) {
      _loaded.complete(hasLoaded);
    }
  }

  // The navigator tells its top route to no one but `popUntil`. True at the
  // first route: nothing is popped.
  Route<Object?>? get _topRoute {
    Route<Object?>? top;
    navigator.popUntil((route) {
      top = route;
      return true;
    });
    return top;
  }
}

class _Sheet extends StatelessWidget {
  const _Sheet({
    required this.animation,
    required this.height,
    required this.backgroundColor,
    required this.child,
  });

  final Animation<double> animation;
  final ValueListenable<double> height;
  final Color? backgroundColor;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final room = _cardRoom(context);
    return Align(
      alignment: Alignment.bottomCenter,
      child: SlideTransition(
        position: animation.drive(
          Tween<Offset>(
            begin: const Offset(0, 1),
            end: Offset.zero,
          ).chain(CurveTween(curve: Curves.easeOutCubic)),
        ),
        child: ClipRRect(
          borderRadius: const BorderRadius.vertical(top: Radius.circular(20)),
          child: ColoredBox(
            color: weloopBackground(context, backgroundColor),
            child: Padding(
              padding: EdgeInsets.only(bottom: _bottomInset(context)),
              child: ValueListenableBuilder<double>(
                valueListenable: height,
                builder: (_, height, child) => TweenAnimationBuilder<double>(
                  tween: Tween<double>(end: height),
                  duration: const Duration(milliseconds: 180),
                  builder: (_, height, child) => SizedBox(
                    width: _cardWidth(context),
                    height: clampDouble(height, 0, room),
                    child: child,
                  ),
                  child: child,
                ),
                child: child,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

double _cardWidth(BuildContext context) =>
    math.min(MediaQuery.sizeOf(context).width, _maxWidth);

// The most height a card can take. A longer one scrolls.
double _cardRoom(BuildContext context) => math.max(
  0,
  MediaQuery.sizeOf(context).height -
      MediaQuery.viewPaddingOf(context).top -
      sheetWayOut -
      _bottomInset(context),
);

// The keyboard, or the system bar it covers.
double _bottomInset(BuildContext context) => math.max(
  MediaQuery.viewInsetsOf(context).bottom,
  MediaQuery.viewPaddingOf(context).bottom,
);
