import 'package:flutter/material.dart';
import 'package:flutter_hbb/common/vibe_glass/vibe_glass_theme.dart';
import 'package:flutter_hbb/common/vibe_l10n/vibe_l10n.dart';
import 'package:flutter_hbb/common/vibe_quality.dart';
import 'package:flutter_hbb/models/model.dart';

/// Compact single-line Liquid Glass network telemetry HUD for macOS remote sessions.
///
/// Mirrors Figma `M02` while avoiding per-frame [BackdropFilter] passes to keep
/// 60fps remote video compositing lightweight.
class VibeNetworkHud extends StatelessWidget {
  const VibeNetworkHud({
    super.key,
    required this.qualityMonitorModel,
    this.onTap,
    this.diagnosticsOpen = false,
  });

  final QualityMonitorModel qualityMonitorModel;
  final VoidCallback? onTap;
  final bool diagnosticsOpen;

  static const Key pillKey = Key('vibe_hud_pill');
  static const Key statusDotKey = Key('vibe_hud_status_dot');
  static const Key qosWarningIconKey = Key('vibe_hud_qos_warning');
  static const Key transportKey = Key('vibe_hud_transport');
  static const Key fpsKey = Key('vibe_hud_fps');
  static const Key speedKey = Key('vibe_hud_speed');
  static const Key rttKey = Key('vibe_hud_rtt');
  static const Key frameDelayKey = Key('vibe_hud_frm');
  static const Key packetLossKey = Key('vibe_hud_loss');
  static const Key trafficKey = Key('vibe_hud_traffic');
  static const Key codecKey = Key('vibe_hud_codec');

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: qualityMonitorModel,
      builder: (context, _) {
        if (!qualityMonitorModel.show) {
          return const SizedBox.shrink();
        }
        return _buildHudPill(context);
      },
    );
  }

  Widget _buildHudPill(BuildContext context) {
    final glass = VibeGlassTheme.of(context);
    final l10n = VibeL10n.of(context);
    final data = qualityMonitorModel.data;
    final transport = qualityMonitorModel.hudTransportLabel(l10n);
    final isUpgrading = qualityMonitorModel.isP2pUpgrading &&
        isRelayUpgradingLabel(transport, l10n);
    final qosDegraded = data.qosDegraded;

    final rttMs = data.delayMs ??
        (data.delay != null ? int.tryParse(data.delay!.trim()) : null);
    final rttSeverity = classifyRttSeverity(rttMs);
    final frmSeverity = classifyFrameDelaySeverity(data.frameDelayMs);
    final lossSeverity = classifyPacketLossSeverity(data.packetLossPct);

    final overallSeverity = qosDegraded
        ? VibeMetricSeverity.critical
        : _worstSeverity(
            rttSeverity,
            frmSeverity,
            lossSeverity,
          );
    final dotColor = _statusDotColor(
      glass,
      transport,
      overallSeverity,
      isUpgrading: isUpgrading,
    );

    final fpsLabel =
        (data.fps != null && data.fps!.trim().isNotEmpty) ? '${data.fps} fps' : '- fps';
    final speedLabel = formatSpeedMbps(data.speedBps, data.speed);
    final rttLabel = rttMs != null
        ? '$rttMs ms'
        : (data.delay != null && data.delay!.trim().isNotEmpty
            ? '${data.delay!.trim()} ms'
            : '- ms');
    final frmLabel =
        data.frameDelayMs != null ? 'frm ${data.frameDelayMs}ms' : 'frm -';
    final lossLabel = data.packetLossPct != null
        ? 'loss ${data.packetLossPct!.toStringAsFixed(1)}%'
        : 'loss -';
    final trafficLabel = formatTrafficBytes(data.totalBytes);
    final codecBadge = _formatCodecBadge(data.codecFormat, data.chroma);
    final isI444 = data.chroma == '4:4:4';

    final surfaceColor = glass.isDark
        ? const Color.fromRGBO(18, 25, 42, 0.84)
        : const Color.fromRGBO(255, 255, 255, 0.88);
    final outerBorderColor = qosDegraded
        ? glass.coral.withAlpha(glass.isDark ? 190 : 170)
        : (diagnosticsOpen
            ? glass.brandOrbitStart.withAlpha(glass.isDark ? 185 : 155)
            : glass.glassBorderOuter);
    final innerBorderColor = qosDegraded
        ? glass.coral.withAlpha(glass.isDark ? 95 : 85)
        : (diagnosticsOpen
            ? glass.brandOrbitStart.withAlpha(glass.isDark ? 110 : 85)
            : glass.glassBorderInner);

    final sep = Padding(
      padding: const EdgeInsets.symmetric(horizontal: 6),
      child: Text(
        '·',
        style: glass.monoStyle(
          fontSize: 11,
          color: glass.textMuted,
          fontWeight: FontWeight.w600,
        ),
      ),
    );

    Widget pill = Container(
      key: pillKey,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(glass.pillRadius),
        border: Border.all(
          color: outerBorderColor,
          width: (diagnosticsOpen || qosDegraded) ? 1.2 : 1.0,
        ),
        boxShadow: [
          BoxShadow(
            color: qosDegraded
                ? glass.coral.withAlpha(glass.isDark ? 60 : 42)
                : (diagnosticsOpen
                    ? glass.brandOrbitStart.withAlpha(glass.isDark ? 65 : 42)
                    : glass.glassShadow),
            blurRadius: (diagnosticsOpen || qosDegraded) ? 16 : 14,
            offset: const Offset(0, 4),
          ),
        ],
      ),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 5),
        decoration: BoxDecoration(
          color: surfaceColor,
          borderRadius: BorderRadius.circular(glass.pillRadius),
          border: Border.all(color: innerBorderColor, width: 0.9),
        ),
        child: DefaultTextStyle(
          style: glass.monoStyle(
            fontSize: 11,
            color: glass.textPrimary,
            fontWeight: FontWeight.w500,
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              _VibeStatusDot(
                dotKey: statusDotKey,
                color: dotColor,
                pulsing: isUpgrading,
                pulseGlowColor: glass.brandOrbitStart,
              ),
              if (qosDegraded) ...[
                const SizedBox(width: 4),
                Icon(
                  Icons.warning_amber_rounded,
                  key: qosWarningIconKey,
                  size: 12.5,
                  color: glass.coral,
                ),
              ],
              const SizedBox(width: 6),
              Text(
                transport,
                key: transportKey,
                style: glass.monoStyle(
                  fontSize: 11,
                  color: _transportTextColor(
                    glass,
                    transport,
                    isUpgrading: isUpgrading,
                  ),
                  fontWeight: FontWeight.w700,
                ),
              ),
              sep,
              Text(
                fpsLabel,
                key: fpsKey,
                style: glass.monoStyle(
                  fontSize: 11,
                  color: glass.textPrimary,
                ),
              ),
              sep,
              Text(
                speedLabel,
                key: speedKey,
                style: glass.monoStyle(
                  fontSize: 11,
                  color: glass.textPrimary,
                ),
              ),
              sep,
              Text(
                rttLabel,
                key: rttKey,
                style: glass.monoStyle(
                  fontSize: 11,
                  color: _severityColor(glass, rttSeverity),
                  fontWeight: rttSeverity == VibeMetricSeverity.normal
                      ? FontWeight.w500
                      : FontWeight.w700,
                ),
              ),
              sep,
              Text(
                frmLabel,
                key: frameDelayKey,
                style: glass.monoStyle(
                  fontSize: 11,
                  color: _severityColor(
                    glass,
                    frmSeverity,
                    normalColor: glass.textSecondary,
                  ),
                  fontWeight: frmSeverity == VibeMetricSeverity.normal
                      ? FontWeight.w500
                      : FontWeight.w700,
                ),
              ),
              sep,
              Text(
                lossLabel,
                key: packetLossKey,
                style: glass.monoStyle(
                  fontSize: 11,
                  color: _severityColor(
                    glass,
                    lossSeverity,
                    normalColor: data.packetLossPct == null
                        ? glass.textMuted
                        : glass.textSecondary,
                  ),
                  fontWeight: lossSeverity == VibeMetricSeverity.normal
                      ? FontWeight.w500
                      : FontWeight.w700,
                ),
              ),
              sep,
              Text(
                trafficLabel,
                key: trafficKey,
                style: glass.monoStyle(
                  fontSize: 11,
                  color: glass.textSecondary,
                ),
              ),
              if (codecBadge != null) ...[
                const SizedBox(width: 8),
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 6,
                    vertical: 1.5,
                  ),
                  decoration: BoxDecoration(
                    color: isI444 ? glass.amberSoft : glass.brandSoft,
                    borderRadius: BorderRadius.circular(glass.pillRadius),
                    border: Border.all(
                      color: (isI444 ? glass.amber : glass.brandOrbitStart)
                          .withAlpha(glass.isDark ? 95 : 70),
                      width: 0.8,
                    ),
                  ),
                  child: Text(
                    codecBadge,
                    key: codecKey,
                    style: glass.monoStyle(
                      fontSize: 10,
                      color: isI444 ? glass.amber : glass.textSecondary,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );

    if (onTap != null) {
      pill = Tooltip(
        message: l10n.hudClickForDiagnosticsTooltip,
        waitDuration: const Duration(milliseconds: 450),
        child: MouseRegion(
          cursor: SystemMouseCursors.click,
          child: GestureDetector(
            onTap: onTap,
            behavior: HitTestBehavior.opaque,
            child: pill,
          ),
        ),
      );
    }

    return RepaintBoundary(
      child: FittedBox(
        fit: BoxFit.scaleDown,
        alignment: Alignment.centerRight,
        child: pill,
      ),
    );
  }

  static VibeMetricSeverity _worstSeverity(
    VibeMetricSeverity a,
    VibeMetricSeverity b,
    VibeMetricSeverity c,
  ) {
    if (a == VibeMetricSeverity.critical ||
        b == VibeMetricSeverity.critical ||
        c == VibeMetricSeverity.critical) {
      return VibeMetricSeverity.critical;
    }
    if (a == VibeMetricSeverity.warn ||
        b == VibeMetricSeverity.warn ||
        c == VibeMetricSeverity.warn) {
      return VibeMetricSeverity.warn;
    }
    return VibeMetricSeverity.normal;
  }

  static Color _transportTextColor(
    VibeGlassTheme glass,
    String transport, {
    bool isUpgrading = false,
  }) {
    if (isUpgrading) return glass.amber;
    if (isTailscaleDerpLabel(transport)) return glass.amber;
    if (isTailscalePeerRelayLabel(transport)) return glass.brandOrbitEnd;
    if (isP2pTransportLabel(transport)) return glass.textPrimary;
    if (transport == 'Relay' || transport.startsWith('Relay · ')) {
      return glass.amber;
    }
    if (transport == '-') return glass.textMuted;
    return glass.textPrimary;
  }

  static Color _statusDotColor(
    VibeGlassTheme glass,
    String transport,
    VibeMetricSeverity severity, {
    bool isUpgrading = false,
  }) {
    if (severity == VibeMetricSeverity.critical) return glass.coral;
    if (severity == VibeMetricSeverity.warn) return glass.amber;
    if (isUpgrading) return glass.amber;
    if (isTailscaleDerpLabel(transport)) return glass.amber;
    if (isTailscalePeerRelayLabel(transport)) return glass.brandOrbitEnd;
    if (isP2pTransportLabel(transport)) return glass.mint;
    if (transport == 'Relay' || transport.startsWith('Relay · ')) {
      return glass.amber;
    }
    if (transport == '-') return glass.textMuted;
    return glass.mint;
  }

  static Color _severityColor(
    VibeGlassTheme glass,
    VibeMetricSeverity severity, {
    Color? normalColor,
  }) {
    switch (severity) {
      case VibeMetricSeverity.normal:
        return normalColor ?? glass.textPrimary;
      case VibeMetricSeverity.warn:
        return glass.amber;
      case VibeMetricSeverity.critical:
        return glass.coral;
    }
  }

  static String? _formatCodecBadge(String? codecFormat, String? chroma) {
    final codec = codecFormat?.trim() ?? '';
    final sample = chroma?.trim() ?? '';
    final hasCodec = codec.isNotEmpty && codec != '-';
    final hasChroma = sample.isNotEmpty && sample != '-';
    if (hasCodec && hasChroma) return '$codec $sample';
    if (hasCodec) return codec;
    if (hasChroma) return sample;
    return null;
  }
}

/// Compact 7px status dot that animates a subtle amber + brand-blue pulse ONLY
/// while Stage 2 P2P upgrade probing is in progress, keeping steady-state
/// rendering at zero ticker overhead.
class _VibeStatusDot extends StatefulWidget {
  const _VibeStatusDot({
    this.dotKey,
    required this.color,
    required this.pulsing,
    required this.pulseGlowColor,
  });

  final Key? dotKey;
  final Color color;
  final bool pulsing;
  final Color pulseGlowColor;

  @override
  State<_VibeStatusDot> createState() => _VibeStatusDotState();
}

class _VibeStatusDotState extends State<_VibeStatusDot>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1100),
    );
    if (widget.pulsing) {
      _controller.repeat(reverse: true);
    }
  }

  @override
  void didUpdateWidget(covariant _VibeStatusDot oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.pulsing && !oldWidget.pulsing) {
      _controller.repeat(reverse: true);
    } else if (!widget.pulsing && oldWidget.pulsing) {
      _controller.stop();
      _controller.value = 0.0;
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (!widget.pulsing) {
      return Container(
        key: widget.dotKey,
        width: 7,
        height: 7,
        decoration: BoxDecoration(
          color: widget.color,
          shape: BoxShape.circle,
          boxShadow: [
            BoxShadow(
              color: widget.color.withAlpha(115),
              blurRadius: 5,
            ),
          ],
        ),
      );
    }

    return AnimatedBuilder(
      animation: _controller,
      builder: (context, _) {
        final t = Curves.easeInOut.transform(_controller.value);
        final dotColor =
            Color.lerp(widget.color, widget.pulseGlowColor, 0.25 * t) ??
                widget.color;
        return Container(
          key: widget.dotKey,
          width: 7,
          height: 7,
          decoration: BoxDecoration(
            color: dotColor,
            shape: BoxShape.circle,
            border: Border.all(
              color: widget.pulseGlowColor.withAlpha((80 + 110 * t).round()),
              width: 1.0,
            ),
            boxShadow: [
              BoxShadow(
                color: widget.color.withAlpha((110 + 45 * (1 - t)).round()),
                blurRadius: 5,
              ),
              BoxShadow(
                color: widget.pulseGlowColor.withAlpha((55 + 125 * t).round()),
                blurRadius: 4 + 4 * t,
                spreadRadius: 0.4 + 0.8 * t,
              ),
            ],
          ),
        );
      },
    );
  }
}
