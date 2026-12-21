import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_hbb/common/vibe_benchmark_recorder.dart';
import 'package:flutter_hbb/common/vibe_glass/vibe_glass_theme.dart';
import 'package:flutter_hbb/common/vibe_glass/vibe_glass_widgets.dart';
import 'package:flutter_hbb/common/vibe_l10n/vibe_l10n.dart';
import 'package:flutter_hbb/common/vibe_p2p_diagnostics.dart';
import 'package:flutter_hbb/common/vibe_quality.dart';
import 'package:flutter_hbb/models/model.dart';

/// Floating Liquid Glass P2P Link & Punch Diagnostics popover card rendered
/// below the top display tab bar when the user clicks [VibeNetworkHud].
///
/// Deliberately uses zero per-frame blur layers over the 60fps remote canvas
/// while matching `VibeGlassTheme` Light and Dark palettes with crisp contrast.
class VibeP2pDiagnosticsCard extends StatefulWidget {
  const VibeP2pDiagnosticsCard({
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
    this.benchmarkRecorder,
    this.onStartBenchmark,
    this.onCopyBenchmarkReport,
    this.onEditTailscalePolicy,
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
  final VibeBenchmarkRecorder? benchmarkRecorder;
  final VoidCallback? onStartBenchmark;
  final Future<void> Function(String card)? onCopyBenchmarkReport;
  final VoidCallback? onEditTailscalePolicy;
  final bool? isNativeMetalActive;
  final bool? isGpuTextureActive;

  static const Key cardKey = Key('vibe_p2p_diag_card');
  static const Key closeButtonKey = Key('vibe_p2p_diag_close');
  static const Key transportBadgeKey = Key('vibe_p2p_diag_transport_badge');
  static const Key tailscaleSectionKey = Key('vibe_p2p_diag_tailscale_section');
  static const Key tailscaleZeroServerBadgeKey =
      Key('vibe_p2p_diag_tailscale_zero_server');
  static const Key tailscaleEditPolicyButtonKey =
      Key('vibe_p2p_diag_tailscale_edit_policy');
  static const Key qosAlertStripKey = Key('vibe_p2p_diag_qos_strip');
  static const Key qosSwitchRelayButtonKey = Key('vibe_p2p_diag_qos_switch');
  static const Key topologyCardKey = Key('vibe_p2p_diag_topology');
  static const Key localEgressIfaceKey = Key('vibe_p2p_diag_local_egress_iface');
  static const Key pathComparisonCardKey = Key('vibe_p2p_diag_path_comparison');
  static const Key currentPathTileKey = Key('vibe_p2p_diag_current_path_tile');
  static const Key backupRelayTileKey = Key('vibe_p2p_diag_backup_relay_tile');
  static const Key probeBackupRelayButtonKey =
      Key('vibe_p2p_diag_probe_backup_btn');
  static const Key switchBackupRelayButtonKey =
      Key('vibe_p2p_diag_switch_backup_btn');
  static const Key unreachableBannerKey = Key('vibe_p2p_diag_unreachable');
  static const Key attemptsListKey = Key('vibe_p2p_diag_attempts');
  static const Key telemetryGridKey = Key('vibe_p2p_diag_telemetry');
  static const Key renderPipelineStripKey =
      Key('vibe_p2p_diag_render_pipeline_strip');
  static const Key renderPipelineBadgeKey =
      Key('vibe_p2p_diag_render_pipeline_badge');
  static const Key decodeLatencyValueKey =
      Key('vibe_p2p_diag_decode_latency_value');
  static const Key fecProtectionStripKey =
      Key('vibe_p2p_diag_fec_protection_strip');
  static const Key fecModeBadgeKey = Key('vibe_p2p_diag_fec_mode_badge');
  static const Key fecLossComparisonKey = Key('vibe_p2p_diag_fec_loss_cmp');
  static const Key fecRecoveredBadgeKey = Key('vibe_p2p_diag_fec_recovered');
  static const Key fastInputPillKey = Key('vibe_p2p_diag_fast_input_pill');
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
  bool _probingBackupRelay = false;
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

  void _handleStartBenchmark(String transportLabel) {
    _latestSnapshot = widget.snapshot;
    _latestTransportLabel = transportLabel;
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

  Future<void> _handleProbeBackupRelay({bool force = true}) async {
    if (_probingBackupRelay ||
        widget.isProbingBackupRelay ||
        widget.onProbeBackupRelay == null) {
      return;
    }
    setState(() => _probingBackupRelay = true);
    try {
      await widget.onProbeBackupRelay!(force: force);
    } finally {
      if (mounted) setState(() => _probingBackupRelay = false);
    }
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
                ? math.min(410.0, math.max(280.0, constraints.maxWidth))
                : 410.0;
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
                          final transportLabel = _resolveTransportBadge(l10n);
                          final qosDegraded =
                              (widget.qualityMonitorModel.qosDegraded ||
                                      widget.snapshot.qosDegraded) &&
                                  widget.currentlyDirect == true;
                          return Column(
                            mainAxisSize: MainAxisSize.min,
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              _buildHeader(glass, l10n, transportLabel),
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
                                      if (widget
                                          .snapshot.showTailscaleSection) ...[
                                        _buildSectionTitle(
                                          glass,
                                          l10n.p2pDiagTailscaleSection,
                                        ),
                                        const SizedBox(height: 6),
                                        _buildTailscaleSection(
                                          glass,
                                          l10n,
                                          sectionBg,
                                        ),
                                        const SizedBox(height: 12),
                                      ],
                                      _buildSectionTitle(
                                        glass,
                                        l10n.p2pDiagTopologySection,
                                      ),
                                      const SizedBox(height: 6),
                                      _buildTopologyCard(
                                        glass,
                                        l10n,
                                        sectionBg,
                                        transportLabel,
                                      ),
                                      if (widget
                                          .snapshot.backupRelayConfigured) ...[
                                        const SizedBox(height: 12),
                                        _buildSectionTitle(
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
                                      _buildSectionTitle(
                                        glass,
                                        l10n.p2pDiagAttemptsSection,
                                      ),
                                      const SizedBox(height: 6),
                                      _buildAttemptsSection(
                                        glass,
                                        l10n,
                                        sectionBg,
                                      ),
                                      const SizedBox(height: 12),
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
                                      if (widget.benchmarkRecorder != null) ...[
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
                                          transportLabel,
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
                ),
              ),
            );
          },
        ),
      ),
    );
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
              Icons.hub_outlined,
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
              transportLabel,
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

  Widget _buildQosAlertStrip(VibeGlassTheme glass, VibeStrings l10n) {
    final reason = widget.qualityMonitorModel.qosDegradedReason ??
        widget.snapshot.qosDegradedReason;
    final reasonText = localizeVibeQosDegradedReason(reason, l10n);
    final switchLabel = widget.snapshot.backupRelayConfigured
        ? l10n.p2pQosAlertSwitchBackupRelay
        : l10n.p2pQosAlertSwitchRelay;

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
            label: switchLabel,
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
    final policyText = localizeVibeTailscalePolicy(snap.tailscalePolicy, l10n);
    final effectivePolicyText =
        policyText.isNotEmpty ? policyText : l10n.tailscalePolicyAuto;

    Widget buildRow(String label, Widget trailing) {
      return Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          Text(
            label,
            style: TextStyle(
              fontSize: 11,
              color: glass.textSecondary,
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Align(
              alignment: Alignment.centerRight,
              child: trailing,
            ),
          ),
        ],
      );
    }

    return Container(
      key: VibeP2pDiagnosticsCard.tailscaleSectionKey,
      padding: const EdgeInsets.all(11),
      decoration: BoxDecoration(
        color: sectionBg,
        borderRadius: BorderRadius.circular(13),
        border: Border.all(
          color: snap.tailscaleZeroServer
              ? glass.mint.withAlpha(glass.isDark ? 95 : 70)
              : glass.divider,
          width: 1,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          buildRow(
            l10n.p2pDiagTailscaleStatusLabel,
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  width: 6,
                  height: 6,
                  decoration: BoxDecoration(
                    color: snap.tailscaleDetected ? glass.mint : glass.textMuted,
                    shape: BoxShape.circle,
                  ),
                ),
                const SizedBox(width: 5),
                Flexible(
                  child: Text(
                    snap.tailscaleDetected
                        ? l10n.p2pDiagTailscaleStatusDetected
                        : l10n.p2pDiagTailscaleStatusInactive,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w600,
                      color: snap.tailscaleDetected
                          ? glass.textPrimary
                          : glass.textMuted,
                    ),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 6),
          buildRow(
            l10n.p2pDiagTailscalePathLabel,
            Text(
              pathText,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: glass.monoStyle(
                fontSize: 10.5,
                color: pathColor,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
          const SizedBox(height: 6),
          buildRow(
            l10n.p2pDiagTailscaleServerCostLabel,
            snap.tailscaleZeroServer
                ? Container(
                    key: VibeP2pDiagnosticsCard.tailscaleZeroServerBadgeKey,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 7,
                      vertical: 2,
                    ),
                    decoration: BoxDecoration(
                      color: glass.mintSoft,
                      borderRadius: BorderRadius.circular(glass.pillRadius),
                      border: Border.all(
                        color: glass.mint.withAlpha(glass.isDark ? 105 : 80),
                        width: 0.85,
                      ),
                    ),
                    child: Text(
                      l10n.p2pDiagTailscaleZeroServerBadge,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 10.5,
                        fontWeight: FontWeight.w700,
                        color: glass.mint,
                      ),
                    ),
                  )
                : Text(
                    l10n.p2pDiagTailscaleServerAssisted,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 11,
                      color: glass.textSecondary,
                    ),
                  ),
          ),
          const SizedBox(height: 7),
          Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              Text(
                l10n.p2pDiagTailscalePolicyLabel,
                style: TextStyle(
                  fontSize: 11,
                  color: glass.textSecondary,
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  effectivePolicyText,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  textAlign: TextAlign.right,
                  style: TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w600,
                    color: glass.textPrimary,
                  ),
                ),
              ),
              if (widget.onEditTailscalePolicy != null) ...[
                const SizedBox(width: 8),
                VibeGlassCapsule(
                  key: VibeP2pDiagnosticsCard.tailscaleEditPolicyButtonKey,
                  label: l10n.p2pDiagTailscaleEditPolicyButton,
                  padding:
                      const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                  fontSize: 10.5,
                  fontWeight: FontWeight.w600,
                  textColor: glass.brandOrbitStart,
                  backgroundColor: glass.brandSoft,
                  borderColor:
                      glass.brandOrbitStart.withAlpha(glass.isDark ? 95 : 65),
                  onPressed: widget.onEditTailscalePolicy,
                ),
              ],
            ],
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
    final isPeerRelay = isTailscalePeerRelayLabel(transportLabel, l10n);
    final linkColor = isDirect
        ? glass.mint
        : (isPeerRelay ? glass.brandOrbitEnd : glass.amber);

    final sanitizedEgressIface = snap.localEgressIface != null &&
            snap.localEgressIface!.trim().isNotEmpty
        ? sanitizeVibeDiagnosticText(snap.localEgressIface!.trim())
        : null;

    return Container(
      key: VibeP2pDiagnosticsCard.topologyCardKey,
      padding: const EdgeInsets.all(11),
      decoration: BoxDecoration(
        color: sectionBg,
        borderRadius: BorderRadius.circular(13),
        border: Border.all(color: glass.divider, width: 1),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            flex: 5,
            child: _TopologyPeerNode(
              title: l10n.p2pDiagLocalNode,
              natLabel: localizeVibeNatType(
                snap.localNat,
                l10n,
                stride: snap.localStride,
              ),
              ipv6Ready: snap.localIpv6Ready,
              upnpReady: snap.localUpnpReady,
              egressIfaceHint: sanitizedEgressIface != null
                  ? l10n.p2pDiagPhysicalEgressIface(sanitizedEgressIface)
                  : null,
              egressIfaceKey: VibeP2pDiagnosticsCard.localEgressIfaceKey,
              egressHint: snap.localEgressMasked.isNotEmpty
                  ? l10n.p2pDiagEgressMasked(snap.localEgressMasked.first)
                  : null,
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
            child: _TopologyPeerNode(
              title: l10n.p2pDiagRemoteNode,
              natLabel: localizeVibeNatType(
                snap.remoteNat,
                l10n,
                stride: snap.remoteStride,
              ),
              ipv6Ready: snap.remoteIpv6Ready,
              upnpReady: snap.remoteUpnpReady,
              egressIfaceHint: null,
              egressIfaceKey: null,
              egressHint: null,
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
    final isProbing = widget.isProbingBackupRelay ||
        _probingBackupRelay ||
        probeStatus == 'probing';
    final backupRttMs = snap.backupRelayRttMs;
    final backupScore = (!isProbing && probeStatus == 'ok')
        ? (snap.backupRelayScore ??
            (backupRttMs != null ? computeVibePathScore(backupRttMs, 0.0) : null))
        : null;

    final currentPreferred =
        currentScore != null && backupScore != null && currentScore < backupScore;
    final backupPreferred =
        currentScore != null && backupScore != null && backupScore < currentScore;

    final isOnBackupRelay =
        snap.activeRelayMode.trim().toLowerCase() == 'backup' &&
            widget.currentlyDirect != true;
    final canSwitchToBackup = !isOnBackupRelay && !snap.policyRelay;
    final cooldownSec = snap.qosSwitchCooldownMs > 0
        ? (snap.qosSwitchCooldownMs / 1000).ceil()
        : 0;

    final tileSurface = glass.isDark
        ? const Color.fromRGBO(255, 255, 255, 0.035)
        : const Color.fromRGBO(255, 255, 255, 0.86);

    final currentRttText = currentRttMs != null ? '$currentRttMs ms' : '-';
    final currentLossText =
        currentLossPct != null ? '${currentLossPct.toStringAsFixed(1)}%' : '-';
    final currentMetricsLine = '$currentRttText · $currentLossText';

    Widget buildScoreChip(double score, {required bool highlighted}) {
      final fg = highlighted ? glass.mint : glass.textSecondary;
      final bg = highlighted ? glass.mintSoft : glass.divider;
      return Container(
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
        decoration: BoxDecoration(
          color: bg,
          borderRadius: BorderRadius.circular(glass.pillRadius),
        ),
        child: Text(
          l10n.p2pDiagPathScore(score.round()),
          style: glass.monoStyle(
            fontSize: 10,
            color: fg,
            fontWeight: FontWeight.w700,
          ),
        ),
      );
    }

    Widget buildPreferredPill() {
      return Container(
        padding: const EdgeInsets.symmetric(horizontal: 5.5, vertical: 1.5),
        decoration: BoxDecoration(
          color: glass.mintSoft,
          borderRadius: BorderRadius.circular(glass.pillRadius),
        ),
        child: Text(
          l10n.p2pDiagPathPreferredBadge,
          style: TextStyle(
            fontSize: 9.5,
            fontWeight: FontWeight.w700,
            color: glass.mint,
          ),
        ),
      );
    }

    Widget buildBackupMetrics() {
      if (isProbing) {
        return Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            SizedBox(
              width: 10,
              height: 10,
              child: CircularProgressIndicator(
                strokeWidth: 1.5,
                valueColor:
                    AlwaysStoppedAnimation<Color>(glass.brandOrbitStart),
              ),
            ),
            const SizedBox(width: 5),
            Flexible(
              child: Text(
                l10n.p2pDiagBackupProbeProbing,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 10.5,
                  color: glass.textSecondary,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          ],
        );
      }
      if (probeStatus == 'ok' && backupRttMs != null) {
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              '$backupRttMs ms · 0.0%',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: glass.monoStyle(
                fontSize: 11,
                color: _severityColor(glass, classifyRttSeverity(backupRttMs)) ??
                    glass.textPrimary,
                fontWeight: FontWeight.w700,
              ),
            ),
            if (backupScore != null) ...[
              const SizedBox(height: 5),
              buildScoreChip(backupScore, highlighted: backupPreferred),
            ],
          ],
        );
      }
      final String statusText;
      final Color statusColor;
      switch (probeStatus) {
        case 'timeout':
          statusText = l10n.p2pDiagBackupProbeTimeout;
          statusColor = glass.amber;
          break;
        case 'unreachable':
          statusText = l10n.p2pDiagBackupProbeUnreachable;
          statusColor = glass.coral;
          break;
        default:
          statusText = l10n.p2pDiagBackupProbeIdle;
          statusColor = glass.textMuted;
      }
      return Text(
        statusText,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(
          fontSize: 11,
          color: statusColor,
          fontWeight: FontWeight.w600,
        ),
      );
    }

    final showBottomBar = isOnBackupRelay || canSwitchToBackup || cooldownSec > 0;

    return Container(
      key: VibeP2pDiagnosticsCard.pathComparisonCardKey,
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: sectionBg,
        borderRadius: BorderRadius.circular(13),
        border: Border.all(color: glass.divider),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          IntrinsicHeight(
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Expanded(
                  child: Container(
                    key: VibeP2pDiagnosticsCard.currentPathTileKey,
                    padding: const EdgeInsets.all(9),
                    decoration: BoxDecoration(
                      color: tileSurface,
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(
                        color: currentPreferred
                            ? glass.mint.withAlpha(glass.isDark ? 145 : 125)
                            : glass.divider,
                        width: currentPreferred ? 1.15 : 1,
                      ),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Expanded(
                              child: Text(
                                l10n.p2pDiagCurrentPathLabel,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 10.5,
                                  fontWeight: FontWeight.w700,
                                  color: glass.textSecondary,
                                ),
                              ),
                            ),
                            if (currentPreferred) ...[
                              const SizedBox(width: 4),
                              buildPreferredPill(),
                            ],
                          ],
                        ),
                        const SizedBox(height: 3),
                        Text(
                          transportLabel,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: glass.monoStyle(
                            fontSize: 10,
                            color: isP2pTransportLabel(transportLabel)
                                ? glass.mint
                                : glass.amber,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        const SizedBox(height: 4),
                        Text(
                          currentMetricsLine,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: glass.monoStyle(
                            fontSize: 11,
                            color: glass.textPrimary,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        if (currentScore != null) ...[
                          const SizedBox(height: 5),
                          buildScoreChip(
                            currentScore,
                            highlighted: currentPreferred,
                          ),
                        ],
                      ],
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Container(
                    key: VibeP2pDiagnosticsCard.backupRelayTileKey,
                    padding: const EdgeInsets.all(9),
                    decoration: BoxDecoration(
                      color: tileSurface,
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(
                        color: backupPreferred
                            ? glass.mint.withAlpha(glass.isDark ? 145 : 125)
                            : glass.divider,
                        width: backupPreferred ? 1.15 : 1,
                      ),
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
                            if (backupPreferred) ...[
                              const SizedBox(width: 4),
                              buildPreferredPill(),
                            ],
                            const SizedBox(width: 2),
                            Tooltip(
                              message: l10n.p2pDiagBackupProbeRefreshTooltip,
                              child: InkWell(
                                key: VibeP2pDiagnosticsCard
                                    .probeBackupRelayButtonKey,
                                onTap: isProbing ||
                                        widget.onProbeBackupRelay == null
                                    ? null
                                    : () => unawaited(
                                          _handleProbeBackupRelay(force: true),
                                        ),
                                borderRadius: BorderRadius.circular(6),
                                child: Padding(
                                  padding: const EdgeInsets.all(3),
                                  child: Icon(
                                    Icons.refresh_rounded,
                                    size: 13.5,
                                    color: isProbing
                                        ? glass.textMuted
                                        : glass.textSecondary,
                                  ),
                                ),
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 6),
                        buildBackupMetrics(),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
          if (showBottomBar) ...[
            const SizedBox(height: 8),
            Row(
              children: [
                if (cooldownSec > 0)
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 7,
                      vertical: 3,
                    ),
                    decoration: BoxDecoration(
                      color: glass.amberSoft,
                      borderRadius: BorderRadius.circular(glass.pillRadius),
                    ),
                    child: Text(
                      l10n.p2pDiagSwitchCooldownBadge(cooldownSec),
                      style: glass.monoStyle(
                        fontSize: 10,
                        color: glass.amber,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                const Spacer(),
                if (isOnBackupRelay)
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 3.5,
                    ),
                    decoration: BoxDecoration(
                      color: glass.mintSoft,
                      borderRadius: BorderRadius.circular(glass.pillRadius),
                      border: Border.all(
                        color: glass.mint.withAlpha(glass.isDark ? 110 : 85),
                        width: 0.9,
                      ),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          Icons.check_circle_outline_rounded,
                          size: 12,
                          color: glass.mint,
                        ),
                        const SizedBox(width: 4),
                        Text(
                          l10n.p2pDiagPathActiveBadge,
                          style: TextStyle(
                            fontSize: 10.5,
                            fontWeight: FontWeight.w700,
                            color: glass.mint,
                          ),
                        ),
                      ],
                    ),
                  )
                else if (canSwitchToBackup)
                  VibeGlassCapsule(
                    key: VibeP2pDiagnosticsCard.switchBackupRelayButtonKey,
                    label: l10n.p2pDiagSwitchToBackupButton,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 4.5,
                    ),
                    fontSize: 11,
                    fontWeight: FontWeight.w700,
                    textColor: backupPreferred
                        ? glass.mint
                        : glass.brandOrbitStart,
                    backgroundColor:
                        backupPreferred ? glass.mintSoft : glass.brandSoft,
                    borderColor: (backupPreferred
                            ? glass.mint
                            : glass.brandOrbitStart)
                        .withAlpha(glass.isDark ? 120 : 90),
                    onPressed: _switchingRelay ? null : _handleQuickSwitchRelay,
                  ),
              ],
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
    final snap = widget.snapshot;

    return Column(
      key: VibeP2pDiagnosticsCard.attemptsListKey,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (snap.physicallyUnreachable) ...[
          Container(
            key: VibeP2pDiagnosticsCard.unreachableBannerKey,
            margin: const EdgeInsets.only(bottom: 7),
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
            decoration: BoxDecoration(
              color: glass.amberSoft,
              borderRadius: BorderRadius.circular(10),
              border: Border.all(
                color: glass.amber.withAlpha(glass.isDark ? 115 : 95),
              ),
            ),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Padding(
                  padding: const EdgeInsets.only(top: 1),
                  child: Icon(
                    Icons.info_outline_rounded,
                    size: 14.5,
                    color: glass.amber,
                  ),
                ),
                const SizedBox(width: 7),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        l10n.p2pDiagUnreachableTitle,
                        style: TextStyle(
                          fontSize: 11.5,
                          fontWeight: FontWeight.w700,
                          color: glass.amber,
                        ),
                      ),
                      if (snap.unreachableReason != null &&
                          snap.unreachableReason!.isNotEmpty) ...[
                        const SizedBox(height: 2),
                        Text(
                          localizeVibeReasonCode(snap.unreachableReason!, l10n),
                          style: TextStyle(
                            fontSize: 11,
                            color: glass.textSecondary,
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              ],
            ),
          ),
        ],
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
          decoration: BoxDecoration(
            color: sectionBg,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: glass.divider),
          ),
          child: snap.attempts.isEmpty
              ? Text(
                  l10n.p2pDiagAttemptsEmpty,
                  style: TextStyle(
                    fontSize: 11.5,
                    color: glass.textMuted,
                  ),
                )
              : Column(
                  children: [
                    for (var i = 0; i < snap.attempts.length; i++) ...[
                      if (i > 0) Divider(height: 12, color: glass.divider),
                      _AttemptRow(attempt: snap.attempts[i]),
                    ],
                  ],
                ),
        ),
      ],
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
    final frmValue = data.frameDelayMs != null ? '${data.frameDelayMs} ms' : '-';
    final effectiveLossPct = snap.effectiveLossPct ?? data.packetLossPct;
    final lossValue = effectiveLossPct != null
        ? '${effectiveLossPct.toStringAsFixed(1)}%'
        : '-';
    final rawLossPct = snap.rawLossPct;
    final showRawLossSubtitle = snap.fecEnabled && rawLossPct != null;
    final lossSubtitle = showRawLossSubtitle
        ? l10n.p2pDiagLossRawShort(rawLossPct.toStringAsFixed(1))
        : null;
    final lossTooltip = (showRawLossSubtitle && effectiveLossPct != null)
        ? l10n.p2pDiagLossTooltip(
            rawLossPct.toStringAsFixed(1),
            effectiveLossPct.toStringAsFixed(1),
          )
        : null;
    final trafficValue = formatTrafficBytes(data.totalBytes);
    final codecParts = [
      if (data.codecFormat != null && data.codecFormat!.trim().isNotEmpty)
        data.codecFormat!.trim(),
      if (data.chroma != null && data.chroma!.trim().isNotEmpty)
        data.chroma!.trim(),
    ];
    final codecValue = codecParts.isEmpty ? '-' : codecParts.join(' ');
    final showProtectionStrip = snap.fecEnabled || snap.fastInputActive;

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
                label: l10n.p2pDiagMetricFrameDelay,
                value: frmValue,
                background: sectionBg,
                valueColor: _severityColor(
                  glass,
                  classifyFrameDelaySeverity(data.frameDelayMs),
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: 7),
        Row(
          children: [
            Expanded(
              child: _TelemetryTile(
                label: l10n.p2pDiagMetricLoss,
                value: lossValue,
                subtitle: lossSubtitle,
                tooltip: lossTooltip,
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
            const SizedBox(width: 7),
            Expanded(
              child: _TelemetryTile(
                label: l10n.p2pDiagMetricCodec,
                value: codecValue,
                background: sectionBg,
              ),
            ),
          ],
        ),
        const SizedBox(height: 7),
        _buildRenderPipelineStrip(glass, l10n, sectionBg, data),
        if (showProtectionStrip) ...[
          const SizedBox(height: 7),
          _buildProtectionStrip(glass, l10n, sectionBg, effectiveLossPct),
        ],
      ],
    );
  }

  Widget _buildRenderPipelineStrip(
    VibeGlassTheme glass,
    VibeStrings l10n,
    Color sectionBg,
    QualityMonitorData data,
  ) {
    final pipelineLabel = formatVibeRenderPipelineLabel(
      data.renderPipeline,
      isNativeMetalActive: widget.isNativeMetalActive,
      isGpuTextureActive: widget.isGpuTextureActive,
    );
    final isMetalNv12 = pipelineLabel == 'Metal · NV12 · Display P3';
    final isMetalBgra = pipelineLabel == 'Metal · 32BGRA · Display P3';
    final isFlutterTexture = pipelineLabel == 'FlutterTexture · 32BGRA';
    final Color pipelineFg;
    final Color pipelineBg;
    if (isMetalNv12) {
      pipelineFg = glass.mint;
      pipelineBg = glass.mintSoft;
    } else if (isMetalBgra || isFlutterTexture) {
      pipelineFg = glass.brandOrbitStart;
      pipelineBg = glass.brandSoft;
    } else if (pipelineLabel == 'PixelBuffer') {
      pipelineFg = glass.amber;
      pipelineBg = glass.amberSoft;
    } else {
      pipelineFg = glass.textSecondary;
      pipelineBg = glass.divider;
    }

    final decodeP50 = data.decodeP50Ms ?? data.lastDecodeP50Ms;
    final decodeP95 = data.decodeP95Ms ?? data.lastDecodeP95Ms;
    final decodePrimary = decodeP50 != null
        ? '${decodeP50.toStringAsFixed(2)} ms'
        : (decodeP95 != null ? 'P95 ${decodeP95.toStringAsFixed(2)} ms' : '-');
    final decodeSubtitle = (decodeP50 != null && decodeP95 != null)
        ? 'P95 ${decodeP95.toStringAsFixed(2)} ms'
        : null;

    return Container(
      key: VibeP2pDiagnosticsCard.renderPipelineStripKey,
      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 7),
      decoration: BoxDecoration(
        color: sectionBg,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: glass.divider),
      ),
      child: Row(
        children: [
          Expanded(
            flex: 3,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  l10n.p2pDiagMetricRenderPipeline,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 10,
                    fontWeight: FontWeight.w600,
                    color: glass.textMuted,
                  ),
                ),
                const SizedBox(height: 4),
                Container(
                  key: VibeP2pDiagnosticsCard.renderPipelineBadgeKey,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 6.5,
                    vertical: 2,
                  ),
                  decoration: BoxDecoration(
                    color: pipelineBg,
                    borderRadius: BorderRadius.circular(glass.pillRadius),
                  ),
                  child: Text(
                    pipelineLabel,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: glass.monoStyle(
                      fontSize: 10,
                      color: pipelineFg,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          Column(
            crossAxisAlignment: CrossAxisAlignment.end,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                l10n.p2pDiagMetricDecodeLatency,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 10,
                  fontWeight: FontWeight.w600,
                  color: glass.textMuted,
                ),
              ),
              const SizedBox(height: 3),
              Text(
                decodePrimary,
                key: VibeP2pDiagnosticsCard.decodeLatencyValueKey,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: glass.monoStyle(
                  fontSize: 11,
                  color: glass.textPrimary,
                  fontWeight: FontWeight.w700,
                ),
              ),
              if (decodeSubtitle != null)
                Text(
                  decodeSubtitle,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: glass.monoStyle(
                    fontSize: 9.5,
                    color: glass.textMuted,
                  ),
                ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildProtectionStrip(
    VibeGlassTheme glass,
    VibeStrings l10n,
    Color sectionBg,
    double? effectiveLossPct,
  ) {
    final snap = widget.snapshot;
    final normalizedMode = snap.fecMode.trim().toLowerCase();
    final isBypass = normalizedMode == 'bypass';
    final String fecLabel;
    final String fecTooltip;
    if (isBypass) {
      fecLabel = l10n.p2pDiagFecBypassBadge;
      fecTooltip = l10n.p2pDiagFecBypassHint;
    } else if (normalizedMode.isNotEmpty && normalizedMode != 'off') {
      fecLabel = l10n.p2pDiagFecModeBadge(snap.fecMode.trim());
      fecTooltip = l10n.p2pDiagFecTitle;
    } else {
      fecLabel = l10n.p2pDiagFecTitle;
      fecTooltip = l10n.p2pDiagFecTitle;
    }
    final fecFg = isBypass ? glass.brandOrbitStart : glass.mint;
    final fecBg = isBypass ? glass.brandSoft : glass.mintSoft;

    final rawLoss = snap.rawLossPct;
    final String? lossComparisonText;
    if (snap.fecEnabled && rawLoss != null) {
      final rawStr = rawLoss.toStringAsFixed(1);
      lossComparisonText = effectiveLossPct != null
          ? l10n.p2pDiagLossDualComparison(
              rawStr,
              effectiveLossPct.toStringAsFixed(1),
            )
          : l10n.p2pDiagLossRawShort(rawStr);
    } else {
      lossComparisonText = null;
    }

    return Container(
      key: VibeP2pDiagnosticsCard.fecProtectionStripKey,
      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 7),
      decoration: BoxDecoration(
        color: sectionBg,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: glass.divider),
      ),
      child: Wrap(
        spacing: 6,
        runSpacing: 5,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          if (snap.fecEnabled)
            Tooltip(
              message: fecTooltip,
              child: Container(
                key: VibeP2pDiagnosticsCard.fecModeBadgeKey,
                padding: const EdgeInsets.symmetric(
                  horizontal: 6.5,
                  vertical: 2.5,
                ),
                decoration: BoxDecoration(
                  color: fecBg,
                  borderRadius: BorderRadius.circular(glass.pillRadius),
                  border: Border.all(
                    color: fecFg.withAlpha(glass.isDark ? 95 : 75),
                    width: 0.85,
                  ),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(Icons.shield_outlined, size: 11, color: fecFg),
                    const SizedBox(width: 4),
                    Text(
                      fecLabel,
                      style: glass.monoStyle(
                        fontSize: 10,
                        color: fecFg,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          if (snap.fecEnabled &&
              isBypass &&
              lossComparisonText == null &&
              snap.fecRecoveredPackets <= 0)
            Text(
              l10n.p2pDiagFecZeroOverhead,
              style: TextStyle(
                fontSize: 10.5,
                color: glass.textSecondary,
                fontWeight: FontWeight.w500,
              ),
            ),
          if (lossComparisonText != null)
            Text(
              lossComparisonText,
              key: VibeP2pDiagnosticsCard.fecLossComparisonKey,
              style: glass.monoStyle(
                fontSize: 10,
                color: glass.textSecondary,
                fontWeight: FontWeight.w600,
              ),
            ),
          if (snap.fecEnabled && snap.fecRecoveredPackets > 0)
            Text(
              l10n.p2pDiagFecRecovered(snap.fecRecoveredPackets),
              key: VibeP2pDiagnosticsCard.fecRecoveredBadgeKey,
              style: glass.monoStyle(
                fontSize: 10,
                color: glass.mint,
                fontWeight: FontWeight.w600,
              ),
            ),
          if (snap.fastInputActive)
            Container(
              key: VibeP2pDiagnosticsCard.fastInputPillKey,
              padding: const EdgeInsets.symmetric(
                horizontal: 6.5,
                vertical: 2.5,
              ),
              decoration: BoxDecoration(
                color: glass.brandSoft,
                borderRadius: BorderRadius.circular(glass.pillRadius),
                border: Border.all(
                  color:
                      glass.brandOrbitStart.withAlpha(glass.isDark ? 105 : 80),
                  width: 0.85,
                ),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    Icons.bolt_rounded,
                    size: 11.5,
                    color: glass.brandOrbitStart,
                  ),
                  const SizedBox(width: 3),
                  Text(
                    l10n.p2pDiagFastInputBadge,
                    style: TextStyle(
                      fontSize: 10,
                      color: glass.brandOrbitStart,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildBenchmarkSection(
    VibeGlassTheme glass,
    VibeStrings l10n,
    Color sectionBg,
    String transportLabel,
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
                    onPressed: () => _handleStartBenchmark(transportLabel),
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
                        onPressed: () => _handleStartBenchmark(transportLabel),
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
    String transportLabel,
  ) {
    final snap = widget.snapshot;
    final onRelayOrWss = widget.currentlyDirect != true;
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
                  unawaited(_handleCopyReport(l10n, transportLabel)),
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
/// tab bar when direct UDP QoS sustains heavy packet loss or high frame delay.
///
/// Uses zero per-frame blur layers over the 60fps remote video canvas.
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
    final switchLabel = backupRelayConfigured
        ? l10n.p2pQosAlertSwitchBackupRelay
        : l10n.p2pQosAlertSwitchRelay;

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
                label: switchLabel,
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

class _TopologyPeerNode extends StatelessWidget {
  const _TopologyPeerNode({
    required this.title,
    required this.natLabel,
    required this.ipv6Ready,
    required this.upnpReady,
    required this.egressIfaceHint,
    required this.egressIfaceKey,
    required this.egressHint,
    required this.alignEnd,
  });

  final String title;
  final String natLabel;
  final bool ipv6Ready;
  final bool upnpReady;
  final String? egressIfaceHint;
  final Key? egressIfaceKey;
  final String? egressHint;
  final bool alignEnd;

  @override
  Widget build(BuildContext context) {
    final glass = VibeGlassTheme.of(context);
    final align = alignEnd ? CrossAxisAlignment.end : CrossAxisAlignment.start;
    final textAlign = alignEnd ? TextAlign.right : TextAlign.left;

    return Column(
      crossAxisAlignment: align,
      children: [
        Text(
          title,
          textAlign: textAlign,
          style: TextStyle(
            fontSize: 10.5,
            fontWeight: FontWeight.w700,
            color: glass.textMuted,
          ),
        ),
        const SizedBox(height: 2),
        Text(
          natLabel,
          textAlign: textAlign,
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            fontSize: 11.5,
            fontWeight: FontWeight.w700,
            color: glass.textPrimary,
          ),
        ),
        const SizedBox(height: 5),
        Wrap(
          spacing: 4,
          runSpacing: 4,
          alignment: alignEnd ? WrapAlignment.end : WrapAlignment.start,
          children: [
            _CapabilityChip(label: 'IPv6', ready: ipv6Ready),
            _CapabilityChip(label: 'UPnP', ready: upnpReady),
          ],
        ),
        if (egressIfaceHint != null) ...[
          const SizedBox(height: 4),
          Container(
            key: egressIfaceKey,
            padding: const EdgeInsets.symmetric(horizontal: 5.5, vertical: 1.5),
            decoration: BoxDecoration(
              color: glass.brandSoft,
              borderRadius: BorderRadius.circular(5),
            ),
            child: Text(
              egressIfaceHint!,
              textAlign: textAlign,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: glass.monoStyle(
                fontSize: 9.5,
                color: glass.brandOrbitStart,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
        ],
        if (egressHint != null) ...[
          const SizedBox(height: 4),
          Text(
            egressHint!,
            textAlign: textAlign,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: glass.monoStyle(
              fontSize: 9.5,
              color: glass.textMuted,
            ),
          ),
        ],
      ],
    );
  }
}

class _CapabilityChip extends StatelessWidget {
  const _CapabilityChip({
    required this.label,
    required this.ready,
  });

  final String label;
  final bool ready;

  @override
  Widget build(BuildContext context) {
    final glass = VibeGlassTheme.of(context);
    final fg = ready ? glass.mint : glass.textMuted;
    final bg = ready ? glass.mintSoft : glass.divider;

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 5.5, vertical: 1.5),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(5),
      ),
      child: Text(
        label,
        style: glass.monoStyle(
          fontSize: 9.5,
          color: fg,
          fontWeight: FontWeight.w700,
        ),
      ),
    );
  }
}

class _AttemptRow extends StatelessWidget {
  const _AttemptRow({required this.attempt});

  final VibePunchAttempt attempt;

  @override
  Widget build(BuildContext context) {
    final glass = VibeGlassTheme.of(context);
    final l10n = VibeL10n.of(context);
    final statusLower = attempt.status.trim().toLowerCase();
    final Color statusFg;
    final Color statusBg;
    if (statusLower == 'succeeded' ||
        statusLower == 'success' ||
        statusLower == 'ok') {
      statusFg = glass.mint;
      statusBg = glass.mintSoft;
    } else if (statusLower == 'failed' ||
        statusLower == 'error' ||
        statusLower == 'rejected_gate' ||
        statusLower == 'gate_rejected') {
      statusFg = glass.coral;
      statusBg = glass.coralSoft;
    } else if (statusLower == 'timeout' ||
        statusLower == 'timed_out' ||
        statusLower == 'cooldown') {
      statusFg = glass.amber;
      statusBg = glass.amberSoft;
    } else {
      statusFg = glass.textSecondary;
      statusBg = glass.divider;
    }

    final statusLabel = localizeVibeAttemptStatus(attempt.status, l10n);
    final reasonLabel = attempt.reasonCode.isNotEmpty
        ? localizeVibeReasonCode(attempt.reasonCode, l10n)
        : '';

    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
          decoration: BoxDecoration(
            color: glass.brandSoft,
            borderRadius: BorderRadius.circular(5),
          ),
          child: Text(
            attempt.layer.isEmpty ? '-' : attempt.layer,
            style: glass.monoStyle(
              fontSize: 10,
              color: glass.brandOrbitStart,
              fontWeight: FontWeight.w700,
            ),
          ),
        ),
        const SizedBox(width: 7),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 6, vertical: 1.5),
                    decoration: BoxDecoration(
                      color: statusBg,
                      borderRadius: BorderRadius.circular(glass.pillRadius),
                    ),
                    child: Text(
                      statusLabel,
                      style: TextStyle(
                        fontSize: 10,
                        fontWeight: FontWeight.w700,
                        color: statusFg,
                      ),
                    ),
                  ),
                  if (attempt.stage.isNotEmpty) ...[
                    const SizedBox(width: 6),
                    Text(
                      attempt.stage,
                      style: glass.monoStyle(
                        fontSize: 9.5,
                        color: glass.textMuted,
                      ),
                    ),
                  ],
                  const Spacer(),
                  if (attempt.durationMs > 0)
                    Text(
                      '${attempt.durationMs} ms',
                      style: glass.monoStyle(
                        fontSize: 10,
                        color: glass.textSecondary,
                      ),
                    ),
                ],
              ),
              if (reasonLabel.isNotEmpty) ...[
                const SizedBox(height: 3),
                Text(
                  reasonLabel,
                  style: TextStyle(
                    fontSize: 11,
                    color: glass.textSecondary,
                  ),
                ),
              ],
            ],
          ),
        ),
      ],
    );
  }
}

class _TelemetryTile extends StatelessWidget {
  const _TelemetryTile({
    required this.label,
    required this.value,
    required this.background,
    this.valueColor,
    this.subtitle,
    this.tooltip,
  });

  final String label;
  final String value;
  final Color background;
  final Color? valueColor;
  final String? subtitle;
  final String? tooltip;

  @override
  Widget build(BuildContext context) {
    final glass = VibeGlassTheme.of(context);
    final tile = Container(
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
          Row(
            crossAxisAlignment: CrossAxisAlignment.baseline,
            textBaseline: TextBaseline.alphabetic,
            children: [
              Flexible(
                flex: subtitle == null ? 1 : 0,
                child: Text(
                  value,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: glass.monoStyle(
                    fontSize: 11.5,
                    color: valueColor ?? glass.textPrimary,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              if (subtitle != null) ...[
                const SizedBox(width: 4),
                Expanded(
                  child: Text(
                    subtitle!,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: glass.monoStyle(
                      fontSize: 9.5,
                      color: glass.textMuted,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                ),
              ],
            ],
          ),
        ],
      ),
    );
    if (tooltip != null && tooltip!.isNotEmpty) {
      return Tooltip(message: tooltip!, child: tile);
    }
    return tile;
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
