import 'dart:ui' show PathMetric;

import 'package:desktop_drop/desktop_drop.dart';
import 'package:flutter/material.dart';
import 'package:flutter_hbb/common/vibe_canvas_drop_controller.dart';
import 'package:flutter_hbb/common/vibe_glass/vibe_glass_theme.dart';
import 'package:flutter_hbb/common/vibe_l10n/vibe_l10n.dart';

/// Tab-visibility-aware wrapper around [DropTarget] for macOS remote canvases.
///
/// Inactive `PageView` tabs kept alive via `AutomaticKeepAliveClientMixin` have
/// a zeroed paint transform, causing `RenderBox.globalToLocal` to return
/// `Offset.zero` and `DropTarget` hit-testing to match unconditionally. Passing
/// `enabled: false` removes the background tab from `DesktopDrop.instance` so
/// dropped files can never upload silently to a non-selected remote host.
class VibeCanvasDropTarget extends StatelessWidget {
  const VibeCanvasDropTarget({
    super.key,
    required this.enabled,
    required this.onDragEntered,
    required this.onDragExited,
    required this.onDragDone,
    required this.child,
  });

  final bool enabled;
  final VoidCallback onDragEntered;
  final VoidCallback onDragExited;
  final ValueChanged<DropDoneDetails> onDragDone;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return DropTarget(
      enable: enabled,
      onDragEntered: (_) {
        if (!enabled) return;
        onDragEntered();
      },
      onDragExited: (_) => onDragExited(),
      onDragDone: (details) {
        if (!enabled) return;
        onDragDone(details);
      },
      child: child,
    );
  }
}

String _formatTransferSpeed(double bytesPerSec) {
  if (!bytesPerSec.isFinite || bytesPerSec <= 0) return '';
  const kb = 1024.0;
  const mb = 1024.0 * 1024.0;
  const gb = 1024.0 * 1024.0 * 1024.0;
  if (bytesPerSec >= gb) {
    return '${(bytesPerSec / gb).toStringAsFixed(1)} GB/s';
  }
  if (bytesPerSec >= mb) {
    return '${(bytesPerSec / mb).toStringAsFixed(1)} MB/s';
  }
  if (bytesPerSec >= kb) {
    return '${(bytesPerSec / kb).toStringAsFixed(0)} KB/s';
  }
  return '${bytesPerSec.round()} B/s';
}

/// Translucent Liquid Glass drag-and-drop hover overlay shown over the 60fps
/// remote desktop canvas while the user drags files from Finder.
///
/// Deliberately avoids per-frame blur filters to preserve 60fps video playback.
class VibeCanvasDropOverlay extends StatelessWidget {
  const VibeCanvasDropOverlay({
    super.key,
    required this.targetSubdir,
  });

  final String targetSubdir;

  static const Key overlayKey = Key('vibe_canvas_drop_overlay');
  static const Key targetPillKey = Key('vibe_canvas_drop_target_pill');

  @override
  Widget build(BuildContext context) {
    final glass = VibeGlassTheme.of(context);
    final l10n = VibeL10n.of(context);
    final cleanTarget = sanitizeVibeDropTargetSubdir(targetSubdir);
    final scrimColor = glass.isDark
        ? const Color.fromRGBO(11, 16, 30, 0.56)
        : const Color.fromRGBO(236, 242, 255, 0.62);
    final cardBg = glass.isDark
        ? const Color.fromRGBO(22, 30, 50, 0.94)
        : const Color.fromRGBO(255, 255, 255, 0.95);

    return IgnorePointer(
      child: Container(
        key: overlayKey,
        color: scrimColor,
        padding: const EdgeInsets.all(24),
        child: CustomPaint(
          painter: _DashedOrbitBorderPainter(
            color: glass.brandOrbitStart.withValues(alpha: 0.72),
            glowColor: glass.brandOrbitEnd.withValues(alpha: 0.28),
            radius: 20,
          ),
          child: Center(
            child: Container(
              constraints: const BoxConstraints(maxWidth: 400),
              padding: const EdgeInsets.symmetric(horizontal: 26, vertical: 22),
              decoration: BoxDecoration(
                color: cardBg,
                borderRadius: BorderRadius.circular(20),
                border: Border.all(
                  color: glass.brandOrbitStart.withValues(alpha: 0.36),
                  width: 1.2,
                ),
                boxShadow: [
                  BoxShadow(
                    color: glass.brandOrbitStart.withValues(alpha: 0.16),
                    blurRadius: 24,
                    offset: const Offset(0, 10),
                  ),
                ],
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Container(
                    width: 48,
                    height: 48,
                    decoration: BoxDecoration(
                      gradient: glass.orbitGradient,
                      shape: BoxShape.circle,
                      boxShadow: [
                        BoxShadow(
                          color: glass.brandOrbitStart.withValues(alpha: 0.34),
                          blurRadius: 16,
                          offset: const Offset(0, 6),
                        ),
                      ],
                    ),
                    child: const Icon(
                      Icons.cloud_upload_rounded,
                      size: 24,
                      color: Colors.white,
                    ),
                  ),
                  const SizedBox(height: 14),
                  Text(
                    l10n.canvasDropHeadline(cleanTarget),
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      fontSize: 16,
                      fontWeight: FontWeight.w700,
                      letterSpacing: -0.2,
                      color: glass.textPrimary,
                    ),
                  ),
                  const SizedBox(height: 6),
                  Text(
                    l10n.canvasDropSubheadline,
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      fontSize: 12,
                      color: glass.textSecondary,
                      height: 1.4,
                    ),
                  ),
                  const SizedBox(height: 12),
                  Container(
                    key: targetPillKey,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 11,
                      vertical: 5,
                    ),
                    decoration: BoxDecoration(
                      color: glass.brandSoft,
                      borderRadius: BorderRadius.circular(glass.pillRadius),
                      border: Border.all(
                        color: glass.brandOrbitStart.withValues(alpha: 0.24),
                      ),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          Icons.folder_outlined,
                          size: 13.5,
                          color: glass.brandOrbitStart,
                        ),
                        const SizedBox(width: 6),
                        Text(
                          '~/$cleanTarget',
                          style: glass.monoStyle(
                            fontSize: 11.5,
                            fontWeight: FontWeight.w600,
                            color: glass.brandOrbitStart,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _DashedOrbitBorderPainter extends CustomPainter {
  const _DashedOrbitBorderPainter({
    required this.color,
    required this.glowColor,
    required this.radius,
  });

  final Color color;
  final Color glowColor;
  final double radius;

  @override
  void paint(Canvas canvas, Size size) {
    final rect = Offset.zero & size;
    final rrect = RRect.fromRectAndRadius(
      rect.deflate(2),
      Radius.circular(radius),
    );
    final glowPaint = Paint()
      ..color = glowColor
      ..style = PaintingStyle.stroke
      ..strokeWidth = 5;
    canvas.drawRRect(rrect, glowPaint);

    final dashPaint = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.8
      ..strokeCap = StrokeCap.round;

    final path = Path()..addRRect(rrect);
    const dashLen = 10.0;
    const gapLen = 7.0;
    for (final PathMetric metric in path.computeMetrics()) {
      double distance = 0;
      while (distance < metric.length) {
        final next = (distance + dashLen).clamp(0.0, metric.length);
        canvas.drawPath(metric.extractPath(distance, next), dashPaint);
        distance += dashLen + gapLen;
      }
    }
  }

  @override
  bool shouldRepaint(covariant _DashedOrbitBorderPainter oldDelegate) {
    return oldDelegate.color != color ||
        oldDelegate.glowColor != glowColor ||
        oldDelegate.radius != radius;
  }
}

/// Compact bottom-right Liquid Glass progress & inline conflict pill for
/// remote canvas drag-and-drop uploads.
///
/// Deliberately avoids per-frame blur layers over the 60fps video canvas.
class VibeCanvasUploadProgressPill extends StatelessWidget {
  const VibeCanvasUploadProgressPill({
    super.key,
    required this.state,
    this.onCancelAll,
    this.onDismiss,
    this.onOverwriteConflict,
    this.onSkipConflict,
    this.onCancelConflict,
  });

  final VibeCanvasDropState state;
  final VoidCallback? onCancelAll;
  final VoidCallback? onDismiss;
  final VoidCallback? onOverwriteConflict;
  final VoidCallback? onSkipConflict;
  final VoidCallback? onCancelConflict;

  static const Key pillKey = Key('vibe_canvas_upload_pill');
  static const Key progressBarKey = Key('vibe_canvas_upload_progress_bar');
  static const Key cancelButtonKey = Key('vibe_canvas_upload_cancel_btn');
  static const Key dismissButtonKey = Key('vibe_canvas_upload_dismiss_btn');
  static const Key conflictSectionKey = Key('vibe_canvas_upload_conflict');
  static const Key overwriteButtonKey = Key('vibe_canvas_upload_overwrite_btn');
  static const Key skipButtonKey = Key('vibe_canvas_upload_skip_btn');
  static const Key conflictCancelButtonKey =
      Key('vibe_canvas_upload_conflict_cancel_btn');

  @override
  Widget build(BuildContext context) {
    if (!state.isVisible) {
      return const SizedBox.shrink();
    }
    final glass = VibeGlassTheme.of(context);
    final l10n = VibeL10n.of(context);
    final surfaceColor = glass.isDark
        ? const Color.fromRGBO(20, 27, 45, 0.95)
        : const Color.fromRGBO(255, 255, 255, 0.96);

    final (Color accent, IconData icon, String headline) = switch (state.phase) {
      VibeCanvasDropPhase.connecting => (
          glass.brandOrbitStart,
          Icons.sync_rounded,
          l10n.canvasDropConnecting,
        ),
      VibeCanvasDropPhase.uploading => (
          glass.brandOrbitStart,
          Icons.cloud_upload_rounded,
          l10n.canvasDropUploadingTitle(state.completedCount, state.totalCount),
        ),
      VibeCanvasDropPhase.conflict => (
          glass.amber,
          Icons.warning_amber_rounded,
          l10n.canvasDropUploadingTitle(state.completedCount, state.totalCount),
        ),
      VibeCanvasDropPhase.completed => (
          glass.mint,
          Icons.check_circle_rounded,
          l10n.canvasDropCompletedTitle(state.totalCount, state.targetSubdir),
        ),
      VibeCanvasDropPhase.error => (
          glass.coral,
          Icons.error_outline_rounded,
          l10n.canvasDropFailedTitle,
        ),
      VibeCanvasDropPhase.idle => (
          glass.brandOrbitStart,
          Icons.cloud_upload_rounded,
          '',
        ),
    };

    final progressVal = state.progress;
    final pctLabel = progressVal != null
        ? '${(progressVal * 100).round().clamp(0, 100)}%'
        : '';
    final speedLabel = _formatTransferSpeed(state.speedBytesPerSec);
    final metaParts = <String>[
      if (pctLabel.isNotEmpty) pctLabel,
      if (speedLabel.isNotEmpty) speedLabel,
    ];

    final subtitle = state.phase == VibeCanvasDropPhase.error
        ? (state.errorMessage ?? '')
        : state.currentFileName;

    return Material(
      color: Colors.transparent,
      child: Container(
        key: pillKey,
        width: 344,
        padding: const EdgeInsets.fromLTRB(14, 12, 12, 12),
      decoration: BoxDecoration(
        color: surfaceColor,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(
          color: state.phase == VibeCanvasDropPhase.conflict
              ? glass.amber.withValues(alpha: 0.52)
              : state.phase == VibeCanvasDropPhase.error
                  ? glass.coral.withValues(alpha: 0.5)
                  : glass.glassBorderOuter,
          width: 1.1,
        ),
        boxShadow: [
          BoxShadow(
            color: const Color.fromRGBO(2, 6, 23, 0.24),
            blurRadius: 20,
            offset: const Offset(0, 8),
          ),
        ],
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Container(
                width: 26,
                height: 26,
                decoration: BoxDecoration(
                  color: accent.withValues(alpha: 0.14),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: state.phase == VibeCanvasDropPhase.connecting
                    ? Padding(
                        padding: const EdgeInsets.all(6),
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          valueColor: AlwaysStoppedAnimation<Color>(accent),
                        ),
                      )
                    : Icon(icon, size: 15, color: accent),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            headline,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 12.5,
                              fontWeight: FontWeight.w700,
                              color: glass.textPrimary,
                            ),
                          ),
                        ),
                        if (metaParts.isNotEmpty &&
                            state.phase == VibeCanvasDropPhase.uploading) ...[
                          const SizedBox(width: 6),
                          Text(
                            metaParts.join(' · '),
                            style: glass.monoStyle(
                              fontSize: 11,
                              color: glass.textSecondary,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ],
                      ],
                    ),
                    if (subtitle.isNotEmpty) ...[
                      const SizedBox(height: 2),
                      Text(
                        subtitle,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 11,
                          color: state.phase == VibeCanvasDropPhase.error
                              ? glass.coral
                              : glass.textSecondary,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              const SizedBox(width: 4),
              if (state.isActive)
                Tooltip(
                  message: l10n.canvasDropCancelTooltip,
                  child: InkWell(
                    key: cancelButtonKey,
                    onTap: onCancelAll,
                    borderRadius: BorderRadius.circular(8),
                    child: Padding(
                      padding: const EdgeInsets.all(4),
                      child: Icon(
                        Icons.close_rounded,
                        size: 16,
                        color: glass.textMuted,
                      ),
                    ),
                  ),
                )
              else
                Tooltip(
                  message: l10n.canvasDropDismissTooltip,
                  child: InkWell(
                    key: dismissButtonKey,
                    onTap: onDismiss,
                    borderRadius: BorderRadius.circular(8),
                    child: Padding(
                      padding: const EdgeInsets.all(4),
                      child: Icon(
                        Icons.close_rounded,
                        size: 16,
                        color: glass.textMuted,
                      ),
                    ),
                  ),
                ),
            ],
          ),
          if (state.phase == VibeCanvasDropPhase.connecting ||
              state.phase == VibeCanvasDropPhase.uploading ||
              state.phase == VibeCanvasDropPhase.conflict) ...[
            const SizedBox(height: 9),
            ClipRRect(
              borderRadius: BorderRadius.circular(glass.pillRadius),
              child: LinearProgressIndicator(
                key: progressBarKey,
                value: progressVal,
                minHeight: 4,
                backgroundColor: glass.divider,
                valueColor: AlwaysStoppedAnimation<Color>(accent),
              ),
            ),
          ],
          if (state.conflict != null) ...[
            const SizedBox(height: 10),
            Container(
              key: conflictSectionKey,
              padding: const EdgeInsets.all(9),
              decoration: BoxDecoration(
                color: glass.isDark
                    ? const Color.fromRGBO(245, 158, 11, 0.12)
                    : glass.amberSoft,
                borderRadius: BorderRadius.circular(11),
                border: Border.all(
                  color: glass.amber.withValues(alpha: 0.35),
                ),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(
                    l10n.canvasDropConflictTitle(state.conflict!.fileName),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 11.5,
                      fontWeight: FontWeight.w600,
                      color: glass.textPrimary,
                    ),
                  ),
                  const SizedBox(height: 8),
                  Wrap(
                    alignment: WrapAlignment.end,
                    spacing: 6,
                    runSpacing: 6,
                    children: [
                      _DropInlinePillButton(
                        key: conflictCancelButtonKey,
                        label: l10n.canvasDropConflictCancel,
                        backgroundColor: Colors.transparent,
                        foregroundColor: glass.textSecondary,
                        borderColor: glass.divider,
                        onTap: onCancelConflict,
                      ),
                      _DropInlinePillButton(
                        key: skipButtonKey,
                        label: l10n.canvasDropConflictSkip,
                        backgroundColor: glass.isDark
                            ? const Color.fromRGBO(255, 255, 255, 0.08)
                            : const Color.fromRGBO(15, 23, 42, 0.06),
                        foregroundColor: glass.textPrimary,
                        onTap: onSkipConflict,
                      ),
                      _DropInlinePillButton(
                        key: overwriteButtonKey,
                        label: l10n.canvasDropConflictOverwrite,
                        backgroundColor: glass.amber,
                        foregroundColor: Colors.white,
                        onTap: onOverwriteConflict,
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ],
        ],
      ),
      ),
    );
  }
}

class _DropInlinePillButton extends StatelessWidget {
  const _DropInlinePillButton({
    super.key,
    required this.label,
    required this.backgroundColor,
    required this.foregroundColor,
    this.borderColor,
    this.onTap,
  });

  final String label;
  final Color backgroundColor;
  final Color foregroundColor;
  final Color? borderColor;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(999),
        child: Ink(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4.5),
          decoration: BoxDecoration(
            color: backgroundColor,
            borderRadius: BorderRadius.circular(999),
            border: borderColor != null ? Border.all(color: borderColor!) : null,
          ),
          child: Text(
            label,
            style: TextStyle(
              fontSize: 11,
              fontWeight: FontWeight.w600,
              color: foregroundColor,
            ),
          ),
        ),
      ),
    );
  }
}
