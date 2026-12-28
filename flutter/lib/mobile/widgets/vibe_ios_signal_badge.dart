import 'package:flutter/material.dart';
import 'package:flutter_hbb/common/vibe_l10n/vibe_l10n.dart';
import 'package:flutter_hbb/models/model.dart';

/// Semantic health tier for the darkroom top-left 4-bar signal badge.
enum VibeIosSignalHealthLevel {
  good,
  medium,
  poor,
  reconnecting,
}

/// Immutable resolved visual state for [VibeIosSignalBadge].
@immutable
class VibeIosSignalHealth {
  const VibeIosSignalHealth({
    required this.activeBars,
    required this.color,
    required this.level,
  });

  /// Number of lit signal bars in `1..4`.
  final int activeBars;
  final Color color;
  final VibeIosSignalHealthLevel level;

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is VibeIosSignalHealth &&
        other.activeBars == activeBars &&
        other.color == color &&
        other.level == level;
  }

  @override
  int get hashCode => Object.hash(activeBars, color, level);
}

const Color kVibeIosSignalColorGood = Color(0xFF10B981);
const Color kVibeIosSignalColorMedium = Color(0xFFF59E0B);
const Color kVibeIosSignalColorPoor = Color(0xFFEF4444);

/// Pure mapping from transport directness, RTT latency, and reconnect state to
/// the 4-bar darkroom signal badge health state (`P08` / `P12`).
///
/// Priority:
/// 1. Reconnecting -> 1 bar coral red (`#EF4444`)
/// 2. `delayMs > 130` -> 2 bars coral red (`#EF4444`)
/// 3. Relay (`direct == false`) or `delayMs > 45` -> 3 bars amber (`#F59E0B`)
/// 4. Direct P2P/Tailscale `<= 45ms` or no sample yet -> 4 bars emerald (`#10B981`)
VibeIosSignalHealth resolveVibeIosSignalHealth({
  required bool? direct,
  required int? delayMs,
  required bool isReconnecting,
}) {
  if (isReconnecting) {
    return const VibeIosSignalHealth(
      activeBars: 1,
      color: kVibeIosSignalColorPoor,
      level: VibeIosSignalHealthLevel.reconnecting,
    );
  }
  if (delayMs != null && delayMs > 130) {
    return const VibeIosSignalHealth(
      activeBars: 2,
      color: kVibeIosSignalColorPoor,
      level: VibeIosSignalHealthLevel.poor,
    );
  }
  if (direct == false || (delayMs != null && delayMs > 45)) {
    return const VibeIosSignalHealth(
      activeBars: 3,
      color: kVibeIosSignalColorMedium,
      level: VibeIosSignalHealthLevel.medium,
    );
  }
  return const VibeIosSignalHealth(
    activeBars: 4,
    color: kVibeIosSignalColorGood,
    level: VibeIosSignalHealthLevel.good,
  );
}

/// Top-left darkroom 4-bar link signal badge (`P08` / `P12`).
///
/// Visual shell is `28 × 28 pt` (radius `7 pt`, `#14161B` @ `0.82`, `0.5 pt`
/// `#FFFFFF1A` border) centered inside a strict `44 × 44 pt` hit target.
/// Listens locally to [qualityMonitorModel] via [ListenableBuilder] so 1Hz
/// telemetry updates never rebuild the remote video canvas.
class VibeIosSignalBadge extends StatelessWidget {
  const VibeIosSignalBadge({
    super.key,
    required this.qualityMonitorModel,
    required this.onTap,
    this.isReconnecting = false,
    this.directOverride,
  });

  final QualityMonitorModel qualityMonitorModel;
  final VoidCallback onTap;
  final bool isReconnecting;
  final bool? directOverride;

  static const Key badgeButtonKey = Key('vibe_ios_signal_badge_btn');
  static const Key badgeVisualKey = Key('vibe_ios_signal_badge_visual');
  static Key barKey(int index) => Key('vibe_ios_signal_bar_$index');

  static const Color _surfaceColor = Color.fromRGBO(20, 22, 27, 0.82);
  static const Color _borderColor = Color(0x1AFFFFFF);
  static const Color _inactiveBarColor = Color(0x38FFFFFF);
  static const List<double> _barHeights = <double>[5.0, 8.0, 11.0, 14.0];

  int? _readDelayMs(QualityMonitorData data) {
    return data.delayMs ??
        (data.delay != null ? int.tryParse(data.delay!.trim()) : null);
  }

  String _semanticLabel(VibeStrings l10n, VibeIosSignalHealth health) {
    final status = switch (health.level) {
      VibeIosSignalHealthLevel.good => l10n.iosSignalBadgeGoodLabel,
      VibeIosSignalHealthLevel.medium => l10n.iosSignalBadgeMediumLabel,
      VibeIosSignalHealthLevel.poor => l10n.iosSignalBadgePoorLabel,
      VibeIosSignalHealthLevel.reconnecting =>
        l10n.iosSignalBadgeReconnectingLabel,
    };
    return '${l10n.iosSignalBadgeTooltip}: $status';
  }

  @override
  Widget build(BuildContext context) {
    final l10n = VibeL10n.of(context);
    return ListenableBuilder(
      listenable: qualityMonitorModel,
      builder: (context, _) {
        final data = qualityMonitorModel.data;
        final direct =
            directOverride ?? qualityMonitorModel.parent.target?.ffiModel.direct;
        final delayMs = _readDelayMs(data);
        final health = resolveVibeIosSignalHealth(
          direct: direct,
          delayMs: delayMs,
          isReconnecting: isReconnecting,
        );

        return Semantics(
          button: true,
          label: _semanticLabel(l10n, health),
          child: Tooltip(
            message: l10n.iosSignalBadgeTooltip,
            child: GestureDetector(
              key: badgeButtonKey,
              behavior: HitTestBehavior.opaque,
              onTap: onTap,
              child: SizedBox(
                width: 44,
                height: 44,
                child: Center(
                  child: Container(
                    key: badgeVisualKey,
                    width: 28,
                    height: 28,
                    decoration: BoxDecoration(
                      color: _surfaceColor,
                      borderRadius: BorderRadius.circular(7),
                      border: Border.all(
                        color: _borderColor,
                        width: 0.5,
                      ),
                    ),
                    child: Center(
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.end,
                        children: [
                          for (var i = 0; i < _barHeights.length; i++) ...[
                            if (i > 0) const SizedBox(width: 2),
                            Container(
                              key: barKey(i),
                              width: 2.5,
                              height: _barHeights[i],
                              decoration: BoxDecoration(
                                color: i < health.activeBars
                                    ? health.color
                                    : _inactiveBarColor,
                                borderRadius: BorderRadius.circular(1.25),
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}
