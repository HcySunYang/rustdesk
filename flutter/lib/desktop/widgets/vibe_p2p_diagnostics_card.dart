import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_hbb/common/vibe_benchmark_recorder.dart';
import 'package:flutter_hbb/common/vibe_glass/vibe_glass_theme.dart';
import 'package:flutter_hbb/common/vibe_glass/vibe_glass_widgets.dart';
import 'package:flutter_hbb/common/vibe_l10n/vibe_l10n.dart';
import 'package:flutter_hbb/common/vibe_p2p_diagnostics.dart';
import 'package:flutter_hbb/common/vibe_quality.dart';
import 'package:flutter_hbb/models/model.dart';

/// Build-time flag enabling the hidden L3 60-second anti-regression benchmark
/// section inside [VibeP2pDiagnosticsCard] on release builds.
const bool kVibeDevBenchmarkEnv = bool.fromEnvironment('VIBE_DEV_BENCHMARK');

/// Resolves whether the developer-only L3 60-second benchmark section should
/// be revealed inside [VibeP2pDiagnosticsCard].
///
/// Hidden by default in production release builds; revealed in debug builds,
/// when `-DVIBE_DEV_BENCHMARK=true` is set, or when the user holds the Option
/// key while opening the Connection Status popover from [VibeNetworkHud].
bool shouldShowVibeDeveloperBenchmark({
  bool optionKeyPressed = false,
  bool forceEnabled = false,
  bool debugMode = kDebugMode,
}) {
  return forceEnabled || debugMode || kVibeDevBenchmarkEnv || optionKeyPressed;
}

/// Floating Liquid Glass Connection Status popover card rendered below the top
/// display tab bar when the user clicks [VibeNetworkHud].
///
/// Shows end-user-relevant connection metrics and controls on screen while
/// preserving the full sanitized diagnostic report inside "Copy Support Report"
/// and keeping the L3 60-second benchmark gated behind [showDeveloperBenchmark].
///
/// Deliberately uses zero per-frame blur layers over the 60/120fps remote
/// canvas while matching `VibeGlassTheme` Light and Dark palettes.
class VibeP2pDiagnosticsCard extends StatefulWidget {
  const VibeP2pDiagnosticsCard({
    super.key,
    required this.snapshot,
    required this.qualityMonitorModel,
    required this.currentlyDirect,
    required this.onClose,
    this.isRetrying = false,
    this.onManualRetry,
    this.onToggleTempForceRelay,
    this.onQuickSwitchRelay,
    this.onCopyReport,
    this.benchmarkRecorder,
    this.onStartBenchmark,
    this.onCopyBenchmarkReport,
    this.showDeveloperBenchmark = false,
    this.isNativeMetalActive,
    this.isGpuTextureActive,
  });

  final VibeP2pDiagnosticsSnapshot snapshot;
  final QualityMonitorModel qualityMonitorModel;
  final bool? currentlyDirect;
  final bool isRetrying;
  final VoidCallback onClose;
  final Future<void> Function()? onManualRetry;
  final Future<void> Function(bool enabled)? onToggleTempForceRelay;
  final Future<void> Function()? onQuickSwitchRelay;
  final Future<void> Function(String sanitizedReport)? onCopyReport;
  final VibeBenchmarkRecorder? benchmarkRecorder;
  final VoidCallback? onStartBenchmark;
  final Future<void> Function(String card)? onCopyBenchmarkReport;
  final bool showDeveloperBenchmark;
  final bool? isNativeMetalActive;
  final bool? isGpuTextureActive;

  static const Key cardKey = Key('vibe_p2p_diag_card');
  static const Key closeButtonKey = Key('vibe_p2p_diag_close');
  static const Key transportBadgeKey = Key('vibe_p2p_diag_transport_badge');
  static const Key unreachableStripKey = Key('vibe_p2p_diag_unreachable_strip');
  static const Key qosAlertStripKey = Key('vibe_p2p_diag_qos_strip');
  static const Key qosSwitchRelayButtonKey = Key('vibe_p2p_diag_qos_switch');
  static const Key telemetryGridKey = Key('vibe_p2p_diag_telemetry');
  static const Key retryButtonKey = Key('vibe_p2p_diag_retry_btn');
  static const Key tempForceRelaySwitchKey =
      Key('vibe_p2p_diag_temp_force_relay');
  static const Key copyReportButtonKey = Key('vibe_p2p_diag_copy_report');
  static const Key benchmarkSectionKey = Key('vibe_p2p_diag_benchmark_section');
  static const Key benchmarkStartButtonKey =
      Key('vibe_p2p_diag_benchmark_start');
  static const Key benchmarkCancelButtonKey =
      Key('vibe_p2p_diag_benchmark_cancel');
  static const Key benchmarkCopyButtonKey = Key('vibe_p2p_diag_benchmark_copy');

  @override
  State<VibeP2pDiagnosticsCard> createState() => _VibeP2pDiagnosticsCardState();
}

class _VibeP2pDiagnosticsCardState extends State<VibeP2pDiagnosticsCard> {
  bool _copied = false;
  bool _benchmarkCopied = false;
  bool _togglingForceRelay = false;
  bool _switchingRelay = false;
  Timer? _copiedResetTimer;
  Timer? _benchmarkCopiedResetTimer;
  late VibeP2pDiagnosticsSnapshot _latestSnapshot;
  String _latestTransportLabel = '-';

  @override
  void initState() {
    super.initState();
    _latestSnapshot = widget.snapshot;
  }

  @override
  void didUpdateWidget(covariant VibeP2pDiagnosticsCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    _latestSnapshot = widget.snapshot;
  }

  @override
  void dispose() {
    _copiedResetTimer?.cancel();
    _benchmarkCopiedResetTimer?.cancel();
    super.dispose();
  }

  void _handleStartBenchmark(String internalTransportLabel) {
    _latestSnapshot = widget.snapshot;
    _latestTransportLabel = internalTransportLabel;
    if (widget.onStartBenchmark != null) {
      widget.onStartBenchmark!();
      return;
    }
    widget.benchmarkRecorder?.start(
      qualityMonitorModel: widget.qualityMonitorModel,
      snapshotProvider: () => _latestSnapshot,
      transportLabelProvider: () => _latestTransportLabel,
    );
  }

  Future<void> _handleCopyBenchmarkReport(
    VibeStrings l10n,
    VibeBenchmarkReport report,
  ) async {
    final card = report.toSanitizedMarkdownCard(l10n);
    if (widget.onCopyBenchmarkReport != null) {
      await widget.onCopyBenchmarkReport!(card);
    } else {
      await Clipboard.setData(ClipboardData(text: card));
    }
    if (!mounted) return;
    setState(() => _benchmarkCopied = true);
    _benchmarkCopiedResetTimer?.cancel();
    _benchmarkCopiedResetTimer = Timer(const Duration(seconds: 2), () {
      if (mounted) setState(() => _benchmarkCopied = false);
    });
  }

  Future<void> _handleCopyReport(
    VibeStrings l10n,
    String internalTransportLabel,
  ) async {
    final report = formatVibeSanitizedDiagnosticReport(
      snapshot: widget.snapshot,
      telemetry: widget.qualityMonitorModel.data,
      transportLabel: internalTransportLabel,
      l10n: l10n,
      isNativeMetalActive: widget.isNativeMetalActive,
      isGpuTextureActive: widget.isGpuTextureActive,
    );
    if (widget.onCopyReport != null) {
      await widget.onCopyReport!(report);
    } else {
      await Clipboard.setData(ClipboardData(text: report));
    }
    if (!mounted) return;
    setState(() => _copied = true);
    _copiedResetTimer?.cancel();
    _copiedResetTimer = Timer(const Duration(seconds: 2), () {
      if (mounted) setState(() => _copied = false);
    });
  }

  Future<void> _handleTempForceRelay(bool enabled) async {
    if (_togglingForceRelay || widget.onToggleTempForceRelay == null) return;
    setState(() => _togglingForceRelay = true);
    try {
      await widget.onToggleTempForceRelay!(enabled);
    } finally {
      if (mounted) setState(() => _togglingForceRelay = false);
    }
  }

  Future<void> _handleQuickSwitchRelay() async {
    if (_switchingRelay) return;
    final handler = widget.onQuickSwitchRelay ??
        (widget.onToggleTempForceRelay != null
            ? () => widget.onToggleTempForceRelay!(true)
            : null);
    if (handler == null) return;
    setState(() => _switchingRelay = true);
    try {
      await handler();
    } finally {
      if (mounted) setState(() => _switchingRelay = false);
    }
  }

  String _resolveInternalTransportLabel(VibeStrings l10n) {
    final hudLabel = widget.qualityMonitorModel.hudTransportLabel(l10n);
    if (hudLabel != '-') return hudLabel;
    final snapTransport = widget.snapshot.activeTransport.trim();
    if (snapTransport.isNotEmpty) {
      final normalized = snapTransport.toLowerCase();
      final effectiveDirect =
          (normalized.startsWith('p2p/') && normalized != 'p2p/ts-relay')
              ? true
              : widget.currentlyDirect;
      return resolveHudTransportLabel(
        direct: effectiveDirect,
        streamType: snapTransport,
        isP2pUpgrading: widget.qualityMonitorModel.isP2pUpgrading,
        activeRelayMode: widget.snapshot.activeRelayMode,
        l10n: l10n,
      );
    }
    return hudLabel;
  }

  String _formatFriendlyRouteLabel(
    VibeStrings l10n,
    String internalTransportLabel,
    bool? isDirectRoute,
  ) {
    if (isTailscaleDirectLabel(internalTransportLabel)) {
      return l10n.p2pDiagRouteTailscaleDirect;
    }
    if (isTailscaleDerpLabel(internalTransportLabel) ||
        isTailscalePeerRelayLabel(internalTransportLabel, l10n)) {
      return l10n.p2pDiagRouteTailscaleRelay;
    }
    return switch (isDirectRoute) {
      true => l10n.p2pDiagRouteDirect,
      false => l10n.p2pDiagRouteRelay,
      null => '-',
    };
  }

  @override
  Widget build(BuildContext context) {
    final glass = VibeGlassTheme.of(context);
    final l10n = VibeL10n.of(context);
    final surfaceColor = glass.isDark
        ? const Color.fromRGBO(20, 27, 45, 0.96)
        : const Color.fromRGBO(255, 255, 255, 0.97);
    final sectionBg = glass.isDark
        ? const Color.fromRGBO(255, 255, 255, 0.045)
        : const Color.fromRGBO(243, 246, 252, 0.92);

    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.escape): widget.onClose,
      },
      child: Focus(
        autofocus: true,
        child: LayoutBuilder(
          builder: (context, constraints) {
            final maxWidth = constraints.hasBoundedWidth
                ? math.min(392.0, math.max(280.0, constraints.maxWidth))
                : 392.0;
            final maxHeight = constraints.hasBoundedHeight
                ? math.min(540.0, math.max(240.0, constraints.maxHeight))
                : 540.0;

            return RepaintBoundary(
              child: ConstrainedBox(
                constraints: BoxConstraints(
                  maxWidth: maxWidth,
                  maxHeight: maxHeight,
                ),
                child: Container(
                  key: VibeP2pDiagnosticsCard.cardKey,
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(18),
                    border: Border.all(
                      color: glass.isDark
                          ? glass.glassBorderInner
                          : glass.glassBorderOuter,
                      width: 1,
                    ),
                    boxShadow: [
                      BoxShadow(
                        color: glass.isDark
                            ? const Color.fromRGBO(2, 6, 23, 0.58)
                            : const Color.fromRGBO(15, 23, 42, 0.14),
                        blurRadius: 28,
                        offset: const Offset(0, 12),
                      ),
                    ],
                  ),
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(17.2),
                    child: Material(
                      color: surfaceColor,
                      child: ListenableBuilder(
                        listenable: widget.qualityMonitorModel,
                        builder: (context, _) {
                          final internalTransport =
                              _resolveInternalTransportLabel(l10n);
                          final isDirectRoute = resolveIsDirectRoute(
                            transportLabel: internalTransport,
                            currentlyDirect: widget.currentlyDirect,
                          );
                          final routeBadgeLabel = _formatFriendlyRouteLabel(
                            l10n,
                            internalTransport,
                            isDirectRoute,
                          );
                          final qosDegraded =
                              (widget.qualityMonitorModel.qosDegraded ||
                                      widget.snapshot.qosDegraded) &&
                                  isDirectRoute == true;
                          final showUnreachableStrip =
                              widget.snapshot.physicallyUnreachable &&
                                  isDirectRoute == false &&
                                  !widget.snapshot.tempForceRelay &&
                                  !widget.snapshot.policyRelay;
                          final showBenchmark = widget.showDeveloperBenchmark &&
                              widget.benchmarkRecorder != null;

                          return Column(
                            mainAxisSize: MainAxisSize.min,
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              _buildHeader(
                                glass,
                                l10n,
                                routeBadgeLabel,
                                isDirectRoute: isDirectRoute,
                              ),
                              Divider(height: 1, color: glass.divider),
                              Flexible(
                                child: SingleChildScrollView(
                                  padding: const EdgeInsets.fromLTRB(
                                    14,
                                    12,
                                    14,
                                    14,
                                  ),
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.stretch,
                                    children: [
                                      if (qosDegraded) ...[
                                        _buildQosAlertStrip(glass, l10n),
                                        const SizedBox(height: 11),
                                      ],
                                      if (showUnreachableStrip) ...[
                                        _buildUnreachableStrip(glass, l10n),
                                        const SizedBox(height: 11),
                                      ],
                                      _buildSectionTitle(
                                        glass,
                                        l10n.p2pDiagTelemetrySection,
                                      ),
                                      const SizedBox(height: 6),
                                      _buildTelemetryGrid(
                                        glass,
                                        l10n,
                                        sectionBg,
                                      ),
                                      if (showBenchmark) ...[
                                        const SizedBox(height: 12),
                                        _buildSectionTitle(
                                          glass,
                                          l10n.benchmarkSectionTitle,
                                        ),
                                        const SizedBox(height: 6),
                                        _buildBenchmarkSection(
                                          glass,
                                          l10n,
                                          sectionBg,
                                          internalTransport,
                                        ),
                                      ],
                                      const SizedBox(height: 12),
                                      _buildSectionTitle(
                                        glass,
                                        l10n.p2pDiagActionsSection,
                                      ),
                                      const SizedBox(height: 6),
                                      _buildActionsSection(
                                        glass,
                                        l10n,
                                        sectionBg,
                                        internalTransport,
                                        isDirectRoute: isDirectRoute,
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                            ],
                          );
                        },
                      ),
                    ),
                  ),
                ),
              ),
            );
          },
        ),
      ),
    );
  }

  Widget _buildHeader(
    VibeGlassTheme glass,
    VibeStrings l10n,
    String routeBadgeLabel, {
    required bool? isDirectRoute,
  }) {
    final badgeColor = switch (isDirectRoute) {
      true => glass.mint,
      false => glass.amber,
      null => glass.textSecondary,
    };
    final badgeBg = switch (isDirectRoute) {
      true => glass.mintSoft,
      false => glass.amberSoft,
      null => glass.divider,
    };

    return Padding(
      padding: const EdgeInsets.fromLTRB(14, 11, 10, 10),
      child: Row(
        children: [
          Container(
            width: 26,
            height: 26,
            decoration: BoxDecoration(
              color: glass.brandSoft,
              borderRadius: BorderRadius.circular(8),
            ),
            child: Icon(
              Icons.network_check_rounded,
              size: 15,
              color: glass.brandOrbitStart,
            ),
          ),
          const SizedBox(width: 9),
          Expanded(
            child: Text(
              l10n.p2pDiagTitle,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 13.5,
                fontWeight: FontWeight.w700,
                color: glass.textPrimary,
              ),
            ),
          ),
          const SizedBox(width: 8),
          Container(
            key: VibeP2pDiagnosticsCard.transportBadgeKey,
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
            decoration: BoxDecoration(
              color: badgeBg,
              borderRadius: BorderRadius.circular(glass.pillRadius),
              border: Border.all(
                color: badgeColor.withAlpha(glass.isDark ? 105 : 80),
                width: 0.9,
              ),
            ),
            child: Text(
              routeBadgeLabel,
              style: glass.monoStyle(
                fontSize: 10.5,
                color: badgeColor,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
          const SizedBox(width: 6),
          Tooltip(
            message: l10n.p2pDiagCloseTooltip,
            child: InkWell(
              key: VibeP2pDiagnosticsCard.closeButtonKey,
              onTap: widget.onClose,
              borderRadius: BorderRadius.circular(8),
              child: Padding(
                padding: const EdgeInsets.all(5),
                child: Icon(
                  Icons.close_rounded,
                  size: 16,
                  color: glass.textSecondary,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildUnreachableStrip(VibeGlassTheme glass, VibeStrings l10n) {
    return Container(
      key: VibeP2pDiagnosticsCard.unreachableStripKey,
      padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 8),
      decoration: BoxDecoration(
        color: glass.amberSoft,
        borderRadius: BorderRadius.circular(11),
        border: Border.all(
          color: glass.amber.withAlpha(glass.isDark ? 105 : 85),
          width: 0.9,
        ),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          Icon(
            Icons.info_outline_rounded,
            size: 15,
            color: glass.amber,
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              l10n.p2pDiagUnreachableTitle,
              style: TextStyle(
                fontSize: 11,
                fontWeight: FontWeight.w600,
                color: glass.textPrimary,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildQosAlertStrip(VibeGlassTheme glass, VibeStrings l10n) {
    final reason = widget.qualityMonitorModel.qosDegradedReason ??
        widget.snapshot.qosDegradedReason;
    final reasonText = localizeVibeQosDegradedReason(reason, l10n);

    return Container(
      key: VibeP2pDiagnosticsCard.qosAlertStripKey,
      padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 9),
      decoration: BoxDecoration(
        color: glass.coralSoft,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: glass.coral.withAlpha(glass.isDark ? 120 : 95),
          width: 1,
        ),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          Icon(
            Icons.warning_amber_rounded,
            size: 16,
            color: glass.coral,
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  l10n.p2pQosAlertTitle,
                  style: TextStyle(
                    fontSize: 11.5,
                    fontWeight: FontWeight.w700,
                    color: glass.textPrimary,
                  ),
                ),
                const SizedBox(height: 1),
                Text(
                  reasonText,
                  style: TextStyle(
                    fontSize: 10.5,
                    color: glass.coral,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          VibeGlassCapsule(
            key: VibeP2pDiagnosticsCard.qosSwitchRelayButtonKey,
            label: l10n.p2pQosAlertSwitchRelay,
            padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
            fontSize: 11,
            fontWeight: FontWeight.w700,
            textColor: glass.coral,
            backgroundColor: glass.glassElevated,
            borderColor: glass.coral.withAlpha(115),
            onPressed: _switchingRelay ? null : _handleQuickSwitchRelay,
          ),
        ],
      ),
    );
  }

  Widget _buildSectionTitle(VibeGlassTheme glass, String title) {
    return Text(
      title,
      style: TextStyle(
        fontSize: 11,
        fontWeight: FontWeight.w700,
        letterSpacing: 0.2,
        color: glass.textSecondary,
      ),
    );
  }

  Widget _buildTelemetryGrid(
    VibeGlassTheme glass,
    VibeStrings l10n,
    Color sectionBg,
  ) {
    final snap = widget.snapshot;
    final data = widget.qualityMonitorModel.data;
    final rttMs = data.delayMs ??
        (data.delay != null ? int.tryParse(data.delay!.trim()) : null);
    final speedValue = formatSpeedMbps(data.speedBps, data.speed);
    final rttValue = rttMs != null ? '$rttMs ms' : '-';
    final fpsRaw = data.fps?.trim() ?? '';
    final fpsValue = fpsRaw.isNotEmpty ? '$fpsRaw fps' : '-';
    final frmValue = data.frameDelayMs != null ? '${data.frameDelayMs} ms' : '-';
    final effectiveLossPct = snap.effectiveLossPct ?? data.packetLossPct;
    final lossValue = effectiveLossPct != null
        ? '${effectiveLossPct.toStringAsFixed(1)}%'
        : '-';
    final trafficValue = formatTrafficBytes(data.totalBytes);

    return Column(
      key: VibeP2pDiagnosticsCard.telemetryGridKey,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Expanded(
              child: _TelemetryTile(
                label: l10n.p2pDiagMetricSpeed,
                value: speedValue,
                background: sectionBg,
              ),
            ),
            const SizedBox(width: 7),
            Expanded(
              child: _TelemetryTile(
                label: l10n.p2pDiagMetricRtt,
                value: rttValue,
                background: sectionBg,
                valueColor: _severityColor(glass, classifyRttSeverity(rttMs)),
              ),
            ),
            const SizedBox(width: 7),
            Expanded(
              child: _TelemetryTile(
                label: l10n.p2pDiagMetricFps,
                value: fpsValue,
                background: sectionBg,
              ),
            ),
          ],
        ),
        const SizedBox(height: 7),
        Row(
          children: [
            Expanded(
              child: _TelemetryTile(
                label: l10n.p2pDiagMetricFrameDelay,
                value: frmValue,
                background: sectionBg,
                valueColor: _severityColor(
                  glass,
                  classifyFrameDelaySeverity(data.frameDelayMs),
                ),
              ),
            ),
            const SizedBox(width: 7),
            Expanded(
              child: _TelemetryTile(
                label: l10n.p2pDiagMetricLoss,
                value: lossValue,
                background: sectionBg,
                valueColor: _severityColor(
                  glass,
                  classifyPacketLossSeverity(effectiveLossPct),
                ),
              ),
            ),
            const SizedBox(width: 7),
            Expanded(
              child: _TelemetryTile(
                label: l10n.p2pDiagMetricTraffic,
                value: trafficValue,
                background: sectionBg,
              ),
            ),
          ],
        ),
      ],
    );
  }

  Widget _buildBenchmarkSection(
    VibeGlassTheme glass,
    VibeStrings l10n,
    Color sectionBg,
    String internalTransportLabel,
  ) {
    final recorder = widget.benchmarkRecorder!;
    final data = widget.qualityMonitorModel.data;
    final tileSurface = glass.isDark
        ? const Color.fromRGBO(255, 255, 255, 0.035)
        : const Color.fromRGBO(255, 255, 255, 0.86);

    final liveRttMs = data.netRttP50Ms ?? data.delayMs?.toDouble();
    final liveStages = <(String, double?)>[
      (l10n.benchmarkStageCapShort, data.captureWaitP50Ms),
      (l10n.benchmarkStageEncShort, data.encodeP50Ms),
      (l10n.benchmarkStageTxQShort, data.txQueueP50Ms),
      (l10n.benchmarkStageRttShort, liveRttMs),
      (l10n.benchmarkStageDecShort, data.decodeP50Ms),
      (l10n.benchmarkStageRndShort, data.renderIntervalP50Ms),
    ];

    String fmtLiveMs(double? value) {
      if (value == null || !value.isFinite) return '-';
      return value >= 100
          ? value.toStringAsFixed(0)
          : value.toStringAsFixed(1);
    }

    String fmtStageSummary(VibeStageLatencySummary? summary) {
      if (summary == null) return '-';
      return '${summary.p50.toStringAsFixed(1)} / ${summary.p95.toStringAsFixed(1)}';
    }

    return ListenableBuilder(
      listenable: recorder,
      builder: (context, _) {
        final report = recorder.report;
        return Container(
          key: VibeP2pDiagnosticsCard.benchmarkSectionKey,
          padding: const EdgeInsets.all(10),
          decoration: BoxDecoration(
            color: sectionBg,
            borderRadius: BorderRadius.circular(13),
            border: Border.all(color: glass.divider),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  for (var i = 0; i < liveStages.length; i++) ...[
                    if (i > 0) const SizedBox(width: 4),
                    Expanded(
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 4,
                          vertical: 5,
                        ),
                        decoration: BoxDecoration(
                          color: tileSurface,
                          borderRadius: BorderRadius.circular(8),
                          border: Border.all(color: glass.divider, width: 0.8),
                        ),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(
                              liveStages[i].$1,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 9.5,
                                fontWeight: FontWeight.w600,
                                color: glass.textMuted,
                              ),
                            ),
                            const SizedBox(height: 2),
                            Text(
                              fmtLiveMs(liveStages[i].$2),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: glass.monoStyle(
                                fontSize: 10,
                                color: liveStages[i].$2 != null
                                    ? glass.textPrimary
                                    : glass.textMuted,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ],
                ],
              ),
              const SizedBox(height: 9),
              if (recorder.isIdle)
                SizedBox(
                  width: double.infinity,
                  child: _ActionButton(
                    key: VibeP2pDiagnosticsCard.benchmarkStartButtonKey,
                    label: l10n.benchmarkStartButton,
                    icon: Icons.speed_rounded,
                    primary: true,
                    onPressed: () =>
                        _handleStartBenchmark(internalTransportLabel),
                  ),
                )
              else if (recorder.isRecording) ...[
                Row(
                  children: [
                    Container(
                      width: 7,
                      height: 7,
                      decoration: BoxDecoration(
                        color: glass.mint,
                        shape: BoxShape.circle,
                      ),
                    ),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(
                        l10n.benchmarkRecordingProgress(
                          recorder.elapsedSeconds,
                          recorder.durationSeconds,
                        ),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: glass.monoStyle(
                          fontSize: 11,
                          color: glass.textPrimary,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                    Text(
                      '${(recorder.progress * 100).round()}%',
                      style: glass.monoStyle(
                        fontSize: 10.5,
                        color: glass.textSecondary,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 6),
                ClipRRect(
                  borderRadius: BorderRadius.circular(3),
                  child: LinearProgressIndicator(
                    value: recorder.progress,
                    minHeight: 4.5,
                    backgroundColor: glass.divider,
                    valueColor: AlwaysStoppedAnimation<Color>(
                      glass.brandOrbitStart,
                    ),
                  ),
                ),
                const SizedBox(height: 8),
                SizedBox(
                  width: double.infinity,
                  child: _ActionButton(
                    key: VibeP2pDiagnosticsCard.benchmarkCancelButtonKey,
                    label: l10n.benchmarkCancelButton,
                    icon: Icons.stop_rounded,
                    accentColor: glass.coral,
                    onPressed: recorder.cancel,
                  ),
                ),
              ] else if (report != null) ...[
                Row(
                  children: [
                    Expanded(
                      child: _TelemetryTile(
                        label: l10n.benchmarkMetricFpsAvgLow,
                        value:
                            '${report.fluidity.fpsAvg.toStringAsFixed(1)} / ${report.fluidity.fps1PctLow.toStringAsFixed(1)}',
                        background: tileSurface,
                      ),
                    ),
                    const SizedBox(width: 6),
                    Expanded(
                      child: _TelemetryTile(
                        label: l10n.benchmarkMetricMaxFreeze,
                        value:
                            '${report.fluidity.maxFreezeMs.toStringAsFixed(1)} ms',
                        background: tileSurface,
                      ),
                    ),
                    const SizedBox(width: 6),
                    Expanded(
                      child: _TelemetryTile(
                        label: l10n.benchmarkMetricHitches,
                        value:
                            '${report.fluidity.hitchGt50ms} / ${report.fluidity.hitchGt150ms}',
                        background: tileSurface,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 6),
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 6,
                  ),
                  decoration: BoxDecoration(
                    color: tileSurface,
                    borderRadius: BorderRadius.circular(9),
                    border: Border.all(color: glass.divider, width: 0.8),
                  ),
                  child: Wrap(
                    spacing: 10,
                    runSpacing: 4,
                    children: [
                      _BenchmarkStageChip(
                        label: l10n.benchmarkStageCapShort,
                        value: fmtStageSummary(report.stagesMs.captureWaitMs),
                      ),
                      _BenchmarkStageChip(
                        label: l10n.benchmarkStageEncShort,
                        value: fmtStageSummary(report.stagesMs.encodeMs),
                      ),
                      _BenchmarkStageChip(
                        label: l10n.benchmarkStageTxQShort,
                        value: fmtStageSummary(report.stagesMs.txQueueMs),
                      ),
                      _BenchmarkStageChip(
                        label: l10n.benchmarkStageRttShort,
                        value: fmtStageSummary(report.stagesMs.netRttMs),
                      ),
                      _BenchmarkStageChip(
                        label: l10n.benchmarkStageDecShort,
                        value: fmtStageSummary(report.stagesMs.decodeMs),
                      ),
                      _BenchmarkStageChip(
                        label: l10n.benchmarkStageRndShort,
                        value:
                            fmtStageSummary(report.stagesMs.renderIntervalMs),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 8),
                Row(
                  children: [
                    Expanded(
                      flex: 3,
                      child: _ActionButton(
                        key: VibeP2pDiagnosticsCard.benchmarkCopyButtonKey,
                        label: _benchmarkCopied
                            ? l10n.benchmarkCopiedButton
                            : l10n.benchmarkCopyButton,
                        icon: _benchmarkCopied
                            ? Icons.check_rounded
                            : Icons.copy_all_rounded,
                        primary: !_benchmarkCopied,
                        accentColor: _benchmarkCopied ? glass.mint : null,
                        onPressed: () => unawaited(
                          _handleCopyBenchmarkReport(l10n, report),
                        ),
                      ),
                    ),
                    const SizedBox(width: 7),
                    Expanded(
                      flex: 2,
                      child: _ActionButton(
                        key: VibeP2pDiagnosticsCard.benchmarkStartButtonKey,
                        label: l10n.benchmarkRunAgainButton,
                        icon: Icons.replay_rounded,
                        onPressed: () =>
                            _handleStartBenchmark(internalTransportLabel),
                      ),
                    ),
                  ],
                ),
              ],
            ],
          ),
        );
      },
    );
  }

  Widget _buildActionsSection(
    VibeGlassTheme glass,
    VibeStrings l10n,
    Color sectionBg,
    String internalTransportLabel, {
    required bool? isDirectRoute,
  }) {
    final snap = widget.snapshot;
    final onRelayOrWss = isDirectRoute != true;
    final showRetryButton =
        onRelayOrWss && !snap.policyRelay && !snap.tempForceRelay;
    final cooldownSec = snap.manualRetryCooldownMs > 0
        ? (snap.manualRetryCooldownMs / 1000).ceil()
        : 0;
    final retryBusy = widget.isRetrying || cooldownSec > 0;
    final retryLabel = widget.isRetrying
        ? l10n.p2pDiagRetryingButton
        : (cooldownSec > 0
            ? l10n.p2pDiagRetryCooldown(cooldownSec)
            : l10n.p2pDiagRetryButton);
    final forceRelayValue = snap.policyRelay || snap.tempForceRelay;
    final forceRelayDisabled = snap.policyRelay || _togglingForceRelay;

    return Container(
      padding: const EdgeInsets.all(11),
      decoration: BoxDecoration(
        color: sectionBg,
        borderRadius: BorderRadius.circular(13),
        border: Border.all(color: glass.divider),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (showRetryButton) ...[
            SizedBox(
              width: double.infinity,
              child: _ActionButton(
                key: VibeP2pDiagnosticsCard.retryButtonKey,
                label: retryLabel,
                icon: widget.isRetrying ? null : Icons.refresh_rounded,
                loading: widget.isRetrying,
                primary: true,
                onPressed: retryBusy || widget.onManualRetry == null
                    ? null
                    : () => unawaited(widget.onManualRetry!()),
              ),
            ),
            const SizedBox(height: 9),
          ],
          Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      l10n.p2pDiagTempForceRelayTitle,
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                        color: glass.textPrimary,
                      ),
                    ),
                    const SizedBox(height: 1.5),
                    Text(
                      snap.policyRelay
                          ? l10n.p2pDiagPolicyRelayLockedSubtitle
                          : l10n.p2pDiagTempForceRelaySubtitle,
                      style: TextStyle(
                        fontSize: 10.5,
                        color: glass.textSecondary,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              SizedBox(
                height: 26,
                child: Transform.scale(
                  scale: 0.78,
                  alignment: Alignment.centerRight,
                  child: Switch(
                    key: VibeP2pDiagnosticsCard.tempForceRelaySwitchKey,
                    value: forceRelayValue,
                    activeThumbColor: Colors.white,
                    activeTrackColor: glass.amber,
                    inactiveThumbColor: glass.textMuted,
                    inactiveTrackColor: glass.divider,
                    onChanged: forceRelayDisabled
                        ? null
                        : (v) => unawaited(_handleTempForceRelay(v)),
                  ),
                ),
              ),
            ],
          ),
          Divider(height: 16, color: glass.divider),
          SizedBox(
            width: double.infinity,
            child: _ActionButton(
              key: VibeP2pDiagnosticsCard.copyReportButtonKey,
              label: _copied
                  ? l10n.p2pDiagReportCopiedButton
                  : l10n.p2pDiagCopyReportButton,
              icon: _copied ? Icons.check_rounded : Icons.copy_all_rounded,
              accentColor: _copied ? glass.mint : null,
              onPressed: () =>
                  unawaited(_handleCopyReport(l10n, internalTransportLabel)),
            ),
          ),
        ],
      ),
    );
  }

  static Color? _severityColor(
    VibeGlassTheme glass,
    VibeMetricSeverity severity,
  ) {
    switch (severity) {
      case VibeMetricSeverity.normal:
        return null;
      case VibeMetricSeverity.warn:
        return glass.amber;
      case VibeMetricSeverity.critical:
        return glass.coral;
    }
  }
}

/// Compact floating Liquid Glass alert banner displayed under the top display
/// tab bar when direct connection quality sustains heavy packet loss or high
/// frame delay.
///
/// Uses zero per-frame blur layers over the 60/120fps remote video canvas.
class VibeUdpQosAlertBanner extends StatelessWidget {
  const VibeUdpQosAlertBanner({
    super.key,
    required this.backupRelayConfigured,
    required this.onSwitchToRelay,
    required this.onOpenDetails,
    required this.onDismiss,
    this.reason,
  });

  final bool backupRelayConfigured;
  final VoidCallback onSwitchToRelay;
  final VoidCallback onOpenDetails;
  final VoidCallback onDismiss;
  final String? reason;

  static const Key bannerKey = Key('vibe_udp_qos_alert_banner');
  static const Key switchButtonKey = Key('vibe_udp_qos_alert_switch');
  static const Key detailsButtonKey = Key('vibe_udp_qos_alert_details');
  static const Key dismissButtonKey = Key('vibe_udp_qos_alert_dismiss');

  @override
  Widget build(BuildContext context) {
    final glass = VibeGlassTheme.of(context);
    final l10n = VibeL10n.of(context);
    final surfaceColor = glass.isDark
        ? const Color.fromRGBO(32, 22, 34, 0.95)
        : const Color.fromRGBO(255, 248, 248, 0.97);

    return RepaintBoundary(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 660),
        child: Container(
          key: bannerKey,
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
          decoration: BoxDecoration(
            color: surfaceColor,
            borderRadius: BorderRadius.circular(glass.pillRadius),
            border: Border.all(
              color: glass.coral.withAlpha(glass.isDark ? 155 : 135),
              width: 1.1,
            ),
            boxShadow: [
              BoxShadow(
                color: glass.isDark
                    ? const Color.fromRGBO(2, 6, 23, 0.45)
                    : const Color.fromRGBO(251, 113, 133, 0.16),
                blurRadius: 18,
                offset: const Offset(0, 6),
              ),
            ],
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                Icons.warning_amber_rounded,
                size: 16,
                color: glass.coral,
              ),
              const SizedBox(width: 8),
              Flexible(
                child: Text(
                  l10n.p2pQosAlertTitle,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                    color: glass.textPrimary,
                  ),
                ),
              ),
              const SizedBox(width: 10),
              VibeGlassCapsule(
                key: switchButtonKey,
                label: l10n.p2pQosAlertSwitchRelay,
                padding:
                    const EdgeInsets.symmetric(horizontal: 10, vertical: 4.5),
                fontSize: 11,
                fontWeight: FontWeight.w700,
                textColor: glass.coral,
                backgroundColor: glass.coralSoft,
                borderColor: glass.coral.withAlpha(125),
                onPressed: onSwitchToRelay,
              ),
              const SizedBox(width: 6),
              VibeGlassCapsule(
                key: detailsButtonKey,
                label: l10n.p2pQosAlertDetails,
                padding:
                    const EdgeInsets.symmetric(horizontal: 9, vertical: 4.5),
                fontSize: 11,
                onPressed: onOpenDetails,
              ),
              const SizedBox(width: 4),
              Tooltip(
                message: l10n.p2pQosAlertDismissTooltip,
                child: InkWell(
                  key: dismissButtonKey,
                  onTap: onDismiss,
                  borderRadius: BorderRadius.circular(glass.pillRadius),
                  child: Padding(
                    padding: const EdgeInsets.all(4),
                    child: Icon(
                      Icons.close_rounded,
                      size: 14,
                      color: glass.textSecondary,
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _TelemetryTile extends StatelessWidget {
  const _TelemetryTile({
    required this.label,
    required this.value,
    required this.background,
    this.valueColor,
  });

  final String label;
  final String value;
  final Color background;
  final Color? valueColor;

  @override
  Widget build(BuildContext context) {
    final glass = VibeGlassTheme.of(context);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 7),
      decoration: BoxDecoration(
        color: background,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: glass.divider),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: 10,
              color: glass.textMuted,
              fontWeight: FontWeight.w500,
            ),
          ),
          const SizedBox(height: 2.5),
          Text(
            value,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: glass.monoStyle(
              fontSize: 11.5,
              color: valueColor ?? glass.textPrimary,
              fontWeight: FontWeight.w700,
            ),
          ),
        ],
      ),
    );
  }
}

class _BenchmarkStageChip extends StatelessWidget {
  const _BenchmarkStageChip({
    required this.label,
    required this.value,
  });

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    final glass = VibeGlassTheme.of(context);
    return RichText(
      text: TextSpan(
        children: [
          TextSpan(
            text: '$label ',
            style: TextStyle(
              fontSize: 9.5,
              fontWeight: FontWeight.w600,
              color: glass.textMuted,
            ),
          ),
          TextSpan(
            text: value,
            style: glass.monoStyle(
              fontSize: 10,
              color: value == '-' ? glass.textMuted : glass.textPrimary,
              fontWeight: FontWeight.w700,
            ),
          ),
        ],
      ),
    );
  }
}

class _ActionButton extends StatelessWidget {
  const _ActionButton({
    super.key,
    required this.label,
    required this.onPressed,
    this.icon,
    this.loading = false,
    this.primary = false,
    this.accentColor,
  });

  final String label;
  final VoidCallback? onPressed;
  final IconData? icon;
  final bool loading;
  final bool primary;
  final Color? accentColor;

  @override
  Widget build(BuildContext context) {
    final glass = VibeGlassTheme.of(context);
    final enabled = onPressed != null;
    final effectiveFg = accentColor ??
        (primary
            ? glass.brandOrbitStart
            : (enabled ? glass.textPrimary : glass.textMuted));
    final effectiveBg = primary
        ? glass.brandSoft
        : (glass.isDark
            ? const Color.fromRGBO(255, 255, 255, 0.06)
            : const Color.fromRGBO(255, 255, 255, 0.88));
    final effectiveBorder = accentColor != null
        ? accentColor!.withAlpha(115)
        : (primary
            ? glass.brandOrbitStart.withAlpha(glass.isDark ? 105 : 75)
            : glass.glassBorderOuter);

    return MouseRegion(
      cursor: enabled ? SystemMouseCursors.click : SystemMouseCursors.basic,
      child: GestureDetector(
        onTap: onPressed,
        behavior: HitTestBehavior.opaque,
        child: Opacity(
          opacity: enabled ? 1.0 : 0.6,
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7.5),
            decoration: BoxDecoration(
              color: effectiveBg,
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: effectiveBorder, width: 1),
            ),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                if (loading) ...[
                  SizedBox(
                    width: 12,
                    height: 12,
                    child: CircularProgressIndicator(
                      strokeWidth: 1.8,
                      valueColor: AlwaysStoppedAnimation<Color>(effectiveFg),
                    ),
                  ),
                  const SizedBox(width: 7),
                ] else if (icon != null) ...[
                  Icon(icon, size: 14.5, color: effectiveFg),
                  const SizedBox(width: 6),
                ],
                Flexible(
                  child: Text(
                    label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                      color: effectiveFg,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
