import 'dart:convert';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_hbb/common.dart';
import 'package:flutter_hbb/common/vibe_benchmark_recorder.dart';
import 'package:flutter_hbb/common/vibe_glass/vibe_glass_theme.dart';
import 'package:flutter_hbb/common/vibe_l10n/vibe_l10n.dart';
import 'package:flutter_hbb/common/vibe_p2p_diagnostics.dart';
import 'package:flutter_hbb/common/vibe_quality.dart';
import 'package:flutter_hbb/common/vibe_tailscale_controller.dart';
import 'package:flutter_hbb/common/vibe_devices_controller.dart';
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
      final cleanReport = formatVibeSanitizedDiagnosticReport(
        snapshot: undetectedAutoSnap,
        telemetry: QualityMonitorData(),
        transportLabel: 'P2P · LAN',
        l10n: VibeL10n.zhCn,
      );
      expect(cleanReport, isNot(contains('Tailscale 复用')));

      // Production Connection Status card classifies P2P/TS as green Tailscale
      // Direct and TS/DERP (even when currentlyDirect == true) as amber Relay
      // without showing cloud vendor / server cost leakage or false QoS alerts.
      final tsSnap = VibeP2pDiagnosticsSnapshot.fromJson(const {
        'peer_id_masked': '111***333',
        'stage': 'steady',
        'active_transport': 'TS/DERP',
        'qos_degraded': true,
        'qos_degraded_reason': 'high_loss',
        'tailscale_detected': true,
        'tailscale_peer_path': 'derp',
        'tailscale_derp_region': 'hkg',
        'tailscale_zero_server': true,
        'tailscale_policy': 'strict_tailscale',
      });

      ffi.ffiModel.setConnectionType('111222333', true, true, 'TS/DERP');
      await tester.pumpWidget(
        _wrapGlassApp(
          child: VibeP2pDiagnosticsCard(
            snapshot: tsSnap,
            qualityMonitorModel: ffi.qualityMonitorModel,
            currentlyDirect: true,
            onClose: () {},
          ),
          glass: VibeGlassTheme.light,
        ),
      );
      await tester.pumpAndSettle();

      // Amber relay badge, no false direct-UDP QoS alert, zero cloud vendor copy.
      final badgeContainer = tester.widget<Container>(
        find.byKey(VibeP2pDiagnosticsCard.transportBadgeKey),
      );
      expect(
        (badgeContainer.decoration as BoxDecoration).color,
        VibeGlassTheme.light.amberSoft,
      );
      expect(find.text(VibeL10n.zhCn.p2pDiagRouteTailscaleRelay), findsOneWidget);
      expect(find.byKey(VibeP2pDiagnosticsCard.qosAlertStripKey), findsNothing);
      expect(find.textContaining('阿里云'), findsNothing);
      expect(find.textContaining('我方服务器'), findsNothing);

      // Sanitized diagnostic report still preserves full Tailscale metadata and masks raw IPs.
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

      // Switch to S02b All Devices cover grid to inspect all cards + Tailnet discovery strip.
      await tester.tap(find.byKey(const Key('vibe_sidebar_all_devices')));
      await tester.pumpAndSettle();

      // Offline trusted card remains clickable over Tailnet direct!
      await tester.tap(find.byKey(const ValueKey('vibe-action-desktop-444555666')));
      expect(connectedTarget, '444555666');

      // Scan button
      await tester.tap(find.byKey(const ValueKey('vibe-tailscale-scan-button')));
      expect(scanTapped, isTrue);

      // Discovered Macs section hides raw key fingerprints in list rows
      expect(
        find.byKey(const ValueKey('vibe-tailscale-discovered-section')),
        findsOneWidget,
      );
      expect(find.text('同 Tailnet 发现的 Mac'), findsOneWidget);
      expect(find.textContaining('Lab-MacMini'), findsOneWidget);
      expect(find.text('ABCD-1234-EF56-7890'), findsNothing);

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

      await tester.tap(find.byKey(const Key('vibe_sidebar_all_devices')));
      await tester.pumpAndSettle();

      expect(
        find.byKey(const ValueKey('vibe-tailscale-discovered-section')),
        findsOneWidget,
      );
      expect(find.textContaining('Office-Mac-Dup'), findsNothing);
      expect(find.textContaining('New-Tailnet-Mac'), findsOneWidget);
    });

    testWidgets(
      'PG-3 R1 regression: All Devices Tailnet discovery strip renders per-peer connect actions when 2+ Macs are discovered (first disabled, second connectable)',
      (tester) async {
        tester.view.physicalSize = const Size(1240, 820);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        VibeTailscaleDiscoveredPeer? connected;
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
                onConnect: (_, __) {},
                onCopyMyId: () {},
                onLogin: () {},
                onLogout: () {},
                onRequestPermission: (_) {},
                onCycleThemeMode: () {},
                settingsBuilder: (_) => const SizedBox(),
                tailscaleRunning: true,
                tailscalePolicy: VibeTailscalePolicy.auto,
                tailscaleDiscoveredPeers: const [
                  VibeTailscaleDiscoveredPeer(
                    peerId: '701701701',
                    deviceName: 'Blocked-Mac',
                    tailscaleIp: '100.64.0.71',
                    acceptingIncoming: false,
                    path: 'direct',
                  ),
                  VibeTailscaleDiscoveredPeer(
                    peerId: '702702702',
                    deviceName: 'Ready-Mac-2',
                    tailscaleIp: '100.64.0.72',
                    acceptingIncoming: true,
                    path: 'direct',
                  ),
                ],
                onConnectTailnetDiscovered: (peer) => connected = peer,
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        await tester.tap(find.byKey(const Key('vibe_sidebar_all_devices')));
        await tester.pumpAndSettle();

        expect(find.text('Blocked-Mac'), findsOneWidget);
        expect(find.text('Ready-Mac-2'), findsOneWidget);

        // Peer 1 is not accepting incoming -> tapping its button does nothing.
        final btn1 = find.byKey(
          const ValueKey('vibe-tailscale-discovered-connect-701701701'),
        );
        expect(btn1, findsOneWidget);
        await tester.ensureVisible(btn1);
        await tester.tap(btn1);
        expect(connected, isNull);

        // Peer 2 IS accepting incoming -> tapping connects directly to Peer 2!
        final btn2 = find.byKey(
          const ValueKey('vibe-tailscale-discovered-connect-702702702'),
        );
        expect(btn2, findsOneWidget);
        await tester.ensureVisible(btn2);
        await tester.tap(btn2);
        expect(connected?.peerId, '702702702');
      },
    );

    testWidgets(
      'PG-3 R2 regression: offline Tailnet-trusted Mac enables all 4 tools in S03a Quick Tools sheet and S02b card context menu',
      (tester) async {
        tester.view.physicalSize = const Size(1240, 820);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        final actions = <(String, VibeConnectAction)>[];
        var kvmClicks = 0;

        await tester.pumpWidget(
          MaterialApp(
            theme: MyTheme.lightTheme,
            home: VibeL10nScope(
              locale: VibeLocale.zhCn,
              strings: VibeL10n.zhCn,
              child: VibeHomeWorkbenchView(
                devices: [
                  _makeDevice(
                    id: '111222333',
                    alias: 'Tailnet-Offline-Mac',
                    online: false,
                  ),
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
                onConnect: (id, action) => actions.add((id, action)),
                kvmSupported: true,
                onKvmPrimaryAction: (_) => kvmClicks++,
                onCopyMyId: () {},
                onLogin: () {},
                onLogout: () {},
                onRequestPermission: (_) {},
                onCycleThemeMode: () {},
                settingsBuilder: (_) => const SizedBox(),
                tailscaleRunning: true,
                tailscalePolicy: VibeTailscalePolicy.auto,
                tailscaleTrustedPeerIds: const {'111222333'},
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // 1. Open S03a Quick Tools sheet via dock "..." button -> File Transfer & KVM are enabled.
        await tester.tap(find.byKey(const Key('vibe_s01_more_tools_btn')));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('vibe_s03a_quick_tools_sheet')), findsOneWidget);

        await tester.tap(find.byKey(const ValueKey('vibe-quick-tool-row-file')));
        await tester.pumpAndSettle();
        expect(actions, [('111222333', VibeConnectAction.fileTransfer)]);

        // Re-open Quick Tools and verify KVM is enabled too.
        await tester.tap(find.byKey(const Key('vibe_s01_more_tools_btn')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('vibe-quick-tool-row-kvm')));
        await tester.pumpAndSettle();
        expect(kvmClicks, 1);

        // 2. Switch to S02b All Devices grid and right-click the offline Tailnet card.
        await tester.tap(find.byKey(const Key('vibe_sidebar_all_devices')));
        await tester.pumpAndSettle();
        final card = find.byKey(const ValueKey('vibe-all-device-card-111222333'));
        expect(card, findsOneWidget);
        await tester.tap(card, buttons: kSecondaryMouseButton);
        await tester.pumpAndSettle();

        // All 4 connect actions must appear in the context menu; tap Terminal.
        expect(find.text(VibeL10n.zhCn.workbenchActionDesktop), findsWidgets);
        expect(find.text(VibeL10n.zhCn.workbenchActionFileTransfer), findsOneWidget);
        expect(find.text(VibeL10n.zhCn.workbenchActionTerminal), findsOneWidget);
        expect(find.text(VibeL10n.zhCn.workbenchActionPortForward), findsOneWidget);
        await tester.tap(find.text(VibeL10n.zhCn.workbenchActionTerminal));
        await tester.pumpAndSettle();
        expect(
          actions,
          [
            ('111222333', VibeConnectAction.fileTransfer),
            ('111222333', VibeConnectAction.terminal),
          ],
        );
      },
    );

    testWidgets(
      'PG-3 R5 regression: Tailnet discovery shows when remoteDevices is empty, hides when Tailscale is inactive, and falls back to displayName/displayAddress when deviceName is empty',
      (tester) async {
        tester.view.physicalSize = const Size(1240, 820);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        VibeTailscaleDiscoveredPeer? connected;
        const unnamedPeer = VibeTailscaleDiscoveredPeer(
          peerId: '808808808',
          deviceName: '',
          tailscaleIp: '100.64.0.88',
          listenPort: 21118,
          acceptingIncoming: true,
          path: 'direct',
        );

        Widget buildView({
          required bool tailscaleRunning,
          required VibeTailscalePolicy policy,
        }) =>
            MaterialApp(
              theme: MyTheme.lightTheme,
              home: VibeL10nScope(
                locale: VibeLocale.zhCn,
                strings: VibeL10n.zhCn,
                child: VibeHomeWorkbenchView(
                  devices: const [],
                  serverTime: 1700000080,
                  isLoading: false,
                  isRefreshing: false,
                  myId: '999888777',
                  gatewayHost: 'vr.example.test:9443',
                  svcStatus: SvcStatus.ready,
                  svcStopped: false,
                  wssEnabled: true,
                  isLoggedIn: false,
                  userName: '',
                  apiServerConfigured: true,
                  hasWhitelist: false,
                  hasPermanentPassword: false,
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
                  tailscaleRunning: tailscaleRunning,
                  tailscalePolicy: policy,
                  tailscaleDiscoveredPeers: const [unnamedPeer],
                  onConnectTailnetDiscovered: (peer) => connected = peer,
                ),
              ),
            );

        // 1. Active Tailscale with 0 account devices renders discovered peer directly with displayName + displayAddress fallback.
        await tester.pumpWidget(
          buildView(
            tailscaleRunning: true,
            policy: VibeTailscalePolicy.auto,
          ),
        );
        await tester.pumpAndSettle();

        expect(
          find.byKey(const ValueKey('vibe-tailscale-discovered-section')),
          findsOneWidget,
        );
        expect(find.text('808808808'), findsOneWidget);
        expect(find.text('100.64.0.88:21118'), findsOneWidget);
        await tester.tap(
          find.byKey(const ValueKey('vibe-tailscale-discovered-connect-808808808')),
        );
        expect(connected?.peerId, '808808808');

        // 2. Disabling Tailscale policy hides stale discovered peers cleanly.
        await tester.pumpWidget(
          buildView(
            tailscaleRunning: true,
            policy: VibeTailscalePolicy.off,
          ),
        );
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey('vibe-tailscale-discovered-section')),
          findsNothing,
        );

        // 3. Stopped Tailscale daemon also hides stale discovered peers cleanly.
        await tester.pumpWidget(
          buildView(
            tailscaleRunning: false,
            policy: VibeTailscalePolicy.auto,
          ),
        );
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey('vibe-tailscale-discovered-section')),
          findsNothing,
        );
      },
    );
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

      expect(find.text('已运行 · 直连 2 台'), findsOneWidget);
      expect(find.textContaining('LocalAPI'), findsNothing);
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

      // Forget single peer & clear all (raw fingerprints must stay hidden in list)
      expect(find.text('Studio-Mac'), findsOneWidget);
      expect(find.text('A3F9-7C12-88B0-4E51'), findsNothing);
      expect(find.text('9D21-4B88-C10F-77A2'), findsNothing);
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
