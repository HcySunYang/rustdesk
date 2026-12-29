import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_hbb/common.dart';
import 'package:flutter_hbb/common/formatter/id_formatter.dart';
import 'package:flutter_hbb/common/vibe_auth_service.dart';
import 'package:flutter_hbb/common/vibe_glass/vibe_glass_widgets.dart';
import 'package:flutter_hbb/common/vibe_l10n/vibe_l10n.dart';
import 'package:flutter_hbb/consts.dart';
import 'package:flutter_hbb/models/peer_model.dart';
import 'package:flutter_hbb/models/platform_model.dart';
import 'package:flutter_hbb/utils/http_service.dart' as http;
import 'package:get/get.dart';

/// Indicates which source determined a device's current online state.
enum VibePresenceSource {
  vrApi,
  hbbs,
  unknown,
}

/// Unified, telemetry-honest view model for a device shown on the macOS
/// Starport Workbench ("我的设备").
///
/// Only holds real data from `/api/vr/devices`, Address Book, Favorites, and
/// Recent peers — never fabricated latency, resolution, or FPS values.
class VibeDeviceItem {
  const VibeDeviceItem({
    required this.id,
    this.alias = '',
    this.hostname = '',
    this.username = '',
    this.platform = '',
    this.os = '',
    this.cpu = '',
    this.memory = '',
    this.version = '',
    this.tags = const [],
    this.inAddressBook = false,
    this.isFavorite = false,
    this.isRecent = false,
    this.isSelf = false,
    this.online = false,
    this.lastHeartbeatAt = 0,
    this.activeConns = const [],
    this.presenceSource = VibePresenceSource.unknown,
    this.vrApiBacked = false,
  });

  final String id;
  final String alias;
  final String hostname;
  final String username;
  final String platform;
  final String os;
  final String cpu;
  final String memory;
  final String version;
  final List<String> tags;
  final bool inAddressBook;
  final bool isFavorite;
  final bool isRecent;
  final bool isSelf;
  final bool online;
  final int lastHeartbeatAt;
  final List<String> activeConns;
  final VibePresenceSource presenceSource;
  final bool vrApiBacked;

  int get activeConnCount => activeConns.length;

  /// Primary display label: alias > hostname > formatted peer ID.
  String get displayTitle {
    final trimmedAlias = alias.trim();
    if (trimmedAlias.isNotEmpty) return trimmedAlias;
    final trimmedHost = hostname.trim();
    if (trimmedHost.isNotEmpty) return trimmedHost;
    return formatID(id);
  }

  /// Concise real hardware/platform pill (never fabricated).
  String get hardwareBadge {
    final rawCpu = cpu.trim();
    if (rawCpu.isNotEmpty) {
      final appleChip = RegExp(r'Apple\s+M\d+(?:\s+(?:Pro|Max|Ultra))?',
              caseSensitive: false)
          .firstMatch(rawCpu);
      if (appleChip != null) {
        return appleChip.group(0)!;
      }
      if (rawCpu.length <= 20) return rawCpu;
    }
    final trimmedPlatform = platform.trim();
    if (trimmedPlatform.isNotEmpty) return trimmedPlatform;
    return '';
  }

  static final RegExp _redundantMacOsPrefix =
      RegExp(r'^macos\s*/\s*(?=mac\s*os\b)', caseSensitive: false);
  static final RegExp _macOsCasePattern =
      RegExp(r'\bmac\s*os\b', caseSensitive: false);

  /// Real metadata summary line combining only non-empty observed fields,
  /// cleaning redundant raw platform prefixes such as `macos / MacOS 15.7.9`.
  String get metadataLine {
    final parts = <String>[];
    var cleanedOs = os.trim();
    final trimmedMem = memory.trim();
    final trimmedPlatform = platform.trim();
    if (cleanedOs.isNotEmpty) {
      cleanedOs = cleanedOs.replaceFirst(_redundantMacOsPrefix, '');
      cleanedOs = cleanedOs.replaceAll(_macOsCasePattern, 'macOS');
      parts.add(cleanedOs);
    } else if (trimmedPlatform.isNotEmpty &&
        trimmedPlatform != hardwareBadge) {
      parts.add(trimmedPlatform.replaceAll(_macOsCasePattern, 'macOS'));
    }
    if (trimmedMem.isNotEmpty) {
      parts.add(trimmedMem);
    }
    parts.add('ID ${formatID(id)}');
    return parts.join(' · ');
  }

  /// Human-readable relative activity time computed from `server_time`.
  String heartbeatLabel(int serverTimeSeconds, [VibeStrings? l10n]) {
    if (lastHeartbeatAt <= 0 || serverTimeSeconds <= 0) {
      return '';
    }
    final s = l10n ?? VibeL10n.current;
    final delta = serverTimeSeconds - lastHeartbeatAt;
    if (delta <= 60) {
      return s.deviceActiveJustNow;
    }
    if (delta < 3600) {
      final mins = (delta / 60).floor();
      return s.deviceActiveMinutesAgo(mins);
    }
    if (delta < 86400) {
      final hours = (delta / 3600).floor();
      return s.deviceActiveHoursAgo(hours);
    }
    final days = (delta / 86400).floor();
    return s.deviceActiveDaysAgo(days);
  }

  /// Best-effort Apple form factor derived strictly from real device strings.
  VibeDeviceFormFactor get formFactor {
    final combined =
        '${alias.toLowerCase()} ${hostname.toLowerCase()} ${platform.toLowerCase()} ${os.toLowerCase()}';
    if (combined.contains('iphone') ||
        combined.contains('ipad') ||
        combined.contains('ios')) {
      return VibeDeviceFormFactor.mobile;
    }
    if (combined.contains('studio') ||
        combined.contains('mini') ||
        combined.contains('imac') ||
        combined.contains('mac pro')) {
      return VibeDeviceFormFactor.desktop;
    }
    if (combined.contains('macbook') ||
        combined.contains('macos') ||
        combined.contains('mac os') ||
        combined.contains('darwin')) {
      return VibeDeviceFormFactor.laptop;
    }
    return VibeDeviceFormFactor.other;
  }

  factory VibeDeviceItem.fromVrApiJson(Map<String, dynamic> json) {
    final rawId = trimID((json['id'] ?? '').toString());
    final rawTags = json['tags'];
    final tags = rawTags is List
        ? rawTags
            .map((e) => e.toString().trim())
            .where((e) => e.isNotEmpty)
            .toList(growable: false)
        : const <String>[];

    final rawConns = json['active_conns'];
    final List<String> activeConns;
    if (rawConns is List) {
      activeConns = rawConns
          .map((e) => e.toString())
          .where((e) => e.isNotEmpty)
          .toList(growable: false);
    } else if (rawConns is int && rawConns > 0) {
      activeConns = List<String>.generate(rawConns, (i) => 'conn_$i');
    } else {
      activeConns = const [];
    }

    final rawHb = json['last_heartbeat_at'];
    final lastHeartbeatAt = rawHb is num
        ? rawHb.toInt()
        : int.tryParse(rawHb?.toString() ?? '') ?? 0;

    final online = json['online'] == true;

    return VibeDeviceItem(
      id: rawId,
      alias: (json['alias'] ?? '').toString(),
      hostname: (json['hostname'] ?? '').toString(),
      username: (json['username'] ?? '').toString(),
      platform: (json['platform'] ?? '').toString(),
      os: (json['os'] ?? '').toString(),
      cpu: (json['cpu'] ?? '').toString(),
      memory: (json['memory'] ?? '').toString(),
      version: (json['version'] ?? '').toString(),
      tags: tags,
      inAddressBook: json['in_address_book'] == true,
      online: online,
      lastHeartbeatAt: lastHeartbeatAt,
      activeConns: activeConns,
      presenceSource: VibePresenceSource.vrApi,
      vrApiBacked: true,
    );
  }
}

/// Lightweight release hint piggybacked onto `GET <apiServer>/api/vr/devices`.
@immutable
class VibeReleaseHint {
  const VibeReleaseHint({
    required this.version,
    required this.buildNumber,
  });

  final String version;
  final int buildNumber;

  static VibeReleaseHint? tryParseJson(dynamic raw) {
    if (raw is! Map) return null;
    final version = (raw['version'] ?? '').toString().trim();
    if (version.isEmpty) return null;
    final rawBuild = raw['build_number'] ?? raw['buildNumber'] ?? 0;
    final buildNumber = rawBuild is num
        ? rawBuild.toInt()
        : int.tryParse(rawBuild.toString()) ?? 0;
    if (buildNumber < 0) return null;
    return VibeReleaseHint(version: version, buildNumber: buildNumber);
  }

  @override
  bool operator ==(Object other) {
    return other is VibeReleaseHint &&
        other.version == version &&
        other.buildNumber == buildNumber;
  }

  @override
  int get hashCode => Object.hash(version, buildNumber);
}

/// Parsed response for `GET <apiServer>/api/vr/devices`.
class VrDevicesResponse {
  const VrDevicesResponse({
    required this.devices,
    required this.ttlSeconds,
    required this.serverTime,
    this.latestRelease,
  });

  final List<VibeDeviceItem> devices;
  final int ttlSeconds;
  final int serverTime;
  final VibeReleaseHint? latestRelease;

  static VrDevicesResponse? tryParseJson(String body) {
    if (body.trim().isEmpty) return null;
    try {
      final decoded = jsonDecode(body);
      if (decoded is! Map<String, dynamic>) return null;
      final rawDevices = decoded['devices'];
      if (rawDevices is! List) return null;

      final devices = <VibeDeviceItem>[];
      for (final entry in rawDevices) {
        if (entry is Map) {
          final map = Map<String, dynamic>.from(entry);
          final item = VibeDeviceItem.fromVrApiJson(map);
          if (item.id.isNotEmpty) {
            devices.add(item);
          }
        }
      }

      final rawTtl = decoded['ttl_seconds'];
      final ttlSeconds = rawTtl is num
          ? rawTtl.toInt()
          : int.tryParse(rawTtl?.toString() ?? '') ?? 0;
      final rawServerTime = decoded['server_time'];
      final serverTime = rawServerTime is num
          ? rawServerTime.toInt()
          : int.tryParse(rawServerTime?.toString() ?? '') ?? 0;
      final latestRelease =
          VibeReleaseHint.tryParseJson(decoded['latest_release']);

      return VrDevicesResponse(
        devices: devices,
        ttlSeconds: ttlSeconds,
        serverTime: serverTime,
        latestRelease: latestRelease,
      );
    } catch (_) {
      return null;
    }
  }
}

/// Pure device-list merger enforcing VibeRemote's deduplication, metadata
/// precedence, and WSS `vr/api` presence protection rules.
class VibeDevicesMerger {
  const VibeDevicesMerger._();

  static List<VibeDeviceItem> merge({
    required List<VibeDeviceItem> vrApiDevices,
    required List<Peer> abPeers,
    required List<Peer> favPeers,
    required List<Peer> recentPeers,
    required String myId,
    required bool wssEnabled,
    required bool vrApiActive,
    required Set<String> hbbsOnlineIds,
    required Set<String> hbbsOfflineIds,
  }) {
    final normalizedMyId = trimID(myId);
    final builders = <String, _DeviceAccumulator>{};

    _DeviceAccumulator ensure(String rawId) {
      final id = trimID(rawId);
      return builders.putIfAbsent(id, () => _DeviceAccumulator(id));
    }

    for (final dev in vrApiDevices) {
      final id = trimID(dev.id);
      if (id.isEmpty) continue;
      final acc = ensure(id);
      acc.vrApiBacked = true;
      acc.vrApiOnline = dev.online;
      acc.inAddressBook = acc.inAddressBook || dev.inAddressBook;
      acc.takePrimaryMetadata(
        alias: dev.alias,
        hostname: dev.hostname,
        username: dev.username,
        platform: dev.platform,
        tags: dev.tags,
      );
      if (dev.os.isNotEmpty) acc.os = dev.os;
      if (dev.cpu.isNotEmpty) acc.cpu = dev.cpu;
      if (dev.memory.isNotEmpty) acc.memory = dev.memory;
      if (dev.version.isNotEmpty) acc.version = dev.version;
      if (dev.lastHeartbeatAt > acc.lastHeartbeatAt) {
        acc.lastHeartbeatAt = dev.lastHeartbeatAt;
      }
      if (dev.activeConns.isNotEmpty) {
        acc.activeConns = dev.activeConns;
      }
    }

    for (final peer in abPeers) {
      final id = trimID(peer.id);
      if (id.isEmpty) continue;
      final acc = ensure(id);
      acc.inAddressBook = true;
      acc.takeFallbackMetadata(peer);
      acc.peerOnline = acc.peerOnline || peer.online;
    }

    for (final peer in favPeers) {
      final id = trimID(peer.id);
      if (id.isEmpty) continue;
      final acc = ensure(id);
      acc.isFavorite = true;
      acc.takeFallbackMetadata(peer);
      acc.peerOnline = acc.peerOnline || peer.online;
    }

    for (final peer in recentPeers) {
      final id = trimID(peer.id);
      if (id.isEmpty) continue;
      final acc = ensure(id);
      acc.isRecent = true;
      acc.takeFallbackMetadata(peer);
      acc.peerOnline = acc.peerOnline || peer.online;
    }

    final merged = <VibeDeviceItem>[];
    for (final acc in builders.values) {
      // Never list the local machine itself as a connectable remote device
      // (its own ID & status are already shown in the left sidebar).
      if (normalizedMyId.isNotEmpty && acc.id == normalizedMyId) {
        continue;
      }
      final (online, presenceSource) = _resolvePresence(
        acc: acc,
        wssEnabled: wssEnabled,
        vrApiActive: vrApiActive,
        hbbsOnlineIds: hbbsOnlineIds,
        hbbsOfflineIds: hbbsOfflineIds,
      );

      merged.add(VibeDeviceItem(
        id: acc.id,
        alias: acc.alias,
        hostname: acc.hostname,
        username: acc.username,
        platform: acc.platform,
        os: acc.os,
        cpu: acc.cpu,
        memory: acc.memory,
        version: acc.version,
        tags: List<String>.unmodifiable(acc.tags),
        inAddressBook: acc.inAddressBook,
        isFavorite: acc.isFavorite,
        isRecent: acc.isRecent,
        isSelf: false,
        online: online,
        lastHeartbeatAt: acc.lastHeartbeatAt,
        activeConns: List<String>.unmodifiable(acc.activeConns),
        presenceSource: presenceSource,
        vrApiBacked: acc.vrApiBacked,
      ));
    }

    merged.sort((a, b) {
      // Keep remote target Macs ahead of self so Cmd+1..9 map to remote targets first.
      if (a.isSelf != b.isSelf) return a.isSelf ? 1 : -1;
      final aPinned = a.inAddressBook || a.isFavorite;
      final bPinned = b.inAddressBook || b.isFavorite;
      if (aPinned != bPinned) return aPinned ? -1 : 1;
      if (a.online != b.online) return a.online ? -1 : 1;
      final titleCmp =
          a.displayTitle.toLowerCase().compareTo(b.displayTitle.toLowerCase());
      if (titleCmp != 0) return titleCmp;
      return a.id.compareTo(b.id);
    });

    return merged;
  }

  static (bool, VibePresenceSource) _resolvePresence({
    required _DeviceAccumulator acc,
    required bool wssEnabled,
    required bool vrApiActive,
    required Set<String> hbbsOnlineIds,
    required Set<String> hbbsOfflineIds,
  }) {
    // Mandatory WSS Presence Rule:
    // Open-source `hbbs` does not answer WS online queries and times out as
    // offline. When WSS is enabled and `vr/api` presence is active, `vr/api`
    // is authoritative for backed devices and `hbbs` offline callbacks MUST
    // NEVER overwrite them.
    if (wssEnabled && vrApiActive) {
      if (acc.vrApiBacked) {
        return (acc.vrApiOnline, VibePresenceSource.vrApi);
      }
      return (false, VibePresenceSource.unknown);
    }

    if (!wssEnabled) {
      if (hbbsOnlineIds.contains(acc.id)) {
        return (true, VibePresenceSource.hbbs);
      }
      if (hbbsOfflineIds.contains(acc.id)) {
        return (false, VibePresenceSource.hbbs);
      }
      if (acc.vrApiBacked) {
        return (acc.vrApiOnline, VibePresenceSource.vrApi);
      }
      return (
        acc.peerOnline,
        acc.peerOnline ? VibePresenceSource.hbbs : VibePresenceSource.unknown,
      );
    }

    // WSS enabled but `vr/api` is not active (e.g. signed out): preserve any
    // explicit online signal while avoiding aggressive offline clobbering.
    if (hbbsOnlineIds.contains(acc.id)) {
      return (true, VibePresenceSource.hbbs);
    }
    if (hbbsOfflineIds.contains(acc.id)) {
      return (false, VibePresenceSource.hbbs);
    }
    return (
      acc.peerOnline,
      acc.peerOnline ? VibePresenceSource.hbbs : VibePresenceSource.unknown,
    );
  }
}

class _DeviceAccumulator {
  _DeviceAccumulator(this.id);

  final String id;
  String alias = '';
  String hostname = '';
  String username = '';
  String platform = '';
  String os = '';
  String cpu = '';
  String memory = '';
  String version = '';
  final List<String> tags = <String>[];
  bool inAddressBook = false;
  bool isFavorite = false;
  bool isRecent = false;
  bool vrApiBacked = false;
  bool vrApiOnline = false;
  bool peerOnline = false;
  int lastHeartbeatAt = 0;
  List<String> activeConns = const [];

  void takePrimaryMetadata({
    required String alias,
    required String hostname,
    required String username,
    required String platform,
    required List<String> tags,
  }) {
    if (alias.trim().isNotEmpty) this.alias = alias.trim();
    if (hostname.trim().isNotEmpty) this.hostname = hostname.trim();
    if (username.trim().isNotEmpty) this.username = username.trim();
    if (platform.trim().isNotEmpty) this.platform = platform.trim();
    for (final tag in tags) {
      if (tag.isNotEmpty && !this.tags.contains(tag)) {
        this.tags.add(tag);
      }
    }
  }

  void takeFallbackMetadata(Peer peer) {
    if (alias.isEmpty && peer.alias.trim().isNotEmpty) {
      alias = peer.alias.trim();
    }
    if (hostname.isEmpty && peer.hostname.trim().isNotEmpty) {
      hostname = peer.hostname.trim();
    }
    if (username.isEmpty && peer.username.trim().isNotEmpty) {
      username = peer.username.trim();
    }
    if (platform.isEmpty && peer.platform.trim().isNotEmpty) {
      platform = peer.platform.trim();
    }
    for (final rawTag in peer.tags) {
      final tag = rawTag.toString().trim();
      if (tag.isNotEmpty && !tags.contains(tag)) {
        tags.add(tag);
      }
    }
  }
}

/// Sanitizes dynamically configured rendezvous/API server strings into a
/// clean `host` or `host:port` display string (stripping schemes, userinfo,
/// and paths). Never hardcodes real domains or IPs.
String sanitizeGatewayHost(
  String rawRendezvous,
  String rawApiServer, {
  VibeStrings? l10n,
}) {
  String extractHostPort(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return '';
    final candidate =
        trimmed.contains('://') ? trimmed : 'https://$trimmed';
    final uri = Uri.tryParse(candidate);
    if (uri != null && uri.host.isNotEmpty) {
      final hasExplicitPort = uri.hasPort &&
          !(uri.scheme == 'https' && uri.port == 443) &&
          !(uri.scheme == 'http' && uri.port == 80);
      return hasExplicitPort ? '${uri.host}:${uri.port}' : uri.host;
    }
    return '';
  }

  final fromRendezvous = extractHostPort(rawRendezvous);
  if (fromRendezvous.isNotEmpty) return fromRendezvous;
  final fromApi = extractHostPort(rawApiServer);
  if (fromApi.isNotEmpty) return fromApi;
  return (l10n ?? VibeL10n.current).gatewayNotConfigured;
}

/// Raised by a `vr/api` fetcher when the server rejects the bearer token
/// (`HTTP 401`), signaling that cached `vr/api` presence must be cleared.
class VrDevicesUnauthorizedException implements Exception {
  const VrDevicesUnauthorizedException();
}

typedef VrDevicesFetcher = Future<VrDevicesResponse?> Function();
typedef HbbsOnlineQuerier = Future<void> Function(List<String> ids);

/// Reactive controller managing the merged macOS device feed and presence
/// updates from `vr/api` + Address Book + Favorites + Recent peers.
class VibeDevicesController extends ChangeNotifier {
  VibeDevicesController({
    required VrDevicesFetcher fetchVrDevices,
    required HbbsOnlineQuerier queryHbbsOnlines,
    required VoidCallback loadLocalPeers,
    required Future<bool> Function() getWssEnabled,
    required bool Function() getIsLoggedIn,
    bool Function()? getHasAccessToken,
    required String Function() getMyId,
    Future<String> Function()? resolveMyId,
    required List<Peer> Function() getAbPeers,
    required List<Peer> Function() getFavPeers,
    required List<Peer> Function() getRecentPeers,
    VoidCallback? onUnauthorized,
    ValueChanged<VibeReleaseHint>? onReleaseHint,
    this.refreshInterval = const Duration(seconds: 12),
  })  : _fetchVrDevices = fetchVrDevices,
        _queryHbbsOnlines = queryHbbsOnlines,
        _loadLocalPeers = loadLocalPeers,
        _getWssEnabled = getWssEnabled,
        _getIsLoggedIn = getIsLoggedIn,
        _getHasAccessToken = getHasAccessToken ?? _alwaysHasToken,
        _getMyId = getMyId,
        _resolveMyId = resolveMyId,
        _getAbPeers = getAbPeers,
        _getFavPeers = getFavPeers,
        _getRecentPeers = getRecentPeers,
        _onUnauthorized = onUnauthorized,
        _onReleaseHint = onReleaseHint;

  static bool _alwaysHasToken() => true;

  /// Creates a production controller wired to RustDesk's existing `gFFI`,
  /// `bind`, and `http_service`.
  factory VibeDevicesController.live({
    VoidCallback? onUnauthorized,
    ValueChanged<VibeReleaseHint>? onReleaseHint,
  }) {
    return VibeDevicesController(
      fetchVrDevices: _fetchLiveVrDevices,
      queryHbbsOnlines: (ids) => bind.queryOnlines(ids: ids),
      loadLocalPeers: () {
        bind.mainLoadRecentPeers();
        bind.mainLoadFavPeers();
      },
      getWssEnabled: () async => option2bool(
        kOptionAllowWebSocket,
        await bind.mainGetOption(key: kOptionAllowWebSocket),
      ),
      getIsLoggedIn: () => gFFI.userModel.isLogin,
      getHasAccessToken: () =>
          bind.mainGetLocalOption(key: 'access_token').trim().isNotEmpty,
      getMyId: () => gFFI.serverModel.serverId.text,
      resolveMyId: () => bind.mainGetMyId(),
      getAbPeers: () => List<Peer>.from(gFFI.abModel.currentAbPeers),
      getFavPeers: () => List<Peer>.from(gFFI.favoritePeersModel.peers),
      getRecentPeers: () => List<Peer>.from(gFFI.recentPeersModel.peers),
      onUnauthorized: onUnauthorized,
      onReleaseHint: onReleaseHint,
    );
  }

  static const String _listenerKey = 'vibe_home_devices';
  static const String _cbQueryOnlines = 'callback_query_onlines';

  final VrDevicesFetcher _fetchVrDevices;
  final HbbsOnlineQuerier _queryHbbsOnlines;
  final VoidCallback _loadLocalPeers;
  final Future<bool> Function() _getWssEnabled;
  final bool Function() _getIsLoggedIn;
  final bool Function() _getHasAccessToken;
  final String Function() _getMyId;
  final Future<String> Function()? _resolveMyId;
  final List<Peer> Function() _getAbPeers;
  final List<Peer> Function() _getFavPeers;
  final List<Peer> Function() _getRecentPeers;
  final VoidCallback? _onUnauthorized;
  final ValueChanged<VibeReleaseHint>? _onReleaseHint;
  final Duration refreshInterval;

  List<VibeDeviceItem> _devices = const [];
  List<VibeDeviceItem> _vrApiDevices = const [];
  VibeReleaseHint? _latestReleaseHint;
  final Set<String> _hbbsOnlineIds = <String>{};
  final Set<String> _hbbsOfflineIds = <String>{};

  String _resolvedMyId = '';
  int _serverTime = 0;
  bool _wssEnabled = false;
  bool _vrApiActive = false;
  bool _isRefreshing = false;
  bool _hasLoadedOnce = false;
  bool _disposed = false;
  bool _liveBindingsAttached = false;
  Future<void>? _inFlightRefresh;

  Timer? _refreshTimer;
  Worker? _userWorker;

  List<VibeDeviceItem> get devices => _devices;
  VibeReleaseHint? get latestReleaseHint => _latestReleaseHint;
  int get serverTime => _serverTime;
  bool get wssEnabled => _wssEnabled;
  bool get vrApiActive => _vrApiActive;
  bool get isRefreshing => _isRefreshing;
  bool get hasLoadedOnce => _hasLoadedOnce;
  int get onlineCount => _devices.where((d) => d.online).length;

  /// Whether `hbbs` online probing (`bind.queryOnlines`) is allowed right now.
  ///
  /// Strictly `false` when WSS is enabled and `vr/api` presence is active.
  bool get shouldQueryHbbsOnlines => !(_wssEnabled && _vrApiActive);

  static Future<VrDevicesResponse?> _fetchLiveVrDevices() async {
    if (!gFFI.userModel.isLogin) return null;
    if (bind.mainGetLocalOption(key: 'access_token').trim().isEmpty) {
      return null;
    }
    final base = await VibeAuthService.resolveLiveApiBaseUrl();
    if (base.isEmpty) return null;
    final uri = Uri.tryParse('$base/api/vr/devices');
    if (uri == null) return null;
    try {
      final resp = await http.get(uri, headers: getHttpHeaders());
      if (resp.statusCode == 401) {
        throw const VrDevicesUnauthorizedException();
      }
      if (resp.statusCode != 200) return null;
      return VrDevicesResponse.tryParseJson(decode_http_response(resp));
    } on VrDevicesUnauthorizedException {
      rethrow;
    } catch (e) {
      debugPrint('Failed to fetch /api/vr/devices: $e');
      return null;
    }
  }

  /// Attaches live RustDesk event & model listeners and starts periodic sync.
  void attachLiveRuntime() {
    if (_liveBindingsAttached || _disposed) return;
    _liveBindingsAttached = true;

    gFFI.recentPeersModel.addListener(_onLocalPeersUpdated);
    gFFI.favoritePeersModel.addListener(_onLocalPeersUpdated);
    gFFI.abModel.addPeerUpdateListener(_listenerKey, _onLocalPeersUpdated);
    platformFFI.registerEventHandler(_cbQueryOnlines, _listenerKey,
        (evt) async {
      handleHbbsOnlineCallback(evt);
    });
    _userWorker = ever<String>(gFFI.userModel.userName, (_) {
      if (_disposed) return;
      if (!gFFI.userModel.isLogin) {
        _vrApiDevices = const [];
        _vrApiActive = false;
        _serverTime = 0;
        recompute();
      } else if (_getHasAccessToken()) {
        // Only refresh once `access_token` has been persisted. Upstream
        // `login.dart` sets `userName` inside `UserModel.login()` before
        // persisting `access_token` and invoking `UserModel.updateOtherModels()`.
        refresh();
      }
    });

    _refreshTimer = Timer.periodic(refreshInterval, (_) {
      if (!_disposed) {
        refresh(quiet: true);
      }
    });
  }

  void _onLocalPeersUpdated() {
    if (_disposed) return;
    recompute();
    if (_getIsLoggedIn() &&
        _getHasAccessToken() &&
        !_vrApiActive &&
        _inFlightRefresh == null) {
      refresh(quiet: true);
    }
  }

  /// Refreshes local peers, WSS setting, `vr/api` device presence, and
  /// (when permitted) `hbbs` online status.
  ///
  /// Concurrent calls coalesce onto the single in-flight future so proxied
  /// Rust HTTP (`ASYNC_HTTP_STATUS`, keyed by URL) cannot collide.
  Future<void> refresh({bool quiet = false}) {
    if (_disposed) return Future.value();
    final existing = _inFlightRefresh;
    if (existing != null) {
      if (!quiet && !_isRefreshing) {
        _isRefreshing = true;
        notifyListeners();
      }
      return existing;
    }
    final future = _runRefresh(quiet: quiet);
    _inFlightRefresh = future;
    future.whenComplete(() {
      if (identical(_inFlightRefresh, future)) {
        _inFlightRefresh = null;
      }
    });
    return future;
  }

  Future<void> _runRefresh({required bool quiet}) async {
    if (_disposed) return;
    if (!quiet) {
      _isRefreshing = true;
      notifyListeners();
    }
    try {
      _loadLocalPeers();
      if (_resolveMyId != null &&
          _resolvedMyId.isEmpty &&
          !_isNumericDeviceId(_getMyId())) {
        try {
          final fetched = trimID(await _resolveMyId!());
          if (fetched.isNotEmpty) {
            _resolvedMyId = fetched;
          }
        } catch (_) {}
        if (_disposed) return;
      }
      _wssEnabled = await _getWssEnabled();
      if (_disposed) return;

      if (_getIsLoggedIn()) {
        if (_getHasAccessToken()) {
          try {
            final vrResp = await _fetchVrDevices();
            if (_disposed) return;
            if (!_getIsLoggedIn() || !_getHasAccessToken()) {
              _vrApiDevices = const [];
              _serverTime = 0;
              _vrApiActive = false;
            } else if (vrResp != null) {
              _vrApiDevices = vrResp.devices;
              _serverTime = vrResp.serverTime;
              _vrApiActive = true;
              final hint = vrResp.latestRelease;
              if (hint != null) {
                _latestReleaseHint = hint;
                _onReleaseHint?.call(hint);
              }
            }
          } on VrDevicesUnauthorizedException {
            if (_disposed) return;
            _vrApiDevices = const [];
            _serverTime = 0;
            _vrApiActive = false;
            _onUnauthorized?.call();
          }
        }
      } else {
        _vrApiDevices = const [];
        _serverTime = 0;
        _vrApiActive = false;
      }

      recompute(notify: false);

      if (shouldQueryHbbsOnlines && _devices.isNotEmpty) {
        final ids = _devices
            .map((d) => d.id)
            .where((id) => id.isNotEmpty)
            .toList(growable: false);
        if (ids.isNotEmpty) {
          try {
            await _queryHbbsOnlines(ids);
          } catch (e) {
            debugPrint('Failed to query hbbs onlines: $e');
          }
        }
      }
    } finally {
      if (!_disposed) {
        _hasLoadedOnce = true;
        _isRefreshing = false;
        notifyListeners();
      }
    }
  }

  /// Applies an incoming `callback_query_onlines` event from RustDesk core.
  ///
  /// When `wssEnabled && vrApiActive`, `vr/api`-backed devices are strictly
  /// protected against `hbbs` offline updates.
  void handleHbbsOnlineCallback(Map<String, dynamic> evt) {
    if (_disposed) return;

    final onlinesRaw = (evt['onlines'] ?? '').toString();
    final offlinesRaw = (evt['offlines'] ?? '').toString();

    for (final raw in onlinesRaw.split(',')) {
      final id = trimID(raw);
      if (id.isNotEmpty) {
        _hbbsOnlineIds.add(id);
        _hbbsOfflineIds.remove(id);
      }
    }

    // When WSS + vr/api presence is active, drop incoming hbbs offline events
    // so open-source hbbs WS timeouts never clobber online devices.
    if (!(_wssEnabled && _vrApiActive)) {
      for (final raw in offlinesRaw.split(',')) {
        final id = trimID(raw);
        if (id.isNotEmpty) {
          _hbbsOfflineIds.add(id);
          _hbbsOnlineIds.remove(id);
        }
      }
    }

    recompute();
  }

  static bool _isNumericDeviceId(String raw) {
    final cleaned = trimID(raw);
    return cleaned.isNotEmpty && RegExp(r'^\d+$').hasMatch(cleaned);
  }

  String get _effectiveMyId {
    final live = _getMyId();
    if (_isNumericDeviceId(live)) return live;
    if (_resolvedMyId.isNotEmpty) return _resolvedMyId;
    return live;
  }

  /// Re-runs pure merging over all currently cached device sources.
  void recompute({bool notify = true}) {
    if (_disposed) return;
    _devices = VibeDevicesMerger.merge(
      vrApiDevices: _vrApiDevices,
      abPeers: _getAbPeers(),
      favPeers: _getFavPeers(),
      recentPeers: _getRecentPeers(),
      myId: _effectiveMyId,
      wssEnabled: _wssEnabled,
      vrApiActive: _vrApiActive,
      hbbsOnlineIds: _hbbsOnlineIds,
      hbbsOfflineIds: _hbbsOfflineIds,
    );
    if (notify) {
      notifyListeners();
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _refreshTimer?.cancel();
    _userWorker?.dispose();
    if (_liveBindingsAttached) {
      gFFI.recentPeersModel.removeListener(_onLocalPeersUpdated);
      gFFI.favoritePeersModel.removeListener(_onLocalPeersUpdated);
      gFFI.abModel.removePeerUpdateListener(_listenerKey);
      platformFFI.unregisterEventHandler(_cbQueryOnlines, _listenerKey);
    }
    super.dispose();
  }
}
