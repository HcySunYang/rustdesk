import 'package:flutter/material.dart';
import 'package:flutter_hbb/common.dart';
import 'package:flutter_hbb/common/shared_state.dart';
import 'package:flutter_hbb/common/vibe_display_utils.dart';
import 'package:flutter_hbb/common/vibe_glass/vibe_glass_theme.dart';
import 'package:flutter_hbb/common/vibe_l10n/vibe_l10n.dart';
import 'package:flutter_hbb/common/vibe_quality.dart';
import 'package:flutter_hbb/common/widgets/toolbar.dart'
    show allowDisplaySwitchInPrivacyMode;
import 'package:flutter_hbb/models/model.dart';
import 'package:flutter_hbb/models/platform_model.dart';
import 'package:flutter_hbb/utils/platform_channel.dart';
import 'package:get/get.dart';
import 'package:provider/provider.dart';

/// Live session adapter for the 30px macOS PiP cruise window header bar (M04).
class VibeRemotePipHeaderBar extends StatelessWidget {
  const VibeRemotePipHeaderBar({
    super.key,
    required this.id,
    required this.ffi,
    required this.onRestoreWindow,
    this.restoreHotkeyHint = '⌥ G',
  });

  final String id;
  final FFI ffi;
  final VoidCallback onRestoreWindow;
  final String restoreHotkeyHint;

  String _resolvePeerTitle(PeerInfo pi) {
    try {
      final alias = bind.mainGetPeerOptionSync(id: id, key: 'alias').trim();
      if (alias.isNotEmpty) return alias;
    } catch (_) {}
    final hostname = pi.hostname.trim();
    if (hostname.isNotEmpty) return hostname;
    return getDesktopTabLabel(id, '');
  }

  void _handleSwitchDisplay(int displayIndex) {
    final pi = ffi.ffiModel.pi;
    final privacyMode = PrivacyModeState.find(id).value;
    if (privacyMode.isNotEmpty &&
        !allowDisplaySwitchInPrivacyMode(pi, privacyMode)) {
      return;
    }
    if (displayIndex < 0 || displayIndex >= pi.displays.length) return;
    if (displayIndex == pi.currentDisplay) return;
    openMonitorInTheSameTab(displayIndex, ffi, pi, updateCursorPos: false);
  }

  @override
  Widget build(BuildContext context) {
    final ffiModel = Provider.of<FfiModel>(context);
    final pi = ffiModel.pi;
    final currentDisplayState = CurrentDisplayState.find(id);
    final privacyModeState = PrivacyModeState.find(id);

    return Obx(() {
      final displays = pi.displays.toList(growable: false);
      final currentDisplay = currentDisplayState.value;
      final privacyMode = privacyModeState.value;
      final canSwitch = privacyMode.isEmpty ||
          allowDisplaySwitchInPrivacyMode(pi, privacyMode);

      return VibePipHeaderBar(
        peerTitle: _resolvePeerTitle(pi),
        displayCount: displays.length,
        currentDisplay: currentDisplay,
        canSwitchDisplay: canSwitch,
        privacyModeActive: privacyMode.isNotEmpty,
        qualityMonitorModel: ffi.qualityMonitorModel,
        restoreHotkeyHint: restoreHotkeyHint,
        onSwitchDisplay: _handleSwitchDisplay,
        onStartWindowDrag: () => RdPlatformChannel.instance.startVibeWindowDrag(),
        onRestoreWindow: onRestoreWindow,
      );
    });
  }
}

/// 30px Liquid Glass-styled header bar for the always-on-top PiP cruise window.
///
/// Strictly avoids [BackdropFilter] to preserve zero per-frame blur overhead
/// during 60fps remote video playback.
class VibePipHeaderBar extends StatelessWidget {
  const VibePipHeaderBar({
    super.key,
    required this.peerTitle,
    required this.displayCount,
    required this.currentDisplay,
    required this.onRestoreWindow,
    this.canSwitchDisplay = true,
    this.privacyModeActive = false,
    this.qualityMonitorModel,
    this.restoreHotkeyHint = '⌥ G',
    this.onSwitchDisplay,
    this.onStartWindowDrag,
  });

  final String peerTitle;
  final int displayCount;
  final int currentDisplay;
  final bool canSwitchDisplay;
  final bool privacyModeActive;
  final QualityMonitorModel? qualityMonitorModel;
  final String restoreHotkeyHint;
  final ValueChanged<int>? onSwitchDisplay;
  final VoidCallback? onStartWindowDrag;
  final VoidCallback onRestoreWindow;

  static const Key headerKey = Key('vibe_pip_header_bar');
  static const Key dragRegionKey = Key('vibe_pip_drag_region');
  static const Key prevDisplayKey = Key('vibe_pip_prev_display');
  static const Key nextDisplayKey = Key('vibe_pip_next_display');
  static const Key displayBadgeKey = Key('vibe_pip_display_badge');
  static const Key privacyShieldKey = Key('vibe_pip_privacy_shield');
  static const Key metricsKey = Key('vibe_pip_metrics');
  static const Key restoreButtonKey = Key('vibe_pip_restore_button');

  int get _normalizedIndex {
    if (displayCount <= 0) return 0;
    if (currentDisplay < 0 || currentDisplay >= displayCount) return 0;
    return currentDisplay;
  }

  void _stepDisplay(int delta) {
    if (!canSwitchDisplay || displayCount <= 1) return;
    final next = (_normalizedIndex + delta + displayCount) % displayCount;
    onSwitchDisplay?.call(next);
  }

  @override
  Widget build(BuildContext context) {
    final glass = VibeGlassTheme.of(context);
    final headerBg = glass.isDark
        ? const Color.fromRGBO(18, 25, 42, 0.96)
        : const Color.fromRGBO(246, 249, 255, 0.97);

    return RepaintBoundary(
      child: Container(
        key: headerKey,
        height: kVibePipHeaderHeight,
        decoration: BoxDecoration(
          color: headerBg,
          border: Border(
            bottom: BorderSide(
              color: glass.isDark
                  ? glass.glassBorderInner
                  : glass.glassBorderOuter,
              width: 1,
            ),
          ),
        ),
        padding: const EdgeInsets.symmetric(horizontal: 8),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            Expanded(
              child: GestureDetector(
                key: dragRegionKey,
                behavior: HitTestBehavior.translucent,
                onPanStart: (_) => onStartWindowDrag?.call(),
                onDoubleTap: onRestoreWindow,
                child: SizedBox(
                  height: kVibePipHeaderHeight,
                  child: Row(
                    children: [
                      _OnlinePulseDot(color: glass.mint),
                      const SizedBox(width: 6),
                      Flexible(
                        child: Text(
                          peerTitle,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 11.5,
                            fontWeight: FontWeight.w600,
                            color: glass.textPrimary,
                          ),
                        ),
                      ),
                      if (privacyModeActive) ...[
                        const SizedBox(width: 6),
                        Tooltip(
                          message: context.vibeL10n.pipPrivacyShieldTooltip,
                          child: Container(
                            key: privacyShieldKey,
                            padding: const EdgeInsets.symmetric(
                              horizontal: 4,
                              vertical: 2,
                            ),
                            decoration: BoxDecoration(
                              color: glass.coralSoft,
                              borderRadius: BorderRadius.circular(
                                glass.pillRadius,
                              ),
                              border: Border.all(
                                color: glass.coral.withAlpha(110),
                                width: 0.8,
                              ),
                            ),
                            child: Icon(
                              Icons.shield_rounded,
                              size: 11,
                              color: glass.coral,
                            ),
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              ),
            ),
            if (displayCount > 1) ...[
              const SizedBox(width: 4),
              _DisplayStepper(
                currentNumber: _normalizedIndex + 1,
                totalCount: displayCount,
                enabled: canSwitchDisplay,
                onPrev: () => _stepDisplay(-1),
                onNext: () => _stepDisplay(1),
              ),
            ],
            if (qualityMonitorModel != null) ...[
              const SizedBox(width: 6),
              _PipCompactMetrics(qualityMonitorModel: qualityMonitorModel!),
            ],
            const SizedBox(width: 6),
            _PipRestoreButton(
              hotkeyHint: restoreHotkeyHint,
              onPressed: onRestoreWindow,
            ),
          ],
        ),
      ),
    );
  }
}

class _OnlinePulseDot extends StatelessWidget {
  const _OnlinePulseDot({required this.color});

  final Color color;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: 7,
      height: 7,
      decoration: BoxDecoration(
        color: color,
        shape: BoxShape.circle,
        boxShadow: [
          BoxShadow(
            color: color.withAlpha(130),
            blurRadius: 5,
          ),
        ],
      ),
    );
  }
}

class _DisplayStepper extends StatelessWidget {
  const _DisplayStepper({
    required this.currentNumber,
    required this.totalCount,
    required this.enabled,
    required this.onPrev,
    required this.onNext,
  });

  final int currentNumber;
  final int totalCount;
  final bool enabled;
  final VoidCallback onPrev;
  final VoidCallback onNext;

  @override
  Widget build(BuildContext context) {
    final glass = VibeGlassTheme.of(context);
    final l10n = context.vibeL10n;
    final bg = glass.isDark
        ? const Color.fromRGBO(255, 255, 255, 0.06)
        : const Color.fromRGBO(15, 23, 42, 0.05);

    return Container(
      height: 20,
      padding: const EdgeInsets.symmetric(horizontal: 2),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(glass.pillRadius),
        border: Border.all(
          color: glass.isDark ? glass.glassBorderInner : glass.glassBorderOuter,
          width: 0.8,
        ),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          _StepperArrow(
            key: VibePipHeaderBar.prevDisplayKey,
            icon: Icons.chevron_left_rounded,
            tooltip: l10n.pipPrevDisplayTooltip,
            enabled: enabled,
            onTap: onPrev,
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 2),
            child: Text(
              l10n.pipDisplayBadge(currentNumber, totalCount),
              key: VibePipHeaderBar.displayBadgeKey,
              style: glass.monoStyle(
                fontSize: 10,
                color: enabled ? glass.textPrimary : glass.textMuted,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
          _StepperArrow(
            key: VibePipHeaderBar.nextDisplayKey,
            icon: Icons.chevron_right_rounded,
            tooltip: l10n.pipNextDisplayTooltip,
            enabled: enabled,
            onTap: onNext,
          ),
        ],
      ),
    );
  }
}

class _StepperArrow extends StatelessWidget {
  const _StepperArrow({
    super.key,
    required this.icon,
    required this.tooltip,
    required this.enabled,
    required this.onTap,
  });

  final IconData icon;
  final String tooltip;
  final bool enabled;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final glass = VibeGlassTheme.of(context);
    return Tooltip(
      message: enabled ? tooltip : context.vibeL10n.pipPrivacySwitchDisabled,
      child: MouseRegion(
        cursor: enabled ? SystemMouseCursors.click : SystemMouseCursors.basic,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: enabled ? onTap : null,
          child: SizedBox(
            width: 16,
            height: 18,
            child: Icon(
              icon,
              size: 13,
              color: enabled ? glass.textSecondary : glass.textMuted,
            ),
          ),
        ),
      ),
    );
  }
}

class _PipCompactMetrics extends StatelessWidget {
  const _PipCompactMetrics({required this.qualityMonitorModel});

  final QualityMonitorModel qualityMonitorModel;

  @override
  Widget build(BuildContext context) {
    final glass = VibeGlassTheme.of(context);
    return ListenableBuilder(
      listenable: qualityMonitorModel,
      builder: (context, _) {
        final data = qualityMonitorModel.data;
        final rttMs = data.delayMs ??
            (data.delay != null ? int.tryParse(data.delay!.trim()) : null);
        final rttText = rttMs != null
            ? '${rttMs}ms'
            : (data.delay != null && data.delay!.trim().isNotEmpty
                ? '${data.delay!.trim()}ms'
                : '-ms');
        final fpsText = (data.fps != null && data.fps!.trim().isNotEmpty)
            ? '${data.fps!.trim()}fps'
            : '-fps';
        final severity = classifyRttSeverity(rttMs);
        final color = switch (severity) {
          VibeMetricSeverity.normal => glass.textSecondary,
          VibeMetricSeverity.warn => glass.amber,
          VibeMetricSeverity.critical => glass.coral,
        };

        return Text(
          '$rttText · $fpsText',
          key: VibePipHeaderBar.metricsKey,
          style: glass.monoStyle(
            fontSize: 10,
            color: color,
            fontWeight: severity == VibeMetricSeverity.normal
                ? FontWeight.w500
                : FontWeight.w700,
          ),
        );
      },
    );
  }
}

class _PipRestoreButton extends StatefulWidget {
  const _PipRestoreButton({
    required this.hotkeyHint,
    required this.onPressed,
  });

  final String hotkeyHint;
  final VoidCallback onPressed;

  @override
  State<_PipRestoreButton> createState() => _PipRestoreButtonState();
}

class _PipRestoreButtonState extends State<_PipRestoreButton> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final glass = VibeGlassTheme.of(context);
    final l10n = context.vibeL10n;
    final bg = _hovered ? glass.brandOrbitStart : glass.brandSoft;
    final fg = _hovered ? glass.primaryCtaFg : glass.brandOrbitStart;

    return Tooltip(
      message: l10n.pipRestoreTooltip(widget.hotkeyHint),
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        onEnter: (_) => setState(() => _hovered = true),
        onExit: (_) => setState(() => _hovered = false),
        child: GestureDetector(
          key: VibePipHeaderBar.restoreButtonKey,
          behavior: HitTestBehavior.opaque,
          onTap: widget.onPressed,
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 120),
            height: 20,
            padding: const EdgeInsets.symmetric(horizontal: 7),
            decoration: BoxDecoration(
              color: bg,
              borderRadius: BorderRadius.circular(glass.pillRadius),
              border: Border.all(
                color: glass.brandOrbitStart.withAlpha(_hovered ? 230 : 120),
                width: 0.9,
              ),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  Icons.open_in_full_rounded,
                  size: 11,
                  color: fg,
                ),
                const SizedBox(width: 4),
                Text(
                  l10n.pipRestoreButton,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 10.5,
                    fontWeight: FontWeight.w600,
                    color: fg,
                  ),
                ),
                if (widget.hotkeyHint.isNotEmpty) ...[
                  const SizedBox(width: 4),
                  Text(
                    widget.hotkeyHint,
                    style: glass.monoStyle(
                      fontSize: 9.5,
                      color: _hovered
                          ? glass.primaryCtaFg.withAlpha(220)
                          : glass.textSecondary,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Transparent canvas interaction shield mounted over the remote video while
/// in PiP cruise mode.
///
/// Prevents stray clicks in the small floating monitor from stealing keyboard
/// focus or sending unintended clicks to the remote IDE, while allowing an
/// instant double-click anywhere on the video to restore the full window.
class VibePipCanvasOverlay extends StatefulWidget {
  const VibePipCanvasOverlay({
    super.key,
    required this.onRestoreWindow,
    this.restoreHotkeyHint = '⌥ G',
  });

  final VoidCallback onRestoreWindow;
  final String restoreHotkeyHint;

  static const Key overlayKey = Key('vibe_pip_canvas_overlay');

  @override
  State<VibePipCanvasOverlay> createState() => _VibePipCanvasOverlayState();
}

class _VibePipCanvasOverlayState extends State<VibePipCanvasOverlay> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final glass = VibeGlassTheme.of(context);
    return Positioned.fill(
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        onEnter: (_) => setState(() => _hovered = true),
        onExit: (_) => setState(() => _hovered = false),
        child: GestureDetector(
          key: VibePipCanvasOverlay.overlayKey,
          behavior: HitTestBehavior.opaque,
          onDoubleTap: widget.onRestoreWindow,
          child: Align(
            alignment: Alignment.bottomCenter,
            child: IgnorePointer(
              child: AnimatedOpacity(
                opacity: _hovered ? 1.0 : 0.0,
                duration: const Duration(milliseconds: 140),
                child: Container(
                  margin: const EdgeInsets.fromLTRB(10, 0, 10, 10),
                  padding:
                      const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                  decoration: BoxDecoration(
                    color: const Color.fromRGBO(14, 19, 32, 0.78),
                    borderRadius: BorderRadius.circular(glass.pillRadius),
                    border: Border.all(
                      color: const Color.fromRGBO(255, 255, 255, 0.18),
                      width: 0.8,
                    ),
                  ),
                  child: Text(
                    context.vibeL10n
                        .pipCanvasRestoreHint(widget.restoreHotkeyHint),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: 10.5,
                      fontWeight: FontWeight.w500,
                      color: Colors.white,
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
