import 'package:flutter/material.dart';
import 'package:flutter_hbb/common/vibe_glass/vibe_glass_theme.dart';
import 'package:flutter_hbb/common/vibe_l10n/vibe_l10n.dart';
import 'package:flutter_hbb/common/vibe_reconnect_state.dart';

/// Compact top-center floating Liquid Glass capsule displayed over the frozen
/// last remote video frame during silent reconnects or transient disconnects.
///
/// Never dims or blocks reading the frozen IDE/browser canvas and deliberately
/// avoids per-frame blur layers over 60fps video playback.
class VibeReconnectCapsule extends StatefulWidget {
  const VibeReconnectCapsule({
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

  static const Key capsuleKey = Key('vibe_reconnect_capsule');
  static const Key statusDotKey = Key('vibe_reconnect_status_dot');
  static const Key retryButtonKey = Key('vibe_reconnect_retry_btn');
  static const Key relayButtonKey = Key('vibe_reconnect_relay_btn');
  static const Key closeButtonKey = Key('vibe_reconnect_close_btn');

  @override
  State<VibeReconnectCapsule> createState() => _VibeReconnectCapsuleState();
}

class _VibeReconnectCapsuleState extends State<VibeReconnectCapsule>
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
        ? const Color.fromRGBO(20, 27, 45, 0.94)
        : const Color.fromRGBO(255, 255, 255, 0.95);
    final dotColor = s.isConnecting ? glass.brandOrbitStart : glass.amber;
    final headline = _headline(l10n, s);
    final reason = s.reasonText.trim();

    return Material(
      color: Colors.transparent,
      child: Container(
        key: VibeReconnectCapsule.capsuleKey,
        constraints: const BoxConstraints(maxWidth: 540),
        padding: const EdgeInsets.fromLTRB(14, 9, 10, 9),
        decoration: BoxDecoration(
          color: surfaceColor,
          borderRadius: BorderRadius.circular(glass.pillRadius),
          border: Border.all(
            color: dotColor.withValues(alpha: 0.42),
            width: 1.1,
          ),
          boxShadow: [
            BoxShadow(
              color: const Color.fromRGBO(2, 6, 23, 0.24),
              blurRadius: 18,
              offset: const Offset(0, 8),
            ),
          ],
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            FadeTransition(
              opacity: _pulseOpacity,
              child: Container(
                key: VibeReconnectCapsule.statusDotKey,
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
            ),
            const SizedBox(width: 10),
            Flexible(
              child: Column(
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
              ),
            ),
            if (!s.isConnecting) ...[
              const SizedBox(width: 12),
              _ReconnectActionChip(
                key: VibeReconnectCapsule.retryButtonKey,
                label: l10n.reconnectRetryNow,
                backgroundColor: glass.brandOrbitStart,
                foregroundColor: Colors.white,
                onTap: widget.onRetryNow,
              ),
            ],
            if (!s.forceRelay && !s.pendingRelaySwitch) ...[
              SizedBox(width: s.isConnecting ? 12 : 6),
              _ReconnectActionChip(
                key: VibeReconnectCapsule.relayButtonKey,
                label: l10n.reconnectSwitchRelay,
                backgroundColor: glass.isDark
                    ? const Color.fromRGBO(255, 255, 255, 0.09)
                    : const Color.fromRGBO(15, 23, 42, 0.06),
                foregroundColor: glass.textPrimary,
                onTap: widget.onSwitchRelay,
              ),
            ],
            const SizedBox(width: 4),
            Tooltip(
              message: l10n.reconnectCloseTooltip,
              child: InkWell(
                key: VibeReconnectCapsule.closeButtonKey,
                onTap: widget.onClose,
                borderRadius: BorderRadius.circular(glass.pillRadius),
                child: Padding(
                  padding: const EdgeInsets.all(5),
                  child: Icon(
                    Icons.close_rounded,
                    size: 15,
                    color: glass.textMuted,
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _ReconnectActionChip extends StatelessWidget {
  const _ReconnectActionChip({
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
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(999),
      child: Ink(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
        decoration: BoxDecoration(
          color: backgroundColor,
          borderRadius: BorderRadius.circular(999),
        ),
        child: Text(
          label,
          style: TextStyle(
            fontSize: 11.5,
            fontWeight: FontWeight.w600,
            color: foregroundColor,
          ),
        ),
      ),
    );
  }
}
