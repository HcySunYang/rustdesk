import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_hbb/common.dart';
import 'package:flutter_hbb/common/vibe_control_center_state.dart';
import 'package:flutter_hbb/common/vibe_glass/vibe_glass_theme.dart';
import 'package:flutter_hbb/common/vibe_l10n/vibe_l10n.dart';
import 'package:flutter_hbb/common/vibe_p2p_diagnostics.dart';
import 'package:flutter_hbb/desktop/pages/vibe_home_workbench.dart';
import 'package:flutter_hbb/desktop/widgets/vibe_local_settings_panel.dart';
import 'package:flutter_hbb/desktop/widgets/vibe_network_hud.dart';
import 'package:flutter_hbb/desktop/widgets/vibe_p2p_diagnostics_card.dart';
import 'package:flutter_hbb/models/model.dart';
import 'package:flutter_hbb/models/state_model.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:uuid/uuid.dart';

final _testSessionId = UuidValue('00000000-0000-4000-8000-000000000033');

class _FakeFFI implements FFI {
  @override
  UuidValue get sessionId => _testSessionId;

  @override
  String get id => '123456789';

  @override
  late final FfiModel ffiModel = FfiModel(WeakReference(this));

  @override
  late final QualityMonitorModel qualityMonitorModel =
      QualityMonitorModel(WeakReference(this));

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _MockP2pDiagnosticsBridge implements VibeP2pDiagnosticsBridge {
  final List<String> callLog = [];
  String snapshotJson = '';
  bool autoRelayOnQos = false;
  bool backupRelayConfigured = false;

  @override
  Future<String> fetchSnapshotJson(String peerId) async {
    callLog.add('fetch:$peerId');
    return snapshotJson;
  }

  @override
  Future<void> triggerManualRetry(String peerId) async {
    callLog.add('retry:$peerId');
  }

  @override
  Future<void> triggerBackupRelayProbe({bool force = false}) async {
    callLog.add('probeBackupRelay:force=$force');
  }

  @override
  Future<void> setTempForceRelay(String peerId, bool enabled) async {
    callLog.add('tempForceRelay:$peerId:${enabled ? 1 : 0}');
  }

  @override
  Future<void> reconnectSession(
    SessionID sessionId, {
    bool forceRelay = false,
  }) async {
    callLog.add('reconnect:$sessionId:forceRelay=$forceRelay');
  }

  @override
  bool isAutoRelayOnQosEnabled() => autoRelayOnQos;

  @override
  Future<bool> hasBackupRelayConfigured() async => backupRelayConfigured;
}

Widget _wrapTestApp({
  required Widget child,
  required VibeGlassTheme glass,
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

const _sampleFullPayload = <String, dynamic>{
  'peer_id_masked': '123***789',
  'local_nat': 'edm_rand',
  'local_stride': null,
  'local_ipv6_ready': false,
  'local_upnp_ready': false,
  'local_lan_count': 2,
  'local_egress_masked': ['203.0.*.*'],
  'remote_nat': 'eim',
  'remote_stride': null,
  'remote_ipv6_ready': true,
  'remote_upnp_ready': false,
  'remote_capabilities': [
    'webrtc_ice_v1',
    'kcp_punch_v1',
    'birthday_v1',
    'hot_swap_v1',
  ],
  'stage': 'steady',
  'active_transport': 'P2P/UDP',
  'active_relay_mode': 'none',
  'physically_unreachable': false,
  'unreachable_reason': null,
  'temp_force_relay': false,
  'policy_relay': false,
  'backup_relay_configured': true,
  'auto_relay_on_qos': true,
  'qos_degraded': false,
  'qos_degraded_reason': null,
  'qos_window_rtt_p95_ms': 68,
  'qos_window_loss_pct': 0.2,
  'qos_window_bitrate_kbps': 18400,
  'manual_retry_cooldown_ms': 0,
  'attempts': [
    {
      'stage': 'stage1',
      'layer': 'L0',
      'status': 'skipped',
      'duration_ms': 0,
      'reason_code': 'no_lan_match',
      'ts_ms': 1765350000000,
    },
    {
      'stage': 'stage2',
      'layer': 'L5',
      'status': 'succeeded',
      'duration_ms': 840,
      'reason_code': 'ok',
      'ts_ms': 1765350003000,
    },
  ],
  'updated_at_ms': 1765350005000,
};

void main() {
  group('VibeP2pDiagnosticsSnapshot JSON parsing', () {
    test('parses full payload accurately', () {
      final snap =
          VibeP2pDiagnosticsSnapshot.tryParseJson(jsonEncode(_sampleFullPayload));
      expect(snap, isNotNull);
      expect(snap!.peerIdMasked, '123***789');
      expect(snap.localNat, 'edm_rand');
      expect(snap.localStride, isNull);
      expect(snap.localIpv6Ready, isFalse);
      expect(snap.localUpnpReady, isFalse);
      expect(snap.localLanCount, 2);
      expect(snap.localEgressMasked, ['203.0.*.*']);
      expect(snap.remoteNat, 'eim');
      expect(snap.remoteIpv6Ready, isTrue);
      expect(snap.remoteCapabilities, contains('birthday_v1'));
      expect(snap.stage, 'steady');
      expect(snap.activeTransport, 'P2P/UDP');
      expect(snap.activeRelayMode, 'none');
      expect(snap.backupRelayConfigured, isTrue);
      expect(snap.autoRelayOnQos, isTrue);
      expect(snap.qosWindowRttP95Ms, 68);
      expect(snap.qosWindowLossPct, 0.2);
      expect(snap.qosWindowBitrateKbps, 18400);
      expect(snap.attempts, hasLength(2));
      expect(snap.attempts[0].layer, 'L0');
      expect(snap.attempts[0].reasonCode, 'no_lan_match');
      expect(snap.attempts[1].layer, 'L5');
      expect(snap.attempts[1].status, 'succeeded');
      expect(snap.attempts[1].durationMs, 840);
    });

    test('parses unreachable payload with stride and fallback safely', () {
      final unreachableJson = jsonEncode({
        'peer_id_masked': '999***111',
        'local_nat': 'edm_seq',
        'local_stride': 2,
        'remote_nat': 'edm_rand',
        'active_transport': 'Relay',
        'active_relay_mode': 'backup',
        'physically_unreachable': true,
        'unreachable_reason': 'dual_edm_rand_no_ipv6_upnp',
        'temp_force_relay': true,
        'policy_relay': false,
        'manual_retry_cooldown_ms': 12500,
      });
      final snap = VibeP2pDiagnosticsSnapshot.tryParseJson(unreachableJson)!;
      expect(snap.localNat, 'edm_seq');
      expect(snap.localStride, 2);
      expect(snap.physicallyUnreachable, isTrue);
      expect(snap.unreachableReason, 'dual_edm_rand_no_ipv6_upnp');
      expect(snap.activeRelayMode, 'backup');
      expect(snap.tempForceRelay, isTrue);
      expect(snap.manualRetryCooldownMs, 12500);
      expect(snap.attempts, isEmpty);
    });

    test('returns null / empty safely on empty or malformed JSON', () {
      expect(VibeP2pDiagnosticsSnapshot.tryParseJson(''), isNull);
      expect(VibeP2pDiagnosticsSnapshot.tryParseJson('   '), isNull);
      expect(VibeP2pDiagnosticsSnapshot.tryParseJson('{not-json'), isNull);
      expect(VibeP2pDiagnosticsSnapshot.tryParseJson('[1, 2, 3]'), isNull);
      expect(VibeP2pDiagnosticsSnapshot.fromJsonOrEmpty('invalid').isEmpty,
          isTrue);
    });
  });

  group('Double-layer sanitization & report formatting', () {
    test('sanitizeVibeDiagnosticText scrubs IPv4, IPv6, Bearer, JWT, KV secrets & PEM keys', () {
      const dirty = '''
egress=203.0.113.42 peer=198.51.100.7
ipv6_full=2001:0db8:85a3:0000:0000:8a2e:0370:7334 ipv6_short=2001:db8::42
Authorization: Bearer fakeTestToken1234567890
jwt=eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.eyJzdWIiOiJ0ZXN0In0.dGVzdHNpZ25hdHVyZQ
access_token=abc123456 password=mySecret99 key=topSecretVal secret=s3cr3t
-----BEGIN PRIVATE KEY-----
MIIBVQIBADANBgkqhkiG9w0BAQEFAASCAT8wggE7AgEAAkEAtest
-----END PRIVATE KEY-----
version=1.5.18 time=12:34:56
''';

      final scrubbed = sanitizeVibeDiagnosticText(dirty);

      // Zero full IPv4 addresses survive.
      expect(
        RegExp(r'\b\d{1,3}\.\d{1,3}\.\d{1,3}\.\d{1,3}\b').hasMatch(scrubbed),
        isFalse,
        reason: 'Full IPv4 leaked:\n$scrubbed',
      );
      expect(scrubbed, contains('203.0.*.*'));
      expect(scrubbed, contains('198.51.*.*'));

      // Zero full IPv6 addresses survive.
      expect(scrubbed, isNot(contains('2001:0db8:85a3')));
      expect(scrubbed, isNot(contains('2001:db8::42')));
      expect(scrubbed, contains('[REDACTED_IPV6]'));

      // Zero Bearer / JWT / credentials / PEM private key survive.
      expect(scrubbed, isNot(contains('fakeTestToken1234567890')));
      expect(scrubbed, isNot(contains('eyJhbGci')));
      expect(scrubbed, isNot(contains('abc123456')));
      expect(scrubbed, isNot(contains('mySecret99')));
      expect(scrubbed, isNot(contains('topSecretVal')));
      expect(scrubbed, isNot(contains('s3cr3t')));
      expect(scrubbed, isNot(contains('MIIBVQIBADAN')));
      expect(scrubbed, contains('[REDACTED_PRIVATE_KEY]'));
      expect(scrubbed, contains('Bearer [REDACTED]'));
      expect(scrubbed, contains('[REDACTED_JWT]'));

      // Benign version & timestamp preserved.
      expect(scrubbed, contains('version=1.5.18'));
      expect(scrubbed, contains('time=12:34:56'));
    });

    test('formatVibeSanitizedDiagnosticReport scrubs leaked fields inside snapshot', () {
      final snap = VibeP2pDiagnosticsSnapshot.fromJson({
        ..._sampleFullPayload,
        'local_egress_masked': ['203.0.113.42', '2001:db8::99'],
        'unreachable_reason':
            'Bearer leakedToken987654 198.51.100.7 password=badpwd',
        'physically_unreachable': true,
      });
      final telemetry = QualityMonitorData()
        ..speedBps = 2500000
        ..delayMs = 72
        ..frameDelayMs = 14
        ..packetLossPct = 0.4
        ..rxBytesTotal = 12 * 1024 * 1024
        ..codecFormat = 'VP9'
        ..chroma = '4:4:4';

      final report = formatVibeSanitizedDiagnosticReport(
        snapshot: snap,
        telemetry: telemetry,
        transportLabel: 'P2P · UDP',
        l10n: VibeL10n.en,
      );

      expect(report, contains('VibeRemote P2P Diagnostics Report (Sanitized)'));
      expect(report, contains('123***789'));
      expect(report, contains('P2P · UDP'));
      expect(report, contains('203.0.*.*'));
      expect(report, contains('198.51.*.*'));
      expect(
        RegExp(r'\b\d{1,3}\.\d{1,3}\.\d{1,3}\.\d{1,3}\b').hasMatch(report),
        isFalse,
      );
      expect(report, isNot(contains('2001:db8::99')));
      expect(report, isNot(contains('leakedToken987654')));
      expect(report, isNot(contains('badpwd')));
    });
  });

  group('validateVibeBackupRelayAddress', () {
    test('accepts empty, host, host:port, IPv4[:port], [IPv6][:port]', () {
      expect(validateVibeBackupRelayAddress(''), isNull);
      expect(validateVibeBackupRelayAddress('   '), isNull);
      expect(validateVibeBackupRelayAddress('relay-tokyo.example.com'), isNull);
      expect(
        validateVibeBackupRelayAddress('relay-tokyo.example.com:21117'),
        isNull,
      );
      expect(validateVibeBackupRelayAddress('203.0.113.42'), isNull);
      expect(validateVibeBackupRelayAddress('203.0.113.42:21117'), isNull);
      expect(validateVibeBackupRelayAddress('[2001:db8::42]'), isNull);
      expect(validateVibeBackupRelayAddress('[2001:db8::42]:21117'), isNull);
    });

    test('rejects schemes, spaces, paths, invalid ports, and malformed hosts', () {
      expect(
        validateVibeBackupRelayAddress('https://relay-tokyo.example.com:21117'),
        VibeBackupRelayValidationError.hasScheme,
      );
      expect(
        validateVibeBackupRelayAddress('relay-tokyo.example.com :21117'),
        VibeBackupRelayValidationError.hasWhitespace,
      );
      expect(
        validateVibeBackupRelayAddress('relay-tokyo.example.com/path'),
        VibeBackupRelayValidationError.invalidChars,
      );
      expect(
        validateVibeBackupRelayAddress('user@relay-tokyo.example.com'),
        VibeBackupRelayValidationError.invalidChars,
      );
      expect(
        validateVibeBackupRelayAddress('relay-tokyo.example.com:0'),
        VibeBackupRelayValidationError.invalidPort,
      );
      expect(
        validateVibeBackupRelayAddress('relay-tokyo.example.com:70000'),
        VibeBackupRelayValidationError.invalidPort,
      );
      expect(
        validateVibeBackupRelayAddress('relay-tokyo.example.com:abc'),
        VibeBackupRelayValidationError.invalidPort,
      );
      expect(
        validateVibeBackupRelayAddress('999.0.113.42'),
        VibeBackupRelayValidationError.invalidHost,
      );
      expect(
        validateVibeBackupRelayAddress('2001:db8::42'),
        VibeBackupRelayValidationError.invalidHost,
      );
      expect(
        validateVibeBackupRelayAddress('${'a' * 250}.example.com'),
        VibeBackupRelayValidationError.tooLong,
      );
    });
  });

  group('QualityMonitorModel QoS state transitions & temp force relay contract', () {
    test('fires onQosDegraded only on false -> true, parses active_relay_mode, resets on Relay switch', () {
      final ffi = _FakeFFI();
      ffi.ffiModel.setConnectionType('123456789', true, true, 'p2p/udp');

      final degradedEvents = <String?>[];
      ffi.qualityMonitorModel.onQosDegraded = degradedEvents.add;

      // Healthy sample does not fire.
      ffi.qualityMonitorModel.updateQualityStatus({
        'qos_degraded': 'false',
        'qos_degraded_reason': '',
        'active_relay_mode': 'none',
      });
      expect(ffi.qualityMonitorModel.qosDegraded, isFalse);
      expect(degradedEvents, isEmpty);

      // false -> true fires once.
      ffi.qualityMonitorModel.updateQualityStatus({
        'qos_degraded': 'true',
        'qos_degraded_reason': 'high_loss',
      });
      expect(ffi.qualityMonitorModel.qosDegraded, isTrue);
      expect(ffi.qualityMonitorModel.qosDegradedReason, 'high_loss');
      expect(degradedEvents, ['high_loss']);

      // Repeated true does NOT refire callback.
      ffi.qualityMonitorModel.updateQualityStatus({
        'qos_degraded': 'true',
        'qos_degraded_reason': 'high_loss',
      });
      expect(degradedEvents, hasLength(1));

      // Switching transport to Relay resets qosDegraded & parses active_relay_mode.
      ffi.qualityMonitorModel.updateQualityStatus({
        'stream_type': 'TCP',
        'direct': 'false',
        'active_relay_mode': 'backup',
      });
      expect(ffi.qualityMonitorModel.qosDegraded, isFalse);
      expect(ffi.qualityMonitorModel.qosDegradedReason, isNull);
      expect(ffi.qualityMonitorModel.activeRelayMode, 'backup');
      expect(
        ffi.qualityMonitorModel.hudTransportLabel(VibeL10n.zhCn),
        'Relay · 备选',
      );
      expect(
        ffi.qualityMonitorModel.hudTransportLabel(VibeL10n.en),
        'Relay · Backup',
      );
    });

    test('applyVibeTempForceRelayToggle reconnects ONLY when enabling on direct P2P', () async {
      final bridge = _MockP2pDiagnosticsBridge();

      // Enabling while on P2P -> sets common key + reconnects with forceRelay: false
      final reconnectedOnP2p = await applyVibeTempForceRelayToggle(
        bridge: bridge,
        peerId: '123456789',
        sessionId: _testSessionId,
        enabled: true,
        currentlyDirect: true,
      );
      expect(reconnectedOnP2p, isTrue);
      expect(bridge.callLog, [
        'tempForceRelay:123456789:1',
        'reconnect:$_testSessionId:forceRelay=false',
      ]);

      // Enabling while already on Relay without forceReconnect -> does NOT reconnect
      bridge.callLog.clear();
      final reconnectedOnRelay = await applyVibeTempForceRelayToggle(
        bridge: bridge,
        peerId: '123456789',
        sessionId: _testSessionId,
        enabled: true,
        currentlyDirect: false,
      );
      expect(reconnectedOnRelay, isFalse);
      expect(bridge.callLog, ['tempForceRelay:123456789:1']);

      // Enabling while on Default Relay WITH forceReconnect -> switches to Backup Relay
      bridge.callLog.clear();
      final reconnectedOnForceSwitch = await applyVibeTempForceRelayToggle(
        bridge: bridge,
        peerId: '123456789',
        sessionId: _testSessionId,
        enabled: true,
        currentlyDirect: false,
        forceReconnect: true,
      );
      expect(reconnectedOnForceSwitch, isTrue);
      expect(bridge.callLog, [
        'tempForceRelay:123456789:1',
        'reconnect:$_testSessionId:forceRelay=false',
      ]);

      // Disabling while on Relay even if forceReconnect is true -> does NOT reconnect
      bridge.callLog.clear();
      final reconnectedOnDisable = await applyVibeTempForceRelayToggle(
        bridge: bridge,
        peerId: '123456789',
        sessionId: _testSessionId,
        enabled: false,
        currentlyDirect: false,
        forceReconnect: true,
      );
      expect(reconnectedOnDisable, isFalse);
      expect(bridge.callLog, ['tempForceRelay:123456789:0']);
    });
  });

  group('VibeP2pDiagnosticsCard widget tests (Light/Dark & zh-CN/en)', () {
    for (final (themeName, glass, l10n) in [
      ('Light zh-CN', VibeGlassTheme.light, VibeL10n.zhCn),
      ('Dark en', VibeGlassTheme.dark, VibeL10n.en),
    ]) {
      testWidgets(
          'renders topology, attempts, telemetry & invokes retry, force relay, and copy sanitized report ($themeName)',
          (tester) async {
        final ffi = _FakeFFI();
        ffi.ffiModel.setConnectionType('123456789', true, false, 'TCP');
        ffi.qualityMonitorModel.setShow(true);
        ffi.qualityMonitorModel.updateQualityStatus({
          'speed_bps': '1850000',
          'delay': '68',
          'frame_delay_ms': '12',
          'packet_loss_pct': '0.3',
          'rx_bytes_total': '${15 * 1024 * 1024}',
          'codec_format': 'H265',
          'chroma': '4:2:0',
          'active_relay_mode': 'backup',
        });

        final bridge = _MockP2pDiagnosticsBridge();
        final snap = VibeP2pDiagnosticsSnapshot.fromJson({
          ..._sampleFullPayload,
          'active_transport': 'Relay',
          'active_relay_mode': 'backup',
          'local_egress_masked': ['203.0.113.42'],
        });
        String? copiedReport;
        var closed = false;

        await tester.pumpWidget(
          _wrapTestApp(
            glass: glass,
            l10n: l10n,
            child: VibeP2pDiagnosticsCard(
              snapshot: snap,
              qualityMonitorModel: ffi.qualityMonitorModel,
              currentlyDirect: false,
              onClose: () => closed = true,
              onManualRetry: () => bridge.triggerManualRetry('123456789'),
              onToggleTempForceRelay: (v) =>
                  bridge.setTempForceRelay('123456789', v),
              onCopyReport: (report) async {
                copiedReport = report;
              },
            ),
          ),
        );
        await tester.pump();

        expect(find.byKey(VibeP2pDiagnosticsCard.cardKey), findsOneWidget);
        expect(find.byKey(VibeP2pDiagnosticsCard.topologyCardKey),
            findsOneWidget);
        expect(find.byKey(VibeP2pDiagnosticsCard.attemptsListKey),
            findsOneWidget);
        expect(find.byKey(VibeP2pDiagnosticsCard.telemetryGridKey),
            findsOneWidget);
        expect(find.text(l10n.hudRelayBackup), findsAtLeastNWidgets(1));
        expect(find.text(l10n.p2pNatEdmRand), findsOneWidget);
        expect(find.text(l10n.p2pNatEim), findsOneWidget);
        expect(find.text('L0'), findsOneWidget);
        expect(find.text('L5'), findsOneWidget);

        // Tap manual retry button.
        final retryFinder = find.byKey(VibeP2pDiagnosticsCard.retryButtonKey);
        await tester.ensureVisible(retryFinder);
        await tester.tap(retryFinder);
        await tester.pump();
        expect(bridge.callLog, contains('retry:123456789'));

        // Toggle temporary force relay switch.
        final switchFinder =
            find.byKey(VibeP2pDiagnosticsCard.tempForceRelaySwitchKey);
        await tester.ensureVisible(switchFinder);
        await tester.tap(switchFinder);
        await tester.pump();
        expect(bridge.callLog, contains('tempForceRelay:123456789:1'));

        // Tap copy sanitized report button and confirm 0 raw IPv4 survives.
        final copyFinder =
            find.byKey(VibeP2pDiagnosticsCard.copyReportButtonKey);
        await tester.ensureVisible(copyFinder);
        await tester.tap(copyFinder);
        await tester.pump();
        expect(copiedReport, isNotNull);
        expect(
          RegExp(r'\b\d{1,3}\.\d{1,3}\.\d{1,3}\.\d{1,3}\b')
              .hasMatch(copiedReport!),
          isFalse,
        );
        expect(copiedReport, contains('203.0.*.*'));

        // Tap close button.
        await tester.tap(find.byKey(VibeP2pDiagnosticsCard.closeButtonKey));
        await tester.pump();
        expect(closed, isTrue);

        // Advance past the 2s copied confirmation timer cleanly.
        await tester.pump(const Duration(seconds: 3));
      });
    }
  });

  group('VibeNetworkHud click & QoS indicator + VibeUdpQosAlertBanner', () {
    testWidgets('VibeNetworkHud invokes onTap and displays QoS warning icon when degraded', (tester) async {
      final ffi = _FakeFFI();
      ffi.ffiModel.setConnectionType('123456789', true, true, 'p2p/udp');
      ffi.qualityMonitorModel.setShow(true);
      ffi.qualityMonitorModel.updateQualityStatus({
        'speed_bps': '1200000',
        'delay': '180',
        'qos_degraded': 'true',
        'qos_degraded_reason': 'high_loss',
      });

      var taps = 0;
      await tester.pumpWidget(
        _wrapTestApp(
          glass: VibeGlassTheme.dark,
          l10n: VibeL10n.zhCn,
          child: VibeNetworkHud(
            qualityMonitorModel: ffi.qualityMonitorModel,
            onTap: () => taps++,
            diagnosticsOpen: true,
          ),
        ),
      );

      expect(find.byKey(VibeNetworkHud.qosWarningIconKey), findsOneWidget);
      await tester.tap(find.byKey(VibeNetworkHud.pillKey));
      await tester.pump();
      expect(taps, 1);
    });

    testWidgets('VibeUdpQosAlertBanner triggers switch, details, and dismiss callbacks', (tester) async {
      var switched = 0;
      var detailsOpened = 0;
      var dismissed = 0;

      await tester.pumpWidget(
        _wrapTestApp(
          glass: VibeGlassTheme.light,
          l10n: VibeL10n.zhCn,
          child: VibeUdpQosAlertBanner(
            backupRelayConfigured: true,
            onSwitchToRelay: () => switched++,
            onOpenDetails: () => detailsOpened++,
            onDismiss: () => dismissed++,
          ),
        ),
      );

      expect(find.byKey(VibeUdpQosAlertBanner.bannerKey), findsOneWidget);
      expect(find.text(VibeL10n.zhCn.p2pQosAlertSwitchBackupRelay),
          findsOneWidget);

      await tester.tap(find.byKey(VibeUdpQosAlertBanner.switchButtonKey));
      await tester.tap(find.byKey(VibeUdpQosAlertBanner.detailsButtonKey));
      await tester.tap(find.byKey(VibeUdpQosAlertBanner.dismissButtonKey));
      await tester.pump();

      expect(switched, 1);
      expect(detailsOpened, 1);
      expect(dismissed, 1);
    });
  });

  group('VibeLocalSettingsView optional backup relay configuration', () {
    testWidgets('expands Gateway card, validates bad input, saves valid address, clears, and toggles auto-relay-on-QoS', (tester) async {
      tester.view.physicalSize = const Size(1100, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final savedRelays = <String>[];
      final autoRelayToggles = <bool>[];
      var snap = const VibeLocalSettingsSnapshot(
        allowIncoming: true,
        privacyAutoMute: false,
        defaultPrivacyMode: false,
        defaultLockAfterSessionEnd: false,
        keepAwakeWhenIdle: false,
        gatewayHost: 'gateway.example.com',
        wssEnabled: true,
        svcStatus: SvcStatus.ready,
        backupRelayServer: '',
        autoRelayOnQos: false,
      );

      await tester.pumpWidget(
        StatefulBuilder(
          builder: (context, setState) {
            return _wrapTestApp(
              glass: VibeGlassTheme.light,
              l10n: VibeL10n.zhCn,
              child: VibeLocalSettingsView(
                snapshot: snap,
                permissions: const VibePermissionSnapshot(
                  screenRecording: true,
                  accessibility: true,
                  inputMonitoring: true,
                ),
                hotkeyConfig: VibeHotkeyConfig.defaults,
                onToggleAllowIncoming: (_) {},
                onTogglePrivacyAutoMute: (_) {},
                onToggleDefaultPrivacyMode: (_) {},
                onToggleDefaultLockAfterEnd: (_) {},
                onToggleKeepAwakeWhenIdle: (_) {},
                onOpenHotkeyEditor: () {},
                onRequestPermission: (_) {},
                onSaveBackupRelay: (addr) async {
                  savedRelays.add(addr);
                  setState(() => snap = snap.copyWith(backupRelayServer: addr));
                },
                onToggleAutoRelayOnQos: (enabled) {
                  autoRelayToggles.add(enabled);
                  setState(() => snap = snap.copyWith(autoRelayOnQos: enabled));
                },
              ),
            );
          },
        ),
      );

      // Collapsed initially.
      expect(find.byKey(VibeLocalSettingsView.backupRelaySectionKey),
          findsNothing);

      // Expand Gateway card.
      final expandBtn = find.byKey(VibeLocalSettingsView.gatewayExpandButtonKey);
      await tester.ensureVisible(expandBtn);
      await tester.tap(expandBtn);
      await tester.pumpAndSettle();

      expect(find.byKey(VibeLocalSettingsView.backupRelaySectionKey),
          findsOneWidget);

      // Invalid scheme rejected with inline error, callback not called.
      final input = find.byKey(VibeLocalSettingsView.backupRelayInputKey);
      final saveBtn = find.byKey(VibeLocalSettingsView.backupRelaySaveButtonKey);
      await tester.ensureVisible(input);
      await tester.enterText(input, 'https://relay-tokyo.example.com:21117');
      await tester.tap(saveBtn);
      await tester.pump();
      expect(find.byKey(VibeLocalSettingsView.backupRelayErrorKey),
          findsOneWidget);
      expect(savedRelays, isEmpty);

      // Valid host:port clears error and invokes onSaveBackupRelay.
      await tester.enterText(input, 'relay-tokyo.example.com:21117');
      await tester.tap(saveBtn);
      await tester.pump();
      expect(
          find.byKey(VibeLocalSettingsView.backupRelayErrorKey), findsNothing);
      expect(savedRelays, ['relay-tokyo.example.com:21117']);

      // Clear button resets to empty string.
      await tester.tap(
        find.byKey(VibeLocalSettingsView.backupRelayClearButtonKey),
      );
      await tester.pump();
      expect(savedRelays, ['relay-tokyo.example.com:21117', '']);

      // Auto-relay-on-QoS switch toggles cleanly.
      final qosSwitch =
          find.byKey(VibeLocalSettingsView.autoRelayOnQosSwitchKey);
      await tester.ensureVisible(qosSwitch);
      await tester.tap(qosSwitch);
      await tester.pump();
      expect(autoRelayToggles, [true]);
    });
  });

  group('Phase P3 review regressions', () {
    test('TestDelay empty incremental fields do not wipe qosDegradedReason',
        () {
      final ffi = _FakeFFI();
      final model = ffi.qualityMonitorModel;
      model.updateQualityStatus({
        'speed_bps': '120000',
        'qos_degraded': 'true',
        'qos_degraded_reason': 'low_bitrate_high_delay',
      });
      expect(model.qosDegraded, isTrue);
      expect(model.qosDegradedReason, 'low_bitrate_high_delay');

      // Simulated TestDelay incremental event carrying empty Option strings.
      model.updateQualityStatus({
        'delay': '78',
        'qos_degraded': '',
        'qos_degraded_reason': '',
      });
      expect(model.qosDegraded, isTrue);
      expect(model.qosDegradedReason, 'low_bitrate_high_delay');

      // Explicit recovery clears both flag and reason.
      model.updateQualityStatus({
        'speed_bps': '3000000',
        'qos_degraded': 'false',
        'qos_degraded_reason': '',
      });
      expect(model.qosDegraded, isFalse);
      expect(model.qosDegradedReason, isNull);
    });

    testWidgets(
        'VibeP2pDiagnosticsCard hides manual retry button while tempForceRelay is active',
        (tester) async {
      final ffi = _FakeFFI();
      ffi.ffiModel.setConnectionType('123456789', true, false, 'Relay');
      final snap = VibeP2pDiagnosticsSnapshot.fromJson({
        ..._sampleFullPayload,
        'stage': 'force_relay',
        'active_transport': 'Relay',
        'temp_force_relay': true,
      });

      await tester.pumpWidget(
        _wrapTestApp(
          glass: VibeGlassTheme.light,
          l10n: VibeL10n.zhCn,
          child: VibeP2pDiagnosticsCard(
            snapshot: snap,
            qualityMonitorModel: ffi.qualityMonitorModel,
            currentlyDirect: false,
            onClose: () {},
            onManualRetry: () async {},
            onToggleTempForceRelay: (_) async {},
          ),
        ),
      );
      await tester.pump();

      expect(find.byKey(VibeP2pDiagnosticsCard.retryButtonKey), findsNothing);
    });

    test('localizeVibeStage and localizeVibeReasonCode cover all Rust codes',
        () {
      for (final l10n in [VibeL10n.zhCn, VibeL10n.en]) {
        final forceStage = localizeVibeStage('force_relay', l10n);
        expect(forceStage, isNot(equals(l10n.p2pStageIdle)));
        expect(forceStage, isNotEmpty);

        const rustReasonCodes = [
          'ok',
          'no_lan_match',
          'ipv6_not_ready',
          'no_upnp',
          'ice_timeout',
          'punch_timeout',
          'signal_offline',
          'signal_timeout',
          'signal_rejected',
          'ice_relayed_rejected',
          'stun_probe_failed',
          'remote_no_birthday',
          'e2ee_handshake_failed',
          'hot_swap_ack_timeout',
          'quality_gate_rejected',
          'birthday_cooldown',
          'dual_edm_rand_no_ipv6_upnp',
          'udp_blocked',
          'remote_no_hot_swap',
          'force_relay_enabled',
          'backup_relay',
          'backup_relay_failed',
          'default_relay',
        ];
        for (final code in rustReasonCodes) {
          final localized = localizeVibeReasonCode(code, l10n);
          expect(localized, isNot(contains(code)),
              reason: 'Unmapped Rust reason_code "$code" for $l10n');
        }
      }
    });

    testWidgets(
        'VibeP2pDiagnosticsCard clamps to compact 420x360 viewport under bounded Positioned + Align and scrolls to bottom actions',
        (tester) async {
      final ffi = _FakeFFI();
      ffi.ffiModel.setConnectionType('123456789', true, true, 'p2p/udp');
      final snap = VibeP2pDiagnosticsSnapshot.fromJson(_sampleFullPayload);
      String? copied;
      var closed = false;

      await tester.pumpWidget(
        _wrapTestApp(
          glass: VibeGlassTheme.dark,
          l10n: VibeL10n.zhCn,
          child: Center(
            child: SizedBox(
              width: 420,
              height: 360,
              child: Stack(
                children: [
                  Positioned.fill(
                    child: GestureDetector(
                      key: const Key('test_diag_barrier'),
                      behavior: HitTestBehavior.translucent,
                      onTap: () => closed = true,
                      child: const SizedBox.expand(),
                    ),
                  ),
                  Positioned(
                    top: 10,
                    right: 12,
                    bottom: 10,
                    left: 12,
                    child: Align(
                      alignment: Alignment.topRight,
                      child: VibeP2pDiagnosticsCard(
                        snapshot: snap,
                        qualityMonitorModel: ffi.qualityMonitorModel,
                        currentlyDirect: true,
                        onClose: () => closed = true,
                        onCopyReport: (r) async => copied = r,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
      await tester.pump();

      final cardSize = tester.getSize(find.byKey(VibeP2pDiagnosticsCard.cardKey));
      expect(cardSize.height, lessThanOrEqualTo(340.0));
      expect(cardSize.width, lessThanOrEqualTo(396.0));

      final copyBtn = find.byKey(VibeP2pDiagnosticsCard.copyReportButtonKey);
      await tester.ensureVisible(copyBtn);
      await tester.pumpAndSettle();
      await tester.tap(copyBtn);
      await tester.pump();
      expect(copied, isNotNull);
      expect(closed, isFalse);
    });
  });

  group('Task S3 FEC & Fast Input telemetry', () {
    test('fromJson parses S3 fields when present and applies safe legacy defaults when absent', () {
      // Legacy payload without any S3 keys
      final legacy = VibeP2pDiagnosticsSnapshot.fromJson(_sampleFullPayload);
      expect(legacy.fecEnabled, isFalse);
      expect(legacy.fecMode, 'off');
      expect(legacy.rawLossPct, isNull);
      expect(legacy.effectiveLossPct, isNull);
      expect(legacy.fecRecoveredPackets, 0);
      expect(legacy.fastInputActive, isFalse);

      // S3 payload with all 6 fields populated
      final s3 = VibeP2pDiagnosticsSnapshot.fromJson({
        ..._sampleFullPayload,
        'fec_enabled': true,
        'fec_mode': '10:2',
        'raw_loss_pct': 3.8,
        'effective_loss_pct': 0.2,
        'fec_recovered_packets': 42,
        'fast_input_active': true,
      });
      expect(s3.fecEnabled, isTrue);
      expect(s3.fecMode, '10:2');
      expect(s3.rawLossPct, 3.8);
      expect(s3.effectiveLossPct, 0.2);
      expect(s3.fecRecoveredPackets, 42);
      expect(s3.fastInputActive, isTrue);

      // copyWith updates S3 fields without clobbering untouched fields
      final updated = s3.copyWith(
        fecMode: '8:3',
        fecRecoveredPackets: 99,
        fastInputActive: false,
      );
      expect(updated.fecEnabled, isTrue);
      expect(updated.fecMode, '8:3');
      expect(updated.rawLossPct, 3.8);
      expect(updated.effectiveLossPct, 0.2);
      expect(updated.fecRecoveredPackets, 99);
      expect(updated.fastInputActive, isFalse);

      // Negative recovered packet count is clamped safely to 0
      final negativeRecovered = VibeP2pDiagnosticsSnapshot.fromJson({
        ..._sampleFullPayload,
        'fec_enabled': true,
        'fec_recovered_packets': -5,
      });
      expect(negativeRecovered.fecRecoveredPackets, 0);
    });

    test('formatVibeSanitizedDiagnosticReport includes FEC & Fast Input metrics cleanly and scrubs sensitive info', () {
      final snap = VibeP2pDiagnosticsSnapshot.fromJson({
        ..._sampleFullPayload,
        'fec_enabled': true,
        'fec_mode': '10:2',
        'raw_loss_pct': 3.8,
        'effective_loss_pct': 0.2,
        'fec_recovered_packets': 42,
        'fast_input_active': true,
        'local_egress_masked': ['203.0.113.55'],
      });
      final telemetry = QualityMonitorData()
        ..speedBps = 2200000
        ..delayMs = 158
        ..frameDelayMs = 9
        ..packetLossPct = 3.8
        ..rxBytesTotal = 8 * 1024 * 1024
        ..codecFormat = 'VP9'
        ..chroma = '4:4:4';

      final reportEn = formatVibeSanitizedDiagnosticReport(
        snapshot: snap,
        telemetry: telemetry,
        transportLabel: 'P2P · UDP',
        l10n: VibeL10n.en,
      );
      expect(
        reportEn,
        contains(
          'Transport Protection: FEC=on (10:2) | raw_loss=3.8% | effective_loss=0.2% | recovered=42 | fast_input=active',
        ),
      );
      expect(reportEn, contains('loss 0.2%'));
      expect(
        RegExp(r'\b\d{1,3}\.\d{1,3}\.\d{1,3}\.\d{1,3}\b').hasMatch(reportEn),
        isFalse,
      );

      final reportZh = formatVibeSanitizedDiagnosticReport(
        snapshot: snap,
        telemetry: telemetry,
        transportLabel: 'P2P · UDP',
        l10n: VibeL10n.zhCn,
      );
      expect(
        reportZh,
        contains(
          '传输保护: FEC=on (10:2) | raw_loss=3.8% | effective_loss=0.2% | recovered=42 | fast_input=active',
        ),
      );
    });

    for (final (label, glass, l10n) in [
      ('Light zh-CN', VibeGlassTheme.light, VibeL10n.zhCn),
      ('Dark zh-CN', VibeGlassTheme.dark, VibeL10n.zhCn),
      ('Light en', VibeGlassTheme.light, VibeL10n.en),
      ('Dark en', VibeGlassTheme.dark, VibeL10n.en),
    ]) {
      testWidgets(
          'VibeP2pDiagnosticsCard renders dual-metric loss, FEC badge, recovered count & Fast Input pill ($label)',
          (tester) async {
        final ffi = _FakeFFI();
        ffi.ffiModel.setConnectionType('123456789', true, true, 'p2p/udp');
        ffi.qualityMonitorModel.updateQualityStatus({
          'speed_bps': '2400000',
          'delay': '162',
          'frame_delay_ms': '10',
          'packet_loss_pct': '3.8',
          'rx_bytes_total': '${10 * 1024 * 1024}',
          'codec_format': 'H265',
          'chroma': '4:2:0',
        });

        final snap = VibeP2pDiagnosticsSnapshot.fromJson({
          ..._sampleFullPayload,
          'fec_enabled': true,
          'fec_mode': '10:2',
          'raw_loss_pct': 3.8,
          'effective_loss_pct': 0.2,
          'fec_recovered_packets': 42,
          'fast_input_active': true,
        });

        await tester.pumpWidget(
          _wrapTestApp(
            glass: glass,
            l10n: l10n,
            child: VibeP2pDiagnosticsCard(
              snapshot: snap,
              qualityMonitorModel: ffi.qualityMonitorModel,
              currentlyDirect: true,
              onClose: () {},
            ),
          ),
        );
        await tester.pump();

        expect(
          find.byKey(VibeP2pDiagnosticsCard.fecProtectionStripKey),
          findsOneWidget,
        );
        expect(
          find.byKey(VibeP2pDiagnosticsCard.fecModeBadgeKey),
          findsOneWidget,
        );
        expect(
          find.byKey(VibeP2pDiagnosticsCard.fecLossComparisonKey),
          findsOneWidget,
        );
        expect(
          find.byKey(VibeP2pDiagnosticsCard.fecRecoveredBadgeKey),
          findsOneWidget,
        );
        expect(
          find.byKey(VibeP2pDiagnosticsCard.fastInputPillKey),
          findsOneWidget,
        );

        // Primary Packet Loss metric shows post-FEC effective loss (0.2%) + raw subtitle.
        expect(find.text('0.2%'), findsOneWidget);
        expect(find.text(l10n.p2pDiagLossRawShort('3.8')), findsOneWidget);
        expect(find.text(l10n.p2pDiagFecModeBadge('10:2')), findsOneWidget);
        expect(
          find.text(l10n.p2pDiagLossDualComparison('3.8', '0.2')),
          findsOneWidget,
        );
        expect(find.text(l10n.p2pDiagFecRecovered(42)), findsOneWidget);
        expect(find.text(l10n.p2pDiagFastInputBadge), findsOneWidget);
      });
    }

    testWidgets(
        'VibeP2pDiagnosticsCard renders Bypass mode cleanly without overflow on compact 360px viewport',
        (tester) async {
      final ffi = _FakeFFI();
      ffi.ffiModel.setConnectionType('123456789', true, true, 'p2p/udp');
      ffi.qualityMonitorModel.updateQualityStatus({
        'speed_bps': '3200000',
        'delay': '18',
        'frame_delay_ms': '6',
        'packet_loss_pct': '0.0',
      });

      final snap = VibeP2pDiagnosticsSnapshot.fromJson({
        ..._sampleFullPayload,
        'fec_enabled': true,
        'fec_mode': 'bypass',
        'raw_loss_pct': null,
        'effective_loss_pct': 0.0,
        'fec_recovered_packets': 0,
        'fast_input_active': false,
      });

      await tester.pumpWidget(
        _wrapTestApp(
          glass: VibeGlassTheme.dark,
          l10n: VibeL10n.en,
          child: SizedBox(
            width: 360,
            height: 460,
            child: VibeP2pDiagnosticsCard(
              snapshot: snap,
              qualityMonitorModel: ffi.qualityMonitorModel,
              currentlyDirect: true,
              onClose: () {},
            ),
          ),
        ),
      );
      await tester.pump();

      expect(
        find.byKey(VibeP2pDiagnosticsCard.fecProtectionStripKey),
        findsOneWidget,
      );
      expect(find.text(VibeL10n.en.p2pDiagFecBypassBadge), findsOneWidget);
      expect(find.text(VibeL10n.en.p2pDiagFecZeroOverhead), findsOneWidget);
      expect(
        find.byKey(VibeP2pDiagnosticsCard.fecRecoveredBadgeKey),
        findsNothing,
      );
      expect(
        find.byKey(VibeP2pDiagnosticsCard.fastInputPillKey),
        findsNothing,
      );
    });

    testWidgets(
        'VibeP2pDiagnosticsCard hides protection strip completely when FEC & Fast Input are inactive',
        (tester) async {
      final ffi = _FakeFFI();
      ffi.ffiModel.setConnectionType('123456789', true, false, 'Relay');
      ffi.qualityMonitorModel.updateQualityStatus({
        'speed_bps': '1850000',
        'delay': '68',
        'frame_delay_ms': '12',
        'packet_loss_pct': '0.5',
      });

      final snap = VibeP2pDiagnosticsSnapshot.fromJson({
        ..._sampleFullPayload,
        'active_transport': 'Relay',
        'fec_enabled': false,
        'fec_mode': 'off',
        'fast_input_active': false,
      });

      await tester.pumpWidget(
        _wrapTestApp(
          glass: VibeGlassTheme.light,
          l10n: VibeL10n.zhCn,
          child: VibeP2pDiagnosticsCard(
            snapshot: snap,
            qualityMonitorModel: ffi.qualityMonitorModel,
            currentlyDirect: false,
            onClose: () {},
          ),
        ),
      );
      await tester.pump();

      expect(
        find.byKey(VibeP2pDiagnosticsCard.fecProtectionStripKey),
        findsNothing,
      );
      expect(find.byKey(VibeP2pDiagnosticsCard.fecModeBadgeKey), findsNothing);
      expect(find.byKey(VibeP2pDiagnosticsCard.fastInputPillKey), findsNothing);
      expect(find.text('0.5%'), findsOneWidget);
    });
  });

  group('Task S4 Quality-Aware Path Comparison & NIC Hygiene', () {
    test('fromJson parses S4 fields when present and keeps backward-compatible defaults when absent', () {
      final legacy = VibeP2pDiagnosticsSnapshot.fromJson(_sampleFullPayload);
      expect(legacy.localEgressIface, isNull);
      expect(legacy.localPhysicalIfaces, isEmpty);
      expect(legacy.qosPathScore, isNull);
      expect(legacy.qosSwitchCooldownMs, 0);
      expect(legacy.backupRelayProbeStatus, 'unconfigured');
      expect(legacy.backupRelayRttMs, isNull);
      expect(legacy.backupRelayScore, isNull);
      expect(legacy.backupRelayProbedAtMs, isNull);

      final s4 = VibeP2pDiagnosticsSnapshot.fromJson({
        ..._sampleFullPayload,
        'local_egress_iface': 'en0 (ethernet)',
        'local_physical_ifaces': ['en0 (ethernet)', 'en1 (wifi)'],
        'qos_path_score': 168.6,
        'qos_switch_cooldown_ms': 45000,
        'backup_relay_probe_status': 'ok',
        'backup_relay_rtt_ms': 85,
        'backup_relay_score': 85.0,
        'backup_relay_probed_at_ms': 1765350010000,
      });
      expect(s4.localEgressIface, 'en0 (ethernet)');
      expect(s4.localPhysicalIfaces, ['en0 (ethernet)', 'en1 (wifi)']);
      expect(s4.qosPathScore, 168.6);
      expect(s4.qosSwitchCooldownMs, 45000);
      expect(s4.backupRelayProbeStatus, 'ok');
      expect(s4.backupRelayRttMs, 85);
      expect(s4.backupRelayScore, 85.0);
      expect(s4.backupRelayProbedAtMs, 1765350010000);

      final updated = s4.copyWith(
        localEgressIface: 'en1 (wifi)',
        qosPathScore: 92.0,
        qosSwitchCooldownMs: 0,
        backupRelayProbeStatus: 'timeout',
      );
      expect(updated.localEgressIface, 'en1 (wifi)');
      expect(updated.localPhysicalIfaces, ['en0 (ethernet)', 'en1 (wifi)']);
      expect(updated.qosPathScore, 92.0);
      expect(updated.qosSwitchCooldownMs, 0);
      expect(updated.backupRelayProbeStatus, 'timeout');
      expect(updated.backupRelayRttMs, 85);

      final negativeCooldown = VibeP2pDiagnosticsSnapshot.fromJson({
        ..._sampleFullPayload,
        'qos_switch_cooldown_ms': -1000,
      });
      expect(negativeCooldown.qosSwitchCooldownMs, 0);
    });

    test('computeVibePathScore matches Rust formula and clamps edge inputs', () {
      expect(computeVibePathScore(165, 0.2), closeTo(168.6, 0.001));
      expect(computeVibePathScore(85, 0.0), 85.0);
      expect(computeVibePathScore(-20, 2.0), 36.0);
      expect(computeVibePathScore(50, -5.0), 50.0);
      expect(computeVibePathScore(50, 150.0), 1850.0);
      expect(computeVibePathScore(40, double.nan), 40.0);
      expect(computeVibePathScore(40, double.infinity), 40.0);
      expect(computeVibePathScore(40, double.negativeInfinity), 40.0);
    });

    test('localizes S4 QoS degraded reasons and gate_backup_relay_better in zh_CN and en', () {
      expect(
        localizeVibeQosDegradedReason('high_loss', VibeL10n.zhCn),
        contains('>3%'),
      );
      expect(
        localizeVibeQosDegradedReason('high_loss', VibeL10n.en),
        contains('>3%'),
      );
      expect(
        localizeVibeQosDegradedReason('fec_saturated_loss', VibeL10n.zhCn),
        VibeL10n.zhCn.p2pQosReasonFecSaturatedLoss,
      );
      expect(
        localizeVibeQosDegradedReason('fec_saturated_loss', VibeL10n.en),
        VibeL10n.en.p2pQosReasonFecSaturatedLoss,
      );
      expect(
        localizeVibeReasonCode('gate_backup_relay_better', VibeL10n.zhCn),
        VibeL10n.zhCn.p2pReasonGateBackupRelayBetter,
      );
      expect(
        localizeVibeReasonCode('gate_backup_relay_better', VibeL10n.en),
        VibeL10n.en.p2pReasonGateBackupRelayBetter,
      );
    });

    for (final (label, glass, l10n) in [
      ('Light zh-CN', VibeGlassTheme.light, VibeL10n.zhCn),
      ('Dark en', VibeGlassTheme.dark, VibeL10n.en),
    ]) {
      testWidgets(
          'VibeP2pDiagnosticsCard renders side-by-side path comparison, Preferred highlight, NIC pill, probe refresh & quick switch ($label)',
          (tester) async {
        final ffi = _FakeFFI();
        ffi.ffiModel.setConnectionType('123456789', true, true, 'p2p/udp');
        ffi.qualityMonitorModel.updateQualityStatus({
          'speed_bps': '2100000',
          'delay': '165',
          'frame_delay_ms': '11',
          'packet_loss_pct': '0.2',
          'rx_bytes_total': '${6 * 1024 * 1024}',
        });

        final bridge = _MockP2pDiagnosticsBridge();
        var quickSwitchCount = 0;

        final snap = VibeP2pDiagnosticsSnapshot.fromJson({
          ..._sampleFullPayload,
          'local_egress_iface': 'en0 (ethernet)',
          'local_egress_masked': ['203.0.*.*'],
          'backup_relay_configured': true,
          'qos_path_score': 168.6,
          'qos_switch_cooldown_ms': 32000,
          'backup_relay_probe_status': 'ok',
          'backup_relay_rtt_ms': 85,
          'backup_relay_score': 85.0,
        });

        await tester.pumpWidget(
          _wrapTestApp(
            glass: glass,
            l10n: l10n,
            child: VibeP2pDiagnosticsCard(
              snapshot: snap,
              qualityMonitorModel: ffi.qualityMonitorModel,
              currentlyDirect: true,
              onClose: () {},
              onProbeBackupRelay: ({bool force = false}) =>
                  bridge.triggerBackupRelayProbe(force: force),
              onQuickSwitchRelay: () async => quickSwitchCount++,
            ),
          ),
        );
        await tester.pump();

        expect(
          find.byKey(VibeP2pDiagnosticsCard.localEgressIfaceKey),
          findsOneWidget,
        );
        expect(
          find.text(l10n.p2pDiagPhysicalEgressIface('en0 (ethernet)')),
          findsOneWidget,
        );
        expect(
          find.byKey(VibeP2pDiagnosticsCard.pathComparisonCardKey),
          findsOneWidget,
        );
        expect(
          find.byKey(VibeP2pDiagnosticsCard.currentPathTileKey),
          findsOneWidget,
        );
        expect(
          find.byKey(VibeP2pDiagnosticsCard.backupRelayTileKey),
          findsOneWidget,
        );
        expect(find.text(l10n.p2pDiagPathScore(169)), findsOneWidget);
        expect(find.text(l10n.p2pDiagPathScore(85)), findsOneWidget);
        expect(find.text('85 ms · 0.0%'), findsOneWidget);
        expect(find.text(l10n.p2pDiagPathPreferredBadge), findsOneWidget);
        expect(
          find.descendant(
            of: find.byKey(VibeP2pDiagnosticsCard.backupRelayTileKey),
            matching: find.text(l10n.p2pDiagPathPreferredBadge),
          ),
          findsOneWidget,
        );
        expect(find.text(l10n.p2pDiagSwitchCooldownBadge(32)), findsOneWidget);

        // Tap refresh probe button.
        final probeBtn =
            find.byKey(VibeP2pDiagnosticsCard.probeBackupRelayButtonKey);
        await tester.ensureVisible(probeBtn);
        await tester.tap(probeBtn);
        await tester.pump();
        expect(bridge.callLog, contains('probeBackupRelay:force=true'));

        // Tap one-click Switch to Backup button.
        final switchBtn =
            find.byKey(VibeP2pDiagnosticsCard.switchBackupRelayButtonKey);
        await tester.ensureVisible(switchBtn);
        await tester.tap(switchBtn);
        await tester.pump();
        expect(quickSwitchCount, 1);
      });
    }

    testWidgets(
        'VibeP2pDiagnosticsCard handles probing, unreachable, Active-on-backup, and unconfigured states',
        (tester) async {
      final ffi = _FakeFFI();
      ffi.ffiModel.setConnectionType('123456789', true, true, 'p2p/udp');
      ffi.qualityMonitorModel.updateQualityStatus({'delay': '42'});

      // Probing state
      final probingSnap = VibeP2pDiagnosticsSnapshot.fromJson({
        ..._sampleFullPayload,
        'backup_relay_configured': true,
        'backup_relay_probe_status': 'probing',
      });
      await tester.pumpWidget(
        _wrapTestApp(
          glass: VibeGlassTheme.light,
          l10n: VibeL10n.en,
          child: VibeP2pDiagnosticsCard(
            snapshot: probingSnap,
            qualityMonitorModel: ffi.qualityMonitorModel,
            currentlyDirect: true,
            onClose: () {},
          ),
        ),
      );
      await tester.pump();
      expect(find.text(VibeL10n.en.p2pDiagBackupProbeProbing), findsOneWidget);

      // Unreachable state
      final unreachableSnap = probingSnap.copyWith(
        backupRelayProbeStatus: 'unreachable',
      );
      await tester.pumpWidget(
        _wrapTestApp(
          glass: VibeGlassTheme.dark,
          l10n: VibeL10n.zhCn,
          child: VibeP2pDiagnosticsCard(
            snapshot: unreachableSnap,
            qualityMonitorModel: ffi.qualityMonitorModel,
            currentlyDirect: true,
            onClose: () {},
          ),
        ),
      );
      await tester.pump();
      expect(
        find.text(VibeL10n.zhCn.p2pDiagBackupProbeUnreachable),
        findsOneWidget,
      );

      // Active on Backup Relay -> shows Active badge instead of Switch button
      final activeBackupSnap = VibeP2pDiagnosticsSnapshot.fromJson({
        ..._sampleFullPayload,
        'active_transport': 'Relay',
        'active_relay_mode': 'backup',
        'backup_relay_configured': true,
        'backup_relay_probe_status': 'ok',
        'backup_relay_rtt_ms': 62,
        'backup_relay_score': 62.0,
      });
      await tester.pumpWidget(
        _wrapTestApp(
          glass: VibeGlassTheme.dark,
          l10n: VibeL10n.en,
          child: VibeP2pDiagnosticsCard(
            snapshot: activeBackupSnap,
            qualityMonitorModel: ffi.qualityMonitorModel,
            currentlyDirect: false,
            onClose: () {},
          ),
        ),
      );
      await tester.pump();
      expect(find.text(VibeL10n.en.p2pDiagPathActiveBadge), findsOneWidget);
      expect(
        find.byKey(VibeP2pDiagnosticsCard.switchBackupRelayButtonKey),
        findsNothing,
      );

      // Timeout state + Current Path preferred over Backup Relay on compact 360px viewport
      final currentBetterSnap = VibeP2pDiagnosticsSnapshot.fromJson({
        ..._sampleFullPayload,
        'local_egress_iface': 'en0 (ethernet)',
        'active_transport': 'Relay',
        'active_relay_mode': 'default',
        'backup_relay_configured': true,
        'qos_path_score': 38.0,
        'backup_relay_probe_status': 'ok',
        'backup_relay_rtt_ms': 110,
        'backup_relay_score': 110.0,
      });
      await tester.pumpWidget(
        _wrapTestApp(
          glass: VibeGlassTheme.light,
          l10n: VibeL10n.zhCn,
          child: SizedBox(
            width: 360,
            height: 460,
            child: VibeP2pDiagnosticsCard(
              snapshot: currentBetterSnap,
              qualityMonitorModel: ffi.qualityMonitorModel,
              currentlyDirect: false,
              onClose: () {},
            ),
          ),
        ),
      );
      await tester.pump();
      expect(
        find.descendant(
          of: find.byKey(VibeP2pDiagnosticsCard.currentPathTileKey),
          matching: find.text(VibeL10n.zhCn.p2pDiagPathPreferredBadge),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: find.byKey(VibeP2pDiagnosticsCard.backupRelayTileKey),
          matching: find.text(VibeL10n.zhCn.p2pDiagPathPreferredBadge),
        ),
        findsNothing,
      );
      // On Default Relay with tempForceRelay == false -> Switch to Backup button is shown.
      expect(
        find.byKey(VibeP2pDiagnosticsCard.switchBackupRelayButtonKey),
        findsOneWidget,
      );

      // On Default Relay with tempForceRelay == true (e.g. after fallback from unconfigured
      // controlled host or manual temp-force-relay toggle) -> Switch to Backup button MUST
      // remain visible and actionable instead of dead-ending the user.
      var defaultTempRelaySwitchCount = 0;
      final defaultRelayWithTempForceSnap = currentBetterSnap.copyWith(
        tempForceRelay: true,
        backupRelayRttMs: 85,
        backupRelayScore: 85.0,
      );
      await tester.pumpWidget(
        _wrapTestApp(
          glass: VibeGlassTheme.light,
          l10n: VibeL10n.zhCn,
          child: VibeP2pDiagnosticsCard(
            snapshot: defaultRelayWithTempForceSnap,
            qualityMonitorModel: ffi.qualityMonitorModel,
            currentlyDirect: false,
            onClose: () {},
            onQuickSwitchRelay: () async => defaultTempRelaySwitchCount++,
          ),
        ),
      );
      await tester.pump();
      final defaultTempSwitchBtn =
          find.byKey(VibeP2pDiagnosticsCard.switchBackupRelayButtonKey);
      expect(defaultTempSwitchBtn, findsOneWidget);
      await tester.ensureVisible(defaultTempSwitchBtn);
      await tester.tap(defaultTempSwitchBtn);
      await tester.pump();
      expect(defaultTempRelaySwitchCount, 1);

      // Timeout state
      final timeoutSnap = currentBetterSnap.copyWith(
        backupRelayProbeStatus: 'timeout',
      );
      await tester.pumpWidget(
        _wrapTestApp(
          glass: VibeGlassTheme.dark,
          l10n: VibeL10n.en,
          child: VibeP2pDiagnosticsCard(
            snapshot: timeoutSnap,
            qualityMonitorModel: ffi.qualityMonitorModel,
            currentlyDirect: true,
            onClose: () {},
          ),
        ),
      );
      await tester.pump();
      expect(find.text(VibeL10n.en.p2pDiagBackupProbeTimeout), findsOneWidget);

      // Unconfigured backup relay -> hides Path Comparison section
      final unconfiguredSnap = activeBackupSnap.copyWith(
        backupRelayConfigured: false,
      );
      await tester.pumpWidget(
        _wrapTestApp(
          glass: VibeGlassTheme.light,
          l10n: VibeL10n.en,
          child: VibeP2pDiagnosticsCard(
            snapshot: unconfiguredSnap,
            qualityMonitorModel: ffi.qualityMonitorModel,
            currentlyDirect: true,
            onClose: () {},
          ),
        ),
      );
      await tester.pump();
      expect(
        find.byKey(VibeP2pDiagnosticsCard.pathComparisonCardKey),
        findsNothing,
      );
    });

    test('formatVibeSanitizedDiagnosticReport includes S4 iface, score & backup probe without leaking raw IPs or relay hostnames', () {
      final snap = VibeP2pDiagnosticsSnapshot.fromJson({
        ..._sampleFullPayload,
        'local_egress_iface': 'en0 (ethernet) 198.51.100.24',
        'local_egress_masked': ['203.0.113.88'],
        'qos_path_score': 168.6,
        'backup_relay_configured': true,
        'backup_relay_probe_status': 'ok',
        'backup_relay_rtt_ms': 85,
        'backup_relay_score': 85.0,
      });
      final telemetry = QualityMonitorData()
        ..speedBps = 1900000
        ..delayMs = 165
        ..frameDelayMs = 10
        ..packetLossPct = 0.2;

      final reportEn = formatVibeSanitizedDiagnosticReport(
        snapshot: snap,
        telemetry: telemetry,
        transportLabel: 'P2P · UDP',
        l10n: VibeL10n.en,
      );
      expect(reportEn, contains('iface=en0 (ethernet) 198.51.*.*'));
      expect(reportEn, contains('score=168.6'));
      expect(
        reportEn,
        contains('Backup Relay Probe: status=ok | rtt=85ms | score=85.0'),
      );
      expect(
        RegExp(r'\b\d{1,3}\.\d{1,3}\.\d{1,3}\.\d{1,3}\b').hasMatch(reportEn),
        isFalse,
      );

      final reportZh = formatVibeSanitizedDiagnosticReport(
        snapshot: snap,
        telemetry: telemetry,
        transportLabel: 'P2P · UDP',
        l10n: VibeL10n.zhCn,
      );
      expect(
        reportZh,
        contains('备选中继探测: status=ok | rtt=85ms | score=85.0'),
      );
    });
  });

  group('E2a-4 Render Pipeline & Decode Latency Diagnostics', () {
    test('formatVibeRenderPipelineLabel & formatVibeDecodeLatencyText cover all pipeline states', () {
      expect(
        formatVibeRenderPipelineLabel('metal_nv12_p3'),
        'Metal · NV12 · Display P3',
      );
      expect(
        formatVibeRenderPipelineLabel('metal_bgra_p3'),
        'Metal · 32BGRA · Display P3',
      );
      expect(
        formatVibeRenderPipelineLabel('flutter_texture_bgra'),
        'FlutterTexture · 32BGRA',
      );
      expect(formatVibeRenderPipelineLabel('pixel_buffer'), 'PixelBuffer');
      expect(
        formatVibeRenderPipelineLabel(null, isNativeMetalActive: true),
        'Metal · NV12 · Display P3',
      );
      expect(
        formatVibeRenderPipelineLabel(
          '',
          isNativeMetalActive: false,
          isGpuTextureActive: true,
        ),
        'FlutterTexture · 32BGRA',
      );
      expect(
        formatVibeRenderPipelineLabel(
          null,
          isNativeMetalActive: false,
          isGpuTextureActive: false,
        ),
        'PixelBuffer',
      );
      expect(formatVibeRenderPipelineLabel(null), '-');

      expect(
        formatVibeDecodeLatencyText(p50Ms: 0.97, p95Ms: 1.15),
        '0.97 ms (P95 1.15 ms)',
      );
      expect(formatVibeDecodeLatencyText(p50Ms: 1.6), '1.60 ms');
      expect(formatVibeDecodeLatencyText(), '-');
    });

    test('QualityMonitorModel parses render_pipeline and keeps lastDecodeMs on static idle ticks', () {
      final ffi = _FakeFFI();
      ffi.qualityMonitorModel.updateQualityStatus({
        'speed_bps': '2400000',
        'decode_p50_ms': '0.97',
        'decode_p95_ms': '1.15',
        'render_pipeline': 'metal_nv12_p3',
      });
      expect(ffi.qualityMonitorModel.data.renderPipeline, 'metal_nv12_p3');
      expect(ffi.qualityMonitorModel.data.decodeP50Ms, closeTo(0.97, 1e-6));
      expect(ffi.qualityMonitorModel.data.lastDecodeP50Ms, closeTo(0.97, 1e-6));

      // Static idle tick (no frames decoded): decodeP50Ms becomes null for L3
      // accuracy, while lastDecodeP50Ms & renderPipeline persist for diagnostics UI.
      ffi.qualityMonitorModel.updateQualityStatus({
        'speed_bps': '12000',
        'decode_p50_ms': '',
        'decode_p95_ms': '',
        'render_pipeline': 'metal_nv12_p3',
      });
      expect(ffi.qualityMonitorModel.data.decodeP50Ms, isNull);
      expect(ffi.qualityMonitorModel.data.lastDecodeP50Ms, closeTo(0.97, 1e-6));
      expect(ffi.qualityMonitorModel.data.lastDecodeP95Ms, closeTo(1.15, 1e-6));
      expect(ffi.qualityMonitorModel.data.renderPipeline, 'metal_nv12_p3');
    });

    testWidgets(
        'VibeP2pDiagnosticsCard displays active render pipeline badge, decode latency & sanitized report line',
        (tester) async {
      final ffi = _FakeFFI();
      ffi.ffiModel.setConnectionType('123456789', true, true, 'p2p/udp');
      ffi.qualityMonitorModel.updateQualityStatus({
        'speed_bps': '3200000',
        'delay': '24',
        'frame_delay_ms': '3',
        'decode_p50_ms': '0.97',
        'decode_p95_ms': '1.15',
        'render_pipeline': 'metal_nv12_p3',
        'codec_format': 'H265',
        'chroma': '4:2:0',
      });

      final snap = VibeP2pDiagnosticsSnapshot.fromJson(_sampleFullPayload);
      String? copiedReport;

      await tester.pumpWidget(
        _wrapTestApp(
          glass: VibeGlassTheme.dark,
          l10n: VibeL10n.zhCn,
          child: VibeP2pDiagnosticsCard(
            snapshot: snap,
            qualityMonitorModel: ffi.qualityMonitorModel,
            currentlyDirect: true,
            isNativeMetalActive: true,
            isGpuTextureActive: true,
            onClose: () {},
            onCopyReport: (r) async => copiedReport = r,
          ),
        ),
      );
      await tester.pump();

      expect(
        find.byKey(VibeP2pDiagnosticsCard.renderPipelineStripKey),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: find.byKey(VibeP2pDiagnosticsCard.renderPipelineBadgeKey),
          matching: find.text('Metal · NV12 · Display P3'),
        ),
        findsOneWidget,
      );
      expect(
        tester
            .widget<Text>(
              find.byKey(VibeP2pDiagnosticsCard.decodeLatencyValueKey),
            )
            .data,
        '0.97 ms',
      );
      expect(find.text('P95 1.15 ms'), findsOneWidget);

      final copyBtn = find.byKey(VibeP2pDiagnosticsCard.copyReportButtonKey);
      await tester.ensureVisible(copyBtn);
      await tester.tap(copyBtn);
      await tester.pump();
      expect(
        copiedReport,
        contains(
          '渲染管线: Metal · NV12 · Display P3 | decode 0.97 ms (P95 1.15 ms)',
        ),
      );

      // Verify fallback pipeline transitions cleanly (FlutterTexture -> PixelBuffer).
      ffi.qualityMonitorModel.updateQualityStatus({
        'speed_bps': '2400000',
        'decode_p50_ms': '2.49',
        'decode_p95_ms': '2.85',
        'render_pipeline': 'flutter_texture_bgra',
      });
      await tester.pump();
      expect(find.text('FlutterTexture · 32BGRA'), findsOneWidget);
      expect(find.text('2.49 ms'), findsOneWidget);

      ffi.qualityMonitorModel.updateQualityStatus({
        'speed_bps': '1800000',
        'decode_p50_ms': '4.10',
        'decode_p95_ms': '5.20',
        'render_pipeline': 'pixel_buffer',
      });
      await tester.pump();
      expect(find.text('PixelBuffer'), findsOneWidget);
      expect(find.text('4.10 ms'), findsOneWidget);
    });
  });
}
