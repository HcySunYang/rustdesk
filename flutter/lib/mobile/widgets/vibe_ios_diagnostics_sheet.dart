import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_hbb/common/vibe_glass/vibe_glass_theme.dart';
import 'package:flutter_hbb/common/vibe_glass/vibe_glass_widgets.dart';
import 'package:flutter_hbb/common/vibe_l10n/vibe_l10n.dart';
import 'package:flutter_hbb/common/vibe_p2p_diagnostics.dart';
import 'package:flutter_hbb/common/vibe_quality.dart';
import 'package:flutter_hbb/models/model.dart';

/// Responsive production Connection Status sheet for iOS / iPadOS.
///
/// Renders as a Bottom Sheet on iPhone (`width < 700`) and a `380pt` right-edge
/// floating drawer on iPad (`width >= 700`), with zero per-frame blur layers
/// and `>= 44×44pt` touch targets.
///
/// Shows only end-user-relevant connection metrics and controls on screen,
/// while preserving the full sanitized diagnostic report inside the
/// "Copy Support Report" action for troubleshooting.
class VibeIosDiagnosticsSheet extends StatefulWidget {
  const VibeIosDiagnosticsSheet({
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
  final bool? isNativeMetalActive;
  final bool? isGpuTextureActive;

  static const double tabletBreakpoint = 700.0;

  static const Key sheetKey = Key('vibe_ios_diag_sheet');
  static const Key closeButtonKey = Key('vibe_ios_diag_close');
  static const Key transportBadgeKey = Key('vibe_ios_diag_transport_badge');
  static const Key unreachableStripKey = Key('vibe_ios_diag_unreachable_strip');
  static const Key overviewStripKey = Key('vibe_ios_diag_overview_strip');
  static const Key qosAlertStripKey = Key('vibe_ios_diag_qos_strip');
  static const Key qosSwitchRelayButtonKey = Key('vibe_ios_diag_qos_switch');
  static const Key telemetryGridKey = Key('vibe_ios_diag_telemetry');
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
  Timer? _copiedResetTimer;

  @override
  void dispose() {
    _copiedResetTimer?.cancel();
    super.dispose();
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

  String _formatFriendlyRouteLabel(VibeStrings l10n, bool? isDirectRoute) {
    return switch (isDirectRoute) {
      true => l10n.iosDiagRouteDirect,
      false => l10n.iosDiagRouteRelay,
      null => '-',
    };
  }

  Color _resolveRouteColor(VibeGlassTheme glass, bool? isDirectRoute) {
    return switch (isDirectRoute) {
      true => glass.mint,
      false => glass.amber,
      null => glass.textSecondary,
    };
  }

  Color _resolveRouteBadgeBg(VibeGlassTheme glass, bool? isDirectRoute) {
    return switch (isDirectRoute) {
      true => glass.mintSoft,
      false => glass.amberSoft,
      null => glass.divider,
    };
  }

  @override
  Widget build(BuildContext context) {
    final glass = VibeGlassTheme.of(context);
    final l10n = VibeL10n.of(context);
    final screenSize = MediaQuery.sizeOf(context);
    final isTablet = screenSize.width >= VibeIosDiagnosticsSheet.tabletBreakpoint;

    final surfaceColor = glass.isDark
        ? const Color.fromRGBO(26, 29, 36, 0.97)
        : const Color.fromRGBO(255, 255, 255, 0.97);
    final sectionBg = glass.isDark
        ? const Color(0xFF232630)
        : glass.surfaceInset;
    final sheetBorderColor = glass.isDark
        ? const Color.fromRGBO(255, 255, 255, 0.10)
        : glass.glassBorderOuter;

    final panel = Container(
      key: VibeIosDiagnosticsSheet.sheetKey,
      width: isTablet ? 380 : double.infinity,
      constraints: BoxConstraints(
        maxHeight: isTablet
            ? screenSize.height * 0.90
            : screenSize.height * 0.78,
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
              final internalTransport = _resolveInternalTransportLabel(l10n);
              final isDirectRoute = resolveIsDirectRoute(
                transportLabel: internalTransport,
                currentlyDirect: widget.currentlyDirect,
              );
              final routeLabel = _formatFriendlyRouteLabel(
                l10n,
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
                  _buildHeader(
                    glass,
                    l10n,
                    routeLabel,
                    isDirectRoute: isDirectRoute,
                  ),
                  Divider(height: 1, color: glass.divider),
                  _buildOverviewStrip(
                    glass,
                    l10n,
                    routeLabel,
                    sectionBg,
                    isDirectRoute: isDirectRoute,
                  ),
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
                          if (showUnreachableStrip) ...[
                            _buildUnreachableStrip(glass, l10n),
                            const SizedBox(height: 12),
                          ],
                          _sectionTitle(glass, l10n.iosDiagConnectionSection),
                          const SizedBox(height: 6),
                          _buildTelemetrySection(
                            glass,
                            l10n,
                            sectionBg,
                            routeLabel,
                            isDirectRoute: isDirectRoute,
                          ),
                          const SizedBox(height: 12),
                          _sectionTitle(glass, l10n.iosDiagActionsSection),
                          const SizedBox(height: 6),
                          _buildActionsSection(
                            glass,
                            l10n,
                            sectionBg,
                            internalTransport,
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
    String routeLabel, {
    required bool? isDirectRoute,
  }) {
    final badgeColor = _resolveRouteColor(glass, isDirectRoute);
    final badgeBg = _resolveRouteBadgeBg(glass, isDirectRoute);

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
              Icons.network_check_rounded,
              size: 16,
              color: glass.brandOrbitStart,
            ),
          ),
          const SizedBox(width: 9),
          Expanded(
            child: Text(
              l10n.iosDiagSheetTitle,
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
          if (routeLabel != '-')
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
                routeLabel,
                style: TextStyle(
                  fontSize: 11,
                  color: badgeColor,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
          Tooltip(
            message: l10n.iosActionCloseTooltip,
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
    String routeLabel,
    Color sectionBg, {
    required bool? isDirectRoute,
  }) {
    final data = widget.qualityMonitorModel.data;
    final rttMs = data.delayMs ??
        (data.delay != null ? int.tryParse(data.delay!.trim()) : null);
    final rttText = rttMs != null ? '${rttMs}ms' : '-';
    final fpsText = (data.fps != null && data.fps!.trim().isNotEmpty)
        ? '${data.fps!.trim()}fps'
        : '-';
    final speedText = formatSpeedMbps(data.speedBps, data.speed);
    final trafficText = formatTrafficBytes(data.totalBytes);
    final routeColor = _resolveRouteColor(glass, isDirectRoute);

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
                color: routeColor.withAlpha(28),
                borderRadius: BorderRadius.circular(9),
                border: Border.all(
                  color: routeColor.withAlpha(95),
                  width: 0.6,
                ),
              ),
              child: Text(
                routeLabel,
                style: TextStyle(
                  fontSize: 11,
                  color: routeColor,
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

  Widget _buildUnreachableStrip(VibeGlassTheme glass, VibeStrings l10n) {
    return Container(
      key: VibeIosDiagnosticsSheet.unreachableStripKey,
      padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 9),
      decoration: BoxDecoration(
        color: glass.amberSoft,
        borderRadius: BorderRadius.circular(13),
        border: Border.all(
          color: glass.amber.withAlpha(glass.isDark ? 105 : 85),
          width: 0.9,
        ),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          Icon(Icons.info_outline_rounded, size: 16, color: glass.amber),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              l10n.p2pDiagUnreachableTitle,
              style: TextStyle(
                fontSize: 11.5,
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

  Widget _buildTelemetrySection(
    VibeGlassTheme glass,
    VibeStrings l10n,
    Color sectionBg,
    String routeLabel, {
    required bool? isDirectRoute,
  }) {
    final data = widget.qualityMonitorModel.data;
    final snap = widget.snapshot;
    final rttMs = data.delayMs ??
        (data.delay != null ? int.tryParse(data.delay!.trim()) : null);
    final effectiveLoss = snap.effectiveLossPct ?? data.packetLossPct;
    final fpsText = (data.fps != null && data.fps!.trim().isNotEmpty)
        ? '${data.fps!.trim()} fps'
        : '-';

    final cells = <(String, String, Color?)>[
      (
        l10n.iosDiagRouteLabel,
        routeLabel,
        _resolveRouteColor(glass, isDirectRoute),
      ),
      (l10n.p2pDiagMetricRtt, rttMs != null ? '$rttMs ms' : '-', null),
      (l10n.iosDiagOverviewFps, fpsText, null),
      (
        l10n.p2pDiagMetricSpeed,
        formatSpeedMbps(data.speedBps, data.speed),
        null,
      ),
      (
        l10n.p2pDiagMetricLoss,
        effectiveLoss != null ? '${effectiveLoss.toStringAsFixed(1)}%' : '-',
        null,
      ),
      (l10n.p2pDiagMetricTraffic, formatTrafficBytes(data.totalBytes), null),
    ];

    return Container(
      key: VibeIosDiagnosticsSheet.telemetryGridKey,
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: sectionBg,
        borderRadius: BorderRadius.circular(13),
        border: Border.all(color: glass.divider),
      ),
      child: Wrap(
        spacing: 12,
        runSpacing: 10,
        children: [
          for (final (label, val, valColor) in cells)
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
                      fontSize: 10.5,
                      color: glass.textSecondary,
                    ),
                  ),
                  const SizedBox(height: 3),
                  Text(
                    val,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: glass.monoStyle(
                      fontSize: 12,
                      color: valColor ?? glass.textPrimary,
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

  Widget _buildActionsSection(
    VibeGlassTheme glass,
    VibeStrings l10n,
    Color sectionBg,
    String internalTransportLabel,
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
            : l10n.iosDiagRetryDirectBtn);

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
                      l10n.iosDiagForceRelayTitle,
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
                          : l10n.iosDiagForceRelaySubtitle,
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
                activeTrackColor: glass.switchOnTrackStart,
                activeThumbColor: glass.switchOnThumb,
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
                      ? l10n.iosDiagCopiedReportBtn
                      : l10n.iosDiagCopyReportBtn,
                  icon: _copied
                      ? Icons.check_rounded
                      : Icons.copy_all_rounded,
                  textColor: _copied ? glass.mint : glass.textPrimary,
                  backgroundColor:
                      _copied ? glass.mintSoft : glass.glassElevated,
                  borderColor: _copied
                      ? glass.mint.withAlpha(110)
                      : glass.divider,
                  onPressed: () =>
                      _handleCopyReport(l10n, internalTransportLabel),
                ),
              ),
            ],
          ),
        ],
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
