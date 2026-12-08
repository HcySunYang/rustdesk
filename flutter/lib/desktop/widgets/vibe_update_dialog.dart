import 'package:flutter/material.dart';
import 'package:flutter_hbb/common/vibe_glass/vibe_glass_theme.dart';
import 'package:flutter_hbb/common/vibe_glass/vibe_glass_widgets.dart';
import 'package:flutter_hbb/common/vibe_l10n/vibe_l10n.dart';
import 'package:flutter_hbb/common/vibe_update_controller.dart';

/// Presents the Liquid Glass macOS in-app update dialog (`AU01` Light /
/// `AU02-Dark`). Uses crisp translucent surface styling with zero per-frame
/// `BackdropFilter` overhead.
Future<void> showVibeUpdateDialog(
  BuildContext context, {
  required VibeUpdateController controller,
}) {
  final isDark = Theme.of(context).brightness == Brightness.dark;
  final l10n = context.vibeL10n;
  return showGeneralDialog<void>(
    context: context,
    barrierDismissible: true,
    barrierLabel: l10n.updateBarrierLabel,
    barrierColor: Colors.black.withAlpha(isDark ? 145 : 75),
    transitionDuration: const Duration(milliseconds: 180),
    pageBuilder: (ctx, animation, secondaryAnimation) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(20),
          child: VibeUpdateDialog(controller: controller),
        ),
      );
    },
    transitionBuilder: (ctx, animation, secondaryAnimation, child) {
      final curved =
          CurvedAnimation(parent: animation, curve: Curves.easeOutCubic);
      return FadeTransition(
        opacity: curved,
        child: ScaleTransition(
          scale: Tween<double>(begin: 0.96, end: 1.0).animate(curved),
          child: child,
        ),
      );
    },
  ).whenComplete(() {
    final phase = controller.state.effectivePhase;
    if (phase == VibeUpdatePhase.downloading ||
        phase == VibeUpdatePhase.verifying ||
        (phase == VibeUpdatePhase.available && controller.autoInstallOnReady)) {
      controller.continueInBackground();
    }
  });
}

/// Centered single-column Liquid Glass update modal (`428px` wide, `24px`
/// radius, zero per-frame `BackdropFilter`).
class VibeUpdateDialog extends StatelessWidget {
  const VibeUpdateDialog({
    super.key,
    required this.controller,
    this.onClose,
  });

  final VibeUpdateController controller;
  final VoidCallback? onClose;

  static const Key dialogKey = ValueKey('vibe-update-dialog');
  static const Key closeButtonKey = ValueKey('vibe-update-close-button');
  static const Key skipVersionButtonKey = ValueKey('vibe-update-skip-button');
  static const Key laterButtonKey = ValueKey('vibe-update-later-button');
  static const Key downloadAndUpdateButtonKey =
      ValueKey('vibe-update-download-button');
  static const Key cancelDownloadButtonKey =
      ValueKey('vibe-update-cancel-button');
  static const Key backgroundDownloadButtonKey =
      ValueKey('vibe-update-background-button');
  static const Key installLaterButtonKey =
      ValueKey('vibe-update-install-later-button');
  static const Key installAndRestartButtonKey =
      ValueKey('vibe-update-install-restart-button');
  static const Key activeConnectionsNoticeKey =
      ValueKey('vibe-update-active-connections-notice');
  static const Key openPortalButtonKey =
      ValueKey('vibe-update-open-portal-button');
  static const Key retryButtonKey = ValueKey('vibe-update-retry-button');
  static const Key doneButtonKey = ValueKey('vibe-update-done-button');
  static const Key progressBarKey = ValueKey('vibe-update-progress-bar');

  void _close(BuildContext context, VibeUpdateState state) {
    if (state.effectivePhase == VibeUpdatePhase.downloading ||
        state.effectivePhase == VibeUpdatePhase.verifying) {
      controller.continueInBackground();
    }
    if (onClose != null) {
      onClose!();
    } else {
      Navigator.of(context).maybePop();
    }
  }

  @override
  Widget build(BuildContext context) {
    final glass = VibeGlassTheme.of(context);
    final surfaceColor = glass.isDark
        ? const Color.fromRGBO(24, 32, 52, 0.96)
        : const Color.fromRGBO(255, 255, 255, 0.96);

    return AnimatedBuilder(
      animation: controller,
      builder: (context, _) {
        final state = controller.state;
        final phase = state.effectivePhase;
        final isInstalling = phase == VibeUpdatePhase.installing;

        return PopScope(
          canPop: !isInstalling,
          child: Material(
            type: MaterialType.transparency,
            child: ConstrainedBox(
              constraints: BoxConstraints(
                maxWidth: 428,
                maxHeight: MediaQuery.of(context).size.height - 40,
              ),
              child: SizedBox(
                key: VibeUpdateDialog.dialogKey,
                width: 428,
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    color: surfaceColor,
                    borderRadius: BorderRadius.circular(24),
                    border: Border.all(
                      color: glass.isDark
                          ? glass.glassBorderInner
                          : glass.glassBorderOuter,
                      width: 1,
                    ),
                    boxShadow: [
                      BoxShadow(
                        color: glass.isDark
                            ? const Color.fromRGBO(2, 6, 23, 0.56)
                            : const Color.fromRGBO(15, 23, 42, 0.14),
                        blurRadius: 36,
                        offset: const Offset(0, 16),
                      ),
                    ],
                  ),
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(23.5),
                    child: SingleChildScrollView(
                      padding: const EdgeInsets.fromLTRB(24, 22, 24, 22),
                      child: _buildBodyForPhase(context, glass, state, phase),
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

  Widget _buildBodyForPhase(
    BuildContext context,
    VibeGlassTheme glass,
    VibeUpdateState state,
    VibeUpdatePhase phase,
  ) {
    switch (phase) {
      case VibeUpdatePhase.idle:
      case VibeUpdatePhase.checking:
        return _buildCheckingView(context, glass, state);
      case VibeUpdatePhase.upToDate:
        return _buildUpToDateView(context, glass, state);
      case VibeUpdatePhase.available:
        return _buildAvailableView(context, glass, state);
      case VibeUpdatePhase.downloading:
      case VibeUpdatePhase.verifying:
        return _buildDownloadingView(context, glass, state, phase);
      case VibeUpdatePhase.readyToInstall:
      case VibeUpdatePhase.installing:
        return _buildReadyOrInstallingView(
          context,
          glass,
          state,
          installing: phase == VibeUpdatePhase.installing,
        );
      case VibeUpdatePhase.error:
        return _buildErrorView(context, glass, state);
    }
  }

  Widget _buildHeader(
    BuildContext context,
    VibeGlassTheme glass, {
    required Widget badge,
    required String title,
    Widget? subtitle,
    bool showClose = true,
    required VibeUpdateState state,
  }) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        badge,
        const SizedBox(width: 12),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                title,
                style: TextStyle(
                  fontSize: 17,
                  fontWeight: FontWeight.w700,
                  letterSpacing: -0.25,
                  color: glass.textPrimary,
                ),
              ),
              if (subtitle != null) ...[
                const SizedBox(height: 5),
                subtitle,
              ],
            ],
          ),
        ),
        if (showClose) ...[
          const SizedBox(width: 8),
          InkWell(
            key: VibeUpdateDialog.closeButtonKey,
            borderRadius: BorderRadius.circular(999),
            onTap: () => _close(context, state),
            child: Container(
              width: 28,
              height: 28,
              decoration: BoxDecoration(
                color: glass.isDark
                    ? const Color.fromRGBO(255, 255, 255, 0.08)
                    : const Color.fromRGBO(15, 23, 42, 0.05),
                shape: BoxShape.circle,
              ),
              alignment: Alignment.center,
              child: Icon(
                Icons.close_rounded,
                size: 16,
                color: glass.textSecondary,
              ),
            ),
          ),
        ],
      ],
    );
  }

  Widget _buildIconBadge(
    VibeGlassTheme glass, {
    required Color backgroundColor,
    required Color borderColor,
    required IconData icon,
    required Color iconColor,
  }) {
    return Container(
      width: 42,
      height: 42,
      decoration: BoxDecoration(
        color: backgroundColor,
        borderRadius: BorderRadius.circular(13),
        border: Border.all(color: borderColor, width: 1),
      ),
      alignment: Alignment.center,
      child: Icon(icon, size: 22, color: iconColor),
    );
  }

  Widget _buildVersionPill(
    VibeGlassTheme glass,
    String text, {
    Color? backgroundColor,
    Color? textColor,
  }) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: backgroundColor ?? glass.brandSoft,
        borderRadius: BorderRadius.circular(glass.pillRadius),
      ),
      child: Text(
        text,
        style: glass.monoStyle(
          fontSize: 11,
          fontWeight: FontWeight.w600,
          color: textColor ?? glass.brandOrbitStart,
        ),
      ),
    );
  }

  Widget _buildCheckingView(
    BuildContext context,
    VibeGlassTheme glass,
    VibeUpdateState state,
  ) {
    final l10n = context.vibeL10n;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _buildHeader(
          context,
          glass,
          badge: const VibeBotBadge(size: 42),
          title: l10n.updateCheckingTitle,
          subtitle: Text(
            l10n.updateCheckingSubtitle,
            style: TextStyle(fontSize: 12, color: glass.textSecondary),
          ),
          state: state,
        ),
        const SizedBox(height: 22),
        Container(
          padding: const EdgeInsets.symmetric(vertical: 26, horizontal: 16),
          decoration: BoxDecoration(
            color: glass.isDark
                ? const Color.fromRGBO(255, 255, 255, 0.04)
                : const Color.fromRGBO(243, 246, 252, 0.85),
            borderRadius: BorderRadius.circular(16),
            border: Border.all(color: glass.divider, width: 1),
          ),
          child: Column(
            children: [
              SizedBox(
                width: 24,
                height: 24,
                child: CircularProgressIndicator(
                  strokeWidth: 2.4,
                  valueColor: AlwaysStoppedAnimation<Color>(
                    glass.brandOrbitStart,
                  ),
                ),
              ),
              const SizedBox(height: 12),
              Text(
                state.formattedCurrentVersion.isNotEmpty
                    ? l10n.updateCurrentVersion(state.formattedCurrentVersion)
                    : l10n.updateCheckingVersionFallback,
                style: glass.monoStyle(
                  fontSize: 12,
                  color: glass.textSecondary,
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 18),
        Row(
          mainAxisAlignment: MainAxisAlignment.end,
          children: [
            VibeGlassCapsule(
              key: VibeUpdateDialog.laterButtonKey,
              label: l10n.commonCancel,
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
              fontSize: 12.5,
              onPressed: () => _close(context, state),
            ),
          ],
        ),
      ],
    );
  }

  Widget _buildUpToDateView(
    BuildContext context,
    VibeGlassTheme glass,
    VibeUpdateState state,
  ) {
    final l10n = context.vibeL10n;
    final currentVer = state.formattedCurrentVersion;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _buildHeader(
          context,
          glass,
          badge: _buildIconBadge(
            glass,
            backgroundColor: glass.mintSoft,
            borderColor: glass.mint.withAlpha(80),
            icon: Icons.check_circle_rounded,
            iconColor: glass.mint,
          ),
          title: l10n.updateUpToDateTitle,
          subtitle: currentVer.isNotEmpty
              ? Wrap(
                  spacing: 6,
                  runSpacing: 4,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    _buildVersionPill(
                      glass,
                      currentVer,
                      backgroundColor: glass.mintSoft,
                      textColor: glass.mint,
                    ),
                    Text(
                      'macOS Apple Silicon',
                      style: TextStyle(fontSize: 11.5, color: glass.textMuted),
                    ),
                  ],
                )
              : null,
          state: state,
        ),
        const SizedBox(height: 16),
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 13),
          decoration: BoxDecoration(
            color: glass.isDark
                ? const Color.fromRGBO(255, 255, 255, 0.04)
                : const Color.fromRGBO(243, 246, 252, 0.85),
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: glass.divider, width: 1),
          ),
          child: Text(
            l10n.updateUpToDateBody,
            style: TextStyle(
              fontSize: 12.5,
              height: 1.45,
              color: glass.textSecondary,
            ),
          ),
        ),
        const SizedBox(height: 20),
        Row(
          mainAxisAlignment: MainAxisAlignment.end,
          children: [
            VibeOrbitButton(
              key: VibeUpdateDialog.doneButtonKey,
              label: l10n.commonDone,
              padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 9),
              onPressed: () => _close(context, state),
            ),
          ],
        ),
      ],
    );
  }

  Widget _buildAvailableView(
    BuildContext context,
    VibeGlassTheme glass,
    VibeUpdateState state,
  ) {
    final l10n = context.vibeL10n;
    final locale = context.vibeLocale;
    final currentVer = state.formattedCurrentVersion;
    final latestVer = state.formattedLatestVersion;
    final versionRange = currentVer.isNotEmpty && latestVer.isNotEmpty
        ? '$currentVer → $latestVer'
        : (latestVer.isNotEmpty ? latestVer : currentVer);
    final metaParts = <String>[
      if (state.effectiveSizeLabel.isNotEmpty) state.effectiveSizeLabel,
      if (state.formattedPublishedDate.isNotEmpty) state.formattedPublishedDate,
    ];
    final notes = state.effectiveReleaseNotesFor(l10n: l10n, locale: locale);

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _buildHeader(
          context,
          glass,
          badge: const VibeBotBadge(size: 42),
          title: l10n.updateAvailableTitle,
          subtitle: Wrap(
            spacing: 8,
            runSpacing: 4,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              if (versionRange.isNotEmpty) _buildVersionPill(glass, versionRange),
              if (metaParts.isNotEmpty)
                Text(
                  metaParts.join(' · '),
                  style: glass.monoStyle(
                    fontSize: 11,
                    color: glass.textMuted,
                  ),
                ),
            ],
          ),
          state: state,
        ),
        const SizedBox(height: 16),
        Container(
          padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
          decoration: BoxDecoration(
            color: glass.isDark
                ? const Color.fromRGBO(255, 255, 255, 0.04)
                : const Color.fromRGBO(243, 246, 252, 0.88),
            borderRadius: BorderRadius.circular(16),
            border: Border.all(color: glass.divider, width: 1),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                l10n.updateReleaseNotesTitle,
                style: TextStyle(
                  fontSize: 11.5,
                  fontWeight: FontWeight.w700,
                  color: glass.textMuted,
                ),
              ),
              const SizedBox(height: 8),
              ConstrainedBox(
                constraints: const BoxConstraints(maxHeight: 184),
                child: SingleChildScrollView(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      for (var i = 0; i < notes.length; i++) ...[
                        Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Padding(
                              padding: const EdgeInsets.only(top: 6),
                              child: Container(
                                width: 5,
                                height: 5,
                                decoration: BoxDecoration(
                                  color: glass.brandOrbitStart,
                                  shape: BoxShape.circle,
                                ),
                              ),
                            ),
                            const SizedBox(width: 9),
                            Expanded(
                              child: Text(
                                notes[i],
                                style: TextStyle(
                                  fontSize: 12.5,
                                  height: 1.5,
                                  color: glass.textPrimary,
                                ),
                              ),
                            ),
                          ],
                        ),
                        if (i < notes.length - 1) const SizedBox(height: 6),
                      ],
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 18),
        Row(
          children: [
            Expanded(
              child: Align(
                alignment: Alignment.centerLeft,
                child: TextButton(
                  key: VibeUpdateDialog.skipVersionButtonKey,
                  style: TextButton.styleFrom(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 6, vertical: 6),
                    minimumSize: Size.zero,
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    foregroundColor: glass.textMuted,
                  ),
                  onPressed: () {
                    controller.skipCurrentVersion();
                    _close(context, state);
                  },
                  child: Text(
                    l10n.updateSkipVersion,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w500,
                      color: glass.textMuted,
                    ),
                  ),
                ),
              ),
            ),
            const SizedBox(width: 8),
            VibeGlassCapsule(
              key: VibeUpdateDialog.laterButtonKey,
              label: l10n.updateLater,
              padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 8),
              fontSize: 12.5,
              onPressed: () => _close(context, state),
            ),
            const SizedBox(width: 8),
            VibeOrbitButton(
              key: VibeUpdateDialog.downloadAndUpdateButtonKey,
              label: l10n.updateDownloadAndUpdate,
              padding: const EdgeInsets.symmetric(horizontal: 15, vertical: 9),
              onPressed: () =>
                  controller.startDownload(autoInstallOnReady: true),
            ),
          ],
        ),
      ],
    );
  }

  Widget _buildDownloadingView(
    BuildContext context,
    VibeGlassTheme glass,
    VibeUpdateState state,
    VibeUpdatePhase phase,
  ) {
    final l10n = context.vibeL10n;
    final isVerifying = phase == VibeUpdatePhase.verifying;
    final progress = state.downloadProgress;
    final latestVer = state.formattedLatestVersion;

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _buildHeader(
          context,
          glass,
          badge: const VibeBotBadge(size: 42),
          title: isVerifying
              ? l10n.updateVerifyingTitle
              : l10n.updateDownloadingTitle,
          subtitle: latestVer.isNotEmpty
              ? _buildVersionPill(glass, latestVer)
              : null,
          state: state,
        ),
        const SizedBox(height: 18),
        Row(
          children: [
            Expanded(
              child: Text(
                isVerifying
                    ? l10n.updateVerifyingDetail
                    : state.formattedDownloadStatsFor(l10n),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: glass.monoStyle(
                  fontSize: 12,
                  color: glass.textSecondary,
                ),
              ),
            ),
            const SizedBox(width: 10),
            if (isVerifying)
              SizedBox(
                width: 15,
                height: 15,
                child: CircularProgressIndicator(
                  strokeWidth: 2,
                  valueColor: AlwaysStoppedAnimation<Color>(
                    glass.brandOrbitStart,
                  ),
                ),
              )
            else
              Text(
                '${state.progressPercent}%',
                style: glass.monoStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w700,
                  color: glass.brandOrbitStart,
                ),
              ),
          ],
        ),
        const SizedBox(height: 10),
        _VibeGradientProgressBar(
          key: VibeUpdateDialog.progressBarKey,
          value: isVerifying ? null : progress,
        ),
        const SizedBox(height: 14),
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
          decoration: BoxDecoration(
            color: glass.isDark
                ? const Color.fromRGBO(255, 255, 255, 0.04)
                : const Color.fromRGBO(243, 246, 252, 0.85),
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: glass.divider, width: 1),
          ),
          child: Row(
            children: [
              Icon(
                Icons.verified_user_outlined,
                size: 16,
                color: glass.mint,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  l10n.updateVerifyNotice,
                  style: TextStyle(
                    fontSize: 11.5,
                    color: glass.textSecondary,
                    height: 1.4,
                  ),
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 18),
        Row(
          children: [
            VibeGlassCapsule(
              key: VibeUpdateDialog.cancelDownloadButtonKey,
              label: l10n.updateCancelDownload,
              padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 8),
              fontSize: 12.5,
              textColor: isVerifying ? glass.textMuted : glass.textSecondary,
              onPressed: isVerifying ? null : () => controller.cancelDownload(),
            ),
            const Spacer(),
            VibeGlassCapsule(
              key: VibeUpdateDialog.backgroundDownloadButtonKey,
              label: l10n.updateBackgroundDownload,
              padding: const EdgeInsets.symmetric(horizontal: 15, vertical: 8),
              fontSize: 12.5,
              fontWeight: FontWeight.w600,
              textColor: glass.brandOrbitStart,
              backgroundColor: glass.brandSoft,
              borderColor:
                  glass.brandOrbitStart.withAlpha(glass.isDark ? 95 : 55),
              onPressed: () {
                controller.continueInBackground();
                if (onClose != null) {
                  onClose!();
                } else {
                  Navigator.of(context).maybePop();
                }
              },
            ),
          ],
        ),
      ],
    );
  }

  Widget _buildReadyOrInstallingView(
    BuildContext context,
    VibeGlassTheme glass,
    VibeUpdateState state, {
    required bool installing,
  }) {
    final l10n = context.vibeL10n;
    final currentVer = state.formattedCurrentVersion;
    final latestVer = state.formattedLatestVersion;
    final versionRange = currentVer.isNotEmpty && latestVer.isNotEmpty
        ? '$currentVer → $latestVer'
        : latestVer;
    final activeCount = state.effectiveActiveConnectionCount;

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _buildHeader(
          context,
          glass,
          badge: _buildIconBadge(
            glass,
            backgroundColor: glass.mintSoft,
            borderColor: glass.mint.withAlpha(80),
            icon: Icons.check_circle_rounded,
            iconColor: glass.mint,
          ),
          title: installing ? l10n.updateInstallingTitle : l10n.updateReadyTitle,
          subtitle: versionRange.isNotEmpty
              ? _buildVersionPill(
                  glass,
                  versionRange,
                  backgroundColor: glass.mintSoft,
                  textColor: glass.mint,
                )
              : null,
          showClose: !installing,
          state: state,
        ),
        const SizedBox(height: 16),
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 12),
          decoration: BoxDecoration(
            color: glass.isDark
                ? const Color.fromRGBO(255, 255, 255, 0.04)
                : const Color.fromRGBO(243, 246, 252, 0.86),
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: glass.divider, width: 1),
          ),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Padding(
                padding: const EdgeInsets.only(top: 1),
                child: Icon(
                  Icons.verified_user_rounded,
                  size: 16,
                  color: glass.mint,
                ),
              ),
              const SizedBox(width: 9),
              Expanded(
                child: Text(
                  l10n.updateReadyBody,
                  style: TextStyle(
                    fontSize: 12.5,
                    height: 1.45,
                    color: glass.textSecondary,
                  ),
                ),
              ),
            ],
          ),
        ),
        if (activeCount > 0) ...[
          const SizedBox(height: 12),
          Container(
            key: VibeUpdateDialog.activeConnectionsNoticeKey,
            padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 11),
            decoration: BoxDecoration(
              color: glass.amberSoft,
              borderRadius: BorderRadius.circular(13),
              border: Border.all(color: glass.amber.withAlpha(95), width: 1),
            ),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Padding(
                  padding: const EdgeInsets.only(top: 1),
                  child: Icon(
                    Icons.warning_amber_rounded,
                    size: 17,
                    color: glass.amber,
                  ),
                ),
                const SizedBox(width: 9),
                Expanded(
                  child: Text(
                    l10n.updateActiveConnectionsNotice(activeCount),
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w500,
                      height: 1.45,
                      color: glass.isDark ? glass.amber : const Color(0xFFB45309),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
        const SizedBox(height: 20),
        Row(
          mainAxisAlignment: MainAxisAlignment.end,
          children: [
            VibeGlassCapsule(
              key: VibeUpdateDialog.installLaterButtonKey,
              label: l10n.updateInstallLater,
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 9),
              fontSize: 12.5,
              textColor: installing ? glass.textMuted : glass.textSecondary,
              onPressed: installing ? null : () => _close(context, state),
            ),
            const SizedBox(width: 10),
            if (installing)
              Container(
                key: VibeUpdateDialog.installAndRestartButtonKey,
                padding:
                    const EdgeInsets.symmetric(horizontal: 16, vertical: 9),
                decoration: BoxDecoration(
                  gradient: glass.orbitGradient,
                  borderRadius: BorderRadius.circular(glass.controlRadius),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const SizedBox(
                      width: 14,
                      height: 14,
                      child: CircularProgressIndicator(
                        strokeWidth: 2,
                        valueColor: AlwaysStoppedAnimation<Color>(Colors.white),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Text(
                      l10n.updateInstallingRestartBtn,
                      style: const TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                        color: Colors.white,
                      ),
                    ),
                  ],
                ),
              )
            else
              VibeOrbitButton(
                key: VibeUpdateDialog.installAndRestartButtonKey,
                label: l10n.updateInstallAndRestartBtn,
                padding:
                    const EdgeInsets.symmetric(horizontal: 16, vertical: 9),
                onPressed: () => controller.installUpdate(
                  forceDisconnect: state.needsForceDisconnect,
                ),
              ),
          ],
        ),
      ],
    );
  }

  Widget _buildErrorView(
    BuildContext context,
    VibeGlassTheme glass,
    VibeUpdateState state,
  ) {
    final l10n = context.vibeL10n;
    final currentVer = state.formattedCurrentVersion;
    final runningLabel = currentVer.isNotEmpty ? currentVer : 'VibeRemote';

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _buildHeader(
          context,
          glass,
          badge: _buildIconBadge(
            glass,
            backgroundColor: glass.coralSoft,
            borderColor: glass.coral.withAlpha(90),
            icon: Icons.error_outline_rounded,
            iconColor: glass.coral,
          ),
          title: l10n.updateErrorTitle,
          state: state,
        ),
        const SizedBox(height: 16),
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 12),
          decoration: BoxDecoration(
            color: glass.coralSoft,
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: glass.coral.withAlpha(90), width: 1),
          ),
          child: Text(
            state.friendlyErrorMessageFor(l10n),
            style: TextStyle(
              fontSize: 12.5,
              fontWeight: FontWeight.w500,
              height: 1.5,
              color: glass.isDark ? glass.coral : const Color(0xFFBE123C),
            ),
          ),
        ),
        const SizedBox(height: 10),
        Text(
          l10n.updateErrorUnaffected(runningLabel),
          style: TextStyle(
            fontSize: 12,
            height: 1.45,
            color: glass.textSecondary,
          ),
        ),
        const SizedBox(height: 20),
        Row(
          children: [
            if (controller.canOpenPortal)
              Expanded(
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: VibeGlassCapsule(
                    key: VibeUpdateDialog.openPortalButtonKey,
                    label: l10n.updateOpenPortalBtn,
                    icon: Icons.open_in_new_rounded,
                    padding:
                        const EdgeInsets.symmetric(horizontal: 13, vertical: 8),
                    fontSize: 12.5,
                    onPressed: () => controller.openPortalDownloadPage(),
                  ),
                ),
              )
            else
              const Spacer(),
            const SizedBox(width: 8),
            VibeOrbitButton(
              key: VibeUpdateDialog.retryButtonKey,
              label: l10n.commonRetry,
              padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 9),
              onPressed: () => controller.retry(),
            ),
          ],
        ),
      ],
    );
  }
}

class _VibeGradientProgressBar extends StatelessWidget {
  const _VibeGradientProgressBar({
    super.key,
    required this.value,
  });

  final double? value;

  @override
  Widget build(BuildContext context) {
    final glass = VibeGlassTheme.of(context);
    final trackColor = glass.isDark
        ? const Color.fromRGBO(255, 255, 255, 0.08)
        : const Color.fromRGBO(15, 23, 42, 0.07);

    if (value == null) {
      return ClipRRect(
        borderRadius: BorderRadius.circular(999),
        child: LinearProgressIndicator(
          minHeight: 7,
          backgroundColor: trackColor,
          valueColor: AlwaysStoppedAnimation<Color>(glass.brandOrbitStart),
        ),
      );
    }

    final clamped = value!.clamp(0.0, 1.0);
    return ClipRRect(
      borderRadius: BorderRadius.circular(999),
      child: Container(
        height: 7,
        color: trackColor,
        alignment: Alignment.centerLeft,
        child: FractionallySizedBox(
          widthFactor: clamped,
          heightFactor: 1.0,
          child: DecoratedBox(
            decoration: BoxDecoration(
              gradient: glass.orbitGradient,
              borderRadius: BorderRadius.circular(999),
            ),
          ),
        ),
      ),
    );
  }
}

/// Single-row dismissible update banner shown above the device list on the
/// Starport Workbench (`AU02` Touchpoint 01). Uses crisp glass styling with
/// zero per-frame `BackdropFilter`.
class VibeUpdateBanner extends StatelessWidget {
  const VibeUpdateBanner({
    super.key,
    required this.state,
    this.onViewUpdate,
    this.onDismiss,
  });

  final VibeUpdateState state;
  final VoidCallback? onViewUpdate;
  final VoidCallback? onDismiss;

  static const Key bannerKey = ValueKey('vibe-update-banner');
  static const Key actionButtonKey = ValueKey('vibe-update-banner-action');
  static const Key dismissButtonKey = ValueKey('vibe-update-banner-dismiss');

  @override
  Widget build(BuildContext context) {
    final glass = VibeGlassTheme.of(context);
    final l10n = context.vibeL10n;
    final phase = state.effectivePhase;
    final latestVer = state.formattedLatestVersion;

    final String headline;
    final String actionLabel;
    final String? secondaryText;

    switch (phase) {
      case VibeUpdatePhase.downloading:
        headline = l10n.updateBannerDownloading;
        actionLabel = l10n.settingsUpdateViewProgress;
        secondaryText = '${state.progressPercent}%';
        break;
      case VibeUpdatePhase.verifying:
        headline = l10n.updateBannerVerifying;
        actionLabel = l10n.settingsUpdateViewProgress;
        secondaryText = null;
        break;
      case VibeUpdatePhase.readyToInstall:
        headline = l10n.updateBannerReady;
        actionLabel = l10n.updateBannerInstallAction;
        secondaryText = state.effectiveSizeLabel.isNotEmpty
            ? state.effectiveSizeLabel
            : null;
        break;
      default:
        headline = l10n.updateBannerAvailable;
        actionLabel = l10n.updateBannerViewAction;
        secondaryText = state.effectiveSizeLabel.isNotEmpty
            ? state.effectiveSizeLabel
            : null;
        break;
    }

    return Container(
      key: VibeUpdateBanner.bannerKey,
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 9),
      decoration: BoxDecoration(
        color: glass.isDark
            ? const Color.fromRGBO(32, 42, 68, 0.88)
            : const Color.fromRGBO(255, 255, 255, 0.88),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(
          color: glass.brandOrbitStart.withAlpha(glass.isDark ? 95 : 55),
          width: 1,
        ),
        boxShadow: [
          BoxShadow(
            color: glass.glassShadow,
            blurRadius: 12,
            offset: const Offset(0, 4),
          ),
        ],
      ),
      child: Row(
        children: [
          const VibeBotBadge(size: 24),
          const SizedBox(width: 10),
          Expanded(
            child: Row(
              children: [
                Flexible(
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
                if (latestVer.isNotEmpty) ...[
                  const SizedBox(width: 8),
                  Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                    decoration: BoxDecoration(
                      color: glass.brandSoft,
                      borderRadius: BorderRadius.circular(glass.pillRadius),
                    ),
                    child: Text(
                      latestVer,
                      style: glass.monoStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.w600,
                        color: glass.brandOrbitStart,
                      ),
                    ),
                  ),
                ],
                if (secondaryText != null) ...[
                  const SizedBox(width: 8),
                  Text(
                    '· $secondaryText',
                    style: glass.monoStyle(
                      fontSize: 11.5,
                      color: glass.textMuted,
                    ),
                  ),
                ],
              ],
            ),
          ),
          const SizedBox(width: 8),
          VibeGlassCapsule(
            key: VibeUpdateBanner.actionButtonKey,
            label: actionLabel,
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 5),
            fontSize: 12,
            fontWeight: FontWeight.w600,
            textColor: glass.brandOrbitStart,
            backgroundColor: glass.brandSoft,
            borderColor:
                glass.brandOrbitStart.withAlpha(glass.isDark ? 95 : 55),
            onPressed: onViewUpdate,
          ),
          if (onDismiss != null) ...[
            const SizedBox(width: 6),
            InkWell(
              key: VibeUpdateBanner.dismissButtonKey,
              borderRadius: BorderRadius.circular(999),
              onTap: onDismiss,
              child: Padding(
                padding: const EdgeInsets.all(4),
                child: Icon(
                  Icons.close_rounded,
                  size: 15,
                  color: glass.textMuted,
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }
}
