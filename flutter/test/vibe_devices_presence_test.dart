import 'dart:async';
import 'dart:convert';

import 'package:flutter_hbb/common/vibe_devices_controller.dart';
import 'package:flutter_hbb/common/vibe_l10n/vibe_l10n.dart';
import 'package:flutter_hbb/common/vibe_tray_menu_state.dart';
import 'package:flutter_hbb/mobile/pages/vibe_ios_home_page.dart';
import 'package:flutter_hbb/models/peer_model.dart';
import 'package:flutter_hbb/models/state_model.dart';
import 'package:flutter_test/flutter_test.dart';

Peer _makePeer({
  required String id,
  String alias = '',
  String hostname = '',
  String username = '',
  String platform = '',
  List<dynamic> tags = const [],
  bool online = false,
}) {
  final peer = Peer(
    id: id,
    hash: '',
    password: '',
    username: username,
    hostname: hostname,
    platform: platform,
    alias: alias,
    tags: tags,
    forceAlwaysRelay: false,
    rdpPort: '',
    rdpUsername: '',
    loginName: '',
    device_group_name: '',
    note: '',
  );
  peer.online = online;
  return peer;
}

void main() {
  group('VrDevicesResponse parsing', () {
    test('parses /api/vr/devices payload accurately', () {
      final raw = jsonEncode({
        'devices': [
          {
            'id': '111 222 333',
            'in_address_book': true,
            'online': true,
            'last_heartbeat_at': 1700000050,
            'active_conns': ['conn-a', 'conn-b'],
            'alias': '公司 MacBook Pro',
            'hostname': 'corp-mbp.local',
            'username': 'devuser',
            'platform': 'Mac OS',
            'os': 'macOS 15.3',
            'cpu': 'Apple M3 Max (16 cores)',
            'memory': '64 GB',
            'version': '1.5.3',
            'tags': ['office', 'primary'],
          },
          {
            'id': '444555666',
            'in_address_book': false,
            'online': false,
            'last_heartbeat_at': 1699999000,
            'active_conns': [],
            'alias': '',
            'hostname': 'home-studio.local',
            'username': 'home',
            'platform': 'Mac OS',
            'os': 'macOS 15.2',
            'cpu': 'Apple M2 Ultra',
            'memory': '128 GB',
            'version': '1.5.3',
            'tags': [],
          },
        ],
        'ttl_seconds': 90,
        'server_time': 1700000080,
      });

      final parsed = VrDevicesResponse.tryParseJson(raw);
      expect(parsed, isNotNull);
      expect(parsed!.ttlSeconds, 90);
      expect(parsed.serverTime, 1700000080);
      expect(parsed.devices, hasLength(2));

      final corp = parsed.devices[0];
      expect(corp.id, '111222333');
      expect(corp.inAddressBook, isTrue);
      expect(corp.online, isTrue);
      expect(corp.lastHeartbeatAt, 1700000050);
      expect(corp.activeConnCount, 2);
      expect(corp.displayTitle, '公司 MacBook Pro');
      expect(corp.hardwareBadge, 'Apple M3 Max');
      expect(corp.tags, ['office', 'primary']);
      expect(corp.heartbeatLabel(parsed.serverTime), '刚刚活跃');
      expect(corp.presenceSource, VibePresenceSource.vrApi);

      final home = parsed.devices[1];
      expect(home.id, '444555666');
      expect(home.inAddressBook, isFalse);
      expect(home.online, isFalse);
      expect(home.displayTitle, 'home-studio.local');
      expect(home.hardwareBadge, 'Apple M2 Ultra');
      expect(home.heartbeatLabel(parsed.serverTime), '18 分钟前活跃');
    });

    test('never fabricates latency, resolution, or fps before connecting', () {
      final item = VibeDeviceItem.fromVrApiJson({
        'id': '111222333',
        'in_address_book': true,
        'online': true,
        'last_heartbeat_at': 1700000050,
        'active_conns': [],
        'alias': '公司 MacBook Pro',
        'hostname': 'corp-mbp',
        'username': 'dev',
        'platform': 'Mac OS',
        'os': 'macOS 15.3',
        'cpu': 'Apple M3 Max',
        'memory': '64 GB',
        'version': '1.5.3',
        'tags': [],
      });

      final renderedFields = [
        item.displayTitle,
        item.hardwareBadge,
        item.metadataLine,
        item.heartbeatLabel(1700000080),
      ].join(' ');

      expect(renderedFields, contains('macOS 15.3'));
      expect(renderedFields, contains('64 GB'));
      expect(renderedFields, contains('111 222 333'));
      expect(renderedFields, isNot(contains('38ms')));
      expect(renderedFields, isNot(contains('2ms')));
      expect(renderedFields, isNot(contains('3456')));
      expect(renderedFields, isNot(contains('5120')));
      expect(renderedFields, isNot(contains('60fps')));
      expect(renderedFields, isNot(contains('WSS-HK')));
    });

    test(
        'VibeDeviceItem.metadataLine normalizes redundant macos / MacOS prefix as single source of truth',
        () {
      const macWithDuplicatePrefix = VibeDeviceItem(
        id: '111222333',
        hostname: 'Work-MBP',
        platform: 'Mac OS',
        os: 'macos / MacOS 15.7.9',
        memory: '36 GB',
        online: true,
      );
      expect(
        macWithDuplicatePrefix.metadataLine,
        'macOS 15.7.9 · 36 GB · ID 111 222 333',
      );
      expect(
        formatVibeIosDeviceMetadataLine(macWithDuplicatePrefix),
        macWithDuplicatePrefix.metadataLine,
      );
      final traySnapshot = VibeTrayMenuSnapshot.fromDevices(
        allowIncoming: true,
        svcStatus: SvcStatus.ready,
        activeIncomingCount: 0,
        devices: const [macWithDuplicatePrefix],
        locale: VibeLocale.zhCn,
      );
      expect(traySnapshot.devices.single.subtitle,
          'macOS 15.7.9 · 36 GB · ID 111 222 333');
      // Platform fallback also normalizes Mac OS casing when CPU badge differs.
      const fallbackPlatform = VibeDeviceItem(
        id: '444555666',
        platform: 'Mac OS',
        cpu: 'Apple M4',
        os: '',
        online: true,
      );
      expect(fallbackPlatform.metadataLine, 'macOS · ID 444 555 666');
    });
  });

  group('VibeDevicesMerger & WSS presence protection', () {
    test('deduplicates vr/api, address book, favorites, and recent peers', () {
      final vrDevice = VibeDeviceItem.fromVrApiJson({
        'id': '111222333',
        'in_address_book': true,
        'online': true,
        'last_heartbeat_at': 1700000050,
        'active_conns': [],
        'alias': '公司 MacBook Pro',
        'hostname': 'corp-mbp',
        'username': 'dev',
        'platform': 'Mac OS',
        'os': 'macOS 15.3',
        'cpu': 'Apple M3 Max',
        'memory': '64 GB',
        'version': '1.5.3',
        'tags': ['work'],
      });

      final merged = VibeDevicesMerger.merge(
        vrApiDevices: [vrDevice],
        abPeers: [
          _makePeer(
            id: '111 222 333',
            alias: 'Old Alias',
            hostname: 'corp-mbp',
            tags: ['ab-tag'],
          ),
          _makePeer(
            id: '999888777',
            alias: '本机 Mac',
            hostname: 'local-mac',
            platform: 'Mac OS',
          ),
        ],
        favPeers: [
          _makePeer(
            id: '111222333',
            hostname: 'corp-mbp',
          ),
        ],
        recentPeers: [
          _makePeer(
            id: '777666555',
            hostname: 'guest-mac',
            platform: 'Mac OS',
          ),
        ],
        myId: '999 888 777',
        wssEnabled: false,
        vrApiActive: true,
        hbbsOnlineIds: const {},
        hbbsOfflineIds: const {},
      );

      expect(merged, hasLength(2));
      // Self device (999888777) is excluded; remote address-book device comes first.
      expect(merged[0].id, '111222333');
      expect(merged[0].displayTitle, '公司 MacBook Pro');
      expect(merged[0].isFavorite, isTrue);
      expect(merged[0].inAddressBook, isTrue);
      expect(merged[0].tags, containsAll(['work', 'ab-tag']));
      expect(merged[0].isSelf, isFalse);

      expect(merged[1].id, '777666555');
      expect(merged[1].isRecent, isTrue);
      expect(merged[1].isSelf, isFalse);
      expect(merged.any((d) => d.id == '999888777'), isFalse);
    });

    test(
        'when wssEnabled is true and vr/api is active, hbbs offline callbacks NEVER overwrite vr/api online devices and queryOnlines is skipped',
        () async {
      final queriedIds = <List<String>>[];
      final controller = VibeDevicesController(
        fetchVrDevices: () async => VrDevicesResponse(
          ttlSeconds: 90,
          serverTime: 1700000080,
          devices: [
            VibeDeviceItem.fromVrApiJson({
              'id': '111222333',
              'in_address_book': true,
              'online': true,
              'last_heartbeat_at': 1700000070,
              'active_conns': [],
              'alias': '公司 MacBook Pro',
              'hostname': 'corp-mbp',
              'platform': 'Mac OS',
              'os': 'macOS 15.3',
            }),
          ],
        ),
        queryHbbsOnlines: (ids) async {
          queriedIds.add(ids);
        },
        loadLocalPeers: () {},
        getWssEnabled: () async => true,
        getIsLoggedIn: () => true,
        getMyId: () => '999888777',
        getAbPeers: () => [
          _makePeer(id: '111222333', alias: '公司 MacBook Pro', online: false),
        ],
        getFavPeers: () => const [],
        getRecentPeers: () => const [],
      );

      await controller.refresh();

      expect(controller.wssEnabled, isTrue);
      expect(controller.vrApiActive, isTrue);
      expect(controller.shouldQueryHbbsOnlines, isFalse);
      expect(queriedIds, isEmpty);
      expect(controller.devices.single.online, isTrue);
      expect(
        controller.devices.single.presenceSource,
        VibePresenceSource.vrApi,
      );

      // Simulate open-source hbbs WS timeout reporting the device offline.
      controller.handleHbbsOnlineCallback({
        'onlines': '',
        'offlines': '111222333',
      });

      expect(controller.devices.single.online, isTrue);
      expect(
        controller.devices.single.presenceSource,
        VibePresenceSource.vrApi,
      );

      controller.dispose();
    });

    test(
        'when wssEnabled is false, controller queries hbbs and applies online/offline callbacks normally',
        () async {
      final queriedIds = <List<String>>[];
      final controller = VibeDevicesController(
        fetchVrDevices: () async => VrDevicesResponse(
          ttlSeconds: 90,
          serverTime: 1700000080,
          devices: [
            VibeDeviceItem.fromVrApiJson({
              'id': '111222333',
              'in_address_book': true,
              'online': false,
              'last_heartbeat_at': 0,
              'active_conns': [],
              'alias': '家里 Mac Studio',
              'hostname': 'home-studio',
              'platform': 'Mac OS',
            }),
          ],
        ),
        queryHbbsOnlines: (ids) async {
          queriedIds.add(ids);
        },
        loadLocalPeers: () {},
        getWssEnabled: () async => false,
        getIsLoggedIn: () => true,
        getMyId: () => '999888777',
        getAbPeers: () => const [],
        getFavPeers: () => const [],
        getRecentPeers: () => const [],
      );

      await controller.refresh();

      expect(controller.shouldQueryHbbsOnlines, isTrue);
      expect(queriedIds, [
        ['111222333']
      ]);
      expect(controller.devices.single.online, isFalse);

      controller.handleHbbsOnlineCallback({
        'onlines': '111222333',
        'offlines': '',
      });
      expect(controller.devices.single.online, isTrue);
      expect(
        controller.devices.single.presenceSource,
        VibePresenceSource.hbbs,
      );

      controller.handleHbbsOnlineCallback({
        'onlines': '',
        'offlines': '111222333',
      });
      expect(controller.devices.single.online, isFalse);

      controller.dispose();
    });

    test('concurrent refresh calls coalesce into a single in-flight fetch',
        () async {
      var fetchCount = 0;
      final completer = Completer<VrDevicesResponse?>();
      final controller = VibeDevicesController(
        fetchVrDevices: () {
          fetchCount += 1;
          return completer.future;
        },
        queryHbbsOnlines: (_) async {},
        loadLocalPeers: () {},
        getWssEnabled: () async => true,
        getIsLoggedIn: () => true,
        getMyId: () => '999888777',
        getAbPeers: () => const [],
        getFavPeers: () => const [],
        getRecentPeers: () => const [],
      );

      final f1 = controller.refresh(quiet: true);
      final f2 = controller.refresh(quiet: false);
      expect(controller.isRefreshing, isTrue);

      completer.complete(VrDevicesResponse(
        ttlSeconds: 90,
        serverTime: 1700000100,
        devices: [
          VibeDeviceItem.fromVrApiJson({
            'id': '111222333',
            'in_address_book': true,
            'online': true,
            'last_heartbeat_at': 1700000095,
            'active_conns': [],
            'alias': '公司 MacBook Pro',
            'hostname': 'corp-mbp',
            'platform': 'Mac OS',
          }),
        ],
      ));

      await Future.wait([f1, f2]);
      expect(fetchCount, 1);
      expect(controller.isRefreshing, isFalse);
      expect(controller.devices.single.online, isTrue);

      controller.dispose();
    });

    test(
        'logout during in-flight vr/api fetch does not resurrect stale devices',
        () async {
      var loggedIn = true;
      final completer = Completer<VrDevicesResponse?>();
      final controller = VibeDevicesController(
        fetchVrDevices: () => completer.future,
        queryHbbsOnlines: (_) async {},
        loadLocalPeers: () {},
        getWssEnabled: () async => true,
        getIsLoggedIn: () => loggedIn,
        getMyId: () => '999888777',
        getAbPeers: () => const [],
        getFavPeers: () => const [],
        getRecentPeers: () => const [],
      );

      final pending = controller.refresh(quiet: true);
      loggedIn = false;
      completer.complete(VrDevicesResponse(
        ttlSeconds: 90,
        serverTime: 1700000100,
        devices: [
          VibeDeviceItem.fromVrApiJson({
            'id': '111222333',
            'in_address_book': true,
            'online': true,
            'last_heartbeat_at': 1700000095,
            'active_conns': [],
            'alias': '公司 MacBook Pro',
            'hostname': 'corp-mbp',
            'platform': 'Mac OS',
          }),
        ],
      ));
      await pending;

      expect(controller.vrApiActive, isFalse);
      expect(controller.serverTime, 0);
      expect(controller.devices, isEmpty);

      controller.dispose();
    });

    test('HTTP 401 unauthorized clears stale vr/api devices and online state',
        () async {
      var shouldThrow401 = false;
      final controller = VibeDevicesController(
        fetchVrDevices: () async {
          if (shouldThrow401) {
            throw const VrDevicesUnauthorizedException();
          }
          return VrDevicesResponse(
            ttlSeconds: 90,
            serverTime: 1700000100,
            devices: [
              VibeDeviceItem.fromVrApiJson({
                'id': '111222333',
                'in_address_book': true,
                'online': true,
                'last_heartbeat_at': 1700000095,
                'active_conns': [],
                'alias': '公司 MacBook Pro',
                'hostname': 'corp-mbp',
                'platform': 'Mac OS',
              }),
            ],
          );
        },
        queryHbbsOnlines: (_) async {},
        loadLocalPeers: () {},
        getWssEnabled: () async => true,
        getIsLoggedIn: () => true,
        getMyId: () => '999888777',
        getAbPeers: () => const [],
        getFavPeers: () => const [],
        getRecentPeers: () => const [],
      );

      await controller.refresh();
      expect(controller.vrApiActive, isTrue);
      expect(controller.devices.single.online, isTrue);

      shouldThrow401 = true;
      await controller.refresh(quiet: true);
      expect(controller.vrApiActive, isFalse);
      expect(controller.serverTime, 0);
      expect(controller.devices, isEmpty);

      controller.dispose();
    });

    test(
        'skips vr/api fetch while access_token is not yet persisted and fetches once token is ready',
        () async {
      var hasToken = false;
      var fetchCalls = 0;
      final controller = VibeDevicesController(
        fetchVrDevices: () async {
          fetchCalls += 1;
          return VrDevicesResponse(
            ttlSeconds: 90,
            serverTime: 1700000120,
            devices: [
              VibeDeviceItem.fromVrApiJson({
                'id': '111222333',
                'in_address_book': true,
                'online': true,
                'last_heartbeat_at': 1700000118,
                'active_conns': [],
                'alias': '公司 MacBook Pro',
                'hostname': 'corp-mbp',
                'platform': 'Mac OS',
              }),
            ],
          );
        },
        queryHbbsOnlines: (_) async {},
        loadLocalPeers: () {},
        getWssEnabled: () async => true,
        getIsLoggedIn: () => true,
        getHasAccessToken: () => hasToken,
        getMyId: () => '999888777',
        getAbPeers: () => const [],
        getFavPeers: () => const [],
        getRecentPeers: () => const [],
      );

      // During UserModel.login(), userName is set before access_token is saved.
      await controller.refresh(quiet: true);
      expect(fetchCalls, 0);
      expect(controller.vrApiActive, isFalse);

      // Once handleLoginResponse persists access_token, refresh fetches cleanly.
      hasToken = true;
      await controller.refresh();
      expect(fetchCalls, 1);
      expect(controller.vrApiActive, isTrue);
      expect(controller.devices.single.id, '111222333');
      expect(controller.devices.single.online, isTrue);

      controller.dispose();
    });

    test('D10: last-used device ordering promotes most recently connected online Mac ahead of alphabetical peers',
        () async {
      Map<String, int> persisted = <String, int>{};
      var nowMs = 1767300000000;
      final recentPeers = <Peer>[
        Peer.fromJson({
          'id': '333333333',
          'hostname': 'chunyanhuosmini',
          'platform': 'Mac OS',
        }),
      ];

      final controller = VibeDevicesController(
        fetchVrDevices: () async => VrDevicesResponse(
          ttlSeconds: 90,
          serverTime: 1767300000,
          devices: [
            VibeDeviceItem.fromVrApiJson({
              'id': '111111111',
              'in_address_book': true,
              'online': true,
              'last_heartbeat_at': 1767299995,
              'alias': '192.168.124.15',
              'platform': 'Mac OS',
            }),
            VibeDeviceItem.fromVrApiJson({
              'id': '222222222',
              'in_address_book': true,
              'online': true,
              'last_heartbeat_at': 1767299995,
              'alias': 'Chunyangs-MacBook-Pro',
              'platform': 'Mac OS',
            }),
            VibeDeviceItem.fromVrApiJson({
              'id': '333333333',
              'in_address_book': true,
              'online': true,
              'last_heartbeat_at': 1767299995,
              'alias': 'chunyanhuosmini',
              'platform': 'Mac OS',
            }),
            VibeDeviceItem.fromVrApiJson({
              'id': '444444444',
              'in_address_book': true,
              'online': false,
              'last_heartbeat_at': 1767290000,
              'alias': 'Offline-Studio',
              'platform': 'Mac OS',
            }),
          ],
        ),
        queryHbbsOnlines: (_) async {},
        loadLocalPeers: () {},
        getWssEnabled: () async => true,
        getIsLoggedIn: () => true,
        getMyId: () => '999888777',
        getAbPeers: () => const [],
        getFavPeers: () => const [],
        getRecentPeers: () => recentPeers,
        loadLastUsedAtMs: () => persisted,
        saveLastUsedAtMs: (next) async {
          persisted = Map<String, int>.from(next);
        },
        now: () => DateTime.fromMillisecondsSinceEpoch(nowMs),
      );

      await controller.refresh();

      // 1) Upgrade fallback before first explicit connect: recentPeers rank wins over alphabetical '192.168.124.15'.
      expect(
        controller.devices.map((d) => d.id).toList(),
        ['333333333', '111111111', '222222222', '444444444'],
      );
      expect(controller.devices.first.hasRecentUsage, isTrue);

      // 2) Explicitly connecting to Chunyangs-MacBook-Pro promotes it immediately to #1 and persists.
      nowMs += 5000;
      controller.markDeviceUsed('222222222');
      expect(
        controller.devices.map((d) => d.id).toList(),
        ['222222222', '333333333', '111111111', '444444444'],
      );
      expect(persisted['222222222'], greaterThan(0));

      // 3) Marking an offline device used NEVER elevates it above online devices.
      nowMs += 5000;
      controller.markDeviceUsed('444444444');
      expect(controller.devices.first.id, '222222222');
      expect(controller.devices.last.id, '444444444');

      // 4) clearLastUsed resets persisted recency cleanly (e.g. sign-out / account switch).
      controller.clearLastUsed();
      expect(persisted, isEmpty);
      expect(controller.devices.first.id, '333333333');

      controller.dispose();
    });
  });

  group('sanitizeGatewayHost', () {
    test('extracts sanitized host:port and falls back cleanly when unset', () {
      expect(
        sanitizeGatewayHost('https://user:secret@vr.example.test:9443/ws/id', ''),
        'vr.example.test:9443',
      );
      expect(
        sanitizeGatewayHost('', 'https://api.example.test:9443/api/vr/devices'),
        'api.example.test:9443',
      );
      expect(
        sanitizeGatewayHost('relay.example.test', ''),
        'relay.example.test',
      );
      expect(sanitizeGatewayHost('', ''), '未配置');
    });
  });
}
