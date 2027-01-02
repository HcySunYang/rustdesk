import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_hbb/common.dart'
    show MyTheme, OverlayDialogManager, OverlayKeyState, SessionID, isIOS, isMacOS;
import 'package:flutter_hbb/common/vibe_auth_service.dart';
import 'package:flutter_hbb/common/vibe_devices_controller.dart';
import 'package:flutter_hbb/common/vibe_glass/vibe_takeover_dialogs.dart';
import 'package:flutter_hbb/common/vibe_l10n/vibe_l10n.dart';
import 'package:flutter_hbb/common/vibe_reconnect_state.dart';
import 'package:flutter_hbb/desktop/pages/vibe_home_workbench.dart';
import 'package:flutter_hbb/mobile/pages/vibe_ios_home_page.dart';
import 'package:flutter_hbb/models/input_model.dart';
import 'package:flutter_hbb/models/model.dart' show ConnType, FFI, FfiModel;
import 'package:flutter_hbb/models/peer_model.dart';
import 'package:flutter_hbb/models/state_model.dart';
import 'package:flutter_test/flutter_test.dart' hide isMacOS;
import 'package:get/get.dart';
import 'package:uuid/uuid.dart';

class _FakeInputModel implements InputModel {
  bool? lastRelativeMouseMode;

  @override
  RxBool get relativeMouseMode => false.obs;

  @override
  bool setRelativeMouseMode(bool value) {
    lastRelativeMouseMode = value;
    return value;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _RecordingTakeoverFfiModel extends FfiModel {
  _RecordingTakeoverFfiModel(super.parent);

  final List<String> events = <String>[];
  int armTakeoverCalls = 0;
  int reconnectCalls = 0;
  bool? lastReconnectForceRelay;
  int closeSessionCalls = 0;

  @override
  Future<void> armTakeoverForNextConnect(SessionID sessionId) async {
    armTakeoverCalls++;
    events.add('arm');
  }

  @override
  void reconnect(
    OverlayDialogManager dialogManager,
    SessionID sessionId,
    bool forceRelay, {
    bool silent = false,
    String triggerReason = '',
  }) {
    reconnectCalls++;
    lastReconnectForceRelay = forceRelay;
    events.add('reconnect');
  }

  @override
  void closeSessionAfterTakeoverNotice() {
    closeSessionCalls++;
    events.add('close');
  }
}

class _FakeTakeoverFFI implements FFI {
  _FakeTakeoverFFI({required this.dialogManager});

  @override
  String id = '128490317';

  @override
  final SessionID sessionId = const Uuid().v4obj();

  @override
  ConnType connType = ConnType.defaultConn;

  @override
  bool closed = false;

  @override
  bool initialForceRelay = false;

  @override
  final OverlayDialogManager dialogManager;

  @override
  final _FakeInputModel inputModel = _FakeInputModel();

  @override
  late final _RecordingTakeoverFfiModel ffiModel =
      _RecordingTakeoverFfiModel(WeakReference(this));

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _MemoryTestAuthPersistence implements VibeAuthPersistence {
  _MemoryTestAuthPersistence({this.user});

  String token = 'test-token';
  VibeUserProfile? user;

  @override
  Future<void> clearSession() async {
    token = '';
    user = null;
  }

  @override
  String getAccessToken() => token;

  @override
  Future<String> getDeviceId() async => '901234567';

  @override
  Future<Map<String, dynamic>> getDeviceInfo() async => const {
        'os': 'iOS 18.2',
        'type': 'mobile',
        'name': 'Test-iPhone',
      };

  @override
  Future<String> getDeviceUuid() async => 'test-ios-uuid';

  @override
  VibeUserProfile? getLocalUser() => user;

  @override
  Future<void> saveSession({
    required String accessToken,
    required VibeUserProfile user,
  }) async {
    token = accessToken;
    this.user = user;
  }

  @override
  Future<void> saveUser(VibeUserProfile user) async {
    this.user = user;
  }

  @override
  Future<void> syncOtherModels() async {}
}

class _NoopTestAuthClient implements VibeAuthClient {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

VibeDeviceItem _makeOccupiedMac({
  String id = '111222333',
  String alias = 'Office MacBook Pro',
  bool online = true,
  List<VibeRemoteSessionInfo> sessions = const [
    VibeRemoteSessionInfo(
      connId: 12,
      peerId: '888777666',
      peerName: "Chunyang's MacBook Air",
      platform: 'macOS',
      privacyMode: true,
      connectedAt: 1767100000,
    ),
  ],
}) {
  return VibeDeviceItem(
    id: id,
    alias: alias,
    hostname: 'office-mbp.local',
    username: 'dev',
    platform: 'Mac OS',
    os: 'macOS 15.3',
    cpu: 'Apple M3 Max',
    memory: '64 GB',
    version: '1.5.41',
    inAddressBook: true,
    online: online,
    lastHeartbeatAt: 1767100050,
    remoteSessions: sessions,
    presenceSource: VibePresenceSource.vrApi,
    vrApiBacked: true,
  );
}

void main() {
  tearDown(() {
    VibeL10n.setTestLocale(null);
  });

  group('TO-3 · VibeReconnectState non-retryable blacklist', () {
    test('blocks auto-reconnect for all three takeover/disconnect msgtypes', () {
      for (final msgType in const [
        kVibeMsgTypeRemoteOccupied,
        kVibeMsgTypeTakenOver,
        kVibeMsgTypeDisconnectedByOwner,
      ]) {
        expect(
          isVibeTransientDisconnectError(
            type: msgType,
            title: 'Connection Error',
            text: '',
            hasRetry: true,
          ),
          isFalse,
          reason: '$msgType must never be classified as transient retryable',
        );
      }
    });

    test('blocks auto-reconnect via fallback disconnect keywords', () {
      expect(
        isVibeTransientDisconnectError(
          type: 'error',
          title: 'Session Taken Over',
          text: 'VIBE_TAKEN_OVER:{"by_name":"iPhone"}',
          hasRetry: true,
        ),
        isFalse,
      );
      expect(
        isVibeTransientDisconnectError(
          type: 'error',
          title: 'Disconnected',
          text: 'This session was disconnected remotely by owner',
          hasRetry: true,
        ),
        isFalse,
      );
      expect(
        isVibeTransientDisconnectError(
          type: 'error',
          title: 'Remote Occupied',
          text: 'VIBE_REMOTE_OCCUPIED:{"count":1}',
          hasRetry: true,
        ),
        isFalse,
      );
      // Sanity check: genuine transient errors remain retryable.
      expect(
        isVibeTransientDisconnectError(
          type: 'error',
          title: 'Connection Error',
          text: 'Connection reset by peer',
          hasRetry: true,
        ),
        isTrue,
      );
    });
  });

  group('TO-3 · VibeDeviceItem remote_sessions & VibeDevicesController', () {
    test('parses remote_sessions, deduplicates conn_id, and clears on offline',
        () {
      final onlineItem = VibeDeviceItem.fromVrApiJson({
        'id': '111 222 333',
        'online': true,
        'last_heartbeat_at': 1767100080,
        'active_conns': [12, 19],
        'remote_sessions': [
          {
            'conn_id': 12,
            'peer_id': '987 654 321',
            'peer_name': "Chunyang's MacBook Air",
            'platform': 'macOS',
            'privacy_mode': true,
            'connected_at': 1767100000,
          },
          // Duplicate conn_id should be ignored.
          {
            'conn_id': 12,
            'peer_id': '999999999',
            'peer_name': 'Duplicate',
            'platform': 'macOS',
          },
          // Malformed empty item should be skipped.
          {
            'conn_id': 0,
            'peer_id': '',
            'peer_name': '',
          },
          {
            'conn_id': 19,
            'peer_id': '555666777',
            'peer_name': 'iPhone 16 Pro',
            'platform': 'iOS',
            'privacy_mode': false,
            'connected_at': 1767100040,
          },
        ],
        'alias': 'Work Mac',
      });

      expect(onlineItem.isRemotelyControlled, isTrue);
      expect(onlineItem.remoteSessions, hasLength(2));
      expect(onlineItem.remoteSessions[0].connId, 12);
      expect(onlineItem.remoteSessions[0].peerId, '987654321');
      expect(onlineItem.remoteSessions[0].peerName, "Chunyang's MacBook Air");
      expect(onlineItem.remoteSessions[0].platform, 'macOS');
      expect(onlineItem.remoteSessions[0].privacyMode, isTrue);
      expect(onlineItem.remoteSessions[1].peerName, 'iPhone 16 Pro');

      // Filtering out local device ID leaves only foreign sessions.
      final othersForMac = onlineItem.otherRemoteSessions('987 654 321');
      expect(othersForMac, hasLength(1));
      expect(othersForMac.single.peerId, '555666777');

      // Offline device forces remoteSessions & activeConns empty.
      final offlineItem = VibeDeviceItem.fromVrApiJson({
        'id': '111222333',
        'online': false,
        'active_conns': [12],
        'remote_sessions': [
          {
            'conn_id': 12,
            'peer_id': '987654321',
            'peer_name': 'Stale',
            'platform': 'macOS',
          },
        ],
      });
      expect(offlineItem.isRemotelyControlled, isFalse);
      expect(offlineItem.remoteSessions, isEmpty);
      expect(offlineItem.activeConns, isEmpty);
      expect(offlineItem.otherRemoteSessions('555666777'), isEmpty);
    });

    test(
        'VibeDevicesMerger preserves remoteSessions when online and clears when offline',
        () {
      final onlineDev = _makeOccupiedMac(online: true);
      final mergedOnline = VibeDevicesMerger.merge(
        vrApiDevices: [onlineDev],
        abPeers: const <Peer>[],
        favPeers: const <Peer>[],
        recentPeers: const <Peer>[],
        myId: '999888777',
        wssEnabled: true,
        vrApiActive: true,
        hbbsOnlineIds: const <String>{},
        hbbsOfflineIds: const <String>{},
      );
      expect(mergedOnline.single.isRemotelyControlled, isTrue);
      expect(mergedOnline.single.remoteSessions, hasLength(1));

      final mergedOffline = VibeDevicesMerger.merge(
        vrApiDevices: [_makeOccupiedMac(online: false)],
        abPeers: const <Peer>[],
        favPeers: const <Peer>[],
        recentPeers: const <Peer>[],
        myId: '999888777',
        wssEnabled: true,
        vrApiActive: true,
        hbbsOnlineIds: const <String>{},
        hbbsOfflineIds: const <String>{},
      );
      expect(mergedOffline.single.isRemotelyControlled, isFalse);
      expect(mergedOffline.single.remoteSessions, isEmpty);
    });

    test(
        'disconnectAllRemoteSessions queues disconnect and short-polls until cleared',
        () async {
      var fetchCount = 0;
      final disconnectedIds = <String>[];

      final controller = VibeDevicesController(
        fetchVrDevices: () async {
          fetchCount++;
          // Initial refresh (1) + first poll (2) still show 1 session;
          // second poll (3) sees cleared remote_sessions.
          final stillActive = fetchCount < 3;
          return VrDevicesResponse(
            devices: [
              _makeOccupiedMac(
                id: '111222333',
                sessions: stillActive
                    ? const [
                        VibeRemoteSessionInfo(
                          connId: 12,
                          peerId: '888777666',
                          peerName: 'Mac A',
                          platform: 'macOS',
                        ),
                      ]
                    : const [],
              ),
            ],
            ttlSeconds: 90,
            serverTime: 1767100080,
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
        disconnectPollInterval: const Duration(milliseconds: 10),
        disconnectPollTimeout: const Duration(milliseconds: 250),
        disconnectAllExecutor: (deviceId) async {
          disconnectedIds.add(deviceId);
          return const VibeDisconnectAllResult(
            ok: true,
            queued: true,
            online: true,
            sessionCount: 1,
            statusCode: 200,
          );
        },
      );
      addTearDown(controller.dispose);

      await controller.refresh();
      expect(controller.devices.single.isRemotelyControlled, isTrue);

      final future = controller.disconnectAllRemoteSessions('111 222 333');
      expect(controller.isDisconnecting('111222333'), isTrue);

      final result = await future;
      expect(disconnectedIds, ['111222333']);
      expect(result.ok, isTrue);
      expect(result.queued, isTrue);
      expect(result.cleared, isTrue);
      expect(controller.isDisconnecting('111222333'), isFalse);
      expect(controller.devices.single.isRemotelyControlled, isFalse);
      expect(fetchCount, 3);
    });

    test('disconnectAllRemoteSessions handles HTTP 401 unauthorized cleanly',
        () async {
      var unauthorizedCalled = false;
      final controller = VibeDevicesController(
        fetchVrDevices: () async => VrDevicesResponse(
          devices: [_makeOccupiedMac()],
          ttlSeconds: 90,
          serverTime: 1767100080,
        ),
        queryHbbsOnlines: (_) async {},
        loadLocalPeers: () {},
        getWssEnabled: () async => true,
        getIsLoggedIn: () => true,
        getMyId: () => '999888777',
        getAbPeers: () => const [],
        getFavPeers: () => const [],
        getRecentPeers: () => const [],
        onUnauthorized: () => unauthorizedCalled = true,
        disconnectAllExecutor: (_) async {
          throw const VrDevicesUnauthorizedException();
        },
      );
      addTearDown(controller.dispose);

      await controller.refresh();
      final result = await controller.disconnectAllRemoteSessions('111222333');
      expect(result.ok, isFalse);
      expect(result.statusCode, 401);
      expect(unauthorizedCalled, isTrue);
      expect(controller.isDisconnecting('111222333'), isFalse);
      expect(controller.devices, isEmpty);
    });
  });

  group('TO-3 · Payload parsers', () {
    test('VibeRemoteOccupiedPayload & VibeTakenOverPayload parse valid and fallback safely',
        () {
      final occ = VibeRemoteOccupiedPayload.parse(
        jsonEncode({
          'count': 1,
          'controllers': [
            {'name': "Chunyang's MacBook Air", 'platform': 'macOS'},
          ],
          'privacy_mode': true,
        }),
      );
      expect(occ.effectiveCount, 1);
      expect(occ.privacyMode, isTrue);
      expect(occ.namedControllers.single.name, "Chunyang's MacBook Air");
      expect(occ.namedControllers.single.platform, 'macOS');

      final malformedOcc = VibeRemoteOccupiedPayload.parse('not-json');
      expect(malformedOcc.effectiveCount, 1);
      expect(malformedOcc.controllers, isEmpty);

      final taken = VibeTakenOverPayload.parse(
        jsonEncode({'by_name': 'iPhone 16 Pro', 'by_platform': 'iOS'}),
      );
      expect(taken.byName, 'iPhone 16 Pro');
      expect(taken.byPlatform, 'iOS');

      final malformedTaken = VibeTakenOverPayload.parse('{bad');
      expect(malformedTaken.byName, isEmpty);
    });
  });

  group('TO-3 · macOS VibeHomeWorkbenchView controlled card, disconnect & takeover',
      () {
    Future<void> pumpMacWorkbench(
      WidgetTester tester, {
      required List<VibeDeviceItem> devices,
      String myId = '999888777',
      Set<String> disconnectingDeviceIds = const <String>{},
      Future<void> Function(VibeDeviceItem device)? onDisconnectAll,
      void Function(
        String peerId,
        VibeConnectAction action, {
        required bool takeoverActiveSession,
      })? onConnectWithTakeover,
      VibeLocale locale = VibeLocale.zhCn,
    }) async {
      VibeL10n.setTestLocale(locale);
      tester.view.physicalSize = const Size(1160, 760);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      await tester.pumpWidget(
        MaterialApp(
          theme: MyTheme.lightTheme,
          home: VibeHomeWorkbenchView(
            devices: devices,
            serverTime: 1767100080,
            isLoading: false,
            isRefreshing: false,
            myId: myId,
            gatewayHost: 'vr.example.test:9443',
            svcStatus: SvcStatus.ready,
            svcStopped: false,
            wssEnabled: true,
            isLoggedIn: true,
            userName: 'tester',
            apiServerConfigured: true,
            hasWhitelist: false,
            hasPermanentPassword: true,
            permissions: const VibePermissionSnapshot(
              screenRecording: true,
              accessibility: true,
              inputMonitoring: true,
            ),
            activeNav: VibeHomeNavTab.devices,
            themeMode: ThemeMode.light,
            onSelectNav: (_) {},
            onToggleService: (_) {},
            onRefreshDevices: () {},
            onConnect: (_, __) {},
            onConnectWithTakeover: onConnectWithTakeover,
            disconnectingDeviceIds: disconnectingDeviceIds,
            onDisconnectAllRemoteSessions: onDisconnectAll,
            onCopyMyId: () {},
            onLogin: () {},
            onLogout: () {},
            onRequestPermission: (_) {},
            onCycleThemeMode: () {},
            settingsBuilder: (_) => const SizedBox.shrink(),
          ),
        ),
      );
      await tester.pumpAndSettle();
    }

    testWidgets(
        'renders controlled strip, expands controllers, and confirms Disconnect All',
        (tester) async {
      final disconnected = <String>[];
      final device = _makeOccupiedMac(
        id: '111222333',
        sessions: const [
          VibeRemoteSessionInfo(
            connId: 12,
            peerId: '888777666',
            peerName: "Chunyang's MacBook Air",
            platform: 'macOS',
          ),
        ],
      );

      await pumpMacWorkbench(
        tester,
        devices: [device],
        onDisconnectAll: (dev) async => disconnected.add(dev.id),
      );

      expect(find.text('被控中'), findsWidgets);
      expect(find.text('断开所有远控'), findsOneWidget);

      // Tap Disconnect All -> Cancel does not invoke handler.
      await tester.tap(
        find.byKey(const ValueKey('vibe-device-disconnect-all-111222333')),
      );
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('vibe-disconnect-all-confirm-dialog')),
        findsOneWidget,
      );
      await tester.tap(
        find.byKey(const ValueKey('vibe-disconnect-all-cancel-btn')),
      );
      await tester.pumpAndSettle();
      expect(disconnected, isEmpty);

      // Tap Disconnect All -> Confirm invokes handler.
      await tester.tap(
        find.byKey(const ValueKey('vibe-device-disconnect-all-111222333')),
      );
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(const ValueKey('vibe-disconnect-all-confirm-btn')),
      );
      await tester.pumpAndSettle();
      expect(disconnected, ['111222333']);
    });

    testWidgets(
        'foreign session prompts takeover on desktop connect; self session & file transfer skip prompt',
        (tester) async {
      final calls = <(String, VibeConnectAction, bool)>[];
      final foreignOccupied = _makeOccupiedMac(
        id: '111222333',
        alias: 'Foreign Occupied Mac',
        sessions: const [
          VibeRemoteSessionInfo(
            connId: 12,
            peerId: '888777666',
            peerName: 'iPhone 16 Pro',
            platform: 'iOS',
          ),
        ],
      );
      final selfOccupied = _makeOccupiedMac(
        id: '444555666',
        alias: 'Self Controlled Mac',
        sessions: const [
          VibeRemoteSessionInfo(
            connId: 18,
            peerId: '999888777', // matches local myId
            peerName: 'This Mac',
            platform: 'macOS',
          ),
        ],
      );

      await pumpMacWorkbench(
        tester,
        myId: '999888777',
        devices: [foreignOccupied, selfOccupied],
        onConnectWithTakeover: (peerId, action, {required takeoverActiveSession}) {
          calls.add((peerId, action, takeoverActiveSession));
        },
      );

      // 1. Foreign occupied desktop connect -> cancel aborts connect.
      await tester.tap(
        find.byKey(const ValueKey('vibe-action-desktop-111222333')),
      );
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('vibe-takeover-confirm-dialog')),
        findsOneWidget,
      );
      await tester.tap(find.byKey(const ValueKey('vibe-takeover-cancel-btn')));
      await tester.pumpAndSettle();
      expect(calls, isEmpty);

      // 2. Foreign occupied desktop connect -> confirm passes takeoverActiveSession=true.
      await tester.tap(
        find.byKey(const ValueKey('vibe-action-desktop-111222333')),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('vibe-takeover-confirm-btn')));
      await tester.pumpAndSettle();
      expect(calls, [('111222333', VibeConnectAction.desktop, true)]);

      // 3. Non-desktop action (File Transfer) never prompts takeover.
      await tester.tap(
        find.byKey(const ValueKey('vibe-action-file-111222333')),
      );
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('vibe-takeover-confirm-dialog')),
        findsNothing,
      );
      expect(calls.last, ('111222333', VibeConnectAction.fileTransfer, false));

      // 4. Select second Mac in sidebar -> same-device session (peerId == myId) connects directly without takeover modal.
      await tester.tap(find.byKey(const Key('vibe_sidebar_device_444555666')));
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(const ValueKey('vibe-action-desktop-444555666')),
      );
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('vibe-takeover-confirm-dialog')),
        findsNothing,
      );
      expect(calls.last, ('444555666', VibeConnectAction.desktop, false));
    });
  });

  group('TO-3 · iOS VibeIosHomePage controlled card, disconnect & takeover', () {
    testWidgets(
        'renders controlled strip on iPhone (393x852), disconnects with toast, and enforces takeover/self-skip rules',
        (tester) async {
      VibeL10n.setTestLocale(VibeLocale.en);
      tester.view.physicalSize = const Size(393, 852);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      final notices = <String>[];
      final connectCalls = <(String, VibeIosConnectAction, bool)>[];
      var clearedRemote = false;

      final auth = VibeAuthService(
        client: _NoopTestAuthClient(),
        persistence: _MemoryTestAuthPersistence(
          user: const VibeUserProfile(
            uid: 'u_1',
            name: 'chunyang',
            displayName: 'Chunyang',
            maskedPhone: '138****8000',
            role: 'user',
            status: 1,
            allowPasswordless: true,
          ),
        ),
      );
      addTearDown(auth.dispose);

      final devicesController = VibeDevicesController(
        fetchVrDevices: () async => VrDevicesResponse(
          devices: [
            _makeOccupiedMac(
              id: '128490317',
              alias: 'Office MacBook Pro',
              sessions: clearedRemote
                  ? const []
                  : const [
                      VibeRemoteSessionInfo(
                        connId: 21,
                        peerId: '777666555',
                        peerName: 'Mac Studio',
                        platform: 'macOS',
                        privacyMode: true,
                      ),
                    ],
            ),
            _makeOccupiedMac(
              id: '222333444',
              alias: 'Self Mac',
              sessions: const [
                VibeRemoteSessionInfo(
                  connId: 22,
                  peerId: '901234567', // matches local iPhone ID
                  peerName: 'My iPhone',
                  platform: 'iOS',
                ),
              ],
            ),
          ],
          ttlSeconds: 90,
          serverTime: 1767100080,
        ),
        queryHbbsOnlines: (_) async {},
        loadLocalPeers: () {},
        getWssEnabled: () async => true,
        getIsLoggedIn: () => true,
        getMyId: () => '901234567',
        getAbPeers: () => const [],
        getFavPeers: () => const [],
        getRecentPeers: () => const [],
        disconnectPollInterval: const Duration(milliseconds: 10),
        disconnectPollTimeout: const Duration(milliseconds: 200),
        disconnectAllExecutor: (deviceId) async {
          clearedRemote = true;
          return const VibeDisconnectAllResult(
            ok: true,
            queued: true,
            online: true,
            sessionCount: 1,
            statusCode: 200,
          );
        },
      );
      addTearDown(devicesController.dispose);
      await devicesController.refresh();

      await tester.pumpWidget(
        MaterialApp(
          theme: MyTheme.lightTheme,
          home: VibeIosHomePage(
            authService: auth,
            devicesController: devicesController,
            enableLiveRuntime: false,
            initialSvcStatus: SvcStatus.ready,
            onNotice: notices.add,
            onConnectWithTakeover: (
              peerId,
              action, {
              VibeDeviceItem? device,
              bool takeoverActiveSession = false,
            }) async {
              connectCalls.add((peerId, action, takeoverActiveSession));
            },
          ),
        ),
      );
      await tester.pumpAndSettle();

      // 1. Verify I01 English inline controlled pills & coral Disconnect actions
      //    render cleanly without overflow (zero bulky outer strip).
      expect(
        find.byKey(const ValueKey('vibe-device-inuse-strip-128490317')),
        findsOneWidget,
      );
      expect(find.text('In Use'), findsNWidgets(2));
      expect(find.text('Disconnect'), findsNWidgets(2));
      expect(find.text('In use by Mac Studio'), findsOneWidget);

      // 2. Desktop tap on Hero foreign-controlled Mac opens Take Over dialog.
      await tester.tap(
        find.byKey(const ValueKey('vibe-ios-device-desktop-128490317')),
      );
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('vibe-takeover-confirm-dialog')),
        findsOneWidget,
      );
      await tester.tap(find.byKey(const ValueKey('vibe-takeover-confirm-btn')));
      await tester.pumpAndSettle();
      expect(
        connectCalls,
        [('128490317', VibeIosConnectAction.desktop, true)],
      );

      // 3. Open Device Detail on foreign-controlled Mac -> verify full expandable
      //    session list & file transfer skips Take Over dialog.
      await tester.tap(
        find.byKey(const ValueKey('vibe-ios-device-card-128490317')),
      );
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(const ValueKey('vibe-device-inuse-expand-128490317')),
      );
      await tester.pumpAndSettle();
      expect(find.text('Mac Studio'), findsOneWidget);
      await tester.tap(
        find.byKey(const Key('vibe-ios-detail-tool-file')),
      );
      await tester.pumpAndSettle();
      expect(
        connectCalls.last,
        ('128490317', VibeIosConnectAction.fileTransfer, false),
      );
      await tester.tap(find.byKey(const Key('vibe-ios-detail-back-btn')));
      await tester.pumpAndSettle();

      // 4. Open secondary Bento card for self-controlled Mac -> Desktop tap
      //    inside Detail skips Take Over dialog.
      final selfCard =
          find.byKey(const ValueKey('vibe-ios-device-card-222333444'));
      await tester.ensureVisible(selfCard);
      await tester.pumpAndSettle();
      await tester.tap(selfCard);
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('vibe-ios-detail-desktop-btn')));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('vibe-takeover-confirm-dialog')),
        findsNothing,
      );
      expect(
        connectCalls.last,
        ('222333444', VibeIosConnectAction.desktop, false),
      );
      await tester.tap(find.byKey(const Key('vibe-ios-detail-back-btn')));
      await tester.pumpAndSettle();

      // 5. Inline coral Disconnect -> confirm -> polls until cleared -> emits success toast.
      final disconnectBtn =
          find.byKey(const ValueKey('vibe-device-disconnect-all-128490317'));
      await tester.ensureVisible(disconnectBtn);
      await tester.pumpAndSettle();
      await tester.tap(disconnectBtn);
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(const ValueKey('vibe-disconnect-all-confirm-btn')),
      );
      await tester.pumpAndSettle();

      expect(
        find.byKey(const ValueKey('vibe-device-inuse-strip-128490317')),
        findsNothing,
      );
      expect(notices, contains('All remote sessions disconnected'));
      expect(tester.takeException(), isNull);
    });
  });

  group('TO-3 · FfiModel handshake takeover, taken-over & remote-disconnect flows',
      () {
    Future<_FakeTakeoverFFI> pumpOverlayHarness(WidgetTester tester) async {
      final overlayKeyState = OverlayKeyState();
      final dialogManager = OverlayDialogManager()
        ..setOverlayState(overlayKeyState);
      final fakeFfi = _FakeTakeoverFFI(dialogManager: dialogManager);
      addTearDown(fakeFfi.ffiModel.dispose);

      await tester.pumpWidget(
        MaterialApp(
          theme: MyTheme.lightTheme,
          home: Scaffold(
            body: Overlay(key: overlayKeyState.key),
          ),
        ),
      );
      await tester.pump();
      return fakeFfi;
    }

    testWidgets(
        'vibe-remote-occupied shows unified Take Over dialog; confirm arms one-shot takeover before reconnect, cancel closes',
        (tester) async {
      VibeL10n.setTestLocale(VibeLocale.zhCn);
      final fakeFfi = await pumpOverlayHarness(tester);
      final model = fakeFfi.ffiModel;

      // Simulate active loading overlay before handshake returns occupied.
      fakeFfi.dialogManager.show(
        tag: 'stub-loading',
        (setState, close, context) => const Text('STUB_LOADING_OVERLAY'),
      );
      await tester.pump();
      expect(find.text('STUB_LOADING_OVERLAY'), findsOneWidget);

      model.handleMsgBox(
        {
          'type': kVibeMsgTypeRemoteOccupied,
          'title': 'Remote Occupied',
          'text': jsonEncode({
            'count': 1,
            'controllers': [
              {'name': "Chunyang's MacBook Air", 'platform': 'macOS'},
            ],
            'privacy_mode': true,
          }),
          'link': '',
        },
        fakeFfi.sessionId,
        fakeFfi.id,
      );
      await tester.pumpAndSettle();

      expect(find.text('STUB_LOADING_OVERLAY'), findsNothing);

      expect(model.isVibeAutoReconnectBlocked, isTrue);
      expect(model.vibeReconnectState.value.active, isFalse);
      expect(
        find.byKey(const ValueKey('vibe-takeover-confirm-dialog')),
        findsOneWidget,
      );
      expect(find.textContaining("Chunyang's MacBook Air"), findsWidgets);

      // Click Take Over -> must arm takeover BEFORE calling reconnect.
      await tester.tap(find.byKey(const ValueKey('vibe-takeover-confirm-btn')));
      await tester.pumpAndSettle();
      expect(model.events, ['arm', 'reconnect']);
      expect(model.armTakeoverCalls, 1);
      expect(model.reconnectCalls, 1);
      expect(model.isVibeAutoReconnectBlocked, isFalse);

      // Re-trigger occupied and click Cancel -> closes with zero extra reconnects.
      model.handleMsgBox(
        {
          'type': kVibeMsgTypeRemoteOccupied,
          'title': 'Remote Occupied',
          'text': '{}',
          'link': '',
        },
        fakeFfi.sessionId,
        fakeFfi.id,
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('vibe-takeover-cancel-btn')));
      await tester.pumpAndSettle();
      expect(model.closeSessionCalls, 1);
      expect(model.reconnectCalls, 1);
    });

    testWidgets(
        'vibe-taken-over halts all auto-reconnects (0 ping-pong) and supports Take Back / Close',
        (tester) async {
      VibeL10n.setTestLocale(VibeLocale.zhCn);
      final fakeFfi = await pumpOverlayHarness(tester);
      final model = fakeFfi.ffiModel;
      model.pi.isSet.value = true;

      // Arm an in-flight transient reconnect countdown before takeover arrives.
      model.scheduleVibeTransientReconnect(
        fakeFfi.sessionId,
        fakeFfi.dialogManager,
        delaySeconds: 2,
        reasonText: 'Network hiccup',
        preferRelay: false,
      );
      expect(model.vibeReconnectState.value.active, isTrue);

      model.handleMsgBox(
        {
          'type': kVibeMsgTypeTakenOver,
          'title': 'Session Taken Over',
          'text': jsonEncode({
            'by_name': 'iPhone 16 Pro',
            'by_platform': 'iOS',
          }),
          'link': '',
        },
        fakeFfi.sessionId,
        fakeFfi.id,
      );
      await tester.pumpAndSettle();

      // Countdown cancelled, capsule hidden, auto-reconnect suppressed.
      expect(model.vibeReconnectState.value.active, isFalse);
      expect(model.isVibeAutoReconnectBlocked, isTrue);
      expect(fakeFfi.inputModel.lastRelativeMouseMode, isFalse);
      expect(
        find.byKey(const ValueKey('vibe-taken-over-dialog')),
        findsOneWidget,
      );
      expect(find.text('连接已断开'), findsOneWidget);
      expect(find.text('当前电脑已被「iPhone 16 Pro」接管。'), findsOneWidget);

      // Even after waiting past the old 2s timer + firing wake/network events,
      // zero automatic reconnects occur (ping-pong impossible).
      await tester.pump(const Duration(seconds: 5));
      if (isMacOS || isIOS) {
        model.onSystemWakeOrNetworkChanged('wake');
        model.onSystemWakeOrNetworkChanged('network_changed');
      }
      expect(model.reconnectCalls, 0);

      // Clicking "重新接管" arms one-shot takeover and reconnects.
      await tester.tap(
        find.byKey(const ValueKey('vibe-taken-over-takeback-btn')),
      );
      await tester.pumpAndSettle();
      expect(model.events, ['arm', 'reconnect']);

      // Re-trigger with empty payload -> falls back to generic copy, Close exits.
      model.handleMsgBox(
        {
          'type': kVibeMsgTypeTakenOver,
          'title': 'Session Taken Over',
          'text': '',
          'link': '',
        },
        fakeFfi.sessionId,
        fakeFfi.id,
      );
      await tester.pumpAndSettle();
      expect(find.text('当前电脑已被其他设备接管。'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('vibe-taken-over-close-btn')));
      await tester.pumpAndSettle();
      expect(model.closeSessionCalls, 1);
      expect(model.reconnectCalls, 1);
    });

    testWidgets(
        'vibe-disconnected-by-owner halts auto-reconnect and offers plain Reconnect / Close',
        (tester) async {
      VibeL10n.setTestLocale(VibeLocale.en);
      final fakeFfi = await pumpOverlayHarness(tester);
      final model = fakeFfi.ffiModel;
      model.pi.isSet.value = true;

      model.scheduleVibeTransientReconnect(
        fakeFfi.sessionId,
        fakeFfi.dialogManager,
        delaySeconds: 1,
        reasonText: 'Interrupted',
        preferRelay: false,
      );

      model.handleMsgBox(
        {
          'type': kVibeMsgTypeDisconnectedByOwner,
          'title': 'Disconnected',
          'text': '',
          'link': '',
        },
        fakeFfi.sessionId,
        fakeFfi.id,
      );
      await tester.pumpAndSettle();

      expect(model.vibeReconnectState.value.active, isFalse);
      expect(model.isVibeAutoReconnectBlocked, isTrue);
      expect(
        find.byKey(const ValueKey('vibe-disconnected-by-owner-dialog')),
        findsOneWidget,
      );
      expect(find.text('Session Disconnected'), findsOneWidget);
      expect(
        find.text('This remote session was disconnected remotely.'),
        findsOneWidget,
      );

      await tester.pump(const Duration(seconds: 3));
      if (isMacOS || isIOS) {
        model.onSystemWakeOrNetworkChanged('network_changed');
      }
      expect(model.reconnectCalls, 0);

      // Reconnect does NOT arm takeover flag (normal reconnect).
      await tester.tap(
        find.byKey(const ValueKey('vibe-disconnected-reconnect-btn')),
      );
      await tester.pumpAndSettle();
      expect(model.events, ['reconnect']);
      expect(model.armTakeoverCalls, 0);

      // Close exits without reconnecting.
      model.handleMsgBox(
        {
          'type': kVibeMsgTypeDisconnectedByOwner,
          'title': 'Disconnected',
          'text': '',
          'link': '',
        },
        fakeFfi.sessionId,
        fakeFfi.id,
      );
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(const ValueKey('vibe-disconnected-close-btn')),
      );
      await tester.pumpAndSettle();
      expect(model.closeSessionCalls, 1);
      expect(model.reconnectCalls, 1);
    });
  });

  group('TO-3 · Cold-review Round 1 regressions (P1 & P2)', () {
    testWidgets(
        'P1: macOS vibeTrayConnect on occupied Mac skips hidden main-window modal and connects directly for P2P handshake fallback',
        (tester) async {
      VibeL10n.setTestLocale(VibeLocale.zhCn);
      tester.view.physicalSize = const Size(1160, 760);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      final executed = <(String, VibeConnectAction, bool)>[];
      final auth = VibeAuthService(
        client: _NoopTestAuthClient(),
        persistence: _MemoryTestAuthPersistence(
          user: const VibeUserProfile(
            uid: 'u_1',
            name: 'chunyang',
            displayName: 'Chunyang',
            maskedPhone: '138****8000',
          ),
        ),
      );
      addTearDown(auth.dispose);

      final devicesController = VibeDevicesController(
        fetchVrDevices: () async => VrDevicesResponse(
          devices: [_makeOccupiedMac(id: '111222333')],
          ttlSeconds: 90,
          serverTime: 1767100080,
        ),
        queryHbbsOnlines: (_) async {},
        loadLocalPeers: () {},
        getWssEnabled: () async => true,
        getIsLoggedIn: () => true,
        getMyId: () => '999888777',
        getAbPeers: () => const [],
        getFavPeers: () => const [],
        getRecentPeers: () => const [],
      );
      addTearDown(devicesController.dispose);
      await devicesController.refresh();

      await tester.pumpWidget(
        MaterialApp(
          theme: MyTheme.lightTheme,
          home: VibeHomeWorkbench(
            authService: auth,
            devicesController: devicesController,
            permissionProbe: () => const VibePermissionSnapshot(
              screenRecording: true,
              accessibility: true,
              inputMonitoring: true,
            ),
            bindNativeMenuChannel: true,
            enableLiveRuntime: false,
            onConnectExecutor: (
              peerId,
              action, {
              required takeoverActiveSession,
            }) async {
              executed.add((peerId, action, takeoverActiveSession));
            },
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Dispatch native status-bar tray connect event over `viberemote/host`.
      const codec = StandardMethodCodec();
      final encoded = codec.encodeMethodCall(
        const MethodCall('vibeTrayConnect', {
          'id': '111222333',
          'action': 'desktop',
        }),
      );
      await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
        'viberemote/host',
        encoded,
        (_) {},
      );
      await tester.pumpAndSettle();

      // Main window MUST NOT mount a takeover modal (would hang when hidden).
      expect(
        find.byKey(const ValueKey('vibe-takeover-confirm-dialog')),
        findsNothing,
      );
      if (isMacOS) {
        expect(
          executed,
          [('111222333', VibeConnectAction.desktop, false)],
        );
      }
    });

    test(
        'P2: disconnectAllRemoteSessions reports cleared=false when device is already offline (queued=false, online=false)',
        () async {
      var offlineAfterCall = false;
      final controller = VibeDevicesController(
        fetchVrDevices: () async => VrDevicesResponse(
          devices: [
            _makeOccupiedMac(
              id: '111222333',
              online: !offlineAfterCall,
              sessions: offlineAfterCall
                  ? const []
                  : const [
                      VibeRemoteSessionInfo(
                        connId: 12,
                        peerId: '888777666',
                        peerName: 'Mac A',
                        platform: 'macOS',
                      ),
                    ],
            ),
          ],
          ttlSeconds: 90,
          serverTime: 1767100080,
        ),
        queryHbbsOnlines: (_) async {},
        loadLocalPeers: () {},
        getWssEnabled: () async => true,
        getIsLoggedIn: () => true,
        getMyId: () => '999888777',
        getAbPeers: () => const [],
        getFavPeers: () => const [],
        getRecentPeers: () => const [],
        disconnectAllExecutor: (_) async {
          offlineAfterCall = true;
          return const VibeDisconnectAllResult(
            ok: true,
            queued: false,
            online: false,
            sessionCount: 0,
            statusCode: 200,
          );
        },
      );
      addTearDown(controller.dispose);

      await controller.refresh();
      expect(controller.devices.single.isRemotelyControlled, isTrue);

      final result = await controller.disconnectAllRemoteSessions('111222333');
      expect(result.ok, isTrue);
      expect(result.queued, isFalse);
      expect(result.online, isFalse);
      expect(result.cleared, isFalse);
      expect(controller.devices.single.online, isFalse);
    });

    testWidgets(
        'P2: macOS & iOS emit deviceDisconnectAllOfflineToast (not success toast) when disconnect-all returns online=false',
        (tester) async {
      VibeL10n.setTestLocale(VibeLocale.zhCn);
      final macNotices = <String>[];
      final iosNotices = <String>[];

      VibeDevicesController buildOfflineController() {
        var nowOffline = false;
        return VibeDevicesController(
          fetchVrDevices: () async => VrDevicesResponse(
            devices: [
              _makeOccupiedMac(
                id: '111222333',
                online: !nowOffline,
                sessions: nowOffline
                    ? const []
                    : const [
                        VibeRemoteSessionInfo(
                          connId: 12,
                          peerId: '888777666',
                          peerName: 'Mac A',
                          platform: 'macOS',
                        ),
                      ],
              ),
            ],
            ttlSeconds: 90,
            serverTime: 1767100080,
          ),
          queryHbbsOnlines: (_) async {},
          loadLocalPeers: () {},
          getWssEnabled: () async => true,
          getIsLoggedIn: () => true,
          getMyId: () => '999888777',
          getAbPeers: () => const [],
          getFavPeers: () => const [],
          getRecentPeers: () => const [],
          disconnectAllExecutor: (_) async {
            nowOffline = true;
            return const VibeDisconnectAllResult(
              ok: true,
              queued: false,
              online: false,
              sessionCount: 0,
              statusCode: 200,
            );
          },
        );
      }

      final auth = VibeAuthService(
        client: _NoopTestAuthClient(),
        persistence: _MemoryTestAuthPersistence(
          user: const VibeUserProfile(
            uid: 'u_1',
            name: 'chunyang',
            displayName: 'Chunyang',
            maskedPhone: '138****8000',
          ),
        ),
      );
      addTearDown(auth.dispose);

      // 1. macOS VibeHomeWorkbench
      tester.view.physicalSize = const Size(1160, 760);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });
      final macController = buildOfflineController();
      addTearDown(macController.dispose);
      await macController.refresh();

      await tester.pumpWidget(
        MaterialApp(
          theme: MyTheme.lightTheme,
          home: VibeHomeWorkbench(
            authService: auth,
            devicesController: macController,
            permissionProbe: () => const VibePermissionSnapshot(
              screenRecording: true,
              accessibility: true,
              inputMonitoring: true,
            ),
            bindNativeMenuChannel: false,
            enableLiveRuntime: false,
            onNotice: macNotices.add,
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(
        find.byKey(const ValueKey('vibe-device-disconnect-all-111222333')),
      );
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(const ValueKey('vibe-disconnect-all-confirm-btn')),
      );
      await tester.pumpAndSettle();

      expect(macNotices, [VibeL10n.zhCn.deviceDisconnectAllOfflineToast]);
      expect(
        macNotices,
        isNot(contains(VibeL10n.zhCn.deviceDisconnectAllSuccessToast)),
      );

      // 2. iOS VibeIosHomePage
      tester.view.physicalSize = const Size(393, 852);
      final iosController = buildOfflineController();
      addTearDown(iosController.dispose);
      await iosController.refresh();

      await tester.pumpWidget(
        MaterialApp(
          theme: MyTheme.lightTheme,
          home: VibeIosHomePage(
            authService: auth,
            devicesController: iosController,
            enableLiveRuntime: false,
            initialSvcStatus: SvcStatus.ready,
            onNotice: iosNotices.add,
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(
        find.byKey(const ValueKey('vibe-device-disconnect-all-111222333')),
      );
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(const ValueKey('vibe-disconnect-all-confirm-btn')),
      );
      await tester.pumpAndSettle();

      expect(iosNotices, [VibeL10n.zhCn.deviceDisconnectAllOfflineToast]);
      expect(
        iosNotices,
        isNot(contains(VibeL10n.zhCn.deviceDisconnectAllSuccessToast)),
      );
    });

    testWidgets(
        'P2: FfiModel.resetForNewMobileSession (used by FFI.mobileReset) clears isVibeAutoReconnectBlocked on singleton reuse',
        (tester) async {
      final overlayKeyState = OverlayKeyState();
      final dialogManager = OverlayDialogManager()
        ..setOverlayState(overlayKeyState);
      final fakeFfi = _FakeTakeoverFFI(dialogManager: dialogManager);
      addTearDown(fakeFfi.ffiModel.dispose);

      await tester.pumpWidget(
        MaterialApp(
          theme: MyTheme.lightTheme,
          home: Scaffold(body: Overlay(key: overlayKeyState.key)),
        ),
      );
      await tester.pump();

      fakeFfi.ffiModel.handleMsgBox(
        {
          'type': kVibeMsgTypeTakenOver,
          'title': 'Session Taken Over',
          'text': jsonEncode({'by_name': 'Mac Studio', 'by_platform': 'macOS'}),
          'link': '',
        },
        fakeFfi.sessionId,
        '111222333',
      );
      await tester.pumpAndSettle();
      expect(fakeFfi.ffiModel.isVibeAutoReconnectBlocked, isTrue);

      // Reusing the singleton mobile FFI for a fresh session must clear the
      // terminal auto-reconnect guard and restore first-image waiting state.
      fakeFfi.ffiModel.waitForFirstImage.value = false;
      fakeFfi.ffiModel.resetForNewMobileSession();
      expect(fakeFfi.ffiModel.isVibeAutoReconnectBlocked, isFalse);
      expect(fakeFfi.ffiModel.waitForFirstImage.value, isTrue);
      expect(fakeFfi.ffiModel.waitForImageDialogShow.value, isTrue);
    });
  });
}
