import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_hbb/common/vibe_l10n/vibe_l10n.dart';
import 'package:flutter_hbb/mobile/widgets/vibe_ios_touch_controller.dart';

/// Pure visibility gate for [VibeIosFloatingMouseOverlay] (`P08` / `P12`).
///
/// Shown ONLY in relative trackpad mode when `showMouseButtons` is enabled and
/// no keyboard, action sheet, diagnostics, virtual display sheet, combo editor,
/// reconnect overlay, or view-only lock is active.
bool shouldShowVibeIosFloatingMouseOverlay({
  required VibeIosEffectiveInputMode effectiveMode,
  required bool showMouseButtons,
  required bool isKeyboardOpen,
  required bool isActionSheetOpen,
  required bool isDiagnosticsOpen,
  required bool isVirtualDisplaySheetOpen,
  required bool isComboEditorOpen,
  required bool isViewOnly,
  bool isReconnecting = false,
}) {
  return effectiveMode == VibeIosEffectiveInputMode.trackpad &&
      showMouseButtons &&
      !isKeyboardOpen &&
      !isActionSheetOpen &&
      !isDiagnosticsOpen &&
      !isVirtualDisplaySheetOpen &&
      !isComboEditorOpen &&
      !isViewOnly &&
      !isReconnecting;
}

/// Highlight role rendered inside the wireframe mouse icon.
enum VibeIosMouseButtonRole {
  left,
  right,
  middle,
}

/// Floating semi-transparent left/right/middle mouse buttons and vertical
/// continuous scroll rail for iOS/iPadOS relative cursor mode (`P08` / `P12`).
///
/// Multi-finger & anti-stuck-key invariants:
/// - Each mouse button owns an isolated `Listener(HitTestBehavior.opaque)`
///   keyed by its own pointer ID, so holding Left with finger 1 while dragging
///   the canvas underneath with finger 2 never conflicts.
/// - Empty areas of this overlay pass hit testing straight through to the
///   underlying `VibeIosTouchGestureRegion`.
/// - Any held mouse button or active scroll drag is unconditionally released
///   on `pointerUp`, `pointerCancel`, `didUpdateWidget` (when hidden/disabled),
///   and `dispose` so remote mouse buttons can never stick down.
class VibeIosFloatingMouseOverlay extends StatefulWidget {
  const VibeIosFloatingMouseOverlay({
    super.key,
    required this.visible,
    required this.reservedBottomHeight,
    required this.onLeftDown,
    required this.onLeftUp,
    required this.onRightDown,
    required this.onRightUp,
    required this.onMiddleDown,
    required this.onMiddleUp,
    required this.onScrollStart,
    required this.onScrollUpdate,
    required this.onScrollEnd,
    this.onScrollCancel,
    required this.onScrollStep,
    this.bottomExtraOffset = 0.0,
    this.naturalScroll = true,
    this.resetRevision = 0,
    this.resetListenable,
  });

  final bool visible;
  final double reservedBottomHeight;

  /// Extra bottom offset reserved for `IOS-12` pinned quick-shortcut strip.
  final double bottomExtraOffset;
  final bool naturalScroll;

  /// Monotonically incremented revision that clears all held pointer IDs and
  /// emits corresponding button-up / scroll-cancel callbacks across rebuilds.
  final int resetRevision;

  /// Optional synchronous external reset signal whose notifications immediately
  /// clear all held pointer IDs and release controls even when backgrounded
  /// without a pending frame pump.
  final Listenable? resetListenable;

  final VoidCallback onLeftDown;
  final VoidCallback onLeftUp;
  final VoidCallback onRightDown;
  final VoidCallback onRightUp;
  final VoidCallback onMiddleDown;
  final VoidCallback onMiddleUp;

  final VoidCallback onScrollStart;
  final void Function(double dy, int timestampUs) onScrollUpdate;
  final VoidCallback onScrollEnd;
  final VoidCallback? onScrollCancel;
  final void Function(double stepDy) onScrollStep;

  static const Color kButtonFillIdle = Color.fromRGBO(26, 29, 36, 0.84);
  static const Color kButtonFillPressed = Color.fromRGBO(255, 255, 255, 0.92);
  static const Color kButtonBorder = Color(0x28FFFFFF);
  static const Color kThumbColor = Color(0xE6F3F5F9);
  static const Color kArrowColor = Color(0xCC9CA3AF);

  static const double kScrollStepPixels = 36.0;
  static const double kScrollDragSlopPt = 4.0;
  static const double kScrollRailVisualWidth = 34.0;
  static const double kScrollRailVisualHeight = 116.0;
  static const double kScrollRailHitWidth = 44.0;
  static const double kScrollMaxThumbOffset = 26.0;

  static const Key overlayKey = Key('vibe_ios_floating_mouse_overlay');
  static const Key leftButtonKey = Key('vibe_ios_floating_mouse_left');
  static const Key rightButtonKey = Key('vibe_ios_floating_mouse_right');
  static const Key middleButtonKey = Key('vibe_ios_floating_mouse_middle');
  static const Key scrollRailKey = Key('vibe_ios_floating_scroll_rail');
  static const Key scrollThumbKey = Key('vibe_ios_floating_scroll_thumb');
  static const Key scrollUpZoneKey = Key('vibe_ios_floating_scroll_up');
  static const Key scrollDownZoneKey = Key('vibe_ios_floating_scroll_down');

  @override
  State<VibeIosFloatingMouseOverlay> createState() =>
      _VibeIosFloatingMouseOverlayState();
}

class _VibeIosFloatingMouseOverlayState
    extends State<VibeIosFloatingMouseOverlay>
    with SingleTickerProviderStateMixin {
  int? _leftPointerId;
  int? _rightPointerId;
  int? _middlePointerId;

  int? _scrollPointerId;
  bool _scrollDragging = false;
  double _scrollDownLocalY = 0.0;
  double _scrollLastLocalY = 0.0;
  double _scrollThumbOffset = 0.0;

  late final AnimationController _thumbReturnController;
  Animation<double>? _thumbReturnAnim;

  void _handleExternalReset() {
    _releaseAllHeldControls(notifyVisual: true);
  }

  @override
  void initState() {
    super.initState();
    _thumbReturnController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 180),
    )..addListener(() {
        final anim = _thumbReturnAnim;
        if (anim != null && mounted) {
          setState(() => _scrollThumbOffset = anim.value);
        }
      });
    widget.resetListenable?.addListener(_handleExternalReset);
  }

  @override
  void didUpdateWidget(covariant VibeIosFloatingMouseOverlay oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.resetListenable != widget.resetListenable) {
      oldWidget.resetListenable?.removeListener(_handleExternalReset);
      widget.resetListenable?.addListener(_handleExternalReset);
    }
    if ((oldWidget.visible && !widget.visible) ||
        oldWidget.resetRevision != widget.resetRevision) {
      _releaseAllHeldControls(notifyVisual: false);
    }
  }

  @override
  void dispose() {
    widget.resetListenable?.removeListener(_handleExternalReset);
    _releaseAllHeldControls(notifyVisual: false);
    _thumbReturnController.dispose();
    super.dispose();
  }

  void _releaseAllHeldControls({bool notifyVisual = true}) {
    final releaseLeft = _leftPointerId != null;
    final releaseRight = _rightPointerId != null;
    final releaseMiddle = _middlePointerId != null;
    final releaseScroll = _scrollDragging;
    final hadHeldOrVisualState = releaseLeft ||
        releaseRight ||
        releaseMiddle ||
        _scrollPointerId != null ||
        releaseScroll ||
        _scrollThumbOffset != 0.0;

    _thumbReturnController.stop();
    _leftPointerId = null;
    _rightPointerId = null;
    _middlePointerId = null;
    _scrollPointerId = null;
    _scrollDragging = false;
    _scrollThumbOffset = 0.0;

    if (notifyVisual && hadHeldOrVisualState && mounted) {
      setState(() {});
    }

    if (releaseLeft) widget.onLeftUp();
    if (releaseRight) widget.onRightUp();
    if (releaseMiddle) widget.onMiddleUp();
    if (releaseScroll) (widget.onScrollCancel ?? widget.onScrollEnd)();
  }

  void _handleMouseButtonDown(VibeIosMouseButtonRole role, int pointer) {
    switch (role) {
      case VibeIosMouseButtonRole.left:
        if (_leftPointerId != null) return;
        setState(() => _leftPointerId = pointer);
        widget.onLeftDown();
        break;
      case VibeIosMouseButtonRole.right:
        if (_rightPointerId != null) return;
        setState(() => _rightPointerId = pointer);
        widget.onRightDown();
        break;
      case VibeIosMouseButtonRole.middle:
        if (_middlePointerId != null) return;
        setState(() => _middlePointerId = pointer);
        widget.onMiddleDown();
        break;
    }
  }

  void _handleMouseButtonUpOrCancel(VibeIosMouseButtonRole role, int pointer) {
    switch (role) {
      case VibeIosMouseButtonRole.left:
        if (_leftPointerId != pointer) return;
        setState(() => _leftPointerId = null);
        widget.onLeftUp();
        break;
      case VibeIosMouseButtonRole.right:
        if (_rightPointerId != pointer) return;
        setState(() => _rightPointerId = null);
        widget.onRightUp();
        break;
      case VibeIosMouseButtonRole.middle:
        if (_middlePointerId != pointer) return;
        setState(() => _middlePointerId = null);
        widget.onMiddleUp();
        break;
    }
  }

  void _animateThumbBackToCenter() {
    if (_scrollThumbOffset.abs() < 0.25) {
      if (mounted && _scrollThumbOffset != 0.0) {
        setState(() => _scrollThumbOffset = 0.0);
      }
      return;
    }
    _thumbReturnController.stop();
    _thumbReturnAnim = Tween<double>(
      begin: _scrollThumbOffset,
      end: 0.0,
    ).animate(
      CurvedAnimation(
        parent: _thumbReturnController,
        curve: Curves.easeOutCubic,
      ),
    );
    _thumbReturnController.forward(from: 0.0);
  }

  void _handleScrollPointerDown(PointerDownEvent event) {
    if (_scrollPointerId != null) return;
    _thumbReturnController.stop();
    _scrollPointerId = event.pointer;
    _scrollDragging = false;
    _scrollDownLocalY = event.localPosition.dy;
    _scrollLastLocalY = event.localPosition.dy;
  }

  void _handleScrollPointerMove(PointerMoveEvent event) {
    if (_scrollPointerId != event.pointer) return;
    final currentY = event.localPosition.dy;
    final stepRawDy = currentY - _scrollLastLocalY;
    _scrollLastLocalY = currentY;

    if (!_scrollDragging) {
      if ((currentY - _scrollDownLocalY).abs() <
          VibeIosFloatingMouseOverlay.kScrollDragSlopPt) {
        return;
      }
      _scrollDragging = true;
      widget.onScrollStart();
    }

    final nextVisual = (currentY - _scrollDownLocalY).clamp(
      -VibeIosFloatingMouseOverlay.kScrollMaxThumbOffset,
      VibeIosFloatingMouseOverlay.kScrollMaxThumbOffset,
    );
    if (mounted) {
      setState(() => _scrollThumbOffset = nextVisual.toDouble());
    }

    if (stepRawDy != 0.0) {
      final signedDy = widget.naturalScroll ? stepRawDy : -stepRawDy;
      final tsUs = event.timeStamp != Duration.zero
          ? event.timeStamp.inMicroseconds
          : DateTime.now().microsecondsSinceEpoch;
      widget.onScrollUpdate(signedDy, tsUs);
    }
  }

  void _handleScrollPointerUp(PointerUpEvent event) {
    if (_scrollPointerId != event.pointer) return;
    final wasDragging = _scrollDragging;
    final downY = _scrollDownLocalY;
    _scrollPointerId = null;
    _scrollDragging = false;

    if (wasDragging) {
      widget.onScrollEnd();
      _animateThumbBackToCenter();
      return;
    }

    const railH = VibeIosFloatingMouseOverlay.kScrollRailVisualHeight;
    if (downY < railH / 3.0) {
      widget.onScrollStep(VibeIosFloatingMouseOverlay.kScrollStepPixels);
    } else if (downY > (railH * 2.0) / 3.0) {
      widget.onScrollStep(-VibeIosFloatingMouseOverlay.kScrollStepPixels);
    }
  }

  void _handleScrollPointerCancel(PointerCancelEvent event) {
    if (_scrollPointerId != event.pointer) return;
    final wasDragging = _scrollDragging;
    _scrollPointerId = null;
    _scrollDragging = false;
    if (wasDragging) {
      (widget.onScrollCancel ?? widget.onScrollEnd)();
    }
    _animateThumbBackToCenter();
  }

  @override
  Widget build(BuildContext context) {
    if (!widget.visible) {
      return const SizedBox.shrink();
    }

    final l10n = VibeL10n.of(context);
    final viewportSize = MediaQuery.sizeOf(context);
    final viewPadding = MediaQuery.paddingOf(context);
    final shortSide = math.min(viewportSize.width, viewportSize.height);
    final isPhoneLandscape =
        shortSide < 600.0 && viewportSize.width > viewportSize.height;

    final double lrButtonSize = isPhoneLandscape ? 46.0 : 52.0;
    final double lrGap = isPhoneLandscape ? 16.0 : 44.0;
    final double lrBottom = widget.reservedBottomHeight +
        (isPhoneLandscape ? 16.0 : 28.0) +
        widget.bottomExtraOffset;
    final double rightBottom = widget.reservedBottomHeight +
        (isPhoneLandscape ? 16.0 : 28.0) +
        widget.bottomExtraOffset;

    final leftRightPair = Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        _FloatingMouseCircleButton(
          key: VibeIosFloatingMouseOverlay.leftButtonKey,
          role: VibeIosMouseButtonRole.left,
          diameter: lrButtonSize,
          pressed: _leftPointerId != null,
          semanticLabel: l10n.iosFloatingMouseLeftLabel,
          onPointerDownId: (p) =>
              _handleMouseButtonDown(VibeIosMouseButtonRole.left, p),
          onPointerUpOrCancelId: (p) =>
              _handleMouseButtonUpOrCancel(VibeIosMouseButtonRole.left, p),
        ),
        SizedBox(width: lrGap),
        _FloatingMouseCircleButton(
          key: VibeIosFloatingMouseOverlay.rightButtonKey,
          role: VibeIosMouseButtonRole.right,
          diameter: lrButtonSize,
          pressed: _rightPointerId != null,
          semanticLabel: l10n.iosFloatingMouseRightLabel,
          onPointerDownId: (p) =>
              _handleMouseButtonDown(VibeIosMouseButtonRole.right, p),
          onPointerUpOrCancelId: (p) =>
              _handleMouseButtonUpOrCancel(VibeIosMouseButtonRole.right, p),
        ),
      ],
    );

    return Stack(
      key: VibeIosFloatingMouseOverlay.overlayKey,
      fit: StackFit.expand,
      children: [
        if (isPhoneLandscape)
          Positioned(
            left: viewPadding.left + 16.0,
            bottom: lrBottom,
            child: leftRightPair,
          )
        else
          Positioned(
            left: 0,
            right: 0,
            bottom: lrBottom,
            child: Center(child: leftRightPair),
          ),
        Positioned(
          right: viewPadding.right + 12.0,
          bottom: rightBottom,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              _FloatingMouseCircleButton(
                key: VibeIosFloatingMouseOverlay.middleButtonKey,
                role: VibeIosMouseButtonRole.middle,
                diameter: 44.0,
                pressed: _middlePointerId != null,
                semanticLabel: l10n.iosFloatingMouseMiddleLabel,
                onPointerDownId: (p) =>
                    _handleMouseButtonDown(VibeIosMouseButtonRole.middle, p),
                onPointerUpOrCancelId: (p) => _handleMouseButtonUpOrCancel(
                  VibeIosMouseButtonRole.middle,
                  p,
                ),
              ),
              const SizedBox(height: 12),
              _buildScrollRail(l10n),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildScrollRail(VibeStrings l10n) {
    const railW = VibeIosFloatingMouseOverlay.kScrollRailVisualWidth;
    const railH = VibeIosFloatingMouseOverlay.kScrollRailVisualHeight;
    const hitW = VibeIosFloatingMouseOverlay.kScrollRailHitWidth;

    return Semantics(
      label: l10n.iosFloatingScrollRailLabel,
      child: Listener(
        key: VibeIosFloatingMouseOverlay.scrollRailKey,
        behavior: HitTestBehavior.opaque,
        onPointerDown: _handleScrollPointerDown,
        onPointerMove: _handleScrollPointerMove,
        onPointerUp: _handleScrollPointerUp,
        onPointerCancel: _handleScrollPointerCancel,
        child: SizedBox(
          width: hitW,
          height: railH,
          child: Center(
            child: Container(
              width: railW,
              height: railH,
              decoration: BoxDecoration(
                color: _scrollDragging
                    ? const Color.fromRGBO(30, 34, 43, 0.90)
                    : VibeIosFloatingMouseOverlay.kButtonFillIdle,
                borderRadius: BorderRadius.circular(railW / 2),
                border: Border.all(
                  color: _scrollDragging
                      ? const Color.fromRGBO(255, 255, 255, 0.65)
                      : VibeIosFloatingMouseOverlay.kButtonBorder,
                  width: 0.75,
                ),
              ),
              child: Stack(
                alignment: Alignment.center,
                children: [
                  Positioned(
                    top: 0,
                    left: 0,
                    right: 0,
                    height: railH / 3,
                    child: Semantics(
                      button: true,
                      label: l10n.iosFloatingScrollUpLabel,
                      child: const SizedBox(
                        key: VibeIosFloatingMouseOverlay.scrollUpZoneKey,
                        child: Align(
                          alignment: Alignment(0, -0.35),
                          child: Icon(
                            Icons.arrow_drop_up_rounded,
                            size: 18,
                            color: VibeIosFloatingMouseOverlay.kArrowColor,
                          ),
                        ),
                      ),
                    ),
                  ),
                  Positioned(
                    bottom: 0,
                    left: 0,
                    right: 0,
                    height: railH / 3,
                    child: Semantics(
                      button: true,
                      label: l10n.iosFloatingScrollDownLabel,
                      child: const SizedBox(
                        key: VibeIosFloatingMouseOverlay.scrollDownZoneKey,
                        child: Align(
                          alignment: Alignment(0, 0.35),
                          child: Icon(
                            Icons.arrow_drop_down_rounded,
                            size: 18,
                            color: VibeIosFloatingMouseOverlay.kArrowColor,
                          ),
                        ),
                      ),
                    ),
                  ),
                  Transform.translate(
                    offset: Offset(0, _scrollThumbOffset),
                    child: Container(
                      key: VibeIosFloatingMouseOverlay.scrollThumbKey,
                      width: 12,
                      height: 30,
                      decoration: BoxDecoration(
                        color: _scrollDragging
                            ? const Color(0xFFFFFFFF)
                            : VibeIosFloatingMouseOverlay.kThumbColor,
                        borderRadius: BorderRadius.circular(6),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _FloatingMouseCircleButton extends StatelessWidget {
  const _FloatingMouseCircleButton({
    super.key,
    required this.role,
    required this.diameter,
    required this.pressed,
    required this.semanticLabel,
    required this.onPointerDownId,
    required this.onPointerUpOrCancelId,
  });

  final VibeIosMouseButtonRole role;
  final double diameter;
  final bool pressed;
  final String semanticLabel;
  final void Function(int pointer) onPointerDownId;
  final void Function(int pointer) onPointerUpOrCancelId;

  @override
  Widget build(BuildContext context) {
    final hitSize = math.max(44.0, diameter);
    return Semantics(
      button: true,
      label: semanticLabel,
      child: Listener(
        behavior: HitTestBehavior.opaque,
        onPointerDown: (e) => onPointerDownId(e.pointer),
        onPointerUp: (e) => onPointerUpOrCancelId(e.pointer),
        onPointerCancel: (e) => onPointerUpOrCancelId(e.pointer),
        child: SizedBox(
          width: hitSize,
          height: hitSize,
          child: Center(
            child: Container(
              width: diameter,
              height: diameter,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: pressed
                    ? VibeIosFloatingMouseOverlay.kButtonFillPressed
                    : VibeIosFloatingMouseOverlay.kButtonFillIdle,
                border: Border.all(
                  color: pressed
                      ? const Color(0x88FFFFFF)
                      : VibeIosFloatingMouseOverlay.kButtonBorder,
                  width: 0.75,
                ),
              ),
              child: Center(
                child: SizedBox(
                  width: diameter * 0.42,
                  height: diameter * 0.50,
                  child: CustomPaint(
                    painter: _VibeMouseWireframePainter(
                      role: role,
                      pressed: pressed,
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _VibeMouseWireframePainter extends CustomPainter {
  const _VibeMouseWireframePainter({
    required this.role,
    required this.pressed,
  });

  final VibeIosMouseButtonRole role;
  final bool pressed;

  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width;
    final h = size.height;
    final r = w * 0.48;
    final splitY = h * 0.46;

    final bodyRRect = RRect.fromLTRBR(0, 0, w, h, Radius.circular(r));
    final bodyPath = Path()..addRRect(bodyRRect);

    final highlightColor =
        pressed ? const Color(0xFF111318) : const Color(0xFFF3F5F9);
    final outlineColor =
        pressed ? const Color(0xCC111318) : const Color(0xB89CA3AF);

    canvas.save();
    canvas.clipPath(bodyPath);
    if (role == VibeIosMouseButtonRole.left) {
      canvas.drawRect(
        Rect.fromLTRB(0, 0, w * 0.5, splitY),
        Paint()
          ..color = highlightColor
          ..style = PaintingStyle.fill,
      );
    } else if (role == VibeIosMouseButtonRole.right) {
      canvas.drawRect(
        Rect.fromLTRB(w * 0.5, 0, w, splitY),
        Paint()
          ..color = highlightColor
          ..style = PaintingStyle.fill,
      );
    }
    canvas.restore();

    final strokePaint = Paint()
      ..color = outlineColor
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.4
      ..strokeCap = StrokeCap.round;

    // Outer mouse shell
    canvas.drawRRect(bodyRRect, strokePaint);

    // Horizontal button divider
    canvas.drawLine(Offset(0.8, splitY), Offset(w - 0.8, splitY), strokePaint);

    // Vertical split between left and right buttons
    canvas.drawLine(Offset(w * 0.5, 0.8), Offset(w * 0.5, splitY), strokePaint);

    // Center wheel pill
    final wheelW = math.max(2.6, w * 0.16);
    final wheelH = math.max(5.5, h * 0.21);
    final wheelRect = RRect.fromRectAndRadius(
      Rect.fromCenter(
        center: Offset(w * 0.5, splitY * 0.55),
        width: wheelW,
        height: wheelH,
      ),
      Radius.circular(wheelW / 2),
    );
    if (role == VibeIosMouseButtonRole.middle) {
      canvas.drawRRect(
        wheelRect,
        Paint()
          ..color = highlightColor
          ..style = PaintingStyle.fill,
      );
    } else {
      canvas.drawRRect(
        wheelRect,
        Paint()
          ..color = const Color(0xFF1E222B)
          ..style = PaintingStyle.fill,
      );
      canvas.drawRRect(wheelRect, strokePaint..strokeWidth = 1.1);
    }
  }

  @override
  bool shouldRepaint(covariant _VibeMouseWireframePainter oldDelegate) {
    return oldDelegate.role != role || oldDelegate.pressed != pressed;
  }
}
