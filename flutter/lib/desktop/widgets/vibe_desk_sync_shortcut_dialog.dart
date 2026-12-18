import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_hbb/common/vibe_glass/vibe_glass_dialogs.dart';
import 'package:flutter_hbb/common/vibe_glass/vibe_glass_theme.dart';
import 'package:flutter_hbb/common/vibe_l10n/vibe_l10n.dart';
import 'package:flutter_hbb/desktop/pages/vibe_desk_sync_controller.dart';

/// Presents the 3-second Apple Shortcuts DND setup guide (`ui-ux-spec.md §3.3`).
///
/// Uses pure translucent `VibeGlassDialogShell` with zero `BackdropFilter` and
/// automatically re-checks shortcut readiness whenever the app returns to the
/// foreground after importing in Apple's Shortcuts app.
Future<void> showVibeDeskSyncShortcutDialog(
  BuildContext context, {
  required VibeDeskSyncController controller,
}) {
  final isDark = VibeGlassTheme.of(context).isDark;
  return showDialog<void>(
    context: context,
    barrierColor: isDark
        ? const Color.fromRGBO(2, 6, 23, 0.62)
        : const Color.fromRGBO(15, 23, 42, 0.34),
    builder: (ctx) => VibeDeskSyncShortcutDialog(controller: controller),
  );
}

class VibeDeskSyncShortcutDialog extends StatefulWidget {
  const VibeDeskSyncShortcutDialog({
    super.key,
    required this.controller,
  });

  final VibeDeskSyncController controller;

  static const Key dialogKey = Key('vibe-desk-sync-shortcut-dialog');
  static const Key addOnButtonKey = Key('vibe-desk-sync-shortcut-add-on');
  static const Key addOffButtonKey = Key('vibe-desk-sync-shortcut-add-off');
  static const Key readyOnBadgeKey = Key('vibe-desk-sync-shortcut-ready-on');
  static const Key readyOffBadgeKey = Key('vibe-desk-sync-shortcut-ready-off');
  static const Key allReadyBannerKey =
      Key('vibe-desk-sync-shortcut-all-ready-banner');
  static const Key recheckButtonKey = Key('vibe-desk-sync-shortcut-recheck');
  static const Key doneButtonKey = Key('vibe-desk-sync-shortcut-done');

  @override
  State<VibeDeskSyncShortcutDialog> createState() =>
      _VibeDeskSyncShortcutDialogState();
}

class _VibeDeskSyncShortcutDialogState extends State<VibeDeskSyncShortcutDialog>
    with WidgetsBindingObserver {
  bool _rechecking = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    super.didChangeAppLifecycleState(state);
    if (state == AppLifecycleState.resumed && mounted) {
      unawaited(_handleRecheck());
    }
  }

  Future<void> _handleRecheck() async {
    if (_rechecking) return;
    setState(() => _rechecking = true);
    try {
      await widget.controller.checkShortcuts();
    } finally {
      if (mounted) {
        setState(() => _rechecking = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final glass = VibeGlassTheme.of(context);
    final l10n = context.vibeL10n;

    return AnimatedBuilder(
      animation: widget.controller,
      builder: (context, _) {
        final state = widget.controller.state;
        final onReady = state.localShortcutsOnReady;
        final offReady = state.localShortcutsOffReady;
        final allReady = onReady && offReady;

        return VibeGlassDialogShell(
          key: VibeDeskSyncShortcutDialog.dialogKey,
          contentBoxConstraints: const BoxConstraints(maxWidth: 510),
          onCancel: () => Navigator.of(context).pop(),
          onSubmit: () => Navigator.of(context).pop(),
          title: Row(
            children: [
              Container(
                width: 30,
                height: 30,
                decoration: BoxDecoration(
                  color: glass.brandSoft,
                  borderRadius: BorderRadius.circular(9),
                ),
                alignment: Alignment.center,
                child: Icon(
                  Icons.auto_awesome_rounded,
                  size: 16,
                  color: glass.brandOrbitStart,
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  l10n.deskSyncShortcutDialogTitle,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 15.5,
                    fontWeight: FontWeight.w700,
                    letterSpacing: -0.2,
                    color: glass.textPrimary,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              IconButton(
                onPressed: () => Navigator.of(context).pop(),
                icon: Icon(
                  Icons.close_rounded,
                  size: 18,
                  color: glass.textSecondary,
                ),
                splashRadius: 16,
                padding: EdgeInsets.zero,
                constraints: const BoxConstraints.tightFor(width: 28, height: 28),
              ),
            ],
          ),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                l10n.deskSyncShortcutDialogIntro,
                style: TextStyle(
                  fontSize: 12.5,
                  height: 1.48,
                  color: glass.textSecondary,
                ),
              ),
              const SizedBox(height: 14),
              _ShortcutStepCard(
                title: l10n.deskSyncShortcutOnTitle,
                subtitle: l10n.deskSyncShortcutOnSubtitle,
                ready: onReady,
                readyBadgeKey: VibeDeskSyncShortcutDialog.readyOnBadgeKey,
                addButtonKey: VibeDeskSyncShortcutDialog.addOnButtonKey,
                readyLabel: l10n.deskSyncShortcutReadyBadge,
                addLabel: l10n.deskSyncShortcutAddAction,
                onAdd: () => unawaited(widget.controller.installShortcut('on')),
              ),
              const SizedBox(height: 10),
              _ShortcutStepCard(
                title: l10n.deskSyncShortcutOffTitle,
                subtitle: l10n.deskSyncShortcutOffSubtitle,
                ready: offReady,
                readyBadgeKey: VibeDeskSyncShortcutDialog.readyOffBadgeKey,
                addButtonKey: VibeDeskSyncShortcutDialog.addOffButtonKey,
                readyLabel: l10n.deskSyncShortcutReadyBadge,
                addLabel: l10n.deskSyncShortcutAddAction,
                onAdd: () => unawaited(widget.controller.installShortcut('off')),
              ),
              if (allReady) ...[
                const SizedBox(height: 12),
                Container(
                  key: VibeDeskSyncShortcutDialog.allReadyBannerKey,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 9,
                  ),
                  decoration: BoxDecoration(
                    color: glass.mintSoft,
                    borderRadius: BorderRadius.circular(11),
                    border: Border.all(
                      color: glass.mint.withAlpha(glass.isDark ? 110 : 75),
                      width: 1,
                    ),
                  ),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Padding(
                        padding: const EdgeInsets.only(top: 1),
                        child: Icon(
                          Icons.check_circle_rounded,
                          size: 16,
                          color: glass.mint,
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          l10n.deskSyncShortcutAllReadyBanner,
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w600,
                            height: 1.4,
                            color: glass.mint,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
              const SizedBox(height: 12),
              Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 9,
                ),
                decoration: BoxDecoration(
                  color: glass.glassSurface,
                  borderRadius: BorderRadius.circular(11),
                  border: Border.all(color: glass.divider, width: 1),
                ),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Padding(
                      padding: const EdgeInsets.only(top: 1),
                      child: Icon(
                        Icons.info_outline_rounded,
                        size: 15,
                        color: glass.textMuted,
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        l10n.deskSyncShortcutTipNote,
                        style: TextStyle(
                          fontSize: 11.5,
                          height: 1.42,
                          color: glass.textSecondary,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          actions: [
            VibeGlassDialogButton(
              key: VibeDeskSyncShortcutDialog.recheckButtonKey,
              label: l10n.deskSyncShortcutRecheckAction,
              variant: VibeGlassButtonVariant.secondary,
              icon: _rechecking
                  ? SizedBox(
                      width: 12,
                      height: 12,
                      child: CircularProgressIndicator(
                        strokeWidth: 1.8,
                        color: glass.textSecondary,
                      ),
                    )
                  : Icon(
                      Icons.refresh_rounded,
                      size: 15,
                      color: glass.textSecondary,
                    ),
              onPressed: _rechecking ? null : () => unawaited(_handleRecheck()),
            ),
            VibeGlassDialogButton(
              key: VibeDeskSyncShortcutDialog.doneButtonKey,
              label: l10n.deskSyncShortcutDoneAction,
              variant: VibeGlassButtonVariant.primary,
              onPressed: () => Navigator.of(context).pop(),
            ),
          ],
        );
      },
    );
  }
}

class _ShortcutStepCard extends StatelessWidget {
  const _ShortcutStepCard({
    required this.title,
    required this.subtitle,
    required this.ready,
    required this.readyBadgeKey,
    required this.addButtonKey,
    required this.readyLabel,
    required this.addLabel,
    required this.onAdd,
  });

  final String title;
  final String subtitle;
  final bool ready;
  final Key readyBadgeKey;
  final Key addButtonKey;
  final String readyLabel;
  final String addLabel;
  final VoidCallback onAdd;

  @override
  Widget build(BuildContext context) {
    final glass = VibeGlassTheme.of(context);
    final borderColor = ready
        ? glass.mint.withAlpha(glass.isDark ? 115 : 80)
        : (glass.isDark ? glass.glassBorderInner : glass.glassBorderOuter);

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 11),
      decoration: BoxDecoration(
        color: ready ? glass.mintSoft.withAlpha(glass.isDark ? 110 : 125) : glass.glassElevated,
        borderRadius: BorderRadius.circular(13),
        border: Border.all(color: borderColor, width: 1),
      ),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    color: glass.textPrimary,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  subtitle,
                  style: TextStyle(
                    fontSize: 11.5,
                    color: glass.textSecondary,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 10),
          if (ready)
            Container(
              key: readyBadgeKey,
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
              decoration: BoxDecoration(
                color: glass.mintSoft,
                borderRadius: BorderRadius.circular(glass.pillRadius),
                border: Border.all(
                  color: glass.mint.withAlpha(glass.isDark ? 120 : 80),
                  width: 1,
                ),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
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
                  Text(
                    readyLabel,
                    style: TextStyle(
                      fontSize: 11.5,
                      fontWeight: FontWeight.w700,
                      color: glass.mint,
                    ),
                  ),
                ],
              ),
            )
          else
            VibeGlassDialogButton(
              key: addButtonKey,
              label: addLabel,
              variant: VibeGlassButtonVariant.primary,
              minHeight: 30,
              horizontalPadding: 11,
              icon: const Icon(
                Icons.add_rounded,
                size: 14,
                color: Colors.white,
              ),
              onPressed: onAdd,
            ),
        ],
      ),
    );
  }
}
