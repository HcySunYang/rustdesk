import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_hbb/common/vibe_benchmark_recorder.dart';
import 'package:flutter_hbb/common/vibe_glass/vibe_glass_theme.dart';
import 'package:flutter_hbb/common/vibe_l10n/vibe_l10n.dart';
import 'package:flutter_hbb/common/vibe_p2p_diagnostics.dart';
import 'package:flutter_hbb/desktop/widgets/vibe_p2p_diagnostics_card.dart';
import 'package:flutter_hbb/models/model.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:uuid/uuid.dart';

final _benchTestSessionId = UuidValue('00000000-0000-4000-8000-000000000099');

class _BenchFakeFFI implements FFI {
  @override
  UuidValue get sessionId => _benchTestSessionId;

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

Widget _wrapCard({
  required Widget child,
  VibeStrings l10n = VibeL10n.en,
}) {
  final glass = VibeGlassTheme.dark;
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

Map<String, dynamic> _periodicEvt({
  required int speedBps,
  int? delayMs = 68,
  String codec = 'H265',
  String chroma = '4:2:0',
  double? captureWaitP50 = 2.1,
  double? captureWaitP95 = 4.8,
  double? encodeP50 = 5.3,
  double? encodeP95 = 7.9,
  double? txQueueP50 = 0.85,
  double? txQueueP95 = 3.4,
  double? netRttP50 = 68.0,
  double? netRttP95 = 84.0,
  double? decodeP50 = 2.4,
  double? decodeP95 = 4.1,
  double? renderP50 = 16.67,
  double? renderP95 = 18.2,
  double? renderP99 = 19.2,
  double? renderMax = 22.5,
  int? renderFrames = 60,
  int? hitch50 = 0,
  int? hitch150 = 0,
  int? dropped = 0,
  int? idr = 0,
  int? fecRecoveredTotal = 100,
  double? packetLossPct = 0.2,
}) {
  return <String, dynamic>{
    'speed_bps': speedBps.toString(),
    if (delayMs != null) 'delay': delayMs.toString(),
    'codec_format': codec,
    'chroma': chroma,
    if (packetLossPct != null) 'packet_loss_pct': packetLossPct.toString(),
    'capture_wait_p50_ms': captureWaitP50?.toString() ?? '',
    'capture_wait_p95_ms': captureWaitP95?.toString() ?? '',
    'encode_p50_ms': encodeP50?.toString() ?? '',
    'encode_p95_ms': encodeP95?.toString() ?? '',
    'tx_queue_p50_ms': txQueueP50?.toString() ?? '',
    'tx_queue_p95_ms': txQueueP95?.toString() ?? '',
    'net_rtt_p50_ms': netRttP50?.toString() ?? '',
    'net_rtt_p95_ms': netRttP95?.toString() ?? '',
    'decode_p50_ms': decodeP50?.toString() ?? '',
    'decode_p95_ms': decodeP95?.toString() ?? '',
    'render_interval_p50_ms': renderP50?.toString() ?? '',
    'render_interval_p95_ms': renderP95?.toString() ?? '',
    'render_interval_p99_ms': renderP99?.toString() ?? '',
    'render_interval_max_ms': renderMax?.toString() ?? '',
    'render_frames': renderFrames?.toString() ?? '',
    'render_hitch_gt50ms': hitch50?.toString() ?? '',
    'render_hitch_gt150ms': hitch150?.toString() ?? '',
    'dropped_frames': dropped?.toString() ?? '',
    'idr_frames': idr?.toString() ?? '',
    'fec_recovered_total': fecRecoveredTotal?.toString() ?? '',
  };
}

void main() {
  group('QualityMonitorModel 6-stage incremental merge', () {
    test(
        'TestDelay incremental updates preserve 6-stage fields and do not fire periodic listeners',
        () {
      final ffi = _BenchFakeFFI();
      final model = ffi.qualityMonitorModel;
      var periodicCalls = 0;
      model.addPeriodicSampleListener((_) => periodicCalls++);

      // 1. Periodic sample populates all 20 fields and fires listener once.
      model.updateQualityStatus(
        _periodicEvt(
          speedBps: 1000000,
          captureWaitP50: 2.1,
          captureWaitP95: 4.8,
          encodeP50: 5.3,
          encodeP95: 7.9,
          txQueueP50: 0.85,
          txQueueP95: 3.4,
          netRttP50: 68.0,
          netRttP95: 84.0,
          decodeP50: 2.4,
          decodeP95: 4.1,
          renderP50: 16.67,
          renderP95: 18.2,
          renderP99: 19.5,
          renderMax: 35.0,
          renderFrames: 60,
          hitch50: 1,
          hitch150: 0,
          dropped: 2,
          idr: 1,
          fecRecoveredTotal: 42,
        ),
      );
      expect(periodicCalls, 1);
      expect(model.data.captureWaitP50Ms, 2.1);
      expect(model.data.encodeP95Ms, 7.9);
      expect(model.data.txQueueP50Ms, 0.85);
      expect(model.data.netRttP95Ms, 84.0);
      expect(model.data.decodeP50Ms, 2.4);
      expect(model.data.renderIntervalP99Ms, 19.5);
      expect(model.data.renderIntervalMaxMs, 35.0);
      expect(model.data.renderFrames, 60);
      expect(model.data.renderHitchGt50ms, 1);
      expect(model.data.renderHitchGt150ms, 0);
      expect(model.data.droppedFrames, 2);
      expect(model.data.idrFrames, 1);
      expect(model.data.fecRecoveredTotal, 42);

      // 2. TestDelay incremental update (empty speed_bps) must NOT clear any
      //    of the 20 fields and must NOT invoke periodic listeners.
      model.updateQualityStatus(<String, dynamic>{
        'delay': '72',
        'speed_bps': '',
        'capture_wait_p50_ms': '',
        'encode_p50_ms': '',
        'render_frames': '',
      });
      expect(periodicCalls, 1);
      expect(model.data.delayMs, 72);
      expect(model.data.captureWaitP50Ms, 2.1);
      expect(model.data.encodeP50Ms, 5.3);
      expect(model.data.renderFrames, 60);
      expect(model.data.fecRecoveredTotal, 42);

      // 3. Subsequent periodic sample from an older server missing server-side
      //    stages clears missing keys to null (never fabricating 0).
      model.updateQualityStatus(
        _periodicEvt(
          speedBps: 500000,
          captureWaitP50: null,
          captureWaitP95: null,
          encodeP50: null,
          encodeP95: null,
          txQueueP50: null,
          txQueueP95: null,
          fecRecoveredTotal: null,
        ),
      );
      expect(periodicCalls, 2);
      expect(model.data.captureWaitP50Ms, isNull);
      expect(model.data.captureWaitP95Ms, isNull);
      expect(model.data.encodeP50Ms, isNull);
      expect(model.data.encodeP95Ms, isNull);
      expect(model.data.txQueueP50Ms, isNull);
      expect(model.data.txQueueP95Ms, isNull);
      expect(model.data.fecRecoveredTotal, isNull);
      expect(model.data.decodeP50Ms, 2.4);

      // 4. resetSessionStats clears all 20 fields.
      model.resetSessionStats();
      expect(model.data.decodeP50Ms, isNull);
      expect(model.data.renderIntervalP50Ms, isNull);
      expect(model.data.renderFrames, isNull);
    });
  });

  group('VibeBenchmarkRecorder aggregation & schema v1', () {
    testWidgets('aggregates full 60-second run accurately into Schema v1 JSON',
        (tester) async {
      final ffi = _BenchFakeFFI();
      final model = ffi.qualityMonitorModel;
      final recorder = VibeBenchmarkRecorder(
        durationSeconds: 60,
        platformOverride: 'macos',
      );

      // Seed pre-recording baseline FEC recovered count = 100.
      model.updateQualityStatus(
        _periodicEvt(speedBps: 200000, fecRecoveredTotal: 100),
      );

      const snap = VibeP2pDiagnosticsSnapshot(
        peerIdMasked: '123***789',
        activeTransport: 'P2P/UDP',
        activeRelayMode: 'none',
        fecEnabled: true,
        fecMode: '10:1',
        rawLossPct: 0.5,
        effectiveLossPct: 0.2,
        fecRecoveredPackets: 100,
        fastInputActive: true,
      );

      recorder.start(
        qualityMonitorModel: model,
        snapshotProvider: () => snap,
        transportLabelProvider: () => 'P2P · UDP',
        attachUiTimings: false,
      );
      expect(recorder.isRecording, isTrue);

      // Feed 15 static seconds (0 frames, 15,000 B/s = 0.12 Mbps)
      // + 45 motion seconds (60 frames/s, 1,400,000 B/s = 11.20 Mbps),
      // with 2 hitches >50ms, 0 >150ms, max freeze 64.5ms, 4 IDRs, +14 FEC.
      for (var sec = 1; sec <= 60; sec++) {
        final isStatic = sec <= 15;
        final fecTotal = 100 + (sec >= 46 ? (sec - 46) : 0);
        model.updateQualityStatus(
          _periodicEvt(
            speedBps: isStatic ? 15000 : 1400000, // 0.12 Mbps vs 11.20 Mbps
            captureWaitP50: 2.1,
            captureWaitP95: 4.8,
            encodeP50: 5.3,
            encodeP95: 7.9,
            txQueueP50: 0.85,
            txQueueP95: 3.4,
            netRttP50: 68.0,
            netRttP95: 84.0,
            decodeP50: 2.4,
            decodeP95: 4.1,
            renderP50: isStatic ? null : 16.67,
            renderP95: isStatic ? null : 18.2,
            renderP99: isStatic ? null : (sec == 50 ? 25.0 : 19.2),
            renderMax: isStatic ? null : (sec == 50 ? 64.5 : 21.0),
            renderFrames: isStatic ? 0 : 60,
            hitch50: (sec == 25 || sec == 50) ? 1 : 0,
            hitch150: 0,
            dropped: 0,
            idr: (sec == 50 || sec == 53 || sec == 56 || sec == 59) ? 1 : 0,
            fecRecoveredTotal: fecTotal,
          ),
        );
        await tester.pump(const Duration(seconds: 1));
      }

      expect(recorder.isCompleted, isTrue);
      final report = recorder.report!;
      final json = report.toJsonMap();

      expect(json['schema_version'], 1);
      expect(json['layer'], 'L3');
      expect(json['duration_sec'], 60);
      expect(json['samples_collected'], 60);
      expect(json['active_seconds'], 45);

      expect(json['environment'], {
        'platform': 'macos',
        'codec': 'H265',
        'chroma': '4:2:0',
      });

      final link = json['link'] as Map<String, dynamic>;
      expect(link['transport'], 'P2P · UDP');
      expect(link['relay_mode'], 'none');
      expect(link['static_avg_bitrate_mbps'], closeTo(0.12, 0.01));
      expect(link['motion_avg_bitrate_mbps'], closeTo(11.20, 0.01));
      expect(link['avg_bitrate_mbps'], closeTo(8.43, 0.02));
      expect(link['effective_loss_pct'], closeTo(0.2, 0.01));
      expect(link['raw_loss_pct'], closeTo(0.5, 0.01));
      expect(link['fec_enabled'], isTrue);
      expect(link['fec_mode'], '10:1');
      expect(link['fec_recovered_packets'], 14);
      expect(link['fast_input_active'], isTrue);

      final stages = json['stages_ms'] as Map<String, dynamic>;
      expect(stages['capture_wait_ms'], {'p50': 2.1, 'p95': 4.8});
      expect(stages['encode_ms'], {'p50': 5.3, 'p95': 7.9});
      expect(stages['tx_queue_ms'], {'p50': 0.85, 'p95': 3.4});
      expect(stages['net_rtt_ms'], {'p50': 68.0, 'p95': 84.0});
      expect(stages['decode_ms'], {'p50': 2.4, 'p95': 4.1});
      expect(stages['render_interval_ms'], {'p50': 16.67, 'p95': 18.2});

      final fluidity = json['fluidity'] as Map<String, dynamic>;
      expect(fluidity['total_render_frames'], 2700);
      expect(fluidity['fps_avg'], 60.0);
      // 1000 / 19.2 ~= 52.08
      expect(fluidity['fps_1pct_low'], closeTo(52.08, 0.1));
      expect(fluidity['hitch_gt50ms'], 2);
      expect(fluidity['hitch_gt150ms'], 0);
      expect(fluidity['max_freeze_ms'], 64.5);
      expect(fluidity['dropped_frames'], 0);
      expect(fluidity['idr_frames'], 4);

      final decoded =
          jsonDecode(report.toSanitizedJsonString()) as Map<String, dynamic>;
      expect(decoded['schema_version'], 1);

      recorder.dispose();
    });

    testWidgets(
        'old peer missing server stages stays null in JSON and "-" in Markdown (never 0)',
        (tester) async {
      final ffi = _BenchFakeFFI();
      final model = ffi.qualityMonitorModel;
      final recorder = VibeBenchmarkRecorder(
        durationSeconds: 3,
        platformOverride: 'macos',
      );

      recorder.start(
        qualityMonitorModel: model,
        snapshotProvider: () => VibeP2pDiagnosticsSnapshot.empty,
        transportLabelProvider: () => 'Relay',
        attachUiTimings: false,
      );

      for (var i = 0; i < 3; i++) {
        model.updateQualityStatus(
          _periodicEvt(
            speedBps: 500000,
            delayMs: 44,
            captureWaitP50: null,
            captureWaitP95: null,
            encodeP50: null,
            encodeP95: null,
            txQueueP50: null,
            txQueueP95: null,
            netRttP50: null,
            netRttP95: null,
            decodeP50: 3.0,
            decodeP95: 4.5,
            renderP50: 16.6,
            renderP95: 17.8,
            renderP99: 18.5,
            renderMax: 20.0,
            renderFrames: 58,
            fecRecoveredTotal: null,
          ),
        );
        await tester.pump(const Duration(seconds: 1));
      }

      final report = recorder.report!;
      final stages =
          report.toJsonMap()['stages_ms'] as Map<String, dynamic>;
      expect(stages['capture_wait_ms'], isNull);
      expect(stages['encode_ms'], isNull);
      expect(stages['tx_queue_ms'], isNull);
      // net_rtt_ms falls back cleanly to delayMs (44ms)
      expect(stages['net_rtt_ms'], {'p50': 44.0, 'p95': 44.0});
      expect(stages['decode_ms'], {'p50': 3.0, 'p95': 4.5});

      final md = report.toSanitizedMarkdownCard(VibeL10n.en);
      expect(md, contains('| `capture_wait_ms` | - | - |'));
      expect(md, contains('| `encode_ms` | - | - |'));
      expect(md, contains('| `tx_queue_ms` | - | - |'));
      expect(md, contains('| `net_rtt_ms` | 44.00 | 44.00 |'));

      recorder.dispose();
    });

    testWidgets('cancel() and dispose() detach timers and listeners cleanly',
        (tester) async {
      final ffi = _BenchFakeFFI();
      final model = ffi.qualityMonitorModel;
      final recorder = VibeBenchmarkRecorder(durationSeconds: 10);
      var notifications = 0;
      recorder.addListener(() => notifications++);

      recorder.start(
        qualityMonitorModel: model,
        snapshotProvider: () => VibeP2pDiagnosticsSnapshot.empty,
        transportLabelProvider: () => 'P2P',
        attachUiTimings: false,
      );
      await tester.pump(const Duration(seconds: 3));
      expect(recorder.elapsedSeconds, 3);
      expect(recorder.isRecording, isTrue);

      recorder.cancel();
      expect(recorder.isIdle, isTrue);
      expect(recorder.elapsedSeconds, 0);
      expect(recorder.report, isNull);

      final notificationsAfterCancel = notifications;
      // Advancing time and pushing new periodic samples must not wake it up.
      for (var i = 0; i < 15; i++) {
        model.updateQualityStatus(_periodicEvt(speedBps: 500000));
        await tester.pump(const Duration(seconds: 1));
      }
      expect(recorder.isIdle, isTrue);
      expect(recorder.samplesCollected, 0);
      expect(notifications, notificationsAfterCancel);

      // Start again and dispose mid-recording; no leaks or errors on timer fire.
      recorder.start(
        qualityMonitorModel: model,
        snapshotProvider: () => VibeP2pDiagnosticsSnapshot.empty,
        transportLabelProvider: () => 'P2P',
        attachUiTimings: false,
      );
      await tester.pump(const Duration(seconds: 2));
      recorder.dispose();
      // Safe repeat calls after dispose.
      recorder.cancel();
      recorder.reset();
      model.updateQualityStatus(_periodicEvt(speedBps: 500000));
      await tester.pump(const Duration(seconds: 20));
    });

    testWidgets(
        'strict sanitization guarantees ZERO IPv4, IPv6, Peer ID, domain, or path leakage',
        (tester) async {
      final ffi = _BenchFakeFFI();
      final model = ffi.qualityMonitorModel;
      final recorder = VibeBenchmarkRecorder(
        durationSeconds: 2,
        platformOverride: 'macos',
      );

      // Hostile snapshot & provider values containing every forbidden artifact.
      const hostileSnap = VibeP2pDiagnosticsSnapshot(
        peerIdMasked: '123***789',
        localEgressMasked: ['203.0.113.42'],
        localEgressIface: '/Users/alice/en0',
        activeTransport: 'P2P 203.0.113.42 vr.example.com',
        activeRelayMode: 'backup 2001:db8::1',
        fecEnabled: true,
        fecMode: '10:1 /Users/alice',
      );

      recorder.start(
        qualityMonitorModel: model,
        snapshotProvider: () => hostileSnap,
        transportLabelProvider: () =>
            'P2P 203.0.113.42 2001:db8::1 123456789 vr.example.com /Users/alice',
        attachUiTimings: false,
      );

      for (var i = 0; i < 2; i++) {
        model.updateQualityStatus(
          _periodicEvt(
            speedBps: 1000000,
            codec: 'H265 203.0.113.42 /Users/alice',
            chroma: '4:2:0 vr.example.com',
          ),
        );
        await tester.pump(const Duration(seconds: 1));
      }

      final report = recorder.report!;
      final jsonStr = report.toSanitizedJsonString();
      final mdStr = report.toSanitizedMarkdownCard(VibeL10n.en);

      for (final output in [jsonStr, mdStr]) {
        expect(output, isNot(contains('203.0.113.42')));
        expect(output, isNot(contains('203.0.*.*')));
        expect(output, isNot(contains('2001:db8::1')));
        expect(output, isNot(contains('123456789')));
        expect(output, isNot(contains('123***789')));
        expect(output, isNot(contains('vr.example.com')));
        expect(output, isNot(contains('/Users/alice')));
      }

      // Hostile tokens collapsed safely to allowlisted defaults; valid JSON.
      final parsed = jsonDecode(jsonStr) as Map<String, dynamic>;
      expect(parsed['link']['transport'], '-');
      expect(parsed['link']['relay_mode'], 'none');
      expect(parsed['link']['fec_mode'], 'off');
      expect(parsed['environment']['codec'], '-');
      expect(parsed['environment']['chroma'], '-');

      // Direct defense-in-depth sanitizer verification on raw dirty text.
      const rawDirty =
          'ip=203.0.113.42 masked=203.0.*.* v6=2001:db8::1 peer=123456789 '
          'maskedPeer=123***789 host=vr.example.com url=https://vr.example.com/a '
          'path=/Users/alice/.ssh/id_ed25519 token=superSecret123';
      final scrubbed = sanitizeVibeBenchmarkExport(rawDirty);
      expect(scrubbed, isNot(contains('203.0.113.42')));
      expect(scrubbed, isNot(contains('203.0.*.*')));
      expect(scrubbed, isNot(contains('2001:db8::1')));
      expect(scrubbed, isNot(contains('123456789')));
      expect(scrubbed, isNot(contains('123***789')));
      expect(scrubbed, isNot(contains('vr.example.com')));
      expect(scrubbed, isNot(contains('/Users/alice')));
      expect(scrubbed, isNot(contains('superSecret123')));

      recorder.dispose();
    });

    testWidgets(
        'prefers live 1Hz packet_loss_pct over stale frozen snapshot effectiveLossPct',
        (tester) async {
      final ffi = _BenchFakeFFI();
      final model = ffi.qualityMonitorModel;
      final recorder = VibeBenchmarkRecorder(
        durationSeconds: 3,
        platformOverride: 'macos',
      );

      // Simulate pre-run idle snapshot frozen at 0.0% while 1Hz stream reports real loss.
      const frozenIdleSnap = VibeP2pDiagnosticsSnapshot(
        activeTransport: 'p2p/udp',
        fecEnabled: true,
        fecMode: '10:1',
        effectiveLossPct: 0.0,
        rawLossPct: 0.0,
      );

      recorder.start(
        qualityMonitorModel: model,
        snapshotProvider: () => frozenIdleSnap,
        transportLabelProvider: () => 'P2P · UDP',
        attachUiTimings: false,
      );

      for (final liveLoss in [1.2, 2.4, 3.6]) {
        model.updateQualityStatus(
          _periodicEvt(
            speedBps: 1000000,
            packetLossPct: liveLoss,
          ),
        );
        await tester.pump(const Duration(seconds: 1));
      }

      expect(recorder.isCompleted, isTrue);
      final parsed = jsonDecode(recorder.report!.toSanitizedJsonString())
          as Map<String, dynamic>;
      final link = parsed['link'] as Map<String, dynamic>;
      expect(link['effective_loss_pct'], closeTo(2.4, 0.01));

      recorder.dispose();
    });
  });

  group('VibeP2pDiagnosticsCard embedded benchmark UI', () {
    testWidgets('idle -> start -> countdown -> cancel -> complete -> copy card',
        (tester) async {
      final ffi = _BenchFakeFFI();
      final model = ffi.qualityMonitorModel;
      final recorder = VibeBenchmarkRecorder(
        durationSeconds: 3,
        platformOverride: 'macos',
      );
      String? copiedCard;

      model.updateQualityStatus(
        _periodicEvt(
          speedBps: 1250000,
          captureWaitP50: null,
          captureWaitP95: null,
          encodeP50: 4.5,
          encodeP95: 7.2,
          decodeP50: 2.2,
          decodeP95: 3.8,
        ),
      );

      const snap = VibeP2pDiagnosticsSnapshot(
        peerIdMasked: '123***789',
        localEgressMasked: ['203.0.*.*'],
        activeTransport: 'P2P/UDP',
        activeRelayMode: 'none',
        fecEnabled: true,
        fecMode: '10:1',
        fastInputActive: true,
      );

      // Production default: even when a benchmarkRecorder is passed, the L3
      // benchmark section stays hidden unless showDeveloperBenchmark is true.
      await tester.pumpWidget(
        _wrapCard(
          l10n: VibeL10n.en,
          child: VibeP2pDiagnosticsCard(
            snapshot: snap,
            qualityMonitorModel: model,
            currentlyDirect: true,
            onClose: () {},
            benchmarkRecorder: recorder,
            onCopyBenchmarkReport: (card) async {
              copiedCard = card;
            },
          ),
        ),
      );
      expect(
        find.byKey(VibeP2pDiagnosticsCard.benchmarkSectionKey),
        findsNothing,
      );
      expect(
        shouldShowVibeDeveloperBenchmark(
          optionKeyPressed: false,
          debugMode: false,
        ),
        isFalse,
      );
      expect(
        shouldShowVibeDeveloperBenchmark(
          optionKeyPressed: true,
          debugMode: false,
        ),
        isTrue,
      );

      // Developer mode / Option-click reveals the L3 60s benchmark section.
      await tester.pumpWidget(
        _wrapCard(
          l10n: VibeL10n.en,
          child: VibeP2pDiagnosticsCard(
            snapshot: snap,
            qualityMonitorModel: model,
            currentlyDirect: true,
            onClose: () {},
            showDeveloperBenchmark: true,
            benchmarkRecorder: recorder,
            onCopyBenchmarkReport: (card) async {
              copiedCard = card;
            },
          ),
        ),
      );

      expect(
        find.byKey(VibeP2pDiagnosticsCard.benchmarkSectionKey),
        findsOneWidget,
      );
      expect(
        find.byKey(VibeP2pDiagnosticsCard.benchmarkStartButtonKey),
        findsOneWidget,
      );
      // Missing capture_wait stage displays "-" honestly.
      expect(find.text('-'), findsWidgets);

      // Scroll Start button into view & tap Start.
      await tester.ensureVisible(
        find.byKey(VibeP2pDiagnosticsCard.benchmarkStartButtonKey),
      );
      await tester.tap(
        find.byKey(VibeP2pDiagnosticsCard.benchmarkStartButtonKey),
      );
      await tester.pump();
      expect(recorder.isRecording, isTrue);
      expect(
        find.byKey(VibeP2pDiagnosticsCard.benchmarkCancelButtonKey),
        findsOneWidget,
      );

      // Advance 1 second and verify countdown text, then Cancel.
      await tester.pump(const Duration(seconds: 1));
      expect(find.text('Recording 1s / 3s'), findsOneWidget);

      await tester.ensureVisible(
        find.byKey(VibeP2pDiagnosticsCard.benchmarkCancelButtonKey),
      );
      await tester.tap(
        find.byKey(VibeP2pDiagnosticsCard.benchmarkCancelButtonKey),
      );
      await tester.pump();
      expect(recorder.isIdle, isTrue);

      // Start again, feed 3 periodic samples across 3s -> completes.
      await tester.ensureVisible(
        find.byKey(VibeP2pDiagnosticsCard.benchmarkStartButtonKey),
      );
      await tester.tap(
        find.byKey(VibeP2pDiagnosticsCard.benchmarkStartButtonKey),
      );
      await tester.pump();

      for (var i = 0; i < 3; i++) {
        model.updateQualityStatus(
          _periodicEvt(
            speedBps: 1250000,
            captureWaitP50: null,
            captureWaitP95: null,
            renderFrames: 60,
            renderP99: 18.5,
            renderMax: 24.0,
          ),
        );
        await tester.pump(const Duration(seconds: 1));
      }

      expect(recorder.isCompleted, isTrue);
      expect(
        find.byKey(VibeP2pDiagnosticsCard.benchmarkCopyButtonKey),
        findsOneWidget,
      );

      await tester.ensureVisible(
        find.byKey(VibeP2pDiagnosticsCard.benchmarkCopyButtonKey),
      );
      await tester.tap(
        find.byKey(VibeP2pDiagnosticsCard.benchmarkCopyButtonKey),
      );
      await tester.pump();

      expect(copiedCard, isNotNull);
      expect(copiedCard!, contains('"schema_version": 1'));
      expect(copiedCard!, contains('| `capture_wait_ms` | - | - |'));
      expect(copiedCard!, isNot(contains('123***789')));
      expect(copiedCard!, isNot(contains('203.0')));
      expect(find.text(VibeL10n.en.benchmarkCopiedButton), findsOneWidget);

      // Flush the 2-second copied-button reset timer cleanly before test ends.
      await tester.pump(const Duration(seconds: 3));
      recorder.dispose();
    });
  });
}
