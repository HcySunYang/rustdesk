import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_hbb/common/vibe_display_utils.dart';

/// Immutable snapshot of external hardware input peripherals connected to iOS
/// or iPadOS (reported by `VibeIosInputObserver.swift` via `GCKeyboard` /
/// `GCMouse`).
@immutable
class VibeIosExternalPeripheralState {
  const VibeIosExternalPeripheralState({
    this.hasExternalKeyboard = false,
    this.hasExternalMouse = false,
    this.keyboardName = '',
    this.mouseName = '',
  });

  static const VibeIosExternalPeripheralState none =
      VibeIosExternalPeripheralState();

  final bool hasExternalKeyboard;
  final bool hasExternalMouse;
  final String keyboardName;
  final String mouseName;

  bool get hasAnyPeripheral => hasExternalKeyboard || hasExternalMouse;

  /// True when indirect pointing input (Magic Keyboard trackpad / Bluetooth
  /// mouse) is active and conflicting screen-touch interception should yield.
  bool get shouldSuppressTouchInterception => hasExternalMouse;

  /// True when an external keyboard is attached and the virtual bottom combo
  /// bar should default to collapsed (user can still manually reopen it).
  bool get shouldAutoCollapseVirtualBar => hasExternalKeyboard;

  factory VibeIosExternalPeripheralState.fromMap(Map<dynamic, dynamic>? raw) {
    if (raw == null) return none;
    return VibeIosExternalPeripheralState(
      hasExternalKeyboard: raw['hasExternalKeyboard'] == true,
      hasExternalMouse: raw['hasExternalMouse'] == true,
      keyboardName: (raw['keyboardName']?.toString() ?? '').trim(),
      mouseName: (raw['mouseName']?.toString() ?? '').trim(),
    );
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is VibeIosExternalPeripheralState &&
        other.hasExternalKeyboard == hasExternalKeyboard &&
        other.hasExternalMouse == hasExternalMouse &&
        other.keyboardName == keyboardName &&
        other.mouseName == mouseName;
  }

  @override
  int get hashCode =>
      Object.hash(hasExternalKeyboard, hasExternalMouse, keyboardName, mouseName);
}

/// Effective pointer interaction mode after combining user preference with
/// real-time external peripheral detection.
enum VibeIosEffectiveInputMode {
  trackpad,
  direct,
  peripheralPassthrough,
}

VibeIosEffectiveInputMode resolveVibeIosEffectiveInputMode({
  required VibeIosTouchMode preferredTouchMode,
  required VibeIosExternalPeripheralState peripherals,
  required bool isPhysicalMouseActive,
}) {
  if (peripherals.shouldSuppressTouchInterception || isPhysicalMouseActive) {
    return VibeIosEffectiveInputMode.peripheralPassthrough;
  }
  return preferredTouchMode == VibeIosTouchMode.direct
      ? VibeIosEffectiveInputMode.direct
      : VibeIosEffectiveInputMode.trackpad;
}

/// Returns true only for direct finger / stylus touch pointers, never for
/// indirect mouse / Magic Keyboard trackpad pointers.
bool isVibeIosTouchPointerKind(PointerDeviceKind kind) {
  return kind == PointerDeviceKind.touch ||
      kind == PointerDeviceKind.stylus ||
      kind == PointerDeviceKind.invertedStylus;
}

/// Computes the unzoomed baseline canvas scale for iOS remote viewports
/// (Adaptive fit scale or Original DPI-adjusted scale), mirroring
/// `CanvasModel.reset()` without hardcoding `1.0`.
double resolveVibeIosBaseCanvasScale({
  required String viewStyleName,
  required double viewStyleScale,
  required bool ignoreDpi,
  required double devicePixelRatio,
  required bool isPeerMacOS,
  required double? activeDisplayScale,
  required bool isAllDisplay,
}) {
  if (ignoreDpi && viewStyleName == 'original') {
    final dpr = devicePixelRatio > 0 ? devicePixelRatio : 1.0;
    if (isPeerMacOS &&
        !isAllDisplay &&
        activeDisplayScale != null &&
        activeDisplayScale >= 1.0) {
      final effectiveDivisor = math.min(dpr, activeDisplayScale);
      return 1.0 / (effectiveDivisor > 0 ? effectiveDivisor : 1.0);
    }
    return 1.0 / dpr;
  }
  return viewStyleScale;
}

/// Returns true when the current canvas scale deviates meaningfully from the
/// unzoomed fit/original baseline scale (using a relative threshold so Adaptive
/// mobile fit scales like `0.25–0.50` are evaluated accurately instead of
/// comparing against hardcoded `1.0`).
bool isVibeIosCanvasZoomed({
  required double currentScale,
  required double baseScale,
  double relativeThreshold = 0.05,
}) {
  if (!currentScale.isFinite || !baseScale.isFinite || baseScale <= 0) {
    return false;
  }
  return (currentScale - baseScale).abs() / baseScale > relativeThreshold;
}

/// Serializes asynchronous direct-touch `move` -> `mousedown` against
/// synchronous finger-lift / cancel `mouseup` so a fast drag or out-of-bounds
/// touch can never leave the remote Mac's left mouse button stuck down.
class VibeIosDirectDragGuard {
  int _generation = 0;
  bool _active = false;
  bool _downSent = false;

  bool get isActive => _active;
  bool get isDownSent => _downSent;

  Future<void> start({
    required Future<bool> Function() moveCursor,
    required Future<void> Function() sendLeftDown,
  }) async {
    final gen = ++_generation;
    _active = true;
    _downSent = false;
    final moved = await moveCursor();
    if (!_active || gen != _generation || !moved) {
      return;
    }
    _downSent = true;
    await sendLeftDown();
  }

  Future<void> end({
    required Future<void> Function() sendLeftUp,
  }) async {
    _generation++;
    _active = false;
    if (!_downSent) {
      return;
    }
    _downSent = false;
    await sendLeftUp();
  }

  void resetWithoutSending() {
    _generation++;
    _active = false;
    _downSent = false;
  }
}

/// Smooth macOS-like relative trackpad acceleration curve for single-finger
/// cursor movement on mobile screens.
///
/// - Slow precision moves (`<= 120 pt/s`): subtle `0.85x–1.0x` gain for pixel
///   accuracy on IDE tabs/icons.
/// - Medium moves (`120–650 pt/s`): smooth Hermite ramp up to `2.2x`.
/// - Fast swipes (`> 650 pt/s`): smooth capped boost up to `3.2x`.
Offset computeVibeIosTrackpadDelta(
  Offset rawDelta, {
  required int dtMs,
  double baseSensitivity = 1.0,
}) {
  if (rawDelta == Offset.zero || !rawDelta.dx.isFinite || !rawDelta.dy.isFinite) {
    return Offset.zero;
  }
  final safeDtMs = dtMs <= 0 ? 16 : dtMs.clamp(4, 100);
  final dist = rawDelta.distance;
  if (dist <= 0) return Offset.zero;

  final speedPtPerSec = dist / (safeDtMs / 1000.0);
  final double gain;
  if (speedPtPerSec <= 120.0) {
    gain = 0.85 + 0.15 * (speedPtPerSec / 120.0);
  } else if (speedPtPerSec <= 650.0) {
    final t = ((speedPtPerSec - 120.0) / 530.0).clamp(0.0, 1.0);
    final smooth = t * t * (3.0 - 2.0 * t);
    gain = 1.0 + 1.2 * smooth;
  } else {
    final extra = ((speedPtPerSec - 650.0) / 950.0).clamp(0.0, 1.0);
    gain = 2.2 + 1.0 * extra;
  }

  final factor = gain * baseSensitivity.clamp(0.4, 2.5);
  return Offset(rawDelta.dx * factor, rawDelta.dy * factor);
}

/// Output of [computeVibeIosSoftKeyboardCanvasShift].
@immutable
class VibeIosKeyboardOcclusionPlan {
  const VibeIosKeyboardOcclusionPlan({
    required this.active,
    required this.targetCanvasY,
    required this.deltaY,
    required this.visibleTop,
    required this.visibleBottom,
  });

  final bool active;
  final double targetCanvasY;
  final double deltaY;
  final double visibleTop;
  final double visibleBottom;
}

/// Computes the vertical canvas translation for bottom-panel occlusion
/// (unified Keyboard Dock and portrait Action Sheet) using a two-regime
/// flush-docking model (`docs/viberemote/ios/remote-ux-v2-spec.md` §3.5):
///
/// 1. **Fit regime** (`scaledContentHeight <= visibleHeight`, e.g. portrait
///    Adaptive mode): magnetically docks the bottom edge of the remote screen
///    flush against `visibleBottom` (`visibleBottom - scaledContentHeight`),
///    eliminating the black gap between the remote screen and keyboard/sheet.
///    When [baseCanvasY] is supplied (saved before the panel opened), uses
///    `max(safeTop, min(baseCanvasY, flushY))` so the screen never flickers
///    downward before a rising panel reaches it, yet follows panel shrink
///    bidirectionally without leaving a gap.
/// 2. **Overflow regime** (`scaledContentHeight > visibleHeight`, e.g.
///    landscape, zoomed-in, or tall sheet): constrains the canvas inside
///    `[visibleBottom - scaledContentHeight, safeTop]` (zero black gap above
///    the panel) while centering the remote cursor inside the `40%–55%`
///    golden band.
VibeIosKeyboardOcclusionPlan computeVibeIosSoftKeyboardCanvasShift({
  required double viewportHeight,
  required double keyboardInsetBottom,
  required double promptBarHeight,
  required double topBarHeight,
  required double cursorScreenY,
  required double currentCanvasY,
  required double scaledContentHeight,
  double? baseCanvasY,
}) {
  if (keyboardInsetBottom <= 0 || viewportHeight <= 0) {
    return VibeIosKeyboardOcclusionPlan(
      active: false,
      targetCanvasY: currentCanvasY,
      deltaY: 0.0,
      visibleTop: topBarHeight.clamp(0.0, viewportHeight),
      visibleBottom: viewportHeight,
    );
  }

  final safeTop = topBarHeight.clamp(0.0, viewportHeight * 0.4);
  final rawBottom = viewportHeight - keyboardInsetBottom - promptBarHeight;
  final visibleBottom = math.max(safeTop + 40.0, rawBottom);
  final visibleHeight = math.max(40.0, visibleBottom - safeTop);
  final contentHeight = math.max(scaledContentHeight, 0.0);

  // Regime A: Entire remote screen fits above the bottom panel -> flush-dock
  // right on top of the panel with zero black gap.
  if (contentHeight <= visibleHeight) {
    final flushY = visibleBottom - contentHeight;
    final double targetY;
    if (baseCanvasY != null && baseCanvasY.isFinite) {
      targetY = math.max(safeTop, math.min(baseCanvasY, flushY));
    } else {
      targetY = math.max(safeTop, flushY);
    }
    return VibeIosKeyboardOcclusionPlan(
      active: true,
      targetCanvasY: targetY,
      deltaY: targetY - currentCanvasY,
      visibleTop: safeTop,
      visibleBottom: visibleBottom,
    );
  }

  // Regime B: Remote screen exceeds unobstructed height -> keep bottom edge
  // flush/covered (never leaving a gap above the panel) and center cursor in
  // the 40%–55% golden band (target 47.5%).
  final minCanvasY = visibleBottom - contentHeight;
  final maxCanvasY = safeTop;

  final goldenLow = safeTop + visibleHeight * 0.40;
  final goldenHigh = safeTop + visibleHeight * 0.55;
  final goldenMid = safeTop + visibleHeight * 0.475;

  if (cursorScreenY >= goldenLow && cursorScreenY <= goldenHigh) {
    final clampedCurrentY =
        currentCanvasY.clamp(minCanvasY, maxCanvasY).toDouble();
    return VibeIosKeyboardOcclusionPlan(
      active: true,
      targetCanvasY: clampedCurrentY,
      deltaY: clampedCurrentY - currentCanvasY,
      visibleTop: safeTop,
      visibleBottom: visibleBottom,
    );
  }

  final desiredRawY = currentCanvasY + (goldenMid - cursorScreenY);
  final clampedY = desiredRawY.clamp(minCanvasY, maxCanvasY).toDouble();

  return VibeIosKeyboardOcclusionPlan(
    active: true,
    targetCanvasY: clampedY,
    deltaY: clampedY - currentCanvasY,
    visibleTop: safeTop,
    visibleBottom: visibleBottom,
  );
}

/// Computes the restored vertical canvas offset when bottom-panel occlusion
/// closes (`occlusionBottom <= 0`).
///
/// Restores [savedBaseCanvasY] directly when zoom scale did not change while
/// the panel was open. If the user manually pinched/zoomed while the panel was
/// open, avoids jumping back to a stale pre-zoom offset: re-centers if the new
/// scaled content fits inside [viewportHeight], or clamps cleanly within
/// `[viewportHeight - scaledContentHeight, 0.0]` otherwise.
double computeVibeIosBottomOcclusionRestoreY({
  required double viewportHeight,
  required double currentCanvasY,
  required double currentScale,
  required double scaledContentHeight,
  required double? savedBaseCanvasY,
  required double? savedBaseScale,
}) {
  if (savedBaseCanvasY == null || !savedBaseCanvasY.isFinite) {
    return currentCanvasY;
  }
  final scaleUnchanged = savedBaseScale == null ||
      !savedBaseScale.isFinite ||
      (currentScale - savedBaseScale).abs() <= 0.005;
  if (scaleUnchanged) {
    return savedBaseCanvasY;
  }
  if (viewportHeight <= 0 || !scaledContentHeight.isFinite) {
    return currentCanvasY;
  }
  final contentHeight = math.max(scaledContentHeight, 0.0);
  if (contentHeight <= viewportHeight) {
    return (viewportHeight - contentHeight) / 2.0;
  }
  final minY = viewportHeight - contentHeight;
  return currentCanvasY.clamp(minY, 0.0).toDouble();
}

/// Sub-pixel continuous scroll accumulator and macOS `NSScrollView`-matched
/// exponential-decay momentum stepper (`tau = 0.325s`) for two-finger smooth
/// scrolling on iOS / iPadOS.
class VibeIosSmoothScrollAccumulator {
  static const double kMomentumTauSec = 0.325;
  static const double kMomentumStartSpeedPxPerSec = 60.0;
  static const double kMomentumStopSpeedPxPerSec = 15.0;
  static const int kMinVelocityDtUs = 4000;
  static const int kMaxVelocityDtUs = 100000;
  static const int kMinMomentumDtUs = 4000;
  static const int kMaxMomentumDtUs = 50000;
  static const double kDefaultInitialDtSec = 0.016;

  Offset _scrollUnsent = Offset.zero;
  Offset _flingUnsent = Offset.zero;
  Offset _velocityPxPerSec = Offset.zero;
  int _lastUpdateUs = 0;
  bool _scrollBegan = false;
  bool _momentumBegan = false;

  Offset get velocityPxPerSec => _velocityPxPerSec;
  bool get scrollBegan => _scrollBegan;

  void resetGesture() {
    _scrollUnsent = Offset.zero;
    _scrollBegan = false;
    _velocityPxPerSec = Offset.zero;
    _lastUpdateUs = 0;
  }

  void resetMomentum() {
    _flingUnsent = Offset.zero;
    _momentumBegan = false;
  }

  ({int x, int y, String phase})? consumeMacTrackpadScroll(
    Offset delta, {
    required int timestampUs,
  }) {
    final double dtSec;
    if (_lastUpdateUs <= 0) {
      dtSec = kDefaultInitialDtSec;
    } else {
      final rawDtUs = timestampUs - _lastUpdateUs;
      dtSec = rawDtUs <= 0
          ? kDefaultInitialDtSec
          : rawDtUs.clamp(kMinVelocityDtUs, kMaxVelocityDtUs) / 1000000.0;
    }
    _lastUpdateUs = timestampUs;

    final instantVelocity = Offset(delta.dx / dtSec, delta.dy / dtSec);
    if (_velocityPxPerSec == Offset.zero) {
      _velocityPxPerSec = instantVelocity;
    } else {
      _velocityPxPerSec = Offset(
        0.6 * instantVelocity.dx + 0.4 * _velocityPxPerSec.dx,
        0.6 * instantVelocity.dy + 0.4 * _velocityPxPerSec.dy,
      );
    }

    _scrollUnsent += delta;
    final x = _scrollUnsent.dx.truncate();
    final y = _scrollUnsent.dy.truncate();
    _scrollUnsent -= Offset(x.toDouble(), y.toDouble());
    if (x == 0 && y == 0) return null;

    final phase = _scrollBegan ? 'changed' : 'began';
    _scrollBegan = true;
    return (x: x, y: y, phase: phase);
  }

  ({
    Offset nextVelocity,
    int x,
    int y,
    String? phase,
    bool finished,
    bool emitMomentumEnd,
  }) stepMacMomentum(Offset velocity, double dtSec) {
    final clampedDt = dtSec.clamp(
      kMinMomentumDtUs / 1000000.0,
      kMaxMomentumDtUs / 1000000.0,
    );
    final decay = math.exp(-clampedDt / kMomentumTauSec);
    final displacementScale = kMomentumTauSec * (1.0 - decay);
    final step = Offset(
      velocity.dx * displacementScale,
      velocity.dy * displacementScale,
    );
    final nextVelocity = Offset(velocity.dx * decay, velocity.dy * decay);

    _flingUnsent += step;
    final x = _flingUnsent.dx.truncate();
    final y = _flingUnsent.dy.truncate();
    _flingUnsent -= Offset(x.toDouble(), y.toDouble());

    String? phase;
    if (x != 0 || y != 0) {
      phase = _momentumBegan ? 'momentum_continue' : 'momentum_begin';
      _momentumBegan = true;
    }

    final finished = nextVelocity.distance < kMomentumStopSpeedPxPerSec;
    var emitMomentumEnd = false;
    if (finished && _momentumBegan) {
      emitMomentumEnd = true;
      _momentumBegan = false;
      _flingUnsent = Offset.zero;
    } else if (finished) {
      _flingUnsent = Offset.zero;
    }

    return (
      nextVelocity: nextVelocity,
      x: x,
      y: y,
      phase: phase,
      finished: finished,
      emitMomentumEnd: emitMomentumEnd,
    );
  }

  bool cancelMomentum() {
    final shouldEmitEnd = _momentumBegan;
    _momentumBegan = false;
    _flingUnsent = Offset.zero;
    return shouldEmitEnd;
  }
}

/// Callbacks emitted by [VibeIosTouchGestureStateMachine].
class VibeIosTouchCallbacks {
  const VibeIosTouchCallbacks({
    this.onRelativeCursorMove,
    this.onLeftClick,
    this.onLeftDoubleClick,
    this.onLeftDragStart,
    this.onLeftDragEnd,
    this.onRightClick,
    this.onDirectTap,
    this.onDirectDoubleTap,
    this.onDirectRightClick,
    this.onDirectDragStart,
    this.onDirectDragUpdate,
    this.onDirectDragEnd,
    this.onTwoFingerScrollStart,
    this.onTwoFingerScrollUpdate,
    this.onTwoFingerScrollEnd,
    this.onPinchZoom,
    this.onResetZoom,
    this.onThreeFingerSwipe,
  });

  final void Function(Offset delta, Offset localPosition)? onRelativeCursorMove;
  final VoidCallback? onLeftClick;
  final VoidCallback? onLeftDoubleClick;
  final VoidCallback? onLeftDragStart;
  final VoidCallback? onLeftDragEnd;
  final VoidCallback? onRightClick;

  final void Function(Offset localPosition)? onDirectTap;
  final void Function(Offset localPosition)? onDirectDoubleTap;
  final void Function(Offset localPosition)? onDirectRightClick;
  final void Function(Offset localPosition)? onDirectDragStart;
  final void Function(Offset localPosition)? onDirectDragUpdate;
  final VoidCallback? onDirectDragEnd;

  final VoidCallback? onTwoFingerScrollStart;
  final void Function(Offset delta, int timestampUs)? onTwoFingerScrollUpdate;
  final VoidCallback? onTwoFingerScrollEnd;

  final void Function(double scaleRatio, Offset focalPoint, Offset focalDelta)?
      onPinchZoom;
  final VoidCallback? onResetZoom;
  final void Function(bool isSwipeUp)? onThreeFingerSwipe;
}

enum _TouchPhase {
  idle,
  oneFingerPending,
  oneFingerMove,
  tapAndDrag,
  directDrag,
  twoFingerPending,
  twoFingerScroll,
  twoFingerPinch,
  threeFingerPending,
  threeFingerConsumed,
}

class _ActiveTouchPoint {
  _ActiveTouchPoint({
    required this.pointer,
    required this.startLocal,
    required this.local,
    required this.global,
    required this.downTimeMs,
    required this.lastTimeMs,
  });

  final int pointer;
  final Offset startLocal;
  Offset local;
  Offset global;
  final int downTimeMs;
  int lastTimeMs;
}

/// Pure pointer-driven multi-touch gesture state machine supporting:
/// - **Trackpad Mode** (iPhone default): accelerated single-finger relative
///   cursor, single tap left click, double tap left double click, tap-and-drag
///   left drag, two-finger tap right click, two-finger continuous pixel scroll,
///   two-finger pinch lossless zoom, two-finger double tap zoom reset, and
///   three-finger swipe toggle.
/// - **Direct Touch Mode** (iPad optional): direct tap, direct double tap,
///   direct long-press right click, direct drag, plus full 2-finger & 3-finger
///   multi-touch gestures.
class VibeIosTouchGestureStateMachine {
  VibeIosTouchGestureStateMachine({
    required VibeIosTouchMode mode,
    required this.callbacks,
    this.baseSensitivity = 1.0,
    this.isViewOnly = false,
    this.isCanvasZoomed,
    this.shouldIgnoreTouch,
    this.scheduleTimer,
  }) : _mode = mode;

  static const int kTapMaxDurationMs = 260;
  static const double kTapMaxMovementPt = 10.0;
  static const int kDoubleTapWindowMs = 280;
  static const double kDoubleTapMaxDistancePt = 28.0;
  static const double kMoveStartThresholdPt = 6.0;
  static const double kTapAndDragThresholdPt = 8.0;
  static const int kDirectLongPressMs = 420;
  static const int kTwoFingerTapMaxDurationMs = 280;
  static const double kTwoFingerTapMaxMovePt = 14.0;
  static const double kTwoFingerPinchSpanDeltaPt = 18.0;
  static const double kTwoFingerPinchRatioThreshold = 0.12;
  static const double kTwoFingerScrollStartPt = 10.0;
  static const int kTwoFingerDoubleTapWindowMs = 340;
  static const double kThreeFingerSwipeThresholdPt = 36.0;

  VibeIosTouchMode _mode;
  VibeIosTouchCallbacks callbacks;
  double baseSensitivity;
  bool isViewOnly;
  bool Function()? isCanvasZoomed;
  bool Function(Offset globalPosition)? shouldIgnoreTouch;
  Timer Function(Duration duration, VoidCallback callback)? scheduleTimer;

  final Map<int, _ActiveTouchPoint> _pointers = <int, _ActiveTouchPoint>{};
  _TouchPhase _phase = _TouchPhase.idle;

  // Single-finger tap / double-tap / tap-and-drag memory.
  int? _lastSingleTapUpMs;
  Offset? _lastSingleTapLocal;
  bool _pendingSecondTapWindow = false;
  bool _directLongPressFired = false;
  Timer? _directLongPressTimer;

  // Two-finger gesture memory.
  int _twoFingerStartMs = 0;
  Offset _twoFingerStartCentroid = Offset.zero;
  Offset _twoFingerLastCentroid = Offset.zero;
  double _twoFingerStartSpan = 0.0;
  double _twoFingerLastSpan = 0.0;
  int? _lastTwoFingerTapUpMs;
  Timer? _deferredTwoFingerRightClickTimer;

  // Three-finger gesture memory.
  Offset _threeFingerStartCentroid = Offset.zero;

  VibeIosTouchMode get mode => _mode;

  bool get isDragActive =>
      _phase == _TouchPhase.tapAndDrag || _phase == _TouchPhase.directDrag;

  bool get isTwoFingerScrollActive => _phase == _TouchPhase.twoFingerScroll;

  void updateMode(VibeIosTouchMode nextMode) {
    if (_mode == nextMode) return;
    cancelAll();
    _mode = nextMode;
  }

  void dispose() {
    cancelAll();
  }

  void cancelAll() {
    _cancelDirectLongPressTimer();
    _cancelDeferredTwoFingerRightClick();
    if (_phase == _TouchPhase.tapAndDrag) {
      callbacks.onLeftDragEnd?.call();
    } else if (_phase == _TouchPhase.directDrag) {
      callbacks.onDirectDragEnd?.call();
    } else if (_phase == _TouchPhase.twoFingerScroll) {
      callbacks.onTwoFingerScrollEnd?.call();
    }
    _pointers.clear();
    _phase = _TouchPhase.idle;
    _pendingSecondTapWindow = false;
    _directLongPressFired = false;
    _lastSingleTapUpMs = null;
    _lastSingleTapLocal = null;
    _lastTwoFingerTapUpMs = null;
  }

  void handlePointerDown({
    required int pointer,
    required PointerDeviceKind kind,
    required Offset localPosition,
    required Offset globalPosition,
    required int timestampMs,
  }) {
    if (!isVibeIosTouchPointerKind(kind)) return;
    if (shouldIgnoreTouch?.call(globalPosition) == true) return;

    _pointers[pointer] = _ActiveTouchPoint(
      pointer: pointer,
      startLocal: localPosition,
      local: localPosition,
      global: globalPosition,
      downTimeMs: timestampMs,
      lastTimeMs: timestampMs,
    );

    final count = _pointers.length;
    if (count == 1) {
      _directLongPressFired = false;
      final withinDoubleWindow = _lastSingleTapUpMs != null &&
          _lastSingleTapLocal != null &&
          (timestampMs - _lastSingleTapUpMs!) <= kDoubleTapWindowMs &&
          (localPosition - _lastSingleTapLocal!).distance <=
              kDoubleTapMaxDistancePt;
      _pendingSecondTapWindow = withinDoubleWindow;
      _phase = _TouchPhase.oneFingerPending;

      if (_mode == VibeIosTouchMode.direct && !isViewOnly) {
        _scheduleDirectLongPressTimer(pointer, localPosition);
      }
      return;
    }

    // Upgrading from 1-finger to 2+ fingers: cleanly release any active drag.
    _cancelDirectLongPressTimer();
    if (_phase == _TouchPhase.tapAndDrag) {
      callbacks.onLeftDragEnd?.call();
    } else if (_phase == _TouchPhase.directDrag) {
      callbacks.onDirectDragEnd?.call();
    }
    _pendingSecondTapWindow = false;
    _lastSingleTapUpMs = null;
    _lastSingleTapLocal = null;

    if (count == 2) {
      final pts = _pointers.values.toList(growable: false);
      final centroid = (pts[0].local + pts[1].local) / 2.0;
      final span = (pts[0].local - pts[1].local).distance;
      _twoFingerStartMs = timestampMs;
      _twoFingerStartCentroid = centroid;
      _twoFingerLastCentroid = centroid;
      _twoFingerStartSpan = span;
      _twoFingerLastSpan = span;
      _phase = _TouchPhase.twoFingerPending;
      return;
    }

    if (count == 3) {
      if (_phase == _TouchPhase.twoFingerScroll) {
        callbacks.onTwoFingerScrollEnd?.call();
      }
      _cancelDeferredTwoFingerRightClick();
      _threeFingerStartCentroid = _centroidOfActivePointers();
      _phase = _TouchPhase.threeFingerPending;
    }
  }

  void handlePointerMove({
    required int pointer,
    required PointerDeviceKind kind,
    required Offset localPosition,
    required Offset globalPosition,
    required int timestampMs,
    int? timestampUs,
  }) {
    if (!isVibeIosTouchPointerKind(kind)) return;
    final active = _pointers[pointer];
    if (active == null) return;

    final rawDelta = localPosition - active.local;
    final dtMs = timestampMs - active.lastTimeMs;
    active.local = localPosition;
    active.global = globalPosition;
    active.lastTimeMs = timestampMs;

    final count = _pointers.length;
    if (count == 1) {
      final totalMove = (localPosition - active.startLocal).distance;
      if (_mode == VibeIosTouchMode.trackpad) {
        if (_phase == _TouchPhase.oneFingerPending) {
          if (_pendingSecondTapWindow && totalMove >= kTapAndDragThresholdPt) {
            _phase = _TouchPhase.tapAndDrag;
            _pendingSecondTapWindow = false;
            _lastSingleTapUpMs = null;
            _lastSingleTapLocal = null;
            if (!isViewOnly) {
              callbacks.onLeftDragStart?.call();
            }
          } else if (!_pendingSecondTapWindow &&
              totalMove >= kMoveStartThresholdPt) {
            _phase = _TouchPhase.oneFingerMove;
            _lastSingleTapUpMs = null;
            _lastSingleTapLocal = null;
          }
        }
        if ((_phase == _TouchPhase.oneFingerMove ||
                _phase == _TouchPhase.tapAndDrag) &&
            !isViewOnly) {
          final accelerated = computeVibeIosTrackpadDelta(
            rawDelta,
            dtMs: dtMs,
            baseSensitivity: baseSensitivity,
          );
          if (accelerated != Offset.zero) {
            callbacks.onRelativeCursorMove?.call(accelerated, localPosition);
          }
        }
      } else {
        // Direct touch mode
        if (_phase == _TouchPhase.oneFingerPending &&
            !_directLongPressFired &&
            totalMove >= kTapAndDragThresholdPt) {
          _cancelDirectLongPressTimer();
          _phase = _TouchPhase.directDrag;
          _pendingSecondTapWindow = false;
          _lastSingleTapUpMs = null;
          _lastSingleTapLocal = null;
          if (!isViewOnly) {
            callbacks.onDirectDragStart?.call(active.startLocal);
            callbacks.onDirectDragUpdate?.call(localPosition);
          }
        } else if (_phase == _TouchPhase.directDrag && !isViewOnly) {
          callbacks.onDirectDragUpdate?.call(localPosition);
        }
      }
      return;
    }

    if (count == 2) {
      final pts = _pointers.values.toList(growable: false);
      final centroid = (pts[0].local + pts[1].local) / 2.0;
      final span = (pts[0].local - pts[1].local).distance;
      final centroidDelta = centroid - _twoFingerLastCentroid;
      final totalCentroidMove = (centroid - _twoFingerStartCentroid).distance;
      final totalSpanDelta = (span - _twoFingerStartSpan).abs();
      final ratioChange = _twoFingerStartSpan >= 40.0
          ? (span / _twoFingerStartSpan - 1.0).abs()
          : 0.0;

      if (_phase == _TouchPhase.twoFingerPending) {
        if (totalSpanDelta >= kTwoFingerPinchSpanDeltaPt ||
            ratioChange >= kTwoFingerPinchRatioThreshold) {
          _cancelDeferredTwoFingerRightClick();
          _phase = _TouchPhase.twoFingerPinch;
        } else if (totalCentroidMove >= kTwoFingerScrollStartPt) {
          _cancelDeferredTwoFingerRightClick();
          _phase = _TouchPhase.twoFingerScroll;
          if (!isViewOnly) {
            callbacks.onTwoFingerScrollStart?.call();
          }
        }
      }

      if (_phase == _TouchPhase.twoFingerPinch) {
        final safePrevSpan = math.max(_twoFingerLastSpan, 1.0);
        final scaleRatio = span / safePrevSpan;
        callbacks.onPinchZoom?.call(scaleRatio, centroid, centroidDelta);
      } else if (_phase == _TouchPhase.twoFingerScroll && !isViewOnly) {
        callbacks.onTwoFingerScrollUpdate?.call(
          centroidDelta,
          timestampUs ?? (timestampMs * 1000),
        );
      }

      _twoFingerLastCentroid = centroid;
      _twoFingerLastSpan = span;
      return;
    }

    if (count >= 3 && _phase == _TouchPhase.threeFingerPending) {
      final centroid = _centroidOfActivePointers();
      final dy = centroid.dy - _threeFingerStartCentroid.dy;
      if (dy.abs() >= kThreeFingerSwipeThresholdPt) {
        _phase = _TouchPhase.threeFingerConsumed;
        callbacks.onThreeFingerSwipe?.call(dy < 0);
      }
    }
  }

  void handlePointerUp({
    required int pointer,
    required PointerDeviceKind kind,
    required Offset localPosition,
    required int timestampMs,
  }) {
    if (!isVibeIosTouchPointerKind(kind)) return;
    final active = _pointers.remove(pointer);
    if (active == null) return;

    final remaining = _pointers.length;

    if (remaining == 0) {
      _cancelDirectLongPressTimer();
      final elapsed = timestampMs - active.downTimeMs;
      final totalMove = (localPosition - active.startLocal).distance;

      switch (_phase) {
        case _TouchPhase.oneFingerPending:
          if (!_directLongPressFired &&
              elapsed <= kTapMaxDurationMs &&
              totalMove <= kTapMaxMovementPt) {
            if (_mode == VibeIosTouchMode.trackpad) {
              if (_pendingSecondTapWindow) {
                _pendingSecondTapWindow = false;
                _lastSingleTapUpMs = null;
                _lastSingleTapLocal = null;
                if (!isViewOnly) {
                  callbacks.onLeftDoubleClick?.call();
                }
              } else {
                _lastSingleTapUpMs = timestampMs;
                _lastSingleTapLocal = localPosition;
                if (!isViewOnly) {
                  callbacks.onLeftClick?.call();
                }
              }
            } else {
              // Direct touch mode
              if (_pendingSecondTapWindow) {
                _pendingSecondTapWindow = false;
                _lastSingleTapUpMs = null;
                _lastSingleTapLocal = null;
                if (!isViewOnly) {
                  callbacks.onDirectDoubleTap?.call(localPosition);
                }
              } else {
                _lastSingleTapUpMs = timestampMs;
                _lastSingleTapLocal = localPosition;
                if (!isViewOnly) {
                  callbacks.onDirectTap?.call(localPosition);
                }
              }
            }
          }
          break;
        case _TouchPhase.tapAndDrag:
          if (!isViewOnly) {
            callbacks.onLeftDragEnd?.call();
          }
          break;
        case _TouchPhase.directDrag:
          if (!isViewOnly) {
            callbacks.onDirectDragEnd?.call();
          }
          break;
        case _TouchPhase.twoFingerPending:
          _handleTwoFingerTapComplete(timestampMs);
          break;
        case _TouchPhase.twoFingerScroll:
          if (!isViewOnly) {
            callbacks.onTwoFingerScrollEnd?.call();
          }
          break;
        case _TouchPhase.idle:
        case _TouchPhase.oneFingerMove:
        case _TouchPhase.twoFingerPinch:
        case _TouchPhase.threeFingerPending:
        case _TouchPhase.threeFingerConsumed:
          break;
      }

      _phase = _TouchPhase.idle;
      _pendingSecondTapWindow = false;
      _directLongPressFired = false;
      return;
    }

    // One finger lifted while another remains down during a 2-finger gesture:
    // end scroll immediately so residual 1-finger lift doesn't jump cursor.
    if (_phase == _TouchPhase.twoFingerScroll) {
      if (!isViewOnly) {
        callbacks.onTwoFingerScrollEnd?.call();
      }
      _phase = _TouchPhase.threeFingerConsumed;
    } else if (_phase == _TouchPhase.twoFingerPinch) {
      _phase = _TouchPhase.threeFingerConsumed;
    }
  }

  void handlePointerCancel({
    required int pointer,
    required PointerDeviceKind kind,
  }) {
    if (!isVibeIosTouchPointerKind(kind)) return;
    if (!_pointers.containsKey(pointer)) return;
    cancelAll();
  }

  void _handleTwoFingerTapComplete(int timestampMs) {
    final elapsed = timestampMs - _twoFingerStartMs;
    final centroidMove =
        (_twoFingerLastCentroid - _twoFingerStartCentroid).distance;
    final spanDelta = (_twoFingerLastSpan - _twoFingerStartSpan).abs();
    if (elapsed > kTwoFingerTapMaxDurationMs ||
        centroidMove > kTwoFingerTapMaxMovePt ||
        spanDelta > kTwoFingerPinchSpanDeltaPt) {
      return;
    }

    final isSecondTwoFingerTap = _lastTwoFingerTapUpMs != null &&
        (timestampMs - _lastTwoFingerTapUpMs!) <= kTwoFingerDoubleTapWindowMs;

    if (isSecondTwoFingerTap) {
      _cancelDeferredTwoFingerRightClick();
      _lastTwoFingerTapUpMs = null;
      callbacks.onResetZoom?.call();
      return;
    }

    _lastTwoFingerTapUpMs = timestampMs;
    final tapCentroid = _twoFingerStartCentroid;
    void emitRightClick() {
      if (isViewOnly) return;
      if (_mode == VibeIosTouchMode.direct) {
        callbacks.onDirectRightClick?.call(tapCentroid);
      } else {
        callbacks.onRightClick?.call();
      }
    }

    if (isCanvasZoomed?.call() == true) {
      // Defer right-click briefly while zoomed so a 2-finger double-tap zoom
      // reset never triggers a spurious remote context menu.
      _cancelDeferredTwoFingerRightClick();
      final factory = scheduleTimer ?? Timer.new;
      _deferredTwoFingerRightClickTimer = factory(
        const Duration(milliseconds: kTwoFingerDoubleTapWindowMs),
        () {
          _deferredTwoFingerRightClickTimer = null;
          emitRightClick();
        },
      );
    } else {
      emitRightClick();
    }
  }

  void _scheduleDirectLongPressTimer(int pointer, Offset localPosition) {
    _cancelDirectLongPressTimer();
    final factory = scheduleTimer ?? Timer.new;
    _directLongPressTimer = factory(
      const Duration(milliseconds: kDirectLongPressMs),
      () {
        _directLongPressTimer = null;
        if (_phase != _TouchPhase.oneFingerPending) return;
        final active = _pointers[pointer];
        if (active == null) return;
        if ((active.local - active.startLocal).distance > kTapMaxMovementPt) {
          return;
        }
        _directLongPressFired = true;
        _pendingSecondTapWindow = false;
        _lastSingleTapUpMs = null;
        _lastSingleTapLocal = null;
        if (!isViewOnly) {
          callbacks.onDirectRightClick?.call(active.local);
        }
      },
    );
  }

  void _cancelDirectLongPressTimer() {
    _directLongPressTimer?.cancel();
    _directLongPressTimer = null;
  }

  void _cancelDeferredTwoFingerRightClick() {
    _deferredTwoFingerRightClickTimer?.cancel();
    _deferredTwoFingerRightClickTimer = null;
  }

  Offset _centroidOfActivePointers() {
    if (_pointers.isEmpty) return Offset.zero;
    var sx = 0.0;
    var sy = 0.0;
    for (final p in _pointers.values) {
      sx += p.local.dx;
      sy += p.local.dy;
    }
    return Offset(sx / _pointers.length, sy / _pointers.length);
  }
}

/// Interactive touch surface wrapping the remote iOS canvas.
///
/// Automatically yields touch interception when an external mouse/trackpad
/// passthrough is active (`VibeIosEffectiveInputMode.peripheralPassthrough`) so
/// Bluetooth mice and iPad Magic Keyboard trackpads flow directly to
/// `RawPointerMouseRegion` with zero arena conflict.
class VibeIosTouchGestureRegion extends StatefulWidget {
  const VibeIosTouchGestureRegion({
    super.key,
    required this.effectiveMode,
    required this.isViewOnly,
    required this.isCanvasZoomed,
    required this.callbacks,
    required this.child,
    this.shouldIgnoreTouch,
    this.baseSensitivity = 1.0,
  });

  final VibeIosEffectiveInputMode effectiveMode;
  final bool isViewOnly;
  final bool Function() isCanvasZoomed;
  final VibeIosTouchCallbacks callbacks;
  final bool Function(Offset globalPosition)? shouldIgnoreTouch;
  final double baseSensitivity;
  final Widget child;

  @override
  State<VibeIosTouchGestureRegion> createState() =>
      _VibeIosTouchGestureRegionState();
}

class _VibeIosTouchGestureRegionState extends State<VibeIosTouchGestureRegion> {
  late final VibeIosTouchGestureStateMachine _machine;

  VibeIosTouchMode get _resolvedTouchMode =>
      widget.effectiveMode == VibeIosEffectiveInputMode.direct
          ? VibeIosTouchMode.direct
          : VibeIosTouchMode.trackpad;

  @override
  void initState() {
    super.initState();
    _machine = VibeIosTouchGestureStateMachine(
      mode: _resolvedTouchMode,
      callbacks: widget.callbacks,
      baseSensitivity: widget.baseSensitivity,
      isViewOnly: widget.isViewOnly,
      isCanvasZoomed: widget.isCanvasZoomed,
      shouldIgnoreTouch: widget.shouldIgnoreTouch,
    );
  }

  @override
  void didUpdateWidget(covariant VibeIosTouchGestureRegion oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.effectiveMode ==
        VibeIosEffectiveInputMode.peripheralPassthrough) {
      _machine.cancelAll();
    } else if (_machine.mode != _resolvedTouchMode) {
      _machine.updateMode(_resolvedTouchMode);
    }
    _machine
      ..callbacks = widget.callbacks
      ..baseSensitivity = widget.baseSensitivity
      ..isViewOnly = widget.isViewOnly
      ..isCanvasZoomed = widget.isCanvasZoomed
      ..shouldIgnoreTouch = widget.shouldIgnoreTouch;
  }

  @override
  void dispose() {
    _machine.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (widget.effectiveMode ==
        VibeIosEffectiveInputMode.peripheralPassthrough) {
      return widget.child;
    }
    return Listener(
      behavior: HitTestBehavior.opaque,
      onPointerDown: (e) => _machine.handlePointerDown(
        pointer: e.pointer,
        kind: e.kind,
        localPosition: e.localPosition,
        globalPosition: e.position,
        timestampMs: e.timeStamp != Duration.zero
            ? e.timeStamp.inMilliseconds
            : DateTime.now().millisecondsSinceEpoch,
      ),
      onPointerMove: (e) => _machine.handlePointerMove(
        pointer: e.pointer,
        kind: e.kind,
        localPosition: e.localPosition,
        globalPosition: e.position,
        timestampMs: e.timeStamp != Duration.zero
            ? e.timeStamp.inMilliseconds
            : DateTime.now().millisecondsSinceEpoch,
        timestampUs: e.timeStamp != Duration.zero
            ? e.timeStamp.inMicroseconds
            : DateTime.now().microsecondsSinceEpoch,
      ),
      onPointerUp: (e) => _machine.handlePointerUp(
        pointer: e.pointer,
        kind: e.kind,
        localPosition: e.localPosition,
        timestampMs: e.timeStamp != Duration.zero
            ? e.timeStamp.inMilliseconds
            : DateTime.now().millisecondsSinceEpoch,
      ),
      onPointerCancel: (e) => _machine.handlePointerCancel(
        pointer: e.pointer,
        kind: e.kind,
      ),
      child: widget.child,
    );
  }
}
