import 'dart:convert';
import 'dart:math' as math;
import 'dart:ui' show Offset, Size;

import 'package:flutter_hbb/common/vibe_l10n/vibe_l10n.dart';
import 'package:flutter_hbb/consts.dart';
import 'package:flutter_hbb/models/model.dart';
import 'package:flutter_hbb/models/platform_model.dart';

/// Fixed height of the unified macOS top Liquid Glass remote session &
/// multi-display tab bar (matches Figma V2.1 `S06a`/`S06d` `42px` spec).
const double kVibeDisplayTabBarHeight = 42.0;

/// Top-edge hover trigger band height (logical px) used to reveal the
/// auto-hidden multi-display tab bar in macOS fullscreen 1:1 mode.
const double kVibeFullscreenTopBarRevealTriggerPx = 8.0;

/// Fixed height of the macOS PiP cruise window header bar (M04).
const double kVibePipHeaderHeight = 30.0;

/// Minimum downward vertical drag distance (logical px) from a display tab
/// required to detach that display into an independent window.
const double kVibeDisplayDetachDragThresholdPx = 36.0;

/// Vertical-to-horizontal dominance ratio so horizontal scrolling or accidental
/// micro-jiggle clicks never trigger a detach.
const double kVibeDisplayDetachVerticalDominanceRatio = 1.15;

const double _kSameAspectRatioTolerance = 0.03;

/// Persistent preference for auto-hiding the 38px [VibeDisplayTabBar] in macOS
/// fullscreen so matched/same-resolution sessions achieve exact 1:1 physical
/// pixels (`FilterQuality.none`) instead of downscaling at ~0.96x.
///
/// Defaults to `true` when unset.
class VibeFullscreenAutoHideTopBarPreference {
  const VibeFullscreenAutoHideTopBarPreference._();

  static bool load({String Function(String key)? reader}) {
    try {
      final raw = reader != null
          ? reader(kOptionVibeFullscreenAutoHideTopBar)
          : bind.getLocalFlutterOption(k: kOptionVibeFullscreenAutoHideTopBar);
      final normalized = raw.trim().toUpperCase();
      if (normalized.isEmpty) return true;
      if (normalized == 'N' || normalized == 'FALSE' || normalized == '0') {
        return false;
      }
      return true;
    } catch (_) {
      return true;
    }
  }

  static Future<void> save(
    bool enabled, {
    Future<void> Function(String key, String value)? writer,
  }) async {
    final encoded = enabled ? 'Y' : 'N';
    try {
      if (writer != null) {
        await writer(kOptionVibeFullscreenAutoHideTopBar, encoded);
      } else {
        await bind.setLocalFlutterOption(
          k: kOptionVibeFullscreenAutoHideTopBar,
          v: encoded,
        );
      }
    } catch (_) {
      // Ignore storage failures in headless tests.
    }
  }
}

/// Single source of truth for whether the macOS top 38px [VibeDisplayTabBar]
/// is mounted docked above the remote video canvas (taking 38px layout height).
///
/// Shared by [RemotePage] (layout) and [CanvasModel] (viewport size & pointer
/// coordinate offset) so layout and input coordinates never drift out of sync.
bool shouldShowVibeDisplayTabBar({
  required bool isMacOSHost,
  required ConnType connType,
  required bool isPeerInfoSet,
  bool isPipMode = false,
  bool isFullscreen = false,
  bool autoHideInFullscreen = true,
}) =>
    isMacOSHost &&
    connType == ConnType.defaultConn &&
    isPeerInfoSet &&
    !isPipMode &&
    !(isFullscreen && autoHideInFullscreen);

/// Single source of truth for whether [VibeDisplayTabBar] floats as a top-edge
/// hover overlay in macOS fullscreen instead of reserving 38px in the layout
/// column.
bool shouldUseFullscreenOverlayVibeDisplayTabBar({
  required bool isMacOSHost,
  required ConnType connType,
  required bool isPeerInfoSet,
  bool isPipMode = false,
  required bool isFullscreen,
  bool autoHideInFullscreen = true,
}) =>
    isMacOSHost &&
    connType == ConnType.defaultConn &&
    isPeerInfoSet &&
    !isPipMode &&
    isFullscreen &&
    autoHideInFullscreen;

/// Pure predicate deciding whether the fullscreen overlay [VibeDisplayTabBar]
/// should currently be revealed.
bool shouldRevealFullscreenVibeDisplayTabBar({
  required bool pointerHoveringOverlay,
  required bool inputEscaped,
  required bool diagnosticsOpen,
  bool popupMenuOpen = false,
  bool controlCenterExpanded = false,
}) =>
    pointerHoveringOverlay ||
    inputEscaped ||
    diagnosticsOpen ||
    popupMenuOpen ||
    controlCenterExpanded;

/// Resolves the top offset for floating canvas cards/banners (diagnostics card,
/// QoS banner, reconnect capsule) so they never get occluded by the 38px
/// fullscreen overlay top bar.
double resolveVibeCanvasOverlayTopOffset({
  required double baseTop,
  required bool useFullscreenTopBarOverlay,
}) =>
    useFullscreenTopBarOverlay ? kVibeDisplayTabBarHeight + baseTop : baseTop;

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
  bool isFullscreen = false,
  bool autoHideInFullscreen = true,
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
    isFullscreen: isFullscreen,
    autoHideInFullscreen: autoHideInFullscreen,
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

/// Single source of truth for whether the remote privacy shield can currently
/// be toggled on or off for a session, shared by both [VibeRemoteDisplayTabBar]
/// and [VibeFloatingControlCenter].
bool isVibePrivacyModeAvailable({
  required bool viewOnly,
  required Map<String, dynamic> permissions,
  required Map<String, dynamic> platformAdditions,
  required bool privacyActive,
}) {
  if (viewOnly) return false;
  final hasPrivacyPerm = permissions['privacy_mode'] != false;
  if (!hasPrivacyPerm && !privacyActive) return false;
  final privacyImpls =
      platformAdditions[kPlatformAdditionsSupportedPrivacyModeImpl]
          as List<dynamic>?;
  return privacyImpls == null || privacyImpls.isNotEmpty;
}

/// Resolves a clean, concise macOS remote device title for the single-row top
/// bar: prefers explicit [alias], otherwise strips mDNS/FQDN domain suffixes
/// (such as `.local` or `.guest.corp`) from [hostname], falling back to
/// [peerId].
String formatShortRemotePeerTitle({
  required String peerId,
  String? alias,
  String? hostname,
}) {
  final trimmedAlias = alias?.trim() ?? '';
  if (trimmedAlias.isNotEmpty) return trimmedAlias;
  final trimmedHost = hostname?.trim() ?? '';
  if (trimmedHost.isNotEmpty) {
    final dotIdx = trimmedHost.indexOf('.');
    if (dotIdx > 0) {
      return trimmedHost.substring(0, dotIdx);
    }
    return trimmedHost;
  }
  return peerId.trim();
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

/// Default cap on manually created macOS `CGVirtualDisplay` extended screens.
const int kDefaultMacosVirtualDisplayMaxCount = 3;

const int _kMaxSupportedMacosVirtualDisplayCount = 8;

/// Metadata for an active macOS `CGVirtualDisplay` advertised by the host via
/// `PeerInfo.platform_additions['macos_virtual_displays']`.
class VibeMacosVirtualDisplayInfo {
  const VibeMacosVirtualDisplayInfo({
    required this.slot,
    required this.displayId,
    required this.name,
    required this.headless,
    required this.width,
    required this.height,
    required this.hidpi,
  });

  /// Slot `0` is the auto-created clamshell/headless fallback display;
  /// slots `1..=3` are manually created extended virtual displays.
  final int slot;
  final int displayId;
  final String name;
  final bool headless;
  final int width;
  final int height;
  final bool hidpi;

  /// Canonical matching key aligned with `Display.name`.
  String get matchKey => name.isNotEmpty ? name : displayId.toString();

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is VibeMacosVirtualDisplayInfo &&
          other.slot == slot &&
          other.displayId == displayId &&
          other.name == name &&
          other.headless == headless &&
          other.width == width &&
          other.height == height &&
          other.hidpi == hidpi;

  @override
  int get hashCode =>
      Object.hash(slot, displayId, name, headless, width, height, hidpi);

  @override
  String toString() =>
      'VibeMacosVirtualDisplayInfo(slot: $slot, displayId: $displayId, '
      'name: $name, headless: $headless, ${width}x$height, hidpi: $hidpi)';
}

int? _parseIntField(dynamic raw) {
  if (raw is int) return raw;
  if (raw is num) return raw.toInt();
  if (raw is String) return int.tryParse(raw.trim());
  return null;
}

/// Parses `platform_additions['macos_virtual_displays']` into a sorted,
/// validated list of [VibeMacosVirtualDisplayInfo].
List<VibeMacosVirtualDisplayInfo> parseMacosVirtualDisplays(
  Map<String, dynamic>? platformAdditions,
) {
  final raw = platformAdditions?[kPlatformAdditionsMacosVirtualDisplays];
  if (raw is! List) return const <VibeMacosVirtualDisplayInfo>[];

  final result = <VibeMacosVirtualDisplayInfo>[];
  for (final item in raw) {
    if (item is! Map) continue;
    final slot = _parseIntField(item['slot']);
    if (slot == null || slot < 0) continue;

    final displayId = _parseIntField(item['display_id']) ?? 0;
    final rawName = (item['name'] ?? '').toString().trim();
    final name = rawName.isNotEmpty
        ? rawName
        : (displayId > 0 ? displayId.toString() : '');
    if (displayId <= 0 && name.isEmpty) continue;

    final headless = item['headless'] == true;
    final width = _parseIntField(item['width']) ?? 0;
    final height = _parseIntField(item['height']) ?? 0;
    final hidpi = item['hidpi'] == true;

    result.add(VibeMacosVirtualDisplayInfo(
      slot: slot,
      displayId: displayId,
      name: name,
      headless: headless,
      width: width,
      height: height,
      hidpi: hidpi,
    ));
  }

  result.sort((a, b) {
    final bySlot = a.slot.compareTo(b.slot);
    if (bySlot != 0) return bySlot;
    return a.displayId.compareTo(b.displayId);
  });
  return List<VibeMacosVirtualDisplayInfo>.unmodifiable(result);
}

/// Parses `platform_additions['macos_virtual_display_max_count']`, falling back
/// to [kDefaultMacosVirtualDisplayMaxCount] (`3`) and clamping into a safe range.
int parseMacosVirtualDisplayMaxCount(Map<String, dynamic>? platformAdditions) {
  final raw = _parseIntField(
    platformAdditions?[kPlatformAdditionsMacosVirtualDisplayMaxCount],
  );
  if (raw == null || raw <= 0) {
    return kDefaultMacosVirtualDisplayMaxCount;
  }
  return raw.clamp(1, _kMaxSupportedMacosVirtualDisplayCount);
}

/// Matches a remote [display] to its macOS virtual display metadata, if any.
VibeMacosVirtualDisplayInfo? findVirtualDisplayForDisplay(
  Display display,
  List<VibeMacosVirtualDisplayInfo> virtualDisplays,
) {
  if (virtualDisplays.isEmpty) return null;
  final displayName = display.name.trim();
  if (displayName.isEmpty) return null;

  for (final v in virtualDisplays) {
    if (v.name.isNotEmpty && displayName == v.name) {
      return v;
    }
    if (v.displayId > 0 && displayName == v.displayId.toString()) {
      return v;
    }
  }
  return null;
}

/// Preset specification for creating a macOS HiDPI extended virtual display.
class VibeVirtualDisplayPreset {
  const VibeVirtualDisplayPreset({
    required this.width,
    required this.height,
    this.hidpi = true,
    this.isMatchLocal = false,
  });

  final int width;
  final int height;
  final bool hidpi;
  final bool isMatchLocal;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is VibeVirtualDisplayPreset &&
          other.width == width &&
          other.height == height &&
          other.hidpi == hidpi &&
          other.isMatchLocal == isMatchLocal;

  @override
  int get hashCode => Object.hash(width, height, hidpi, isMatchLocal);

  @override
  String toString() =>
      'VibeVirtualDisplayPreset(${width}x$height, hidpi: $hidpi, '
      'isMatchLocal: $isMatchLocal)';
}

/// Builds deduplicated HiDPI creation presets for macOS extended virtual
/// displays, placing the even-rounded local controller logical size first when
/// valid (`>= 800×600`).
List<VibeVirtualDisplayPreset> buildMacosVirtualDisplayPresets(
  Resolution? localLogical,
) {
  final presets = <VibeVirtualDisplayPreset>[];
  final seen = <(int, int)>{};

  if (localLogical != null &&
      localLogical.width >= 800 &&
      localLogical.height >= 600) {
    final evenW = (localLogical.width ~/ 2) * 2;
    final evenH = (localLogical.height ~/ 2) * 2;
    if (evenW >= 800 && evenH >= 600) {
      presets.add(VibeVirtualDisplayPreset(
        width: evenW,
        height: evenH,
        hidpi: true,
        isMatchLocal: true,
      ));
      seen.add((evenW, evenH));
    }
  }

  const standard = <(int, int)>[
    (1920, 1080),
    (2560, 1440),
    (1440, 900),
  ];
  for (final (w, h) in standard) {
    if (seen.add((w, h))) {
      presets.add(VibeVirtualDisplayPreset(
        width: w,
        height: h,
        hidpi: true,
        isMatchLocal: false,
      ));
    }
  }

  return List<VibeVirtualDisplayPreset>.unmodifiable(presets);
}

/// Encodes the JSON payload for `bind.sessionSetCommon` with key
/// [kSessionCommonCreateVirtualDisplay].
String encodeCreateVirtualDisplayPayload({
  int slot = 0,
  required int width,
  required int height,
  bool hidpi = true,
}) {
  return jsonEncode(<String, dynamic>{
    'display': slot,
    'width': width,
    'height': height,
    'hidpi': hidpi,
  });
}

/// Collects all matching identifiers (`name` and `displayId`) for currently
/// active virtual displays so newly created displays can be detected reliably.
Set<String> collectVirtualDisplayKeys(
  List<VibeMacosVirtualDisplayInfo> virtualDisplays,
) {
  final keys = <String>{};
  for (final v in virtualDisplays) {
    if (v.name.isNotEmpty) keys.add(v.name);
    if (v.displayId > 0) keys.add(v.displayId.toString());
  }
  return keys;
}

/// Selects the best surviving display index to switch to *before* removing a
/// virtual display, avoiding the disruptive `display_is_plugged_out_msg` popup.
///
/// Returns `null` when the currently active display is not being removed (or
/// when viewing all displays / no surviving display exists).
int? pickFallbackDisplayAfterVirtualRemove({
  required int? removingSlot,
  required int currentDisplay,
  required List<Display> displays,
  required List<VibeMacosVirtualDisplayInfo> virtualDisplays,
  bool removeAll = false,
}) {
  if (displays.isEmpty ||
      currentDisplay < 0 ||
      currentDisplay >= displays.length) {
    return null;
  }

  bool isBeingRemoved(int index) {
    final info = findVirtualDisplayForDisplay(displays[index], virtualDisplays);
    if (info == null || info.headless) return false;
    if (removeAll) return true;
    return removingSlot != null && info.slot == removingSlot;
  }

  if (!isBeingRemoved(currentDisplay)) {
    return null;
  }

  final surviving = <int>[
    for (int i = 0; i < displays.length; i++)
      if (!isBeingRemoved(i)) i,
  ];
  if (surviving.isEmpty) return null;

  final primaryIndex = resolvePrimaryDisplayIndex(displays);
  if (surviving.contains(primaryIndex) &&
      findVirtualDisplayForDisplay(displays[primaryIndex], virtualDisplays) ==
          null) {
    return primaryIndex;
  }

  for (final idx in surviving) {
    if (findVirtualDisplayForDisplay(displays[idx], virtualDisplays) == null) {
      return idx;
    }
  }

  if (surviving.contains(primaryIndex)) {
    return primaryIndex;
  }
  return surviving.first;
}

/// Finds the display index of a newly added virtual display whose key
/// (`name` / `displayId`) was absent from [previousVirtualKeys].
///
/// Prefers newly created manual (`headless == false`) extended displays so
/// auto-switching lands cleanly on the user's new virtual display tab.
int? findNewlyAddedVirtualDisplayIndex({
  required List<Display> displays,
  required List<VibeMacosVirtualDisplayInfo> virtualDisplays,
  required Set<String> previousVirtualKeys,
}) {
  if (displays.isEmpty || virtualDisplays.isEmpty) return null;

  bool isKnown(VibeMacosVirtualDisplayInfo v) =>
      (v.name.isNotEmpty && previousVirtualKeys.contains(v.name)) ||
      (v.displayId > 0 && previousVirtualKeys.contains(v.displayId.toString()));

  int? fallbackHeadlessIdx;
  for (int i = 0; i < displays.length; i++) {
    final v = findVirtualDisplayForDisplay(displays[i], virtualDisplays);
    if (v == null || isKnown(v)) continue;
    if (!v.headless) {
      return i;
    }
    fallbackHeadlessIdx ??= i;
  }
  return fallbackHeadlessIdx;
}

/// Remaps [currentDisplay] across an [oldDisplays] -> [newDisplays] update by
/// matching stable [Display.name] identity (e.g. macOS `CGDirectDisplayID`).
///
/// Returns the new index in [newDisplays] when the previously active display is
/// still present (whether unchanged or shifted due to an earlier display being
/// added/removed), or `null` when [currentDisplay] is `kAllDisplayValue`, out
/// of bounds, lacks a stable `name`, or is no longer present in [newDisplays].
int? remapDisplayIndexByName({
  required int currentDisplay,
  required List<Display> oldDisplays,
  required List<Display> newDisplays,
}) {
  if (currentDisplay == kAllDisplayValue ||
      currentDisplay < 0 ||
      currentDisplay >= oldDisplays.length ||
      newDisplays.isEmpty) {
    return null;
  }
  final prevName = oldDisplays[currentDisplay].name.trim();
  if (prevName.isEmpty) {
    return null;
  }
  for (int i = 0; i < newDisplays.length; i++) {
    if (newDisplays[i].name.trim() == prevName) {
      return i;
    }
  }
  return null;
}

// ---------------------------------------------------------------------------
// iOS / iPadOS Touch Mode & Mobile HiDPI Adaptive Matching (IOS-5)
// ---------------------------------------------------------------------------

/// Mobile remote touch interaction mode (`vibe-ios-touch-mode`).
enum VibeIosTouchMode {
  trackpad('trackpad'),
  direct('direct');

  const VibeIosTouchMode(this.wireValue);

  final String wireValue;

  static VibeIosTouchMode parse(String? raw) {
    final normalized = (raw ?? '').trim().toLowerCase();
    if (normalized == 'direct' || normalized == 'touch') {
      return VibeIosTouchMode.direct;
    }
    return VibeIosTouchMode.trackpad;
  }
}

/// Deprecated automatic HiDPI resolution matching preference
/// (`vibe-ios-auto-hidpi`).
///
/// Phase 2B P0 Host-Faithful Display invariant: iOS/iPadOS must NEVER
/// automatically alter the remote Mac's physical resolution on connect,
/// reconnect, rotation, or display switch. [load] therefore always returns
/// `false` even when legacy builds persisted `"Y"`, and [save] always writes
/// `'N'` to clear legacy values.
class VibeIosAutoHiDpiPreference {
  const VibeIosAutoHiDpiPreference._();

  static bool load({String Function(String key)? reader}) {
    // Intentionally ignore any legacy `'Y'` persisted by older TestFlight
    // builds to uphold the P0 Host-Faithful Display invariant.
    return false;
  }

  static Future<void> save(
    bool enabled, {
    Future<void> Function(String key, String value)? writer,
  }) async {
    const encoded = 'N';
    try {
      if (writer != null) {
        await writer(kOptionVibeIosAutoHiDpi, encoded);
      } else {
        await bind.mainSetLocalOption(
          key: kOptionVibeIosAutoHiDpi,
          value: encoded,
        );
      }
    } catch (_) {
      // Ignore storage failures in headless tests.
    }
  }
}

const double kVibeIosMinPointerSensitivity = 0.5;
const double kVibeIosMaxPointerSensitivity = 2.0;
const double kVibeIosDefaultPointerSensitivity = 1.0;
const String kVibeIosKeyboardTabIme = 'ime';
const String kVibeIosKeyboardTabVirtual = 'virtual';

/// Visual cursor size presets for iOS / iPadOS remote desktop sessions (`IOS-18`).
///
/// Persisted via pure-Flutter local option `vibe-ios-cursor-size`
/// (`'small'` | `'medium'` | `'large'`), defaulting to [medium].
enum VibeIosCursorSizePreset {
  small('small'),
  medium('medium'),
  large('large');

  const VibeIosCursorSizePreset(this.storageValue);

  final String storageValue;

  static VibeIosCursorSizePreset parse(String? raw) {
    final normalized = (raw ?? '').trim().toLowerCase();
    switch (normalized) {
      case 'small':
        return VibeIosCursorSizePreset.small;
      case 'large':
        return VibeIosCursorSizePreset.large;
      case 'medium':
      default:
        return VibeIosCursorSizePreset.medium;
    }
  }
}

/// Pure Flutter local preferences for Phase 2B iOS/iPadOS Darkroom Remote UX
/// (`bind.getLocalFlutterOption` / `bind.setLocalFlutterOption`).
class VibeIosRemoteV2Preferences {
  const VibeIosRemoteV2Preferences._();

  static bool _parseBoolDefaultTrue(String? raw) {
    final normalized = (raw ?? '').trim().toUpperCase();
    if (normalized.isEmpty) return true;
    if (normalized == 'N' || normalized == 'FALSE' || normalized == '0') {
      return false;
    }
    return true;
  }

  static bool _parseBoolDefaultFalse(String? raw) {
    final normalized = (raw ?? '').trim().toUpperCase();
    return normalized == 'Y' || normalized == 'TRUE' || normalized == '1';
  }

  static String _readOption(
    String key, {
    String Function(String key)? reader,
  }) {
    if (reader != null) {
      return reader(key);
    }
    return bind.getLocalFlutterOption(k: key);
  }

  static Future<void> _writeOption(
    String key,
    String value, {
    Future<void> Function(String key, String value)? writer,
  }) async {
    try {
      if (writer != null) {
        await writer(key, value);
      } else {
        await bind.setLocalFlutterOption(k: key, v: value);
      }
    } catch (_) {
      // Ignore storage failures in headless tests.
    }
  }

  static bool loadShowMouseButtons({String Function(String key)? reader}) {
    try {
      return _parseBoolDefaultTrue(
        _readOption(kOptionVibeIosShowMouseButtons, reader: reader),
      );
    } catch (_) {
      return true;
    }
  }

  static Future<void> saveShowMouseButtons(
    bool enabled, {
    Future<void> Function(String key, String value)? writer,
  }) {
    return _writeOption(
      kOptionVibeIosShowMouseButtons,
      enabled ? 'Y' : 'N',
      writer: writer,
    );
  }

  static double loadPointerSensitivity({String Function(String key)? reader}) {
    try {
      final raw = _readOption(kOptionVibeIosPointerSensitivity, reader: reader)
          .trim();
      final parsed = double.tryParse(raw);
      if (parsed == null || !parsed.isFinite) {
        return kVibeIosDefaultPointerSensitivity;
      }
      return parsed
          .clamp(kVibeIosMinPointerSensitivity, kVibeIosMaxPointerSensitivity)
          .toDouble();
    } catch (_) {
      return kVibeIosDefaultPointerSensitivity;
    }
  }

  static Future<void> savePointerSensitivity(
    double value, {
    Future<void> Function(String key, String value)? writer,
  }) {
    final safe = value.isFinite ? value : kVibeIosDefaultPointerSensitivity;
    final clamped = safe
        .clamp(kVibeIosMinPointerSensitivity, kVibeIosMaxPointerSensitivity)
        .toDouble();
    return _writeOption(
      kOptionVibeIosPointerSensitivity,
      clamped.toStringAsFixed(2),
      writer: writer,
    );
  }

  static VibeIosCursorSizePreset loadCursorSize({
    String Function(String key)? reader,
  }) {
    try {
      return VibeIosCursorSizePreset.parse(
        _readOption(kOptionVibeIosCursorSize, reader: reader),
      );
    } catch (_) {
      return VibeIosCursorSizePreset.medium;
    }
  }

  static Future<void> saveCursorSize(
    VibeIosCursorSizePreset preset, {
    Future<void> Function(String key, String value)? writer,
  }) {
    return _writeOption(
      kOptionVibeIosCursorSize,
      preset.storageValue,
      writer: writer,
    );
  }

  static bool loadNaturalScroll({String Function(String key)? reader}) {
    try {
      return _parseBoolDefaultTrue(
        _readOption(kOptionVibeIosNaturalScroll, reader: reader),
      );
    } catch (_) {
      return true;
    }
  }

  static Future<void> saveNaturalScroll(
    bool enabled, {
    Future<void> Function(String key, String value)? writer,
  }) {
    return _writeOption(
      kOptionVibeIosNaturalScroll,
      enabled ? 'Y' : 'N',
      writer: writer,
    );
  }

  static bool loadShowSignalBadge({String Function(String key)? reader}) {
    try {
      return _parseBoolDefaultTrue(
        _readOption(kOptionVibeIosShowSignalBadge, reader: reader),
      );
    } catch (_) {
      return true;
    }
  }

  static Future<void> saveShowSignalBadge(
    bool enabled, {
    Future<void> Function(String key, String value)? writer,
  }) {
    return _writeOption(
      kOptionVibeIosShowSignalBadge,
      enabled ? 'Y' : 'N',
      writer: writer,
    );
  }

  static String loadKeyboardTab({String Function(String key)? reader}) {
    try {
      final normalized =
          _readOption(kOptionVibeIosKeyboardTab, reader: reader)
              .trim()
              .toLowerCase();
      if (normalized == kVibeIosKeyboardTabVirtual) {
        return kVibeIosKeyboardTabVirtual;
      }
      return kVibeIosKeyboardTabIme;
    } catch (_) {
      return kVibeIosKeyboardTabIme;
    }
  }

  static Future<void> saveKeyboardTab(
    String tab, {
    Future<void> Function(String key, String value)? writer,
  }) {
    final normalized = tab.trim().toLowerCase() == kVibeIosKeyboardTabVirtual
        ? kVibeIosKeyboardTabVirtual
        : kVibeIosKeyboardTabIme;
    return _writeOption(
      kOptionVibeIosKeyboardTab,
      normalized,
      writer: writer,
    );
  }

  static bool loadShortcutStripInKb({String Function(String key)? reader}) {
    try {
      return _parseBoolDefaultTrue(
        _readOption(kOptionVibeIosShortcutStripInKb, reader: reader),
      );
    } catch (_) {
      return true;
    }
  }

  static Future<void> saveShortcutStripInKb(
    bool enabled, {
    Future<void> Function(String key, String value)? writer,
  }) {
    return _writeOption(
      kOptionVibeIosShortcutStripInKb,
      enabled ? 'Y' : 'N',
      writer: writer,
    );
  }

  static bool loadShortcutStripPinned({String Function(String key)? reader}) {
    try {
      return _parseBoolDefaultFalse(
        _readOption(kOptionVibeIosShortcutStripPinned, reader: reader),
      );
    } catch (_) {
      return false;
    }
  }

  static Future<void> saveShortcutStripPinned(
    bool enabled, {
    Future<void> Function(String key, String value)? writer,
  }) {
    return _writeOption(
      kOptionVibeIosShortcutStripPinned,
      enabled ? 'Y' : 'N',
      writer: writer,
    );
  }

  static bool loadAutoClipboardSync({String Function(String key)? reader}) {
    try {
      return _parseBoolDefaultTrue(
        _readOption(kOptionVibeIosAutoClipboardSync, reader: reader),
      );
    } catch (_) {
      return true;
    }
  }

  static Future<void> saveAutoClipboardSync(
    bool enabled, {
    Future<void> Function(String key, String value)? writer,
  }) {
    return _writeOption(
      kOptionVibeIosAutoClipboardSync,
      enabled ? 'Y' : 'N',
      writer: writer,
    );
  }
}

/// Persistent preference for iOS/iPadOS touch interaction mode
/// (`vibe-ios-touch-mode`: `'trackpad'` | `'direct'`). Defaults to `trackpad`.
class VibeIosTouchModePreference {
  const VibeIosTouchModePreference._();

  static VibeIosTouchMode load({String Function(String key)? reader}) {
    try {
      final raw = reader != null
          ? reader(kOptionVibeIosTouchMode)
          : bind.mainGetLocalOption(key: kOptionVibeIosTouchMode);
      return VibeIosTouchMode.parse(raw);
    } catch (_) {
      return VibeIosTouchMode.trackpad;
    }
  }

  static Future<void> save(
    VibeIosTouchMode mode, {
    Future<void> Function(String key, String value)? writer,
  }) async {
    try {
      if (writer != null) {
        await writer(kOptionVibeIosTouchMode, mode.wireValue);
      } else {
        await bind.mainSetLocalOption(
          key: kOptionVibeIosTouchMode,
          value: mode.wireValue,
        );
      }
    } catch (_) {
      // Ignore storage failures in headless tests.
    }
  }
}

int _roundEvenInt(double value) {
  final rounded = (value / 2.0).round() * 2;
  return rounded < 2 ? 2 : rounded;
}

/// Picks the best mobile-friendly HiDPI logical resolution from the remote
/// Mac's [availableResolutions] for an iPhone or iPad viewport.
///
/// Prioritizes a readable logical width band (`960..1680` on iPhone,
/// `1024..2048` on iPad) so 6.1" phones never select microscopic 3840×2160 code
/// text, while matching the current viewport orientation's aspect ratio as
/// closely as possible. Safely falls back across all valid candidates when no
/// mode lies inside the readable band.
Resolution? pickBestFitMobileHiDpiResolution({
  required Size viewportLogicalSize,
  required List<Resolution> availableResolutions,
  bool isVirtualDisplay = false,
}) {
  final vw = viewportLogicalSize.width;
  final vh = viewportLogicalSize.height;
  if (!vw.isFinite || !vh.isFinite || vw <= 0.0 || vh <= 0.0) {
    return null;
  }

  final shortSide = math.min(vw, vh);
  final isTablet = shortSide >= 600.0;
  final isPortrait = vh > vw;
  final targetAspect = vw / vh;

  final int minReadableW = isTablet ? 1024 : 960;
  final int maxReadableW = isTablet ? 2048 : 1680;

  if (isVirtualDisplay) {
    if (isTablet) {
      final clampedW = vw.clamp(1024.0, 2048.0);
      final targetW = _roundEvenInt(clampedW);
      final targetH = _roundEvenInt(math.max(600.0, targetW / targetAspect));
      return Resolution(targetW, targetH);
    }
    if (isPortrait) {
      final targetH = _roundEvenInt(1440.0);
      final targetW = _roundEvenInt(math.max(640.0, targetH * targetAspect));
      return Resolution(targetW, targetH);
    }
    final targetW = _roundEvenInt(1440.0.clamp(minReadableW.toDouble(), maxReadableW.toDouble()));
    final targetH = _roundEvenInt(math.max(600.0, targetW / targetAspect));
    return Resolution(targetW, targetH);
  }

  final valid = availableResolutions
      .where((r) => r.width > 0 && r.height > 0)
      .toList(growable: false);
  if (valid.isEmpty) {
    return null;
  }

  bool isReadable(Resolution r) {
    if (isPortrait && r.height > r.width) {
      final minPortraitW = isTablet ? 768 : 720;
      final maxPortraitH = isTablet ? 2048 : 1680;
      return r.width >= minPortraitW && r.height <= maxPortraitH;
    }
    return r.width >= minReadableW && r.width <= maxReadableW;
  }

  final roundedW = vw.round();
  final roundedH = vh.round();
  for (final r in valid) {
    if (r.width == roundedW && r.height == roundedH && isReadable(r)) {
      return r;
    }
  }

  final readablePool = valid.where(isReadable).toList(growable: false);
  final pool = readablePool.isNotEmpty ? readablePool : valid;
  final fellBackOutsideBand = readablePool.isEmpty;

  final double idealW = isTablet
      ? vw.clamp(1152.0, 1680.0)
      : (isPortrait ? 1280.0 : 1360.0);

  Resolution best = pool.first;
  double bestScore = double.infinity;

  for (final r in pool) {
    final candAspect = r.width / r.height;
    final aspectDelta = (candAspect - targetAspect).abs();
    final widthDeltaNorm = (r.width - idealW).abs() / idealW;
    final oversizePenalty =
        (fellBackOutsideBand && r.width > maxReadableW)
            ? ((r.width - maxReadableW) / maxReadableW) * 1.5
            : 0.0;
    final score = aspectDelta * 3.0 + widthDeltaNorm + oversizePenalty;

    final isBetter = score < bestScore - 1e-6 ||
        ((score - bestScore).abs() <= 1e-6 &&
            (r.width - idealW).abs() < (best.width - idealW).abs());
    if (isBetter) {
      bestScore = score;
      best = r;
    }
  }
  return best;
}

/// Builds a deduplicated list of quick resolution presets for iOS/iPadOS
/// Control Center, strictly restricted to resolutions actually advertised by
/// the remote Mac (unless [isVirtualDisplay] is true).
List<Resolution> buildVibeIosQuickResolutionPresets({
  required Size viewportLogicalSize,
  required List<Resolution> availableResolutions,
  bool isVirtualDisplay = false,
}) {
  final results = <Resolution>[];
  final seen = <(int, int)>{};

  void addUnique(Resolution? r) {
    if (r == null || r.width <= 0 || r.height <= 0) return;
    if (seen.add((r.width, r.height))) {
      results.add(r);
    }
  }

  final bestFit = pickBestFitMobileHiDpiResolution(
    viewportLogicalSize: viewportLogicalSize,
    availableResolutions: availableResolutions,
    isVirtualDisplay: isVirtualDisplay,
  );
  addUnique(bestFit);

  if (isVirtualDisplay) {
    for (final target in [
      Resolution(1280, 720),
      Resolution(1440, 900),
      Resolution(1680, 1050),
      Resolution(1920, 1080),
    ]) {
      addUnique(target);
      if (results.length >= 4) break;
    }
    return List<Resolution>.unmodifiable(results);
  }

  final valid = availableResolutions
      .where((r) => r.width > 0 && r.height > 0)
      .toList(growable: false);
  if (valid.isEmpty) {
    return List<Resolution>.unmodifiable(results);
  }

  const targetAnchors = <(int, int)>[
    (1280, 720),
    (1440, 900),
    (1680, 1050),
    (1920, 1080),
  ];

  for (final (tw, th) in targetAnchors) {
    Resolution? closest;
    double bestDist = double.infinity;
    for (final r in valid) {
      final dw = (r.width - tw).abs() / tw;
      final dh = (r.height - th).abs() / th;
      final dist = dw + dh;
      if (dist <= 0.18 && dist < bestDist) {
        bestDist = dist;
        closest = r;
      }
    }
    addUnique(closest);
    if (results.length >= 4) break;
  }

  return List<Resolution>.unmodifiable(results);
}

/// Resolves the authoritative pre-change logical original resolution for a
/// remote display, preferring the host-reported `originalWidth×originalHeight`
/// over any local client snapshot.
///
/// Returns `null` for virtual displays (which have no physical native mode).
Resolution? resolveDisplayOriginalResolution({
  required Display? activeDisplay,
  required bool isVirtualDisplay,
  Resolution? fallbackOriginal,
}) {
  if (isVirtualDisplay) return null;
  if (activeDisplay != null &&
      activeDisplay.isOriginalResolutionSet &&
      !activeDisplay.isVirtualDisplayResolution &&
      activeDisplay.originalWidth > 0 &&
      activeDisplay.originalHeight > 0) {
    return Resolution(
      activeDisplay.originalWidth,
      activeDisplay.originalHeight,
    );
  }
  return fallbackOriginal;
}

/// Builds the full deduplicated list of manual resolution options for iOS/iPadOS
/// Display subpage ("高级 · 手动临时切分辨率").
///
/// Unlike [buildVibeIosQuickResolutionPresets], physical displays preserve ALL
/// valid resolutions advertised by the remote host (e.g. `2560×1440`,
/// `2048×1152`, `1920×1080`, `1600×900`, `1280×720`) sorted descending by
/// `(width, height)`, plus [originalResolution] / [currentResolution] if valid
/// so the host's native resolution is never hidden or dropped.
List<Resolution> buildVibeIosManualResolutions({
  required List<Resolution> availableResolutions,
  Resolution? currentResolution,
  Resolution? originalResolution,
  bool isVirtualDisplay = false,
  Resolution? virtualBestFit,
}) {
  final results = <Resolution>[];
  final seen = <(int, int)>{};

  void addUnique(Resolution? r) {
    if (r == null || r.width <= 0 || r.height <= 0) return;
    if (seen.add((r.width, r.height))) {
      results.add(r);
    }
  }

  for (final r in availableResolutions) {
    addUnique(r);
  }
  addUnique(originalResolution);
  addUnique(currentResolution);

  if (isVirtualDisplay) {
    addUnique(virtualBestFit);
    for (final target in [
      Resolution(2560, 1440),
      Resolution(1920, 1080),
      Resolution(1680, 1050),
      Resolution(1440, 900),
      Resolution(1280, 720),
    ]) {
      addUnique(target);
    }
  }

  results.sort((a, b) {
    final byW = b.width.compareTo(a.width);
    if (byW != 0) return byW;
    return b.height.compareTo(a.height);
  });

  return List<Resolution>.unmodifiable(results);
}

/// Per-session single-shot coordinator for auto-matching a remote Mac
/// display's HiDPI logical resolution to an iPhone/iPad viewport on connect.
///
/// Re-arms cleanly on each new non-cached `handlePeerInfo` epoch without
/// modifying macOS's [VibeAutoHiDpiMatcher].
class VibeIosAutoHiDpiMatcher {
  bool _attempted = false;
  int _lastPeerInfoEpoch = 0;

  bool get attempted => _attempted;

  void reset() {
    _attempted = false;
  }

  void syncPeerInfoEpoch(int peerInfoEpoch) {
    if (peerInfoEpoch > 0 && peerInfoEpoch != _lastPeerInfoEpoch) {
      _lastPeerInfoEpoch = peerInfoEpoch;
      _attempted = false;
    }
  }

  Resolution? takeResolutionToApply({
    required bool enabled,
    required bool isIOSHost,
    required bool canChangeResolution,
    required int currentDisplay,
    required List<Display> displays,
    required List<Resolution> resolutions,
    required Size viewportLogicalSize,
    Map<String, dynamic>? platformAdditions,
    bool isVirtualDisplay = false,
  }) {
    if (!enabled ||
        _attempted ||
        !isIOSHost ||
        !canChangeResolution ||
        currentDisplay == kAllDisplayValue ||
        currentDisplay < 0 ||
        currentDisplay >= displays.length ||
        (!isVirtualDisplay && resolutions.isEmpty) ||
        !viewportLogicalSize.width.isFinite ||
        !viewportLogicalSize.height.isFinite ||
        viewportLogicalSize.width <= 0.0 ||
        viewportLogicalSize.height <= 0.0) {
      return null;
    }

    _attempted = true;

    final bestFit = pickBestFitMobileHiDpiResolution(
      viewportLogicalSize: viewportLogicalSize,
      availableResolutions: resolutions,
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
