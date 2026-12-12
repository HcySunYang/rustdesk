import 'dart:convert';
import 'dart:ui' show Offset, Size;

import 'package:flutter_hbb/common/vibe_l10n/vibe_l10n.dart';
import 'package:flutter_hbb/consts.dart';
import 'package:flutter_hbb/models/model.dart';

/// Fixed height of the macOS top Liquid Glass multi-display tab bar.
const double kVibeDisplayTabBarHeight = 38.0;

/// Fixed height of the macOS PiP cruise window header bar (M04).
const double kVibePipHeaderHeight = 30.0;

/// Minimum downward vertical drag distance (logical px) from a display tab
/// required to detach that display into an independent window.
const double kVibeDisplayDetachDragThresholdPx = 36.0;

/// Vertical-to-horizontal dominance ratio so horizontal scrolling or accidental
/// micro-jiggle clicks never trigger a detach.
const double kVibeDisplayDetachVerticalDominanceRatio = 1.15;

const double _kSameAspectRatioTolerance = 0.03;

/// Single source of truth for whether the macOS top 38px [VibeDisplayTabBar]
/// is mounted above the remote video canvas.
///
/// Shared by [RemotePage] (layout) and [CanvasModel] (viewport size & pointer
/// coordinate offset) so layout and input coordinates never drift out of sync.
bool shouldShowVibeDisplayTabBar({
  required bool isMacOSHost,
  required ConnType connType,
  required bool isPeerInfoSet,
  bool isPipMode = false,
}) =>
    isMacOSHost &&
    connType == ConnType.defaultConn &&
    isPeerInfoSet &&
    !isPipMode;

/// Single source of truth for whether the macOS 30px [VibePipHeaderBar]
/// replaces the display tab bar above the remote canvas.
bool shouldShowVibePipHeader({
  required bool isMacOSHost,
  required ConnType connType,
  required bool isPipMode,
}) =>
    isMacOSHost && connType == ConnType.defaultConn && isPipMode;

/// Resolves the exact extra top inset above the remote canvas so [RemotePage]
/// and [CanvasModel.effectiveTopToEdge] stay strictly aligned across normal,
/// fullscreen, and PiP cruise window modes.
double resolveVibeExtraTopInset({
  required bool isMacOSHost,
  required ConnType connType,
  required bool isPeerInfoSet,
  required bool isPipMode,
}) {
  if (shouldShowVibePipHeader(
    isMacOSHost: isMacOSHost,
    connType: connType,
    isPipMode: isPipMode,
  )) {
    return kVibePipHeaderHeight;
  }
  if (shouldShowVibeDisplayTabBar(
    isMacOSHost: isMacOSHost,
    connType: connType,
    isPeerInfoSet: isPeerInfoSet,
    isPipMode: isPipMode,
  )) {
    return kVibeDisplayTabBarHeight;
  }
  return 0.0;
}

/// Identifies the primary display index from [displays].
///
/// Prefers the display anchored at `(0, 0)` (macOS primary display origin),
/// falling back to index `0` when none sits at `(0, 0)` or `-1` when empty.
int resolvePrimaryDisplayIndex(List<Display> displays) {
  if (displays.isEmpty) return -1;
  for (int i = 0; i < displays.length; i++) {
    final d = displays[i];
    if (d.x.abs() < 0.5 && d.y.abs() < 0.5) {
      return i;
    }
  }
  return 0;
}

/// Formats a concise display tab title (e.g. `Display 1 · Main` / `屏幕 1 · 主`).
String formatDisplayTabLabel(
  int index, {
  required bool isPrimary,
  VibeStrings? l10n,
}) {
  final number = index + 1;
  return (l10n ?? VibeL10n.current)
      .displayTabLabel(number, isPrimary: isPrimary);
}

/// Returns the logical resolution of a remote [display] (`width / scale`).
///
/// On macOS Retina hosts, `Display.width` and `Display.height` carry backing
/// physical pixels while `Display.scale` carries the Retina factor (e.g. `2.0`).
/// Dividing by `scale` produces logical points matching `MacGetModes`/`MacSetMode`.
Resolution logicalResolutionOfDisplay(Display display) {
  final scale = display.scale > 1.0 ? display.scale : 1.0;
  final w = (display.width / scale).round();
  final h = (display.height / scale).round();
  return Resolution(w, h);
}

/// Returns true when the remote display is running in a HiDPI / Retina mode.
bool isDisplayHiDpi(Display display) => display.scale > 1.05;

/// Resolves whether the remote display at [displayIndex] is physically running
/// in HiDPI / Retina mode, decoupling physical monitor mode from `S2` 1x
/// logical capture scaling (`Display.scale == 1.0`).
///
/// Prefers `PeerInfo.platform_additions['display_hidpi_flags'][displayIndex]`
/// when advertised by the host, falling back to [isDisplayHiDpi] for older
/// hosts.
bool resolveDisplayPhysicalHiDpi({
  required Display display,
  required int displayIndex,
  Map<String, dynamic>? platformAdditions,
}) {
  final flags = platformAdditions?[kPlatformAdditionsDisplayHiDpiFlags];
  if (flags is List && displayIndex >= 0 && displayIndex < flags.length) {
    final flag = flags[displayIndex];
    if (flag is bool) {
      return flag;
    }
  }
  return isDisplayHiDpi(display);
}

/// Formats a `W×H` resolution label, returning `''` for invalid dimensions.
String formatResolutionLabel(int width, int height) {
  if (width <= 0 || height <= 0) return '';
  return '$width×$height';
}

/// Parses `bind.mainGetMainDisplay()` JSON into a local logical [Resolution].
///
/// On macOS, `main_get_main_display()` returns `scrap::Display::width()/height()`,
/// which are multiplied by `BackingScaleFactor` when Retina capture is enabled.
/// When [divideByDprWhenNoScaleFactor] is true and JSON has no `scaleFactor`
/// field, dividing by [devicePixelRatio] recovers logical points so matching
/// against remote macOS logical modes (`MacGetModes`) does not 2x-overshoot.
Resolution? parseMainDisplayLogicalResolution(
  String rawJson, {
  double devicePixelRatio = 1.0,
  bool divideByDprWhenNoScaleFactor = false,
}) {
  final trimmed = rawJson.trim();
  if (trimmed.isEmpty) return null;
  try {
    final decoded = jsonDecode(trimmed);
    if (decoded is! Map<String, dynamic>) return null;
    final rawW = decoded['w'];
    final rawH = decoded['h'];
    if (rawW is! num || rawH is! num) return null;
    if (rawW <= 0 || rawH <= 0) return null;

    final rawScale = decoded['scaleFactor'];
    double divisor = 1.0;
    if (rawScale is num && rawScale > 0) {
      divisor = rawScale.toDouble();
    } else if (divideByDprWhenNoScaleFactor && devicePixelRatio > 1.0) {
      divisor = devicePixelRatio;
    }

    final logicalW = (rawW.toDouble() / divisor).round();
    final logicalH = (rawH.toDouble() / divisor).round();
    if (logicalW <= 0 || logicalH <= 0) return null;
    return Resolution(logicalW, logicalH);
  } catch (_) {
    return null;
  }
}

/// Resolves the local controller's logical display resolution.
///
/// Prefers the live Flutter [displayPhysicalSize] / [devicePixelRatio] of the
/// monitor currently hosting the remote window (accurate across multi-monitor
/// setups and unaffected by server-side `ENABLE_RETINA`), falling back to
/// `bind.mainGetMainDisplay()` JSON when display metrics are unavailable.
Resolution? resolveLocalLogicalResolution({
  Size? displayPhysicalSize,
  double devicePixelRatio = 1.0,
  String? mainDisplayJson,
  bool isMacOSHost = true,
}) {
  final dpr = devicePixelRatio > 0 ? devicePixelRatio : 1.0;
  if (displayPhysicalSize != null &&
      displayPhysicalSize.width.isFinite &&
      displayPhysicalSize.height.isFinite &&
      displayPhysicalSize.width > 0 &&
      displayPhysicalSize.height > 0) {
    final w = (displayPhysicalSize.width / dpr).round();
    final h = (displayPhysicalSize.height / dpr).round();
    if (w > 0 && h > 0) {
      return Resolution(w, h);
    }
  }
  if (mainDisplayJson == null || mainDisplayJson.isEmpty) return null;
  return parseMainDisplayLogicalResolution(
    mainDisplayJson,
    devicePixelRatio: dpr,
    divideByDprWhenNoScaleFactor: isMacOSHost,
  );
}

/// Selects the best-fit target logical resolution from [availableResolutions]
/// for a controller whose logical viewport is [localLogical].
///
/// Priority:
/// 1. Virtual displays accept [localLogical] directly.
/// 2. Exact `(width, height)` match.
/// 3. Same aspect ratio (within tolerance) with smallest normalized dimension
///    distance to [localLogical] (preferring crisp higher area on tie).
/// 4. Nearest overall aspect ratio + dimension distance across all candidates.
Resolution? pickBestFitResolution(
  Resolution? localLogical,
  List<Resolution> availableResolutions, {
  bool isVirtualDisplay = false,
}) {
  if (localLogical == null ||
      localLogical.width <= 0 ||
      localLogical.height <= 0) {
    return null;
  }
  if (isVirtualDisplay) {
    return Resolution(localLogical.width, localLogical.height);
  }

  final valid = availableResolutions
      .where((r) => r.width > 0 && r.height > 0)
      .toList(growable: false);
  if (valid.isEmpty) return null;

  for (final r in valid) {
    if (r.width == localLogical.width && r.height == localLogical.height) {
      return r;
    }
  }

  final targetAspect = localLogical.width / localLogical.height;

  double sizeDistance(Resolution r) {
    final dw = (r.width - localLogical.width).abs() / localLogical.width;
    final dh = (r.height - localLogical.height).abs() / localLogical.height;
    return dw + dh;
  }

  double aspectDelta(Resolution r) =>
      ((r.width / r.height) - targetAspect).abs();

  final sameAspect = valid
      .where((r) => aspectDelta(r) <= _kSameAspectRatioTolerance)
      .toList(growable: false);

  final pool = sameAspect.isNotEmpty ? sameAspect : valid;
  final useAspectWeight = sameAspect.isEmpty;

  Resolution best = pool.first;
  double bestScore = double.infinity;

  for (final r in pool) {
    final dist = sizeDistance(r);
    final score = useAspectWeight ? aspectDelta(r) * 4.0 + dist : dist;
    final isBetter = score < bestScore - 1e-6 ||
        ((score - bestScore).abs() <= 1e-6 &&
            (r.width * r.height) > (best.width * best.height));
    if (isBetter) {
      bestScore = score;
      best = r;
    }
  }
  return best;
}

/// Checks whether [currentDisplay]'s logical resolution already matches
/// [targetResolution].
///
/// When [requireHiDpi] is true (default for the macOS "匹配本机 HiDPI" action),
/// a LoDPI (`scale <= 1.05`) display at the same logical dimensions is not
/// considered matched so the user can still click to upgrade to HiDPI.
/// Pass [isPhysicalHiDpi] when physical Retina status is known independently
/// of capture scaling (e.g. `S2` 1x logical capture on a 5K Retina host).
bool isCurrentResolutionMatched({
  required Display? currentDisplay,
  required Resolution? targetResolution,
  bool requireHiDpi = true,
  bool? isPhysicalHiDpi,
}) {
  if (currentDisplay == null || targetResolution == null) return false;
  final effectiveHiDpi = isPhysicalHiDpi ?? isDisplayHiDpi(currentDisplay);
  if (requireHiDpi && !effectiveHiDpi) return false;
  final logical = logicalResolutionOfDisplay(currentDisplay);
  return logical.width == targetResolution.width &&
      logical.height == targetResolution.height;
}

/// Determines whether a pointer drag delta away from the top tab bar should
/// detach the dragged display tab into a standalone window.
bool shouldDetachDisplayOnDrag(
  Offset dragDelta, {
  double verticalThreshold = kVibeDisplayDetachDragThresholdPx,
  double verticalDominanceRatio = kVibeDisplayDetachVerticalDominanceRatio,
}) {
  if (dragDelta.dy < verticalThreshold) return false;
  return dragDelta.dy.abs() >= dragDelta.dx.abs() * verticalDominanceRatio;
}

/// Computes an adjacent display index to switch the current window to before
/// detaching [detachedDisplay], avoiding two windows mirroring the same screen.
///
/// Only switches when there is currently a single remote session window for the
/// peer (`peerSessionCount <= 1`), multiple displays exist, and the user is
/// detaching the exact display currently shown in this window.
int? pickAdjacentDisplayAfterDetach({
  required int detachedDisplay,
  required int currentDisplay,
  required int displayCount,
  required int peerSessionCount,
}) {
  if (peerSessionCount > 1) return null;
  if (displayCount <= 1) return null;
  if (detachedDisplay != currentDisplay) return null;
  if (detachedDisplay < 0 || detachedDisplay >= displayCount) return null;
  return (detachedDisplay + 1) % displayCount;
}

/// Per-session single-shot coordinator for auto-matching a remote macOS
/// display's HiDPI logical resolution to the local controller on connect.
///
/// The host restores the original resolution automatically on disconnect via
/// `CHANGED_RESOLUTIONS`.
class VibeAutoHiDpiMatcher {
  bool _attempted = false;
  int _lastPeerInfoEpoch = 0;

  bool get attempted => _attempted;

  void reset() {
    _attempted = false;
  }

  /// Re-arms the single-shot guard when a new non-cached `handlePeerInfo`
  /// arrives on the same tab (e.g., network drop / wake / relay-switch
  /// reconnect after the host restored its original resolution on disconnect).
  void syncPeerInfoEpoch(int peerInfoEpoch) {
    if (peerInfoEpoch > 0 && peerInfoEpoch != _lastPeerInfoEpoch) {
      _lastPeerInfoEpoch = peerInfoEpoch;
      _attempted = false;
    }
  }

  /// Returns the best-fit [Resolution] to apply once, or `null` when disabled,
  /// already attempted, not yet ready, unsupported, or already matched.
  ///
  /// Does not consume [attempted] until `displays`, `resolutions`, and
  /// `localLogical` are all available.
  Resolution? takeResolutionToApply({
    required bool enabled,
    required bool isMacOSHost,
    required bool canChangeResolution,
    required int currentDisplay,
    required List<Display> displays,
    required List<Resolution> resolutions,
    required Resolution? localLogical,
    Map<String, dynamic>? platformAdditions,
    bool isVirtualDisplay = false,
  }) {
    if (!enabled ||
        _attempted ||
        !isMacOSHost ||
        !canChangeResolution ||
        currentDisplay == kAllDisplayValue ||
        currentDisplay < 0 ||
        currentDisplay >= displays.length ||
        resolutions.isEmpty ||
        localLogical == null) {
      return null;
    }

    _attempted = true;

    final bestFit = pickBestFitResolution(
      localLogical,
      resolutions,
      isVirtualDisplay: isVirtualDisplay,
    );
    if (bestFit == null) {
      return null;
    }

    final activeDisplay = displays[currentDisplay];
    final isPhysicalHiDpi = resolveDisplayPhysicalHiDpi(
      display: activeDisplay,
      displayIndex: currentDisplay,
      platformAdditions: platformAdditions,
    );
    final alreadyMatched = isCurrentResolutionMatched(
      currentDisplay: activeDisplay,
      targetResolution: bestFit,
      isPhysicalHiDpi: isPhysicalHiDpi,
    );
    if (alreadyMatched) {
      return null;
    }

    return bestFit;
  }
}
