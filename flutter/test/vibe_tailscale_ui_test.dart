import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_hbb/common.dart';
import 'package:flutter_hbb/common/vibe_benchmark_recorder.dart';
import 'package:flutter_hbb/common/vibe_glass/vibe_glass_theme.dart';
import 'package:flutter_hbb/common/vibe_l10n/vibe_l10n.dart';
import 'package:flutter_hbb/common/vibe_p2p_diagnostics.dart';
import 'package:flutter_hbb/common/vibe_quality.dart';
import 'package:flutter_hbb/common/vibe_tailscale_controller.dart';
import 'package:flutter_hbb/desktop/pages/vibe_devices_controller.dart';
import 'package:flutter_hbb/desktop/pages/vibe_home_workbench.dart';
import 'package:flutter_hbb/desktop/widgets/vibe_network_hud.dart';
import 'package:flutter_hbb/desktop/widgets/vibe_p2p_diagnostics_card.dart';
import 'package:flutter_hbb/desktop/widgets/vibe_tailscale_security_dialogs.dart';
import 'package:flutter_hbb/desktop/widgets/vibe_tailscale_settings_card.dart';
import 'package:flutter_hbb/models/model.dart';
import 'package:flutter_hbb/models/state_model.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:uuid/uuid.dart';

final _testSessionId = UuidValue('00000000-0000-4000-8000-000000000077');

class _FakeFFI implements FFI {
  @override
  UuidValue get sessionId => _testSessionId;

  @override
  String get id => '555666777';

  @override
  late final FfiModel ffiModel = FfiModel(WeakReference(this));

  @override
  late final QualityMonitorModel qualityMonitorModel =
      QualityMonitorModel(WeakReference(this));

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeTailscaleBridge implements VibeTailscaleBridge {
  _FakeTailscaleBridge({
    this.statusJson = '{}',
    this.configJson = '{}',
    this.peersJson = '{"count":0,"peers":[]}',
  });

  String statusJson;
  String configJson;
  String peersJson;

  final List<String> setConfigCalls = [];
  int scanCalls = 0;
  final List<String> tofuDecisions = [];
  final List<String> forgetPeerCalls = [];

  void Function(Map<String, dynamic> evt)? onStateHandler;
  void Function(Map<String, dynamic> evt)? onTofuHandler;
  void Function(Map<String, dynamic> evt)? onPkChangedHandler;
  bool unregistered = false;

  @override
  bool get isSupported => true;

  @override
  Future<String> getStatusJson() async => statusJson;

  @override
  Future<String> getConfigJson() async => configJson;

  @override
  Future<String> getPeersJson() async => peersJson;

  @override
  Future<void> setConfigJson(String json) async {
    setConfigCalls.add(json);
    configJson = json;
  }

  @override
  Future<void> triggerScan() async {
    scanCalls++;
  }

  @override
  Future<void> submitTofuDecisionJson(String json) async {
    tofuDecisions.add(json);
  }

  @override
  Future<void> forgetPeer(String peerIdOrStar) async {
    forgetPeerCalls.add(peerIdOrStar);
  }

  @override
  void registerEventHandlers({
    required void Function(Map<String, dynamic> evt) onState,
    required void Function(Map<String, dynamic> evt) onTofuConfirm,
    required void Function(Map<String, dynamic> evt) onPkChanged,
  }) {
    onStateHandler = onState;
    onTofuHandler = onTofuConfirm;
    onPkChangedHandler = onPkChanged;
  }

  @override
  void unregisterEventHandlers() {
    unregistered = true;
    onStateHandler = null;
    onTofuHandler = null;
    onPkChangedHandler = null;
  }
}

Widget _wrapGlassApp({
  required Widget child,
  VibeGlassTheme glass = VibeGlassTheme.light,
  VibeStrings l10n = VibeL10n.zhCn,
}) {
  final locale = identical(l10n, VibeL10n.en) ? VibeLocale.en : VibeLocale.zhCn;
  return MaterialApp(
    theme: ThemeData(
      brightness: glass.brightness,
      extensions: [glass],
    ),
    home: VibeL10nScope(
      locale: locale,
      strings: l10n,
      child: Scaffold(body: Center(child: child)),
    ),
  );
}

VibeDeviceItem _makeDevice({
  required String id,
  required String alias,
  bool online = true,
}) {
  return VibeDeviceItem(
    id: id,
    alias: alias,
    hostname: 'mac-$id',
    username: 'dev',
    platform: 'Mac OS',
    os: 'macOS 15.3',
    cpu: 'Apple M3 Max',
    memory: '64 GB',
    version: '1.5.28',
    inAddressBook: true,
    online: online,
    lastHeartbeatAt: 1700000060,
    presenceSource: VibePresenceSource.vrApi,
    vrApiBacked: true,
  );
}

const _runningStatusJson = '''
{
  "installed": true,
  "running": true,
  "backend_state": "Running",
  "detection_tier": "localapi_standalone",
  "self_tailscale_ip_masked": "100.64.*.*",
  "tailnet_name_masked": "tailnet-***",
  "online_peers_count": 4,
  "direct_peers_count": 2,
  "listening_port": 21120,
  "policy": "auto"
}
''';

const _defaultConfigJson = '''
{
  "policy": "auto",
  "listen_port": 21120,
  "allow_peer_relay": true,
  "prefer_ipv6_fallback": true,
  "enable_tailnet_discovery": true
}
''';

const _samplePeersJson = '''
{
  "count": 2,
  "peers": [
    {
      "peer_id": "111222333",
      "device_name": "Studio-Mac",
      "pk_fingerprint": "A3F9-7C12-88B0-4E51",
      "tailscale_ips_masked": ["100.64.*.*"],
      "listen_port": 21120,
      "trust_source": "rs_pk_verified",
      "updated_at_ms": 1700000000000
    },
    {
      "peer_id": "444555666",
      "device_name": "Home-MBP",
      "pk_fingerprint": "9D21-4B88-C10F-77A2",
      "tailscale_ips_masked": ["100.64.*.*"],
      "listen_port": 21120,
      "trust_source": "tofu_user_approved",
      "updated_at_ms": 1700000005000
    }
  ]
}
''';

void main() {
  group('VibeTailscaleController', () {
    test('parses status, config, trusted peers, and handles policy & cache actions',
        () async {
      final bridge = _FakeTailscaleBridge(
        statusJson: _runningStatusJson,
        configJson: _defaultConfigJson,
        peersJson: _samplePeersJson,
      );
      final controller = VibeTailscaleController(bridge: bridge);
      addTearDown(controller.dispose);

      await controller.initialize();

      expect(controller.status.installed, isTrue);
      expect(controller.status.running, isTrue);
      expect(controller.status.detectionTier, 'localapi_standalone');
      expect(controller.status.directPeersCount, 2);
      expect(controller.config.policy, VibeTailscalePolicy.auto);
      expect(controller.config.listenPort, 21120);
      expect(controller.trustedPeers, hasLength(2));
      expect(controller.isPeerTailnetReachable('111 222 333'), isTrue);
      expect(controller.isPeerTailnetReachable('999888777'), isFalse);

      await controller.setPolicy(VibeTailscalePolicy.strictTailscale);
      expect(controller.config.policy, VibeTailscalePolicy.strictTailscale);
      expect(bridge.setConfigCalls, hasLength(1));
      final saved =
          jsonDecode(bridge.setConfigCalls.single) as Map<String, dynamic>;
      expect(saved['policy'], 'strict_tailscale');

      await controller.setPolicy(VibeTailscalePolicy.off);
      expect(controller.isTailnetActive, isFalse);
      expect(controller.isPeerTailnetReachable('111222333'), isFalse);

      await controller.forgetPeer('111222333');
      expect(bridge.forgetPeerCalls, ['111222333']);
      expect(controller.trustedPeers, hasLength(1));

      await controller.clearAllTrustedPeers();
      expect(bridge.forgetPeerCalls, ['111222333', '*']);
      expect(controller.trustedPeers, isEmpty);
    });

    test('handles state scan event, TOFU confirmation & PK changed events',
        () async {
      final bridge = _FakeTailscaleBridge(
        statusJson: _runningStatusJson,
        configJson: _defaultConfigJson,
      );
      final controller = VibeTailscaleController(bridge: bridge);
      addTearDown(controller.dispose);
      await controller.initialize();

      await controller.triggerScan();
      expect(bridge.scanCalls, 1);
      expect(controller.isScanning, isTrue);

      bridge.onStateHandler!({
        'name': 'vibe_tailscale_state',
        'status': jsonDecode(_runningStatusJson),
        'config': jsonDecode(_defaultConfigJson),
        'trusted_peers': jsonDecode(_samplePeersJson),
        'discovered_peers': [
          {
            'peer_id': '777888999',
            'device_name': 'Lab-MacMini',
            'tailscale_ip': '100.64.0.42',
            'listen_port': 21120,
            'pk_fingerprint': 'ABCD-1234-EF56-7890',
            'os': 'macos',
            'accepting_incoming': true,
            'path': 'direct',
          },
        ],
      });

      expect(controller.isScanning, isFalse);
      expect(controller.discoveredPeers, hasLength(1));
      expect(controller.discoveredPeers.single.deviceName, 'Lab-MacMini');
      expect(controller.discoveredPeers.single.connectTarget, '100.64.0.42');

      // TOFU event + idempotent decision submission
      bridge.onTofuHandler!({
        'name': 'tailscale_tofu_confirm',
        'trace_id': 'trace-001',
        'peer_id': '777888999',
        'ts_ip_masked': '100.64.*.*',
        'pk_fingerprint': 'ABCD-1234-EF56-7890',
        'host_observed_ts_path': 'direct',
      });
      expect(controller.activeTofuRequest?.traceId, 'trace-001');
      await controller.submitTofuDecision('trace-001', true);
      await controller.submitTofuDecision('trace-001', false);
      expect(bridge.tofuDecisions, hasLength(1));
      expect(
        jsonDecode(bridge.tofuDecisions.single),
        {'trace_id': 'trace-001', 'accept': true},
      );
      expect(controller.activeTofuRequest, isNull);

      // PK changed event
      bridge.onPkChangedHandler!({
        'name': 'vibe_tailscale_pk_changed',
        'peer_id': '111222333',
        'expected_fp': 'AAAA-BBBB-CCCC-DDDD',
        'observed_fp': '1111-2222-3333-4444',
      });
      expect(controller.activePkChangedAlert?.peerId, '111222333');
      controller.dismissPkChangedAlert();
      expect(controller.activePkChangedAlert, isNull);
    });
  });

  group('HUD 3 Tailscale states & hot-swap Toast classification', () {
    test('classifies P2P/TS, P2P/TS-Relay, TS/DERP accurately even when direct=true',
        () {
      expect(
        resolveTransportLabel(direct: true, streamType: 'P2P/TS'),
        'P2P · Tailscale',
      );
      expect(isP2pTransportLabel('P2P · Tailscale'), isTrue);

      expect(
        resolveTransportLabel(
          direct: true,
          streamType: 'P2P/TS-Relay',
          l10n: VibeL10n.zhCn,
        ),
        'Tailscale · 节点中继',
      );
      expect(
        resolveTransportLabel(
          direct: true,
          streamType: 'P2P/TS-Relay',
          l10n: VibeL10n.en,
        ),
        'Tailscale · PeerRelay',
      );
      expect(isP2pTransportLabel('Tailscale · 节点中继'), isFalse);
      expect(isP2pTransportLabel('Tailscale · PeerRelay'), isFalse);

      // CRITICAL: TS/DERP must NEVER be treated as P2P even if direct=true.
      expect(
        resolveTransportLabel(direct: true, streamType: 'TS/DERP'),
        'Tailscale · DERP',
      );
      expect(isP2pTransportLabel('Tailscale · DERP'), isFalse);
      expect(isTailscaleDerpLabel('Tailscale · DERP'), isTrue);

      // Benchmark sanitizer compatibility
      expect(sanitizeVibeBenchmarkTransport('P2P/TS'), 'P2P · Tailscale');
      expect(
        sanitizeVibeBenchmarkTransport('P2P/TS-Relay'),
        'Tailscale · PeerRelay',
      );
      expect(sanitizeVibeBenchmarkTransport('TS/DERP'), 'Tailscale · DERP');
    });

    testWidgets('VibeNetworkHud renders emerald / cyan / amber dots for 3 Tailscale states',
        (tester) async {
      final ffi = _FakeFFI();
      ffi.qualityMonitorModel.setShow(true);

      // 1. P2P/TS -> emerald dot
      ffi.ffiModel.setConnectionType('555666777', true, true, 'P2P/TS');
      await tester.pumpWidget(
        _wrapGlassApp(
          child: VibeNetworkHud(qualityMonitorModel: ffi.qualityMonitorModel),
          glass: VibeGlassTheme.light,
        ),
      );
      expect(find.text('P2P · Tailscale'), findsOneWidget);
      var dot = tester.widget<Container>(find.byKey(VibeNetworkHud.statusDotKey));
      expect((dot.decoration as BoxDecoration).color, VibeGlassTheme.light.mint);

      // 2. P2P/TS-Relay -> cyan dot (brandOrbitEnd)
      ffi.ffiModel.setConnectionType('555666777', true, true, 'P2P/TS-Relay');
      ffi.qualityMonitorModel.notifyTransportChanged();
      await tester.pump();
      expect(find.text('Tailscale · 节点中继'), findsOneWidget);
      dot = tester.widget<Container>(find.byKey(VibeNetworkHud.statusDotKey));
      expect(
        (dot.decoration as BoxDecoration).color,
        VibeGlassTheme.light.brandOrbitEnd,
      );

      // 3. TS/DERP with direct=true -> amber dot & amber text (never green!)
      ffi.ffiModel.setConnectionType('555666777', true, true, 'TS/DERP');
      ffi.qualityMonitorModel.notifyTransportChanged();
      await tester.pump();
      expect(find.text('Tailscale · DERP'), findsOneWidget);
      dot = tester.widget<Container>(find.byKey(VibeNetworkHud.statusDotKey));
      expect(
        (dot.decoration as BoxDecoration).color,
        VibeGlassTheme.light.amber,
      );
      final transportText =
          tester.widget<Text>(find.byKey(VibeNetworkHud.transportKey));
      expect(transportText.style?.color, VibeGlassTheme.light.amber);
    });

    test('QualityMonitorModel triggers P2P upgrade on P2P/TS, suppresses on TS/DERP',
        () {
      final ffi = _FakeFFI();
      final upgraded = <String>[];
      ffi.qualityMonitorModel.onP2pUpgraded = upgraded.add;

      // Start on Relay
      ffi.ffiModel.setConnectionType('555666777', true, false, '');

      // Switching to TS/DERP even with direct='true' must NOT fire P2P upgrade
      ffi.qualityMonitorModel.updateQualityStatus({
        'stream_type': 'TS/DERP',
        'direct': 'true',
        'p2p_upgrade_state': 'upgraded',
      });
      expect(upgraded, isEmpty);

      // Upgrading to P2P/TS MUST fire P2P upgrade with 'P2P · Tailscale'
      ffi.qualityMonitorModel.updateQualityStatus({
        'stream_type': 'P2P/TS',
        'direct': 'true',
        'p2p_upgrade_state': 'upgraded',
      });
      expect(upgraded, ['P2P · Tailscale']);
    });
  });

  group('Diagnostics drawer Tailscale & Zero-Server section', () {
    testWidgets('hides Tailscale section when undetected & off; renders Zero-Server badge & edit callback when active',
        (tester) async {
      final ffi = _FakeFFI();
      ffi.ffiModel.setConnectionType('555666777', true, true, 'P2P/TS');

      // Hidden when Tailscale not detected under default auto policy (no clutter
      // for users who never installed Tailscale) and omitted from exported report
      const undetectedAutoSnap = VibeP2pDiagnosticsSnapshot(
        tailscaleDetected: false,
        tailscaleZeroServer: false,
        tailscalePolicy: 'auto',
      );
      expect(undetectedAutoSnap.showTailscaleSection, isFalse);
      await tester.pumpWidget(
        _wrapGlassApp(
          child: VibeP2pDiagnosticsCard(
            snapshot: undetectedAutoSnap,
            qualityMonitorModel: ffi.qualityMonitorModel,
            currentlyDirect: true,
            onClose: () {},
          ),
        ),
      );
      expect(find.byKey(VibeP2pDiagnosticsCard.tailscaleSectionKey), findsNothing);
      final cleanReport = formatVibeSanitizedDiagnosticReport(
        snapshot: undetectedAutoSnap,
        telemetry: QualityMonitorData(),
        transportLabel: 'P2P · LAN',
        l10n: VibeL10n.zhCn,
      );
      expect(cleanReport, isNot(contains('Tailscale 复用')));

      // Hidden when Tailscale not detected and policy off
      await tester.pumpWidget(
        _wrapGlassApp(
          child: VibeP2pDiagnosticsCard(
            snapshot: const VibeP2pDiagnosticsSnapshot(
              tailscaleDetected: false,
              tailscaleZeroServer: false,
              tailscalePolicy: 'off',
            ),
            qualityMonitorModel: ffi.qualityMonitorModel,
            currentlyDirect: true,
            onClose: () {},
          ),
        ),
      );
      expect(find.byKey(VibeP2pDiagnosticsCard.tailscaleSectionKey), findsNothing);

      // Shown when detected & zero_server=true
      var editClicked = false;
      final tsSnap = VibeP2pDiagnosticsSnapshot.fromJson(const {
        'peer_id_masked': '111***333',
        'stage': 'steady',
        'active_transport': 'P2P/TS',
        'tailscale_detected': true,
        'tailscale_peer_path': 'derp',
        'tailscale_derp_region': 'hkg',
        'tailscale_zero_server': true,
        'tailscale_policy': 'strict_tailscale',
      });

      await tester.pumpWidget(
        _wrapGlassApp(
          child: VibeP2pDiagnosticsCard(
            snapshot: tsSnap,
            qualityMonitorModel: ffi.qualityMonitorModel,
            currentlyDirect: true,
            onClose: () {},
            onEditTailscalePolicy: () => editClicked = true,
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(
        find.byKey(VibeP2pDiagnosticsCard.tailscaleSectionKey),
        findsOneWidget,
      );
      expect(find.text('DERP (hkg)'), findsOneWidget);
      expect(
        find.byKey(VibeP2pDiagnosticsCard.tailscaleZeroServerBadgeKey),
        findsOneWidget,
      );
      expect(find.text('零服务端直连 · 阿里云中继 0 B'), findsOneWidget);

      await tester.tap(
        find.byKey(VibeP2pDiagnosticsCard.tailscaleEditPolicyButtonKey),
      );
      expect(editClicked, isTrue);

      // Sanitized diagnostic report includes Tailscale metadata and masks raw IPs
      final report = formatVibeSanitizedDiagnosticReport(
        snapshot: tsSnap.copyWith(localEgressMasked: const ['100.64.12.34']),
        telemetry: QualityMonitorData(),
        transportLabel: 'P2P · Tailscale',
        l10n: VibeL10n.zhCn,
      );
      expect(report, contains('Tailscale 复用'));
      expect(report, contains('DERP (hkg)'));
      expect(report, contains('zero_server=true'));
      expect(report, isNot(contains('100.64.12.34')));
    });
  });

  group('Starport workbench Tailnet device pills & discovered section', () {
    testWidgets('shows Tailnet Direct / Offline Direct pills, scan button, and discovered Macs',
        (tester) async {
      tester.view.physicalSize = const Size(1240, 820);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      var scanTapped = false;
      String? connectedTarget;
      VibeTailscaleDiscoveredPeer? connectedDiscovered;

      await tester.pumpWidget(
        MaterialApp(
          theme: MyTheme.lightTheme,
          home: VibeL10nScope(
            locale: VibeLocale.zhCn,
            strings: VibeL10n.zhCn,
            child: VibeHomeWorkbenchView(
              devices: [
                _makeDevice(id: '111222333', alias: 'Office-Mac', online: true),
                _makeDevice(id: '444555666', alias: 'Home-MBP', online: false),
              ],
              serverTime: 1700000080,
              isLoading: false,
              isRefreshing: false,
              myId: '999888777',
              gatewayHost: 'vr.example.test:9443',
              svcStatus: SvcStatus.ready,
              svcStopped: false,
              wssEnabled: true,
              isLoggedIn: true,
              userName: 'tester',
              apiServerConfigured: true,
              hasWhitelist: true,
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
              onConnect: (id, _) => connectedTarget = id,
              onCopyMyId: () {},
              onLogin: () {},
              onLogout: () {},
              onRequestPermission: (_) {},
              onCycleThemeMode: () {},
              settingsBuilder: (_) => const SizedBox(),
              tailscaleRunning: true,
              tailscalePolicy: VibeTailscalePolicy.auto,
              tailscaleTrustedPeerIds: const {'111222333', '444555666'},
              tailscaleDiscoveredPeers: const [
                VibeTailscaleDiscoveredPeer(
                  peerId: '777888999',
                  deviceName: 'Lab-MacMini',
                  tailscaleIp: '100.64.0.42',
                  listenPort: 21120,
                  pkFingerprint: 'ABCD-1234-EF56-7890',
                  path: 'direct',
                ),
              ],
              onScanTailnet: () => scanTapped = true,
              onConnectTailnetDiscovered: (peer) => connectedDiscovered = peer,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Online trusted card -> Tailnet 直连
      expect(
        find.byKey(const ValueKey('vibe-device-tailnet-pill-111222333')),
        findsOneWidget,
      );
      expect(find.text('Tailnet 直连'), findsOneWidget);

      // Offline trusted card -> Tailnet 离线直连 and remains clickable!
      expect(
        find.byKey(const ValueKey('vibe-device-tailnet-pill-444555666')),
        findsOneWidget,
      );
      expect(find.text('Tailnet 离线直连'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('vibe-action-desktop-444555666')));
      expect(connectedTarget, '444555666');

      // Scan button
      await tester.tap(find.byKey(const ValueKey('vibe-tailscale-scan-button')));
      expect(scanTapped, isTrue);

      // Discovered Macs section
      expect(
        find.byKey(const ValueKey('vibe-tailscale-discovered-section')),
        findsOneWidget,
      );
      expect(find.text('同 Tailnet 发现的 Mac'), findsOneWidget);
      expect(find.text('Lab-MacMini'), findsOneWidget);

      final connectDiscoveredBtn =
          find.byKey(const ValueKey('vibe-tailscale-discovered-connect-777888999'));
      await tester.ensureVisible(connectDiscoveredBtn);
      await tester.tap(connectDiscoveredBtn);
      expect(connectedDiscovered?.peerId, '777888999');
    });

    test('VibeTailscaleDiscoveredPeer parses VRTS1_DISCOVER fields and formats custom ports & IPv6',
        () {
      final v4Custom = VibeTailscaleDiscoveredPeer.fromJson(const {
        'peer_id': '',
        'device_id_masked': '888***666',
        'device_name': 'Studio-Mac',
        'vibe_version': '1.5.36',
        'tailscale_ip': '100.64.0.88',
        'listen_port': 21125,
        'pk_fingerprint': 'A3F9-7C12-88B0-4E51',
        'os': 'macos',
        'accepting_incoming': true,
        'path': 'direct',
      });
      expect(v4Custom.peerId, '888***666');
      expect(v4Custom.deviceIdMasked, '888***666');
      expect(v4Custom.vibeVersion, '1.5.36');
      expect(v4Custom.connectTarget, '100.64.0.88:21125');
      expect(v4Custom.displayAddress, '100.64.0.88:21125');

      final v6Custom = VibeTailscaleDiscoveredPeer.fromJson(const {
        'peer_id': '',
        'device_id_masked': '999***111',
        'device_name': 'Mini-IPv6',
        'tailscale_ip': 'fd7a:115c:a1e0::42',
        'listen_port': 21130,
      });
      expect(v6Custom.connectTarget, '[fd7a:115c:a1e0::42]:21130');
      expect(v6Custom.displayAddress, '[fd7a:115c:a1e0::42]:21130');
    });

    testWidgets('deduplicates discovered peers already in account device book and shows offline discovered Macs',
        (tester) async {
      tester.view.physicalSize = const Size(1240, 820);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      await tester.pumpWidget(
        MaterialApp(
          theme: MyTheme.lightTheme,
          home: VibeL10nScope(
            locale: VibeLocale.zhCn,
            strings: VibeL10n.zhCn,
            child: VibeHomeWorkbenchView(
              devices: [
                _makeDevice(id: '111222333', alias: 'Office-Mac', online: true),
              ],
              serverTime: 1700000080,
              isLoading: false,
              isRefreshing: false,
              myId: '999888777',
              gatewayHost: 'vr.example.test:9443',
              svcStatus: SvcStatus.notReady,
              svcStopped: false,
              wssEnabled: true,
              isLoggedIn: true,
              userName: 'tester',
              apiServerConfigured: true,
              hasWhitelist: true,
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
              onCopyMyId: () {},
              onLogin: () {},
              onLogout: () {},
              onRequestPermission: (_) {},
              onCycleThemeMode: () {},
              settingsBuilder: (_) => const SizedBox(),
              tailscaleRunning: true,
              tailscalePolicy: VibeTailscalePolicy.auto,
              tailscaleTrustedPeerIds: const {'111222333'},
              tailscaleDiscoveredPeers: const [
                // Already in `devices` -> must be deduplicated out of discovered section
                VibeTailscaleDiscoveredPeer(
                  peerId: '111222333',
                  deviceName: 'Office-Mac-Dup',
                  tailscaleIp: '100.64.0.11',
                  path: 'direct',
                ),
                // Brand new Mac with masked ID -> must appear in discovered section
                VibeTailscaleDiscoveredPeer(
                  peerId: '777***999',
                  deviceIdMasked: '777***999',
                  deviceName: 'New-Tailnet-Mac',
                  tailscaleIp: '100.64.0.77',
                  path: 'direct',
                ),
              ],
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(
        find.byKey(const ValueKey('vibe-tailscale-discovered-section')),
        findsOneWidget,
      );
      expect(find.text('Office-Mac-Dup'), findsNothing);
      expect(find.text('New-Tailnet-Mac'), findsOneWidget);
    });
  });

  group('VibeTailscaleSettingsCard', () {
    testWidgets('renders collapsed 2-line state when Tailscale is not running',
        (tester) async {
      final bridge = _FakeTailscaleBridge(
        statusJson: '{"installed": false, "running": false}',
      );
      final controller = VibeTailscaleController(bridge: bridge);
      addTearDown(controller.dispose);
      await controller.initialize();

      await tester.pumpWidget(
        _wrapGlassApp(
          child: SizedBox(
            width: 680,
            child: VibeTailscaleSettingsCard(controller: controller),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(
        find.byKey(VibeTailscaleSettingsCard.notRunningCardKey),
        findsOneWidget,
      );
      expect(find.text('未检测到运行中的 Tailscale'), findsOneWidget);
      expect(find.byKey(VibeTailscaleSettingsCard.policyAutoKey), findsNothing);
    });

    testWidgets(
        'keeps policy switcher accessible when Tailscale stops under strict_tailscale so user is never locked out',
        (tester) async {
      final bridge = _FakeTailscaleBridge(
        statusJson: '{"installed": false, "running": false}',
        configJson: '{"policy": "strict_tailscale", "listen_port": 21120}',
      );
      final controller = VibeTailscaleController(bridge: bridge);
      addTearDown(controller.dispose);
      await controller.initialize();

      await tester.pumpWidget(
        _wrapGlassApp(
          child: SingleChildScrollView(
            child: SizedBox(
              width: 680,
              child: VibeTailscaleSettingsCard(controller: controller),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Must NOT collapse into non-interactive card under strict_tailscale
      expect(
        find.byKey(VibeTailscaleSettingsCard.notRunningCardKey),
        findsNothing,
      );
      expect(find.byKey(VibeTailscaleSettingsCard.cardKey), findsOneWidget);
      expect(find.text('未检测到运行中的 Tailscale'), findsOneWidget);
      expect(
        find.byKey(VibeTailscaleSettingsCard.strictWarningKey),
        findsOneWidget,
      );

      // User can recover by switching back to auto; with no trusted peers and
      // Tailscale still not running, it collapses cleanly afterward.
      await tester.tap(find.byKey(VibeTailscaleSettingsCard.policyAutoKey));
      await tester.pumpAndSettle();
      expect(controller.config.policy, VibeTailscalePolicy.auto);
      expect(
        find.byKey(VibeTailscaleSettingsCard.notRunningCardKey),
        findsOneWidget,
      );
    });

    testWidgets('switches policies, shows strict warning, validates port & forgets peers',
        (tester) async {
      final bridge = _FakeTailscaleBridge(
        statusJson: _runningStatusJson,
        configJson: _defaultConfigJson,
        peersJson: _samplePeersJson,
      );
      final controller = VibeTailscaleController(bridge: bridge);
      addTearDown(controller.dispose);
      await controller.initialize();

      await tester.pumpWidget(
        _wrapGlassApp(
          child: SingleChildScrollView(
            child: SizedBox(
              width: 680,
              child: VibeTailscaleSettingsCard(controller: controller),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('已运行 · Direct 2 台'), findsOneWidget);
      expect(
        find.byKey(VibeTailscaleSettingsCard.strictWarningKey),
        findsNothing,
      );

      // Select strict_tailscale -> amber warning appears
      await tester.tap(find.byKey(VibeTailscaleSettingsCard.policyStrictKey));
      await tester.pumpAndSettle();
      expect(controller.config.policy, VibeTailscalePolicy.strictTailscale);
      expect(
        find.byKey(VibeTailscaleSettingsCard.strictWarningKey),
        findsOneWidget,
      );

      // Expand advanced options
      expect(
        find.byKey(VibeTailscaleSettingsCard.advancedBodyKey),
        findsNothing,
      );
      await tester.tap(find.byKey(VibeTailscaleSettingsCard.advancedToggleKey));
      await tester.pumpAndSettle();
      expect(
        find.byKey(VibeTailscaleSettingsCard.advancedBodyKey),
        findsOneWidget,
      );

      // Invalid port rejected
      await tester.enterText(
        find.byKey(VibeTailscaleSettingsCard.listenPortInputKey),
        '80',
      );
      await tester.tap(find.byKey(VibeTailscaleSettingsCard.listenPortSaveKey));
      await tester.pumpAndSettle();
      expect(
        find.byKey(VibeTailscaleSettingsCard.listenPortErrorKey),
        findsOneWidget,
      );

      // Valid port saved
      await tester.enterText(
        find.byKey(VibeTailscaleSettingsCard.listenPortInputKey),
        '21125',
      );
      await tester.tap(find.byKey(VibeTailscaleSettingsCard.listenPortSaveKey));
      await tester.pumpAndSettle();
      expect(controller.config.listenPort, 21125);
      expect(
        find.byKey(VibeTailscaleSettingsCard.listenPortErrorKey),
        findsNothing,
      );

      // Forget single peer & clear all
      expect(find.text('Studio-Mac'), findsOneWidget);
      final forgetBtn =
          find.byKey(VibeTailscaleSettingsCard.forgetPeerKey('111222333'));
      await tester.ensureVisible(forgetBtn);
      await tester.tap(forgetBtn);
      await tester.pumpAndSettle();
      expect(find.text('Studio-Mac'), findsNothing);
      expect(find.text('Home-MBP'), findsOneWidget);

      final clearAllBtn =
          find.byKey(VibeTailscaleSettingsCard.clearAllPeersButtonKey);
      await tester.ensureVisible(clearAllBtn);
      await tester.tap(clearAllBtn);
      await tester.pumpAndSettle();
      expect(find.text('Home-MBP'), findsNothing);
      expect(bridge.forgetPeerCalls, ['111222333', '*']);
    });
  });

  group('TOFU & Public Key Changed Security Dialogs', () {
    testWidgets('TOFU dialog returns true on trust and false on barrier dismiss',
        (tester) async {
      final decisions = <bool>[];
      const req = VibeTailscaleTofuRequest(
        traceId: 'trace-tofu-1',
        peerId: '777888999',
        deviceName: 'Studio-Mac',
        tsIpMasked: '100.64.*.*',
        pkFingerprint: 'A3F9-7C12-88B0-4E51',
        hostObservedTsPath: 'direct',
      );

      await tester.pumpWidget(
        _wrapGlassApp(
          child: Builder(
            builder: (context) => ElevatedButton(
              onPressed: () {
                showVibeTailscaleTofuDialog(
                  context,
                  request: req,
                  onDecision: (accept) async => decisions.add(accept),
                );
              },
              child: const Text('OPEN_TOFU'),
            ),
          ),
        ),
      );

      // 1. Trust action -> true
      await tester.tap(find.text('OPEN_TOFU'));
      await tester.pumpAndSettle();
      expect(find.byKey(VibeTailscaleTofuDialog.dialogKey), findsOneWidget);
      expect(find.text('A3F9-7C12-88B0-4E51'), findsOneWidget);
      await tester.tap(find.byKey(VibeTailscaleTofuDialog.trustButtonKey));
      await tester.pumpAndSettle();
      expect(decisions, [true]);

      // 2. Barrier dismiss -> safely submits false so Rust never stalls 60s
      await tester.tap(find.text('OPEN_TOFU'));
      await tester.pumpAndSettle();
      await tester.tapAt(const Offset(5, 5));
      await tester.pumpAndSettle();
      expect(decisions, [true, false]);
    });

    testWidgets('PK changed dialog renders coral alert, both fingerprints, and no overwrite button',
        (tester) async {
      var managed = false;
      var dismissed = false;
      const alert = VibeTailscalePkChangedAlert(
        peerId: '111222333',
        expectedFp: 'AAAA-BBBB-CCCC-DDDD',
        observedFp: '1111-2222-3333-4444',
      );

      await tester.pumpWidget(
        _wrapGlassApp(
          child: Builder(
            builder: (context) => ElevatedButton(
              onPressed: () {
                showVibeTailscalePkChangedDialog(
                  context,
                  alert: alert,
                  onManageTrustedCache: () => managed = true,
                  onDismissed: () => dismissed = true,
                );
              },
              child: const Text('OPEN_PK_ALERT'),
            ),
          ),
        ),
      );

      await tester.tap(find.text('OPEN_PK_ALERT'));
      await tester.pumpAndSettle();

      expect(
        find.byKey(VibeTailscalePkChangedDialog.dialogKey),
        findsOneWidget,
      );
      expect(find.text('设备安全指纹已变更'), findsOneWidget);
      expect(find.text('AAAA-BBBB-CCCC-DDDD'), findsOneWidget);
      expect(find.text('1111-2222-3333-4444'), findsOneWidget);
      // Strictly no silent overwrite / trust button
      expect(find.text('信任此指纹并连接'), findsNothing);

      await tester.tap(
        find.byKey(VibeTailscalePkChangedDialog.manageCacheButtonKey),
      );
      await tester.pumpAndSettle();
      expect(managed, isTrue);
      expect(dismissed, isTrue);
    });
  });
}
