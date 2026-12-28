import 'package:flutter/material.dart';
import 'package:flutter_hbb/common/vibe_glass/vibe_glass_theme.dart';
import 'package:flutter_hbb/common/vibe_l10n/vibe_l10n.dart';
import 'package:flutter_hbb/common/vibe_reconnect_state.dart';

/// Non-blocking SafeArea top-center Liquid Glass reconnect capsule for iOS /
/// iPadOS (`P06` Light & Dark).
///
/// Renders directly above the frozen remote canvas with zero per-frame
/// blur layers and `>= 44pt` touch targets for mobile ergonomics.
class VibeIosReconnectCapsule extends StatefulWidget {
  const VibeIosReconnectCapsule({
    super.key,
    required this.state,
    required this.onRetryNow,
    required this.onSwitchRelay,
    required this.onClose,
  });

  final VibeReconnectState state;
  final VoidCallback onRetryNow;
  final VoidCallback onSwitchRelay;
  final VoidCallback onClose;

  static const Key capsuleKey = Key('vibe_ios_reconnect_capsule');
  static const Key statusDotKey = Key('vibe_ios_reconnect_status_dot');
  static const Key retryButtonKey = Key('vibe_ios_reconnect_retry_btn');
  static const Key relayButtonKey = Key('vibe_ios_reconnect_relay_btn');
  static const Key closeButtonKey = Key('vibe_ios_reconnect_close_btn');

  @override
  State<VibeIosReconnectCapsule> createState() =>
      _VibeIosReconnectCapsuleState();
}

class _VibeIosReconnectCapsuleState extends State<VibeIosReconnectCapsule>
    with SingleTickerProviderStateMixin {
  late final AnimationController _pulseController;
  late final Animation<double> _pulseOpacity;

  @override
  void initState() {
    super.initState();
    _pulseController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 950),
    )..repeat(reverse: true);
    _pulseOpacity = Tween<double>(begin: 0.38, end: 1.0).animate(
      CurvedAnimation(parent: _pulseController, curve: Curves.easeInOut),
    );
  }

  @override
  void dispose() {
    _pulseController.dispose();
    super.dispose();
  }

  String _headline(VibeStrings l10n, VibeReconnectState s) {
    if (s.isConnecting) {
      if (s.pendingRelaySwitch) return l10n.reconnectRelayQueued;
      if (s.forceRelay) return l10n.reconnectConnectingRelay;
      if (s.triggerReason == 'wake') return l10n.reconnectWakeRecovering;
      if (s.triggerReason == 'network') return l10n.reconnectNetworkRecovering;
      return l10n.reconnectConnecting;
    }
    final secs = s.countdownSeconds > 0 ? s.countdownSeconds : 1;
    return l10n.reconnectCountdown(secs);
  }

  @override
  Widget build(BuildContext context) {
    final s = widget.state;
    if (!s.active) return const SizedBox.shrink();

    final glass = VibeGlassTheme.of(context);
    final l10n = VibeL10n.of(context);
    final surfaceColor = glass.isDark
        ? const Color.fromRGBO(28, 30, 36, 0.96)
        : const Color.fromRGBO(255, 255, 255, 0.96);
    final dotColor = s.isConnecting ? glass.brandOrbitStart : glass.amber;
    final capsuleBorderColor = glass.isDark
        ? Color.lerp(const Color(0xFF353944), dotColor, 0.35)!
        : dotColor.withValues(alpha: 0.45);
    final headline = _headline(l10n, s);
    final reason = s.reasonText.trim();
    final showRetry = !s.isConnecting;
    final showRelay = !s.forceRelay && !s.pendingRelaySwitch;

    return SafeArea(
      bottom: false,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
        child: LayoutBuilder(
          builder: (context, constraints) {
            final compact = constraints.maxWidth < 460;
            final actionWidgets = <Widget>[
              if (showRetry)
                _IosReconnectChip(
                  key: VibeIosReconnectCapsule.retryButtonKey,
                  label: l10n.reconnectRetryNow,
                  backgroundColor: glass.brandOrbitStart,
                  foregroundColor: Colors.white,
                  onTap: widget.onRetryNow,
                ),
              if (showRelay)
                _IosReconnectChip(
                  key: VibeIosReconnectCapsule.relayButtonKey,
                  label: l10n.reconnectSwitchRelay,
                  backgroundColor: glass.isDark
                      ? const Color.fromRGBO(255, 255, 255, 0.10)
                      : const Color.fromRGBO(15, 23, 42, 0.06),
                  foregroundColor: glass.textPrimary,
                  onTap: widget.onSwitchRelay,
                ),
            ];

            final closeBtn = Tooltip(
              message: l10n.reconnectCloseTooltip,
              child: InkWell(
                key: VibeIosReconnectCapsule.closeButtonKey,
                onTap: widget.onClose,
                borderRadius: BorderRadius.circular(glass.pillRadius),
                child: SizedBox(
                  width: 44,
                  height: 44,
                  child: Center(
                    child: Icon(
                      Icons.close_rounded,
                      size: 18,
                      color: glass.textMuted,
                    ),
                  ),
                ),
              ),
            );

            return Align(
              alignment: Alignment.topCenter,
              heightFactor: 1.0,
              child: Material(
                color: Colors.transparent,
                child: Container(
                  key: VibeIosReconnectCapsule.capsuleKey,
                  constraints: const BoxConstraints(maxWidth: 560),
                  padding: const EdgeInsets.fromLTRB(14, 4, 4, 4),
                  decoration: BoxDecoration(
                    color: surfaceColor,
                    borderRadius: BorderRadius.circular(compact ? 20 : glass.pillRadius),
                    border: Border.all(
                      color: capsuleBorderColor,
                      width: 1.1,
                    ),
                    boxShadow: const [
                      BoxShadow(
                        color: Color.fromRGBO(2, 6, 23, 0.24),
                        blurRadius: 18,
                        offset: Offset(0, 8),
                      ),
                    ],
                  ),
                  child: compact
                      ? Column(
                          mainAxisSize: MainAxisSize.min,
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            Row(
                              children: [
                                _buildDot(dotColor),
                                const SizedBox(width: 10),
                                Expanded(
                                  child: _buildTextColumn(
                                    glass,
                                    headline,
                                    reason,
                                  ),
                                ),
                                closeBtn,
                              ],
                            ),
                            if (actionWidgets.isNotEmpty)
                              Padding(
                                padding: const EdgeInsets.only(
                                  left: 18,
                                  right: 8,
                                  bottom: 4,
                                ),
                                child: Wrap(
                                  spacing: 8,
                                  runSpacing: 4,
                                  children: actionWidgets,
                                ),
                              ),
                          ],
                        )
                      : Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            _buildDot(dotColor),
                            const SizedBox(width: 10),
                            Flexible(
                              child: _buildTextColumn(
                                glass,
                                headline,
                                reason,
                              ),
                            ),
                            if (actionWidgets.isNotEmpty) ...[
                              const SizedBox(width: 10),
                              for (var i = 0; i < actionWidgets.length; i++) ...[
                                if (i > 0) const SizedBox(width: 6),
                                actionWidgets[i],
                              ],
                            ],
                            const SizedBox(width: 2),
                            closeBtn,
                          ],
                        ),
                ),
              ),
            );
          },
        ),
      ),
    );
  }

  Widget _buildDot(Color dotColor) {
    return FadeTransition(
      opacity: _pulseOpacity,
      child: Container(
        key: VibeIosReconnectCapsule.statusDotKey,
        width: 9,
        height: 9,
        decoration: BoxDecoration(
          color: dotColor,
          shape: BoxShape.circle,
          boxShadow: [
            BoxShadow(
              color: dotColor.withValues(alpha: 0.55),
              blurRadius: 6,
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildTextColumn(
    VibeGlassTheme glass,
    String headline,
    String reason,
  ) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          headline,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            fontSize: 12.5,
            fontWeight: FontWeight.w700,
            color: glass.textPrimary,
          ),
        ),
        if (reason.isNotEmpty) ...[
          const SizedBox(height: 1),
          Text(
            reason,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: 11,
              color: glass.textSecondary,
            ),
          ),
        ],
      ],
    );
  }
}

class _IosReconnectChip extends StatelessWidget {
  const _IosReconnectChip({
    super.key,
    required this.label,
    required this.backgroundColor,
    required this.foregroundColor,
    required this.onTap,
  });

  final String label;
  final Color backgroundColor;
  final Color foregroundColor;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return ConstrainedBox(
      constraints: const BoxConstraints(minWidth: 44, minHeight: 44),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(999),
        child: Center(
          widthFactor: 1.0,
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
            decoration: BoxDecoration(
              color: backgroundColor,
              borderRadius: BorderRadius.circular(999),
            ),
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w600,
                color: foregroundColor,
              ),
            ),
          ),
        ),
      ),
    );
  }
}
