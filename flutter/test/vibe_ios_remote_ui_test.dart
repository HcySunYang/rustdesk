import 'package:flutter/material.dart';
import 'package:flutter_hbb/common/vibe_display_utils.dart';
import 'package:flutter_hbb/common/vibe_glass/vibe_glass_theme.dart';
import 'package:flutter_hbb/common/vibe_l10n/vibe_l10n.dart';
import 'package:flutter_hbb/common/vibe_p2p_diagnostics.dart';
import 'package:flutter_hbb/common/vibe_quality.dart';
import 'package:flutter_hbb/common/vibe_reconnect_state.dart';
import 'package:flutter_hbb/common/widgets/overlay.dart';
import 'package:flutter_hbb/consts.dart';
import 'package:flutter_hbb/desktop/pages/terminal_connection_manager.dart';
import 'package:flutter_hbb/mobile/pages/vibe_ios_remote_page.dart';
import 'package:flutter_hbb/mobile/widgets/vibe_ios_action_sheet.dart';
import 'package:flutter_hbb/mobile/widgets/vibe_ios_diagnostics_sheet.dart';
import 'package:flutter_hbb/mobile/widgets/vibe_ios_reconnect_capsule.dart';
import 'package:flutter_hbb/models/model.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:uuid/uuid.dart';

final _testSessionId = UuidValue('00000000-0000-4000-8000-000000000055');

class _FakeFFI implements FFI {
  _FakeFFI();

  @override
  ConnType connType = ConnType.defaultConn;

  @override
  UuidValue get sessionId => _testSessionId;

  @override
  late final FfiModel ffiModel = FfiModel(WeakReference(this));

  @override
  late final QualityMonitorModel qualityMonitorModel =
      QualityMonitorModel(WeakReference(this));

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

Display _makeDisplay({
  double x = 0,
  double y = 0,
  required int width,
  required int height,
  String name = '',
  double scale = 1.0,
}) {
  final fakeFfi = _FakeFFI();
  return fakeFfi.ffiModel.evtToDisplay({
    'x': x,
    'y': y,
    'width': width,
    'height': height,
    'name': name,
    'scale': scale,
  });
}

Widget _wrapTestApp(
  Widget child, {
  Brightness brightness = Brightness.light,
}) {
  final glass =
      brightness == Brightness.dark ? VibeGlassTheme.dark : VibeGlassTheme.light;
  return MaterialApp(
    theme: ThemeData(
      brightness: brightness,
      extensions: [glass],
    ),
    home: Scaffold(body: child),
  );
}

Future<void> _setViewport(WidgetTester tester, Size size) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(() {
    tester.view.resetPhysicalSize();
    tester.view.resetDevicePixelRatio();
  });
}

QualityMonitorModel _makeQualityMonitor({
  String? fps = '{"0":60}',
  int? speedBps = 2500000,
  int? delayMs = 18,
  int? frameDelayMs = 8,
  double? packetLossPct = 0.0,
  int totalBytes = 44040192,
  bool? direct = true,
  String streamType = 'p2p/udp',
  String? codecFormat = 'H265',
  String? chroma = '4:2:0',
  bool qosDegraded = false,
  String? qosDegradedReason,
  String? renderPipeline = 'metal_nv12_p3',
  double? decodeP50Ms = 1.42,
  double? decodeP95Ms = 2.18,
}) {
  final fakeFfi = _FakeFFI();
  if (direct != null) {
    fakeFfi.ffiModel.setConnectionType('128490317', true, direct, streamType);
  }
  final model = fakeFfi.qualityMonitorModel;
  model.setShow(true);
  model.updateQualityStatus({
    if (fps != null) 'fps': fps,
    if (speedBps != null) 'speed_bps': '$speedBps',
    if (delayMs != null) 'delay_ms': '$delayMs',
    if (frameDelayMs != null) 'frame_delay_ms': '$frameDelayMs',
    if (packetLossPct != null) 'packet_loss_pct': '$packetLossPct',
    'rx_bytes_total': '$totalBytes',
    'tx_bytes_total': '0',
    if (codecFormat != null) 'codec_format': codecFormat,
    if (chroma != null) 'chroma': chroma,
    'qos_degraded': qosDegraded,
    if (qosDegradedReason != null) 'qos_degraded_reason': qosDegradedReason,
    if (renderPipeline != null) 'render_pipeline': renderPipeline,
    if (decodeP50Ms != null) 'decode_p50_ms': '$decodeP50Ms',
    if (decodeP95Ms != null) 'decode_p95_ms': '$decodeP95Ms',
  });
  return model;
}

void main() {
  tearDown(() {
    VibeL10n.setTestLocale(null);
  });

  // -------------------------------------------------------------------------
  // 1. Mobile HiDPI Adaptive Algorithm & Preferences
  // -------------------------------------------------------------------------
  group('Mobile HiDPI adaptive matching & preferences', () {
    final standardMacModes = <Resolution>[
      Resolution(1280, 720),
      Resolution(1280, 800),
      Resolution(1440, 900),
      Resolution(1680, 1050),
      Resolution(1920, 1080),
      Resolution(2560, 1440),
      Resolution(3840, 2160),
    ];

    test('iPhone landscape picks readable widescreen HiDPI mode and avoids 4K',
        () {
      final best = pickBestFitMobileHiDpiResolution(
        viewportLogicalSize: const Size(852, 393),
        availableResolutions: standardMacModes,
      );
      expect(best, isNotNull);
      expect(best!.width, inInclusiveRange(960, 1680));
      expect(best.width, isNot(3840));
      expect((best.width, best.height), equals((1280, 720)));
    });

    test('iPhone portrait picks readable mode with narrower aspect and avoids 4K',
        () {
      final best = pickBestFitMobileHiDpiResolution(
        viewportLogicalSize: const Size(393, 852),
        availableResolutions: standardMacModes,
      );
      expect(best, isNotNull);
      expect(best!.width, inInclusiveRange(960, 1680));
      expect(best.width, isNot(3840));
      expect((best.width, best.height), equals((1280, 800)));
    });

    test('iPad landscape picks exact match when advertised, else readable band',
        () {
      final exact = pickBestFitMobileHiDpiResolution(
        viewportLogicalSize: const Size(1194, 834),
        availableResolutions: [
          ...standardMacModes,
          Resolution(1194, 834),
        ],
      );
      expect((exact?.width, exact?.height), equals((1194, 834)));

      final fit = pickBestFitMobileHiDpiResolution(
        viewportLogicalSize: const Size(1194, 834),
        availableResolutions: standardMacModes,
      );
      expect(fit, isNotNull);
      expect(fit!.width, inInclusiveRange(1024, 2048));
      expect((fit.width, fit.height), equals((1280, 800)));
    });

    test('virtual display computes even-rounded readable dimensions', () {
      final phoneVirtual = pickBestFitMobileHiDpiResolution(
        viewportLogicalSize: const Size(852, 393),
        availableResolutions: const [],
        isVirtualDisplay: true,
      );
      expect(phoneVirtual, isNotNull);
      expect(phoneVirtual!.width % 2, 0);
      expect(phoneVirtual.height % 2, 0);
      expect(phoneVirtual.width, inInclusiveRange(960, 1680));

      final ipadVirtual = pickBestFitMobileHiDpiResolution(
        viewportLogicalSize: const Size(1194, 834),
        availableResolutions: const [],
        isVirtualDisplay: true,
      );
      expect((ipadVirtual?.width, ipadVirtual?.height), equals((1194, 834)));
    });

    test('empty list and invalid sizes safely return null; fallback avoids 4K',
        () {
      expect(
        pickBestFitMobileHiDpiResolution(
          viewportLogicalSize: const Size(852, 393),
          availableResolutions: const [],
        ),
        isNull,
      );
      expect(
        pickBestFitMobileHiDpiResolution(
          viewportLogicalSize: Size.zero,
          availableResolutions: standardMacModes,
        ),
        isNull,
      );

      final fallback = pickBestFitMobileHiDpiResolution(
        viewportLogicalSize: const Size(852, 393),
        availableResolutions: [
          Resolution(1920, 1080),
          Resolution(2560, 1440),
          Resolution(3840, 2160),
        ],
      );
      expect((fallback?.width, fallback?.height), equals((1920, 1080)));
    });

    test('buildVibeIosQuickResolutionPresets deduplicates and stays in remote list',
        () {
      final presets = buildVibeIosQuickResolutionPresets(
        viewportLogicalSize: const Size(852, 393),
        availableResolutions: [
          Resolution(1280, 720),
          Resolution(1280, 720),
          Resolution(1440, 900),
          Resolution(1920, 1080),
        ],
      );
      expect(presets, isNotEmpty);
      expect((presets.first.width, presets.first.height), equals((1280, 720)));
      final uniqueKeys = presets.map((r) => '${r.width}x${r.height}').toSet();
      expect(uniqueKeys.length, presets.length);
      for (final p in presets) {
        expect(
          const {(1280, 720), (1440, 900), (1920, 1080)},
          contains((p.width, p.height)),
        );
      }
    });

    test(
        'buildVibeIosManualResolutions preserves full physical list including 2560x1440 sorted desc',
        () {
      final hpE27qModes = <Resolution>[
        Resolution(1280, 720),
        Resolution(1280, 1024),
        Resolution(1440, 900),
        Resolution(1600, 900),
        Resolution(1680, 1050),
        Resolution(1920, 1080),
        Resolution(2048, 1152),
        Resolution(2560, 1440),
        Resolution(2560, 1440),
      ];
      final manual = buildVibeIosManualResolutions(
        availableResolutions: hpE27qModes,
        currentResolution: Resolution(2560, 1440),
        originalResolution: Resolution(2560, 1440),
      );
      expect(manual.length, 8);
      expect((manual.first.width, manual.first.height), equals((2560, 1440)));
      expect(
        manual.map((r) => (r.width, r.height)).toList(),
        equals(const [
          (2560, 1440),
          (2048, 1152),
          (1920, 1080),
          (1680, 1050),
          (1600, 900),
          (1440, 900),
          (1280, 1024),
          (1280, 720),
        ]),
      );

      // Virtual displays include virtualBestFit + 2560x1440 even when host list is empty.
      final virtualManual = buildVibeIosManualResolutions(
        availableResolutions: const [],
        isVirtualDisplay: true,
        virtualBestFit: Resolution(1280, 800),
      );
      expect(
        virtualManual.map((r) => (r.width, r.height)),
        containsAll(const [(2560, 1440), (1920, 1080), (1280, 800)]),
      );
    });

    test(
        'resolveDisplayOriginalResolution prefers host originalWidth/Height and omits virtual displays',
        () {
      final hostChanged = _makeDisplay(width: 1280, height: 1024, scale: 1.0)
        ..originalWidth = 2560
        ..originalHeight = 1440;
      final resolved = resolveDisplayOriginalResolution(
        activeDisplay: hostChanged,
        isVirtualDisplay: false,
        fallbackOriginal: Resolution(1280, 1024),
      );
      expect((resolved?.width, resolved?.height), equals((2560, 1440)));

      // Falls back to local snapshot when host did not report original resolution.
      final noHostOrig = _makeDisplay(width: 1680, height: 1050, scale: 1.0);
      final fallback = resolveDisplayOriginalResolution(
        activeDisplay: noHostOrig,
        isVirtualDisplay: false,
        fallbackOriginal: Resolution(2560, 1440),
      );
      expect((fallback?.width, fallback?.height), equals((2560, 1440)));

      // Virtual display never exposes a physical restore resolution.
      expect(
        resolveDisplayOriginalResolution(
          activeDisplay: hostChanged,
          isVirtualDisplay: true,
          fallbackOriginal: Resolution(2560, 1440),
        ),
        isNull,
      );
    });

    test('VibeIosAutoHiDpiMatcher is single-shot and re-arms on new epoch', () {
      final matcher = VibeIosAutoHiDpiMatcher();
      final displays = [
        _makeDisplay(width: 3840, height: 2160, scale: 2.0),
      ];

      matcher.syncPeerInfoEpoch(1);
      final first = matcher.takeResolutionToApply(
        enabled: true,
        isIOSHost: true,
        canChangeResolution: true,
        currentDisplay: 0,
        displays: displays,
        resolutions: standardMacModes,
        viewportLogicalSize: const Size(852, 393),
      );
      expect((first?.width, first?.height), equals((1280, 720)));
      expect(matcher.attempted, isTrue);

      // Second call on same epoch returns null.
      final second = matcher.takeResolutionToApply(
        enabled: true,
        isIOSHost: true,
        canChangeResolution: true,
        currentDisplay: 0,
        displays: displays,
        resolutions: standardMacModes,
        viewportLogicalSize: const Size(852, 393),
      );
      expect(second, isNull);

      // New epoch re-arms cleanly.
      matcher.syncPeerInfoEpoch(2);
      expect(matcher.attempted, isFalse);
      final third = matcher.takeResolutionToApply(
        enabled: true,
        isIOSHost: true,
        canChangeResolution: true,
        currentDisplay: 0,
        displays: displays,
        resolutions: standardMacModes,
        viewportLogicalSize: const Size(852, 393),
      );
      expect((third?.width, third?.height), equals((1280, 720)));
    });

    test('iOS preferences round-trip with defaults', () async {
      final storage = <String, String>{};
      expect(
        VibeIosAutoHiDpiPreference.load(reader: (k) => storage[k] ?? ''),
        isFalse,
      );
      await VibeIosAutoHiDpiPreference.save(
        true,
        writer: (k, v) async => storage[k] = v,
      );
      expect(storage[kOptionVibeIosAutoHiDpi], 'N');
      expect(
        VibeIosAutoHiDpiPreference.load(reader: (k) => storage[k] ?? ''),
        isFalse,
      );

      expect(
        VibeIosTouchModePreference.load(reader: (k) => storage[k] ?? ''),
        VibeIosTouchMode.trackpad,
      );
      await VibeIosTouchModePreference.save(
        VibeIosTouchMode.direct,
        writer: (k, v) async => storage[k] = v,
      );
      expect(
        VibeIosTouchModePreference.load(reader: (k) => storage[k] ?? ''),
        VibeIosTouchMode.direct,
      );
    });
  });

  // -------------------------------------------------------------------------
  // 2. Link & Punch Diagnostics Sheet
  // -------------------------------------------------------------------------
  group('VibeIosDiagnosticsSheet', () {
    testWidgets(
      'displays clean production connection metrics, QoS alert, relay switch, retry & full sanitized support report',
      (tester) async {
        VibeL10n.setTestLocale(VibeLocale.en);
        await _setViewport(tester, const Size(1194, 834));

        final quality = _makeQualityMonitor(
          qosDegraded: true,
          qosDegradedReason: 'high_loss',
          renderPipeline: 'metal_nv12_p3',
          decodeP50Ms: 1.35,
          decodeP95Ms: 2.10,
        );
        final snapshot = VibeP2pDiagnosticsSnapshot(
          peerIdMasked: '128***317',
          localNat: 'eim',
          localIpv6Ready: true,
          localUpnpReady: false,
          localEgressMasked: const ['203.0.*.*'],
          localEgressIface: 'en0',
          remoteNat: 'edm_seq',
          remoteStride: 2,
          remoteIpv6Ready: true,
          stage: 'steady',
          activeTransport: 'p2p/udp',
          backupRelayConfigured: true,
          backupRelayProbeStatus: 'ok',
          backupRelayRttMs: 32,
          backupRelayScore: 32.0,
          qosDegraded: true,
          qosDegradedReason: 'high_loss',
          qosPathScore: 88.0,
          fecEnabled: true,
          fecMode: 'light',
          fecRecoveredPackets: 12,
          fastInputActive: true,
          tailscaleDetected: true,
          tailscalePeerPath: 'direct',
          tailscaleZeroServer: true,
          tailscalePolicy: 'auto',
          attempts: const [
            VibePunchAttempt(
              stage: 'stage1',
              layer: 'L0_LAN',
              status: 'failed',
              durationMs: 12,
              reasonCode: 'no_lan_match',
              tsMs: 1000,
            ),
            VibePunchAttempt(
              stage: 'stage2',
              layer: 'L3_UDP',
              status: 'succeeded',
              durationMs: 48,
              reasonCode: 'ok',
              tsMs: 1060,
            ),
          ],
        );

        bool manualRetried = false;
        bool? forceRelaySet;
        String? copiedReport;

        await tester.pumpWidget(
          _wrapTestApp(
            VibeIosDiagnosticsSheet(
              snapshot: snapshot,
              qualityMonitorModel: quality,
              currentlyDirect: true,
              isNativeMetalActive: true,
              isGpuTextureActive: true,
              onClose: () {},
              onManualRetry: () async => manualRetried = true,
              onToggleTempForceRelay: (v) async => forceRelaySet = v,
              onCopyReport: (r) async => copiedReport = r,
            ),
            brightness: Brightness.dark,
          ),
        );

        expect(find.byKey(VibeIosDiagnosticsSheet.sheetKey), findsOneWidget);
        expect(
          find.byKey(VibeIosDiagnosticsSheet.qosAlertStripKey),
          findsOneWidget,
        );
        expect(
          find.byKey(VibeIosDiagnosticsSheet.telemetryGridKey),
          findsOneWidget,
        );
        expect(find.text('Connection Status'), findsOneWidget);
        expect(find.text('Direct'), findsWidgets);

        // Internal engineering telemetry must NOT be rendered on screen.
        expect(find.text('Metal · NV12 · Display P3'), findsNothing);
        expect(find.text('L0_LAN'), findsNothing);
        expect(find.text('L3_UDP'), findsNothing);

        await tester.ensureVisible(
          find.byKey(VibeIosDiagnosticsSheet.retryButtonKey),
        );
        await tester.tap(find.byKey(VibeIosDiagnosticsSheet.retryButtonKey));
        expect(manualRetried, isTrue);

        await tester.ensureVisible(
          find.byKey(VibeIosDiagnosticsSheet.tempForceRelaySwitchKey),
        );
        await tester.tap(
          find.byKey(VibeIosDiagnosticsSheet.tempForceRelaySwitchKey),
        );
        expect(forceRelaySet, isTrue);

        await tester.ensureVisible(
          find.byKey(VibeIosDiagnosticsSheet.copyReportButtonKey),
        );
        await tester.tap(
          find.byKey(VibeIosDiagnosticsSheet.copyReportButtonKey),
        );
        await tester.pump();
        expect(copiedReport, isNotNull);
        // Full sanitized technical report is still preserved in copied text for support.
        expect(copiedReport, contains('Metal · NV12 · Display P3'));
        // Verify zero unmasked IPv4 addresses appear in the copied report.
        expect(
          RegExp(r'\b\d{1,3}\.\d{1,3}\.\d{1,3}\.\d{1,3}\b')
              .hasMatch(copiedReport!),
          isFalse,
        );

        // Flush the 2s copied reset timer cleanly.
        await tester.pump(const Duration(seconds: 3));
        expect(tester.takeException(), isNull);
      },
    );

    test(
      'IOS-15 P1-1: resolveIsDirectRoute classifies TS/DERP & PeerRelay as relay even when currentlyDirect is true',
      () {
        expect(
          resolveIsDirectRoute(
            transportLabel: 'Tailscale · DERP',
            currentlyDirect: true,
          ),
          isFalse,
        );
        expect(
          resolveIsDirectRoute(
            transportLabel: 'Tailscale · PeerRelay',
            currentlyDirect: true,
          ),
          isFalse,
        );
        expect(
          resolveIsDirectRoute(
            transportLabel: 'P2P · Tailscale',
            currentlyDirect: true,
          ),
          isTrue,
        );
        expect(
          resolveIsDirectRoute(
            transportLabel: 'P2P · LAN',
            currentlyDirect: false,
          ),
          isTrue,
        );
        expect(
          resolveIsDirectRoute(
            transportLabel: '-',
            currentlyDirect: true,
          ),
          isTrue,
        );
        expect(
          resolveIsDirectRoute(
            transportLabel: '-',
            currentlyDirect: false,
          ),
          isFalse,
        );
        expect(
          resolveIsDirectRoute(
            transportLabel: '-',
            currentlyDirect: null,
          ),
          isNull,
        );
      },
    );

    testWidgets(
      'IOS-15 P1-1: TS/DERP with currentlyDirect=true renders amber Relay badge (never green Direct)',
      (tester) async {
        VibeL10n.setTestLocale(VibeLocale.en);
        await _setViewport(tester, const Size(393, 852));

        final quality = _makeQualityMonitor(
          direct: true,
          streamType: 'TS/DERP',
          qosDegraded: true,
          qosDegradedReason: 'high_loss',
        );

        await tester.pumpWidget(
          _wrapTestApp(
            VibeIosDiagnosticsSheet(
              snapshot: const VibeP2pDiagnosticsSnapshot(
                peerIdMasked: '128***317',
                activeTransport: 'ts/derp',
                qosDegraded: true,
                qosDegradedReason: 'high_loss',
              ),
              qualityMonitorModel: quality,
              currentlyDirect: true,
              onClose: () {},
            ),
            brightness: Brightness.dark,
          ),
        );

        final badgeFinder = find.byKey(
          VibeIosDiagnosticsSheet.transportBadgeKey,
        );
        expect(badgeFinder, findsOneWidget);
        final badgeText = tester.widget<Text>(
          find.descendant(of: badgeFinder, matching: find.byType(Text)),
        );
        expect(badgeText.data, 'Relay');
        expect(badgeText.style?.color, VibeGlassTheme.dark.amber);
        expect(find.text('Direct'), findsNothing);
        // Relayed sessions must not show the direct-UDP QoS degraded alert.
        expect(
          find.byKey(VibeIosDiagnosticsSheet.qosAlertStripKey),
          findsNothing,
        );
      },
    );

    testWidgets(
      'IOS-15 P1-1: P2P activeTransport with stale currentlyDirect=false renders consistent mint Direct badge',
      (tester) async {
        VibeL10n.setTestLocale(VibeLocale.en);
        await _setViewport(tester, const Size(393, 852));

        final quality = _makeQualityMonitor(
          direct: true,
          streamType: 'p2p/udp',
        );

        await tester.pumpWidget(
          _wrapTestApp(
            VibeIosDiagnosticsSheet(
              snapshot: const VibeP2pDiagnosticsSnapshot(
                peerIdMasked: '128***317',
                activeTransport: 'p2p/udp',
              ),
              qualityMonitorModel: quality,
              currentlyDirect: false,
              onClose: () {},
            ),
            brightness: Brightness.dark,
          ),
        );

        final badgeFinder = find.byKey(
          VibeIosDiagnosticsSheet.transportBadgeKey,
        );
        expect(badgeFinder, findsOneWidget);
        final badgeText = tester.widget<Text>(
          find.descendant(of: badgeFinder, matching: find.byType(Text)),
        );
        expect(badgeText.data, 'Direct');
        expect(badgeText.style?.color, VibeGlassTheme.dark.mint);
      },
    );
  });

  // -------------------------------------------------------------------------
  // 5. Non-Blocking Reconnect Capsule
  // -------------------------------------------------------------------------
  group('VibeIosReconnectCapsule', () {
    testWidgets(
      'renders countdown, network/wake/relay-queued states & callbacks with zero overflow',
      (tester) async {
        await _setViewport(tester, const Size(393, 852));

        bool retried = false;
        bool switchedRelay = false;
        bool closed = false;

        // Countdown state (ZH)
        VibeL10n.setTestLocale(VibeLocale.zhCn);
        await tester.pumpWidget(
          _wrapTestApp(
            VibeIosReconnectCapsule(
              state: const VibeReconnectState(
                active: true,
                isConnecting: false,
                countdownSeconds: 3,
                reasonText: 'Connection reset by peer',
              ),
              onRetryNow: () => retried = true,
              onSwitchRelay: () => switchedRelay = true,
              onClose: () => closed = true,
            ),
          ),
        );
        expect(find.text(VibeL10n.zhCn.reconnectCountdown(3)), findsOneWidget);
        await tester.tap(find.byKey(VibeIosReconnectCapsule.retryButtonKey));
        expect(retried, isTrue);
        await tester.tap(find.byKey(VibeIosReconnectCapsule.relayButtonKey));
        expect(switchedRelay, isTrue);
        await tester.tap(find.byKey(VibeIosReconnectCapsule.closeButtonKey));
        expect(closed, isTrue);
        expect(tester.takeException(), isNull);

        // Network recovering state (EN)
        VibeL10n.setTestLocale(VibeLocale.en);
        await tester.pumpWidget(
          _wrapTestApp(
            VibeIosReconnectCapsule(
              state: const VibeReconnectState(
                active: true,
                isConnecting: true,
                triggerReason: 'network',
              ),
              onRetryNow: () {},
              onSwitchRelay: () {},
              onClose: () {},
            ),
            brightness: Brightness.dark,
          ),
        );
        expect(find.text(VibeL10n.en.reconnectNetworkRecovering), findsOneWidget);
        expect(find.byKey(VibeIosReconnectCapsule.retryButtonKey), findsNothing);
        expect(tester.takeException(), isNull);

        // Wake recovering state (ZH)
        VibeL10n.setTestLocale(VibeLocale.zhCn);
        await tester.pumpWidget(
          _wrapTestApp(
            VibeIosReconnectCapsule(
              state: const VibeReconnectState(
                active: true,
                isConnecting: true,
                triggerReason: 'wake',
              ),
              onRetryNow: () {},
              onSwitchRelay: () {},
              onClose: () {},
            ),
          ),
        );
        expect(find.text(VibeL10n.zhCn.reconnectWakeRecovering), findsOneWidget);
        expect(tester.takeException(), isNull);

        // Relay switch queued state (EN)
        VibeL10n.setTestLocale(VibeLocale.en);
        await tester.pumpWidget(
          _wrapTestApp(
            VibeIosReconnectCapsule(
              state: const VibeReconnectState(
                active: true,
                isConnecting: true,
                pendingRelaySwitch: true,
              ),
              onRetryNow: () {},
              onSwitchRelay: () {},
              onClose: () {},
            ),
          ),
        );
        expect(find.text(VibeL10n.en.reconnectRelayQueued), findsOneWidget);
        expect(find.byKey(VibeIosReconnectCapsule.relayButtonKey), findsNothing);
        expect(tester.takeException(), isNull);
      },
    );
  });

  // -------------------------------------------------------------------------
  // 6. Upstream Clipboard Preflight & Disabled UI Gate (P2-2)
  // -------------------------------------------------------------------------
  group('iOS upstream clipboard preflight', () {
    test('rejects disabled sync, view-only, denied permissions, and oversized payloads', () {
      expect(
        canSendVibeIosUpstreamClipboard(
          clipboardSyncEnabled: false,
          viewOnly: false,
          clipboardPermissionAllowed: true,
          keyboardPermissionAllowed: true,
        ),
        isFalse,
      );
      expect(
        canSendVibeIosUpstreamClipboard(
          clipboardSyncEnabled: true,
          viewOnly: true,
          clipboardPermissionAllowed: true,
          keyboardPermissionAllowed: true,
        ),
        isFalse,
      );
      expect(
        canSendVibeIosUpstreamClipboard(
          clipboardSyncEnabled: true,
          viewOnly: false,
          clipboardPermissionAllowed: false,
          keyboardPermissionAllowed: true,
        ),
        isFalse,
      );
      expect(
        canSendVibeIosUpstreamClipboard(
          clipboardSyncEnabled: true,
          viewOnly: false,
          clipboardPermissionAllowed: true,
          keyboardPermissionAllowed: false,
        ),
        isFalse,
      );
      expect(
        validateVibeIosClipboardPayload(
          clipboardSyncEnabled: false,
          viewOnly: false,
          clipboardPermissionAllowed: true,
          keyboardPermissionAllowed: true,
          payload: const {'format': 'text', 'text': 'hello'},
        ),
        VibeIosClipboardPreflightStatus.disabledOrDenied,
      );
      expect(
        validateVibeIosClipboardPayload(
          clipboardSyncEnabled: true,
          viewOnly: false,
          clipboardPermissionAllowed: true,
          keyboardPermissionAllowed: true,
          payload: null,
        ),
        VibeIosClipboardPreflightStatus.empty,
      );
      expect(
        validateVibeIosClipboardPayload(
          clipboardSyncEnabled: true,
          viewOnly: false,
          clipboardPermissionAllowed: true,
          keyboardPermissionAllowed: true,
          payload: {'format': 'text', 'text': 'a' * (kVibeIosClipboardMaxTextBytes + 1)},
        ),
        VibeIosClipboardPreflightStatus.tooLarge,
      );
      // 16 MiB + 4 chars base64 exceeds both base64 and 12 MiB decoded PNG limits.
      expect(
        validateVibeIosClipboardPayload(
          clipboardSyncEnabled: true,
          viewOnly: false,
          clipboardPermissionAllowed: true,
          keyboardPermissionAllowed: true,
          payload: {
            'format': 'png',
            'base64': 'A' * (kVibeIosClipboardMaxPngBase64Bytes + 4),
          },
        ),
        VibeIosClipboardPreflightStatus.tooLarge,
      );
      expect(
        validateVibeIosClipboardPayload(
          clipboardSyncEnabled: true,
          viewOnly: false,
          clipboardPermissionAllowed: true,
          keyboardPermissionAllowed: true,
          payload: const {'format': 'error', 'reason': 'too_large'},
        ),
        VibeIosClipboardPreflightStatus.tooLarge,
      );
      expect(
        validateVibeIosClipboardPayload(
          clipboardSyncEnabled: true,
          viewOnly: false,
          clipboardPermissionAllowed: true,
          keyboardPermissionAllowed: true,
          payload: const {'format': 'text', 'text': 'hello vibe'},
        ),
        VibeIosClipboardPreflightStatus.ok,
      );
      expect(
        validateVibeIosClipboardPayload(
          clipboardSyncEnabled: true,
          viewOnly: false,
          clipboardPermissionAllowed: true,
          keyboardPermissionAllowed: true,
          payload: const {'format': 'png', 'base64': 'iVBORw0KGgo='},
        ),
        VibeIosClipboardPreflightStatus.ok,
      );
    });

    testWidgets(
      'disables Paste to Remote button in VibeIosActionSheet Peripherals when pasteToRemoteEnabled is false',
      (tester) async {
        await _setViewport(tester, const Size(1194, 834));
        VibeL10n.setTestLocale(VibeLocale.zhCn);
        final qm = _FakeFFI().qualityMonitorModel;
        bool pasted = false;

        await tester.pumpWidget(
          _wrapTestApp(
            VibeIosActionSheet(
              onClose: () {},
              qualityMonitorModel: qm,
              onExitRemote: () {},
              orientationLock: VibeIosOrientationLock.auto,
              onCycleOrientationLock: () {},
              remoteMuted: false,
              onToggleRemoteMuted: (_) {},
              viewOnly: false,
              onToggleViewOnly: () {},
              pipSupported: true,
              pipActive: false,
              onTapPip: () {},
              shortcutStripPinned: false,
              onToggleShortcutStripPinned: () {},
              touchMode: VibeIosTouchMode.trackpad,
              onSelectTouchMode: (_) {},
              showMouseButtons: false,
              onToggleShowMouseButtons: (_) {},
              pointerSensitivity: 1.0,
              onPointerSensitivityChanged: (_) {},
              qualityPreset: VibeQualityPreset.balanced,
              onSelectQualityPreset: (_) {},
              maxBitrateMbps: 12,
              onBitrateChanged: (_) {},
              targetFps: VibeTargetFps.fps60,
              onSelectTargetFps: (_) {},
              isRetinaSupported: false,
              retinaCaptureMode: VibeRetinaCaptureMode.auto,
              onSelectRetinaCaptureMode: (_) {},
              clipboardSyncEnabled: false,
              onToggleClipboardSync: (_) {},
              onPasteToRemote: () => pasted = true,
              pasteToRemoteEnabled: false,
              naturalScroll: true,
              onToggleNaturalScroll: (_) {},
              privacyModeActive: false,
              privacyModeAvailable: true,
              onTogglePrivacyMode: (_) {},
              lockAfterDisconnect: false,
              onToggleLockAfterDisconnect: (_) {},
              onLockScreenNow: () {},
              onOpenPortForward: () {},
              onOpenFileTransfer: () {},
              onOpenTerminal: () {},
              onOpenShortcutManager: () {},
              onOpenLongPromptDrawer: () {},
              onOpenDiagnostics: () {},
              pipAutoStart: false,
              showSignalBadge: true,
              onToggleShowSignalBadge: (_) {},
              shortcutStripInKb: true,
              onToggleShortcutStripInKb: (_) {},
              initialSubpage: VibeIosActionSubpage.peripherals,
            ),
          ),
        );

        final btn = find.byKey(VibeIosActionSheet.pasteToRemoteButtonKey);
        await tester.ensureVisible(btn);
        await tester.tap(btn);
        expect(pasted, isFalse);
      },
    );
  });

  // -------------------------------------------------------------------------
  // 7. BlockableOverlay Reactive Subtree & SafeArea Canvas Geometry (P0-1 & P1-1)
  // -------------------------------------------------------------------------
  group('BlockableOverlay live updates & SafeArea canvas geometry', () {
    testWidgets(
      'P0-1: BlockableOverlay inner ValueListenableBuilder + Obx updates Metal hole and drawers',
      (tester) async {
        await _setViewport(tester, const Size(852, 393));
        final overlayState = BlockableOverlayState();
        final uiRevision = ValueNotifier<int>(0);
        final useNativeMetal = false.obs;
        final viewportKey = GlobalKey();
        var drawerOpen = false;
        addTearDown(uiRevision.dispose);

        await tester.pumpWidget(
          _wrapTestApp(
            BlockableOverlay(
              state: overlayState,
              underlying: ValueListenableBuilder<int>(
                valueListenable: uiRevision,
                builder: (context, _, __) => Obx(() {
                  final metal = useNativeMetal.value;
                  return Stack(
                    fit: StackFit.expand,
                    children: [
                      VibeIosCanvasSafeAreaFrame(
                        viewportKey: viewportKey,
                        useNativeMetal: metal,
                        child: const SizedBox.expand(),
                      ),
                      if (!drawerOpen)
                        Align(
                          alignment: Alignment.centerRight,
                          child: TextButton(
                            key: const Key('test_blockable_open_drawer'),
                            onPressed: () {
                              drawerOpen = true;
                              uiRevision.value++;
                            },
                            child: const Text('open'),
                          ),
                        ),
                      if (drawerOpen)
                        const Center(
                          child: Text(
                            'drawer-open',
                            key: Key('test_blockable_drawer'),
                          ),
                        ),
                    ],
                  );
                }),
              ),
            ),
          ),
        );

        // Build #1: software canvas opaque & drawer closed.
        Container viewportContainer() =>
            tester.widget<Container>(find.byKey(viewportKey));
        expect(viewportContainer().color, kColorCanvas);
        expect(find.byKey(const Key('test_blockable_drawer')), findsNothing);

        // Flip RxBool -> native Metal transparent hole MUST update inside OverlayEntry.
        useNativeMetal.value = true;
        await tester.pump();
        expect(viewportContainer().color, Colors.transparent);

        // Tap trigger -> uiRevision bump MUST open drawer inside OverlayEntry.
        await tester.tap(find.byKey(const Key('test_blockable_open_drawer')));
        await tester.pump();
        expect(find.byKey(const Key('test_blockable_drawer')), findsOneWidget);
      },
    );

    testWidgets(
      'P1-1: VibeIosCanvasSafeAreaFrame aligns viewport 1:1 with CanvasModel.getSize() in landscape & portrait',
      (tester) async {
        // iPhone 15 Pro landscape: 852x393, left/right 59pt Dynamic Island insets, bottom 21pt.
        final landscapeViewportKey = GlobalKey();
        await _setViewport(tester, const Size(852, 393));
        await tester.pumpWidget(
          MediaQuery(
            data: const MediaQueryData(
              size: Size(852, 393),
              padding: EdgeInsets.only(left: 59, right: 59, bottom: 21),
            ),
            child: MaterialApp(
              theme: ThemeData.dark(useMaterial3: true).copyWith(
                extensions: const [VibeGlassTheme.dark],
              ),
              home: Scaffold(
                backgroundColor: Colors.transparent,
                body: VibeIosCanvasSafeAreaFrame(
                  viewportKey: landscapeViewportKey,
                  useNativeMetal: true,
                  child: const SizedBox.expand(),
                ),
              ),
            ),
          ),
        );

        final landBox = landscapeViewportKey.currentContext!.findRenderObject()
            as RenderBox;
        expect(landBox.localToGlobal(Offset.zero), const Offset(59, 0));
        expect(landBox.size, const Size(734, 393));
        expect(
          tester.widget<Container>(find.byKey(landscapeViewportKey)).color,
          Colors.transparent,
        );
        // Left & right opaque kColorCanvas bezels prevent white bleed outside SafeArea.
        expect(
          find.byWidgetPredicate(
            (w) => w is ColoredBox && w.color == kColorCanvas,
          ),
          findsNWidgets(2),
        );

        // iPhone 15 Pro portrait: 393x852, top 59pt notch/Dynamic Island inset, bottom 34pt.
        final portraitViewportKey = GlobalKey();
        await _setViewport(tester, const Size(393, 852));
        await tester.pumpWidget(
          MediaQuery(
            data: const MediaQueryData(
              size: Size(393, 852),
              padding: EdgeInsets.only(top: 59, bottom: 34),
            ),
            child: MaterialApp(
              theme: ThemeData.dark(useMaterial3: true).copyWith(
                extensions: const [VibeGlassTheme.dark],
              ),
              home: Scaffold(
                backgroundColor: Colors.transparent,
                body: VibeIosCanvasSafeAreaFrame(
                  viewportKey: portraitViewportKey,
                  useNativeMetal: true,
                  child: const SizedBox.expand(),
                ),
              ),
            ),
          ),
        );

        final portBox = portraitViewportKey.currentContext!.findRenderObject()
            as RenderBox;
        expect(portBox.localToGlobal(Offset.zero), const Offset(0, 59));
        expect(portBox.size, const Size(393, 793));
        expect(
          find.byWidgetPredicate(
            (w) => w is ColoredBox && w.color == kColorCanvas,
          ),
          findsOneWidget,
        );
      },
    );

    testWidgets(
      'P1-1: nested terminal sub-route onClose pops only terminal and keeps remote page alive (idempotent)',
      (tester) async {
        await _setViewport(tester, const Size(852, 393));
        var remoteReturnedFromTerminal = false;
        VoidCallback? capturedClose;

        await tester.pumpWidget(
          MaterialApp(
            routes: {
              '/': (ctx) => Scaffold(
                    body: Center(
                      child: TextButton(
                        key: const Key('open_remote_btn'),
                        onPressed: () {
                          Navigator.of(ctx).push(
                            MaterialPageRoute<void>(
                              builder: (remoteCtx) => Scaffold(
                                body: Center(
                                  child: TextButton(
                                    key: const Key('open_terminal_btn'),
                                    onPressed: () async {
                                      await pushVibeIosNestedSubRoute<void>(
                                        Navigator.of(remoteCtx),
                                        (onClose) {
                                          capturedClose = onClose;
                                          return Scaffold(
                                            body: Center(
                                              child: TextButton(
                                                key: const Key(
                                                  'close_terminal_btn',
                                                ),
                                                onPressed: onClose,
                                                child: const Text('terminal'),
                                              ),
                                            ),
                                          );
                                        },
                                      );
                                      remoteReturnedFromTerminal = true;
                                    },
                                    child: const Text('remote-page'),
                                  ),
                                ),
                              ),
                            ),
                          );
                        },
                        child: const Text('home-page'),
                      ),
                    ),
                  ),
            },
          ),
        );

        // Navigate Home ("/") -> RemotePage -> TerminalPage.
        await tester.tap(find.byKey(const Key('open_remote_btn')));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('open_terminal_btn')), findsOneWidget);

        await tester.tap(find.byKey(const Key('open_terminal_btn')));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('close_terminal_btn')), findsOneWidget);
        expect(remoteReturnedFromTerminal, isFalse);

        // Close nested terminal (and trigger a duplicate close callback to verify idempotency).
        await tester.tap(find.byKey(const Key('close_terminal_btn')));
        capturedClose?.call();
        await tester.pumpAndSettle();

        // Underlying remote page MUST remain mounted and resume cleanly (never popped to "/").
        expect(remoteReturnedFromTerminal, isTrue);
        expect(find.byKey(const Key('open_terminal_btn')), findsOneWidget);
        expect(find.byKey(const Key('open_remote_btn')), findsNothing);
      },
    );

    test(
      'P1-1: TerminalConnectionManager allocates distinct UUID SessionIDs that never collide with mobile _constSessionId',
      () {
        final mobileConstSessionId =
            UuidValue('00000000-0000-0000-0000-000000000000');
        final idA = TerminalConnectionManager.allocateTerminalSessionId();
        final idB = TerminalConnectionManager.allocateTerminalSessionId();
        expect(idA, isNot(equals(mobileConstSessionId)));
        expect(idB, isNot(equals(mobileConstSessionId)));
        expect(idA, isNot(equals(idB)));
        expect(idA.uuid.length, 36);
      },
    );
  });

  group('iOS short-background wake reconnect gate', () {
    test(
      'preserves healthy connection on brief app switch and PiP restore, while reconnecting on real network change, active reconnect, or long background sleep',
      () {
        // Brief switch to WeChat/Safari/OpenCode (e.g. 4s) -> do NOT tear down live session.
        expect(
          shouldTriggerVibeIosWakeOrNetworkReconnect(
            reason: 'wake',
            satisfied: true,
            reconnectAlreadyActive: false,
            isPipActive: false,
            backgroundDurationMs: 4000,
          ),
          isFalse,
        );

        // PiP kept app alive for 5 minutes -> do NOT tear down live PiP session on restore.
        expect(
          shouldTriggerVibeIosWakeOrNetworkReconnect(
            reason: 'wake',
            satisfied: true,
            reconnectAlreadyActive: false,
            isPipActive: true,
            backgroundDurationMs: 300000,
          ),
          isFalse,
        );

        // Long non-PiP background (>= 25s, e.g. locked phone) -> proactive silent wake reconnect.
        expect(
          shouldTriggerVibeIosWakeOrNetworkReconnect(
            reason: 'wake',
            satisfied: true,
            reconnectAlreadyActive: false,
            isPipActive: false,
            backgroundDurationMs: kVibeIosWakeReconnectMinBackgroundMs,
          ),
          isTrue,
        );

        // Already reconnecting -> wake immediately regardless of short duration.
        expect(
          shouldTriggerVibeIosWakeOrNetworkReconnect(
            reason: 'wake',
            satisfied: true,
            reconnectAlreadyActive: true,
            isPipActive: false,
            backgroundDurationMs: 500,
          ),
          isTrue,
        );

        // Genuine primary network interface change (Wi-Fi <-> 5G) -> reconnect when satisfied.
        expect(
          shouldTriggerVibeIosWakeOrNetworkReconnect(
            reason: 'network',
            satisfied: true,
            reconnectAlreadyActive: false,
            isPipActive: true,
            backgroundDurationMs: 0,
          ),
          isTrue,
        );
        expect(
          shouldTriggerVibeIosWakeOrNetworkReconnect(
            reason: 'network',
            satisfied: false,
            reconnectAlreadyActive: false,
            isPipActive: false,
            backgroundDurationMs: 0,
          ),
          isFalse,
        );
      },
    );
  });
}
