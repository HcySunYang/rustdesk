import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_hbb/common.dart';
import 'package:flutter_hbb/common/formatter/id_formatter.dart';
import 'package:flutter_hbb/models/platform_model.dart';

/// Global event names pushed by Rust Core (`src/vibe_p2p/tailscale/`).
const String kVibeTailscaleStateEventName = 'vibe_tailscale_state';
const String kVibeTailscaleTofuConfirmEventName = 'tailscale_tofu_confirm';
const String kVibeTailscalePkChangedEventName = 'vibe_tailscale_pk_changed';

/// Default Tailscale-only UDP port bound exclusively on `utun*` IPs.
const int kVibeTailscaleDefaultPort = 21120;
const int kVibeTailscaleMinPort = 1024;
const int kVibeTailscaleMaxPort = 65535;

/// Returns `true` when [port] is within the allowed `1024..=65535` range.
bool isValidVibeTailscalePort(int? port) =>
    port != null &&
    port >= kVibeTailscaleMinPort &&
    port <= kVibeTailscaleMaxPort;

/// Tailscale tunnel reuse policy synced with Rust `VibeTailscaleConfig.policy`.
enum VibeTailscalePolicy {
  auto,
  directOnly,
  strictTailscale,
  off;

  static VibeTailscalePolicy fromWire(String? raw) {
    return switch (raw?.trim().toLowerCase()) {
      'direct_only' => VibeTailscalePolicy.directOnly,
      'strict_tailscale' => VibeTailscalePolicy.strictTailscale,
      'off' => VibeTailscalePolicy.off,
      _ => VibeTailscalePolicy.auto,
    };
  }

  String get wireValue => switch (this) {
        VibeTailscalePolicy.auto => 'auto',
        VibeTailscalePolicy.directOnly => 'direct_only',
        VibeTailscalePolicy.strictTailscale => 'strict_tailscale',
        VibeTailscalePolicy.off => 'off',
      };
}

/// Sanitized local Tailscale daemon status snapshot (`vibe_tailscale_status`).
@immutable
class VibeTailscaleStatus {
  const VibeTailscaleStatus({
    this.installed = false,
    this.running = false,
    this.backendState = '',
    this.detectionTier = 'not_installed',
    this.selfTailscaleIpMasked = '',
    this.tailnetNameMasked = '',
    this.onlinePeersCount = 0,
    this.directPeersCount = 0,
    this.listeningPort = kVibeTailscaleDefaultPort,
    this.policy = VibeTailscalePolicy.auto,
  });

  factory VibeTailscaleStatus.fromJson(Map<String, dynamic> json) {
    final rawPort = (json['listening_port'] as num?)?.toInt();
    return VibeTailscaleStatus(
      installed: json['installed'] == true,
      running: json['running'] == true,
      backendState: _readTrimmedString(json['backend_state']),
      detectionTier: _readTrimmedString(
        json['detection_tier'],
        fallback: 'not_installed',
      ),
      selfTailscaleIpMasked:
          _readTrimmedString(json['self_tailscale_ip_masked']),
      tailnetNameMasked: _readTrimmedString(json['tailnet_name_masked']),
      onlinePeersCount:
          ((json['online_peers_count'] as num?)?.toInt() ?? 0).clamp(0, 100000),
      directPeersCount:
          ((json['direct_peers_count'] as num?)?.toInt() ?? 0).clamp(0, 100000),
      listeningPort: isValidVibeTailscalePort(rawPort)
          ? rawPort!
          : kVibeTailscaleDefaultPort,
      policy: VibeTailscalePolicy.fromWire(json['policy']?.toString()),
    );
  }

  final bool installed;
  final bool running;
  final String backendState;
  final String detectionTier;
  final String selfTailscaleIpMasked;
  final String tailnetNameMasked;
  final int onlinePeersCount;
  final int directPeersCount;
  final int listeningPort;
  final VibeTailscalePolicy policy;

  VibeTailscaleStatus copyWith({
    bool? installed,
    bool? running,
    String? backendState,
    String? detectionTier,
    String? selfTailscaleIpMasked,
    String? tailnetNameMasked,
    int? onlinePeersCount,
    int? directPeersCount,
    int? listeningPort,
    VibeTailscalePolicy? policy,
  }) {
    return VibeTailscaleStatus(
      installed: installed ?? this.installed,
      running: running ?? this.running,
      backendState: backendState ?? this.backendState,
      detectionTier: detectionTier ?? this.detectionTier,
      selfTailscaleIpMasked:
          selfTailscaleIpMasked ?? this.selfTailscaleIpMasked,
      tailnetNameMasked: tailnetNameMasked ?? this.tailnetNameMasked,
      onlinePeersCount: onlinePeersCount ?? this.onlinePeersCount,
      directPeersCount: directPeersCount ?? this.directPeersCount,
      listeningPort: listeningPort ?? this.listeningPort,
      policy: policy ?? this.policy,
    );
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is VibeTailscaleStatus &&
        other.installed == installed &&
        other.running == running &&
        other.backendState == backendState &&
        other.detectionTier == detectionTier &&
        other.selfTailscaleIpMasked == selfTailscaleIpMasked &&
        other.tailnetNameMasked == tailnetNameMasked &&
        other.onlinePeersCount == onlinePeersCount &&
        other.directPeersCount == directPeersCount &&
        other.listeningPort == listeningPort &&
        other.policy == policy;
  }

  @override
  int get hashCode => Object.hash(
        installed,
        running,
        backendState,
        detectionTier,
        selfTailscaleIpMasked,
        tailnetNameMasked,
        onlinePeersCount,
        directPeersCount,
        listeningPort,
        policy,
      );
}

/// Persisted Tailscale reuse settings (`vibe_tailscale_config`).
@immutable
class VibeTailscaleConfig {
  const VibeTailscaleConfig({
    this.policy = VibeTailscalePolicy.auto,
    this.listenPort = kVibeTailscaleDefaultPort,
    this.allowPeerRelay = true,
    this.preferIpv6Fallback = true,
    this.enableTailnetDiscovery = true,
  });

  factory VibeTailscaleConfig.fromJson(Map<String, dynamic> json) {
    final rawPort = (json['listen_port'] as num?)?.toInt();
    return VibeTailscaleConfig(
      policy: VibeTailscalePolicy.fromWire(json['policy']?.toString()),
      listenPort: isValidVibeTailscalePort(rawPort)
          ? rawPort!
          : kVibeTailscaleDefaultPort,
      allowPeerRelay:
          json['allow_peer_relay'] is bool ? json['allow_peer_relay'] as bool : true,
      preferIpv6Fallback: json['prefer_ipv6_fallback'] is bool
          ? json['prefer_ipv6_fallback'] as bool
          : true,
      enableTailnetDiscovery: json['enable_tailnet_discovery'] is bool
          ? json['enable_tailnet_discovery'] as bool
          : true,
    );
  }

  final VibeTailscalePolicy policy;
  final int listenPort;
  final bool allowPeerRelay;
  final bool preferIpv6Fallback;
  final bool enableTailnetDiscovery;

  Map<String, dynamic> toJson() => {
        'policy': policy.wireValue,
        'listen_port': isValidVibeTailscalePort(listenPort)
            ? listenPort
            : kVibeTailscaleDefaultPort,
        'allow_peer_relay': allowPeerRelay,
        'prefer_ipv6_fallback': preferIpv6Fallback,
        'enable_tailnet_discovery': enableTailnetDiscovery,
      };

  VibeTailscaleConfig copyWith({
    VibeTailscalePolicy? policy,
    int? listenPort,
    bool? allowPeerRelay,
    bool? preferIpv6Fallback,
    bool? enableTailnetDiscovery,
  }) {
    return VibeTailscaleConfig(
      policy: policy ?? this.policy,
      listenPort: listenPort ?? this.listenPort,
      allowPeerRelay: allowPeerRelay ?? this.allowPeerRelay,
      preferIpv6Fallback: preferIpv6Fallback ?? this.preferIpv6Fallback,
      enableTailnetDiscovery:
          enableTailnetDiscovery ?? this.enableTailnetDiscovery,
    );
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is VibeTailscaleConfig &&
        other.policy == policy &&
        other.listenPort == listenPort &&
        other.allowPeerRelay == allowPeerRelay &&
        other.preferIpv6Fallback == preferIpv6Fallback &&
        other.enableTailnetDiscovery == enableTailnetDiscovery;
  }

  @override
  int get hashCode => Object.hash(
        policy,
        listenPort,
        allowPeerRelay,
        preferIpv6Fallback,
        enableTailnetDiscovery,
      );
}

/// Locally cached pinned-key Tailscale peer (`vibe_tailscale_peers`).
@immutable
class VibeTailscaleTrustedPeer {
  const VibeTailscaleTrustedPeer({
    required this.peerId,
    required this.deviceName,
    required this.pkFingerprint,
    this.tailscaleIpsMasked = const [],
    this.listenPort = kVibeTailscaleDefaultPort,
    this.trustSource = 'rs_pk_verified',
    this.updatedAtMs = 0,
  });

  factory VibeTailscaleTrustedPeer.fromJson(Map<String, dynamic> json) {
    final rawIps = json['tailscale_ips_masked'];
    final ips = <String>[];
    if (rawIps is List) {
      for (final item in rawIps) {
        final s = _readTrimmedString(item);
        if (s.isNotEmpty) ips.add(s);
      }
    }
    final rawPort = (json['listen_port'] as num?)?.toInt();
    return VibeTailscaleTrustedPeer(
      peerId: _readTrimmedString(json['peer_id']),
      deviceName: _readTrimmedString(json['device_name']),
      pkFingerprint: _readTrimmedString(json['pk_fingerprint']),
      tailscaleIpsMasked: List.unmodifiable(ips),
      listenPort: isValidVibeTailscalePort(rawPort)
          ? rawPort!
          : kVibeTailscaleDefaultPort,
      trustSource: _readTrimmedString(
        json['trust_source'],
        fallback: 'rs_pk_verified',
      ),
      updatedAtMs: (json['updated_at_ms'] as num?)?.toInt() ?? 0,
    );
  }

  final String peerId;
  final String deviceName;
  final String pkFingerprint;
  final List<String> tailscaleIpsMasked;
  final int listenPort;
  final String trustSource;
  final int updatedAtMs;

  String get displayName => deviceName.isNotEmpty ? deviceName : peerId;

  String get primaryAddressMasked {
    if (tailscaleIpsMasked.isEmpty) return '-';
    return '${tailscaleIpsMasked.first}:$listenPort';
  }

  bool get isTofuApproved =>
      trustSource.trim().toLowerCase() == 'tofu_user_approved';

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is VibeTailscaleTrustedPeer &&
        other.peerId == peerId &&
        other.deviceName == deviceName &&
        other.pkFingerprint == pkFingerprint &&
        listEquals(other.tailscaleIpsMasked, tailscaleIpsMasked) &&
        other.listenPort == listenPort &&
        other.trustSource == trustSource &&
        other.updatedAtMs == updatedAtMs;
  }

  @override
  int get hashCode => Object.hash(
        peerId,
        deviceName,
        pkFingerprint,
        Object.hashAll(tailscaleIpsMasked),
        listenPort,
        trustSource,
        updatedAtMs,
      );
}

/// Same-Tailnet Mac discovered via `VRTS1_DISCOVER` (`discovered_peers`).
@immutable
class VibeTailscaleDiscoveredPeer {
  const VibeTailscaleDiscoveredPeer({
    required this.peerId,
    required this.deviceName,
    required this.tailscaleIp,
    this.deviceIdMasked = '',
    this.vibeVersion = '',
    this.listenPort = kVibeTailscaleDefaultPort,
    this.pkFingerprint = '',
    this.os = 'macos',
    this.acceptingIncoming = true,
    this.path = 'unknown',
  });

  factory VibeTailscaleDiscoveredPeer.fromJson(Map<String, dynamic> json) {
    final rawPort = (json['listen_port'] as num?)?.toInt();
    final deviceIdMasked = _readTrimmedString(json['device_id_masked']);
    final peerId = _readFirstNonEmpty([
      json['peer_id'],
      json['device_id'],
      deviceIdMasked,
    ]);
    final tsIp = _readFirstNonEmpty([
      json['tailscale_ip'],
      json['tailscale_ip_masked'],
      json['ip'],
    ]);
    final fp = _readFirstNonEmpty([
      json['pk_fingerprint'],
      json['pk_fingerprint_8b'],
    ]);
    return VibeTailscaleDiscoveredPeer(
      peerId: peerId,
      deviceName: _readTrimmedString(json['device_name']),
      tailscaleIp: tsIp,
      deviceIdMasked: deviceIdMasked,
      vibeVersion: _readTrimmedString(json['vibe_version']),
      listenPort: isValidVibeTailscalePort(rawPort)
          ? rawPort!
          : kVibeTailscaleDefaultPort,
      pkFingerprint: fp,
      os: _readTrimmedString(json['os'], fallback: 'macos'),
      acceptingIncoming: json['accepting_incoming'] is bool
          ? json['accepting_incoming'] as bool
          : true,
      path: _readTrimmedString(json['path'], fallback: 'unknown'),
    );
  }

  final String peerId;
  final String deviceName;
  final String tailscaleIp;
  final String deviceIdMasked;
  final String vibeVersion;
  final int listenPort;
  final String pkFingerprint;
  final String os;
  final bool acceptingIncoming;
  final String path;

  String get displayName =>
      deviceName.isNotEmpty ? deviceName : (peerId.isNotEmpty ? peerId : tailscaleIp);

  /// Preferred connect target passed to Rust `connect`: prefers a non-masked
  /// Tailscale IP (with explicit `:port` for non-default ports so `VRTS1`
  /// targets the exact listener) or full peer ID.
  String get connectTarget {
    if (tailscaleIp.isNotEmpty && !tailscaleIp.contains('*')) {
      if (listenPort != kVibeTailscaleDefaultPort) {
        return tailscaleIp.contains(':')
            ? '[$tailscaleIp]:$listenPort'
            : '$tailscaleIp:$listenPort';
      }
      return tailscaleIp;
    }
    if (peerId.isNotEmpty && !peerId.contains('*')) {
      return peerId;
    }
    return peerId.isNotEmpty ? peerId : tailscaleIp;
  }

  String get displayAddress {
    if (tailscaleIp.isEmpty) return '-';
    return tailscaleIp.contains(':')
        ? '[$tailscaleIp]:$listenPort'
        : '$tailscaleIp:$listenPort';
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is VibeTailscaleDiscoveredPeer &&
        other.peerId == peerId &&
        other.deviceName == deviceName &&
        other.tailscaleIp == tailscaleIp &&
        other.deviceIdMasked == deviceIdMasked &&
        other.vibeVersion == vibeVersion &&
        other.listenPort == listenPort &&
        other.pkFingerprint == pkFingerprint &&
        other.os == os &&
        other.acceptingIncoming == acceptingIncoming &&
        other.path == path;
  }

  @override
  int get hashCode => Object.hash(
        peerId,
        deviceName,
        tailscaleIp,
        deviceIdMasked,
        vibeVersion,
        listenPort,
        pkFingerprint,
        os,
        acceptingIncoming,
        path,
      );
}

/// Interactive TOFU confirmation prompt pushed by `tailscale_tofu_confirm`.
@immutable
class VibeTailscaleTofuRequest {
  const VibeTailscaleTofuRequest({
    required this.traceId,
    required this.peerId,
    required this.tsIpMasked,
    required this.pkFingerprint,
    this.deviceName = '',
    this.hostObservedTsPath = 'unknown',
  });

  factory VibeTailscaleTofuRequest.fromJson(Map<String, dynamic> json) {
    return VibeTailscaleTofuRequest(
      traceId: _readTrimmedString(json['trace_id']),
      peerId: _readTrimmedString(json['peer_id']),
      deviceName: _readTrimmedString(json['device_name']),
      tsIpMasked: _readTrimmedString(json['ts_ip_masked']),
      pkFingerprint: _readTrimmedString(json['pk_fingerprint']),
      hostObservedTsPath: _readTrimmedString(
        json['host_observed_ts_path'],
        fallback: 'unknown',
      ),
    );
  }

  final String traceId;
  final String peerId;
  final String deviceName;
  final String tsIpMasked;
  final String pkFingerprint;
  final String hostObservedTsPath;

  String get displayDeviceName =>
      deviceName.isNotEmpty ? deviceName : peerId;

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is VibeTailscaleTofuRequest &&
        other.traceId == traceId &&
        other.peerId == peerId &&
        other.deviceName == deviceName &&
        other.tsIpMasked == tsIpMasked &&
        other.pkFingerprint == pkFingerprint &&
        other.hostObservedTsPath == hostObservedTsPath;
  }

  @override
  int get hashCode => Object.hash(
        traceId,
        peerId,
        deviceName,
        tsIpMasked,
        pkFingerprint,
        hostObservedTsPath,
      );
}

/// Coral security alert pushed by `vibe_tailscale_pk_changed` when a pinned
/// Ed25519 key changes unexpectedly.
@immutable
class VibeTailscalePkChangedAlert {
  const VibeTailscalePkChangedAlert({
    required this.peerId,
    required this.expectedFp,
    required this.observedFp,
  });

  factory VibeTailscalePkChangedAlert.fromJson(Map<String, dynamic> json) {
    return VibeTailscalePkChangedAlert(
      peerId: _readTrimmedString(json['peer_id']),
      expectedFp: _readTrimmedString(json['expected_fp']),
      observedFp: _readTrimmedString(json['observed_fp']),
    );
  }

  final String peerId;
  final String expectedFp;
  final String observedFp;

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is VibeTailscalePkChangedAlert &&
        other.peerId == peerId &&
        other.expectedFp == expectedFp &&
        other.observedFp == observedFp;
  }

  @override
  int get hashCode => Object.hash(peerId, expectedFp, observedFp);
}

/// Injectable FFI bridge so [VibeTailscaleController] is 100% unit-testable
/// without native Rust bindings.
abstract interface class VibeTailscaleBridge {
  bool get isSupported;
  Future<String> getStatusJson();
  Future<String> getConfigJson();
  Future<String> getPeersJson();
  Future<void> setConfigJson(String json);
  Future<void> triggerScan();
  Future<void> submitTofuDecisionJson(String json);
  Future<void> forgetPeer(String peerIdOrStar);
  void registerEventHandlers({
    required void Function(Map<String, dynamic> evt) onState,
    required void Function(Map<String, dynamic> evt) onTofuConfirm,
    required void Function(Map<String, dynamic> evt) onPkChanged,
  });
  void unregisterEventHandlers();
}

/// Production bridge reusing `bind.mainGetCommon` / `bind.mainSetCommon` and
/// `platformFFI.registerEventHandler` (zero new FRB exports).
class RustVibeTailscaleBridge implements VibeTailscaleBridge {
  RustVibeTailscaleBridge({String listenerKey = 'vibe_tailscale_controller'})
      : _listenerKey = listenerKey;

  final String _listenerKey;

  @override
  bool get isSupported => isMacOS && !isWeb;

  @override
  Future<String> getStatusJson() async {
    if (!isSupported) return '{}';
    try {
      return await bind.mainGetCommon(key: 'vibe_tailscale_status');
    } catch (_) {
      return '{}';
    }
  }

  @override
  Future<String> getConfigJson() async {
    if (!isSupported) return '{}';
    try {
      return await bind.mainGetCommon(key: 'vibe_tailscale_config');
    } catch (_) {
      return '{}';
    }
  }

  @override
  Future<String> getPeersJson() async {
    if (!isSupported) return '{}';
    try {
      return await bind.mainGetCommon(key: 'vibe_tailscale_peers');
    } catch (_) {
      return '{}';
    }
  }

  @override
  Future<void> setConfigJson(String json) async {
    if (!isSupported) return;
    try {
      await bind.mainSetCommon(key: 'vibe_tailscale_config', value: json);
    } catch (_) {}
  }

  @override
  Future<void> triggerScan() async {
    if (!isSupported) return;
    try {
      await bind.mainSetCommon(key: 'vibe_tailscale_scan', value: '');
    } catch (_) {}
  }

  @override
  Future<void> submitTofuDecisionJson(String json) async {
    if (!isSupported) return;
    try {
      await bind.mainSetCommon(
        key: 'vibe_tailscale_tofu_decision',
        value: json,
      );
    } catch (_) {}
  }

  @override
  Future<void> forgetPeer(String peerIdOrStar) async {
    if (!isSupported) return;
    try {
      await bind.mainSetCommon(
        key: 'vibe_tailscale_forget_peer',
        value: peerIdOrStar,
      );
    } catch (_) {}
  }

  @override
  void registerEventHandlers({
    required void Function(Map<String, dynamic> evt) onState,
    required void Function(Map<String, dynamic> evt) onTofuConfirm,
    required void Function(Map<String, dynamic> evt) onPkChanged,
  }) {
    if (!isSupported) return;
    try {
      platformFFI.registerEventHandler(
        kVibeTailscaleStateEventName,
        _listenerKey,
        (evt) async => onState(evt),
        replace: true,
      );
      platformFFI.registerEventHandler(
        kVibeTailscaleTofuConfirmEventName,
        _listenerKey,
        (evt) async => onTofuConfirm(evt),
        replace: true,
      );
      platformFFI.registerEventHandler(
        kVibeTailscalePkChangedEventName,
        _listenerKey,
        (evt) async => onPkChanged(evt),
        replace: true,
      );
    } catch (_) {}
  }

  @override
  void unregisterEventHandlers() {
    if (!isSupported) return;
    try {
      platformFFI.unregisterEventHandler(
        kVibeTailscaleStateEventName,
        _listenerKey,
      );
      platformFFI.unregisterEventHandler(
        kVibeTailscaleTofuConfirmEventName,
        _listenerKey,
      );
      platformFFI.unregisterEventHandler(
        kVibeTailscalePkChangedEventName,
        _listenerKey,
      );
    } catch (_) {}
  }
}

/// Live state controller for Tailscale tunnel reuse (Phase 1N · Task T4).
class VibeTailscaleController extends ChangeNotifier {
  VibeTailscaleController({
    VibeTailscaleBridge? bridge,
    Duration scanFallbackTimeout = const Duration(seconds: 5),
  })  : _bridge = bridge ?? RustVibeTailscaleBridge(),
        _scanFallbackTimeout = scanFallbackTimeout;

  final VibeTailscaleBridge _bridge;
  final Duration _scanFallbackTimeout;

  VibeTailscaleStatus _status = const VibeTailscaleStatus();
  VibeTailscaleConfig _config = const VibeTailscaleConfig();
  List<VibeTailscaleTrustedPeer> _trustedPeers = const [];
  List<VibeTailscaleDiscoveredPeer> _discoveredPeers = const [];
  bool _isScanning = false;
  VibeTailscaleTofuRequest? _activeTofuRequest;
  VibeTailscalePkChangedAlert? _activePkChangedAlert;

  bool _initialized = false;
  bool _disposed = false;
  Timer? _scanTimeoutTimer;
  final Set<String> _submittedTofuTraceIds = <String>{};

  bool get isSupported => _bridge.isSupported;
  VibeTailscaleStatus get status => _status;
  VibeTailscaleConfig get config => _config;
  List<VibeTailscaleTrustedPeer> get trustedPeers => _trustedPeers;
  List<VibeTailscaleDiscoveredPeer> get discoveredPeers => _discoveredPeers;
  bool get isScanning => _isScanning;
  VibeTailscaleTofuRequest? get activeTofuRequest => _activeTofuRequest;
  VibeTailscalePkChangedAlert? get activePkChangedAlert =>
      _activePkChangedAlert;

  /// True when local Tailscale is running and reuse policy is not `off`.
  bool get isTailnetActive =>
      _status.running && _config.policy != VibeTailscalePolicy.off;

  /// Normalized set of trusted Tailnet peer IDs for quick device-card lookup.
  Set<String> get trustedPeerIds => {
        for (final peer in _trustedPeers)
          if (trimID(peer.peerId).isNotEmpty) trimID(peer.peerId),
      };

  /// Returns `true` when local Tailscale is active and [peerId] has a locally
  /// pinned Tailscale cache entry.
  bool isPeerTailnetReachable(String peerId) {
    if (!isTailnetActive) return false;
    final normalized = trimID(peerId);
    if (normalized.isEmpty) return false;
    return _trustedPeers.any((p) => trimID(p.peerId) == normalized);
  }

  Future<void> initialize() async {
    if (_initialized || _disposed) return;
    _initialized = true;
    if (!_bridge.isSupported) return;
    _bridge.registerEventHandlers(
      onState: handleStateEvent,
      onTofuConfirm: handleTofuConfirmEvent,
      onPkChanged: handlePkChangedEvent,
    );
    await refresh();
  }

  Future<void> refresh() async {
    if (_disposed || !_bridge.isSupported) return;
    final results = await Future.wait<String>([
      _bridge.getStatusJson(),
      _bridge.getConfigJson(),
      _bridge.getPeersJson(),
    ]);
    if (_disposed) return;

    final statusMap = _decodeJsonMap(results[0]);
    if (statusMap != null && statusMap.isNotEmpty) {
      _status = VibeTailscaleStatus.fromJson(statusMap);
    }

    final configMap = _decodeJsonMap(results[1]);
    if (configMap != null && configMap.isNotEmpty) {
      _config = VibeTailscaleConfig.fromJson(configMap);
    }

    final peersDecoded = _decodeJsonDynamic(results[2]);
    if (peersDecoded != null) {
      _trustedPeers = _parseTrustedPeers(peersDecoded);
    }

    _notify();
  }

  Future<void> updateConfig(VibeTailscaleConfig next) async {
    if (_disposed || !_bridge.isSupported) return;
    final sanitized = next.copyWith(
      listenPort: isValidVibeTailscalePort(next.listenPort)
          ? next.listenPort
          : _config.listenPort,
    );
    _config = sanitized;
    _status = _status.copyWith(
      policy: sanitized.policy,
      listeningPort: sanitized.listenPort,
    );
    _notify();
    await _bridge.setConfigJson(jsonEncode(sanitized.toJson()));
  }

  Future<void> setPolicy(VibeTailscalePolicy policy) =>
      updateConfig(_config.copyWith(policy: policy));

  Future<void> triggerScan() async {
    if (_disposed || !_bridge.isSupported || _isScanning) return;
    _isScanning = true;
    _notify();
    _scanTimeoutTimer?.cancel();
    _scanTimeoutTimer = Timer(_scanFallbackTimeout, () {
      if (!_disposed && _isScanning) {
        _isScanning = false;
        _notify();
      }
    });
    await _bridge.triggerScan();
  }

  Future<void> submitTofuDecision(String traceId, bool accept) async {
    final trimmed = traceId.trim();
    if (trimmed.isEmpty) return;
    if (_submittedTofuTraceIds.contains(trimmed)) {
      if (_activeTofuRequest?.traceId == trimmed) {
        _activeTofuRequest = null;
        _notify();
      }
      return;
    }
    _submittedTofuTraceIds.add(trimmed);
    if (_submittedTofuTraceIds.length > 64) {
      _submittedTofuTraceIds.remove(_submittedTofuTraceIds.first);
    }
    if (_activeTofuRequest?.traceId == trimmed) {
      _activeTofuRequest = null;
      _notify();
    }
    if (!_bridge.isSupported) return;
    await _bridge.submitTofuDecisionJson(
      jsonEncode(<String, dynamic>{
        'trace_id': trimmed,
        'accept': accept,
      }),
    );
    if (accept && !_disposed) {
      await refresh();
    }
  }

  void dismissPkChangedAlert() {
    if (_activePkChangedAlert == null) return;
    _activePkChangedAlert = null;
    _notify();
  }

  Future<void> forgetPeer(String peerId) async {
    final trimmed = peerId.trim();
    if (_disposed || !_bridge.isSupported || trimmed.isEmpty) return;
    await _bridge.forgetPeer(trimmed);
    if (_disposed) return;
    final normalized = trimID(trimmed);
    _trustedPeers = List.unmodifiable(
      _trustedPeers.where(
        (p) => p.peerId != trimmed && trimID(p.peerId) != normalized,
      ),
    );
    _notify();
  }

  Future<void> clearAllTrustedPeers() async {
    if (_disposed || !_bridge.isSupported) return;
    await _bridge.forgetPeer('*');
    if (_disposed) return;
    _trustedPeers = const [];
    _notify();
  }

  @visibleForTesting
  void handleStateEvent(Map<String, dynamic> evt) {
    if (_disposed) return;

    final rawStatus = _coerceMap(evt['status']);
    if (rawStatus != null && rawStatus.isNotEmpty) {
      _status = VibeTailscaleStatus.fromJson(rawStatus);
    }

    final rawConfig = _coerceMap(evt['config']);
    if (rawConfig != null && rawConfig.isNotEmpty) {
      _config = VibeTailscaleConfig.fromJson(rawConfig);
    }

    if (evt.containsKey('trusted_peers')) {
      _trustedPeers = _parseTrustedPeers(evt['trusted_peers']);
    }

    if (evt.containsKey('discovered_peers')) {
      _discoveredPeers = _parseDiscoveredPeers(evt['discovered_peers']);
    }

    if (_isScanning) {
      _isScanning = false;
      _scanTimeoutTimer?.cancel();
      _scanTimeoutTimer = null;
    }

    _notify();
  }

  @visibleForTesting
  void handleTofuConfirmEvent(Map<String, dynamic> evt) {
    if (_disposed) return;
    final req = VibeTailscaleTofuRequest.fromJson(evt);
    if (req.traceId.isEmpty) return;
    _submittedTofuTraceIds.remove(req.traceId);
    _activeTofuRequest = req;
    _notify();
  }

  @visibleForTesting
  void handlePkChangedEvent(Map<String, dynamic> evt) {
    if (_disposed) return;
    final alert = VibeTailscalePkChangedAlert.fromJson(evt);
    if (alert.peerId.isEmpty &&
        alert.expectedFp.isEmpty &&
        alert.observedFp.isEmpty) {
      return;
    }
    _activePkChangedAlert = alert;
    _notify();
  }

  void _notify() {
    if (!_disposed) {
      notifyListeners();
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _scanTimeoutTimer?.cancel();
    _scanTimeoutTimer = null;
    if (_initialized && _bridge.isSupported) {
      _bridge.unregisterEventHandlers();
    }
    super.dispose();
  }
}

// ---------------------------------------------------------------------------
// Resilient JSON parsing helpers
// ---------------------------------------------------------------------------

String _readTrimmedString(dynamic value, {String fallback = ''}) {
  if (value is String) {
    final t = value.trim();
    return t.isEmpty ? fallback : t;
  }
  if (value == null) return fallback;
  final s = value.toString().trim();
  return s.isEmpty ? fallback : s;
}

String _readFirstNonEmpty(List<dynamic> candidates) {
  for (final c in candidates) {
    final s = _readTrimmedString(c);
    if (s.isNotEmpty) return s;
  }
  return '';
}

dynamic _decodeJsonDynamic(String raw) {
  final trimmed = raw.trim();
  if (trimmed.isEmpty) return null;
  try {
    return jsonDecode(trimmed);
  } catch (_) {
    return null;
  }
}

Map<String, dynamic>? _decodeJsonMap(String raw) {
  final decoded = _decodeJsonDynamic(raw);
  return _coerceMap(decoded);
}

Map<String, dynamic>? _coerceMap(dynamic value) {
  if (value is Map<String, dynamic>) return value;
  if (value is Map) {
    return value.map((k, v) => MapEntry(k.toString(), v));
  }
  if (value is String) {
    return _decodeJsonMap(value);
  }
  return null;
}

List<VibeTailscaleTrustedPeer> _parseTrustedPeers(dynamic raw) {
  final decoded = raw is String ? _decodeJsonDynamic(raw) : raw;
  List<dynamic>? list;
  if (decoded is List) {
    list = decoded;
  } else if (decoded is Map) {
    final nested = decoded['peers'];
    if (nested is List) {
      list = nested;
    }
  }
  if (list == null) return const [];
  final out = <VibeTailscaleTrustedPeer>[];
  for (final item in list) {
    final map = _coerceMap(item);
    if (map == null) continue;
    final peer = VibeTailscaleTrustedPeer.fromJson(map);
    if (peer.peerId.isNotEmpty) {
      out.add(peer);
    }
  }
  return List.unmodifiable(out);
}

List<VibeTailscaleDiscoveredPeer> _parseDiscoveredPeers(dynamic raw) {
  final decoded = raw is String ? _decodeJsonDynamic(raw) : raw;
  if (decoded is! List) return const [];
  final out = <VibeTailscaleDiscoveredPeer>[];
  for (final item in decoded) {
    final map = _coerceMap(item);
    if (map == null) continue;
    final peer = VibeTailscaleDiscoveredPeer.fromJson(map);
    if (peer.peerId.isNotEmpty || peer.tailscaleIp.isNotEmpty) {
      out.add(peer);
    }
  }
  return List.unmodifiable(out);
}
