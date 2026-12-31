import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_hbb/common.dart';
import 'package:flutter_hbb/common/vibe_l10n/vibe_l10n.dart';
import 'package:flutter_hbb/common/vibe_quality.dart';
import 'package:flutter_hbb/consts.dart';
import 'package:flutter_hbb/models/model.dart';
import 'package:flutter_hbb/models/platform_model.dart';

/// Single P2P punch attempt entry reported by Rust Core `vibe-p2p-diag:<peerId>`.
@immutable
class VibePunchAttempt {
  const VibePunchAttempt({
    required this.stage,
    required this.layer,
    required this.status,
    required this.durationMs,
    required this.reasonCode,
    required this.tsMs,
  });

  final String stage;
  final String layer;
  final String status;
  final int durationMs;
  final String reasonCode;
  final int tsMs;

  factory VibePunchAttempt.fromJson(Map<String, dynamic> json) {
    return VibePunchAttempt(
      stage: _readString(json['stage']),
      layer: _readString(json['layer']),
      status: _readString(json['status']),
      durationMs: _readInt(json['duration_ms']) ?? 0,
      reasonCode: _readString(json['reason_code']),
      tsMs: _readInt(json['ts_ms']) ?? 0,
    );
  }
}

/// Immutable snapshot of Rust Core's P2P diagnostics for a remote peer session.
@immutable
class VibeP2pDiagnosticsSnapshot {
  const VibeP2pDiagnosticsSnapshot({
    this.peerIdMasked = '',
    this.localNat = 'unknown',
    this.localStride,
    this.localIpv6Ready = false,
    this.localNat64Active = false,
    this.localIpv6UdpReachable = false,
    this.localIpv6NptDetected = false,
    this.localUpnpReady = false,
    this.localLanCount = 0,
    this.localEgressMasked = const [],
    this.localEgressIface,
    this.localPhysicalIfaces = const [],
    this.remoteNat = 'unknown',
    this.remoteStride,
    this.remoteIpv6Ready = false,
    this.remoteIpv6UdpReachable,
    this.remoteUpnpReady = false,
    this.remoteCapabilities = const [],
    this.stage = 'idle',
    this.activeTransport = '',
    this.activeRelayMode = 'none',
    this.physicallyUnreachable = false,
    this.unreachableReason,
    this.tempForceRelay = false,
    this.policyRelay = false,
    this.backupRelayConfigured = false,
    this.autoRelayOnQos = false,
    this.qosDegraded = false,
    this.qosDegradedReason,
    this.qosWindowRttP95Ms,
    this.qosWindowLossPct,
    this.qosWindowBitrateKbps,
    this.qosPathScore,
    this.qosSwitchCooldownMs = 0,
    this.backupRelayProbeStatus = 'unconfigured',
    this.backupRelayRttMs,
    this.backupRelayScore,
    this.backupRelayProbedAtMs,
    this.fecEnabled = false,
    this.fecMode = 'off',
    this.rawLossPct,
    this.effectiveLossPct,
    this.fecRecoveredPackets = 0,
    this.fastInputActive = false,
    this.manualRetryCooldownMs = 0,
    this.attempts = const [],
    this.updatedAtMs = 0,
    this.tailscaleDetected = false,
    this.tailscalePeerPath,
    this.tailscaleDerpRegion,
    this.tailscaleZeroServer = false,
    this.tailscalePolicy = '',
  });

  static const VibeP2pDiagnosticsSnapshot empty = VibeP2pDiagnosticsSnapshot();

  final String peerIdMasked;
  final String localNat;
  final int? localStride;
  final bool localIpv6Ready;
  final bool localNat64Active;
  final bool localIpv6UdpReachable;
  final bool localIpv6NptDetected;
  final bool localUpnpReady;
  final int localLanCount;
  final List<String> localEgressMasked;
  final String? localEgressIface;
  final List<String> localPhysicalIfaces;
  final String remoteNat;
  final int? remoteStride;
  final bool remoteIpv6Ready;
  final bool? remoteIpv6UdpReachable;
  final bool remoteUpnpReady;
  final List<String> remoteCapabilities;
  final String stage;
  final String activeTransport;
  final String activeRelayMode;
  final bool physicallyUnreachable;
  final String? unreachableReason;
  final bool tempForceRelay;
  final bool policyRelay;
  final bool backupRelayConfigured;
  final bool autoRelayOnQos;
  final bool qosDegraded;
  final String? qosDegradedReason;
  final int? qosWindowRttP95Ms;
  final double? qosWindowLossPct;
  final int? qosWindowBitrateKbps;
  final double? qosPathScore;
  final int qosSwitchCooldownMs;
  final String backupRelayProbeStatus;
  final int? backupRelayRttMs;
  final double? backupRelayScore;
  final int? backupRelayProbedAtMs;
  final bool fecEnabled;
  final String fecMode;
  final double? rawLossPct;
  final double? effectiveLossPct;
  final int fecRecoveredPackets;
  final bool fastInputActive;
  final int manualRetryCooldownMs;
  final List<VibePunchAttempt> attempts;
  final int updatedAtMs;
  final bool tailscaleDetected;
  final String? tailscalePeerPath;
  final String? tailscaleDerpRegion;
  final bool tailscaleZeroServer;
  final String tailscalePolicy;

  /// True when the diagnostics drawer should render the dedicated Tailscale &
  /// Zero-Server section (hidden for users without Tailscale or when disabled).
  bool get showTailscaleSection {
    final normalizedPolicy = tailscalePolicy.trim().toLowerCase();
    final hasPeerPath = (tailscalePeerPath ?? '').trim().isNotEmpty;
    return tailscaleDetected ||
        tailscaleZeroServer ||
        hasPeerPath ||
        normalizedPolicy == 'strict_tailscale';
  }

  bool get isEmpty =>
      peerIdMasked.isEmpty &&
      localNat == 'unknown' &&
      !localIpv6Ready &&
      !localNat64Active &&
      !localIpv6UdpReachable &&
      !localIpv6NptDetected &&
      remoteNat == 'unknown' &&
      !remoteIpv6Ready &&
      remoteIpv6UdpReachable == null &&
      activeTransport.isEmpty &&
      !fecEnabled &&
      !fastInputActive &&
      !tailscaleDetected &&
      !tailscaleZeroServer &&
      attempts.isEmpty &&
      updatedAtMs == 0;

  factory VibeP2pDiagnosticsSnapshot.fromJson(Map<String, dynamic> json) {
    final rawAttempts = json['attempts'];
    final parsedAttempts = <VibePunchAttempt>[];
    if (rawAttempts is List) {
      for (final item in rawAttempts) {
        if (item is Map<String, dynamic>) {
          parsedAttempts.add(VibePunchAttempt.fromJson(item));
        } else if (item is Map) {
          parsedAttempts.add(
            VibePunchAttempt.fromJson(
              item.map((k, v) => MapEntry(k.toString(), v)),
            ),
          );
        }
      }
    }

    return VibeP2pDiagnosticsSnapshot(
      peerIdMasked: _readString(json['peer_id_masked']),
      localNat: _readString(json['local_nat'], fallback: 'unknown'),
      localStride: _readInt(json['local_stride']),
      localIpv6Ready: _readBool(json['local_ipv6_ready']),
      localNat64Active: _readBool(json['local_nat64_active']),
      localIpv6UdpReachable: _readBool(json['local_ipv6_udp_reachable']),
      localIpv6NptDetected: _readBool(json['local_ipv6_npt_detected']),
      localUpnpReady: _readBool(json['local_upnp_ready']),
      localLanCount: _readInt(json['local_lan_count']) ?? 0,
      localEgressMasked: _readStringList(json['local_egress_masked']),
      localEgressIface: _readNullableString(json['local_egress_iface']),
      localPhysicalIfaces: _readStringList(json['local_physical_ifaces']),
      remoteNat: _readString(json['remote_nat'], fallback: 'unknown'),
      remoteStride: _readInt(json['remote_stride']),
      remoteIpv6Ready: _readBool(json['remote_ipv6_ready']),
      remoteIpv6UdpReachable:
          _readNullableBool(json['remote_ipv6_udp_reachable']),
      remoteUpnpReady: _readBool(json['remote_upnp_ready']),
      remoteCapabilities: _readStringList(json['remote_capabilities']),
      stage: _readString(json['stage'], fallback: 'idle'),
      activeTransport: _readString(json['active_transport']),
      activeRelayMode: _readString(json['active_relay_mode'], fallback: 'none'),
      physicallyUnreachable: _readBool(json['physically_unreachable']),
      unreachableReason: _readNullableString(json['unreachable_reason']),
      tempForceRelay: _readBool(json['temp_force_relay']),
      policyRelay: _readBool(json['policy_relay']),
      backupRelayConfigured: _readBool(json['backup_relay_configured']),
      autoRelayOnQos: _readBool(json['auto_relay_on_qos']),
      qosDegraded: _readBool(json['qos_degraded']),
      qosDegradedReason: _readNullableString(json['qos_degraded_reason']),
      qosWindowRttP95Ms: _readInt(json['qos_window_rtt_p95_ms']),
      qosWindowLossPct: _readDouble(json['qos_window_loss_pct']),
      qosWindowBitrateKbps: _readInt(json['qos_window_bitrate_kbps']),
      qosPathScore: _readDouble(json['qos_path_score']),
      qosSwitchCooldownMs: _readNonNegativeInt(json['qos_switch_cooldown_ms']),
      backupRelayProbeStatus: _readString(
        json['backup_relay_probe_status'],
        fallback: 'unconfigured',
      ),
      backupRelayRttMs: _readInt(json['backup_relay_rtt_ms']),
      backupRelayScore: _readDouble(json['backup_relay_score']),
      backupRelayProbedAtMs: _readInt(json['backup_relay_probed_at_ms']),
      fecEnabled: _readBool(json['fec_enabled']),
      fecMode: _readString(json['fec_mode'], fallback: 'off'),
      rawLossPct: _readDouble(json['raw_loss_pct']),
      effectiveLossPct: _readDouble(json['effective_loss_pct']),
      fecRecoveredPackets: _readNonNegativeInt(json['fec_recovered_packets']),
      fastInputActive: _readBool(json['fast_input_active']),
      manualRetryCooldownMs: _readInt(json['manual_retry_cooldown_ms']) ?? 0,
      attempts: List.unmodifiable(parsedAttempts),
      updatedAtMs: _readInt(json['updated_at_ms']) ?? 0,
      tailscaleDetected: _readBool(json['tailscale_detected']),
      tailscalePeerPath: _readNullableString(json['tailscale_peer_path']),
      tailscaleDerpRegion: _readNullableString(json['tailscale_derp_region']),
      tailscaleZeroServer: _readBool(json['tailscale_zero_server']),
      tailscalePolicy: _readString(json['tailscale_policy']),
    );
  }

  /// Safely parses a JSON string into a [VibeP2pDiagnosticsSnapshot], returning
  /// `null` on empty or malformed payloads without throwing.
  static VibeP2pDiagnosticsSnapshot? tryParseJson(String? raw) {
    final trimmed = raw?.trim() ?? '';
    if (trimmed.isEmpty) return null;
    try {
      final decoded = jsonDecode(trimmed);
      if (decoded is Map<String, dynamic>) {
        return VibeP2pDiagnosticsSnapshot.fromJson(decoded);
      }
      if (decoded is Map) {
        return VibeP2pDiagnosticsSnapshot.fromJson(
          decoded.map((k, v) => MapEntry(k.toString(), v)),
        );
      }
      return null;
    } catch (_) {
      return null;
    }
  }

  static VibeP2pDiagnosticsSnapshot fromJsonOrEmpty(String? raw) =>
      tryParseJson(raw) ?? empty;

  VibeP2pDiagnosticsSnapshot copyWith({
    String? peerIdMasked,
    String? localNat,
    int? localStride,
    bool? localIpv6Ready,
    bool? localNat64Active,
    bool? localIpv6UdpReachable,
    bool? localIpv6NptDetected,
    bool? localUpnpReady,
    int? localLanCount,
    List<String>? localEgressMasked,
    String? localEgressIface,
    List<String>? localPhysicalIfaces,
    String? remoteNat,
    int? remoteStride,
    bool? remoteIpv6Ready,
    bool? remoteIpv6UdpReachable,
    bool? remoteUpnpReady,
    List<String>? remoteCapabilities,
    String? stage,
    String? activeTransport,
    String? activeRelayMode,
    bool? physicallyUnreachable,
    String? unreachableReason,
    bool? tempForceRelay,
    bool? policyRelay,
    bool? backupRelayConfigured,
    bool? autoRelayOnQos,
    bool? qosDegraded,
    String? qosDegradedReason,
    int? qosWindowRttP95Ms,
    double? qosWindowLossPct,
    int? qosWindowBitrateKbps,
    double? qosPathScore,
    int? qosSwitchCooldownMs,
    String? backupRelayProbeStatus,
    int? backupRelayRttMs,
    double? backupRelayScore,
    int? backupRelayProbedAtMs,
    bool? fecEnabled,
    String? fecMode,
    double? rawLossPct,
    double? effectiveLossPct,
    int? fecRecoveredPackets,
    bool? fastInputActive,
    int? manualRetryCooldownMs,
    List<VibePunchAttempt>? attempts,
    int? updatedAtMs,
    bool? tailscaleDetected,
    String? tailscalePeerPath,
    String? tailscaleDerpRegion,
    bool? tailscaleZeroServer,
    String? tailscalePolicy,
  }) {
    return VibeP2pDiagnosticsSnapshot(
      peerIdMasked: peerIdMasked ?? this.peerIdMasked,
      localNat: localNat ?? this.localNat,
      localStride: localStride ?? this.localStride,
      localIpv6Ready: localIpv6Ready ?? this.localIpv6Ready,
      localNat64Active: localNat64Active ?? this.localNat64Active,
      localIpv6UdpReachable:
          localIpv6UdpReachable ?? this.localIpv6UdpReachable,
      localIpv6NptDetected: localIpv6NptDetected ?? this.localIpv6NptDetected,
      localUpnpReady: localUpnpReady ?? this.localUpnpReady,
      localLanCount: localLanCount ?? this.localLanCount,
      localEgressMasked: localEgressMasked ?? this.localEgressMasked,
      localEgressIface: localEgressIface ?? this.localEgressIface,
      localPhysicalIfaces: localPhysicalIfaces ?? this.localPhysicalIfaces,
      remoteNat: remoteNat ?? this.remoteNat,
      remoteStride: remoteStride ?? this.remoteStride,
      remoteIpv6Ready: remoteIpv6Ready ?? this.remoteIpv6Ready,
      remoteIpv6UdpReachable:
          remoteIpv6UdpReachable ?? this.remoteIpv6UdpReachable,
      remoteUpnpReady: remoteUpnpReady ?? this.remoteUpnpReady,
      remoteCapabilities: remoteCapabilities ?? this.remoteCapabilities,
      stage: stage ?? this.stage,
      activeTransport: activeTransport ?? this.activeTransport,
      activeRelayMode: activeRelayMode ?? this.activeRelayMode,
      physicallyUnreachable:
          physicallyUnreachable ?? this.physicallyUnreachable,
      unreachableReason: unreachableReason ?? this.unreachableReason,
      tempForceRelay: tempForceRelay ?? this.tempForceRelay,
      policyRelay: policyRelay ?? this.policyRelay,
      backupRelayConfigured:
          backupRelayConfigured ?? this.backupRelayConfigured,
      autoRelayOnQos: autoRelayOnQos ?? this.autoRelayOnQos,
      qosDegraded: qosDegraded ?? this.qosDegraded,
      qosDegradedReason: qosDegradedReason ?? this.qosDegradedReason,
      qosWindowRttP95Ms: qosWindowRttP95Ms ?? this.qosWindowRttP95Ms,
      qosWindowLossPct: qosWindowLossPct ?? this.qosWindowLossPct,
      qosWindowBitrateKbps: qosWindowBitrateKbps ?? this.qosWindowBitrateKbps,
      qosPathScore: qosPathScore ?? this.qosPathScore,
      qosSwitchCooldownMs: qosSwitchCooldownMs ?? this.qosSwitchCooldownMs,
      backupRelayProbeStatus:
          backupRelayProbeStatus ?? this.backupRelayProbeStatus,
      backupRelayRttMs: backupRelayRttMs ?? this.backupRelayRttMs,
      backupRelayScore: backupRelayScore ?? this.backupRelayScore,
      backupRelayProbedAtMs:
          backupRelayProbedAtMs ?? this.backupRelayProbedAtMs,
      fecEnabled: fecEnabled ?? this.fecEnabled,
      fecMode: fecMode ?? this.fecMode,
      rawLossPct: rawLossPct ?? this.rawLossPct,
      effectiveLossPct: effectiveLossPct ?? this.effectiveLossPct,
      fecRecoveredPackets: fecRecoveredPackets ?? this.fecRecoveredPackets,
      fastInputActive: fastInputActive ?? this.fastInputActive,
      manualRetryCooldownMs:
          manualRetryCooldownMs ?? this.manualRetryCooldownMs,
      attempts: attempts ?? this.attempts,
      updatedAtMs: updatedAtMs ?? this.updatedAtMs,
      tailscaleDetected: tailscaleDetected ?? this.tailscaleDetected,
      tailscalePeerPath: tailscalePeerPath ?? this.tailscalePeerPath,
      tailscaleDerpRegion: tailscaleDerpRegion ?? this.tailscaleDerpRegion,
      tailscaleZeroServer: tailscaleZeroServer ?? this.tailscaleZeroServer,
      tailscalePolicy: tailscalePolicy ?? this.tailscalePolicy,
    );
  }
}

/// Injectable FFI bridge for P2P diagnostics & temporary relay actions so tests
/// never require native Rust libraries.
abstract class VibeP2pDiagnosticsBridge {
  Future<String> fetchSnapshotJson(String peerId);
  Future<void> triggerManualRetry(String peerId);
  Future<void> triggerBackupRelayProbe({bool force = false});
  Future<void> setTempForceRelay(String peerId, bool enabled);
  Future<void> reconnectSession(SessionID sessionId, {bool forceRelay = false});
  bool isAutoRelayOnQosEnabled();
  Future<bool> hasBackupRelayConfigured();
}

/// Production bridge reusing existing `bind.*` FFI functions (zero new FRB).
class BindVibeP2pDiagnosticsBridge implements VibeP2pDiagnosticsBridge {
  const BindVibeP2pDiagnosticsBridge();

  @override
  Future<String> fetchSnapshotJson(String peerId) =>
      bind.mainGetCommon(key: 'vibe-p2p-diag:$peerId');

  @override
  Future<void> triggerManualRetry(String peerId) =>
      bind.mainSetCommon(key: 'vibe-p2p-retry', value: peerId);

  @override
  Future<void> triggerBackupRelayProbe({bool force = false}) =>
      bind.mainSetCommon(
        key: 'vibe-p2p-probe-backup-relay',
        value: force ? 'force' : '',
      );

  @override
  Future<void> setTempForceRelay(String peerId, bool enabled) =>
      bind.mainSetCommon(
        key: 'vibe-p2p-temp-force-relay',
        value: '$peerId:${enabled ? 1 : 0}',
      );

  @override
  Future<void> reconnectSession(
    SessionID sessionId, {
    bool forceRelay = false,
  }) =>
      bind.sessionReconnect(sessionId: sessionId, forceRelay: forceRelay);

  @override
  bool isAutoRelayOnQosEnabled() {
    try {
      return bind
              .mainGetLocalOption(key: kOptionVibeAutoRelayOnQos)
              .trim()
              .toUpperCase() ==
          'Y';
    } catch (_) {
      return false;
    }
  }

  @override
  Future<bool> hasBackupRelayConfigured() async {
    try {
      return (await bind.mainGetOption(key: kOptionVibeBackupRelayServer))
          .trim()
          .isNotEmpty;
    } catch (_) {
      return false;
    }
  }
}

/// Computes the unified quality-aware routing path score matching Rust Core
/// `qos.rs`: `Score = rtt_ms + 18.0 * effective_loss_pct` (lower is better).
///
/// Clamps negative RTT to `0` and non-finite/out-of-range loss to `0.0..100.0`.
double computeVibePathScore(int rttMs, double effectiveLossPct) {
  final clampedRtt = rttMs < 0 ? 0 : rttMs;
  final double clampedLoss;
  if (!effectiveLossPct.isFinite || effectiveLossPct < 0.0) {
    clampedLoss = 0.0;
  } else if (effectiveLossPct > 100.0) {
    clampedLoss = 100.0;
  } else {
    clampedLoss = effectiveLossPct;
  }
  return clampedRtt + 18.0 * clampedLoss;
}

/// Applies the temporary force-relay toggle according to the locked Phase P3 / S4
/// cross-layer contract:
/// - Always writes `vibe-p2p-temp-force-relay` (`<peerId>:<0|1>`).
/// - If enabling while currently on P2P (`currentlyDirect == true`), or when
///   `forceReconnect == true` (e.g. explicitly switching from Default Relay onto
///   a configured Backup Relay), reconnects with `forceRelay: false` so the
///   session switches cleanly without permanently writing `force-always-relay`
///   to disk.
/// - Otherwise, when toggling while already on Relay (`forceReconnect == false`),
///   does NOT reconnect (Rust silently pauses or wakes the Stage 2 upgrader).
Future<bool> applyVibeTempForceRelayToggle({
  required VibeP2pDiagnosticsBridge bridge,
  required String peerId,
  required SessionID sessionId,
  required bool enabled,
  required bool? currentlyDirect,
  bool forceReconnect = false,
}) async {
  await bridge.setTempForceRelay(peerId, enabled);
  if (enabled && (currentlyDirect == true || forceReconnect)) {
    await bridge.reconnectSession(sessionId, forceRelay: false);
    return true;
  }
  return false;
}

// ---------------------------------------------------------------------------
// Backup Relay Address Validator
// ---------------------------------------------------------------------------

enum VibeBackupRelayValidationError {
  hasScheme,
  hasWhitespace,
  invalidChars,
  tooLong,
  invalidPort,
  invalidHost,
}

final RegExp _whitespacePattern = RegExp(r'\s');
final RegExp _forbiddenRelayCharsPattern = RegExp(r'[/?#@]');
final RegExp _digitsOnlyPattern = RegExp(r'^[0-9]+$');
final RegExp _dottedNumericPattern = RegExp(r'^[0-9.]+$');
final RegExp _hostnameLabelPattern =
    RegExp(r'^[A-Za-z0-9](?:[A-Za-z0-9-]{0,61}[A-Za-z0-9])?$');
final RegExp _hexGroupPattern = RegExp(r'^[0-9A-Fa-f]{1,4}$');

/// Validates an optional high-bandwidth backup relay server address.
///
/// Accepts empty string (meaning clear / use default relay) or a valid `host`,
/// `host:port`, `ipv4[:port]`, `[ipv6]`, or `[ipv6]:port` (port `1..65535`,
/// length `<= 253`, no scheme, spaces, or `/ ? # @`).
VibeBackupRelayValidationError? validateVibeBackupRelayAddress(String raw) {
  final trimmed = raw.trim();
  if (trimmed.isEmpty) return null;
  if (trimmed.contains('://')) {
    return VibeBackupRelayValidationError.hasScheme;
  }
  if (_whitespacePattern.hasMatch(trimmed)) {
    return VibeBackupRelayValidationError.hasWhitespace;
  }
  if (_forbiddenRelayCharsPattern.hasMatch(trimmed)) {
    return VibeBackupRelayValidationError.invalidChars;
  }
  if (trimmed.length > 253) {
    return VibeBackupRelayValidationError.tooLong;
  }

  if (trimmed.startsWith('[')) {
    final closeIdx = trimmed.indexOf(']');
    if (closeIdx <= 1) {
      return VibeBackupRelayValidationError.invalidHost;
    }
    final ipv6Host = trimmed.substring(1, closeIdx);
    if (!_isValidIpv6(ipv6Host)) {
      return VibeBackupRelayValidationError.invalidHost;
    }
    final rest = trimmed.substring(closeIdx + 1);
    if (rest.isEmpty) return null;
    if (!rest.startsWith(':')) {
      return VibeBackupRelayValidationError.invalidHost;
    }
    return _isValidPort(rest.substring(1))
        ? null
        : VibeBackupRelayValidationError.invalidPort;
  }

  final firstColon = trimmed.indexOf(':');
  final lastColon = trimmed.lastIndexOf(':');
  if (firstColon != lastColon) {
    // Unbracketed IPv6 or extra colons are rejected; require [ipv6] or [ipv6]:port.
    return VibeBackupRelayValidationError.invalidHost;
  }

  final String host;
  if (firstColon != -1) {
    host = trimmed.substring(0, firstColon);
    final portStr = trimmed.substring(firstColon + 1);
    if (!_isValidPort(portStr)) {
      return VibeBackupRelayValidationError.invalidPort;
    }
  } else {
    host = trimmed;
  }

  if (host.isEmpty) {
    return VibeBackupRelayValidationError.invalidHost;
  }

  if (_dottedNumericPattern.hasMatch(host)) {
    return _isValidIpv4(host)
        ? null
        : VibeBackupRelayValidationError.invalidHost;
  }

  if (!_isValidHostname(host)) {
    return VibeBackupRelayValidationError.invalidHost;
  }
  return null;
}

String localizeVibeBackupRelayError(
  VibeBackupRelayValidationError error,
  VibeStrings l10n,
) {
  return switch (error) {
    VibeBackupRelayValidationError.hasScheme => l10n.settingsBackupRelayErrScheme,
    VibeBackupRelayValidationError.hasWhitespace =>
      l10n.settingsBackupRelayErrWhitespace,
    VibeBackupRelayValidationError.invalidChars =>
      l10n.settingsBackupRelayErrInvalidChars,
    VibeBackupRelayValidationError.tooLong => l10n.settingsBackupRelayErrTooLong,
    VibeBackupRelayValidationError.invalidPort =>
      l10n.settingsBackupRelayErrInvalidPort,
    VibeBackupRelayValidationError.invalidHost =>
      l10n.settingsBackupRelayErrInvalidHost,
  };
}

bool _isValidPort(String portStr) {
  if (portStr.isEmpty || !_digitsOnlyPattern.hasMatch(portStr)) return false;
  final port = int.tryParse(portStr);
  return port != null && port >= 1 && port <= 65535;
}

bool _isValidIpv4(String value) {
  final parts = value.split('.');
  if (parts.length != 4) return false;
  for (final part in parts) {
    if (part.isEmpty || part.length > 3 || !_digitsOnlyPattern.hasMatch(part)) {
      return false;
    }
    final numVal = int.tryParse(part);
    if (numVal == null || numVal < 0 || numVal > 255) return false;
  }
  return true;
}

bool _isValidHostname(String value) {
  if (value.isEmpty || value.length > 253) return false;
  if (value.startsWith('.') || value.endsWith('.') || value.contains('..')) {
    return false;
  }
  final labels = value.split('.');
  for (final label in labels) {
    if (!_hostnameLabelPattern.hasMatch(label)) return false;
  }
  // Reject all-numeric final label (e.g. `foo.123` or `12345`).
  if (_digitsOnlyPattern.hasMatch(labels.last)) return false;
  return true;
}

bool _isValidIpv6(String value) {
  if (value.isEmpty || !value.contains(':')) return false;
  if (value.contains(':::')) return false;
  final doubleColonParts = value.split('::');
  if (doubleColonParts.length > 2) return false;

  int countPartGroups(String segment, {required bool allowIpv4Tail}) {
    if (segment.isEmpty) return 0;
    final groups = segment.split(':');
    var count = 0;
    for (var i = 0; i < groups.length; i++) {
      final g = groups[i];
      if (g.isEmpty) return -1;
      if (allowIpv4Tail && i == groups.length - 1 && g.contains('.')) {
        if (!_isValidIpv4(g)) return -1;
        count += 2;
      } else {
        if (!_hexGroupPattern.hasMatch(g)) return -1;
        count += 1;
      }
    }
    return count;
  }

  if (doubleColonParts.length == 1) {
    return countPartGroups(value, allowIpv4Tail: true) == 8;
  }
  final leftCount = countPartGroups(doubleColonParts[0], allowIpv4Tail: false);
  final rightCount = countPartGroups(doubleColonParts[1], allowIpv4Tail: true);
  if (leftCount < 0 || rightCount < 0) return false;
  return leftCount + rightCount < 8;
}

// ---------------------------------------------------------------------------
// Double-Layer Diagnostic Sanitizer & Report Formatter
// ---------------------------------------------------------------------------

final RegExp _pemPrivateKeyPattern = RegExp(
  r'-----BEGIN [A-Z0-9 ]*PRIVATE KEY-----[\s\S]*?-----END [A-Z0-9 ]*PRIVATE KEY-----',
  caseSensitive: false,
);
final RegExp _jwtPattern = RegExp(
  r'\beyJ[A-Za-z0-9_-]{6,}\.[A-Za-z0-9_-]{6,}\.[A-Za-z0-9_-]{6,}\b',
);
final RegExp _bearerTokenPattern = RegExp(
  r'\bBearer\s+[A-Za-z0-9._~+/=-]{6,}',
  caseSensitive: false,
);
final RegExp _secretKvPattern = RegExp(
  r'\b(access_token|refresh_token|id_token|token|password|passwd|pwd|secret|api_key|private_key|key)(\s*[=:]\s*)("[^"]*"|'
  r"'[^']*'|[^\s,;&)\]]+)",
  caseSensitive: false,
);
final RegExp _ipv6CandidatePattern = RegExp(
  r'\[([0-9A-Fa-f:]*:[0-9A-Fa-f:.]*:[0-9A-Fa-f:.]*)\]|(?<![0-9A-Fa-f:])([0-9A-Fa-f:]*:[0-9A-Fa-f:.]*:[0-9A-Fa-f:.]*)(?![0-9A-Fa-f:])',
);
final RegExp _ipv4Pattern = RegExp(
  r'\b(\d{1,3})\.(\d{1,3})\.(\d{1,3})\.(\d{1,3})\b',
);

/// Defense-in-depth diagnostic scrubber that removes private keys, JWTs,
/// Bearer tokens, key/secret/password assignments, full IPv6 literals, and
/// masks any remaining full IPv4 addresses to `a.b.*.*`.
String sanitizeVibeDiagnosticText(String input) {
  if (input.isEmpty) return input;
  var out = input;

  out = out.replaceAll(_pemPrivateKeyPattern, '[REDACTED_PRIVATE_KEY]');
  out = out.replaceAll(_jwtPattern, '[REDACTED_JWT]');
  out = out.replaceAll(_bearerTokenPattern, 'Bearer [REDACTED]');
  out = out.replaceAllMapped(_secretKvPattern, (m) {
    return '${m.group(1)}${m.group(2)}[REDACTED]';
  });

  // Scrub IPv6 before IPv4 so IPv4-mapped / NAT64 IPv6 literals are redacted cleanly.
  out = out.replaceAllMapped(_ipv6CandidatePattern, (m) {
    final full = m.group(0) ?? '';
    final bracketed = m.group(1);
    final candidate = bracketed ?? m.group(2) ?? '';
    // Strip trailing punctuation (e.g. `,` or `.`) that isn't part of the address.
    var cleaned = candidate;
    var suffix = '';
    while (cleaned.isNotEmpty &&
        (cleaned.endsWith('.') || cleaned.endsWith(':'))) {
      // Preserve trailing `::` (valid compressed IPv6 such as `2001:db8::`).
      if (cleaned.endsWith('::')) break;
      suffix = '${cleaned[cleaned.length - 1]}$suffix';
      cleaned = cleaned.substring(0, cleaned.length - 1);
    }
    if (_isValidIpv6(cleaned)) {
      return bracketed != null
          ? '[[REDACTED_IPV6]]$suffix'
          : '[REDACTED_IPV6]$suffix';
    }
    return full;
  });

  out = out.replaceAllMapped(_ipv4Pattern, (m) {
    final a = int.tryParse(m.group(1) ?? '');
    final b = int.tryParse(m.group(2) ?? '');
    final c = int.tryParse(m.group(3) ?? '');
    final d = int.tryParse(m.group(4) ?? '');
    if (a != null &&
        b != null &&
        c != null &&
        d != null &&
        a <= 255 &&
        b <= 255 &&
        c <= 255 &&
        d <= 255) {
      return '$a.$b.*.*';
    }
    return m.group(0) ?? '';
  });

  return out;
}

/// Maps Rust Core `render_pipeline` telemetry codes to canonical user-facing
/// pipeline labels, with optional live client-state fallback before the first
/// 1Hz periodic status arrives.
String formatVibeRenderPipelineLabel(
  String? code, {
  bool? isNativeMetalActive,
  bool? isGpuTextureActive,
}) {
  switch ((code ?? '').trim().toLowerCase()) {
    case 'metal_nv12_p3':
      return 'Metal · NV12 · Display P3';
    case 'metal_bgra_p3':
      return 'Metal · 32BGRA · Display P3';
    case 'flutter_texture_bgra':
      return 'FlutterTexture · 32BGRA';
    case 'pixel_buffer':
      return 'PixelBuffer';
  }
  if (isNativeMetalActive == true) {
    return 'Metal · NV12 · Display P3';
  }
  if (isGpuTextureActive == true) {
    return 'FlutterTexture · 32BGRA';
  }
  if (isGpuTextureActive == false) {
    return 'PixelBuffer';
  }
  return '-';
}

/// Formats decode latency telemetry (`P50` / optional `P95`) in milliseconds.
String formatVibeDecodeLatencyText({
  double? p50Ms,
  double? p95Ms,
}) {
  final validP50 = p50Ms != null && p50Ms.isFinite && p50Ms >= 0 ? p50Ms : null;
  final validP95 = p95Ms != null && p95Ms.isFinite && p95Ms >= 0 ? p95Ms : null;
  if (validP50 != null && validP95 != null) {
    return '${validP50.toStringAsFixed(2)} ms (P95 ${validP95.toStringAsFixed(2)} ms)';
  }
  if (validP50 != null) {
    return '${validP50.toStringAsFixed(2)} ms';
  }
  if (validP95 != null) {
    return 'P95 ${validP95.toStringAsFixed(2)} ms';
  }
  return '-';
}

/// Formats a sanitized local IPv6 status tag for technical diagnostic reports:
/// - `nptv6`: IPv6 STUN succeeded and detected NPTv6 prefix translation
/// - `stun_ok`: IPv6 STUN reflexive address reachable without prefix translation
/// - `local_only`: local global IPv6 interface exists, but STUN reachability is unconfirmed/failed
/// - `off`: no local global IPv6 available
String formatVibeLocalIpv6StatusTag(VibeP2pDiagnosticsSnapshot snapshot) {
  if (snapshot.localIpv6NptDetected) return 'nptv6';
  if (snapshot.localIpv6UdpReachable) return 'stun_ok';
  if (snapshot.localIpv6Ready) return 'local_only';
  return 'off';
}

/// Formats a sanitized remote IPv6 status tag for technical diagnostic reports:
/// - `stun_ok`: remote peer confirmed IPv6 UDP STUN reachability (`true`)
/// - `local_only`: remote peer has IPv6 ready but reported IPv6 UDP unreachable (`false`)
/// - `ready`: legacy remote peer reported `remote_ipv6_ready=true` without
///   `remote_ipv6_udp_reachable` (`null`)
/// - `off`: remote peer has no IPv6 ready
String formatVibeRemoteIpv6StatusTag(VibeP2pDiagnosticsSnapshot snapshot) {
  if (snapshot.remoteIpv6UdpReachable == true) return 'stun_ok';
  if (!snapshot.remoteIpv6Ready) return 'off';
  if (snapshot.remoteIpv6UdpReachable == false) return 'local_only';
  return 'ready';
}

/// Formats a support-ready, double-sanitized plain-text P2P diagnostic report.
///
/// Never includes raw IP addresses, backup relay hostnames, passwords, or
/// tokens, and always runs final output through [sanitizeVibeDiagnosticText].
String formatVibeSanitizedDiagnosticReport({
  required VibeP2pDiagnosticsSnapshot snapshot,
  required QualityMonitorData telemetry,
  required String transportLabel,
  required VibeStrings l10n,
  bool? isNativeMetalActive,
  bool? isGpuTextureActive,
}) {
  final buf = StringBuffer();
  buf.writeln(l10n.p2pReportHeader);
  buf.writeln('----------------------------------------');

  final peerLabel =
      snapshot.peerIdMasked.isNotEmpty ? snapshot.peerIdMasked : '***';
  buf.writeln('${l10n.p2pReportFieldPeer}: $peerLabel');

  final activeTransport = snapshot.activeTransport.trim();
  final transportSummary =
      activeTransport.isNotEmpty && activeTransport != transportLabel
          ? '$transportLabel ($activeTransport)'
          : transportLabel;
  buf.writeln('${l10n.p2pReportFieldTransport}: $transportSummary');
  buf.writeln(
    '${l10n.p2pReportFieldStage}: ${localizeVibeStage(snapshot.stage, l10n)}',
  );

  final relayFlags = <String>[
    localizeVibeRelayMode(snapshot.activeRelayMode, l10n),
    if (snapshot.tempForceRelay) 'temp_force_relay=true',
    if (snapshot.policyRelay) 'policy_relay=true',
    if (snapshot.backupRelayConfigured) 'backup_relay=configured',
    if (snapshot.autoRelayOnQos) 'auto_relay_on_qos=true',
  ];
  buf.writeln('${l10n.p2pReportFieldRelayMode}: ${relayFlags.join(' | ')}');

  if (snapshot.showTailscaleSection) {
    final tsPath = localizeVibeTailscalePeerPath(
      snapshot.tailscalePeerPath,
      snapshot.tailscaleDerpRegion,
      l10n,
    );
    final tsPolicy = localizeVibeTailscalePolicy(snapshot.tailscalePolicy, l10n);
    final tsParts = <String>[
      'detected=${snapshot.tailscaleDetected}',
      'path=$tsPath',
      'zero_server=${snapshot.tailscaleZeroServer}',
      if (tsPolicy.isNotEmpty) 'policy=$tsPolicy',
    ];
    buf.writeln('${l10n.p2pReportFieldTailscale}: ${tsParts.join(' | ')}');
  }

  final localNatLabel = localizeVibeNatType(
    snapshot.localNat,
    l10n,
    stride: snapshot.localStride,
  );
  final localTags = <String>[
    localNatLabel,
    if (snapshot.localNat64Active) 'NAT64=on',
    'IPv6=${formatVibeLocalIpv6StatusTag(snapshot)}',
    'UPnP=${snapshot.localUpnpReady ? "ready" : "off"}',
    'LAN=${snapshot.localLanCount}',
    if (snapshot.localEgressIface != null &&
        snapshot.localEgressIface!.isNotEmpty)
      'iface=${snapshot.localEgressIface}',
    if (snapshot.localEgressMasked.isNotEmpty)
      'egress=${snapshot.localEgressMasked.join(",")}',
  ];
  buf.writeln('${l10n.p2pReportFieldLocalNat}: ${localTags.join(' · ')}');

  final remoteNatLabel = localizeVibeNatType(
    snapshot.remoteNat,
    l10n,
    stride: snapshot.remoteStride,
  );
  final remoteTags = <String>[
    remoteNatLabel,
    'IPv6=${formatVibeRemoteIpv6StatusTag(snapshot)}',
    'UPnP=${snapshot.remoteUpnpReady ? "ready" : "off"}',
  ];
  buf.writeln('${l10n.p2pReportFieldRemoteNat}: ${remoteTags.join(' · ')}');

  if (snapshot.remoteCapabilities.isNotEmpty) {
    buf.writeln(
      '${l10n.p2pReportFieldCapabilities}: ${snapshot.remoteCapabilities.join(', ')}',
    );
  }

  final rttMs = telemetry.delayMs ??
      (telemetry.delay != null ? int.tryParse(telemetry.delay!.trim()) : null);
  final speedText = formatSpeedMbps(telemetry.speedBps, telemetry.speed);
  final rttText = rttMs != null ? '${rttMs}ms' : '-';
  final frmText =
      telemetry.frameDelayMs != null ? '${telemetry.frameDelayMs}ms' : '-';
  final effectiveLoss = snapshot.effectiveLossPct ?? telemetry.packetLossPct;
  final lossText =
      effectiveLoss != null ? '${effectiveLoss.toStringAsFixed(1)}%' : '-';
  final trafficText = formatTrafficBytes(telemetry.totalBytes);
  final codecText = [
    if (telemetry.codecFormat != null && telemetry.codecFormat!.trim().isNotEmpty)
      telemetry.codecFormat!.trim(),
    if (telemetry.chroma != null && telemetry.chroma!.trim().isNotEmpty)
      telemetry.chroma!.trim(),
  ].join(' ');
  buf.writeln(
    '${l10n.p2pReportFieldTelemetry}: $speedText | RTT $rttText | frm $frmText | loss $lossText | $trafficText'
    '${codecText.isNotEmpty ? ' | $codecText' : ''}',
  );

  final pipelineLabel = formatVibeRenderPipelineLabel(
    telemetry.renderPipeline,
    isNativeMetalActive: isNativeMetalActive,
    isGpuTextureActive: isGpuTextureActive,
  );
  final decodeText = formatVibeDecodeLatencyText(
    p50Ms: telemetry.decodeP50Ms ?? telemetry.lastDecodeP50Ms,
    p95Ms: telemetry.decodeP95Ms ?? telemetry.lastDecodeP95Ms,
  );
  if (pipelineLabel != '-' || decodeText != '-') {
    buf.writeln(
      '${l10n.p2pReportFieldRenderPipeline}: $pipelineLabel | decode $decodeText',
    );
  }

  final normalizedFecMode =
      snapshot.fecMode.trim().isEmpty ? 'off' : snapshot.fecMode.trim();
  final protectionParts = <String>[
    snapshot.fecEnabled ? 'FEC=on ($normalizedFecMode)' : 'FEC=off',
    if (snapshot.rawLossPct != null)
      'raw_loss=${snapshot.rawLossPct!.toStringAsFixed(1)}%',
    if (snapshot.effectiveLossPct != null)
      'effective_loss=${snapshot.effectiveLossPct!.toStringAsFixed(1)}%',
    if (snapshot.fecEnabled || snapshot.fecRecoveredPackets > 0)
      'recovered=${snapshot.fecRecoveredPackets}',
    'fast_input=${snapshot.fastInputActive ? "active" : "off"}',
  ];
  buf.writeln(
    '${l10n.p2pReportFieldProtection}: ${protectionParts.join(' | ')}',
  );

  final effectiveQosDegraded = telemetry.qosDegraded || snapshot.qosDegraded;
  final effectiveQosReason =
      telemetry.qosDegradedReason ?? snapshot.qosDegradedReason;
  final qosStatus = effectiveQosDegraded
      ? l10n.p2pReportQosDegraded(
          localizeVibeQosDegradedReason(effectiveQosReason, l10n),
        )
      : l10n.p2pReportQosHealthy;
  final qosWindowParts = <String>[
    qosStatus,
    if (snapshot.qosWindowRttP95Ms != null)
      'p95=${snapshot.qosWindowRttP95Ms}ms',
    if (snapshot.qosWindowLossPct != null)
      'win_loss=${snapshot.qosWindowLossPct!.toStringAsFixed(1)}%',
    if (snapshot.qosWindowBitrateKbps != null)
      'win_rate=${(snapshot.qosWindowBitrateKbps! / 1000.0).toStringAsFixed(1)}Mbps',
    if (snapshot.qosPathScore != null)
      'score=${snapshot.qosPathScore!.toStringAsFixed(1)}',
  ];
  buf.writeln('${l10n.p2pReportFieldQos}: ${qosWindowParts.join(' | ')}');

  if (snapshot.backupRelayConfigured) {
    final probeStatus = snapshot.backupRelayProbeStatus.trim().isEmpty
        ? 'idle'
        : snapshot.backupRelayProbeStatus.trim();
    final probeParts = <String>[
      'status=$probeStatus',
      if (snapshot.backupRelayRttMs != null)
        'rtt=${snapshot.backupRelayRttMs}ms',
      if (snapshot.backupRelayScore != null)
        'score=${snapshot.backupRelayScore!.toStringAsFixed(1)}',
    ];
    buf.writeln(
      '${l10n.p2pReportFieldBackupProbe}: ${probeParts.join(' | ')}',
    );
  }

  if (snapshot.physicallyUnreachable) {
    final reason = snapshot.unreachableReason != null &&
            snapshot.unreachableReason!.isNotEmpty
        ? localizeVibeReasonCode(snapshot.unreachableReason!, l10n)
        : l10n.p2pDiagUnreachableTitle;
    buf.writeln('Unreachable: $reason');
  }

  buf.writeln('${l10n.p2pReportFieldAttempts}:');
  if (snapshot.attempts.isEmpty) {
    buf.writeln('  - ${l10n.p2pDiagAttemptsEmpty}');
  } else {
    for (final a in snapshot.attempts) {
      final status = localizeVibeAttemptStatus(a.status, l10n);
      final reason = a.reasonCode.isNotEmpty
          ? ' · ${localizeVibeReasonCode(a.reasonCode, l10n)}'
          : '';
      final dur = a.durationMs > 0 ? ' (${a.durationMs}ms)' : '';
      buf.writeln('  - [${a.stage}] ${a.layer}: $status$dur$reason');
    }
  }

  return sanitizeVibeDiagnosticText(buf.toString().trimRight());
}

// ---------------------------------------------------------------------------
// Localization Mappers
// ---------------------------------------------------------------------------

String localizeVibeNatType(
  String nat,
  VibeStrings l10n, {
  int? stride,
}) {
  switch (nat.trim().toLowerCase()) {
    case 'eim':
    case 'cone':
      return l10n.p2pNatEim;
    case 'edm_seq':
    case 'symmetric_seq':
      return l10n.p2pNatEdmSeq(stride);
    case 'edm_rand':
    case 'symmetric_rand':
    case 'symmetric':
      return l10n.p2pNatEdmRand;
    case 'udp_blocked':
    case 'blocked':
      return l10n.p2pNatUdpBlocked;
    default:
      return l10n.p2pNatUnknown;
  }
}

String localizeVibeAttemptStatus(String status, VibeStrings l10n) {
  switch (status.trim().toLowerCase()) {
    case 'succeeded':
    case 'success':
    case 'ok':
      return l10n.p2pAttemptSucceeded;
    case 'failed':
    case 'error':
      return l10n.p2pAttemptFailed;
    case 'skipped':
      return l10n.p2pAttemptSkipped;
    case 'timeout':
    case 'timed_out':
      return l10n.p2pAttemptTimeout;
    case 'cooldown':
      return l10n.p2pAttemptCooldown;
    case 'rejected_gate':
    case 'gate_rejected':
      return l10n.p2pAttemptRejectedGate;
    case 'in_progress':
    case 'running':
    case 'probing':
      return l10n.p2pAttemptInProgress;
    default:
      return status.trim().isEmpty ? l10n.p2pNatUnknown : status.trim();
  }
}

String localizeVibeReasonCode(String code, VibeStrings l10n) {
  final normalized = code.trim().toLowerCase();
  if (normalized.isEmpty) return '';
  switch (normalized) {
    case 'ok':
      return l10n.p2pReasonOk;
    case 'no_lan_match':
      return l10n.p2pReasonNoLanMatch;
    case 'ipv6_not_ready':
      return l10n.p2pReasonIpv6NotReady;
    case 'no_upnp':
      return l10n.p2pReasonNoUpnp;
    case 'ice_timeout':
      return l10n.p2pReasonIceTimeout;
    case 'punch_timeout':
      return l10n.p2pReasonPunchTimeout;
    case 'signal_offline':
      return l10n.p2pReasonSignalOffline;
    case 'signal_timeout':
      return l10n.p2pReasonSignalTimeout;
    case 'signal_rejected':
      return l10n.p2pReasonSignalRejected;
    case 'ice_relayed_rejected':
      return l10n.p2pReasonIceRelayedRejected;
    case 'stun_probe_failed':
      return l10n.p2pReasonStunProbeFailed;
    case 'remote_no_birthday':
      return l10n.p2pReasonRemoteNoBirthday;
    case 'e2ee_handshake_failed':
      return l10n.p2pReasonE2eeHandshakeFailed;
    case 'hot_swap_ack_timeout':
      return l10n.p2pReasonHotSwapAckTimeout;
    case 'quality_gate_rejected':
      return l10n.p2pReasonQualityGateRejected;
    case 'birthday_cooldown':
      return l10n.p2pReasonBirthdayCooldown;
    case 'gate_rtt_high':
      return l10n.p2pReasonGateRttHigh;
    case 'gate_loss':
      return l10n.p2pReasonGateLoss;
    case 'gate_backup_relay_better':
      return l10n.p2pReasonGateBackupRelayBetter;
    case 'dual_edm_rand_no_ipv6_upnp':
      return l10n.p2pReasonDualEdmRand;
    case 'udp_blocked':
      return l10n.p2pReasonUdpBlocked;
    case 'remote_no_hot_swap':
      return l10n.p2pReasonRemoteNoHotSwap;
    case 'force_relay_enabled':
      return l10n.p2pReasonForceRelayEnabled;
    case 'backup_relay':
      return l10n.p2pReasonBackupRelay;
    case 'backup_relay_failed':
      return l10n.p2pReasonBackupRelayFailed;
    case 'default_relay':
      return l10n.p2pReasonDefaultRelay;
    default:
      return l10n.p2pReasonUnknown(code.trim());
  }
}

String localizeVibeQosDegradedReason(String? reason, VibeStrings l10n) {
  switch ((reason ?? '').trim().toLowerCase()) {
    case 'high_loss':
      return l10n.p2pQosReasonHighLoss;
    case 'fec_saturated_loss':
      return l10n.p2pQosReasonFecSaturatedLoss;
    case 'low_bitrate_high_delay':
      return l10n.p2pQosReasonLowBitrateHighDelay;
    default:
      return l10n.p2pQosReasonGeneric;
  }
}

String localizeVibeRelayMode(String mode, VibeStrings l10n) {
  switch (mode.trim().toLowerCase()) {
    case 'backup':
      return l10n.p2pRelayModeBackup;
    case 'default':
      return l10n.p2pRelayModeDefault;
    default:
      return l10n.p2pRelayModeNone;
  }
}

String localizeVibeStage(String stage, VibeStrings l10n) {
  switch (stage.trim().toLowerCase()) {
    case 'stage1':
      return l10n.p2pStageStage1;
    case 'stage2':
      return l10n.p2pStageStage2;
    case 'steady':
      return l10n.p2pStageSteady;
    case 'force_relay':
      return l10n.p2pStageForceRelay;
    default:
      return l10n.p2pStageIdle;
  }
}

/// Localizes a Tailscale peer tunnel path (`direct` / `peer_relay` / `derp` /
/// `offline` / `unknown`), appending optional DERP region codes like `DERP (hkg)`.
String localizeVibeTailscalePeerPath(
  String? path,
  String? derpRegion,
  VibeStrings l10n,
) {
  switch ((path ?? '').trim().toLowerCase()) {
    case 'direct':
      return l10n.p2pDiagTailscalePathDirect;
    case 'peer_relay':
    case 'peerrelay':
      return l10n.p2pDiagTailscalePathPeerRelay;
    case 'derp':
      final region = (derpRegion ?? '').trim();
      return region.isNotEmpty
          ? l10n.p2pDiagTailscalePathDerpRegion(region)
          : l10n.p2pDiagTailscalePathDerp;
    case 'offline':
      return l10n.p2pDiagTailscalePathOffline;
    default:
      return l10n.p2pDiagTailscalePathUnknown;
  }
}

/// Localizes a Tailscale reuse policy wire value (`auto` / `direct_only` /
/// `strict_tailscale` / `off`).
String localizeVibeTailscalePolicy(String policy, VibeStrings l10n) {
  switch (policy.trim().toLowerCase()) {
    case 'auto':
      return l10n.tailscalePolicyAuto;
    case 'direct_only':
      return l10n.tailscalePolicyDirectOnly;
    case 'strict_tailscale':
      return l10n.tailscalePolicyStrict;
    case 'off':
      return l10n.tailscalePolicyOff;
    default:
      return '';
  }
}

// ---------------------------------------------------------------------------
// Resilient JSON field readers
// ---------------------------------------------------------------------------

String _readString(dynamic value, {String fallback = ''}) {
  if (value is String) return value.trim();
  if (value == null) return fallback;
  final str = value.toString().trim();
  return str.isEmpty ? fallback : str;
}

String? _readNullableString(dynamic value) {
  if (value == null) return null;
  final str = value.toString().trim();
  return str.isEmpty ? null : str;
}

bool _readBool(dynamic value) {
  if (value is bool) return value;
  if (value is num) return value != 0;
  if (value is String) {
    final lower = value.trim().toLowerCase();
    return lower == 'true' || lower == '1' || lower == 'y';
  }
  return false;
}

bool? _readNullableBool(dynamic value) {
  if (value == null) return null;
  if (value is bool) return value;
  if (value is num) return value != 0;
  if (value is String) {
    final lower = value.trim().toLowerCase();
    if (lower == 'true' || lower == '1' || lower == 'y') return true;
    if (lower == 'false' || lower == '0' || lower == 'n') return false;
    return null;
  }
  return null;
}

int? _readInt(dynamic value) {
  if (value is int) return value;
  if (value is num) return value.round();
  if (value is String) return int.tryParse(value.trim());
  return null;
}

int _readNonNegativeInt(dynamic value) {
  final parsed = _readInt(value);
  if (parsed == null || parsed < 0) return 0;
  return parsed;
}

double? _readDouble(dynamic value) {
  if (value is double) return value.isFinite ? value : null;
  if (value is num) return value.toDouble();
  if (value is String) {
    final parsed = double.tryParse(value.trim());
    return (parsed != null && parsed.isFinite) ? parsed : null;
  }
  return null;
}

List<String> _readStringList(dynamic value) {
  if (value is! List) return const [];
  final out = <String>[];
  for (final item in value) {
    if (item == null) continue;
    final str = item.toString().trim();
    if (str.isNotEmpty) out.add(str);
  }
  return List.unmodifiable(out);
}
