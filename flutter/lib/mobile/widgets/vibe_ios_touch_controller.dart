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

/// Computes the next pinch scale with progressive UIScrollView-like rubber-band
/// damping when shrinking below steady-state [minScale] (`s_fit`) toward
/// [minOvershootScale] (`0.72 * s_fit`), while preserving exact 1:1 scaling
/// inside `[minScale, maxScale]` and smooth zero-jump outward recovery
/// (`docs/viberemote/ios/remote-ux-v2-spec.md` §3.6).
double computeVibeIosRubberBandPinchScale({
  required double currentScale,
  required double scaleRatio,
  required double minScale,
  required double minOvershootScale,
  required double maxScale,
}) {
  final safeMin = (minScale.isFinite && minScale > 0.0) ? minScale : 1.0;
  final safeMax = (maxScale.isFinite && maxScale > 0.0) ? maxScale : safeMin;
  final effectiveMin = math.min(safeMin, safeMax);
  final effectiveMax = math.max(safeMin, safeMax);
  final effectiveOvershoot =
      (minOvershootScale.isFinite && minOvershootScale > 0.0)
          ? math.min(minOvershootScale, effectiveMin)
          : effectiveMin;

  if (!currentScale.isFinite || currentScale <= 0.0) {
    return effectiveMin;
  }
  if (!scaleRatio.isFinite || scaleRatio <= 0.0) {
    return currentScale.clamp(effectiveOvershoot, effectiveMax).toDouble();
  }

  final rawNext = currentScale * scaleRatio;

  // Outward pinch (spreading fingers) or steady-state zoom inside [min, max]:
  // exact 1:1 response with zero jump when leaving the rubber-band zone.
  if (scaleRatio >= 1.0) {
    return rawNext.clamp(effectiveOvershoot, effectiveMax).toDouble();
  }
  if (currentScale >= effectiveMin && rawNext >= effectiveMin) {
    return rawNext.clamp(effectiveMin, effectiveMax).toDouble();
  }

  // Shrinking into or inside [effectiveOvershoot, effectiveMin):
  // frame-rate-invariant power-law damping (k = 1.5) whose resistance increases
  // progressively as headroom toward effectiveOvershoot shrinks.
  final band = effectiveMin - effectiveOvershoot;
  if (band <= 1e-6) {
    return effectiveMin;
  }

  final baseScale = currentScale >= effectiveMin ? effectiveMin : currentScale;
  final effectiveRatio = currentScale >= effectiveMin
      ? (rawNext / effectiveMin)
      : scaleRatio;
  final headroom = (baseScale - effectiveOvershoot).clamp(0.0, band);
  final dampedHeadroom =
      headroom * math.pow(effectiveRatio.clamp(0.0, 1.0), 1.5).toDouble();
  return (effectiveOvershoot + dampedHeadroom)
      .clamp(effectiveOvershoot, effectiveMax)
      .toDouble();
}

/// Output of [computeVibeIosViewportSnapTarget].
@immutable
class VibeIosViewportSnapPlan {
  const VibeIosViewportSnapPlan({
    required this.needsSnap,
    required this.shouldTriggerHaptic,
    required this.targetScale,
    required this.targetX,
    required this.targetY,
  });

  final bool needsSnap;
  final bool shouldTriggerHaptic;
  final double targetScale;
  final double targetX;
  final double targetY;
}

/// Computes the post-pinch viewport snap target (`targetScale`, `targetX`,
/// `targetY`) and haptic flag upon finger lift
/// (`docs/viberemote/ios/remote-ux-v2-spec.md` §3.6):
/// - Undershoot (`currentScale < minScale - 1e-4`): triggers one
///   `HapticFeedback.mediumImpact()` and snaps back to `minScale` (`s_fit`).
/// - Horizontal axis: centers when `W_img <= W_v`, otherwise clamps to
///   `[W_v - W_img, 0]`.
/// - Vertical axis: coordinates directly with §3.5
///   [computeVibeIosSoftKeyboardCanvasShift] whenever a bottom panel is open
///   (`bottomOcclusionHeight > 0.5`), otherwise centers when `H_img <= H_v` or
///   clamps to `[H_v - H_img, 0]`.
VibeIosViewportSnapPlan computeVibeIosViewportSnapTarget({
  required double viewportWidth,
  required double viewportHeight,
  required double displayWidth,
  required double displayHeight,
  required double currentScale,
  required double currentX,
  required double currentY,
  required double minScale,
  required double maxScale,
  double bottomOcclusionHeight = 0.0,
  double persistentBottomInset = 0.0,
  double? baseCanvasY,
  double? baseCanvasScale,
  double? cursorScreenY,
}) {
  if (!viewportWidth.isFinite ||
      !viewportHeight.isFinite ||
      !displayWidth.isFinite ||
      !displayHeight.isFinite ||
      !currentScale.isFinite ||
      !currentX.isFinite ||
      !currentY.isFinite ||
      !minScale.isFinite ||
      !maxScale.isFinite ||
      viewportWidth <= 0.0 ||
      viewportHeight <= 0.0 ||
      displayWidth <= 0.0 ||
      displayHeight <= 0.0 ||
      currentScale <= 0.0 ||
      minScale <= 0.0 ||
      maxScale <= 0.0) {
    return VibeIosViewportSnapPlan(
      needsSnap: false,
      shouldTriggerHaptic: false,
      targetScale: currentScale,
      targetX: currentX,
      targetY: currentY,
    );
  }

  final effectiveMin = math.min(minScale, maxScale);
  final effectiveMax = math.max(minScale, maxScale);
  final isUndershot = currentScale < effectiveMin - 1e-4;
  final isOvershotMax = currentScale > effectiveMax + 1e-4;
  final targetScale = isUndershot
      ? effectiveMin
      : (isOvershotMax ? effectiveMax : currentScale);
  final scaleChanged = (targetScale - currentScale).abs() > 1e-4;

  final targetW = displayWidth * targetScale;
  final targetH = displayHeight * targetScale;

  final refX = scaleChanged
      ? viewportWidth / 2.0 -
          (viewportWidth / 2.0 - currentX) * (targetScale / currentScale)
      : currentX;
  final refY = scaleChanged
      ? viewportHeight / 2.0 -
          (viewportHeight / 2.0 - currentY) * (targetScale / currentScale)
      : currentY;

  final double targetX;
  if (targetW <= viewportWidth + 1e-3) {
    targetX = (viewportWidth - targetW) / 2.0;
  } else {
    targetX = refX.clamp(viewportWidth - targetW, 0.0).toDouble();
  }

  final double targetY;
  if (bottomOcclusionHeight.isFinite && bottomOcclusionHeight > 0.5) {
    final visibleBottom = math.max(40.0, viewportHeight - bottomOcclusionHeight);
    final effectiveCursorY =
        (cursorScreenY != null && cursorScreenY.isFinite)
            ? cursorScreenY
            : visibleBottom * 0.475;
    final effectiveBaseY = (baseCanvasY != null &&
            baseCanvasY.isFinite &&
            (baseCanvasScale == null ||
                !baseCanvasScale.isFinite ||
                (targetScale - baseCanvasScale).abs() <= 0.005))
        ? baseCanvasY
        : null;
    final occlusionPlan = computeVibeIosSoftKeyboardCanvasShift(
      viewportHeight: viewportHeight,
      keyboardInsetBottom: bottomOcclusionHeight,
      promptBarHeight: 0.0,
      topBarHeight: 0.0,
      cursorScreenY: effectiveCursorY,
      currentCanvasY: refY,
      scaledContentHeight: targetH,
      baseCanvasY: effectiveBaseY,
    );
    targetY = occlusionPlan.targetCanvasY;
  } else {
    final safePersistentBottom = (persistentBottomInset.isFinite &&
            persistentBottomInset > 0.0)
        ? persistentBottomInset
            .clamp(0.0, math.max(0.0, viewportHeight - 40.0))
            .toDouble()
        : 0.0;
    final visibleBottom = math.max(40.0, viewportHeight - safePersistentBottom);
    if (targetH <= visibleBottom + 1e-3) {
      final fullCenteredY = (viewportHeight - targetH) / 2.0;
      if (fullCenteredY + targetH <= visibleBottom + 1e-3) {
        targetY = fullCenteredY;
      } else {
        targetY = (visibleBottom - targetH) / 2.0;
      }
    } else {
      targetY = refY.clamp(visibleBottom - targetH, 0.0).toDouble();
    }
  }

  final posChanged = (targetX - currentX).abs() > 0.5 ||
      (targetY - currentY).abs() > 0.5;
  return VibeIosViewportSnapPlan(
    needsSnap: scaleChanged || posChanged,
    shouldTriggerHaptic: isUndershot,
    targetScale: targetScale,
    targetX: targetX,
    targetY: targetY,
  );
}

/// Computes the unobstructed bottom inset (`activeBottomInset`, logical pt)
/// shared between zoomed Edge-Push panning, Drag Edge-Crawl, off-screen cursor
/// recall, and §3.6 viewport snap boundaries (`IOS-18` §3.7.2):
/// - When a bottom panel (Keyboard Dock or portrait Action Sheet) is open
///   (`bottomPanelOcclusionHeight > 0.5`), uses that exact occlusion height.
/// - Otherwise includes the pinned quick-shortcut strip + bottom action bar
///   height, or `0.0` when the landscape bar is collapsed with no pinned strip.
double computeVibeIosEffectiveBottomInset({
  required double viewportHeight,
  required double bottomPanelOcclusionHeight,
  required double reservedBottomBarHeight,
  required bool isLandscapeBarCollapsed,
  required bool showPinnedShortcutStrip,
  required double pinnedShortcutStripHeight,
}) {
  if (!viewportHeight.isFinite || viewportHeight <= 40.0) {
    return 0.0;
  }
  final maxInset = math.max(0.0, viewportHeight - 40.0);
  if (bottomPanelOcclusionHeight.isFinite && bottomPanelOcclusionHeight > 0.5) {
    return bottomPanelOcclusionHeight.clamp(0.0, maxInset).toDouble();
  }
  final safeBar = (reservedBottomBarHeight.isFinite &&
          reservedBottomBarHeight > 0.0)
      ? reservedBottomBarHeight
      : 0.0;
  if (showPinnedShortcutStrip) {
    final safeStrip = (pinnedShortcutStripHeight.isFinite &&
            pinnedShortcutStripHeight > 0.0)
        ? pinnedShortcutStripHeight
        : 0.0;
    return (safeBar + safeStrip).clamp(0.0, maxInset).toDouble();
  }
  if (isLandscapeBarCollapsed) {
    return 0.0;
  }
  return safeBar.clamp(0.0, maxInset).toDouble();
}

/// Immutable output of [computeVibeIosEdgePushPan] (`IOS-18` §3.7.2).
@immutable
class VibeIosEdgePushResult {
  const VibeIosEdgePushResult({
    required this.panDelta,
    required this.nextCursorScreen,
    required this.nextRemote,
    required this.recalled,
    required this.effectiveViewport,
  });

  /// Screen-space canvas translation delta to add to `(canvasX, canvasY)`.
  /// Guaranteed `Offset.zero` inside the interior free zone or when locked.
  final Offset panDelta;

  /// Cursor hotspot screen coordinates after applying [panDelta] and physical
  /// desktop bounds clamping.
  final Offset nextCursorScreen;

  /// Corresponding remote desktop coordinates `(remoteX, remoteY)`.
  final Offset nextRemote;

  /// Whether an off-screen cursor was recalled into the visible viewport before
  /// applying the finger delta.
  final bool recalled;

  /// Effective unobstructed viewport `V` used for edge-push and recall bounds.
  final Rect effectiveViewport;
}

({double start, bool recalled}) _recallAxisIfOffScreen({
  required double cursorScreen,
  required double vMin,
  required double vMax,
  required double margin,
  required double canvasStart,
  required double canvasEnd,
}) {
  if (cursorScreen >= vMin && cursorScreen <= vMax) {
    return (start: cursorScreen, recalled: false);
  }
  final safeMin = math.max(vMin + margin, canvasStart);
  final safeMax = math.min(vMax - margin, canvasEnd);
  if (safeMin <= safeMax) {
    return (
      start: cursorScreen.clamp(safeMin, safeMax).toDouble(),
      recalled: true,
    );
  }
  final visMin = math.max(vMin, canvasStart);
  final visMax = math.min(vMax, canvasEnd);
  if (visMin <= visMax) {
    return (
      start: cursorScreen.clamp(visMin, visMax).toDouble(),
      recalled: true,
    );
  }
  return (
    start: cursorScreen.clamp(canvasStart, canvasEnd).toDouble(),
    recalled: true,
  );
}

({double pan, double nextCursorScreen}) _solveEdgePushAxis({
  required double cursorScreen,
  required double deltaScreen,
  required double canvasPos,
  required double scaledLen,
  required double vMin,
  required double vMax,
  required double margin,
  required bool canvasLocked,
}) {
  final double pan;
  final double rawNextCursor;
  if (deltaScreen > 0.0) {
    final remainingPos =
        canvasLocked ? 0.0 : math.max(0.0, (canvasPos + scaledLen) - vMax);
    final threshold = math.max(cursorScreen, vMax - margin);
    final excess = math.max(0.0, (cursorScreen + deltaScreen) - threshold);
    final panMag = math.min(excess, remainingPos);
    pan = -panMag;
    rawNextCursor = (cursorScreen + deltaScreen) - panMag;
  } else if (deltaScreen < 0.0) {
    final remainingNeg = canvasLocked ? 0.0 : math.max(0.0, vMin - canvasPos);
    final threshold = math.min(cursorScreen, vMin + margin);
    final excess = math.max(0.0, threshold - (cursorScreen + deltaScreen));
    final panMag = math.min(excess, remainingNeg);
    pan = panMag;
    rawNextCursor = (cursorScreen + deltaScreen) + panMag;
  } else {
    pan = 0.0;
    rawNextCursor = cursorScreen;
  }

  final nextCanvasMin = canvasPos + pan;
  final nextCanvasMax = nextCanvasMin + scaledLen;
  final clampedCursor =
      rawNextCursor.clamp(nextCanvasMin, nextCanvasMax).toDouble();
  return (pan: pan, nextCursorScreen: clampedCursor);
}

/// Pure finger-coupled Edge-Push panning & off-screen cursor recall solver for
/// zoomed iOS / iPadOS remote viewports (`docs/viberemote/ios/remote-ux-v2-spec.md`
/// §3.7.2):
/// - Interior free zone (`[marginX, W - marginX] × [marginY, V.bottom - marginY]`):
///   `panDelta == Offset.zero`, background remains 100% stationary.
/// - Four symmetrical edge strips (`margin = min(28, 0.12 * dim)`): 1:1
///   finger-coupled reveal while off-screen desktop headroom remains.
/// - Seamless boundary handoff: when headroom exhausts mid-frame, the exact
///   residual delta continues carrying the cursor smoothly into corners / menu
///   bar / Dock with zero stall.
/// - Off-screen cursor recall: when `!isDragActive` and the cursor sits outside
///   `V` (e.g. after two-finger panning the viewport away), recalls the cursor
///   back into `V`'s safe zone intersected with the desktop rect before
///   applying [deltaScreen].
VibeIosEdgePushResult computeVibeIosEdgePushPan({
  required Offset deltaScreen,
  required double cursorRemoteX,
  required double cursorRemoteY,
  required double displayOriginX,
  required double displayOriginY,
  required double displayWidth,
  required double displayHeight,
  required double canvasX,
  required double canvasY,
  required double canvasScale,
  double adjustY = 0.0,
  required double viewportWidth,
  required double viewportHeight,
  double activeBottomInset = 0.0,
  bool canvasLocked = false,
  bool isDragActive = false,
}) {
  final safeViewportW =
      (viewportWidth.isFinite && viewportWidth > 0.0) ? viewportWidth : 1.0;
  final safeViewportH =
      (viewportHeight.isFinite && viewportHeight > 0.0) ? viewportHeight : 40.0;
  final safeBottomInset = (activeBottomInset.isFinite && activeBottomInset > 0.0)
      ? activeBottomInset
          .clamp(0.0, math.max(0.0, safeViewportH - 40.0))
          .toDouble()
      : 0.0;
  final vBottom = math.max(40.0, safeViewportH - safeBottomInset);
  final effectiveViewport = Rect.fromLTRB(0.0, 0.0, safeViewportW, vBottom);

  if (!canvasScale.isFinite ||
      canvasScale <= 0.0 ||
      !displayWidth.isFinite ||
      !displayHeight.isFinite ||
      displayWidth <= 0.0 ||
      displayHeight <= 0.0 ||
      !canvasX.isFinite ||
      !canvasY.isFinite ||
      !adjustY.isFinite ||
      !cursorRemoteX.isFinite ||
      !cursorRemoteY.isFinite ||
      !deltaScreen.dx.isFinite ||
      !deltaScreen.dy.isFinite) {
    return VibeIosEdgePushResult(
      panDelta: Offset.zero,
      nextCursorScreen: Offset.zero,
      nextRemote: Offset(cursorRemoteX, cursorRemoteY),
      recalled: false,
      effectiveViewport: effectiveViewport,
    );
  }

  final scaledWidth = displayWidth * canvasScale;
  final scaledHeight = displayHeight * canvasScale;
  final canvasTop = canvasY + adjustY;
  final marginX = math.min(28.0, effectiveViewport.width * 0.12);
  final marginY = math.min(28.0, effectiveViewport.height * 0.12);

  var startScreenX = (cursorRemoteX - displayOriginX) * canvasScale + canvasX;
  var startScreenY = (cursorRemoteY - displayOriginY) * canvasScale + canvasTop;
  var recalled = false;

  if (!isDragActive) {
    final recallX = _recallAxisIfOffScreen(
      cursorScreen: startScreenX,
      vMin: effectiveViewport.left,
      vMax: effectiveViewport.right,
      margin: marginX,
      canvasStart: canvasX,
      canvasEnd: canvasX + scaledWidth,
    );
    final recallY = _recallAxisIfOffScreen(
      cursorScreen: startScreenY,
      vMin: effectiveViewport.top,
      vMax: effectiveViewport.bottom,
      margin: marginY,
      canvasStart: canvasTop,
      canvasEnd: canvasTop + scaledHeight,
    );
    startScreenX = recallX.start;
    startScreenY = recallY.start;
    recalled = recallX.recalled || recallY.recalled;
  }

  final solvedX = _solveEdgePushAxis(
    cursorScreen: startScreenX,
    deltaScreen: deltaScreen.dx,
    canvasPos: canvasX,
    scaledLen: scaledWidth,
    vMin: effectiveViewport.left,
    vMax: effectiveViewport.right,
    margin: marginX,
    canvasLocked: canvasLocked,
  );
  final solvedY = _solveEdgePushAxis(
    cursorScreen: startScreenY,
    deltaScreen: deltaScreen.dy,
    canvasPos: canvasTop,
    scaledLen: scaledHeight,
    vMin: effectiveViewport.top,
    vMax: effectiveViewport.bottom,
    margin: marginY,
    canvasLocked: canvasLocked,
  );

  final nextCanvasX = canvasX + solvedX.pan;
  final nextCanvasTop = canvasTop + solvedY.pan;
  final nextRemoteX =
      (displayOriginX + (solvedX.nextCursorScreen - nextCanvasX) / canvasScale)
          .clamp(displayOriginX, displayOriginX + displayWidth)
          .toDouble();
  final nextRemoteY =
      (displayOriginY + (solvedY.nextCursorScreen - nextCanvasTop) / canvasScale)
          .clamp(displayOriginY, displayOriginY + displayHeight)
          .toDouble();

  return VibeIosEdgePushResult(
    panDelta: Offset(solvedX.pan, solvedY.pan),
    nextCursorScreen:
        Offset(solvedX.nextCursorScreen, solvedY.nextCursorScreen),
    nextRemote: Offset(nextRemoteX, nextRemoteY),
    recalled: recalled,
    effectiveViewport: effectiveViewport,
  );
}

/// Clamps an active Direct-Touch drag coordinate [localPos] (which may extend
/// past physical iOS bezels `< 0` / `> viewportWidth` / `> vBottom` while the
/// user holds their finger at the edge) into the intersection of the
/// unobstructed effective viewport `V` and the current scaled desktop rect, and
/// converts it to remote desktop coordinates (`IOS-18` P1-2).
({Offset clampedScreen, Offset remote})? resolveVibeIosDirectDragTarget({
  required Offset localPos,
  required double displayOriginX,
  required double displayOriginY,
  required double displayWidth,
  required double displayHeight,
  required double canvasX,
  required double canvasY,
  required double canvasScale,
  double adjustY = 0.0,
  required double viewportWidth,
  required double viewportHeight,
  double activeBottomInset = 0.0,
}) {
  if (!localPos.dx.isFinite ||
      !localPos.dy.isFinite ||
      !canvasScale.isFinite ||
      canvasScale <= 0.0 ||
      !displayWidth.isFinite ||
      !displayHeight.isFinite ||
      displayWidth <= 0.0 ||
      displayHeight <= 0.0 ||
      !canvasX.isFinite ||
      !canvasY.isFinite ||
      !adjustY.isFinite ||
      !viewportWidth.isFinite ||
      !viewportHeight.isFinite ||
      viewportWidth <= 0.0 ||
      viewportHeight <= 0.0) {
    return null;
  }

  final safeBottomInset = (activeBottomInset.isFinite && activeBottomInset > 0.0)
      ? activeBottomInset
          .clamp(0.0, math.max(0.0, viewportHeight - 40.0))
          .toDouble()
      : 0.0;
  final vBottom = math.max(40.0, viewportHeight - safeBottomInset);

  final deskLeft = canvasX;
  final deskRight = canvasX + displayWidth * canvasScale;
  final deskTop = canvasY + adjustY;
  final deskBottom = deskTop + displayHeight * canvasScale;

  final interMinX = math.max(0.0, deskLeft);
  final interMaxX = math.min(viewportWidth, deskRight);
  final clampedScreenX = (interMinX <= interMaxX
          ? localPos.dx.clamp(interMinX, interMaxX)
          : localPos.dx.clamp(deskLeft, deskRight))
      .toDouble();

  final interMinY = math.max(0.0, deskTop);
  final interMaxY = math.min(vBottom, deskBottom);
  final clampedScreenY = (interMinY <= interMaxY
          ? localPos.dy.clamp(interMinY, interMaxY)
          : localPos.dy.clamp(deskTop, deskBottom))
      .toDouble();

  final remoteX =
      (displayOriginX + (clampedScreenX - canvasX) / canvasScale)
          .clamp(displayOriginX, displayOriginX + displayWidth)
          .toDouble();
  final remoteY =
      (displayOriginY + (clampedScreenY - deskTop) / canvasScale)
          .clamp(displayOriginY, displayOriginY + displayHeight)
          .toDouble();

  return (
    clampedScreen: Offset(clampedScreenX, clampedScreenY),
    remote: Offset(remoteX, remoteY),
  );
}

/// Computes the signed screen-space drag edge-crawl velocity (`pt/s`, positive
/// toward right/bottom so canvas pans opposite) for active drags (`IOS-18`
/// §3.7.2).
///
/// Strictly returns `Offset.zero` whenever `!isDragActive` (non-drag hover
/// NEVER auto-crawls), `canvasLocked`, cursor is outside the edge strip, or
/// remaining off-screen headroom in that direction is `<= 0.5 pt`.
///
/// Includes a bounded round-trip & integer-echo quantization tolerance
/// (`min(max(1e-3, 0.5 * canvasScale + 1e-3), margin * 0.25)`) so IEEE-754
/// `screen <-> remote` round-tripping and macOS integer `CursorPosition`
/// echoes never spuriously break edge-strip membership at the trigger line,
/// while `depth ∈ [0, 1]` stays strictly monotonic (`0.0` in the tolerance
/// band, `140 + 280 * depth^2 pt/s` inside the strip).
Offset computeVibeIosEdgeCrawlVelocity({
  required bool isDragActive,
  required bool canvasLocked,
  required Offset cursorScreen,
  required double viewportWidth,
  required double viewportHeight,
  double activeBottomInset = 0.0,
  required double canvasX,
  required double canvasY,
  double adjustY = 0.0,
  required double scaledWidth,
  required double scaledHeight,
  double canvasScale = 1.0,
}) {
  if (!isDragActive ||
      canvasLocked ||
      !cursorScreen.dx.isFinite ||
      !cursorScreen.dy.isFinite ||
      !viewportWidth.isFinite ||
      !viewportHeight.isFinite ||
      viewportWidth <= 0.0 ||
      viewportHeight <= 0.0 ||
      !canvasX.isFinite ||
      !canvasY.isFinite ||
      !adjustY.isFinite ||
      !scaledWidth.isFinite ||
      !scaledHeight.isFinite ||
      scaledWidth <= 0.0 ||
      scaledHeight <= 0.0) {
    return Offset.zero;
  }

  final safeBottomInset = (activeBottomInset.isFinite && activeBottomInset > 0.0)
      ? activeBottomInset
          .clamp(0.0, math.max(0.0, viewportHeight - 40.0))
          .toDouble()
      : 0.0;
  final vBottom = math.max(40.0, viewportHeight - safeBottomInset);
  final marginX = math.min(28.0, viewportWidth * 0.12);
  final marginY = math.min(28.0, vBottom * 0.12);
  final canvasTop = canvasY + adjustY;
  final safeScale =
      (canvasScale.isFinite && canvasScale > 0.0) ? canvasScale : 1.0;
  final rawTol = math.max(1e-3, 0.5 * safeScale + 1e-3);

  const minHeadroom = VibeIosEdgeCrawlController.kMinHeadroomPt;
  const baseSpeed = VibeIosEdgeCrawlController.kBaseSpeedPtPerSec;
  const boostSpeed = VibeIosEdgeCrawlController.kDepthBoostPtPerSec;

  double solveAxis({
    required double pos,
    required double vMin,
    required double vMax,
    required double margin,
    required double canvasStart,
    required double canvasEnd,
  }) {
    if (margin <= 0.0) return 0.0;
    final tol = math.min(rawTol, margin * 0.25);
    final remNeg = math.max(0.0, vMin - canvasStart);
    final remPos = math.max(0.0, canvasEnd - vMax);
    if (pos <= (vMin + margin) + tol && remNeg > minHeadroom) {
      final depth = ((vMin + margin - pos) / margin).clamp(0.0, 1.0).toDouble();
      return -(baseSpeed + boostSpeed * depth * depth);
    }
    if (pos >= (vMax - margin) - tol && remPos > minHeadroom) {
      final depth = ((pos - (vMax - margin)) / margin).clamp(0.0, 1.0).toDouble();
      return baseSpeed + boostSpeed * depth * depth;
    }
    return 0.0;
  }

  final vx = solveAxis(
    pos: cursorScreen.dx,
    vMin: 0.0,
    vMax: viewportWidth,
    margin: marginX,
    canvasStart: canvasX,
    canvasEnd: canvasX + scaledWidth,
  );
  final vy = solveAxis(
    pos: cursorScreen.dy,
    vMin: 0.0,
    vMax: vBottom,
    margin: marginY,
    canvasStart: canvasTop,
    canvasEnd: canvasTop + scaledHeight,
  );
  return Offset(vx, vy);
}

/// Lifecycle phase of [VibeIosEdgeCrawlController].
enum VibeIosEdgeCrawlPhase {
  idle,
  dwelling,
  crawling,
}

/// Deterministic, 0ms-stoppable Drag Edge-Crawl controller (`IOS-18` §3.7.2).
///
/// Enforces a `120ms` dwell debounce before auto-scrolling when a drag pushes
/// into an eligible viewport edge strip, ticks smoothly at ~60Hz using the
/// quadratic `140 + 280 * depth^2 pt/s` curve, and stops immediately (`0ms`) on
/// leaving the edge zone, hitting the real desktop boundary, finger lift,
/// multi-finger interruption, backgrounding, View-Only, or `dispose`.
class VibeIosEdgeCrawlController {
  VibeIosEdgeCrawlController({
    required this.queryCrawlVelocity,
    required this.onCrawlStep,
    this.scheduleOneShot,
    this.schedulePeriodic,
    this.nowMs,
  });

  static const Duration kDwellDuration = Duration(milliseconds: 120);
  static const Duration kTickInterval = Duration(milliseconds: 16);
  static const double kMinHeadroomPt = 0.5;
  static const double kBaseSpeedPtPerSec = 140.0;
  static const double kDepthBoostPtPerSec = 280.0;
  static const double kMinTickDtSec = 0.004;
  static const double kMaxTickDtSec = 0.050;

  final Offset Function() queryCrawlVelocity;
  final void Function(Offset deltaScreen) onCrawlStep;
  final Timer Function(Duration duration, VoidCallback callback)?
      scheduleOneShot;
  final Timer Function(Duration duration, void Function(Timer timer) callback)?
      schedulePeriodic;
  final int Function()? nowMs;

  VibeIosEdgeCrawlPhase _phase = VibeIosEdgeCrawlPhase.idle;
  Timer? _dwellTimer;
  Timer? _tickTimer;
  int _lastTickMs = 0;
  bool _disposed = false;

  VibeIosEdgeCrawlPhase get phase => _phase;
  bool get isActive => _phase != VibeIosEdgeCrawlPhase.idle;
  bool get isCrawling => _phase == VibeIosEdgeCrawlPhase.crawling;

  int _currentTimeMs() =>
      nowMs != null ? nowMs!() : DateTime.now().millisecondsSinceEpoch;

  /// Re-evaluates edge-crawl eligibility after drag movement or state changes.
  void update() {
    if (_disposed) return;
    final velocity = queryCrawlVelocity();
    if (velocity == Offset.zero) {
      stop();
      return;
    }
    if (_phase == VibeIosEdgeCrawlPhase.idle) {
      _phase = VibeIosEdgeCrawlPhase.dwelling;
      final oneShot = scheduleOneShot ?? Timer.new;
      _dwellTimer = oneShot(kDwellDuration, _onDwellExpired);
    }
  }

  void _onDwellExpired() {
    _dwellTimer = null;
    if (_disposed || _phase != VibeIosEdgeCrawlPhase.dwelling) {
      return;
    }
    final velocity = queryCrawlVelocity();
    if (velocity == Offset.zero) {
      stop();
      return;
    }
    _phase = VibeIosEdgeCrawlPhase.crawling;
    _lastTickMs = _currentTimeMs();
    final periodic = schedulePeriodic ?? Timer.periodic;
    _tickTimer = periodic(kTickInterval, (_) => _onTick());
  }

  void _onTick() {
    if (_disposed || _phase != VibeIosEdgeCrawlPhase.crawling) {
      stop();
      return;
    }
    final velocity = queryCrawlVelocity();
    if (velocity == Offset.zero) {
      stop();
      return;
    }
    final now = _currentTimeMs();
    final rawDtSec = _lastTickMs > 0 ? (now - _lastTickMs) / 1000.0 : 0.016;
    final dtSec = rawDtSec.clamp(kMinTickDtSec, kMaxTickDtSec).toDouble();
    _lastTickMs = now;

    onCrawlStep(Offset(velocity.dx * dtSec, velocity.dy * dtSec));

    // If that step reached the physical desktop edge, stop immediately on the
    // same tick without waiting for another timer firing.
    if (!_disposed &&
        _phase == VibeIosEdgeCrawlPhase.crawling &&
        queryCrawlVelocity() == Offset.zero) {
      stop();
    }
  }

  /// Synchronously stops dwell debounce and crawl ticking (`0ms`).
  void stop() {
    _dwellTimer?.cancel();
    _dwellTimer = null;
    _tickTimer?.cancel();
    _tickTimer = null;
    _lastTickMs = 0;
    _phase = VibeIosEdgeCrawlPhase.idle;
  }

  void dispose() {
    _disposed = true;
    stop();
  }
}

/// Per-frame absolute scroll clamp (in remote pixel units) to prevent abnormal
/// timestamp spikes from jumping documents wildly (`IOS-17`).
const double kVibeIosScrollMaxStepPx = 240.0;

/// Computes viewport-aware scroll compensation (`clamp(0.65 / sqrt(max(scale, 0.08)), 1.25, 2.4)`)
/// so scrolling on scaled-down mobile viewports feels proportional to visible
/// screen height (`docs/viberemote/ios/remote-ux-v2-spec.md` §3.6).
double computeVibeIosScrollViewportBoost(double canvasScale) {
  final safeScale = (canvasScale.isFinite && canvasScale > 0.0)
      ? math.max(canvasScale, 0.08)
      : 1.0;
  return (0.65 / math.sqrt(safeScale)).clamp(1.25, 2.4).toDouble();
}

/// Computes macOS-trackpad-like nonlinear accelerated scroll delta from touch
/// input (`docs/viberemote/ios/remote-ux-v2-spec.md` §3.6):
/// - Slow precision (`<= 100 pt/s`): `1.25x -> 1.8x`
/// - Medium browse (`100 – 550 pt/s`): smooth Hermite ramp `1.8x -> 4.2x`
/// - Fast flick (`> 550 pt/s`): smooth ramp capped at `6.0x`
/// - Multiplied by viewport compensation (`viewportBoost / 1.25`) and clamped
///   to `±240px` per frame on each axis.
Offset computeVibeIosScrollDelta(
  Offset rawDelta, {
  required int dtUs,
  double canvasScale = 1.0,
}) {
  if (rawDelta == Offset.zero ||
      !rawDelta.dx.isFinite ||
      !rawDelta.dy.isFinite) {
    return Offset.zero;
  }
  final dist = rawDelta.distance;
  if (dist <= 0.0) return Offset.zero;

  final safeDtSec =
      (dtUs <= 0 ? 16000 : dtUs.clamp(4000, 100000)) / 1000000.0;
  final speedPtPerSec = dist / safeDtSec;

  final double speedGain;
  if (speedPtPerSec <= 100.0) {
    speedGain = 1.25 + 0.55 * (speedPtPerSec / 100.0);
  } else if (speedPtPerSec <= 550.0) {
    final t = ((speedPtPerSec - 100.0) / 450.0).clamp(0.0, 1.0);
    final smooth = t * t * (3.0 - 2.0 * t);
    speedGain = 1.8 + 2.4 * smooth;
  } else {
    final extra = ((speedPtPerSec - 550.0) / 950.0).clamp(0.0, 1.0);
    speedGain = 4.2 + 1.8 * extra;
  }

  final viewportFactor = computeVibeIosScrollViewportBoost(canvasScale) / 1.25;
  final factor = speedGain * viewportFactor;

  return Offset(
    (rawDelta.dx * factor)
        .clamp(-kVibeIosScrollMaxStepPx, kVibeIosScrollMaxStepPx)
        .toDouble(),
    (rawDelta.dy * factor)
        .clamp(-kVibeIosScrollMaxStepPx, kVibeIosScrollMaxStepPx)
        .toDouble(),
  );
}

/// Formats a RustDesk macOS pixel-level `trackpad` JSON payload with explicit
/// `"inverted"` scroll direction metadata (`"true"` for natural scrolling,
/// `"false"` for traditional scrolling) matching `src/flutter_ffi.rs`.
String buildVibeIosTrackpadScrollMessage({
  required int x,
  required int y,
  String? phase,
  required bool naturalScroll,
}) {
  final inverted = naturalScroll ? 'true' : 'false';
  if (phase != null && phase.isNotEmpty) {
    return '{"type": "trackpad", "x": "$x", "y": "$y", "phase": "$phase", "inverted": "$inverted"}';
  }
  return '{"type": "trackpad", "x": "$x", "y": "$y", "inverted": "$inverted"}';
}

/// Smart dominant-axis lock state for two-finger 2D scrolling (`IOS-17`).
enum VibeIosScrollAxisLock {
  undecided,
  vertical,
  horizontal,
  free,
}

/// Sub-pixel continuous scroll accumulator, smart dominant-axis filter,
/// anti-tail-drop `70ms` velocity window, and macOS `NSScrollView`-matched
/// exponential-decay momentum stepper (`tau = 0.36s`) for two-finger & scroll
/// rail smooth scrolling on iOS / iPadOS (`IOS-17`).
class VibeIosSmoothScrollAccumulator {
  static const double kMomentumTauSec = 0.36;
  static const double kMomentumStartSpeedPxPerSec = 60.0;
  static const double kMomentumStopSpeedPxPerSec = 15.0;
  static const int kMinVelocityDtUs = 4000;
  static const int kMaxVelocityDtUs = 100000;
  static const int kMinMomentumDtUs = 4000;
  static const int kMaxMomentumDtUs = 50000;
  static const double kDefaultInitialDtSec = 0.016;
  static const int kVelocityWindowUs = 70000;
  static const double kTailDropSpeedRatio = 0.25;
  static const double kMaxReleaseVelocityPxPerSec = 6000.0;
  static const double kAxisLockDecisionDistancePt = 12.0;
  static const double kAxisLockAngleDeg = 20.0;
  static const double kAxisUnlockOrthogonalPt = 24.0;
  static final double _kTanAxisLockAngle =
      math.tan(kAxisLockAngleDeg * math.pi / 180.0);

  Offset _scrollUnsent = Offset.zero;
  Offset _flingUnsent = Offset.zero;
  int _lastUpdateUs = 0;
  int _lastFrameDtUs = 0;
  Offset _frameRawDelta = Offset.zero;
  Offset _frameEffectiveDelta = Offset.zero;
  bool _scrollBegan = false;
  bool _momentumBegan = false;

  VibeIosScrollAxisLock _axisLock = VibeIosScrollAxisLock.undecided;
  Offset _axisAccum = Offset.zero;
  double _orthogonalAccum = 0.0;

  final List<({int timestampUs, Offset velocity})> _velocitySamples =
      <({int timestampUs, Offset velocity})>[];

  Offset get velocityPxPerSec => computeReleaseVelocity();
  int get lastUpdateUs => _lastUpdateUs;
  bool get scrollBegan => _scrollBegan;
  VibeIosScrollAxisLock get axisLock => _axisLock;

  void resetGesture() {
    _scrollUnsent = Offset.zero;
    _scrollBegan = false;
    _lastUpdateUs = 0;
    _lastFrameDtUs = 0;
    _frameRawDelta = Offset.zero;
    _frameEffectiveDelta = Offset.zero;
    _axisLock = VibeIosScrollAxisLock.undecided;
    _axisAccum = Offset.zero;
    _orthogonalAccum = 0.0;
    _velocitySamples.clear();
  }

  void resetMomentum() {
    _flingUnsent = Offset.zero;
    _momentumBegan = false;
  }

  Offset _filterAxisDelta(Offset rawDelta) {
    if (_axisLock == VibeIosScrollAxisLock.undecided) {
      _axisAccum += rawDelta;
      if (_axisAccum.distance >= kAxisLockDecisionDistancePt) {
        final ax = _axisAccum.dx.abs();
        final ay = _axisAccum.dy.abs();
        if (ay > 0.0 && ax / ay < _kTanAxisLockAngle) {
          _axisLock = VibeIosScrollAxisLock.vertical;
          _orthogonalAccum = 0.0;
        } else if (ax > 0.0 && ay / ax < _kTanAxisLockAngle) {
          _axisLock = VibeIosScrollAxisLock.horizontal;
          _orthogonalAccum = 0.0;
        } else {
          _axisLock = VibeIosScrollAxisLock.free;
        }
      }
    }

    switch (_axisLock) {
      case VibeIosScrollAxisLock.undecided:
      case VibeIosScrollAxisLock.free:
        return rawDelta;
      case VibeIosScrollAxisLock.vertical:
        _orthogonalAccum += rawDelta.dx;
        if (_orthogonalAccum.abs() >= kAxisUnlockOrthogonalPt) {
          _axisLock = VibeIosScrollAxisLock.free;
          return rawDelta;
        }
        return Offset(0.0, rawDelta.dy);
      case VibeIosScrollAxisLock.horizontal:
        _orthogonalAccum += rawDelta.dy;
        if (_orthogonalAccum.abs() >= kAxisUnlockOrthogonalPt) {
          _axisLock = VibeIosScrollAxisLock.free;
          return rawDelta;
        }
        return Offset(rawDelta.dx, 0.0);
    }
  }

  ({int x, int y, String phase})? consumeMacTrackpadScroll(
    Offset delta, {
    required int timestampUs,
    double canvasScale = 1.0,
    bool applyAxisLock = true,
    bool applyAcceleration = true,
  }) {
    final filteredDelta = applyAxisLock ? _filterAxisDelta(delta) : delta;

    // On real iOS / iPadOS (60Hz / 120Hz ProMotion), UIKit delivers both
    // fingers' `PointerMoveEvent`s from the same `UIEvent` with an identical
    // `timestampUs`, each carrying ~1/2 of the frame's centroid movement.
    // Coalesce same-frame deltas against the frame's true `_lastFrameDtUs` so
    // acceleration gain and release velocity match single-frame motion 1:1.
    final isSameFrameCoalesce =
        _lastUpdateUs > 0 && _lastFrameDtUs > 0 && timestampUs <= _lastUpdateUs;

    final Offset emitDelta;
    if (isSameFrameCoalesce) {
      final dtUs = _lastFrameDtUs;
      final dtSec = dtUs / 1000000.0;
      _frameRawDelta += filteredDelta;
      final nextFrameEffective = applyAcceleration
          ? computeVibeIosScrollDelta(
              _frameRawDelta,
              dtUs: dtUs,
              canvasScale: canvasScale,
            )
          : _frameRawDelta;
      emitDelta = nextFrameEffective - _frameEffectiveDelta;
      _frameEffectiveDelta = nextFrameEffective;

      final frameVelocity = Offset(
        nextFrameEffective.dx / dtSec,
        nextFrameEffective.dy / dtSec,
      );
      if (_velocitySamples.isNotEmpty &&
          _velocitySamples.last.timestampUs == _lastUpdateUs) {
        _velocitySamples[_velocitySamples.length - 1] = (
          timestampUs: _lastUpdateUs,
          velocity: frameVelocity,
        );
      } else {
        _velocitySamples.add((
          timestampUs: _lastUpdateUs,
          velocity: frameVelocity,
        ));
      }
    } else {
      final int dtUs;
      if (_lastUpdateUs <= 0) {
        dtUs = (kDefaultInitialDtSec * 1000000).round();
      } else {
        final rawDtUs = timestampUs - _lastUpdateUs;
        dtUs = rawDtUs.clamp(kMinVelocityDtUs, kMaxVelocityDtUs);
      }
      final dtSec = dtUs / 1000000.0;
      _lastUpdateUs = timestampUs;
      _lastFrameDtUs = dtUs;
      _frameRawDelta = filteredDelta;

      final effectiveDelta = applyAcceleration
          ? computeVibeIosScrollDelta(
              _frameRawDelta,
              dtUs: dtUs,
              canvasScale: canvasScale,
            )
          : _frameRawDelta;
      _frameEffectiveDelta = effectiveDelta;
      emitDelta = effectiveDelta;

      final instantVelocity =
          Offset(effectiveDelta.dx / dtSec, effectiveDelta.dy / dtSec);
      _velocitySamples
          .add((timestampUs: timestampUs, velocity: instantVelocity));
      final cutoffUs = timestampUs - kVelocityWindowUs;
      _velocitySamples.removeWhere((s) => s.timestampUs < cutoffUs);
    }

    _scrollUnsent += emitDelta;
    final x = _scrollUnsent.dx.truncate();
    final y = _scrollUnsent.dy.truncate();
    _scrollUnsent -= Offset(x.toDouble(), y.toDouble());
    if (x == 0 && y == 0) return null;

    final phase = _scrollBegan ? 'changed' : 'began';
    _scrollBegan = true;
    return (x: x, y: y, phase: phase);
  }

  /// Computes anti-tail-drop release velocity across the recent `70ms` window,
  /// filtering sudden lift-off speed drops caused by staggered finger lift,
  /// while returning `Offset.zero` if fingers paused longer than `70ms`.
  Offset computeReleaseVelocity({int? releaseTimestampUs}) {
    if (_velocitySamples.isEmpty) return Offset.zero;
    final refUs = releaseTimestampUs ?? _lastUpdateUs;
    final cutoffUs = refUs - kVelocityWindowUs;

    final recent = <Offset>[];
    var maxSpeed = 0.0;
    for (final sample in _velocitySamples) {
      if (sample.timestampUs < cutoffUs) continue;
      final speed = sample.velocity.distance;
      if (speed > maxSpeed) maxSpeed = speed;
      recent.add(sample.velocity);
    }
    if (recent.isEmpty || maxSpeed <= 0.0) {
      return Offset.zero;
    }

    final minKeepSpeed = maxSpeed * kTailDropSpeedRatio;
    final valid = <Offset>[
      for (final v in recent)
        if (v.distance >= minKeepSpeed) v,
    ];
    if (valid.isEmpty) return Offset.zero;

    final anchor = valid.last;
    var sumX = 0.0;
    var sumY = 0.0;
    var count = 0;
    for (final v in valid) {
      if (v.dx * anchor.dx + v.dy * anchor.dy >= 0.0) {
        sumX += v.dx;
        sumY += v.dy;
        count++;
      }
    }
    if (count == 0) return Offset.zero;

    var avg = Offset(sumX / count, sumY / count);
    final speed = avg.distance;
    if (speed > kMaxReleaseVelocityPxPerSec && speed > 0.0) {
      final scale = kMaxReleaseVelocityPxPerSec / speed;
      avg = Offset(avg.dx * scale, avg.dy * scale);
    }
    return avg;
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

/// Pure gate deciding whether a scroll gesture completion is permitted to launch
/// post-lift momentum (`IOS-17` anti-dangling-momentum invariant).
bool shouldStartVibeIosScrollMomentum({
  required bool allowMomentum,
  required bool isViewOnly,
  required AppLifecycleState lifecycleState,
  required Offset releaseVelocity,
}) {
  return allowMomentum &&
      !isViewOnly &&
      lifecycleState == AppLifecycleState.resumed &&
      releaseVelocity.distance >
          VibeIosSmoothScrollAccumulator.kMomentumStartSpeedPxPerSec;
}

/// Callbacks emitted by [VibeIosTouchGestureStateMachine].
class VibeIosTouchCallbacks {
  const VibeIosTouchCallbacks({
    this.onTouchDown,
    this.onTouchSequenceEnd,
    this.onRelativeCursorMove,
    this.onLeftClick,
    this.onLeftDoubleClick,
    this.onLeftDragStart,
    this.onLeftDragEnd,
    this.onLongPressDragHaptic,
    this.onRightClick,
    this.onDirectTap,
    this.onDirectDoubleTap,
    this.onDirectRightClick,
    this.onDirectDragStart,
    this.onDirectDragUpdate,
    this.onDirectDragEnd,
    this.onTwoFingerScrollLockHaptic,
    this.onTwoFingerScrollStart,
    this.onTwoFingerScrollUpdate,
    this.onTwoFingerScrollEnd,
    this.onTwoFingerScrollCancel,
    this.onPinchZoom,
    this.onPinchEnd,
    this.onResetZoom,
    this.onThreeFingerSwipe,
    this.onThreeFingerHorizontalSwipe,
  });

  final VoidCallback? onTouchDown;
  final VoidCallback? onTouchSequenceEnd;
  final void Function(Offset delta, Offset localPosition)? onRelativeCursorMove;
  final VoidCallback? onLeftClick;
  final VoidCallback? onLeftDoubleClick;
  final VoidCallback? onLeftDragStart;
  final VoidCallback? onLeftDragEnd;
  final VoidCallback? onLongPressDragHaptic;
  final VoidCallback? onRightClick;

  final void Function(Offset localPosition)? onDirectTap;
  final void Function(Offset localPosition)? onDirectDoubleTap;
  final void Function(Offset localPosition)? onDirectRightClick;
  final void Function(Offset localPosition)? onDirectDragStart;
  final void Function(Offset localPosition)? onDirectDragUpdate;
  final VoidCallback? onDirectDragEnd;

  final VoidCallback? onTwoFingerScrollLockHaptic;
  final VoidCallback? onTwoFingerScrollStart;
  final void Function(Offset delta, int timestampUs)? onTwoFingerScrollUpdate;

  /// Fired when the user naturally lifts fingers from locked two-finger scroll
  /// (momentum fling allowed).
  final VoidCallback? onTwoFingerScrollEnd;

  /// Fired when locked two-finger scroll is interrupted/cancelled (3rd finger,
  /// `pointerCancel`, `isViewOnly = true`, mode switch, peripheral passthrough,
  /// or `dispose`): closes `phase: "ended"` without launching momentum.
  final VoidCallback? onTwoFingerScrollCancel;

  final void Function(double scaleRatio, Offset focalPoint, Offset focalDelta)?
      onPinchZoom;
  final VoidCallback? onPinchEnd;
  final VoidCallback? onResetZoom;
  final void Function(bool isSwipeUp)? onThreeFingerSwipe;
  final void Function(bool isSwipeLeft)? onThreeFingerHorizontalSwipe;
}

enum _TouchPhase {
  idle,
  oneFingerPending,
  oneFingerMove,
  tapAndDrag,
  longPressDrag,
  directDrag,
  twoFingerPending,
  twoFingerViewport,
  twoFingerScroll,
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

/// Pure pointer-driven multi-touch gesture state machine (`IOS-17`):
/// - **Trackpad Mode** (iPhone default): accelerated single-finger relative
///   cursor, single tap left click, double tap left double click, tap-and-drag
///   & 380ms single-finger long-press haptic left drag, two-finger direct
///   pinch/pan local viewport, two-finger tap right click / double-tap zoom
///   reset, two-finger 260ms hold haptic-locked 2D remote scroll, and
///   three-finger swipe toggle.
/// - **Direct Touch Mode** (iPad optional): direct tap, direct double tap,
///   380ms single-finger long-press haptic left drag & immediate direct drag,
///   plus identical UU-disambiguated 2-finger & 3-finger gestures (right-click
///   unified via two-finger tap).
class VibeIosTouchGestureStateMachine {
  VibeIosTouchGestureStateMachine({
    required VibeIosTouchMode mode,
    required this.callbacks,
    this.baseSensitivity = 1.0,
    bool isViewOnly = false,
    this.isCanvasZoomed,
    this.shouldIgnoreTouch,
    this.scheduleTimer,
  })  : _mode = mode,
        _isViewOnly = isViewOnly;

  static const int kTapMaxDurationMs = 260;
  static const double kTapMaxMovementPt = 10.0;
  static const int kDoubleTapWindowMs = 280;
  static const double kDoubleTapMaxDistancePt = 28.0;
  static const double kMoveStartThresholdPt = 6.0;
  static const double kTapAndDragThresholdPt = 8.0;
  static const int kLongPressDragMs = 380;
  static const int kTwoFingerTapMaxDurationMs = 280;
  static const double kTwoFingerTapMaxMovePt = 14.0;
  static const int kTwoFingerLongPressScrollMs = 260;
  static const double kTwoFingerLongPressMaxMovePt = 12.0;
  static const double kTwoFingerLongPressMaxSpanDeltaPt = 14.0;
  static const double kTwoFingerViewportMoveThresholdPt = 10.0;
  static const double kTwoFingerViewportSpanDeltaPt = 14.0;
  static const double kTwoFingerViewportSpanRatioThreshold = 0.10;
  static const int kTwoFingerDoubleTapWindowMs = 340;
  static const double kThreeFingerSwipeThresholdPt = 36.0;
  static const double kThreeFingerAxisDominanceRatio = 1.2;

  VibeIosTouchMode _mode;
  VibeIosTouchCallbacks callbacks;
  double baseSensitivity;
  bool _isViewOnly;
  bool Function()? isCanvasZoomed;
  bool Function(Offset globalPosition)? shouldIgnoreTouch;
  Timer Function(Duration duration, VoidCallback callback)? scheduleTimer;

  final Map<int, _ActiveTouchPoint> _pointers = <int, _ActiveTouchPoint>{};
  _TouchPhase _phase = _TouchPhase.idle;

  // Single-finger tap / double-tap / tap-and-drag / long-press drag memory.
  int? _lastSingleTapUpMs;
  Offset? _lastSingleTapLocal;
  bool _pendingSecondTapWindow = false;
  Timer? _longPressDragTimer;

  // Two-finger gesture memory.
  int _twoFingerStartMs = 0;
  Offset _twoFingerStartCentroid = Offset.zero;
  Offset _twoFingerLastCentroid = Offset.zero;
  double _twoFingerStartSpan = 0.0;
  double _twoFingerLastSpan = 0.0;
  int? _lastTwoFingerTapUpMs;
  Timer? _twoFingerLongPressScrollTimer;
  Timer? _deferredTwoFingerRightClickTimer;

  // Three-finger (and 4-finger) gesture memory using incremental centroid delta
  // tracking so pointer membership changes (3 <-> 4) never inject a centroid jump.
  Offset _threeFingerLastCentroid = Offset.zero;
  Offset _threeFingerAccumulatedDelta = Offset.zero;

  VibeIosTouchMode get mode => _mode;

  bool get isViewOnly => _isViewOnly;

  set isViewOnly(bool value) {
    if (_isViewOnly == value) return;
    if (value) {
      // Release any active drag or scroll before entering view-only so remote
      // buttons/scroll phases can never stick down.
      cancelAll();
    }
    _isViewOnly = value;
  }

  bool get isDragActive =>
      _phase == _TouchPhase.tapAndDrag ||
      _phase == _TouchPhase.longPressDrag ||
      _phase == _TouchPhase.directDrag;

  bool get isTwoFingerScrollActive => _phase == _TouchPhase.twoFingerScroll;

  bool get isTwoFingerViewportActive => _phase == _TouchPhase.twoFingerViewport;

  void updateMode(VibeIosTouchMode nextMode) {
    if (_mode == nextMode) return;
    cancelAll();
    _mode = nextMode;
  }

  void dispose() {
    cancelAll();
  }

  void _emitTwoFingerScrollCancel() {
    if (callbacks.onTwoFingerScrollCancel != null) {
      callbacks.onTwoFingerScrollCancel!.call();
    } else {
      callbacks.onTwoFingerScrollEnd?.call();
    }
  }

  void cancelAll() {
    _cancelLongPressDragTimer();
    _cancelTwoFingerLongPressScrollTimer();
    _cancelDeferredTwoFingerRightClick();
    if (_phase == _TouchPhase.tapAndDrag ||
        _phase == _TouchPhase.longPressDrag) {
      callbacks.onLeftDragEnd?.call();
    } else if (_phase == _TouchPhase.directDrag) {
      callbacks.onDirectDragEnd?.call();
    } else if (_phase == _TouchPhase.twoFingerScroll) {
      _emitTwoFingerScrollCancel();
    } else if (_phase == _TouchPhase.twoFingerViewport) {
      callbacks.onPinchEnd?.call();
    }
    _pointers.clear();
    _phase = _TouchPhase.idle;
    _pendingSecondTapWindow = false;
    _lastSingleTapUpMs = null;
    _lastSingleTapLocal = null;
    _lastTwoFingerTapUpMs = null;
    _threeFingerLastCentroid = Offset.zero;
    _threeFingerAccumulatedDelta = Offset.zero;
    callbacks.onTouchSequenceEnd?.call();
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

    callbacks.onTouchDown?.call();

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
      final withinDoubleWindow = _lastSingleTapUpMs != null &&
          _lastSingleTapLocal != null &&
          (timestampMs - _lastSingleTapUpMs!) <= kDoubleTapWindowMs &&
          (localPosition - _lastSingleTapLocal!).distance <=
              kDoubleTapMaxDistancePt;
      _pendingSecondTapWindow = withinDoubleWindow;
      _phase = _TouchPhase.oneFingerPending;

      if (!_isViewOnly) {
        _scheduleLongPressDragTimer(pointer);
      }
      return;
    }

    // Upgrading from 1-finger to 2+ fingers: cleanly release any active drag.
    _cancelLongPressDragTimer();
    if (_phase == _TouchPhase.tapAndDrag ||
        _phase == _TouchPhase.longPressDrag) {
      callbacks.onLeftDragEnd?.call();
    } else if (_phase == _TouchPhase.directDrag) {
      callbacks.onDirectDragEnd?.call();
    }
    callbacks.onTouchSequenceEnd?.call();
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
      if (!_isViewOnly) {
        _scheduleTwoFingerLongPressScrollTimer();
      }
      return;
    }

    if (count == 3) {
      _cancelTwoFingerLongPressScrollTimer();
      if (_phase == _TouchPhase.twoFingerScroll) {
        _emitTwoFingerScrollCancel();
      } else if (_phase == _TouchPhase.twoFingerViewport) {
        callbacks.onPinchEnd?.call();
      }
      _cancelDeferredTwoFingerRightClick();
      _threeFingerLastCentroid = _centroidOfActivePointers();
      _threeFingerAccumulatedDelta = Offset.zero;
      _phase = _TouchPhase.threeFingerPending;
    } else if (count > 3 && _phase == _TouchPhase.threeFingerPending) {
      // Re-anchor only the reference centroid when an extra finger lands before
      // swipe commit so accumulated motion is preserved with zero jump.
      _threeFingerLastCentroid = _centroidOfActivePointers();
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
            _cancelLongPressDragTimer();
            _pendingSecondTapWindow = false;
            _lastSingleTapUpMs = null;
            _lastSingleTapLocal = null;
            if (!_isViewOnly) {
              _phase = _TouchPhase.tapAndDrag;
              callbacks.onLeftDragStart?.call();
            } else {
              _phase = _TouchPhase.oneFingerMove;
            }
          } else if (!_pendingSecondTapWindow &&
              totalMove >= kMoveStartThresholdPt) {
            _cancelLongPressDragTimer();
            _phase = _TouchPhase.oneFingerMove;
            _lastSingleTapUpMs = null;
            _lastSingleTapLocal = null;
          } else if (totalMove > kTapMaxMovementPt) {
            _cancelLongPressDragTimer();
          }
        }
        if ((_phase == _TouchPhase.oneFingerMove ||
                _phase == _TouchPhase.tapAndDrag ||
                _phase == _TouchPhase.longPressDrag) &&
            !_isViewOnly) {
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
            totalMove >= kTapAndDragThresholdPt) {
          _cancelLongPressDragTimer();
          _pendingSecondTapWindow = false;
          _lastSingleTapUpMs = null;
          _lastSingleTapLocal = null;
          if (!_isViewOnly) {
            _phase = _TouchPhase.directDrag;
            callbacks.onDirectDragStart?.call(active.startLocal);
            callbacks.onDirectDragUpdate?.call(localPosition);
          } else {
            _phase = _TouchPhase.oneFingerMove;
          }
        } else if (_phase == _TouchPhase.directDrag && !_isViewOnly) {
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
        if (totalCentroidMove >= kTwoFingerViewportMoveThresholdPt ||
            totalSpanDelta >= kTwoFingerViewportSpanDeltaPt ||
            ratioChange >= kTwoFingerViewportSpanRatioThreshold) {
          _cancelTwoFingerLongPressScrollTimer();
          _cancelDeferredTwoFingerRightClick();
          _phase = _TouchPhase.twoFingerViewport;
        }
      }

      if (_phase == _TouchPhase.twoFingerViewport) {
        final safePrevSpan = math.max(_twoFingerLastSpan, 1.0);
        final scaleRatio = span / safePrevSpan;
        callbacks.onPinchZoom?.call(scaleRatio, centroid, centroidDelta);
      } else if (_phase == _TouchPhase.twoFingerScroll && !_isViewOnly) {
        // Locked remote 2D scroll: finger span changes are ignored completely
        // so scrolling can never accidentally trigger pinch zoom.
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
      _threeFingerAccumulatedDelta += centroid - _threeFingerLastCentroid;
      _threeFingerLastCentroid = centroid;
      final dx = _threeFingerAccumulatedDelta.dx;
      final dy = _threeFingerAccumulatedDelta.dy;
      final absDx = dx.abs();
      final absDy = dy.abs();
      final fallbackThreshold = kThreeFingerSwipeThresholdPt * 1.5;
      final dominantHorizontal = absDx >= kThreeFingerSwipeThresholdPt &&
          (absDx >= absDy * kThreeFingerAxisDominanceRatio ||
              (absDx >= fallbackThreshold && absDx >= absDy));
      final dominantVertical = absDy >= kThreeFingerSwipeThresholdPt &&
          (absDy >= absDx * kThreeFingerAxisDominanceRatio ||
              (absDy >= fallbackThreshold && absDy > absDx));
      if (dominantHorizontal) {
        _phase = _TouchPhase.threeFingerConsumed;
        callbacks.onThreeFingerHorizontalSwipe?.call(dx < 0);
      } else if (dominantVertical) {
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
      _cancelLongPressDragTimer();
      _cancelTwoFingerLongPressScrollTimer();
      final elapsed = timestampMs - active.downTimeMs;
      final totalMove = (localPosition - active.startLocal).distance;

      switch (_phase) {
        case _TouchPhase.oneFingerPending:
          if (elapsed <= kTapMaxDurationMs && totalMove <= kTapMaxMovementPt) {
            if (_mode == VibeIosTouchMode.trackpad) {
              if (_pendingSecondTapWindow) {
                _pendingSecondTapWindow = false;
                _lastSingleTapUpMs = null;
                _lastSingleTapLocal = null;
                if (!_isViewOnly) {
                  callbacks.onLeftDoubleClick?.call();
                }
              } else {
                _lastSingleTapUpMs = timestampMs;
                _lastSingleTapLocal = localPosition;
                if (!_isViewOnly) {
                  callbacks.onLeftClick?.call();
                }
              }
            } else {
              // Direct touch mode
              if (_pendingSecondTapWindow) {
                _pendingSecondTapWindow = false;
                _lastSingleTapUpMs = null;
                _lastSingleTapLocal = null;
                if (!_isViewOnly) {
                  callbacks.onDirectDoubleTap?.call(localPosition);
                }
              } else {
                _lastSingleTapUpMs = timestampMs;
                _lastSingleTapLocal = localPosition;
                if (!_isViewOnly) {
                  callbacks.onDirectTap?.call(localPosition);
                }
              }
            }
          }
          break;
        case _TouchPhase.tapAndDrag:
        case _TouchPhase.longPressDrag:
          callbacks.onLeftDragEnd?.call();
          break;
        case _TouchPhase.directDrag:
          callbacks.onDirectDragEnd?.call();
          break;
        case _TouchPhase.twoFingerPending:
          _handleTwoFingerTapComplete(timestampMs, active, localPosition);
          break;
        case _TouchPhase.twoFingerViewport:
          callbacks.onPinchEnd?.call();
          break;
        case _TouchPhase.twoFingerScroll:
          callbacks.onTwoFingerScrollEnd?.call();
          break;
        case _TouchPhase.idle:
        case _TouchPhase.oneFingerMove:
        case _TouchPhase.threeFingerPending:
        case _TouchPhase.threeFingerConsumed:
          break;
      }

      _phase = _TouchPhase.idle;
      _pendingSecondTapWindow = false;
      _threeFingerLastCentroid = Offset.zero;
      _threeFingerAccumulatedDelta = Offset.zero;
      callbacks.onTouchSequenceEnd?.call();
      return;
    }

    // Re-anchor reference centroid when lifting a finger while still >= 3
    // pointers down (e.g. 4 -> 3 staggered lift) so removing an outer finger
    // never creates a discontinuous centroid jump.
    if (remaining >= 3 && _phase == _TouchPhase.threeFingerPending) {
      _threeFingerLastCentroid = _centroidOfActivePointers();
      return;
    }

    // One finger lifted while another remains down during a 2-finger gesture:
    // cancel the 260ms hold timer and end scroll or viewport pinch immediately
    // so the residual single finger enters consumed state without jumping cursor.
    _cancelTwoFingerLongPressScrollTimer();
    if (_phase == _TouchPhase.twoFingerScroll) {
      callbacks.onTwoFingerScrollEnd?.call();
      _phase = _TouchPhase.threeFingerConsumed;
    } else if (_phase == _TouchPhase.twoFingerViewport) {
      callbacks.onPinchEnd?.call();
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

  void _handleTwoFingerTapComplete(
    int timestampMs,
    _ActiveTouchPoint lastLifted,
    Offset lastLiftedLocal,
  ) {
    final elapsed = timestampMs - _twoFingerStartMs;
    final centroidMove =
        (_twoFingerLastCentroid - _twoFingerStartCentroid).distance;
    final spanDelta = (_twoFingerLastSpan - _twoFingerStartSpan).abs();
    final residualMove = (lastLiftedLocal - lastLifted.startLocal).distance;
    if (elapsed > kTwoFingerTapMaxDurationMs ||
        centroidMove > kTwoFingerTapMaxMovePt ||
        spanDelta > kTwoFingerViewportSpanDeltaPt ||
        residualMove > kTwoFingerTapMaxMovePt) {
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
      if (_isViewOnly) return;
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

  void _scheduleLongPressDragTimer(int pointer) {
    _cancelLongPressDragTimer();
    final factory = scheduleTimer ?? Timer.new;
    _longPressDragTimer = factory(
      const Duration(milliseconds: kLongPressDragMs),
      () {
        _longPressDragTimer = null;
        if (_phase != _TouchPhase.oneFingerPending ||
            _pointers.length != 1 ||
            _isViewOnly) {
          return;
        }
        final active = _pointers[pointer];
        if (active == null) return;
        if ((active.local - active.startLocal).distance > kTapMaxMovementPt) {
          return;
        }
        _pendingSecondTapWindow = false;
        _lastSingleTapUpMs = null;
        _lastSingleTapLocal = null;
        callbacks.onLongPressDragHaptic?.call();
        if (_mode == VibeIosTouchMode.trackpad) {
          _phase = _TouchPhase.longPressDrag;
          callbacks.onLeftDragStart?.call();
        } else {
          _phase = _TouchPhase.directDrag;
          callbacks.onDirectDragStart?.call(active.local);
        }
      },
    );
  }

  void _cancelLongPressDragTimer() {
    _longPressDragTimer?.cancel();
    _longPressDragTimer = null;
  }

  void _scheduleTwoFingerLongPressScrollTimer() {
    _cancelTwoFingerLongPressScrollTimer();
    final factory = scheduleTimer ?? Timer.new;
    _twoFingerLongPressScrollTimer = factory(
      const Duration(milliseconds: kTwoFingerLongPressScrollMs),
      () {
        _twoFingerLongPressScrollTimer = null;
        if (_phase != _TouchPhase.twoFingerPending ||
            _pointers.length != 2 ||
            _isViewOnly) {
          return;
        }
        final pts = _pointers.values.toList(growable: false);
        final centroid = (pts[0].local + pts[1].local) / 2.0;
        final span = (pts[0].local - pts[1].local).distance;
        final centroidMove = (centroid - _twoFingerStartCentroid).distance;
        final spanDelta = (span - _twoFingerStartSpan).abs();
        if (centroidMove > kTwoFingerLongPressMaxMovePt ||
            spanDelta > kTwoFingerLongPressMaxSpanDeltaPt) {
          return;
        }
        _cancelDeferredTwoFingerRightClick();
        callbacks.onTwoFingerScrollLockHaptic?.call();
        _phase = _TouchPhase.twoFingerScroll;
        _twoFingerLastCentroid = centroid;
        _twoFingerLastSpan = span;
        callbacks.onTwoFingerScrollStart?.call();
      },
    );
  }

  void _cancelTwoFingerLongPressScrollTimer() {
    _twoFingerLongPressScrollTimer?.cancel();
    _twoFingerLongPressScrollTimer = null;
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
    this.resetRevision = 0,
    this.resetListenable,
  });

  final VibeIosEffectiveInputMode effectiveMode;
  final bool isViewOnly;
  final bool Function() isCanvasZoomed;
  final VibeIosTouchCallbacks callbacks;
  final bool Function(Offset globalPosition)? shouldIgnoreTouch;
  final double baseSensitivity;

  /// Monotonically incremented revision that triggers `_machine.cancelAll()`
  /// whenever its value changes across rebuilds.
  final int resetRevision;

  /// Optional synchronous external reset signal whose notifications immediately
  /// invoke `_machine.cancelAll()` even when the app is backgrounded without a
  /// pending frame pump.
  final Listenable? resetListenable;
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

  final Set<int> _ignoredStylusPointers = <int>{};

  void _handleExternalReset() {
    _ignoredStylusPointers.clear();
    _machine.cancelAll();
  }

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
    widget.resetListenable?.addListener(_handleExternalReset);
  }

  @override
  void didUpdateWidget(covariant VibeIosTouchGestureRegion oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.resetListenable != widget.resetListenable) {
      oldWidget.resetListenable?.removeListener(_handleExternalReset);
      widget.resetListenable?.addListener(_handleExternalReset);
    }
    _machine
      ..callbacks = widget.callbacks
      ..baseSensitivity = widget.baseSensitivity
      ..isCanvasZoomed = widget.isCanvasZoomed
      ..shouldIgnoreTouch = widget.shouldIgnoreTouch;
    if (widget.resetRevision != oldWidget.resetRevision) {
      _ignoredStylusPointers.clear();
      _machine.cancelAll();
    }
    if (widget.effectiveMode ==
        VibeIosEffectiveInputMode.peripheralPassthrough) {
      _ignoredStylusPointers.clear();
      _machine.cancelAll();
    } else if (_machine.mode != _resolvedTouchMode) {
      _machine.updateMode(_resolvedTouchMode);
    }
    _machine.isViewOnly = widget.isViewOnly;
  }

  @override
  void dispose() {
    widget.resetListenable?.removeListener(_handleExternalReset);
    _ignoredStylusPointers.clear();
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
      onPointerDown: (e) {
        if (e.kind == PointerDeviceKind.stylus &&
            (e.buttons & (kPrimaryStylusButton | kSecondaryStylusButton)) !=
                0) {
          // Stylus side-button right-click is owned by outer RawPointerMouseRegion;
          // suppress it here so it never double-fires a touch left-click.
          _ignoredStylusPointers.add(e.pointer);
          return;
        }
        _machine.handlePointerDown(
          pointer: e.pointer,
          kind: e.kind,
          localPosition: e.localPosition,
          globalPosition: e.position,
          timestampMs: e.timeStamp != Duration.zero
              ? e.timeStamp.inMilliseconds
              : DateTime.now().millisecondsSinceEpoch,
        );
      },
      onPointerMove: (e) {
        if (_ignoredStylusPointers.contains(e.pointer)) return;
        _machine.handlePointerMove(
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
        );
      },
      onPointerUp: (e) {
        if (_ignoredStylusPointers.remove(e.pointer)) return;
        _machine.handlePointerUp(
          pointer: e.pointer,
          kind: e.kind,
          localPosition: e.localPosition,
          timestampMs: e.timeStamp != Duration.zero
              ? e.timeStamp.inMilliseconds
              : DateTime.now().millisecondsSinceEpoch,
        );
      },
      onPointerCancel: (e) {
        if (_ignoredStylusPointers.remove(e.pointer)) return;
        _machine.handlePointerCancel(
          pointer: e.pointer,
          kind: e.kind,
        );
      },
      child: widget.child,
    );
  }
}
