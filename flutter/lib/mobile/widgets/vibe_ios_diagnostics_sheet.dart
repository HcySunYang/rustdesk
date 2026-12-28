import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_hbb/common/vibe_glass/vibe_glass_theme.dart';
import 'package:flutter_hbb/common/vibe_glass/vibe_glass_widgets.dart';
import 'package:flutter_hbb/common/vibe_l10n/vibe_l10n.dart';
import 'package:flutter_hbb/common/vibe_p2p_diagnostics.dart';
import 'package:flutter_hbb/common/vibe_quality.dart';
import 'package:flutter_hbb/models/model.dart';

/// Responsive Liquid Glass P2P Link & Punch Diagnostics drawer for iOS / iPadOS
/// (`P04` Light & Dark).
///
/// Renders as a Bottom Sheet on iPhone (`width < 700`) and a `380pt` right-edge
/// floating glass drawer on iPad (`width >= 700`), with zero per-frame blur
/// layers and `>= 44×44pt` touch targets.
class VibeIosDiagnosticsSheet extends StatefulWidget {
  const VibeIosDiagnosticsSheet({
    super.key,
    required this.snapshot,
    required this.qualityMonitorModel,
    required this.currentlyDirect,
    required this.onClose,
    this.isRetrying = false,
    this.isProbingBackupRelay = false,
    this.onManualRetry,
    this.onProbeBackupRelay,
    this.onToggleTempForceRelay,
    this.onQuickSwitchRelay,
    this.onCopyReport,
    this.isNativeMetalActive,
    this.isGpuTextureActive,
  });

  final VibeP2pDiagnosticsSnapshot snapshot;
  final QualityMonitorModel qualityMonitorModel;
  final bool? currentlyDirect;
  final bool isRetrying;
  final bool isProbingBackupRelay;
  final VoidCallback onClose;
  final Future<void> Function()? onManualRetry;
  final Future<void> Function({bool force})? onProbeBackupRelay;
  final Future<void> Function(bool enabled)? onToggleTempForceRelay;
  final Future<void> Function()? onQuickSwitchRelay;
  final Future<void> Function(String sanitizedReport)? onCopyReport;
  final bool? isNativeMetalActive;
  final bool? isGpuTextureActive;

  static const double tabletBreakpoint = 700.0;

  static const Key sheetKey = Key('vibe_ios_diag_sheet');
  static const Key closeButtonKey = Key('vibe_ios_diag_close');
  static const Key transportBadgeKey = Key('vibe_ios_diag_transport_badge');
  static const Key overviewStripKey = Key('vibe_ios_diag_overview_strip');
  static const Key qosAlertStripKey = Key('vibe_ios_diag_qos_strip');
  static const Key qosSwitchRelayButtonKey = Key('vibe_ios_diag_qos_switch');
  static const Key renderPipelineStripKey = Key('vibe_ios_diag_pipeline_strip');
  static const Key renderPipelineValueKey = Key('vibe_ios_diag_pipeline_value');
  static const Key decodeLatencyValueKey = Key('vibe_ios_diag_decode_latency');
  static const Key topologyCardKey = Key('vibe_ios_diag_topology');
  static const Key localEgressIfaceKey = Key('vibe_ios_diag_local_egress_iface');
  static const Key tailscaleSectionKey = Key('vibe_ios_diag_tailscale_section');
  static const Key pathComparisonCardKey = Key('vibe_ios_diag_path_comparison');
  static const Key probeBackupRelayButtonKey =
      Key('vibe_ios_diag_probe_backup_btn');
  static const Key switchBackupRelayButtonKey =
      Key('vibe_ios_diag_switch_backup_btn');
  static const Key attemptsListKey = Key('vibe_ios_diag_attempts');
  static const Key telemetryGridKey = Key('vibe_ios_diag_telemetry');
  static const Key fecProtectionStripKey = Key('vibe_ios_diag_fec_strip');
  static const Key fastInputPillKey = Key('vibe_ios_diag_fast_input_pill');
  static const Key retryButtonKey = Key('vibe_ios_diag_retry_btn');
  static const Key tempForceRelaySwitchKey =
      Key('vibe_ios_diag_temp_force_relay');
  static const Key copyReportButtonKey = Key('vibe_ios_diag_copy_report');

  @override
  State<VibeIosDiagnosticsSheet> createState() =>
      _VibeIosDiagnosticsSheetState();
}

class _VibeIosDiagnosticsSheetState extends State<VibeIosDiagnosticsSheet> {
  bool _copied = false;
  bool _togglingForceRelay = false;
  bool _switchingRelay = false;
  bool _probingBackup = false;
  Timer? _copiedResetTimer;

  @override
  void dispose() {
    _copiedResetTimer?.cancel();
    super.dispose();
  }

  Future<void> _handleCopyReport(
    VibeStrings l10n,
    String transportLabel,
  ) async {
    final report = formatVibeSanitizedDiagnosticReport(
      snapshot: widget.snapshot,
      telemetry: widget.qualityMonitorModel.data,
      transportLabel: transportLabel,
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

  Future<void> _handleProbeBackupRelay() async {
    if (_probingBackup ||
        widget.isProbingBackupRelay ||
        widget.onProbeBackupRelay == null) {
      return;
    }
    setState(() => _probingBackup = true);
    try {
      await widget.onProbeBackupRelay!(force: true);
    } finally {
      if (mounted) setState(() => _probingBackup = false);
    }
  }

  String _resolveTransportBadge(VibeStrings l10n) {
    final hudLabel = widget.qualityMonitorModel.hudTransportLabel(l10n);
    if (hudLabel != '-') return hudLabel;
    final snapTransport = widget.snapshot.activeTransport.trim();
    if (snapTransport.isNotEmpty) {
      return resolveHudTransportLabel(
        direct: widget.currentlyDirect,
        streamType: snapTransport,
        isP2pUpgrading: widget.qualityMonitorModel.isP2pUpgrading,
        activeRelayMode: widget.snapshot.activeRelayMode,
        l10n: l10n,
      );
    }
    return hudLabel;
  }

  @override
  Widget build(BuildContext context) {
    final glass = VibeGlassTheme.of(context);
    final l10n = VibeL10n.of(context);
    final screenSize = MediaQuery.sizeOf(context);
    final isTablet = screenSize.width >= VibeIosDiagnosticsSheet.tabletBreakpoint;

    final surfaceColor = glass.isDark
        ? const Color.fromRGBO(28, 30, 36, 0.97)
        : const Color.fromRGBO(255, 255, 255, 0.97);
    final sectionBg = glass.isDark
        ? const Color(0xFF282B33)
        : const Color.fromRGBO(243, 246, 252, 0.92);
    final sheetBorderColor = glass.isDark
        ? const Color(0xFF353944)
        : glass.glassBorderOuter;

    final panel = Container(
      key: VibeIosDiagnosticsSheet.sheetKey,
      width: isTablet ? 380 : double.infinity,
      constraints: BoxConstraints(
        maxHeight: isTablet
            ? screenSize.height * 0.90
            : screenSize.height * 0.84,
      ),
      decoration: BoxDecoration(
        color: surfaceColor,
        borderRadius: isTablet
            ? BorderRadius.circular(22)
            : const BorderRadius.vertical(top: Radius.circular(24)),
        border: Border.all(
          color: sheetBorderColor,
          width: 1,
        ),
        boxShadow: [
          BoxShadow(
            color: glass.isDark
                ? const Color.fromRGBO(2, 6, 23, 0.56)
                : const Color.fromRGBO(15, 23, 42, 0.16),
            blurRadius: 28,
            offset: const Offset(0, 10),
          ),
        ],
      ),
      child: ClipRRect(
        borderRadius: isTablet
            ? BorderRadius.circular(21)
            : const BorderRadius.vertical(top: Radius.circular(23)),
        child: Material(
          color: Colors.transparent,
          child: ListenableBuilder(
            listenable: widget.qualityMonitorModel,
            builder: (context, _) {
              final transportLabel = _resolveTransportBadge(l10n);
              final qosDegraded =
                  (widget.qualityMonitorModel.qosDegraded ||
                          widget.snapshot.qosDegraded) &&
                      widget.currentlyDirect == true;

              return Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (!isTablet)
                    Padding(
                      padding: const EdgeInsets.only(top: 9, bottom: 2),
                      child: Center(
                        child: Container(
                          width: 36,
                          height: 4,
                          decoration: BoxDecoration(
                            color: glass.textMuted.withAlpha(110),
                            borderRadius: BorderRadius.circular(999),
                          ),
                        ),
                      ),
                    ),
                  _buildHeader(glass, l10n, transportLabel),
                  Divider(height: 1, color: glass.divider),
                  _buildOverviewStrip(glass, l10n, transportLabel, sectionBg),
                  Divider(height: 1, color: glass.divider),
                  Flexible(
                    child: SingleChildScrollView(
                      padding: const EdgeInsets.fromLTRB(14, 12, 14, 20),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          if (qosDegraded) ...[
                            _buildQosAlertStrip(glass, l10n),
                            const SizedBox(height: 12),
                          ],
                          _buildRenderPipelineStrip(glass, l10n, sectionBg),
                          const SizedBox(height: 12),
                          if (widget.snapshot.showTailscaleSection) ...[
                            _sectionTitle(glass, l10n.p2pDiagTailscaleSection),
                            const SizedBox(height: 6),
                            _buildTailscaleSection(glass, l10n, sectionBg),
                            const SizedBox(height: 12),
                          ],
                          _sectionTitle(glass, l10n.p2pDiagTopologySection),
                          const SizedBox(height: 6),
                          _buildTopologyCard(
                            glass,
                            l10n,
                            sectionBg,
                            transportLabel,
                          ),
                          if (widget.snapshot.backupRelayConfigured) ...[
                            const SizedBox(height: 12),
                            _sectionTitle(
                              glass,
                              l10n.p2pDiagPathComparisonSection,
                            ),
                            const SizedBox(height: 6),
                            _buildPathComparisonCard(
                              glass,
                              l10n,
                              sectionBg,
                              transportLabel,
                            ),
                          ],
                          const SizedBox(height: 12),
                          _sectionTitle(glass, l10n.p2pDiagAttemptsSection),
                          const SizedBox(height: 6),
                          _buildAttemptsSection(glass, l10n, sectionBg),
                          const SizedBox(height: 12),
                          _sectionTitle(glass, l10n.p2pDiagTelemetrySection),
                          const SizedBox(height: 6),
                          _buildTelemetrySection(glass, l10n, sectionBg),
                          const SizedBox(height: 12),
                          _sectionTitle(glass, l10n.p2pDiagActionsSection),
                          const SizedBox(height: 6),
                          _buildActionsSection(
                            glass,
                            l10n,
                            sectionBg,
                            transportLabel,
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
    );

    if (isTablet) {
      return SafeArea(
        child: Align(
          alignment: Alignment.centerRight,
          child: Padding(
            padding: const EdgeInsets.only(right: 12, top: 8, bottom: 8),
            child: panel,
          ),
        ),
      );
    }

    return SafeArea(
      top: false,
      child: Align(
        alignment: Alignment.bottomCenter,
        child: panel,
      ),
    );
  }

  Widget _sectionTitle(VibeGlassTheme glass, String title) {
    return Text(
      title,
      style: TextStyle(
        fontSize: 11.5,
        fontWeight: FontWeight.w700,
        letterSpacing: 0.2,
        color: glass.textSecondary,
      ),
    );
  }

  Widget _buildHeader(
    VibeGlassTheme glass,
    VibeStrings l10n,
    String transportLabel,
  ) {
    final isDirect = isP2pTransportLabel(transportLabel);
    final isPeerRelay = isTailscalePeerRelayLabel(transportLabel, l10n);
    final isRelay = isTailscaleDerpLabel(transportLabel) ||
        transportLabel == 'Relay' ||
        transportLabel.startsWith('Relay · ');
    final badgeColor = isDirect
        ? glass.mint
        : (isPeerRelay
            ? glass.brandOrbitEnd
            : (isRelay ? glass.amber : glass.brandOrbitStart));
    final badgeBg = isDirect
        ? glass.mintSoft
        : (isPeerRelay
            ? glass.brandSoft
            : (isRelay ? glass.amberSoft : glass.brandSoft));

    return Padding(
      padding: const EdgeInsets.fromLTRB(14, 6, 6, 6),
      child: Row(
        children: [
          Container(
            width: 28,
            height: 28,
            decoration: BoxDecoration(
              color: glass.brandSoft,
              borderRadius: BorderRadius.circular(8),
            ),
            child: Icon(
              Icons.hub_outlined,
              size: 16,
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
                fontSize: 14.5,
                fontWeight: FontWeight.w700,
                color: glass.textPrimary,
              ),
            ),
          ),
          const SizedBox(width: 6),
          Container(
            key: VibeIosDiagnosticsSheet.transportBadgeKey,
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
              transportLabel,
              style: glass.monoStyle(
                fontSize: 10.5,
                color: badgeColor,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
          Tooltip(
            message: l10n.p2pDiagCloseTooltip,
            child: InkWell(
              key: VibeIosDiagnosticsSheet.closeButtonKey,
              onTap: widget.onClose,
              borderRadius: BorderRadius.circular(999),
              child: SizedBox(
                width: 44,
                height: 44,
                child: Center(
                  child: Icon(
                    Icons.close_rounded,
                    size: 19,
                    color: glass.textSecondary,
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildOverviewStrip(
    VibeGlassTheme glass,
    VibeStrings l10n,
    String transportLabel,
    Color sectionBg,
  ) {
    final data = widget.qualityMonitorModel.data;
    final rttMs = data.delayMs ??
        (data.delay != null ? int.tryParse(data.delay!.trim()) : null);
    final rttText = rttMs != null ? '${rttMs}ms' : '-';
    final fpsText = (data.fps != null && data.fps!.trim().isNotEmpty)
        ? '${data.fps!.trim()}fps'
        : '-';
    final speedText = formatSpeedMbps(data.speedBps, data.speed);
    final trafficText = formatTrafficBytes(data.totalBytes);

    final isDirect = isP2pTransportLabel(transportLabel);
    final isRelay = isTailscaleDerpLabel(transportLabel) ||
        transportLabel == 'Relay' ||
        transportLabel.startsWith('Relay · ');
    final transportColor = isDirect
        ? glass.mint
        : (isRelay ? glass.amber : glass.brandOrbitStart);

    Widget metricPill(String label, String value, {Color? valueColor}) {
      return Container(
        padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
        decoration: BoxDecoration(
          color: sectionBg,
          borderRadius: BorderRadius.circular(9),
          border: Border.all(
            color: glass.isDark ? const Color(0xFF353944) : glass.divider,
            width: 0.6,
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              label,
              style: TextStyle(
                fontSize: 10,
                color: glass.textSecondary,
              ),
            ),
            const SizedBox(width: 5),
            Text(
              value,
              style: glass.monoStyle(
                fontSize: 11,
                color: valueColor ?? glass.textPrimary,
                fontWeight: FontWeight.w700,
              ),
            ),
          ],
        ),
      );
    }

    return Container(
      key: VibeIosDiagnosticsSheet.overviewStripKey,
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        physics: const BouncingScrollPhysics(),
        child: Row(
          children: [
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
              decoration: BoxDecoration(
                color: transportColor.withAlpha(28),
                borderRadius: BorderRadius.circular(9),
                border: Border.all(
                  color: transportColor.withAlpha(95),
                  width: 0.6,
                ),
              ),
              child: Text(
                transportLabel,
                style: glass.monoStyle(
                  fontSize: 11,
                  color: transportColor,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
            const SizedBox(width: 6),
            metricPill(l10n.p2pDiagMetricRtt, rttText),
            const SizedBox(width: 6),
            metricPill(l10n.iosDiagOverviewFps, fpsText),
            const SizedBox(width: 6),
            metricPill(l10n.p2pDiagMetricSpeed, speedText),
            const SizedBox(width: 6),
            metricPill(l10n.p2pDiagMetricTraffic, trafficText),
          ],
        ),
      ),
    );
  }

  Widget _buildQosAlertStrip(VibeGlassTheme glass, VibeStrings l10n) {
    final reason = widget.qualityMonitorModel.qosDegradedReason ??
        widget.snapshot.qosDegradedReason;
    final reasonText = localizeVibeQosDegradedReason(reason, l10n);
    final switchLabel = widget.snapshot.backupRelayConfigured
        ? l10n.p2pQosAlertSwitchBackupRelay
        : l10n.p2pQosAlertSwitchRelay;

    return Container(
      key: VibeIosDiagnosticsSheet.qosAlertStripKey,
      padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 9),
      decoration: BoxDecoration(
        color: glass.coralSoft,
        borderRadius: BorderRadius.circular(13),
        border: Border.all(
          color: glass.coral.withAlpha(glass.isDark ? 120 : 95),
          width: 1,
        ),
      ),
      child: Row(
        children: [
          Icon(Icons.warning_amber_rounded, size: 17, color: glass.coral),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  l10n.p2pQosAlertTitle,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w700,
                    color: glass.textPrimary,
                  ),
                ),
                Text(
                  reasonText,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 11,
                    color: glass.coral,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          ConstrainedBox(
            constraints: const BoxConstraints(minWidth: 44, minHeight: 44),
            child: Center(
              widthFactor: 1.0,
              child: VibeGlassCapsule(
                key: VibeIosDiagnosticsSheet.qosSwitchRelayButtonKey,
                label: switchLabel,
                padding:
                    const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
                fontSize: 11,
                fontWeight: FontWeight.w700,
                textColor: glass.coral,
                backgroundColor: glass.glassElevated,
                borderColor: glass.coral.withAlpha(115),
                onPressed: _switchingRelay ? null : _handleQuickSwitchRelay,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildRenderPipelineStrip(
    VibeGlassTheme glass,
    VibeStrings l10n,
    Color sectionBg,
  ) {
    final data = widget.qualityMonitorModel.data;
    final pipelineLabel = formatVibeRenderPipelineLabel(
      data.renderPipeline,
      isNativeMetalActive: widget.isNativeMetalActive,
      isGpuTextureActive: widget.isGpuTextureActive,
    );
    final decodeText = formatVibeDecodeLatencyText(
      p50Ms: data.decodeP50Ms ?? data.lastDecodeP50Ms,
      p95Ms: data.decodeP95Ms ?? data.lastDecodeP95Ms,
    );
    final isMetal = pipelineLabel.startsWith('Metal');

    return Container(
      key: VibeIosDiagnosticsSheet.renderPipelineStripKey,
      padding: const EdgeInsets.all(11),
      decoration: BoxDecoration(
        color: sectionBg,
        borderRadius: BorderRadius.circular(13),
        border: Border.all(
          color: isMetal
              ? glass.mint.withAlpha(glass.isDark ? 95 : 75)
              : glass.divider,
        ),
      ),
      child: Row(
        children: [
          Icon(
            isMetal ? Icons.bolt_rounded : Icons.memory_rounded,
            size: 17,
            color: isMetal ? glass.mint : glass.amber,
          ),
          const SizedBox(width: 9),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  l10n.p2pDiagMetricRenderPipeline,
                  style: TextStyle(
                    fontSize: 10.5,
                    color: glass.textSecondary,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  pipelineLabel,
                  key: VibeIosDiagnosticsSheet.renderPipelineValueKey,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: glass.monoStyle(
                    fontSize: 11.5,
                    color: isMetal ? glass.mint : glass.textPrimary,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          Column(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              Text(
                l10n.p2pDiagMetricDecodeLatency,
                style: TextStyle(
                  fontSize: 10.5,
                  color: glass.textSecondary,
                ),
              ),
              const SizedBox(height: 2),
              Text(
                decodeText,
                key: VibeIosDiagnosticsSheet.decodeLatencyValueKey,
                style: glass.monoStyle(
                  fontSize: 11,
                  color: glass.textPrimary,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildTailscaleSection(
    VibeGlassTheme glass,
    VibeStrings l10n,
    Color sectionBg,
  ) {
    final snap = widget.snapshot;
    final pathRaw = (snap.tailscalePeerPath ?? '').trim().toLowerCase();
    final pathText = localizeVibeTailscalePeerPath(
      snap.tailscalePeerPath,
      snap.tailscaleDerpRegion,
      l10n,
    );
    final pathColor = switch (pathRaw) {
      'direct' => glass.mint,
      'peer_relay' || 'peerrelay' => glass.brandOrbitEnd,
      'derp' => glass.amber,
      _ => glass.textSecondary,
    };

    Widget row(String label, Widget trailing) => Row(
          children: [
            Text(
              label,
              style: TextStyle(fontSize: 11.5, color: glass.textSecondary),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Align(alignment: Alignment.centerRight, child: trailing),
            ),
          ],
        );

    return Container(
      key: VibeIosDiagnosticsSheet.tailscaleSectionKey,
      padding: const EdgeInsets.all(11),
      decoration: BoxDecoration(
        color: sectionBg,
        borderRadius: BorderRadius.circular(13),
        border: Border.all(
          color: snap.tailscaleZeroServer
              ? glass.mint.withAlpha(glass.isDark ? 95 : 70)
              : glass.divider,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          row(
            l10n.p2pDiagTailscaleStatusLabel,
            Text(
              snap.tailscaleDetected
                  ? l10n.p2pDiagTailscaleStatusDetected
                  : l10n.p2pDiagTailscaleStatusInactive,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 11.5,
                fontWeight: FontWeight.w600,
                color: snap.tailscaleDetected
                    ? glass.textPrimary
                    : glass.textMuted,
              ),
            ),
          ),
          const SizedBox(height: 6),
          row(
            l10n.p2pDiagTailscalePathLabel,
            Text(
              pathText,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: glass.monoStyle(
                fontSize: 11,
                color: pathColor,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
          const SizedBox(height: 6),
          row(
            l10n.p2pDiagTailscaleServerCostLabel,
            Text(
              snap.tailscaleZeroServer
                  ? l10n.p2pDiagTailscaleZeroServerBadge
                  : l10n.p2pDiagTailscaleServerAssisted,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 11.5,
                fontWeight: FontWeight.w700,
                color:
                    snap.tailscaleZeroServer ? glass.mint : glass.textSecondary,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildTopologyCard(
    VibeGlassTheme glass,
    VibeStrings l10n,
    Color sectionBg,
    String transportLabel,
  ) {
    final snap = widget.snapshot;
    final data = widget.qualityMonitorModel.data;
    final rttMs = data.delayMs ??
        (data.delay != null ? int.tryParse(data.delay!.trim()) : null) ??
        snap.qosWindowRttP95Ms;
    final rttText = rttMs != null ? '$rttMs ms' : '- ms';
    final isDirect = isP2pTransportLabel(transportLabel);
    final linkColor = isDirect ? glass.mint : glass.amber;

    final sanitizedIface = snap.localEgressIface != null &&
            snap.localEgressIface!.trim().isNotEmpty
        ? sanitizeVibeDiagnosticText(snap.localEgressIface!.trim())
        : null;

    return Container(
      key: VibeIosDiagnosticsSheet.topologyCardKey,
      padding: const EdgeInsets.all(11),
      decoration: BoxDecoration(
        color: sectionBg,
        borderRadius: BorderRadius.circular(13),
        border: Border.all(color: glass.divider),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            flex: 5,
            child: _TopologyColumn(
              title: l10n.p2pDiagLocalNode,
              nat: localizeVibeNatType(
                snap.localNat,
                l10n,
                stride: snap.localStride,
              ),
              ipv6Ready: snap.localIpv6Ready,
              upnpReady: snap.localUpnpReady,
              egressHint: snap.localEgressMasked.isNotEmpty
                  ? l10n.p2pDiagEgressMasked(snap.localEgressMasked.first)
                  : null,
              ifaceHint: sanitizedIface != null
                  ? l10n.p2pDiagPhysicalEgressIface(sanitizedIface)
                  : null,
              ifaceKey: VibeIosDiagnosticsSheet.localEgressIfaceKey,
              alignEnd: false,
            ),
          ),
          Expanded(
            flex: 4,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 6),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    transportLabel,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    textAlign: TextAlign.center,
                    style: glass.monoStyle(
                      fontSize: 10,
                      color: linkColor,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  const SizedBox(height: 4),
                  Row(
                    children: [
                      Expanded(
                        child: Container(
                          height: 1.6,
                          color: linkColor.withAlpha(155),
                        ),
                      ),
                      Icon(
                        Icons.arrow_forward_rounded,
                        size: 13,
                        color: linkColor,
                      ),
                    ],
                  ),
                  const SizedBox(height: 3),
                  Text(
                    rttText,
                    style: glass.monoStyle(
                      fontSize: 10,
                      color: glass.textSecondary,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ],
              ),
            ),
          ),
          Expanded(
            flex: 5,
            child: _TopologyColumn(
              title: l10n.p2pDiagRemoteNode,
              nat: localizeVibeNatType(
                snap.remoteNat,
                l10n,
                stride: snap.remoteStride,
              ),
              ipv6Ready: snap.remoteIpv6Ready,
              upnpReady: snap.remoteUpnpReady,
              egressHint: null,
              ifaceHint: null,
              ifaceKey: null,
              alignEnd: true,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildPathComparisonCard(
    VibeGlassTheme glass,
    VibeStrings l10n,
    Color sectionBg,
    String transportLabel,
  ) {
    final snap = widget.snapshot;
    final data = widget.qualityMonitorModel.data;
    final currentRttMs = data.delayMs ??
        (data.delay != null ? int.tryParse(data.delay!.trim()) : null) ??
        snap.qosWindowRttP95Ms;
    final currentLossPct =
        snap.effectiveLossPct ?? data.packetLossPct ?? snap.qosWindowLossPct;
    final currentScore = snap.qosPathScore ??
        (currentRttMs != null
            ? computeVibePathScore(currentRttMs, currentLossPct ?? 0.0)
            : null);

    final probeStatus = snap.backupRelayProbeStatus.trim().toLowerCase();
    final isProbing =
        widget.isProbingBackupRelay || _probingBackup || probeStatus == 'probing';
    final backupRttMs = snap.backupRelayRttMs;
    final backupScore = (!isProbing && probeStatus == 'ok')
        ? (snap.backupRelayScore ??
            (backupRttMs != null ? computeVibePathScore(backupRttMs, 0.0) : null))
        : null;

    final isOnBackupRelay =
        snap.activeRelayMode.trim().toLowerCase() == 'backup' &&
            widget.currentlyDirect != true;
    final canSwitchToBackup = !isOnBackupRelay && !snap.policyRelay;

    final tileSurface = glass.isDark
        ? const Color.fromRGBO(255, 255, 255, 0.035)
        : const Color.fromRGBO(255, 255, 255, 0.88);

    return Container(
      key: VibeIosDiagnosticsSheet.pathComparisonCardKey,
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
              Expanded(
                child: Container(
                  padding: const EdgeInsets.all(9),
                  decoration: BoxDecoration(
                    color: tileSurface,
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(color: glass.divider),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        l10n.p2pDiagCurrentPathLabel,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 10.5,
                          fontWeight: FontWeight.w700,
                          color: glass.textSecondary,
                        ),
                      ),
                      const SizedBox(height: 3),
                      Text(
                        transportLabel,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: glass.monoStyle(
                          fontSize: 10.5,
                          color: isP2pTransportLabel(transportLabel)
                              ? glass.mint
                              : glass.amber,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        currentScore != null
                            ? l10n.p2pDiagPathScore(currentScore.round())
                            : '-',
                        style: glass.monoStyle(
                          fontSize: 10.5,
                          color: glass.textPrimary,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Container(
                  padding: const EdgeInsets.all(9),
                  decoration: BoxDecoration(
                    color: tileSurface,
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(color: glass.divider),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Expanded(
                            child: Text(
                              l10n.p2pDiagBackupRelayLabel,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 10.5,
                                fontWeight: FontWeight.w700,
                                color: glass.textSecondary,
                              ),
                            ),
                          ),
                          if (widget.onProbeBackupRelay != null)
                            InkWell(
                              key: VibeIosDiagnosticsSheet
                                  .probeBackupRelayButtonKey,
                              onTap:
                                  isProbing ? null : _handleProbeBackupRelay,
                              borderRadius: BorderRadius.circular(999),
                              child: Padding(
                                padding: const EdgeInsets.all(4),
                                child: Icon(
                                  Icons.refresh_rounded,
                                  size: 15,
                                  color: glass.brandOrbitStart,
                                ),
                              ),
                            ),
                        ],
                      ),
                      const SizedBox(height: 3),
                      Text(
                        isProbing
                            ? l10n.p2pDiagBackupProbeProbing
                            : (probeStatus == 'ok' && backupRttMs != null
                                ? '$backupRttMs ms'
                                : (probeStatus == 'timeout'
                                    ? l10n.p2pDiagBackupProbeTimeout
                                    : (probeStatus == 'unreachable'
                                        ? l10n.p2pDiagBackupProbeUnreachable
                                        : l10n.p2pDiagBackupProbeIdle))),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: glass.monoStyle(
                          fontSize: 10.5,
                          color: glass.textPrimary,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        backupScore != null
                            ? l10n.p2pDiagPathScore(backupScore.round())
                            : '-',
                        style: glass.monoStyle(
                          fontSize: 10.5,
                          color: glass.mint,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
          if (canSwitchToBackup) ...[
            const SizedBox(height: 8),
            _IosDiagActionButton(
              key: VibeIosDiagnosticsSheet.switchBackupRelayButtonKey,
              label: l10n.p2pDiagSwitchToBackupButton,
              icon: Icons.swap_horiz_rounded,
              textColor: glass.brandOrbitStart,
              backgroundColor: glass.brandSoft,
              borderColor: glass.brandOrbitStart.withAlpha(110),
              onPressed: _switchingRelay ? null : _handleQuickSwitchRelay,
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildAttemptsSection(
    VibeGlassTheme glass,
    VibeStrings l10n,
    Color sectionBg,
  ) {
    final attempts = widget.snapshot.attempts;
    return Container(
      key: VibeIosDiagnosticsSheet.attemptsListKey,
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: sectionBg,
        borderRadius: BorderRadius.circular(13),
        border: Border.all(color: glass.divider),
      ),
      child: attempts.isEmpty
          ? Text(
              l10n.p2pDiagAttemptsEmpty,
              style: TextStyle(fontSize: 11.5, color: glass.textMuted),
            )
          : Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                for (int i = 0; i < attempts.length; i++) ...[
                  if (i > 0) Divider(height: 12, color: glass.divider),
                  _buildAttemptRow(glass, l10n, attempts[i]),
                ],
              ],
            ),
    );
  }

  Widget _buildAttemptRow(
    VibeGlassTheme glass,
    VibeStrings l10n,
    VibePunchAttempt a,
  ) {
    final st = a.status.trim().toLowerCase();
    final Color statusColor;
    final IconData statusIcon;
    if (st == 'succeeded' || st == 'success' || st == 'ok') {
      statusColor = glass.mint;
      statusIcon = Icons.check_circle_rounded;
    } else if (st == 'in_progress' || st == 'running' || st == 'probing') {
      statusColor = glass.brandOrbitStart;
      statusIcon = Icons.sync_rounded;
    } else if (st == 'skipped' || st == 'cooldown') {
      statusColor = glass.textMuted;
      statusIcon = Icons.remove_circle_outline_rounded;
    } else {
      statusColor = glass.amber;
      statusIcon = Icons.error_outline_rounded;
    }

    final statusLabel = localizeVibeAttemptStatus(a.status, l10n);
    final reasonLabel = a.reasonCode.isNotEmpty
        ? localizeVibeReasonCode(a.reasonCode, l10n)
        : '';

    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.only(top: 1),
          child: Icon(statusIcon, size: 14, color: statusColor),
        ),
        const SizedBox(width: 7),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      a.layer,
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
                    a.durationMs > 0 ? '${a.durationMs}ms' : '',
                    style: glass.monoStyle(
                      fontSize: 10,
                      color: glass.textMuted,
                    ),
                  ),
                ],
              ),
              Text(
                reasonLabel.isNotEmpty
                    ? '$statusLabel · $reasonLabel'
                    : statusLabel,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 10.5, color: glass.textSecondary),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildTelemetrySection(
    VibeGlassTheme glass,
    VibeStrings l10n,
    Color sectionBg,
  ) {
    final data = widget.qualityMonitorModel.data;
    final snap = widget.snapshot;
    final rttMs = data.delayMs ??
        (data.delay != null ? int.tryParse(data.delay!.trim()) : null);
    final effectiveLoss = snap.effectiveLossPct ?? data.packetLossPct;
    final codecText = [
      if (data.codecFormat != null && data.codecFormat!.trim().isNotEmpty)
        data.codecFormat!.trim(),
      if (data.chroma != null && data.chroma!.trim().isNotEmpty)
        data.chroma!.trim(),
    ].join(' ');

    final cells = <(String, String)>[
      (l10n.p2pDiagMetricSpeed, formatSpeedMbps(data.speedBps, data.speed)),
      (l10n.p2pDiagMetricRtt, rttMs != null ? '$rttMs ms' : '-'),
      (
        l10n.p2pDiagMetricFrameDelay,
        data.frameDelayMs != null ? '${data.frameDelayMs} ms' : '-',
      ),
      (
        l10n.p2pDiagMetricLoss,
        effectiveLoss != null ? '${effectiveLoss.toStringAsFixed(1)}%' : '-',
      ),
      (l10n.p2pDiagMetricTraffic, formatTrafficBytes(data.totalBytes)),
      (l10n.p2pDiagMetricCodec, codecText.isNotEmpty ? codecText : '-'),
    ];

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Container(
          key: VibeIosDiagnosticsSheet.telemetryGridKey,
          padding: const EdgeInsets.all(10),
          decoration: BoxDecoration(
            color: sectionBg,
            borderRadius: BorderRadius.circular(13),
            border: Border.all(color: glass.divider),
          ),
          child: Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final (label, val) in cells)
                SizedBox(
                  width: 102,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        label,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 10,
                          color: glass.textSecondary,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        val,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: glass.monoStyle(
                          fontSize: 11.5,
                          color: glass.textPrimary,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ],
                  ),
                ),
            ],
          ),
        ),
        const SizedBox(height: 8),
        Container(
          key: VibeIosDiagnosticsSheet.fecProtectionStripKey,
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
          decoration: BoxDecoration(
            color: sectionBg,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: glass.divider),
          ),
          child: Wrap(
            spacing: 8,
            runSpacing: 6,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Icon(
                Icons.shield_outlined,
                size: 14,
                color: snap.fecEnabled ? glass.mint : glass.textSecondary,
              ),
              Text(
                snap.fecEnabled
                    ? l10n.p2pDiagFecModeBadge(snap.fecMode)
                    : l10n.p2pDiagFecBypassBadge,
                style: glass.monoStyle(
                  fontSize: 10.5,
                  color: snap.fecEnabled ? glass.mint : glass.textSecondary,
                  fontWeight: FontWeight.w700,
                ),
              ),
              if (snap.fecRecoveredPackets > 0)
                Text(
                  l10n.p2pDiagFecRecovered(snap.fecRecoveredPackets),
                  style: TextStyle(fontSize: 10.5, color: glass.textSecondary),
                ),
              if (snap.fastInputActive)
                Container(
                  key: VibeIosDiagnosticsSheet.fastInputPillKey,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 7,
                    vertical: 2,
                  ),
                  decoration: BoxDecoration(
                    color: glass.mintSoft,
                    borderRadius: BorderRadius.circular(glass.pillRadius),
                  ),
                  child: Text(
                    l10n.p2pDiagFastInputBadge,
                    style: glass.monoStyle(
                      fontSize: 10,
                      color: glass.mint,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildActionsSection(
    VibeGlassTheme glass,
    VibeStrings l10n,
    Color sectionBg,
    String transportLabel,
  ) {
    final snap = widget.snapshot;
    final cooldownSec = snap.manualRetryCooldownMs > 0
        ? (snap.manualRetryCooldownMs / 1000).ceil()
        : 0;
    final canRetry = widget.onManualRetry != null &&
        !widget.isRetrying &&
        cooldownSec == 0 &&
        !snap.tempForceRelay &&
        !snap.policyRelay;

    final retryLabel = widget.isRetrying
        ? l10n.p2pDiagRetryingButton
        : (cooldownSec > 0
            ? l10n.p2pDiagRetryCooldown(cooldownSec)
            : l10n.p2pDiagRetryButton);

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
          Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      l10n.p2pDiagTempForceRelayTitle,
                      style: TextStyle(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w600,
                        color: glass.textPrimary,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      snap.policyRelay
                          ? l10n.p2pDiagPolicyRelayLockedSubtitle
                          : l10n.p2pDiagTempForceRelaySubtitle,
                      style: TextStyle(
                        fontSize: 11,
                        color: glass.textSecondary,
                      ),
                    ),
                  ],
                ),
              ),
              Switch.adaptive(
                key: VibeIosDiagnosticsSheet.tempForceRelaySwitchKey,
                value: snap.policyRelay || snap.tempForceRelay,
                onChanged: (snap.policyRelay ||
                        _togglingForceRelay ||
                        widget.onToggleTempForceRelay == null)
                    ? null
                    : _handleTempForceRelay,
              ),
            ],
          ),
          const SizedBox(height: 10),
          Row(
            children: [
              Expanded(
                child: _IosDiagActionButton(
                  key: VibeIosDiagnosticsSheet.retryButtonKey,
                  label: retryLabel,
                  icon: Icons.refresh_rounded,
                  textColor:
                      canRetry ? glass.brandOrbitStart : glass.textMuted,
                  backgroundColor:
                      canRetry ? glass.brandSoft : glass.glassSurface,
                  borderColor: canRetry
                      ? glass.brandOrbitStart.withAlpha(110)
                      : glass.divider,
                  onPressed: canRetry ? () => widget.onManualRetry!() : null,
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: _IosDiagActionButton(
                  key: VibeIosDiagnosticsSheet.copyReportButtonKey,
                  label: _copied
                      ? l10n.p2pDiagReportCopiedButton
                      : l10n.p2pDiagCopyReportButton,
                  icon: _copied
                      ? Icons.check_rounded
                      : Icons.copy_all_rounded,
                  textColor: _copied ? glass.mint : glass.textPrimary,
                  backgroundColor:
                      _copied ? glass.mintSoft : glass.glassElevated,
                  borderColor: _copied
                      ? glass.mint.withAlpha(110)
                      : glass.divider,
                  onPressed: () => _handleCopyReport(l10n, transportLabel),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _TopologyColumn extends StatelessWidget {
  const _TopologyColumn({
    required this.title,
    required this.nat,
    required this.ipv6Ready,
    required this.upnpReady,
    required this.egressHint,
    required this.ifaceHint,
    required this.ifaceKey,
    required this.alignEnd,
  });

  final String title;
  final String nat;
  final bool ipv6Ready;
  final bool upnpReady;
  final String? egressHint;
  final String? ifaceHint;
  final Key? ifaceKey;
  final bool alignEnd;

  @override
  Widget build(BuildContext context) {
    final glass = VibeGlassTheme.of(context);
    final align = alignEnd ? CrossAxisAlignment.end : CrossAxisAlignment.start;
    final textAlign = alignEnd ? TextAlign.end : TextAlign.start;

    return Column(
      crossAxisAlignment: align,
      children: [
        Text(
          title,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          textAlign: textAlign,
          style: TextStyle(
            fontSize: 10.5,
            fontWeight: FontWeight.w700,
            color: glass.textSecondary,
          ),
        ),
        const SizedBox(height: 3),
        Text(
          nat,
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
          textAlign: textAlign,
          style: TextStyle(
            fontSize: 11.5,
            fontWeight: FontWeight.w700,
            color: glass.textPrimary,
          ),
        ),
        const SizedBox(height: 4),
        Wrap(
          alignment: alignEnd ? WrapAlignment.end : WrapAlignment.start,
          spacing: 4,
          runSpacing: 4,
          children: [
            _MiniTag(label: 'IPv6', active: ipv6Ready),
            _MiniTag(label: 'UPnP', active: upnpReady),
          ],
        ),
        if (ifaceHint != null) ...[
          const SizedBox(height: 4),
          Text(
            ifaceHint!,
            key: ifaceKey,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            textAlign: textAlign,
            style: glass.monoStyle(fontSize: 9.5, color: glass.textSecondary),
          ),
        ],
        if (egressHint != null) ...[
          const SizedBox(height: 2),
          Text(
            egressHint!,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            textAlign: textAlign,
            style: glass.monoStyle(fontSize: 9.5, color: glass.textMuted),
          ),
        ],
      ],
    );
  }
}

class _MiniTag extends StatelessWidget {
  const _MiniTag({required this.label, required this.active});

  final String label;
  final bool active;

  @override
  Widget build(BuildContext context) {
    final glass = VibeGlassTheme.of(context);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1.5),
      decoration: BoxDecoration(
        color: active ? glass.mintSoft : glass.divider,
        borderRadius: BorderRadius.circular(5),
      ),
      child: Text(
        label,
        style: glass.monoStyle(
          fontSize: 9,
          color: active ? glass.mint : glass.textMuted,
          fontWeight: FontWeight.w700,
        ),
      ),
    );
  }
}

class _IosDiagActionButton extends StatelessWidget {
  const _IosDiagActionButton({
    super.key,
    required this.label,
    required this.icon,
    required this.textColor,
    required this.backgroundColor,
    required this.borderColor,
    required this.onPressed,
  });

  final String label;
  final IconData icon;
  final Color textColor;
  final Color backgroundColor;
  final Color borderColor;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onPressed,
      borderRadius: BorderRadius.circular(12),
      child: ConstrainedBox(
        constraints: const BoxConstraints(minWidth: 44, minHeight: 44),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 10),
          decoration: BoxDecoration(
            color: backgroundColor,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: borderColor),
          ),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(icon, size: 15, color: textColor),
              const SizedBox(width: 6),
              Flexible(
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                    color: textColor,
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
