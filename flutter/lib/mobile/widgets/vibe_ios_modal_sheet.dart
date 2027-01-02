import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_hbb/common/vibe_glass/vibe_glass_theme.dart';

/// Builder for sheets presented via [showVibeIosModalSheet].
///
/// Attach [scrollController] to the sheet's primary vertical scrollable
/// (`SingleChildScrollView`, `ListView`, etc.) so dragging down while scrolled
/// to the top seamlessly hands off to the sheet's interactive dismiss gesture
/// instead of triggering an iOS rubber-band overscroll that traps the user.
typedef VibeIosModalSheetBuilder = Widget Function(
  BuildContext context,
  ScrollController scrollController,
);

/// Standard grabber handle for iOS modal bottom sheets.
///
/// Always place this *outside* the scrollable viewport (above `Flexible` +
/// `SingleChildScrollView`) so the grabber stays pinned at the top edge and
/// always provides a direct drag-to-dismiss handle.
class VibeIosSheetGrabber extends StatelessWidget {
  const VibeIosSheetGrabber({
    super.key,
    this.pillKey,
    this.topPadding = 10,
    this.bottomPadding = 10,
  });

  final Key? pillKey;
  final double topPadding;
  final double bottomPadding;

  @override
  Widget build(BuildContext context) {
    final glass = VibeGlassTheme.of(context);
    return Padding(
      padding: EdgeInsets.only(top: topPadding, bottom: bottomPadding),
      child: Center(
        child: Container(
          key: pillKey,
          width: 38,
          height: 4,
          decoration: BoxDecoration(
            color: glass.textMuted.withAlpha(110),
            borderRadius: BorderRadius.circular(999),
          ),
        ),
      ),
    );
  }
}

/// Computes a safe max height for an iOS modal bottom sheet that stays below
/// the status bar / Dynamic Island and shrinks cleanly when the software
/// keyboard is visible so the pinned grabber never gets pushed off-screen.
double computeVibeIosModalSheetMaxHeight(
  BuildContext context, {
  double maxHeightFraction = 0.88,
  double topMargin = 12.0,
  double minHeight = 200.0,
}) {
  final mq = MediaQuery.of(context);
  final available =
      mq.size.height - mq.viewInsets.bottom - mq.padding.top - topMargin;
  final preferred = mq.size.height * maxHeightFraction;
  if (available <= minHeight) {
    return math.max(0.0, available);
  }
  return math.min(preferred, available);
}

/// Presents an iOS-native interactive modal bottom sheet whose height adapts
/// to its content and whose vertical scrollable coordinates seamlessly with
/// drag-to-dismiss gestures.
///
/// Unlike Material's stock `showModalBottomSheet` + `SingleChildScrollView`
/// (where the inner scrollable wins the vertical gesture arena on iOS and
/// swallows downward drags into a `BouncingScrollPhysics` overscroll), this
/// route supplies a coordinated [ScrollController] backed by a custom
/// [ScrollPositionWithSingleContext] (the same architectural pattern used by
/// Flutter's `CupertinoSheetRoute` and `DraggableScrollableSheet`).
Future<T?> showVibeIosModalSheet<T>({
  required BuildContext context,
  required VibeIosModalSheetBuilder builder,
  Color? barrierColor,
  String? barrierLabel,
  bool isDismissible = true,
  bool enableDrag = true,
  bool useRootNavigator = false,
  RouteSettings? routeSettings,
}) {
  final navigator = Navigator.of(context, rootNavigator: useRootNavigator);
  return navigator.push<T>(
    VibeIosModalSheetRoute<T>(
      builder: builder,
      barrierColor: barrierColor,
      barrierLabel: barrierLabel ??
          MaterialLocalizations.of(context).modalBarrierDismissLabel,
      isDismissible: isDismissible,
      enableDrag: enableDrag,
      settings: routeSettings,
    ),
  );
}

/// Popup route implementing iOS-native interactive drag-to-dismiss coordination
/// between the sheet container and an inner vertical scrollable.
class VibeIosModalSheetRoute<T> extends PopupRoute<T> {
  VibeIosModalSheetRoute({
    required this.builder,
    Color? barrierColor,
    String? barrierLabel,
    this.isDismissible = true,
    this.enableDrag = true,
    super.settings,
  })  : _barrierColor = barrierColor ?? Colors.black.withAlpha(110),
        _barrierLabel = barrierLabel;

  final VibeIosModalSheetBuilder builder;
  final Color _barrierColor;
  final String? _barrierLabel;
  final bool isDismissible;
  final bool enableDrag;

  @override
  Duration get transitionDuration => const Duration(milliseconds: 280);

  @override
  Duration get reverseTransitionDuration => const Duration(milliseconds: 220);

  @override
  bool get barrierDismissible => isDismissible;

  @override
  Color get barrierColor => _barrierColor;

  @override
  String? get barrierLabel => _barrierLabel;

  @override
  Widget buildPage(
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
  ) {
    return _VibeIosModalSheetHost<T>(
      route: this,
      animation: animation,
      controller: controller!,
      enableDrag: enableDrag,
      builder: builder,
    );
  }
}

class _VibeIosModalSheetHost<T> extends StatefulWidget {
  const _VibeIosModalSheetHost({
    required this.route,
    required this.animation,
    required this.controller,
    required this.enableDrag,
    required this.builder,
  });

  final VibeIosModalSheetRoute<T> route;
  final Animation<double> animation;
  final AnimationController controller;
  final bool enableDrag;
  final VibeIosModalSheetBuilder builder;

  @override
  State<_VibeIosModalSheetHost<T>> createState() =>
      _VibeIosModalSheetHostState<T>();
}

class _VibeIosModalSheetHostState<T> extends State<_VibeIosModalSheetHost<T>> {
  static const double _kMinFlingVelocity = 700.0; // logical px/sec downward
  static const double _kCloseProgressThreshold = 0.70; // dragged down > 30%

  final GlobalKey _sheetKey = GlobalKey(debugLabel: 'VibeIosModalSheet');
  late final _VibeSheetScrollController _scrollController;
  late final ProxyAnimation _sheetAnimation;
  late CurvedAnimation _curvedAnimation;

  bool _dragging = false;

  bool get _dismissUnderway =>
      !widget.route.isCurrent ||
      widget.controller.status == AnimationStatus.reverse;

  bool get _isDraggedDown => _dragging && widget.controller.value < 1.0 - 1e-4;

  double get _sheetHeight {
    final renderBox =
        _sheetKey.currentContext?.findRenderObject() as RenderBox?;
    final h = (renderBox != null && renderBox.hasSize) ? renderBox.size.height : 0.0;
    if (h > 1.0) return h;
    return math.max(1.0, MediaQuery.sizeOf(context).height * 0.6);
  }

  @override
  void initState() {
    super.initState();
    _curvedAnimation = CurvedAnimation(
      parent: widget.animation,
      curve: Curves.easeOutCubic,
      reverseCurve: Curves.easeInCubic,
    );
    _sheetAnimation = ProxyAnimation(_curvedAnimation);
    _scrollController = _VibeSheetScrollController(
      isDragEnabled: () => widget.enableDrag && !_dismissUnderway,
      isSheetDraggedDown: () => _isDraggedDown,
      isSheetDragActive: () => _dragging,
      onDragStart: _beginDrag,
      onDragUpdate: _applyDragDelta,
      onDragEnd: _endDrag,
      onDragCancel: _cancelDrag,
    );
  }

  @override
  void dispose() {
    _scrollController.dispose();
    _curvedAnimation.dispose();
    super.dispose();
  }

  void _beginDrag() {
    if (!widget.enableDrag || _dismissUnderway) return;
    if (!_dragging) {
      _dragging = true;
      // Switch to 1:1 linear tracking so the sheet follows the finger without
      // curve distortion.
      _sheetAnimation.parent = widget.animation;
    }
  }

  /// Applies a screen-space vertical delta (`delta > 0` = finger moving down,
  /// `delta < 0` = finger moving up).
  ///
  /// Returns the unconsumed portion of [delta] (non-zero only when dragging
  /// upward pushes the sheet all the way back to fully open `1.0` and extra
  /// upward delta remains for the inner scrollable).
  double _applyDragDelta(double delta) {
    if (!widget.enableDrag || _dismissUnderway) return 0.0;
    if (!_dragging) {
      _beginDrag();
    }
    final height = _sheetHeight;
    final current = widget.controller.value;

    if (delta > 0.0) {
      final next = (current - delta / height).clamp(0.0, 1.0);
      widget.controller.value = next;
      return 0.0;
    }

    if (delta < 0.0) {
      final gapPixels = (1.0 - current) * height;
      final upwardPixels = -delta;
      if (upwardPixels < gapPixels) {
        final next = (current + upwardPixels / height).clamp(0.0, 1.0);
        if (next < 1.0 - 1e-4) {
          widget.controller.value = next;
          return 0.0;
        }
      }
      // Sheet has returned completely to its resting open position (1.0): exit
      // sheet-drag mode immediately so any subsequent inner-list scrolling
      // keeps full fling momentum and mid-list downward drags never dismiss
      // the sheet.
      widget.controller.value = 1.0;
      _dragging = false;
      _sheetAnimation.parent = _curvedAnimation;
      return upwardPixels > gapPixels ? -(upwardPixels - gapPixels) : 0.0;
    }

    return 0.0;
  }

  /// Completes a drag with screen-space downward velocity (`velocityDy > 0`
  /// means flinging downward to dismiss).
  void _endDrag(double velocityDy) {
    final wasDragging = _dragging;
    _dragging = false;
    if (_dismissUnderway) return;
    if (!wasDragging && !_isDraggedDown && velocityDy <= _kMinFlingVelocity) {
      return;
    }

    final bool shouldClose;
    if (velocityDy > _kMinFlingVelocity) {
      shouldClose = true;
    } else if (velocityDy < -_kMinFlingVelocity) {
      shouldClose = false;
    } else {
      shouldClose = widget.controller.value < _kCloseProgressThreshold;
    }

    if (shouldClose) {
      final height = _sheetHeight;
      // Keep linear exit from the current dragged position so the sheet never
      // jumps when transitioning from finger tracking to exit animation.
      _sheetAnimation.parent = widget.animation;
      if (widget.route.isCurrent) {
        Navigator.of(context).pop();
      }
      // Only override the reverse animation with a velocity fling if pop()'s
      // reverse transition is still animating. When controller.value is tiny
      // (near 0.0), pop()'s reverse() completes synchronously and finalizes
      // the route; calling fling() afterwards would trigger a second
      // AnimationStatus.dismissed -> duplicate finalizeRoute crash.
      if (velocityDy > _kMinFlingVelocity && widget.controller.isAnimating) {
        final normalizedVelocity = -(velocityDy / height).clamp(1.2, 8.0);
        widget.controller.fling(velocity: normalizedVelocity);
      }
    } else {
      _snapBackToOpen();
    }
  }

  void _cancelDrag() {
    if (!_dragging && !_isDraggedDown) return;
    _dragging = false;
    if (_dismissUnderway) return;
    _snapBackToOpen();
  }

  void _snapBackToOpen() {
    _sheetAnimation.parent = widget.animation;
    widget.controller
        .animateTo(
          1.0,
          duration: const Duration(milliseconds: 220),
          curve: Curves.easeOutCubic,
        )
        .whenComplete(() {
          if (mounted && !_dragging && widget.controller.value >= 1.0 - 1e-4) {
            _sheetAnimation.parent = _curvedAnimation;
          }
        });
  }

  void _handleOuterDragStart(DragStartDetails details) {
    _beginDrag();
  }

  void _handleOuterDragUpdate(DragUpdateDetails details) {
    final delta = details.primaryDelta;
    if (delta == null) return;
    if (delta > 0.0 || _isDraggedDown) {
      _applyDragDelta(delta);
    }
  }

  void _handleOuterDragEnd(DragEndDetails details) {
    _endDrag(details.velocity.pixelsPerSecond.dy);
  }

  void _handleOuterDragCancel() {
    _cancelDrag();
  }

  @override
  Widget build(BuildContext context) {
    final content = Material(
      type: MaterialType.transparency,
      child: PrimaryScrollController(
        controller: _scrollController,
        child: KeyedSubtree(
          key: _sheetKey,
          child: widget.builder(context, _scrollController),
        ),
      ),
    );

    final interactiveContent = widget.enableDrag
        ? GestureDetector(
            behavior: HitTestBehavior.translucent,
            onVerticalDragStart: _handleOuterDragStart,
            onVerticalDragUpdate: _handleOuterDragUpdate,
            onVerticalDragEnd: _handleOuterDragEnd,
            onVerticalDragCancel: _handleOuterDragCancel,
            child: content,
          )
        : content;

    return Align(
      alignment: Alignment.bottomCenter,
      heightFactor: 1.0,
      child: AnimatedBuilder(
        animation: _sheetAnimation,
        builder: (context, child) {
          final progress = _sheetAnimation.value.clamp(0.0, 1.0);
          return FractionalTranslation(
            translation: Offset(0.0, 1.0 - progress),
            child: child,
          );
        },
        child: interactiveContent,
      ),
    );
  }
}

class _VibeSheetScrollController extends ScrollController {
  _VibeSheetScrollController({
    required this.isDragEnabled,
    required this.isSheetDraggedDown,
    required this.isSheetDragActive,
    required this.onDragStart,
    required this.onDragUpdate,
    required this.onDragEnd,
    required this.onDragCancel,
  });

  final ValueGetter<bool> isDragEnabled;
  final ValueGetter<bool> isSheetDraggedDown;
  final ValueGetter<bool> isSheetDragActive;
  final VoidCallback onDragStart;
  final double Function(double delta) onDragUpdate;
  final ValueChanged<double> onDragEnd;
  final VoidCallback onDragCancel;

  @override
  ScrollPosition createScrollPosition(
    ScrollPhysics physics,
    ScrollContext context,
    ScrollPosition? oldPosition,
  ) {
    // AlwaysScrollable + Clamping prevents iOS BouncingScrollPhysics from
    // creating top negative-offset rubber-banding while keeping vertical drag
    // gestures active even when content is shorter than maxHeight.
    final effectivePhysics = const AlwaysScrollableScrollPhysics(
      parent: ClampingScrollPhysics(),
    );
    return _VibeSheetScrollPosition(
      physics: effectivePhysics,
      context: context,
      oldPosition: oldPosition,
      isDragEnabled: isDragEnabled,
      isSheetDraggedDown: isSheetDraggedDown,
      isSheetDragActive: isSheetDragActive,
      onDragStart: onDragStart,
      onDragUpdate: onDragUpdate,
      onDragEnd: onDragEnd,
      onDragCancel: onDragCancel,
    );
  }
}

class _VibeSheetScrollPosition extends ScrollPositionWithSingleContext {
  _VibeSheetScrollPosition({
    required super.physics,
    required super.context,
    super.oldPosition,
    required this.isDragEnabled,
    required this.isSheetDraggedDown,
    required this.isSheetDragActive,
    required this.onDragStart,
    required this.onDragUpdate,
    required this.onDragEnd,
    required this.onDragCancel,
  });

  final ValueGetter<bool> isDragEnabled;
  final ValueGetter<bool> isSheetDraggedDown;
  final ValueGetter<bool> isSheetDragActive;
  final VoidCallback onDragStart;
  final double Function(double delta) onDragUpdate;
  final ValueChanged<double> onDragEnd;
  final VoidCallback onDragCancel;

  bool _dragEndedViaBallistic = false;

  @override
  void absorb(ScrollPosition other) {
    super.absorb(other);
    if (other is _VibeSheetScrollPosition) {
      _dragEndedViaBallistic = other._dragEndedViaBallistic;
    }
  }

  @override
  Drag drag(DragStartDetails details, VoidCallback dragCancelCallback) {
    _dragEndedViaBallistic = false;
    return super.drag(details, () {
      final endedCleanly = _dragEndedViaBallistic;
      _dragEndedViaBallistic = false;
      if (!endedCleanly && isSheetDragActive()) {
        onDragCancel();
      }
      dragCancelCallback();
    });
  }

  @override
  void applyUserOffset(double delta) {
    if (!isDragEnabled()) {
      super.applyUserOffset(delta);
      return;
    }

    // Case 1: Sheet is currently dragged down below its resting position.
    if (isSheetDraggedDown()) {
      final unconsumed = onDragUpdate(delta);
      if (unconsumed < 0.0) {
        // Sheet returned all the way to fully open; seamlessly resume inner
        // upward scrolling with the leftover upward delta.
        super.applyUserOffset(unconsumed);
      }
      return;
    }

    // Case 2: Sheet is fully open, finger dragging downward (delta > 0).
    if (delta > 0.0) {
      if (pixels > 0.0) {
        if (delta <= pixels) {
          super.applyUserOffset(delta);
          return;
        }
        // Crossed the top scroll boundary within this single frame: clamp
        // scroll offset cleanly to 0 and hand the remaining downward delta
        // directly to the sheet dismiss drag.
        final remainder = delta - pixels;
        setPixels(0.0);
        onDragStart();
        onDragUpdate(remainder);
        return;
      }

      if (pixels < 0.0) {
        setPixels(0.0);
      }
      onDragStart();
      onDragUpdate(delta);
      return;
    }

    // Case 3: Sheet is fully open, finger dragging upward (delta < 0).
    super.applyUserOffset(delta);
  }

  @override
  void goBallistic(double velocity) {
    // Note: in ScrollPosition.goBallistic, downward user drag corresponds to
    // negative `velocity` (ScrollDragController passes `-primaryVelocity`).
    // Also guard against `IdleScrollActivity.applyNewDimensions()` calling
    // `goBallistic(0.0)` during initial layout / route entrance animation.
    final draggingSheet = isSheetDragActive();
    final topDownwardFling = activity is DragScrollActivity &&
        isDragEnabled() &&
        pixels <= 0.0 &&
        velocity < 0.0;
    if (draggingSheet || topDownwardFling) {
      _dragEndedViaBallistic = true;
      super.goBallistic(0.0);
      onDragEnd(-velocity);
      return;
    }

    super.goBallistic(velocity);
  }
}
