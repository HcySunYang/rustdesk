import 'package:flutter_hbb/common.dart';
import 'package:flutter_hbb/common/vibe_l10n/vibe_l10n.dart';
import 'package:flutter_hbb/consts.dart';
import 'package:flutter_hbb/models/platform_model.dart';

const int kVibeMinBitrateMbps = 1;
const int kVibeMaxBitrateMbps = 100;
const int kVibeDefaultBitrateMbps = 12;
const int kVibeDefaultFps = 60;
const int kVibePromotionGateBitrateMbps = 20;
const int kVibePromotionMinBitrateMbps = 25;

/// Three VibeRemote video quality presets aligned with Rust Core QoS defaults.
enum VibeQualityPreset {
  balanced(
    key: 'balanced',
    imageQuality: kRemoteImageQualityBalanced,
    codecPreference: 'auto',
    i444: false,
    customFps: 60,
    defaultBitrateMbps: 12,
  ),
  codeClarity(
    key: 'code_clarity',
    imageQuality: kRemoteImageQualityBest,
    codecPreference: 'vp9',
    i444: true,
    customFps: 60,
    defaultBitrateMbps: 30,
  ),
  lowBandwidth(
    key: 'low_bandwidth',
    imageQuality: kRemoteImageQualityLow,
    codecPreference: 'auto',
    i444: false,
    customFps: 30,
    defaultBitrateMbps: 6,
  );

  const VibeQualityPreset({
    required this.key,
    required this.imageQuality,
    required this.codecPreference,
    required this.i444,
    required this.customFps,
    required this.defaultBitrateMbps,
  });

  final String key;
  final String imageQuality;
  final String codecPreference;
  final bool i444;
  final int customFps;
  final int defaultBitrateMbps;

  String localizedTitle([VibeStrings? l10n]) {
    final s = l10n ?? VibeL10n.current;
    return switch (this) {
      VibeQualityPreset.balanced => s.qualityPresetBalancedTitle,
      VibeQualityPreset.codeClarity => s.qualityPresetCodeTitle,
      VibeQualityPreset.lowBandwidth => s.qualityPresetLowTitle,
    };
  }

  String localizedShortTitle([VibeStrings? l10n]) {
    final s = l10n ?? VibeL10n.current;
    return switch (this) {
      VibeQualityPreset.balanced => s.qualityPresetBalancedShort,
      VibeQualityPreset.codeClarity => s.qualityPresetCodeShort,
      VibeQualityPreset.lowBandwidth => s.qualityPresetLowShort,
    };
  }

  String localizedSubtitle([VibeStrings? l10n]) {
    final s = l10n ?? VibeL10n.current;
    return switch (this) {
      VibeQualityPreset.balanced => s.qualityPresetBalancedSubtitle,
      VibeQualityPreset.codeClarity => s.qualityPresetCodeSubtitle,
      VibeQualityPreset.lowBandwidth => s.qualityPresetLowSubtitle,
    };
  }

  String get title => localizedTitle();
  String get shortTitle => localizedShortTitle();
  String get subtitle => localizedSubtitle();

  static VibeQualityPreset? tryParse(String? raw) {
    final normalized = raw?.trim().toLowerCase();
    switch (normalized) {
      case 'code_clarity':
        return VibeQualityPreset.codeClarity;
      case 'balanced':
        return VibeQualityPreset.balanced;
      case 'low_bandwidth':
        return VibeQualityPreset.lowBandwidth;
      default:
        return null;
    }
  }

  /// Resolves the active preset from persisted `vibe-quality-preset`, falling
  /// back to legacy RustDesk options and defaulting to [balanced] (VideoToolbox
  /// H.265 hardware encode/decode).
  static VibeQualityPreset resolve({
    String? savedPreset,
    String? imageQuality,
    String? codecPreference,
    String? i444,
  }) {
    final parsed = tryParse(savedPreset);
    if (parsed != null) return parsed;

    final iq = (imageQuality ?? '').trim().toLowerCase();
    final codec = (codecPreference ?? '').trim().toLowerCase();
    final i444Enabled = (i444 ?? '').trim().toUpperCase() == 'Y';

    if (iq == kRemoteImageQualityLow) {
      return VibeQualityPreset.lowBandwidth;
    }
    if (i444Enabled) {
      return VibeQualityPreset.codeClarity;
    }
    if (iq == kRemoteImageQualityBest && codec == 'vp9') {
      return VibeQualityPreset.codeClarity;
    }
    return VibeQualityPreset.balanced;
  }
}

/// Capture scaling policy for macOS Retina remote hosts.
enum VibeRetinaCaptureMode {
  auto(key: 'auto'),
  logical1x(key: '1x'),
  nativeRetina(key: 'retina');

  const VibeRetinaCaptureMode({required this.key});

  final String key;

  String localizedShortTitle([VibeStrings? l10n]) {
    final s = l10n ?? VibeL10n.current;
    return switch (this) {
      VibeRetinaCaptureMode.auto => s.qualityRetinaModeAutoShort,
      VibeRetinaCaptureMode.logical1x => s.qualityRetinaMode1xShort,
      VibeRetinaCaptureMode.nativeRetina => s.qualityRetinaModeRetinaShort,
    };
  }

  String localizedHint([VibeStrings? l10n]) {
    final s = l10n ?? VibeL10n.current;
    return switch (this) {
      VibeRetinaCaptureMode.auto => s.qualityRetinaModeAutoHint,
      VibeRetinaCaptureMode.logical1x => s.qualityRetinaMode1xHint,
      VibeRetinaCaptureMode.nativeRetina => s.qualityRetinaModeRetinaHint,
    };
  }

  String get shortTitle => localizedShortTitle();
  String get hint => localizedHint();

  static VibeRetinaCaptureMode? tryParse(String? raw) {
    final normalized = raw?.trim().toLowerCase();
    switch (normalized) {
      case 'auto':
        return VibeRetinaCaptureMode.auto;
      case '1x':
        return VibeRetinaCaptureMode.logical1x;
      case 'retina':
        return VibeRetinaCaptureMode.nativeRetina;
      default:
        return null;
    }
  }

  /// Resolves persisted `vibe-retina-capture-mode`, safely falling back to
  /// [auto] for empty or unknown values.
  static VibeRetinaCaptureMode resolve(String? raw) {
    return tryParse(raw) ?? VibeRetinaCaptureMode.auto;
  }
}

/// Target capture/streaming frame-rate tiers (`30` / `60` / `120` ProMotion).
enum VibeTargetFps {
  fps30(fps: 30),
  fps60(fps: 60),
  fps120(fps: 120);

  const VibeTargetFps({required this.fps});

  final int fps;

  String localizedShortTitle([VibeStrings? l10n]) {
    final s = l10n ?? VibeL10n.current;
    return switch (this) {
      VibeTargetFps.fps30 => s.qualityTargetFps30Short,
      VibeTargetFps.fps60 => s.qualityTargetFps60Short,
      VibeTargetFps.fps120 => s.qualityTargetFps120Short,
    };
  }

  String get shortTitle => localizedShortTitle();

  /// Maps a positive FPS integer to the nearest supported tier.
  static VibeTargetFps fromFps(int fps) {
    if (fps < 45) return VibeTargetFps.fps30;
    if (fps < 90) return VibeTargetFps.fps60;
    return VibeTargetFps.fps120;
  }

  /// Resolves the default target FPS tier for a [VibeQualityPreset].
  static VibeTargetFps fromPreset(VibeQualityPreset preset) =>
      fromFps(preset.customFps);

  /// Parses persisted `custom-fps` (`30` / `60` / `120` or nearby valid values
  /// in `1..240`), returning `null` for empty or invalid values.
  static VibeTargetFps? tryParse(String? raw) {
    final trimmed = raw?.trim() ?? '';
    if (trimmed.isEmpty) return null;
    final parsed = int.tryParse(trimmed);
    if (parsed == null || parsed <= 0 || parsed > 240) return null;
    return fromFps(parsed);
  }

  /// Resolves persisted `custom-fps`, falling back to [fallbackPreset]'s
  /// default FPS tier when empty or invalid.
  static VibeTargetFps resolve({
    String? savedCustomFps,
    VibeQualityPreset fallbackPreset = VibeQualityPreset.balanced,
  }) {
    return tryParse(savedCustomFps) ?? fromPreset(fallbackPreset);
  }
}

/// Returns whether the local client configuration can activate 120 fps
/// ProMotion (VP9 I444 software encoding and disabled native Metal canvas both
/// auto-fall back to 60 fps).
bool isVibePromotion120FpsEligibleClientSide({
  required VibeQualityPreset preset,
  required bool nativeMetalCanvasEnabled,
}) {
  return preset != VibeQualityPreset.codeClarity && nativeMetalCanvasEnabled;
}

/// Returns `true` only when the remote peer is macOS and reports a hardware
/// Retina display via `PeerInfo.platform_additions['has_retina_display']`.
bool isRemoteMacOsRetinaSupported({
  required bool isPeerMacOS,
  required Map<String, dynamic> platformAdditions,
}) {
  return isPeerMacOS &&
      platformAdditions[kPlatformAdditionsHasRetinaDisplay] == true;
}

/// Clamps [mbps] into the supported `1..100` Mbps ceiling range.
int clampVibeBitrateMbps(int mbps) =>
    mbps.clamp(kVibeMinBitrateMbps, kVibeMaxBitrateMbps);

/// Parses an explicit bitrate ceiling (`1..100`), returning `null` for `0` / empty.
int? parseExplicitBitrateMbps(String? raw) {
  final trimmed = raw?.trim() ?? '';
  if (trimmed.isEmpty) return null;
  final parsed = int.tryParse(trimmed);
  if (parsed == null || parsed <= 0) return null;
  return clampVibeBitrateMbps(parsed);
}

/// Resolves the slider bitrate value, falling back to [fallbackPreset]'s default.
int parseVibeBitrateMbps(
  String? raw, {
  VibeQualityPreset fallbackPreset = VibeQualityPreset.balanced,
}) {
  return parseExplicitBitrateMbps(raw) ?? fallbackPreset.defaultBitrateMbps;
}

/// Formats cumulative byte counts for traffic stats (e.g. `0 B`, `512 KB`, `128.4 MB`, `1.24 GB`).
String formatTrafficBytes(int bytes) {
  if (bytes <= 0) return '0 B';
  const double kb = 1024.0;
  const double mb = kb * 1024.0;
  const double gb = mb * 1024.0;
  const double tb = gb * 1024.0;

  if (bytes < kb) {
    return '$bytes B';
  }
  if (bytes < mb) {
    final val = bytes / kb;
    if (val >= 1023.5) {
      return '1.0 MB';
    }
    return '${val.toStringAsFixed(val < 10 ? 1 : 0)} KB';
  }
  if (bytes < gb) {
    final val = bytes / mb;
    if (val >= 1023.95) {
      return '1.00 GB';
    }
    return '${val.toStringAsFixed(1)} MB';
  }
  if (bytes < tb) {
    final val = bytes / gb;
    if (val >= 1023.995) {
      return '1.00 TB';
    }
    return '${val.toStringAsFixed(2)} GB';
  }
  return '${(bytes / tb).toStringAsFixed(2)} TB';
}

/// Computes worst-case full-load hourly traffic bytes for [maxBitrateMbps].
///
/// Formula: `maxBitrateMbps * 1_000_000 / 8 * 3600` (= `maxBitrateMbps * 450_000_000`),
/// matching SI Mbps and cloud traffic billing (e.g. `30 Mbps` = `13.5 GB/h`).
int estimateMaxHourlyBytes(int maxBitrateMbps) {
  if (maxBitrateMbps <= 0) return 0;
  return maxBitrateMbps * 450000000;
}

/// Formats worst-case full-load hourly traffic (e.g. `≤ 13.5 GB/h (max)`).
String formatHourlyTrafficEstimate(int maxBitrateMbps, [VibeStrings? l10n]) {
  final s = l10n ?? VibeL10n.current;
  final bytes = estimateMaxHourlyBytes(maxBitrateMbps);
  if (bytes <= 0) return s.qualityHourlyUnlimited;
  const double siMb = 1000000.0;
  const double siGb = 1000000000.0;
  if (bytes < siGb) {
    return s.qualityHourlyMb((bytes / siMb).round());
  }
  return s.qualityHourlyGb((bytes / siGb).toStringAsFixed(1));
}

final RegExp _legacySpeedPattern = RegExp(
  r'^\s*([0-9]+(?:\.[0-9]+)?)\s*([kKmMgG]?)[bB]/s\s*$',
);

double? _parseLegacySpeedBps(String? fallbackSpeedStr) {
  if (fallbackSpeedStr == null || fallbackSpeedStr.isEmpty) return null;
  final match = _legacySpeedPattern.firstMatch(fallbackSpeedStr);
  if (match == null) return null;
  final value = double.tryParse(match.group(1) ?? '');
  if (value == null || !value.isFinite || value < 0) return null;
  final unit = (match.group(2) ?? '').toLowerCase();
  switch (unit) {
    case 'k':
      return value * 1024.0;
    case 'm':
      return value * 1024.0 * 1024.0;
    case 'g':
      return value * 1024.0 * 1024.0 * 1024.0;
    default:
      return value;
  }
}

/// Formats current receive rate in Mbps, preferring exact [speedBps] and falling
/// back to legacy RustDesk speed strings such as `"512.00kB/s"`.
String formatSpeedMbps(int? speedBps, [String? fallbackSpeedStr]) {
  double? bps;
  if (speedBps != null) {
    if (speedBps < 0) {
      bps = 0.0;
    } else {
      bps = speedBps.toDouble();
    }
  } else {
    bps = _parseLegacySpeedBps(fallbackSpeedStr);
  }
  if (bps == null) return '-';
  if (bps <= 0) return '0.0 Mbps';

  final mbps = bps * 8.0 / 1000000.0;
  if (mbps < 0.01) {
    return '<0.01 Mbps';
  }
  if (mbps < 0.1) {
    return '${mbps.toStringAsFixed(2)} Mbps';
  }
  return '${mbps.toStringAsFixed(1)} Mbps';
}

/// Resolves concise HUD transport label (`P2P · Tailscale` / `Tailscale · PeerRelay`
/// / `Tailscale · DERP` / `WSS` / `P2P · <channel>` / `P2P` / `Relay` / `-`).
///
/// Tailscale stream types are classified BEFORE `direct` because Rust may emit
/// `direct = true` for all three Tailscale variants — `TS/DERP` must never be
/// disguised as green P2P.
String resolveTransportLabel({
  required bool? direct,
  required String streamType,
  VibeStrings? l10n,
}) {
  final normalized = streamType.trim().toLowerCase();
  if (normalized == 'p2p/ts') {
    return 'P2P · Tailscale';
  }
  if (normalized == 'p2p/ts-relay') {
    return (l10n ?? VibeL10n.current).hudTailscalePeerRelay;
  }
  if (normalized == 'ts/derp') {
    return 'Tailscale · DERP';
  }
  if (normalized.contains('ws') || normalized.contains('websocket')) {
    return 'WSS';
  }
  if (direct == false) return 'Relay';
  if (direct == true) {
    if (normalized == 'p2p/lan' || normalized == 'lan') {
      return 'P2P · LAN';
    }
    if (normalized == 'p2p/ipv6' ||
        normalized == 'ipv6' ||
        normalized == 'webrtc/ipv6') {
      return 'P2P · IPv6';
    }
    if (normalized == 'p2p/upnp' || normalized == 'upnp') {
      return 'P2P · UPnP';
    }
    if (normalized == 'p2p/webrtc' || normalized == 'webrtc') {
      return 'P2P · WebRTC';
    }
    if (normalized == 'p2p/udp' || normalized == 'udp') {
      return 'P2P · UDP';
    }
    return 'P2P';
  }
  return '-';
}

/// Returns `true` when [label] represents a direct P2P transport badge
/// (`P2P` or `P2P · <channel>`), excluding `Tailscale · DERP` and
/// `Tailscale · PeerRelay`.
bool isP2pTransportLabel(String label) =>
    label == 'P2P' || label.startsWith('P2P · ');

/// Single source of truth for classifying whether an active connection route is
/// direct (`true`), relayed (`false`), or not yet known (`null`).
///
/// When [transportLabel] is known (non-empty and not `'-'`), classification
/// strictly follows [isP2pTransportLabel] so Tailscale DERP (`Tailscale · DERP`)
/// and Tailscale Peer Relay (`Tailscale · PeerRelay`) are never disguised as
/// direct even when Rust reports `direct == true`. Falls back to
/// [currentlyDirect] only when [transportLabel] is unavailable (`''` or `'-'`).
bool? resolveIsDirectRoute({
  required String transportLabel,
  bool? currentlyDirect,
}) {
  final trimmed = transportLabel.trim();
  if (trimmed.isNotEmpty && trimmed != '-') {
    return isP2pTransportLabel(trimmed);
  }
  return currentlyDirect;
}

/// Returns `true` when [label] represents a Tailscale Direct (`P2P/TS`) badge.
bool isTailscaleDirectLabel(String label) => label == 'P2P · Tailscale';

/// Returns `true` when [label] represents a Tailscale Peer Relay (`P2P/TS-Relay`)
/// badge in either Chinese or English.
bool isTailscalePeerRelayLabel(String label, [VibeStrings? l10n]) {
  if (l10n != null) {
    return label == l10n.hudTailscalePeerRelay;
  }
  return label == VibeL10n.zhCn.hudTailscalePeerRelay ||
      label == VibeL10n.en.hudTailscalePeerRelay;
}

/// Returns `true` when [label] represents a Tailscale DERP (`TS/DERP`) badge.
bool isTailscaleDerpLabel(String label) => label == 'Tailscale · DERP';

/// Resolves the HUD transport label, displaying the localized Stage 2
/// upgrading indicator when [isP2pUpgrading] is active on a `Relay` or `WSS`
/// session, or the localized backup relay badge when [activeRelayMode] is
/// `'backup'`.
String resolveHudTransportLabel({
  required bool? direct,
  required String streamType,
  bool isP2pUpgrading = false,
  String activeRelayMode = '',
  VibeStrings? l10n,
}) {
  final base = resolveTransportLabel(
    direct: direct,
    streamType: streamType,
    l10n: l10n,
  );
  if (isP2pUpgrading && (base == 'Relay' || base == 'WSS')) {
    return (l10n ?? VibeL10n.current).hudRelayUpgrading;
  }
  if ((base == 'Relay' || base == 'WSS') &&
      activeRelayMode.trim().toLowerCase() == 'backup') {
    return (l10n ?? VibeL10n.current).hudRelayBackup;
  }
  return base;
}

/// Returns `true` when [label] represents the Stage 2 P2P upgrading state.
bool isRelayUpgradingLabel(String label, [VibeStrings? l10n]) {
  if (l10n != null) {
    return label == l10n.hudRelayUpgrading;
  }
  return label == VibeL10n.zhCn.hudRelayUpgrading ||
      label == VibeL10n.en.hudRelayUpgrading;
}

/// Visual severity level for HUD network metrics.
enum VibeMetricSeverity { normal, warn, critical }

VibeMetricSeverity classifyRttSeverity(int? rttMs) {
  if (rttMs == null || rttMs < 80) return VibeMetricSeverity.normal;
  if (rttMs < 150) return VibeMetricSeverity.warn;
  return VibeMetricSeverity.critical;
}

VibeMetricSeverity classifyFrameDelaySeverity(int? frameMs) {
  if (frameMs == null || frameMs < 16) return VibeMetricSeverity.normal;
  if (frameMs <= 32) return VibeMetricSeverity.warn;
  return VibeMetricSeverity.critical;
}

VibeMetricSeverity classifyPacketLossSeverity(double? lossPct) {
  if (lossPct == null || lossPct < 0.5) return VibeMetricSeverity.normal;
  if (lossPct < 2.0) return VibeMetricSeverity.warn;
  return VibeMetricSeverity.critical;
}

/// Injectable session option/QoS bridge so preset and bitrate helpers can be
/// unit-tested without native FFI bindings.
abstract class VibeQualitySessionBridge {
  Future<String> getPeerOption(String name);
  Future<void> setPeerOption(String name, String value);
  Future<String?> getImageQuality();
  Future<void> setImageQuality(String value);
  Future<void> setCustomFps(int fps);
  Future<void> changePreferCodec();
  Future<void> toggleShowQualityMonitor();
  bool getShowQualityMonitorSync();
}

/// Default production bridge backed by existing `bind.session*` FFI calls.
class BindVibeQualitySessionBridge implements VibeQualitySessionBridge {
  const BindVibeQualitySessionBridge(this.sessionId);

  final SessionID sessionId;

  @override
  Future<String> getPeerOption(String name) =>
      bind.sessionGetPeerOption(sessionId: sessionId, name: name);

  @override
  Future<void> setPeerOption(String name, String value) =>
      bind.sessionPeerOption(sessionId: sessionId, name: name, value: value);

  @override
  Future<String?> getImageQuality() =>
      bind.sessionGetImageQuality(sessionId: sessionId);

  @override
  Future<void> setImageQuality(String value) =>
      bind.sessionSetImageQuality(sessionId: sessionId, value: value);

  @override
  Future<void> setCustomFps(int fps) =>
      bind.sessionSetCustomFps(sessionId: sessionId, fps: fps);

  @override
  Future<void> changePreferCodec() =>
      bind.sessionChangePreferCodec(sessionId: sessionId);

  @override
  Future<void> toggleShowQualityMonitor() => bind.sessionToggleOption(
      sessionId: sessionId, value: 'show-quality-monitor');

  @override
  bool getShowQualityMonitorSync() => bind.sessionGetToggleOptionSync(
      sessionId: sessionId, arg: 'show-quality-monitor');
}

class VibeQualitySettings {
  const VibeQualitySettings({
    required this.preset,
    required this.maxBitrateMbps,
    this.retinaCaptureMode = VibeRetinaCaptureMode.auto,
    this.targetFps = VibeTargetFps.fps60,
  });

  final VibeQualityPreset preset;
  final int maxBitrateMbps;
  final VibeRetinaCaptureMode retinaCaptureMode;
  final VibeTargetFps targetFps;
}

/// Loads persisted preset, bitrate ceiling, Retina capture scaling mode, and
/// target frame rate for the active session.
Future<VibeQualitySettings> loadVibeQualitySettings({
  required VibeQualitySessionBridge bridge,
}) async {
  final savedPreset = await bridge.getPeerOption(kOptionVibeQualityPreset);
  final imageQuality = await bridge.getImageQuality();
  final codecPreference = await bridge.getPeerOption(kOptionCodecPreference);
  final i444 = await bridge.getPeerOption(kOptionI444);
  final rawBitrate = await bridge.getPeerOption(kOptionMaxBitrateMbps);
  final rawRetinaMode =
      await bridge.getPeerOption(kOptionVibeRetinaCaptureMode);
  final rawCustomFps = await bridge.getPeerOption(kOptionCustomFps);

  final preset = VibeQualityPreset.resolve(
    savedPreset: savedPreset,
    imageQuality: imageQuality,
    codecPreference: codecPreference,
    i444: i444,
  );
  final maxBitrateMbps = parseVibeBitrateMbps(
    rawBitrate,
    fallbackPreset: preset,
  );
  final retinaCaptureMode = VibeRetinaCaptureMode.resolve(rawRetinaMode);
  final targetFps = VibeTargetFps.resolve(
    savedCustomFps: rawCustomFps,
    fallbackPreset: preset,
  );
  return VibeQualitySettings(
    preset: preset,
    maxBitrateMbps: maxBitrateMbps,
    retinaCaptureMode: retinaCaptureMode,
    targetFps: targetFps,
  );
}

/// Atomically applies a [VibeQualityPreset] and its target bitrate ceiling to
/// the active session via existing FFI options (zero new FRB signatures).
Future<int> applyVibeQualityPreset({
  required VibeQualitySessionBridge bridge,
  required VibeQualityPreset preset,
  int? maxBitrateMbps,
}) async {
  final targetBitrate =
      clampVibeBitrateMbps(maxBitrateMbps ?? preset.defaultBitrateMbps);
  await bridge.setPeerOption(kOptionVibeQualityPreset, preset.key);
  await bridge.setPeerOption(kOptionCodecPreference, preset.codecPreference);
  // Use '' rather than 'N' when disabling i444: scrap checks `== Some("Y")`
  // while client.rs `get_toggle_option("i444")` checks `!is_empty()`, so ''
  // keeps encoder negotiation and legacy toolbar checkbox state aligned.
  await bridge.setPeerOption(kOptionI444, preset.i444 ? 'Y' : '');
  await bridge.changePreferCodec();
  await bridge.setImageQuality(preset.imageQuality);
  await bridge.setCustomFps(preset.customFps);
  await bridge.setPeerOption(kOptionMaxBitrateMbps, '$targetBitrate');
  return targetBitrate;
}

/// Clamps [maxBitrateMbps] to `1..100` and pushes it to the peer QoS engine.
Future<int> applyVibeMaxBitrateMbps({
  required VibeQualitySessionBridge bridge,
  required int maxBitrateMbps,
}) async {
  final clamped = clampVibeBitrateMbps(maxBitrateMbps);
  await bridge.setPeerOption(kOptionMaxBitrateMbps, '$clamped');
  return clamped;
}

/// Persists the macOS Retina capture scaling mode for the active session via
/// existing peer-option FFI (zero new FRB signatures).
Future<VibeRetinaCaptureMode> applyVibeRetinaCaptureMode({
  required VibeQualitySessionBridge bridge,
  required VibeRetinaCaptureMode mode,
}) async {
  await bridge.setPeerOption(kOptionVibeRetinaCaptureMode, mode.key);
  return mode;
}

/// Applies [targetFps] via existing `custom-fps` FFI and, when enabling
/// 120 fps ProMotion while [currentMaxBitrateMbps] is below the host-side
/// 20 Mbps gate, automatically raises the bitrate ceiling to
/// [kVibePromotionMinBitrateMbps] (25 Mbps) so GCC has headroom above 20 Mbps.
///
/// Returns the updated bitrate ceiling (`25`) when auto-raised, or `null` when
/// the bitrate ceiling was left unchanged.
Future<int?> applyVibeTargetFps({
  required VibeQualitySessionBridge bridge,
  required VibeTargetFps targetFps,
  int? currentMaxBitrateMbps,
}) async {
  await bridge.setCustomFps(targetFps.fps);
  if (targetFps == VibeTargetFps.fps120 &&
      currentMaxBitrateMbps != null &&
      currentMaxBitrateMbps < kVibePromotionGateBitrateMbps) {
    return applyVibeMaxBitrateMbps(
      bridge: bridge,
      maxBitrateMbps: kVibePromotionMinBitrateMbps,
    );
  }
  return null;
}
