import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter_hbb/common.dart';
import 'package:flutter_hbb/common/vibe_l10n/vibe_l10n.dart';
import 'package:flutter_hbb/common/vibe_p2p_diagnostics.dart';
import 'package:flutter_hbb/models/model.dart';

/// Lifecycle phase of [VibeBenchmarkRecorder].
enum VibeBenchmarkPhase {
  idle,
  recording,
  completed,
}

/// Aggregated P50 / P95 latency summary (in milliseconds) for a single
/// Glass-to-Glass pipeline stage.
@immutable
class VibeStageLatencySummary {
  const VibeStageLatencySummary({
    required this.p50,
    required this.p95,
  });

  final double p50;
  final double p95;

  Map<String, dynamic> toJson() => <String, dynamic>{
        'p50': _round2(p50),
        'p95': _round2(p95),
      };
}

/// Strictly sanitized runtime environment metadata for an L3 benchmark report.
@immutable
class VibeBenchmarkEnvironment {
  const VibeBenchmarkEnvironment({
    required this.platform,
    required this.codec,
    required this.chroma,
  });

  final String platform;
  final String codec;
  final String chroma;

  Map<String, dynamic> toJson() => <String, dynamic>{
        'platform': sanitizeVibeBenchmarkPlatform(platform),
        'codec': sanitizeVibeBenchmarkCodec(codec),
        'chroma': sanitizeVibeBenchmarkChroma(chroma),
      };
}

/// Strictly sanitized transport & link quality summary across the benchmark window.
@immutable
class VibeBenchmarkLinkSnapshot {
  const VibeBenchmarkLinkSnapshot({
    required this.transport,
    required this.relayMode,
    required this.avgBitrateMbps,
    required this.staticAvgBitrateMbps,
    required this.motionAvgBitrateMbps,
    required this.effectiveLossPct,
    required this.rawLossPct,
    required this.fecEnabled,
    required this.fecMode,
    required this.fecRecoveredPackets,
    required this.fastInputActive,
  });

  final String transport;
  final String relayMode;
  final double avgBitrateMbps;
  final double? staticAvgBitrateMbps;
  final double? motionAvgBitrateMbps;
  final double? effectiveLossPct;
  final double? rawLossPct;
  final bool fecEnabled;
  final String fecMode;
  final int fecRecoveredPackets;
  final bool fastInputActive;

  Map<String, dynamic> toJson() => <String, dynamic>{
        'transport': sanitizeVibeBenchmarkTransport(transport),
        'relay_mode': sanitizeVibeBenchmarkRelayMode(relayMode),
        'avg_bitrate_mbps': _round2(avgBitrateMbps),
        'static_avg_bitrate_mbps': staticAvgBitrateMbps != null
            ? _round2(staticAvgBitrateMbps!)
            : null,
        'motion_avg_bitrate_mbps': motionAvgBitrateMbps != null
            ? _round2(motionAvgBitrateMbps!)
            : null,
        'effective_loss_pct':
            effectiveLossPct != null ? _round2(effectiveLossPct!) : null,
        'raw_loss_pct': rawLossPct != null ? _round2(rawLossPct!) : null,
        'fec_enabled': fecEnabled,
        'fec_mode': sanitizeVibeBenchmarkFecMode(fecMode),
        'fec_recovered_packets': fecRecoveredPackets < 0 ? 0 : fecRecoveredPackets,
        'fast_input_active': fastInputActive,
      };
}

/// 6-stage Glass-to-Glass latency breakdown (ms). Any stage not reported by
/// the peer (for example, older servers without server-side timestamps) remains
/// `null` and is never fabricated as `0`.
@immutable
class VibeBenchmarkStages {
  const VibeBenchmarkStages({
    required this.captureWaitMs,
    required this.encodeMs,
    required this.txQueueMs,
    required this.netRttMs,
    required this.decodeMs,
    required this.renderIntervalMs,
  });

  final VibeStageLatencySummary? captureWaitMs;
  final VibeStageLatencySummary? encodeMs;
  final VibeStageLatencySummary? txQueueMs;
  final VibeStageLatencySummary? netRttMs;
  final VibeStageLatencySummary? decodeMs;
  final VibeStageLatencySummary? renderIntervalMs;

  Map<String, dynamic> toJson() => <String, dynamic>{
        'capture_wait_ms': captureWaitMs?.toJson(),
        'encode_ms': encodeMs?.toJson(),
        'tx_queue_ms': txQueueMs?.toJson(),
        'net_rtt_ms': netRttMs?.toJson(),
        'decode_ms': decodeMs?.toJson(),
        'render_interval_ms': renderIntervalMs?.toJson(),
      };
}

/// Render fluidity & hitch counters aggregated across the 60-second window.
@immutable
class VibeBenchmarkFluidity {
  const VibeBenchmarkFluidity({
    required this.totalRenderFrames,
    required this.fpsAvg,
    required this.fps1PctLow,
    required this.hitchGt50ms,
    required this.hitchGt150ms,
    required this.maxFreezeMs,
    required this.droppedFrames,
    required this.idrFrames,
  });

  final int totalRenderFrames;
  final double fpsAvg;
  final double fps1PctLow;
  final int hitchGt50ms;
  final int hitchGt150ms;
  final double maxFreezeMs;
  final int droppedFrames;
  final int idrFrames;

  Map<String, dynamic> toJson() => <String, dynamic>{
        'total_render_frames': totalRenderFrames,
        'fps_avg': _round2(fpsAvg),
        'fps_1pct_low': _round2(fps1PctLow),
        'hitch_gt50ms': hitchGt50ms,
        'hitch_gt150ms': hitchGt150ms,
        'max_freeze_ms': _round2(maxFreezeMs),
        'dropped_frames': droppedFrames,
        'idr_frames': idrFrames,
      };
}

/// Optional Flutter UI frame build/raster P95 captured via
/// [SchedulerBinding.addTimingsCallback] while recording is active.
@immutable
class VibeBenchmarkUiCompositor {
  const VibeBenchmarkUiCompositor({
    required this.frameBuildP95Ms,
    required this.frameRasterP95Ms,
  });

  final double? frameBuildP95Ms;
  final double? frameRasterP95Ms;

  Map<String, dynamic> toJson() => <String, dynamic>{
        'frame_build_p95_ms':
            frameBuildP95Ms != null ? _round2(frameBuildP95Ms!) : null,
        'frame_raster_p95_ms':
            frameRasterP95Ms != null ? _round2(frameRasterP95Ms!) : null,
      };
}

/// Immutable Schema v1 L3 real-device benchmark report with strict sanitization
/// for Markdown & JSON export.
@immutable
class VibeBenchmarkReport {
  const VibeBenchmarkReport({
    this.schemaVersion = 1,
    this.layer = 'L3',
    required this.durationSec,
    required this.samplesCollected,
    required this.activeSeconds,
    required this.environment,
    required this.link,
    required this.stagesMs,
    required this.fluidity,
    required this.uiCompositor,
  });

  final int schemaVersion;
  final String layer;
  final int durationSec;
  final int samplesCollected;
  final int activeSeconds;
  final VibeBenchmarkEnvironment environment;
  final VibeBenchmarkLinkSnapshot link;
  final VibeBenchmarkStages stagesMs;
  final VibeBenchmarkFluidity fluidity;
  final VibeBenchmarkUiCompositor uiCompositor;

  Map<String, dynamic> toJsonMap() => <String, dynamic>{
        'schema_version': schemaVersion,
        'layer': layer,
        'duration_sec': durationSec,
        'samples_collected': samplesCollected,
        'active_seconds': activeSeconds,
        'environment': environment.toJson(),
        'link': link.toJson(),
        'stages_ms': stagesMs.toJson(),
        'fluidity': fluidity.toJson(),
        'ui_compositor': uiCompositor.toJson(),
      };

  String toSanitizedJsonString() {
    const encoder = JsonEncoder.withIndent('  ');
    return sanitizeVibeBenchmarkExport(encoder.convert(toJsonMap()));
  }

  String toSanitizedMarkdownCard([VibeStrings? l10n]) {
    final s = l10n ?? VibeL10n.current;
    final envJson = environment.toJson();
    final linkJson = link.toJson();
    final buf = StringBuffer();

    buf.writeln('### ${s.benchmarkCardHeader}');
    buf.writeln();
    buf.writeln(
      '- **${s.benchmarkCardLinkHeading}**: '
      '${linkJson['transport']} | '
      'relay=${linkJson['relay_mode']} | '
      '${envJson['platform']} | '
      '${envJson['codec']} ${envJson['chroma']} | '
      'avg ${_fmtNum(link.avgBitrateMbps)} Mbps'
      '${link.staticAvgBitrateMbps != null ? ' (static ${_fmtNum(link.staticAvgBitrateMbps!)})' : ''}'
      '${link.motionAvgBitrateMbps != null ? ' (motion ${_fmtNum(link.motionAvgBitrateMbps!)})' : ''}'
      ' | loss ${link.effectiveLossPct != null ? '${link.effectiveLossPct!.toStringAsFixed(1)}%' : '-'}'
      '${link.rawLossPct != null ? ' (raw ${link.rawLossPct!.toStringAsFixed(1)}%)' : ''}'
      ' | FEC=${link.fecEnabled ? linkJson['fec_mode'] : 'off'} (+${linkJson['fec_recovered_packets']} pkt)'
      ' | fast_input=${link.fastInputActive ? 'on' : 'off'}',
    );
    buf.writeln(
      '- **${s.benchmarkCardFluidityHeading}**: '
      'FPS ${_fmtNum(fluidity.fpsAvg)} avg / ${_fmtNum(fluidity.fps1PctLow)} 1% low | '
      'Hitches >50ms: ${fluidity.hitchGt50ms}, >150ms: ${fluidity.hitchGt150ms} | '
      'Max Freeze: ${_fmtNum(fluidity.maxFreezeMs)} ms | '
      'Frames: ${fluidity.totalRenderFrames} ($activeSeconds/${samplesCollected}s active) | '
      'Dropped: ${fluidity.droppedFrames} | IDR: ${fluidity.idrFrames}',
    );
    if (uiCompositor.frameBuildP95Ms != null ||
        uiCompositor.frameRasterP95Ms != null) {
      buf.writeln(
        '- **UI Compositor (P95)**: '
        'build ${uiCompositor.frameBuildP95Ms != null ? '${_fmtNum(uiCompositor.frameBuildP95Ms!)} ms' : '-'} | '
        'raster ${uiCompositor.frameRasterP95Ms != null ? '${_fmtNum(uiCompositor.frameRasterP95Ms!)} ms' : '-'}',
      );
    }
    buf.writeln();
    buf.writeln('#### ${s.benchmarkCardStagesHeading}');
    buf.writeln('| ${s.benchmarkCardStageCol} | P50 (ms) | P95 (ms) |');
    buf.writeln('|---|---:|---:|');
    _writeStageRow(buf, 'capture_wait_ms', stagesMs.captureWaitMs);
    _writeStageRow(buf, 'encode_ms', stagesMs.encodeMs);
    _writeStageRow(buf, 'tx_queue_ms', stagesMs.txQueueMs);
    _writeStageRow(buf, 'net_rtt_ms', stagesMs.netRttMs);
    _writeStageRow(buf, 'decode_ms', stagesMs.decodeMs);
    _writeStageRow(buf, 'render_interval_ms', stagesMs.renderIntervalMs);
    buf.writeln();
    buf.writeln('```json');
    buf.writeln(toSanitizedJsonString());
    buf.writeln('```');

    return sanitizeVibeBenchmarkExport(buf.toString().trimRight());
  }

  static void _writeStageRow(
    StringBuffer buf,
    String stageKey,
    VibeStageLatencySummary? summary,
  ) {
    final p50 = summary != null ? _fmtNum(summary.p50) : '-';
    final p95 = summary != null ? _fmtNum(summary.p95) : '-';
    buf.writeln('| `$stageKey` | $p50 | $p95 |');
  }
}

class _RecordedSample {
  const _RecordedSample({
    required this.captureWaitP50Ms,
    required this.captureWaitP95Ms,
    required this.encodeP50Ms,
    required this.encodeP95Ms,
    required this.txQueueP50Ms,
    required this.txQueueP95Ms,
    required this.netRttP50Ms,
    required this.netRttP95Ms,
    required this.delayMs,
    required this.decodeP50Ms,
    required this.decodeP95Ms,
    required this.renderIntervalP50Ms,
    required this.renderIntervalP95Ms,
    required this.renderIntervalP99Ms,
    required this.renderIntervalMaxMs,
    required this.renderFrames,
    required this.renderHitchGt50ms,
    required this.renderHitchGt150ms,
    required this.droppedFrames,
    required this.idrFrames,
    required this.speedBps,
    required this.effectiveLossPct,
    required this.rawLossPct,
    required this.fecRecoveredTotal,
    required this.snapFecRecovered,
    required this.fecEnabled,
    required this.fecMode,
    required this.fastInputActive,
    required this.transport,
    required this.relayMode,
    required this.codecFormat,
    required this.chroma,
  });

  final double? captureWaitP50Ms;
  final double? captureWaitP95Ms;
  final double? encodeP50Ms;
  final double? encodeP95Ms;
  final double? txQueueP50Ms;
  final double? txQueueP95Ms;
  final double? netRttP50Ms;
  final double? netRttP95Ms;
  final int? delayMs;
  final double? decodeP50Ms;
  final double? decodeP95Ms;
  final double? renderIntervalP50Ms;
  final double? renderIntervalP95Ms;
  final double? renderIntervalP99Ms;
  final double? renderIntervalMaxMs;
  final int? renderFrames;
  final int? renderHitchGt50ms;
  final int? renderHitchGt150ms;
  final int? droppedFrames;
  final int? idrFrames;
  final int? speedBps;
  final double? effectiveLossPct;
  final double? rawLossPct;
  final int? fecRecoveredTotal;
  final int snapFecRecovered;
  final bool fecEnabled;
  final String fecMode;
  final bool fastInputActive;
  final String transport;
  final String relayMode;
  final String? codecFormat;
  final String? chroma;
}

class _CappedDoubleRing {
  _CappedDoubleRing(this.capacity);

  final int capacity;
  final List<double> _values = <double>[];
  int _writeIndex = 0;

  bool get isEmpty => _values.isEmpty;

  void push(double value) {
    if (!value.isFinite || value < 0) return;
    if (_values.length < capacity) {
      _values.add(value);
    } else {
      _values[_writeIndex] = value;
      _writeIndex = (_writeIndex + 1) % capacity;
    }
  }

  List<double> sortedCopy() {
    final copy = List<double>.of(_values);
    copy.sort();
    return copy;
  }

  void clear() {
    _values.clear();
    _writeIndex = 0;
  }
}

/// Lightweight in-memory 60-second L3 real-device benchmark state machine.
///
/// Subscribes only to 1Hz periodic samples on [QualityMonitorModel] and, while
/// recording is active, pushes optional Flutter frame timings into a capped
/// O(1) ring buffer with zero per-frame `notifyListeners()`.
class VibeBenchmarkRecorder with ChangeNotifier {
  VibeBenchmarkRecorder({
    this.durationSeconds = 60,
    this.platformOverride,
  }) : assert(durationSeconds > 0);

  static const int kMaxUiTimingSamples = 7200;

  final int durationSeconds;
  final String? platformOverride;

  VibeBenchmarkPhase _phase = VibeBenchmarkPhase.idle;
  int _elapsedSeconds = 0;
  VibeBenchmarkReport? _report;
  bool _disposed = false;

  QualityMonitorModel? _qualityMonitorModel;
  VibeP2pDiagnosticsSnapshot Function()? _snapshotProvider;
  String Function()? _transportLabelProvider;
  Timer? _countdownTimer;
  bool _uiTimingsAttached = false;

  final List<_RecordedSample> _samples = <_RecordedSample>[];
  final _CappedDoubleRing _uiBuildMsRing =
      _CappedDoubleRing(kMaxUiTimingSamples);
  final _CappedDoubleRing _uiRasterMsRing =
      _CappedDoubleRing(kMaxUiTimingSamples);

  int? _baselineFecRecoveredTotal;
  int _baselineSnapFecRecovered = 0;
  String _initialTransport = '-';
  String _initialRelayMode = 'none';
  String? _initialCodec;
  String? _initialChroma;
  bool _initialFecEnabled = false;
  String _initialFecMode = 'off';
  bool _initialFastInputActive = false;

  VibeBenchmarkPhase get phase => _phase;
  bool get isIdle => _phase == VibeBenchmarkPhase.idle;
  bool get isRecording => _phase == VibeBenchmarkPhase.recording;
  bool get isCompleted => _phase == VibeBenchmarkPhase.completed;
  int get elapsedSeconds => _elapsedSeconds;
  int get remainingSeconds =>
      math.max(0, durationSeconds - _elapsedSeconds);
  double get progress =>
      durationSeconds <= 0 ? 0.0 : (_elapsedSeconds / durationSeconds).clamp(0.0, 1.0);
  int get samplesCollected => _samples.length;
  VibeBenchmarkReport? get report => _report;

  /// Begins a fresh benchmark recording window.
  void start({
    required QualityMonitorModel qualityMonitorModel,
    required VibeP2pDiagnosticsSnapshot Function() snapshotProvider,
    required String Function() transportLabelProvider,
    bool attachUiTimings = true,
  }) {
    if (_disposed) return;
    _detachActiveResources();
    _clearBuffers();

    _qualityMonitorModel = qualityMonitorModel;
    _snapshotProvider = snapshotProvider;
    _transportLabelProvider = transportLabelProvider;

    final initialSnap = _safeReadSnapshot();
    final initialData = qualityMonitorModel.data;
    _baselineFecRecoveredTotal = initialData.fecRecoveredTotal;
    _baselineSnapFecRecovered = initialSnap.fecRecoveredPackets;
    _initialTransport = _safeReadTransportLabel(initialSnap);
    _initialRelayMode = _resolveRelayMode(initialSnap, initialData);
    _initialCodec = initialData.codecFormat;
    _initialChroma = initialData.chroma;
    _initialFecEnabled = initialSnap.fecEnabled;
    _initialFecMode = initialSnap.fecMode;
    _initialFastInputActive = initialSnap.fastInputActive;

    _phase = VibeBenchmarkPhase.recording;
    _elapsedSeconds = 0;
    _report = null;

    qualityMonitorModel.addPeriodicSampleListener(_onPeriodicSample);
    if (attachUiTimings) {
      _attachUiTimings();
    }
    _countdownTimer = Timer.periodic(
      const Duration(seconds: 1),
      _onCountdownTick,
    );
    _safeNotifyListeners();
  }

  /// Aborts an active recording, detaches all listeners/timers, and returns to
  /// [VibeBenchmarkPhase.idle]. Safe to call multiple times or after dispose.
  void cancel() {
    _detachActiveResources();
    _clearBuffers();
    _elapsedSeconds = 0;
    _report = null;
    if (_phase != VibeBenchmarkPhase.idle) {
      _phase = VibeBenchmarkPhase.idle;
      _safeNotifyListeners();
    }
  }

  /// Clears any completed report or active recording back to [VibeBenchmarkPhase.idle].
  void reset() {
    final hadState = _phase != VibeBenchmarkPhase.idle ||
        _report != null ||
        _elapsedSeconds != 0;
    _detachActiveResources();
    _clearBuffers();
    _elapsedSeconds = 0;
    _report = null;
    _phase = VibeBenchmarkPhase.idle;
    if (hadState) {
      _safeNotifyListeners();
    }
  }

  @override
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _detachActiveResources();
    _clearBuffers();
    super.dispose();
  }

  void _onCountdownTick(Timer timer) {
    if (_disposed || _phase != VibeBenchmarkPhase.recording) {
      timer.cancel();
      return;
    }
    _elapsedSeconds += 1;
    if (_elapsedSeconds >= durationSeconds) {
      _finish();
    } else {
      _safeNotifyListeners();
    }
  }

  void _onPeriodicSample(QualityMonitorData data) {
    if (_disposed || _phase != VibeBenchmarkPhase.recording) return;
    // Bound sample memory even under unexpected burst delivery.
    if (_samples.length >= durationSeconds + 15) return;

    final snap = _safeReadSnapshot();
    final transport = _safeReadTransportLabel(snap);
    final relayMode = _resolveRelayMode(snap, data);

    _samples.add(
      _RecordedSample(
        captureWaitP50Ms: data.captureWaitP50Ms,
        captureWaitP95Ms: data.captureWaitP95Ms,
        encodeP50Ms: data.encodeP50Ms,
        encodeP95Ms: data.encodeP95Ms,
        txQueueP50Ms: data.txQueueP50Ms,
        txQueueP95Ms: data.txQueueP95Ms,
        netRttP50Ms: data.netRttP50Ms,
        netRttP95Ms: data.netRttP95Ms,
        delayMs: data.delayMs,
        decodeP50Ms: data.decodeP50Ms,
        decodeP95Ms: data.decodeP95Ms,
        renderIntervalP50Ms: data.renderIntervalP50Ms,
        renderIntervalP95Ms: data.renderIntervalP95Ms,
        renderIntervalP99Ms: data.renderIntervalP99Ms,
        renderIntervalMaxMs: data.renderIntervalMaxMs,
        renderFrames: data.renderFrames,
        renderHitchGt50ms: data.renderHitchGt50ms,
        renderHitchGt150ms: data.renderHitchGt150ms,
        droppedFrames: data.droppedFrames,
        idrFrames: data.idrFrames,
        speedBps: data.speedBps,
        effectiveLossPct: data.packetLossPct ?? snap.effectiveLossPct,
        rawLossPct: snap.rawLossPct,
        fecRecoveredTotal: data.fecRecoveredTotal,
        snapFecRecovered: snap.fecRecoveredPackets,
        fecEnabled: snap.fecEnabled,
        fecMode: snap.fecMode,
        fastInputActive: snap.fastInputActive,
        transport: transport,
        relayMode: relayMode,
        codecFormat: data.codecFormat,
        chroma: data.chroma,
      ),
    );
  }

  /// Strictly O(1) per-frame timing push — NEVER calls `notifyListeners()`.
  void _onFrameTimings(List<FrameTiming> timings) {
    if (_disposed || _phase != VibeBenchmarkPhase.recording) return;
    for (final timing in timings) {
      final buildMs = timing.buildDuration.inMicroseconds / 1000.0;
      final rasterMs = timing.rasterDuration.inMicroseconds / 1000.0;
      _uiBuildMsRing.push(buildMs);
      _uiRasterMsRing.push(rasterMs);
    }
  }

  void _finish() {
    final finalSnap = _safeReadSnapshot();
    final finalTransport = _safeReadTransportLabel(finalSnap);
    final finalData = _qualityMonitorModel?.data;
    final builtReport = _buildReport(
      finalSnap: finalSnap,
      finalTransport: finalTransport,
      finalData: finalData,
    );

    _detachActiveResources();
    _clearBuffers();
    _report = builtReport;
    _phase = VibeBenchmarkPhase.completed;
    _safeNotifyListeners();
  }

  VibeBenchmarkReport _buildReport({
    required VibeP2pDiagnosticsSnapshot finalSnap,
    required String finalTransport,
    required QualityMonitorData? finalData,
  }) {
    final capP50 = <double>[];
    final capP95 = <double>[];
    final encP50 = <double>[];
    final encP95 = <double>[];
    final txqP50 = <double>[];
    final txqP95 = <double>[];
    final rttP50 = <double>[];
    final rttP95 = <double>[];
    final decP50 = <double>[];
    final decP95 = <double>[];
    final rndP50 = <double>[];
    final rndP95 = <double>[];

    var totalRenderFrames = 0;
    var activeSeconds = 0;
    var hitchGt50 = 0;
    var hitchGt150 = 0;
    var maxFreezeMs = 0.0;
    var droppedFrames = 0;
    var idrFrames = 0;

    final activeP99Intervals = <double>[];
    final activeRenderFrames = <double>[];

    final allBitrates = <double>[];
    final staticBitrates = <double>[];
    final motionBitrates = <double>[];
    final effLosses = <double>[];
    final rawLosses = <double>[];

    int? firstFecTotal;
    int? lastFecTotal;
    var lastSnapFec = _baselineSnapFecRecovered;
    var fecEnabled = _initialFecEnabled || finalSnap.fecEnabled;
    var fecMode = _initialFecMode;
    var fastInputActive = _initialFastInputActive || finalSnap.fastInputActive;
    var latestTransport = _initialTransport;
    var latestRelayMode = _initialRelayMode;
    String? latestCodec = _initialCodec;
    String? latestChroma = _initialChroma;

    for (final s in _samples) {
      if (s.captureWaitP50Ms != null) capP50.add(s.captureWaitP50Ms!);
      if (s.captureWaitP95Ms != null) capP95.add(s.captureWaitP95Ms!);
      if (s.encodeP50Ms != null) encP50.add(s.encodeP50Ms!);
      if (s.encodeP95Ms != null) encP95.add(s.encodeP95Ms!);
      if (s.txQueueP50Ms != null) txqP50.add(s.txQueueP50Ms!);
      if (s.txQueueP95Ms != null) txqP95.add(s.txQueueP95Ms!);

      final effectiveRttP50 = s.netRttP50Ms ?? s.delayMs?.toDouble();
      final effectiveRttP95 = s.netRttP95Ms ?? s.delayMs?.toDouble();
      if (effectiveRttP50 != null && effectiveRttP50 >= 0) {
        rttP50.add(effectiveRttP50);
      }
      if (effectiveRttP95 != null && effectiveRttP95 >= 0) {
        rttP95.add(effectiveRttP95);
      }

      if (s.decodeP50Ms != null) decP50.add(s.decodeP50Ms!);
      if (s.decodeP95Ms != null) decP95.add(s.decodeP95Ms!);
      if (s.renderIntervalP50Ms != null) rndP50.add(s.renderIntervalP50Ms!);
      if (s.renderIntervalP95Ms != null) rndP95.add(s.renderIntervalP95Ms!);

      final frames = s.renderFrames ?? 0;
      totalRenderFrames += frames;
      if (frames > 0) {
        activeSeconds += 1;
        activeRenderFrames.add(frames.toDouble());
        final p99 = s.renderIntervalP99Ms;
        if (p99 != null && p99.isFinite && p99 > 0) {
          activeP99Intervals.add(p99);
        }
      }
      hitchGt50 += s.renderHitchGt50ms ?? 0;
      hitchGt150 += s.renderHitchGt150ms ?? 0;
      if (s.renderIntervalMaxMs != null &&
          s.renderIntervalMaxMs! > maxFreezeMs) {
        maxFreezeMs = s.renderIntervalMaxMs!;
      }
      droppedFrames += s.droppedFrames ?? 0;
      idrFrames += s.idrFrames ?? 0;

      if (s.speedBps != null && s.speedBps! >= 0) {
        final mbps = s.speedBps! * 8.0 / 1000000.0;
        allBitrates.add(mbps);
        if (frames <= 1) {
          staticBitrates.add(mbps);
        } else {
          motionBitrates.add(mbps);
        }
      }
      if (s.effectiveLossPct != null &&
          s.effectiveLossPct!.isFinite &&
          s.effectiveLossPct! >= 0) {
        effLosses.add(s.effectiveLossPct!);
      }
      if (s.rawLossPct != null &&
          s.rawLossPct!.isFinite &&
          s.rawLossPct! >= 0) {
        rawLosses.add(s.rawLossPct!);
      }
      if (s.fecRecoveredTotal != null) {
        firstFecTotal ??= s.fecRecoveredTotal;
        lastFecTotal = s.fecRecoveredTotal;
      }
      lastSnapFec = s.snapFecRecovered;
      if (s.fecEnabled) fecEnabled = true;
      if (s.fecMode.trim().isNotEmpty && s.fecMode.trim().toLowerCase() != 'off') {
        fecMode = s.fecMode;
      }
      if (s.fastInputActive) fastInputActive = true;
      if (s.transport != '-') latestTransport = s.transport;
      if (s.relayMode.isNotEmpty) latestRelayMode = s.relayMode;
      if (s.codecFormat != null && s.codecFormat!.trim().isNotEmpty) {
        latestCodec = s.codecFormat;
      }
      if (s.chroma != null && s.chroma!.trim().isNotEmpty) {
        latestChroma = s.chroma;
      }
    }

    if (finalTransport != '-') {
      latestTransport = finalTransport;
    }
    if (finalSnap.fecMode.trim().isNotEmpty &&
        (fecMode.trim().isEmpty || fecMode.trim().toLowerCase() == 'off')) {
      fecMode = finalSnap.fecMode;
    }
    if (finalData != null) {
      if ((latestCodec == null || latestCodec.trim().isEmpty) &&
          finalData.codecFormat != null) {
        latestCodec = finalData.codecFormat;
      }
      if ((latestChroma == null || latestChroma.trim().isEmpty) &&
          finalData.chroma != null) {
        latestChroma = finalData.chroma;
      }
      if (latestRelayMode == 'none' && finalData.activeRelayMode.isNotEmpty) {
        latestRelayMode = finalData.activeRelayMode;
      }
    }

    final fpsAvg = activeSeconds > 0 ? totalRenderFrames / activeSeconds : 0.0;
    double fps1PctLow = 0.0;
    if (activeP99Intervals.isNotEmpty) {
      activeP99Intervals.sort();
      final worstP99Ms = _percentile(activeP99Intervals, 0.95);
      if (worstP99Ms > 0) {
        fps1PctLow = math.min(fpsAvg, 1000.0 / worstP99Ms);
      }
    } else if (activeRenderFrames.isNotEmpty) {
      activeRenderFrames.sort();
      fps1PctLow = math.min(fpsAvg, _percentile(activeRenderFrames, 0.01));
    }

    final int fecDelta;
    if (_baselineFecRecoveredTotal != null && lastFecTotal != null) {
      fecDelta = math.max(0, lastFecTotal - _baselineFecRecoveredTotal!);
    } else if (firstFecTotal != null && lastFecTotal != null) {
      fecDelta = math.max(0, lastFecTotal - firstFecTotal);
    } else {
      fecDelta = math.max(
        0,
        math.max(lastSnapFec, finalSnap.fecRecoveredPackets) -
            _baselineSnapFecRecovered,
      );
    }

    final uiBuildSorted = _uiBuildMsRing.sortedCopy();
    final uiRasterSorted = _uiRasterMsRing.sortedCopy();

    final platform = platformOverride ??
        (isMacOS ? 'macos' : (isIOS ? 'ios' : (isAndroid ? 'android' : 'other')));

    return VibeBenchmarkReport(
      durationSec: durationSeconds,
      samplesCollected: _samples.length,
      activeSeconds: activeSeconds,
      environment: VibeBenchmarkEnvironment(
        platform: sanitizeVibeBenchmarkPlatform(platform),
        codec: sanitizeVibeBenchmarkCodec(latestCodec),
        chroma: sanitizeVibeBenchmarkChroma(latestChroma),
      ),
      link: VibeBenchmarkLinkSnapshot(
        transport: sanitizeVibeBenchmarkTransport(latestTransport),
        relayMode: sanitizeVibeBenchmarkRelayMode(latestRelayMode),
        avgBitrateMbps: _mean(allBitrates) ?? 0.0,
        staticAvgBitrateMbps: _mean(staticBitrates),
        motionAvgBitrateMbps: _mean(motionBitrates),
        effectiveLossPct: _mean(effLosses),
        rawLossPct: _mean(rawLosses),
        fecEnabled: fecEnabled,
        fecMode: sanitizeVibeBenchmarkFecMode(fecMode),
        fecRecoveredPackets: fecDelta,
        fastInputActive: fastInputActive,
      ),
      stagesMs: VibeBenchmarkStages(
        captureWaitMs: _aggregateStage(capP50, capP95),
        encodeMs: _aggregateStage(encP50, encP95),
        txQueueMs: _aggregateStage(txqP50, txqP95),
        netRttMs: _aggregateStage(rttP50, rttP95),
        decodeMs: _aggregateStage(decP50, decP95),
        renderIntervalMs: _aggregateStage(rndP50, rndP95),
      ),
      fluidity: VibeBenchmarkFluidity(
        totalRenderFrames: totalRenderFrames,
        fpsAvg: fpsAvg,
        fps1PctLow: fps1PctLow,
        hitchGt50ms: hitchGt50,
        hitchGt150ms: hitchGt150,
        maxFreezeMs: maxFreezeMs,
        droppedFrames: droppedFrames,
        idrFrames: idrFrames,
      ),
      uiCompositor: VibeBenchmarkUiCompositor(
        frameBuildP95Ms:
            uiBuildSorted.isNotEmpty ? _percentile(uiBuildSorted, 0.95) : null,
        frameRasterP95Ms: uiRasterSorted.isNotEmpty
            ? _percentile(uiRasterSorted, 0.95)
            : null,
      ),
    );
  }

  VibeP2pDiagnosticsSnapshot _safeReadSnapshot() {
    try {
      return _snapshotProvider?.call() ?? VibeP2pDiagnosticsSnapshot.empty;
    } catch (_) {
      return VibeP2pDiagnosticsSnapshot.empty;
    }
  }

  String _safeReadTransportLabel(VibeP2pDiagnosticsSnapshot snap) {
    try {
      final raw = _transportLabelProvider?.call();
      final sanitized = sanitizeVibeBenchmarkTransport(raw);
      if (sanitized != '-') return sanitized;
    } catch (_) {
      // Fall through to snapshot transport.
    }
    return sanitizeVibeBenchmarkTransport(snap.activeTransport);
  }

  String _resolveRelayMode(
    VibeP2pDiagnosticsSnapshot snap,
    QualityMonitorData data,
  ) {
    final fromData = sanitizeVibeBenchmarkRelayMode(data.activeRelayMode);
    if (fromData != 'none') return fromData;
    return sanitizeVibeBenchmarkRelayMode(snap.activeRelayMode);
  }

  void _attachUiTimings() {
    if (_uiTimingsAttached) return;
    try {
      SchedulerBinding.instance.addTimingsCallback(_onFrameTimings);
      _uiTimingsAttached = true;
    } catch (_) {
      // Safe no-op in pure unit tests without a Flutter binding.
      _uiTimingsAttached = false;
    }
  }

  void _detachUiTimings() {
    if (!_uiTimingsAttached) return;
    _uiTimingsAttached = false;
    try {
      SchedulerBinding.instance.removeTimingsCallback(_onFrameTimings);
    } catch (_) {
      // Safe no-op if binding is torn down.
    }
  }

  void _detachActiveResources() {
    _countdownTimer?.cancel();
    _countdownTimer = null;
    _qualityMonitorModel?.removePeriodicSampleListener(_onPeriodicSample);
    _qualityMonitorModel = null;
    _snapshotProvider = null;
    _transportLabelProvider = null;
    _detachUiTimings();
  }

  void _clearBuffers() {
    _samples.clear();
    _uiBuildMsRing.clear();
    _uiRasterMsRing.clear();
  }

  void _safeNotifyListeners() {
    if (!_disposed) {
      notifyListeners();
    }
  }
}

// ---------------------------------------------------------------------------
// Statistical Helpers
// ---------------------------------------------------------------------------

VibeStageLatencySummary? _aggregateStage(
  List<double> p50Samples,
  List<double> p95Samples,
) {
  if (p50Samples.isEmpty && p95Samples.isEmpty) {
    return null;
  }
  final sortedP50 = List<double>.of(p50Samples)..sort();
  final sortedP95 = List<double>.of(p95Samples)..sort();
  final double aggP50 = sortedP50.isNotEmpty
      ? _percentile(sortedP50, 0.50)
      : _percentile(sortedP95, 0.50);
  final double aggP95 = sortedP95.isNotEmpty
      ? _percentile(sortedP95, 0.95)
      : _percentile(sortedP50, 0.95);
  return VibeStageLatencySummary(p50: aggP50, p95: aggP95);
}

double _percentile(List<double> sorted, double quantile) {
  if (sorted.isEmpty) return 0.0;
  if (sorted.length == 1) return sorted.first;
  final q = quantile.clamp(0.0, 1.0);
  final pos = q * (sorted.length - 1);
  final lo = pos.floor();
  final hi = pos.ceil();
  if (lo == hi) return sorted[lo];
  final frac = pos - lo;
  return sorted[lo] + (sorted[hi] - sorted[lo]) * frac;
}

double? _mean(List<double> values) {
  if (values.isEmpty) return null;
  var sum = 0.0;
  for (final v in values) {
    sum += v;
  }
  return sum / values.length;
}

double _round2(double value) {
  if (!value.isFinite) return 0.0;
  return (value * 100.0).roundToDouble() / 100.0;
}

String _fmtNum(double value) => _round2(value).toStringAsFixed(2);

// ---------------------------------------------------------------------------
// Strict Allowlist & Export Sanitizers (Zero IP / Peer ID / Domain / Path)
// ---------------------------------------------------------------------------

final RegExp _fecRatioPattern = RegExp(r'^\d{1,2}:\d{1,2}$');

/// Strictly maps any transport string to a canonical allowlisted label.
/// Unrecognized or hostile inputs always collapse to `'-'`.
String sanitizeVibeBenchmarkTransport(String? raw) {
  final trimmed = raw?.trim() ?? '';
  if (trimmed.isEmpty) return '-';

  // Localized HUD relay labels map safely back to canonical transport labels.
  if (trimmed == VibeL10n.zhCn.hudRelayBackup ||
      trimmed == VibeL10n.en.hudRelayBackup ||
      trimmed == VibeL10n.zhCn.hudRelayUpgrading ||
      trimmed == VibeL10n.en.hudRelayUpgrading) {
    return 'Relay';
  }
  if (trimmed == VibeL10n.zhCn.hudTailscalePeerRelay ||
      trimmed == VibeL10n.en.hudTailscalePeerRelay) {
    return 'Tailscale · PeerRelay';
  }

  switch (trimmed.toLowerCase()) {
    case 'p2p · tailscale':
    case 'p2p/ts':
      return 'P2P · Tailscale';
    case 'p2p/ts-relay':
    case 'tailscale · peerrelay':
      return 'Tailscale · PeerRelay';
    case 'ts/derp':
    case 'tailscale · derp':
      return 'Tailscale · DERP';
    case 'p2p · lan':
    case 'p2p/lan':
    case 'lan':
      return 'P2P · LAN';
    case 'p2p · udp':
    case 'p2p/udp':
    case 'udp':
      return 'P2P · UDP';
    case 'p2p · ipv6':
    case 'p2p/ipv6':
    case 'webrtc/ipv6':
    case 'ipv6':
      return 'P2P · IPv6';
    case 'p2p · upnp':
    case 'p2p/upnp':
    case 'upnp':
      return 'P2P · UPnP';
    case 'p2p · webrtc':
    case 'p2p/webrtc':
    case 'webrtc':
      return 'P2P · WebRTC';
    case 'p2p':
      return 'P2P';
    case 'relay':
    case 'relay · default':
    case 'relay · backup':
      return 'Relay';
    case 'wss':
    case 'ws':
    case 'websocket':
      return 'WSS';
    default:
      return '-';
  }
}

/// Strictly allowlists relay mode tokens (`none` / `default` / `backup`).
String sanitizeVibeBenchmarkRelayMode(String? raw) {
  switch ((raw ?? '').trim().toLowerCase()) {
    case 'default':
      return 'default';
    case 'backup':
      return 'backup';
    case 'none':
    default:
      return 'none';
  }
}

/// Strictly allowlists codec tokens so no unexpected text ever enters exports.
String sanitizeVibeBenchmarkCodec(String? raw) {
  final normalized = (raw ?? '').trim().toUpperCase();
  switch (normalized) {
    case 'H265':
    case 'H.265':
    case 'HEVC':
    case 'H265_VT':
      return 'H265';
    case 'H264':
    case 'H.264':
    case 'AVC':
    case 'H264_VT':
      return 'H264';
    case 'VP9':
      return 'VP9';
    case 'VP8':
      return 'VP8';
    case 'AV1':
      return 'AV1';
    default:
      return '-';
  }
}

/// Strictly allowlists chroma subsampling tokens.
String sanitizeVibeBenchmarkChroma(String? raw) {
  final normalized = (raw ?? '').trim().toLowerCase();
  switch (normalized) {
    case '4:2:0':
    case 'i420':
    case 'yuv420':
    case 'nv12':
      return '4:2:0';
    case '4:4:4':
    case 'i444':
    case 'yuv444':
      return '4:4:4';
    case '4:2:2':
    case 'i422':
    case 'yuv422':
      return '4:2:2';
    default:
      return '-';
  }
}

/// Strictly allowlists FEC mode tokens (`off`, `bypass`, or `N:K` ratio).
String sanitizeVibeBenchmarkFecMode(String? raw) {
  final normalized = (raw ?? '').trim().toLowerCase();
  if (normalized == 'bypass') return 'bypass';
  if (_fecRatioPattern.hasMatch(normalized)) return normalized;
  return 'off';
}

/// Strictly allowlists platform identifiers.
String sanitizeVibeBenchmarkPlatform(String? raw) {
  switch ((raw ?? '').trim().toLowerCase()) {
    case 'macos':
      return 'macos';
    case 'ios':
      return 'ios';
    case 'android':
      return 'android';
    default:
      return 'other';
  }
}

final RegExp _benchIpv4OrMaskedPattern = RegExp(
  r'(?<![0-9.*])(?:\d{1,3}|\*)\.(?:\d{1,3}|\*)\.(?:\d{1,3}|\*)\.(?:\d{1,3}|\*)(?![0-9.*])',
);
final RegExp _benchUrlPattern = RegExp(
  r'\b(?:https?|wss?|ftp)://[^\s"\x27<>]+',
  caseSensitive: false,
);
final RegExp _benchDomainPattern = RegExp(
  r'\b(?:[A-Za-z0-9](?:[A-Za-z0-9-]{0,61}[A-Za-z0-9])?\.)+'
  r'(?:com|net|org|io|cn|dev|app|cloud|local|lan|internal|xyz|me|co|edu|gov|tv|cc|top|tech|site|online|store|info|biz|ai)\b',
  caseSensitive: false,
);
final RegExp _benchUnixPathPattern = RegExp(
  r'(?:/(?:Users|home|var|opt|tmp|etc|private|Volumes)/[^\s"\x27,;|`]+)',
);
final RegExp _benchWinPathPattern = RegExp(
  r'\b[A-Za-z]:\\[^\s"\x27,;|`]+',
);
final RegExp _benchMaskedPeerIdPattern = RegExp(
  r'\b\d{2,4}\*{2,6}\d{2,4}\b',
);
final RegExp _benchLongPeerIdPattern = RegExp(
  r'\b\d{7,15}\b',
);

/// Defense-in-depth sanitizer for exported L3 benchmark Markdown & JSON cards.
/// Guarantees zero IPv4/IPv6 addresses (not even masked), zero Peer IDs (not
/// even masked), zero domains/URLs, zero local file paths, and zero credentials.
String sanitizeVibeBenchmarkExport(String input) {
  if (input.isEmpty) return input;
  var out = sanitizeVibeDiagnosticText(input);
  out = out.replaceAll(_benchIpv4OrMaskedPattern, '[REDACTED_IP]');
  out = out.replaceAll(_benchUrlPattern, '[REDACTED_HOST]');
  out = out.replaceAll(_benchDomainPattern, '[REDACTED_HOST]');
  out = out.replaceAll(_benchUnixPathPattern, '[REDACTED_PATH]');
  out = out.replaceAll(_benchWinPathPattern, '[REDACTED_PATH]');
  out = out.replaceAll(_benchMaskedPeerIdPattern, '[REDACTED_ID]');
  out = out.replaceAll(_benchLongPeerIdPattern, '[REDACTED_ID]');
  return out;
}
