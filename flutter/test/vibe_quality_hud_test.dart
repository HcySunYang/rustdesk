import 'package:flutter/material.dart';
import 'package:flutter_hbb/common.dart';
import 'package:flutter_hbb/common/vibe_glass/vibe_glass_theme.dart';
import 'package:flutter_hbb/common/vibe_l10n/vibe_l10n.dart';
import 'package:flutter_hbb/common/vibe_quality.dart';
import 'package:flutter_hbb/consts.dart';
import 'package:flutter_hbb/desktop/widgets/vibe_network_hud.dart';
import 'package:flutter_hbb/desktop/widgets/vibe_quality_panel.dart';
import 'package:flutter_hbb/models/model.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:uuid/uuid.dart';

final _testSessionId = UuidValue('00000000-0000-4000-8000-000000000009');

class _TestFfiModel extends FfiModel {
  _TestFfiModel(super.parent);

  void emitPeerInfoChanged({
    required String platform,
    required Map<String, dynamic> platformAdditions,
  }) {
    pi.platform = platform;
    pi.platformAdditions = Map<String, dynamic>.from(platformAdditions);
    notifyListeners();
  }
}

class _FakeFFI implements FFI {
  @override
  UuidValue get sessionId => _testSessionId;

  @override
  late final _TestFfiModel ffiModel = _TestFfiModel(WeakReference(this));

  @override
  late final QualityMonitorModel qualityMonitorModel =
      QualityMonitorModel(WeakReference(this));

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _MockVibeQualityBridge implements VibeQualitySessionBridge {
  final Map<String, String> peerOptions = {};
  final List<String> callLog = [];
  String? imageQuality;
  int? customFps;
  int changePreferCodecCalls = 0;
  bool showQualityMonitor = false;

  @override
  Future<String> getPeerOption(String name) async => peerOptions[name] ?? '';

  @override
  Future<void> setPeerOption(String name, String value) async {
    peerOptions[name] = value;
    callLog.add('peerOption:$name=$value');
  }

  @override
  Future<String?> getImageQuality() async => imageQuality;

  @override
  Future<void> setImageQuality(String value) async {
    imageQuality = value;
    callLog.add('imageQuality:$value');
  }

  @override
  Future<void> setCustomFps(int fps) async {
    customFps = fps;
    callLog.add('customFps:$fps');
  }

  @override
  Future<void> changePreferCodec() async {
    changePreferCodecCalls++;
    callLog.add('changePreferCodec');
  }

  @override
  Future<void> toggleShowQualityMonitor() async {
    showQualityMonitor = !showQualityMonitor;
    callLog.add('toggleHud:$showQualityMonitor');
  }

  @override
  bool getShowQualityMonitorSync() => showQualityMonitor;
}

void main() {
  group('VibeQualityPreset mapping, resolution & bridge helpers', () {
    test('matches locked Core preset table', () {
      expect(VibeQualityPreset.codeClarity.key, 'code_clarity');
      expect(VibeQualityPreset.codeClarity.imageQuality, 'best');
      expect(VibeQualityPreset.codeClarity.codecPreference, 'vp9');
      expect(VibeQualityPreset.codeClarity.i444, isTrue);
      expect(VibeQualityPreset.codeClarity.customFps, 60);
      expect(VibeQualityPreset.codeClarity.defaultBitrateMbps, 30);

      expect(VibeQualityPreset.balanced.key, 'balanced');
      expect(VibeQualityPreset.balanced.imageQuality, 'balanced');
      expect(VibeQualityPreset.balanced.codecPreference, 'auto');
      expect(VibeQualityPreset.balanced.i444, isFalse);
      expect(VibeQualityPreset.balanced.customFps, 60);
      expect(VibeQualityPreset.balanced.defaultBitrateMbps, 12);

      expect(VibeQualityPreset.lowBandwidth.key, 'low_bandwidth');
      expect(VibeQualityPreset.lowBandwidth.imageQuality, 'low');
      expect(VibeQualityPreset.lowBandwidth.codecPreference, 'auto');
      expect(VibeQualityPreset.lowBandwidth.i444, isFalse);
      expect(VibeQualityPreset.lowBandwidth.customFps, 30);
      expect(VibeQualityPreset.lowBandwidth.defaultBitrateMbps, 6);
    });

    test('resolves saved preset, falls back to legacy options and defaults to balanced', () {
      expect(
        VibeQualityPreset.resolve(savedPreset: 'balanced', imageQuality: 'low'),
        VibeQualityPreset.balanced,
      );
      expect(
        VibeQualityPreset.resolve(savedPreset: 'LOW_BANDWIDTH'),
        VibeQualityPreset.lowBandwidth,
      );
      expect(
        VibeQualityPreset.resolve(savedPreset: '', imageQuality: '', i444: ''),
        VibeQualityPreset.balanced,
      );
      expect(
        VibeQualityPreset.resolve(
          savedPreset: 'unknown',
          imageQuality: 'low',
          codecPreference: 'auto',
          i444: '',
        ),
        VibeQualityPreset.lowBandwidth,
      );
      // Untouched PeerConfig::default() seed (balanced/auto/empty) mirrors
      // Rust Core and resolves to the Apple default `balanced` (VideoToolbox H.265).
      expect(
        VibeQualityPreset.resolve(
          savedPreset: '',
          imageQuality: 'balanced',
          codecPreference: 'auto',
          i444: '',
        ),
        VibeQualityPreset.balanced,
      );
      expect(
        VibeQualityPreset.resolve(
          savedPreset: '',
          imageQuality: 'balanced',
          codecPreference: 'h265',
          i444: '',
        ),
        VibeQualityPreset.balanced,
      );
      expect(
        VibeQualityPreset.resolve(
          savedPreset: '',
          imageQuality: 'balanced',
          codecPreference: 'vp9',
          i444: 'Y',
        ),
        VibeQualityPreset.codeClarity,
      );
    });

    test('applyVibeQualityPreset & applyVibeMaxBitrateMbps sync options in order and clamp 1..100', () async {
      final bridge = _MockVibeQualityBridge();

      final appliedCode = await applyVibeQualityPreset(
        bridge: bridge,
        preset: VibeQualityPreset.codeClarity,
      );
      expect(appliedCode, 30);
      expect(bridge.peerOptions[kOptionVibeQualityPreset], 'code_clarity');
      expect(bridge.peerOptions[kOptionCodecPreference], 'vp9');
      expect(bridge.peerOptions[kOptionI444], 'Y');
      expect(bridge.peerOptions[kOptionMaxBitrateMbps], '30');
      expect(bridge.imageQuality, 'best');
      expect(bridge.customFps, 60);
      expect(bridge.changePreferCodecCalls, 1);
      // Codec & i444 must be written before changePreferCodec().
      expect(
        bridge.callLog.indexOf('peerOption:$kOptionI444=Y'),
        lessThan(bridge.callLog.indexOf('changePreferCodec')),
      );

      final appliedBalanced = await applyVibeQualityPreset(
        bridge: bridge,
        preset: VibeQualityPreset.balanced,
      );
      expect(appliedBalanced, 12);
      expect(bridge.peerOptions[kOptionVibeQualityPreset], 'balanced');
      expect(bridge.peerOptions[kOptionCodecPreference], 'auto');
      expect(bridge.peerOptions[kOptionI444], '');
      expect(bridge.peerOptions[kOptionMaxBitrateMbps], '12');
      expect(bridge.imageQuality, 'balanced');
      expect(bridge.customFps, 60);

      expect(
        await applyVibeMaxBitrateMbps(bridge: bridge, maxBitrateMbps: 0),
        kVibeMinBitrateMbps,
      );
      expect(bridge.peerOptions[kOptionMaxBitrateMbps], '1');

      expect(
        await applyVibeMaxBitrateMbps(bridge: bridge, maxBitrateMbps: 250),
        kVibeMaxBitrateMbps,
      );
      expect(bridge.peerOptions[kOptionMaxBitrateMbps], '100');

      final loaded = await loadVibeQualitySettings(bridge: bridge);
      expect(loaded.preset, VibeQualityPreset.balanced);
      expect(loaded.maxBitrateMbps, 100);
      expect(loaded.retinaCaptureMode, VibeRetinaCaptureMode.auto);
    });

    test(
        'VibeRetinaCaptureMode parses, falls back safely, localizes, and syncs via bridge',
        () async {
      expect(VibeRetinaCaptureMode.auto.key, 'auto');
      expect(VibeRetinaCaptureMode.logical1x.key, '1x');
      expect(VibeRetinaCaptureMode.nativeRetina.key, 'retina');

      expect(VibeRetinaCaptureMode.tryParse('auto'), VibeRetinaCaptureMode.auto);
      expect(
        VibeRetinaCaptureMode.tryParse('  AUTO '),
        VibeRetinaCaptureMode.auto,
      );
      expect(
        VibeRetinaCaptureMode.tryParse('1x'),
        VibeRetinaCaptureMode.logical1x,
      );
      expect(
        VibeRetinaCaptureMode.tryParse('1X'),
        VibeRetinaCaptureMode.logical1x,
      );
      expect(
        VibeRetinaCaptureMode.tryParse('retina'),
        VibeRetinaCaptureMode.nativeRetina,
      );
      expect(
        VibeRetinaCaptureMode.tryParse(' RETINA '),
        VibeRetinaCaptureMode.nativeRetina,
      );
      expect(VibeRetinaCaptureMode.tryParse(''), isNull);
      expect(VibeRetinaCaptureMode.tryParse(null), isNull);
      expect(VibeRetinaCaptureMode.tryParse('2x'), isNull);
      expect(VibeRetinaCaptureMode.tryParse('unknown'), isNull);

      expect(VibeRetinaCaptureMode.resolve(null), VibeRetinaCaptureMode.auto);
      expect(VibeRetinaCaptureMode.resolve(''), VibeRetinaCaptureMode.auto);
      expect(
        VibeRetinaCaptureMode.resolve('invalid'),
        VibeRetinaCaptureMode.auto,
      );
      expect(
        VibeRetinaCaptureMode.resolve('1x'),
        VibeRetinaCaptureMode.logical1x,
      );
      expect(
        VibeRetinaCaptureMode.resolve('retina'),
        VibeRetinaCaptureMode.nativeRetina,
      );

      expect(
        VibeRetinaCaptureMode.auto.localizedShortTitle(VibeL10n.zhCn),
        '自动',
      );
      expect(
        VibeRetinaCaptureMode.logical1x.localizedShortTitle(VibeL10n.zhCn),
        '标准 1x',
      );
      expect(
        VibeRetinaCaptureMode.nativeRetina.localizedShortTitle(VibeL10n.zhCn),
        '原生 Retina',
      );
      expect(
        VibeRetinaCaptureMode.auto.localizedShortTitle(VibeL10n.en),
        'Auto',
      );
      expect(
        VibeRetinaCaptureMode.logical1x.localizedShortTitle(VibeL10n.en),
        'Standard 1x',
      );
      expect(
        VibeRetinaCaptureMode.nativeRetina.localizedShortTitle(VibeL10n.en),
        'Native Retina',
      );
      expect(
        VibeRetinaCaptureMode.auto.localizedHint(VibeL10n.zhCn),
        isNotEmpty,
      );
      expect(
        VibeRetinaCaptureMode.auto.localizedHint(VibeL10n.en),
        isNotEmpty,
      );

      final bridge = _MockVibeQualityBridge();
      final applied1x = await applyVibeRetinaCaptureMode(
        bridge: bridge,
        mode: VibeRetinaCaptureMode.logical1x,
      );
      expect(applied1x, VibeRetinaCaptureMode.logical1x);
      expect(bridge.peerOptions[kOptionVibeRetinaCaptureMode], '1x');

      final loaded1x = await loadVibeQualitySettings(bridge: bridge);
      expect(loaded1x.retinaCaptureMode, VibeRetinaCaptureMode.logical1x);

      await applyVibeRetinaCaptureMode(
        bridge: bridge,
        mode: VibeRetinaCaptureMode.nativeRetina,
      );
      expect(bridge.peerOptions[kOptionVibeRetinaCaptureMode], 'retina');
      final loadedRetina = await loadVibeQualitySettings(bridge: bridge);
      expect(loadedRetina.retinaCaptureMode, VibeRetinaCaptureMode.nativeRetina);
    });

    test('isRemoteMacOsRetinaSupported checks macOS + has_retina_display == true strictly', () {
      expect(
        isRemoteMacOsRetinaSupported(
          isPeerMacOS: true,
          platformAdditions: const {'has_retina_display': true},
        ),
        isTrue,
      );
      expect(
        isRemoteMacOsRetinaSupported(
          isPeerMacOS: false,
          platformAdditions: const {'has_retina_display': true},
        ),
        isFalse,
      );
      expect(
        isRemoteMacOsRetinaSupported(
          isPeerMacOS: true,
          platformAdditions: const {'has_retina_display': false},
        ),
        isFalse,
      );
      expect(
        isRemoteMacOsRetinaSupported(
          isPeerMacOS: true,
          platformAdditions: const {},
        ),
        isFalse,
      );
      expect(
        isRemoteMacOsRetinaSupported(
          isPeerMacOS: true,
          platformAdditions: const {'has_retina_display': 'true'},
        ),
        isFalse,
      );
      expect(
        isRemoteMacOsRetinaSupported(
          isPeerMacOS: true,
          platformAdditions: const {'has_retina_display': null},
        ),
        isFalse,
      );
    });
  });

  group('Pure formatting, estimation & transport helpers', () {
    test('formatTrafficBytes handles negative, zero, B, KB, MB, GB, TB', () {
      expect(formatTrafficBytes(-100), '0 B');
      expect(formatTrafficBytes(0), '0 B');
      expect(formatTrafficBytes(512), '512 B');
      expect(formatTrafficBytes(1024), '1.0 KB');
      expect(formatTrafficBytes(512 * 1024), '512 KB');
      expect(formatTrafficBytes(134217728), '128.0 MB');
      expect(formatTrafficBytes((128.4 * 1024 * 1024).round()), '128.4 MB');
      expect(
        formatTrafficBytes((1.24 * 1024 * 1024 * 1024).round()),
        '1.24 GB',
      );
      expect(
        formatTrafficBytes((2.5 * 1024 * 1024 * 1024 * 1024).round()),
        '2.50 TB',
      );
    });

    test('estimateMaxHourlyBytes and formatHourlyTrafficEstimate match SI Mbps formula', () {
      expect(estimateMaxHourlyBytes(0), 0);
      expect(estimateMaxHourlyBytes(-5), 0);
      expect(estimateMaxHourlyBytes(1), 450000000);
      expect(estimateMaxHourlyBytes(6), 2700000000);
      expect(estimateMaxHourlyBytes(30), 13500000000);
      expect(estimateMaxHourlyBytes(100), 45000000000);

      expect(formatHourlyTrafficEstimate(0), '不限（满载）');
      expect(formatHourlyTrafficEstimate(1), '≤ 450 MB/h（满载）');
      expect(formatHourlyTrafficEstimate(6), '≤ 2.7 GB/h（满载）');
      expect(formatHourlyTrafficEstimate(30), '≤ 13.5 GB/h（满载）');
      expect(formatHourlyTrafficEstimate(100), '≤ 45.0 GB/h（满载）');
    });

    test('formatSpeedMbps prefers speedBps and falls back to legacy speed string', () {
      expect(formatSpeedMbps(2275000, '10.00kB/s'), '18.2 Mbps');
      expect(formatSpeedMbps(2250000, null), '18.0 Mbps');
      expect(formatSpeedMbps(6250, null), '0.05 Mbps');
      expect(formatSpeedMbps(100, null), '<0.01 Mbps');
      expect(formatSpeedMbps(0, '512.00kB/s'), '0.0 Mbps');
      expect(formatSpeedMbps(-5, null), '0.0 Mbps');
      expect(formatSpeedMbps(null, '512.00kB/s'), '4.2 Mbps');
      expect(formatSpeedMbps(null, '2.00MB/s'), '16.8 Mbps');
      expect(formatSpeedMbps(null, '0.00kB/s'), '0.0 Mbps');
      expect(formatSpeedMbps(null, ''), '-');
      expect(formatSpeedMbps(null, null), '-');
    });

    test('resolveTransportLabel classifies WSS, refined P2P channels, Relay & unknown', () {
      // WSS takes precedence when streamType is WebSocket/WS.
      expect(
        resolveTransportLabel(direct: false, streamType: 'WS'),
        'WSS',
      );
      expect(
        resolveTransportLabel(direct: null, streamType: 'WebSocket'),
        'WSS',
      );
      expect(
        resolveTransportLabel(direct: true, streamType: 'WSS'),
        'WSS',
      );

      // Refined direct P2P sub-channel tags (Phase P1).
      expect(
        resolveTransportLabel(direct: true, streamType: 'P2P/LAN'),
        'P2P · LAN',
      );
      expect(
        resolveTransportLabel(direct: true, streamType: '  lan  '),
        'P2P · LAN',
      );
      expect(
        resolveTransportLabel(direct: true, streamType: 'P2P/IPv6'),
        'P2P · IPv6',
      );
      expect(
        resolveTransportLabel(direct: true, streamType: 'ipv6'),
        'P2P · IPv6',
      );
      expect(
        resolveTransportLabel(direct: true, streamType: 'WebRTC/IPv6'),
        'P2P · IPv6',
      );
      expect(
        resolveTransportLabel(direct: true, streamType: 'P2P/UPnP'),
        'P2P · UPnP',
      );
      expect(
        resolveTransportLabel(direct: true, streamType: 'upnp'),
        'P2P · UPnP',
      );
      expect(
        resolveTransportLabel(direct: true, streamType: 'P2P/WebRTC'),
        'P2P · WebRTC',
      );
      expect(
        resolveTransportLabel(direct: true, streamType: 'WebRTC'),
        'P2P · WebRTC',
      );
      expect(
        resolveTransportLabel(direct: true, streamType: 'P2P/UDP'),
        'P2P · UDP',
      );
      expect(
        resolveTransportLabel(direct: true, streamType: 'UDP'),
        'P2P · UDP',
      );
      // Fallback direct transports (TCP / empty / unknown).
      expect(
        resolveTransportLabel(direct: true, streamType: 'TCP'),
        'P2P',
      );
      expect(
        resolveTransportLabel(direct: true, streamType: ''),
        'P2P',
      );

      // Relayed transports must NEVER be mislabeled as P2P (including TURN WebRTC & P2P/LAN).
      expect(
        resolveTransportLabel(direct: false, streamType: 'WebRTC'),
        'Relay',
      );
      expect(
        resolveTransportLabel(direct: false, streamType: 'P2P/WebRTC'),
        'Relay',
      );
      expect(
        resolveTransportLabel(direct: false, streamType: 'P2P/LAN'),
        'Relay',
      );
      expect(
        resolveTransportLabel(direct: false, streamType: 'P2P/IPv6'),
        'Relay',
      );
      expect(
        resolveTransportLabel(direct: false, streamType: 'P2P/UPnP'),
        'Relay',
      );
      expect(
        resolveTransportLabel(direct: false, streamType: 'P2P/UDP'),
        'Relay',
      );
      expect(
        resolveTransportLabel(direct: false, streamType: 'TCP'),
        'Relay',
      );

      // Unknown directness without WebSocket resolves to '-'.
      expect(
        resolveTransportLabel(direct: null, streamType: ''),
        '-',
      );
      expect(
        resolveTransportLabel(direct: null, streamType: 'WebRTC'),
        '-',
      );
      expect(
        resolveTransportLabel(direct: null, streamType: 'P2P/LAN'),
        '-',
      );
    });

    test('isP2pTransportLabel matches P2P and P2P · <channel> badges only', () {
      expect(isP2pTransportLabel('P2P'), isTrue);
      expect(isP2pTransportLabel('P2P · LAN'), isTrue);
      expect(isP2pTransportLabel('P2P · IPv6'), isTrue);
      expect(isP2pTransportLabel('P2P · UPnP'), isTrue);
      expect(isP2pTransportLabel('P2P · WebRTC'), isTrue);
      expect(isP2pTransportLabel('P2P · UDP'), isTrue);

      expect(isP2pTransportLabel('Relay'), isFalse);
      expect(isP2pTransportLabel('WSS'), isFalse);
      expect(isP2pTransportLabel('-'), isFalse);
      expect(isP2pTransportLabel(''), isFalse);
      expect(isP2pTransportLabel('P2P/LAN'), isFalse);
      expect(isP2pTransportLabel('P2P·LAN'), isFalse);
    });

    test('resolveHudTransportLabel & isRelayUpgradingLabel handle Stage 2 upgrading state', () {
      expect(
        resolveHudTransportLabel(
          direct: false,
          streamType: 'Relay',
          isP2pUpgrading: true,
          l10n: VibeL10n.zhCn,
        ),
        'Relay · 升级中',
      );
      expect(
        resolveHudTransportLabel(
          direct: false,
          streamType: 'WebSocket',
          isP2pUpgrading: true,
          l10n: VibeL10n.en,
        ),
        'Relay · Upgrading',
      );
      expect(
        resolveHudTransportLabel(
          direct: false,
          streamType: 'Relay',
          isP2pUpgrading: false,
          l10n: VibeL10n.zhCn,
        ),
        'Relay',
      );
      expect(
        resolveHudTransportLabel(
          direct: true,
          streamType: 'P2P/UDP',
          isP2pUpgrading: true,
          l10n: VibeL10n.zhCn,
        ),
        'P2P · UDP',
      );
      expect(
        resolveHudTransportLabel(
          direct: null,
          streamType: '',
          isP2pUpgrading: true,
          l10n: VibeL10n.en,
        ),
        '-',
      );

      expect(isRelayUpgradingLabel('Relay · 升级中', VibeL10n.zhCn), isTrue);
      expect(isRelayUpgradingLabel('Relay · Upgrading', VibeL10n.en), isTrue);
      expect(isRelayUpgradingLabel('Relay · 升级中'), isTrue);
      expect(isRelayUpgradingLabel('Relay · Upgrading'), isTrue);
      expect(isRelayUpgradingLabel('Relay'), isFalse);
      expect(isRelayUpgradingLabel('P2P · UDP'), isFalse);

      expect(
        VibeL10n.zhCn.hudP2pUpgradedToast('P2P · UDP'),
        '已无感切换至直连 (P2P · UDP)',
      );
      expect(
        VibeL10n.en.hudP2pUpgradedToast('P2P · UDP'),
        'Switched to direct (P2P · UDP)',
      );
    });

    test('metric severity classifiers follow exact PRD thresholds', () {
      expect(classifyRttSeverity(null), VibeMetricSeverity.normal);
      expect(classifyRttSeverity(79), VibeMetricSeverity.normal);
      expect(classifyRttSeverity(80), VibeMetricSeverity.warn);
      expect(classifyRttSeverity(149), VibeMetricSeverity.warn);
      expect(classifyRttSeverity(150), VibeMetricSeverity.critical);

      expect(classifyFrameDelaySeverity(null), VibeMetricSeverity.normal);
      expect(classifyFrameDelaySeverity(0), VibeMetricSeverity.normal);
      expect(classifyFrameDelaySeverity(15), VibeMetricSeverity.normal);
      expect(classifyFrameDelaySeverity(16), VibeMetricSeverity.warn);
      expect(classifyFrameDelaySeverity(32), VibeMetricSeverity.warn);
      expect(classifyFrameDelaySeverity(33), VibeMetricSeverity.critical);

      expect(classifyPacketLossSeverity(null), VibeMetricSeverity.normal);
      expect(classifyPacketLossSeverity(0.0), VibeMetricSeverity.normal);
      expect(classifyPacketLossSeverity(0.49), VibeMetricSeverity.normal);
      expect(classifyPacketLossSeverity(0.5), VibeMetricSeverity.warn);
      expect(classifyPacketLossSeverity(1.99), VibeMetricSeverity.warn);
      expect(classifyPacketLossSeverity(2.0), VibeMetricSeverity.critical);
    });
  });

  group('QualityMonitorModel telemetry parsing & reset', () {
    test('parses 5 new fields, keeps empty packet_loss_pct as null, and resets stats', () {
      final ffi = _FakeFFI();
      final model = ffi.qualityMonitorModel;

      expect(model.transportLabel, '-');

      ffi.ffiModel.setConnectionType('peer-1', true, false, 'WebSocket');
      expect(model.transportLabel, 'WSS');

      model.updateQualityStatus({
        'speed': '2197.27kB/s',
        'fps': '{"0": 60}',
        'delay': '38',
        'target_bitrate': '24000',
        'codec_format': 'VP9',
        'chroma': '4:4:4',
        'speed_bps': '2250000',
        'rx_bytes_total': '134217728',
        'tx_bytes_total': '5242880',
        'frame_delay_ms': '6',
        'packet_loss_pct': '0.4',
      });

      expect(model.data.speedBps, 2250000);
      expect(model.data.rxBytesTotal, 134217728);
      expect(model.data.txBytesTotal, 5242880);
      expect(model.data.totalBytes, 134217728 + 5242880);
      expect(model.data.delayMs, 38);
      expect(model.data.frameDelayMs, 6);
      expect(model.data.packetLossPct, 0.4);
      expect(model.data.fps, '60');
      expect(model.data.codecFormat, 'VP9');
      expect(model.data.chroma, '4:4:4');

      // Incremental handle_test_delay events serialize unset Option fields as
      // empty strings; they must update delay/target_bitrate without wiping
      // frame_delay_ms or packet_loss_pct from the periodic status_timer tick.
      model.updateQualityStatus({
        'speed': '',
        'fps': '{}',
        'delay': '42',
        'target_bitrate': '22000',
        'codec_format': '',
        'chroma': '',
        'speed_bps': '',
        'rx_bytes_total': '',
        'tx_bytes_total': '',
        'frame_delay_ms': '',
        'packet_loss_pct': '',
      });
      expect(model.data.delayMs, 42);
      expect(model.data.targetBitrate, '22000');
      expect(model.data.frameDelayMs, 6);
      expect(model.data.packetLossPct, 0.4);

      // Periodic status_timer sample with empty packet_loss_pct (TCP/WSS) must
      // explicitly clear packetLossPct back to null and update frameDelayMs.
      model.updateQualityStatus({
        'speed': '0.00kB/s',
        'fps': '{"0": 0}',
        'delay': '',
        'target_bitrate': '',
        'codec_format': 'VP9',
        'chroma': '4:4:4',
        'speed_bps': '0',
        'rx_bytes_total': '134217728',
        'tx_bytes_total': '5242880',
        'frame_delay_ms': '0',
        'packet_loss_pct': '',
      });
      expect(model.data.packetLossPct, isNull);
      expect(model.data.frameDelayMs, 0);

      // Reset clears cumulative traffic & metrics and notifies listeners.
      var notifications = 0;
      model.addListener(() => notifications++);
      model.resetSessionStats();
      expect(notifications, 1);
      expect(model.data.rxBytesTotal, 0);
      expect(model.data.txBytesTotal, 0);
      expect(model.data.totalBytes, 0);
      expect(model.data.speedBps, isNull);
      expect(model.data.delayMs, isNull);
      expect(model.data.frameDelayMs, isNull);
      expect(model.data.packetLossPct, isNull);
      expect(model.data.codecFormat, isNull);
    });

    test('Stage 2 hot-swap updates transport & clears upgrading without resetting traffic', () {
      final ffi = _FakeFFI();
      final model = ffi.qualityMonitorModel;
      final upgradedLabels = <String>[];
      model.onP2pUpgraded = upgradedLabels.add;

      ffi.ffiModel.setConnectionType('peer-1', true, false, 'Relay');
      model.updateQualityStatus({
        'fps': '{"0": 60}',
        'delay': '45',
        'codec_format': 'VP9',
        'chroma': '4:4:4',
        'speed_bps': '3000000',
        'rx_bytes_total': '134217728',
        'tx_bytes_total': '5242880',
      });

      // Enter Stage 2 upgrading on Relay.
      model.updateQualityStatus({
        'p2p_upgrade_state': 'upgrading',
        'direct': '',
        'stream_type': '',
      });
      expect(model.isP2pUpgrading, isTrue);
      expect(model.transportLabel, 'Relay');
      expect(model.hudTransportLabel(VibeL10n.zhCn), 'Relay · 升级中');
      expect(model.hudTransportLabel(VibeL10n.en), 'Relay · Upgrading');
      expect(upgradedLabels, isEmpty);

      // Idle clears upgrading flag cleanly.
      model.updateQualityStatus({'p2p_upgrade_state': 'idle'});
      expect(model.isP2pUpgrading, isFalse);
      expect(model.hudTransportLabel(VibeL10n.zhCn), 'Relay');

      // Re-enter upgrading, then commit Make-Before-Break hot-swap to P2P/UDP.
      model.updateQualityStatus({'p2p_upgrade_state': 'upgrading'});
      expect(model.isP2pUpgrading, isTrue);

      model.updateQualityStatus({
        'p2p_upgrade_state': 'upgraded',
        'direct': 'true',
        'stream_type': 'P2P/UDP',
      });
      expect(model.isP2pUpgrading, isFalse);
      expect(ffi.ffiModel.direct, isTrue);
      expect(ffi.ffiModel.cachedPeerData.streamType, 'P2P/UDP');
      expect(model.transportLabel, 'P2P · UDP');
      expect(model.hudTransportLabel(VibeL10n.zhCn), 'P2P · UDP');
      expect(upgradedLabels, ['P2P · UDP']);

      // Cumulative traffic, FPS, and codec state must remain completely intact.
      expect(model.data.rxBytesTotal, 134217728);
      expect(model.data.txBytesTotal, 5242880);
      expect(model.data.totalBytes, 134217728 + 5242880);
      expect(model.data.fps, '60');
      expect(model.data.codecFormat, 'VP9');
      expect(model.data.chroma, '4:4:4');

      // resetSessionStats clears upgrading flag too.
      model.updateQualityStatus({'p2p_upgrade_state': 'upgrading'});
      expect(model.isP2pUpgrading, isTrue);
      model.resetSessionStats();
      expect(model.isP2pUpgrading, isFalse);
    });
  });

  group('VibeNetworkHud widget tests', () {
    Future<void> pumpHud(
      WidgetTester tester, {
      required QualityMonitorModel model,
      required ThemeData theme,
      Size size = const Size(1280, 720),
    }) async {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      await tester.pumpWidget(
        MaterialApp(
          theme: theme,
          home: Scaffold(
            body: Stack(
              children: [
                Positioned(
                  top: 10,
                  right: 10,
                  child: VibeNetworkHud(qualityMonitorModel: model),
                ),
              ],
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
    }

    testWidgets('hides completely when show == false', (tester) async {
      final ffi = _FakeFFI();
      final model = ffi.qualityMonitorModel;
      expect(model.show, isFalse);

      await pumpHud(tester, model: model, theme: MyTheme.lightTheme);
      expect(find.byKey(VibeNetworkHud.pillKey), findsNothing);
    });

    testWidgets('renders WSS/P2P/Relay telemetry, explicit loss -, traffic, codec & 4:4:4', (tester) async {
      final ffi = _FakeFFI();
      final model = ffi.qualityMonitorModel;
      ffi.ffiModel.setConnectionType('peer-1', true, false, 'WebSocket');
      model.setShow(true);
      model.updateQualityStatus({
        'fps': '{"0": 60}',
        'delay': '38',
        'codec_format': 'VP9',
        'chroma': '4:4:4',
        'speed_bps': '2275000',
        'rx_bytes_total': '134217728',
        'tx_bytes_total': '5242880',
        'frame_delay_ms': '6',
        'packet_loss_pct': '',
      });

      await pumpHud(tester, model: model, theme: MyTheme.lightTheme);

      expect(find.byKey(VibeNetworkHud.pillKey), findsOneWidget);
      expect(find.text('WSS'), findsOneWidget);
      expect(find.text('60 fps'), findsOneWidget);
      expect(find.text('18.2 Mbps'), findsOneWidget);
      expect(find.text('38 ms'), findsOneWidget);
      expect(find.text('frm 6ms'), findsOneWidget);
      expect(find.text('loss -'), findsOneWidget);
      expect(find.text('133.0 MB'), findsOneWidget);
      expect(find.text('VP9 4:4:4'), findsOneWidget);
      expect(tester.takeException(), isNull);

      // Switch to P2P and verify live update.
      ffi.ffiModel.setConnectionType('peer-1', true, true, 'TCP');
      model.notifyTransportChanged();
      await tester.pump();
      expect(find.text('P2P'), findsOneWidget);

      // Switch to Relay and verify live update.
      ffi.ffiModel.setConnectionType('peer-1', true, false, 'TCP');
      model.notifyTransportChanged();
      await tester.pump();
      expect(find.text('Relay'), findsOneWidget);
    });

    testWidgets('highlights high RTT, frame delay & packet loss in Light and Dark themes without overflow', (tester) async {
      final ffi = _FakeFFI();
      final model = ffi.qualityMonitorModel;
      ffi.ffiModel.setConnectionType('peer-1', true, true, 'UDP');
      model.setShow(true);
      model.updateQualityStatus({
        'fps': '{"0": 45}',
        'delay': '185',
        'codec_format': 'H265',
        'chroma': '4:2:0',
        'speed_bps': '1500000',
        'rx_bytes_total': '52428800',
        'tx_bytes_total': '1048576',
        'frame_delay_ms': '22',
        'packet_loss_pct': '3.5',
      });

      for (final theme in [MyTheme.lightTheme, MyTheme.darkTheme]) {
        await pumpHud(
          tester,
          model: model,
          theme: theme,
          size: const Size(640, 480),
        );
        final glass = theme.extension<VibeGlassTheme>()!;

        final rttText = tester.widget<Text>(find.byKey(VibeNetworkHud.rttKey));
        expect(rttText.data, '185 ms');
        expect(rttText.style?.color, glass.coral);

        final frmText =
            tester.widget<Text>(find.byKey(VibeNetworkHud.frameDelayKey));
        expect(frmText.data, 'frm 22ms');
        expect(frmText.style?.color, glass.amber);

        final lossText =
            tester.widget<Text>(find.byKey(VibeNetworkHud.packetLossKey));
        expect(lossText.data, 'loss 3.5%');
        expect(lossText.style?.color, glass.coral);

        expect(find.text('H265 4:2:0'), findsOneWidget);
        expect(tester.takeException(), isNull);
      }
    });

    testWidgets(
        'renders refined P2P channel badges & Relay with expected dot/text colors in Light and Dark themes without overflow',
        (tester) async {
      final cases = <(bool direct, String streamType, String expectedLabel)>[
        (true, 'P2P/LAN', 'P2P · LAN'),
        (true, 'P2P/IPv6', 'P2P · IPv6'),
        (true, 'P2P/UPnP', 'P2P · UPnP'),
        (true, 'WebRTC', 'P2P · WebRTC'),
        (true, 'P2P/UDP', 'P2P · UDP'),
        (false, 'WebRTC', 'Relay'),
      ];

      for (final theme in [MyTheme.lightTheme, MyTheme.darkTheme]) {
        final glass = theme.extension<VibeGlassTheme>()!;
        final ffi = _FakeFFI();
        final model = ffi.qualityMonitorModel;
        model.setShow(true);
        model.updateQualityStatus({
          'fps': '{"0": 60}',
          'delay': '24',
          'codec_format': 'VP9',
          'chroma': '4:4:4',
          'speed_bps': '2250000',
          'rx_bytes_total': '67108864',
          'tx_bytes_total': '2097152',
          'frame_delay_ms': '8',
          'packet_loss_pct': '0.1',
        });

        tester.view.physicalSize = const Size(420, 320);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        await tester.pumpWidget(
          MaterialApp(
            theme: theme,
            home: Scaffold(
              body: Align(
                alignment: Alignment.topRight,
                child: Padding(
                  padding: const EdgeInsets.all(8),
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 360),
                    child: VibeNetworkHud(qualityMonitorModel: model),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        for (final (direct, streamType, expectedLabel) in cases) {
          ffi.ffiModel.setConnectionType('peer-1', true, direct, streamType);
          model.notifyTransportChanged();
          await tester.pump();

          final transportText = tester.widget<Text>(
            find.byKey(VibeNetworkHud.transportKey),
          );
          expect(transportText.data, expectedLabel);
          expect(transportText.style?.fontWeight, FontWeight.w700);

          final dotContainer = tester.widget<Container>(
            find.byKey(VibeNetworkHud.statusDotKey),
          );
          final dotDecoration = dotContainer.decoration as BoxDecoration;

          if (isP2pTransportLabel(expectedLabel)) {
            expect(dotDecoration.color, glass.mint);
            expect(transportText.style?.color, glass.textPrimary);
          } else {
            expect(dotDecoration.color, glass.amber);
            expect(transportText.style?.color, glass.amber);
          }
          expect(tester.takeException(), isNull);
        }
      }
    });

    testWidgets(
        'renders pulsing Relay · 升级中 / Relay · Upgrading and cleanly transitions to P2P · UDP without ticker leak',
        (tester) async {
      final ffi = _FakeFFI();
      final model = ffi.qualityMonitorModel;
      ffi.ffiModel.setConnectionType('peer-1', true, false, 'Relay');
      model.setShow(true);
      model.updateQualityStatus({
        'fps': '{"0": 60}',
        'delay': '28',
        'codec_format': 'VP9',
        'chroma': '4:4:4',
        'speed_bps': '2250000',
        'rx_bytes_total': '134217728',
        'tx_bytes_total': '5242880',
        'frame_delay_ms': '8',
        'packet_loss_pct': '0.1',
      });

      final glass = MyTheme.darkTheme.extension<VibeGlassTheme>()!;

      await tester.pumpWidget(
        VibeL10nScope(
          locale: VibeLocale.zhCn,
          child: MaterialApp(
            theme: MyTheme.darkTheme,
            home: Scaffold(
              body: Align(
                alignment: Alignment.topRight,
                child: VibeNetworkHud(qualityMonitorModel: model),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Steady Relay state first.
      expect(
        tester.widget<Text>(find.byKey(VibeNetworkHud.transportKey)).data,
        'Relay',
      );

      // Start Stage 2 background P2P upgrade -> pulsing amber + brand-blue glow.
      model.updateQualityStatus({'p2p_upgrade_state': 'upgrading'});
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 550));

      final upgradingText = tester.widget<Text>(
        find.byKey(VibeNetworkHud.transportKey),
      );
      expect(upgradingText.data, 'Relay · 升级中');
      expect(upgradingText.style?.color, glass.amber);

      final pulsingDot = tester.widget<Container>(
        find.byKey(VibeNetworkHud.statusDotKey),
      );
      final pulsingDecoration = pulsingDot.decoration as BoxDecoration;
      expect(pulsingDecoration.border, isNotNull);
      expect(pulsingDecoration.boxShadow?.length, 2);

      // Verify English locale string as well.
      await tester.pumpWidget(
        VibeL10nScope(
          locale: VibeLocale.en,
          child: MaterialApp(
            theme: MyTheme.darkTheme,
            home: Scaffold(
              body: Align(
                alignment: Alignment.topRight,
                child: VibeNetworkHud(qualityMonitorModel: model),
              ),
            ),
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 200));
      expect(
        tester.widget<Text>(find.byKey(VibeNetworkHud.transportKey)).data,
        'Relay · Upgrading',
      );

      // Make-Before-Break hot-swap to P2P/UDP -> stops pulse cleanly & keeps traffic.
      model.updateQualityStatus({
        'p2p_upgrade_state': 'upgraded',
        'direct': 'true',
        'stream_type': 'P2P/UDP',
      });
      // pumpAndSettle proves the repeating pulse animation stopped cleanly.
      await tester.pumpAndSettle();

      final directText = tester.widget<Text>(
        find.byKey(VibeNetworkHud.transportKey),
      );
      expect(directText.data, 'P2P · UDP');
      expect(directText.style?.color, glass.textPrimary);

      final steadyDot = tester.widget<Container>(
        find.byKey(VibeNetworkHud.statusDotKey),
      );
      final steadyDecoration = steadyDot.decoration as BoxDecoration;
      expect(steadyDecoration.color, glass.mint);
      expect(steadyDecoration.border, isNull);
      expect(find.text('133.0 MB'), findsOneWidget);

      // Re-enable upgrading on Relay and dispose mid-animation to verify zero ticker leak.
      ffi.ffiModel.setConnectionType('peer-1', true, false, 'Relay');
      model.updateQualityStatus({'p2p_upgrade_state': 'upgrading'});
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    });
  });

  group('VibeQualityPanel widget tests', () {
    testWidgets('switches presets, drags bitrate slider, shows live traffic & toggles HUD', (tester) async {
      final ffi = _FakeFFI();
      final model = ffi.qualityMonitorModel;
      model.setShow(false);
      model.updateQualityStatus({
        'codec_format': 'VP9',
        'chroma': '4:4:4',
        'rx_bytes_total': '134217728',
        'tx_bytes_total': '5242880',
      });

      final presetCalls = <(VibeQualityPreset, int)>[];
      final bitrateCommits = <int>[];
      final hudToggles = <bool>[];

      Future<void> pumpPanel(ThemeData theme) async {
        await tester.pumpWidget(
          MaterialApp(
            theme: theme,
            home: Scaffold(
              body: Center(
                child: SizedBox(
                  width: 316,
                  child: VibeQualityPanel(
                    qualityMonitorModel: model,
                    initialPreset: VibeQualityPreset.codeClarity,
                    initialMaxBitrateMbps: 30,
                    onSelectPreset: (preset, mbps) =>
                        presetCalls.add((preset, mbps)),
                    onCommitMaxBitrateMbps: (mbps) => bitrateCommits.add(mbps),
                    onToggleHud: (enabled) {
                      hudToggles.add(enabled);
                      model.setShow(enabled);
                    },
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
      }

      await pumpPanel(MyTheme.lightTheme);

      // Initial state: codeClarity (30 Mbps, <= 13.5 GB/h), live traffic & active codec.
      expect(find.text('30 Mbps'), findsWidgets);
      expect(find.text('≤ 13.5 GB/h（满载）'), findsOneWidget);
      expect(find.text('133.0 MB'), findsOneWidget);
      expect(find.text('↓ 128.0 MB  ↑ 5.0 MB'), findsOneWidget);
      expect(find.text('当前：VP9 · 4:4:4'), findsOneWidget);

      // Switch to lowBandwidth preset -> callback (lowBandwidth, 6) & estimate updates.
      await tester.tap(
        find.byKey(VibeQualityPanel.presetKey(VibeQualityPreset.lowBandwidth)),
      );
      await tester.pumpAndSettle();
      expect(presetCalls.last, (VibeQualityPreset.lowBandwidth, 6));
      expect(
        tester
            .widget<Text>(find.byKey(VibeQualityPanel.bitrateValueKey))
            .data,
        '6 Mbps',
      );
      expect(find.text('≤ 2.7 GB/h（满载）'), findsOneWidget);

      // Switch to balanced preset -> callback (balanced, 12).
      await tester.tap(
        find.byKey(VibeQualityPanel.presetKey(VibeQualityPreset.balanced)),
      );
      await tester.pumpAndSettle();
      expect(presetCalls.last, (VibeQualityPreset.balanced, 12));
      expect(
        tester
            .widget<Text>(find.byKey(VibeQualityPanel.bitrateValueKey))
            .data,
        '12 Mbps',
      );
      expect(find.text('≤ 5.4 GB/h（满载）'), findsOneWidget);

      // Drag bitrate slider toward maximum and release -> commits clamped Mbps.
      final sliderFinder = find.byKey(VibeQualityPanel.sliderKey);
      final sliderRect = tester.getRect(sliderFinder);
      await tester.dragFrom(
        sliderRect.centerLeft + const Offset(20, 0),
        Offset(sliderRect.width, 0),
      );
      await tester.pumpAndSettle();

      expect(bitrateCommits, isNotEmpty);
      expect(bitrateCommits.last, inInclusiveRange(80, 100));
      final updatedBitrateLabel = tester
          .widget<Text>(find.byKey(VibeQualityPanel.bitrateValueKey))
          .data!;
      expect(updatedBitrateLabel, '${bitrateCommits.last} Mbps');
      expect(
        tester
            .widget<Text>(find.byKey(VibeQualityPanel.hourlyEstimateKey))
            .data,
        formatHourlyTrafficEstimate(bitrateCommits.last),
      );

      // Toggle persistent HUD switch.
      await tester.tap(find.byKey(VibeQualityPanel.hudSwitchKey));
      await tester.pumpAndSettle();
      expect(hudToggles, [true]);
      expect(model.show, isTrue);

      // Live traffic update propagates to card.
      model.updateQualityStatus({
        'rx_bytes_total': '268435456',
        'tx_bytes_total': '10485760',
      });
      await tester.pump();
      expect(find.text('266.0 MB'), findsOneWidget);
      expect(find.text('↓ 256.0 MB  ↑ 10.0 MB'), findsOneWidget);

      // Dark theme renders cleanly with zero exceptions/overflows.
      await pumpPanel(MyTheme.darkTheme);
      expect(tester.takeException(), isNull);
    });

    testWidgets(
        'forSession serializes async preset & slider writes without clobbering',
        (tester) async {
      final ffi = _FakeFFI();
      final slowBridge = _SlowVibeQualityBridge();

      await tester.pumpWidget(
        MaterialApp(
          theme: MyTheme.lightTheme,
          home: Scaffold(
            body: Center(
              child: SizedBox(
                width: 316,
                child: VibeQualityPanel.forSession(
                  ffi: ffi,
                  compact: true,
                  bridge: slowBridge,
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // 1) Tap balanced preset, then immediately drag slider toward max before
      //    the 7-step async preset write finishes. Serialized queue must keep
      //    the later slider bitrate instead of letting step 7 overwrite it back to 20.
      await tester.tap(
        find.byKey(VibeQualityPanel.presetKey(VibeQualityPreset.balanced)),
      );
      await tester.pump(); // start preset async work, do NOT settle yet

      final sliderFinder = find.byKey(VibeQualityPanel.sliderKey);
      final sliderRect = tester.getRect(sliderFinder);
      await tester.dragFrom(
        sliderRect.centerLeft + const Offset(20, 0),
        Offset(sliderRect.width, 0),
      );
      await tester.pumpAndSettle();

      final committedBitrate = int.parse(
        slowBridge.peerOptions[kOptionMaxBitrateMbps] ?? '0',
      );
      expect(slowBridge.peerOptions[kOptionVibeQualityPreset], 'balanced');
      expect(committedBitrate, inInclusiveRange(80, 100));
      expect(
        tester
            .widget<Text>(find.byKey(VibeQualityPanel.bitrateValueKey))
            .data,
        '$committedBitrate Mbps',
      );

      // 2) Rapidly tap codeClarity -> lowBandwidth back-to-back. The superseded
      //    preset write must not tear/mix the persisted config.
      await tester.tap(
        find.byKey(VibeQualityPanel.presetKey(VibeQualityPreset.codeClarity)),
      );
      await tester.pump();
      await tester.tap(
        find.byKey(VibeQualityPanel.presetKey(VibeQualityPreset.lowBandwidth)),
      );
      await tester.pumpAndSettle();

      expect(slowBridge.peerOptions[kOptionVibeQualityPreset], 'low_bandwidth');
      expect(slowBridge.peerOptions[kOptionCodecPreference], 'auto');
      expect(slowBridge.peerOptions[kOptionI444], '');
      expect(slowBridge.peerOptions[kOptionMaxBitrateMbps], '6');
      expect(slowBridge.imageQuality, kRemoteImageQualityLow);
      expect(slowBridge.customFps, 30);
    });

    testWidgets(
        'hides Retina capture section when showRetinaCaptureMode is false and switches modes when true in Light/Dark & zh/en without overflow',
        (tester) async {
      final ffi = _FakeFFI();
      final model = ffi.qualityMonitorModel;
      final selectedModes = <VibeRetinaCaptureMode>[];

      Future<void> pumpPanel({
        required bool showRetina,
        required ThemeData theme,
        required VibeLocale locale,
        VibeRetinaCaptureMode initialMode = VibeRetinaCaptureMode.auto,
      }) async {
        await tester.pumpWidget(
          VibeL10nScope(
            locale: locale,
            child: MaterialApp(
              theme: theme,
              home: Scaffold(
                body: Center(
                  child: SizedBox(
                    width: 316,
                    child: VibeQualityPanel(
                      qualityMonitorModel: model,
                      initialPreset: VibeQualityPreset.balanced,
                      initialMaxBitrateMbps: 12,
                      onSelectPreset: (_, __) {},
                      onCommitMaxBitrateMbps: (_) {},
                      onToggleHud: (_) {},
                      showRetinaCaptureMode: showRetina,
                      initialRetinaCaptureMode: initialMode,
                      onSelectRetinaCaptureMode: selectedModes.add,
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
      }

      // Non-macOS Retina -> hidden completely.
      await pumpPanel(
        showRetina: false,
        theme: MyTheme.lightTheme,
        locale: VibeLocale.zhCn,
      );
      expect(find.byKey(VibeQualityPanel.retinaCaptureSectionKey), findsNothing);
      expect(
        find.byKey(
          VibeQualityPanel.retinaCaptureModeKey(VibeRetinaCaptureMode.auto),
        ),
        findsNothing,
      );

      // macOS Retina -> visible in zh-CN Light theme, supports switching all 3 states.
      await pumpPanel(
        showRetina: true,
        theme: MyTheme.lightTheme,
        locale: VibeLocale.zhCn,
      );
      expect(
        find.byKey(VibeQualityPanel.retinaCaptureSectionKey),
        findsOneWidget,
      );
      expect(find.text('清晰度缩放'), findsOneWidget);
      expect(find.text('自动'), findsOneWidget);
      expect(find.text('标准 1x'), findsOneWidget);
      expect(find.text('原生 Retina'), findsOneWidget);
      expect(
        find.text(VibeL10n.zhCn.qualityRetinaModeAutoHint),
        findsOneWidget,
      );

      Semantics semanticsOf(VibeRetinaCaptureMode mode) => tester.widget<Semantics>(
            find.descendant(
              of: find.byKey(VibeQualityPanel.retinaCaptureModeKey(mode)),
              matching: find.byType(Semantics),
            ).first,
          );

      expect(semanticsOf(VibeRetinaCaptureMode.auto).properties.selected, isTrue);
      expect(
        semanticsOf(VibeRetinaCaptureMode.logical1x).properties.selected,
        isFalse,
      );

      await tester.tap(
        find.byKey(
          VibeQualityPanel.retinaCaptureModeKey(VibeRetinaCaptureMode.logical1x),
        ),
      );
      await tester.pumpAndSettle();
      expect(selectedModes, [VibeRetinaCaptureMode.logical1x]);
      expect(
        semanticsOf(VibeRetinaCaptureMode.logical1x).properties.selected,
        isTrue,
      );
      expect(
        find.text(VibeL10n.zhCn.qualityRetinaMode1xHint),
        findsOneWidget,
      );

      await tester.tap(
        find.byKey(
          VibeQualityPanel.retinaCaptureModeKey(
            VibeRetinaCaptureMode.nativeRetina,
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(
        selectedModes,
        [VibeRetinaCaptureMode.logical1x, VibeRetinaCaptureMode.nativeRetina],
      );
      expect(
        semanticsOf(VibeRetinaCaptureMode.nativeRetina).properties.selected,
        isTrue,
      );
      expect(
        find.text(VibeL10n.zhCn.qualityRetinaModeRetinaHint),
        findsOneWidget,
      );

      // Verify Dark theme + English bilingual rendering without overflow.
      for (final (theme, locale) in [
        (MyTheme.darkTheme, VibeLocale.zhCn),
        (MyTheme.lightTheme, VibeLocale.en),
        (MyTheme.darkTheme, VibeLocale.en),
      ]) {
        await pumpPanel(
          showRetina: true,
          theme: theme,
          locale: locale,
          initialMode: VibeRetinaCaptureMode.auto,
        );
        final expectedL10n = VibeL10n.stringsFor(locale);
        expect(find.text(expectedL10n.qualityRetinaCaptureTitle), findsOneWidget);
        expect(
          find.text(expectedL10n.qualityRetinaModeAutoShort),
          findsOneWidget,
        );
        expect(
          find.text(expectedL10n.qualityRetinaMode1xShort),
          findsOneWidget,
        );
        expect(
          find.text(expectedL10n.qualityRetinaModeRetinaShort),
          findsOneWidget,
        );
        expect(tester.takeException(), isNull);
      }
    });

    testWidgets(
        'forSession reacts to PeerInfo updates and persists Retina capture mode serially',
        (tester) async {
      final ffi = _FakeFFI();
      final slowBridge = _SlowVibeQualityBridge();
      slowBridge.peerOptions[kOptionVibeRetinaCaptureMode] = '1x';

      await tester.pumpWidget(
        MaterialApp(
          theme: MyTheme.lightTheme,
          home: Scaffold(
            body: Center(
              child: SizedBox(
                width: 316,
                child: VibeQualityPanel.forSession(
                  ffi: ffi,
                  compact: true,
                  bridge: slowBridge,
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Before PeerInfo arrives, section stays hidden.
      expect(find.byKey(VibeQualityPanel.retinaCaptureSectionKey), findsNothing);

      // Non-macOS or non-Retina macOS peer stays hidden.
      ffi.ffiModel.emitPeerInfoChanged(
        platform: kPeerPlatformWindows,
        platformAdditions: const {'has_retina_display': true},
      );
      await tester.pumpAndSettle();
      expect(find.byKey(VibeQualityPanel.retinaCaptureSectionKey), findsNothing);

      ffi.ffiModel.emitPeerInfoChanged(
        platform: kPeerPlatformMacOS,
        platformAdditions: const {'has_retina_display': false},
      );
      await tester.pumpAndSettle();
      expect(find.byKey(VibeQualityPanel.retinaCaptureSectionKey), findsNothing);

      // macOS Retina peer immediately reveals the section with loaded '1x' state.
      ffi.ffiModel.emitPeerInfoChanged(
        platform: kPeerPlatformMacOS,
        platformAdditions: const {'has_retina_display': true},
      );
      await tester.pumpAndSettle();
      expect(
        find.byKey(VibeQualityPanel.retinaCaptureSectionKey),
        findsOneWidget,
      );
      expect(find.text(VibeL10n.zhCn.qualityRetinaMode1xHint), findsOneWidget);

      // Rapidly switch retina -> auto; serialized queue preserves final choice.
      await tester.tap(
        find.byKey(
          VibeQualityPanel.retinaCaptureModeKey(
            VibeRetinaCaptureMode.nativeRetina,
          ),
        ),
      );
      await tester.pump();
      await tester.tap(
        find.byKey(
          VibeQualityPanel.retinaCaptureModeKey(VibeRetinaCaptureMode.auto),
        ),
      );
      await tester.pumpAndSettle();

      expect(slowBridge.peerOptions[kOptionVibeRetinaCaptureMode], 'auto');
      expect(find.text(VibeL10n.zhCn.qualityRetinaModeAutoHint), findsOneWidget);
    });
  });
}

class _SlowVibeQualityBridge extends _MockVibeQualityBridge {
  @override
  Future<void> setPeerOption(String name, String value) async {
    await Future<void>.delayed(const Duration(milliseconds: 5));
    await super.setPeerOption(name, value);
  }

  @override
  Future<void> setImageQuality(String value) async {
    await Future<void>.delayed(const Duration(milliseconds: 5));
    await super.setImageQuality(value);
  }

  @override
  Future<void> setCustomFps(int fps) async {
    await Future<void>.delayed(const Duration(milliseconds: 5));
    await super.setCustomFps(fps);
  }

  @override
  Future<void> changePreferCodec() async {
    await Future<void>.delayed(const Duration(milliseconds: 5));
    await super.changePreferCodec();
  }
}
