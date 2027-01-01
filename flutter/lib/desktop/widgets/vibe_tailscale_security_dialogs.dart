import 'package:flutter/material.dart';
import 'package:flutter_hbb/common/vibe_glass/vibe_glass_dialogs.dart';
import 'package:flutter_hbb/common/vibe_glass/vibe_glass_theme.dart';
import 'package:flutter_hbb/common/vibe_l10n/vibe_l10n.dart';
import 'package:flutter_hbb/common/vibe_p2p_diagnostics.dart';
import 'package:flutter_hbb/common/vibe_tailscale_controller.dart';

/// Displays the TOFU (Trust On First Use) security confirmation dialog when
/// initiating a first-time zero-server Tailscale direct connection to a Mac
/// without a locally pinned Ed25519 key (`ui-ux-spec.md §3.5` / Figma `T02`).
///
/// Always invokes [onDecision] exactly once — dismissing via barrier tap or
/// `Esc` resolves `accept = false` so Rust Core never stalls for 60 seconds.
Future<bool> showVibeTailscaleTofuDialog(
  BuildContext context, {
  required VibeTailscaleTofuRequest request,
  required Future<void> Function(bool accept) onDecision,
}) async {
  var decided = false;
  Future<void> emitDecision(bool accept) async {
    if (decided) return;
    decided = true;
    await onDecision(accept);
  }

  final result = await showDialog<bool>(
    context: context,
    barrierDismissible: true,
    builder: (dialogContext) => VibeTailscaleTofuDialog(
      request: request,
      onCancel: () => Navigator.of(dialogContext).pop(false),
      onTrust: () => Navigator.of(dialogContext).pop(true),
    ),
  );
  final accepted = result == true;
  await emitDecision(accepted);
  return accepted;
}

/// Interactive VibeGlass TOFU confirmation modal built on [VibeGlassDialogShell]
/// with zero `BackdropFilter` and zero bare `AlertDialog`.
class VibeTailscaleTofuDialog extends StatelessWidget {
  const VibeTailscaleTofuDialog({
    super.key,
    required this.request,
    required this.onCancel,
    required this.onTrust,
  });

  final VibeTailscaleTofuRequest request;
  final VoidCallback onCancel;
  final VoidCallback onTrust;

  static const Key dialogKey = Key('vibe-tailscale-tofu-dialog');
  static const Key fingerprintKey = Key('vibe-tailscale-tofu-fingerprint');
  static const Key cancelButtonKey = Key('vibe-tailscale-tofu-cancel');
  static const Key trustButtonKey = Key('vibe-tailscale-tofu-trust');

  @override
  Widget build(BuildContext context) {
    final glass = VibeGlassTheme.of(context);
    final l10n = context.vibeL10n;
    final pathLabel = localizeVibeTailscalePeerPath(
      request.hostObservedTsPath,
      null,
      l10n,
    );
    final insetBg = glass.surfaceInset;

    return VibeGlassDialogShell(
      key: dialogKey,
      onCancel: onCancel,
      contentBoxConstraints: const BoxConstraints(maxWidth: 440),
      title: Row(
        children: [
          Container(
            width: 30,
            height: 30,
            decoration: BoxDecoration(
              color: glass.surfaceInset,
              borderRadius: BorderRadius.circular(9),
              border: Border.all(color: glass.borderHairline, width: 1),
            ),
            alignment: Alignment.center,
            child: Icon(
              Icons.verified_user_outlined,
              size: 17,
              color: glass.textPrimary,
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              l10n.tailscaleTofuTitle,
              style: TextStyle(
                fontSize: 15,
                fontWeight: FontWeight.w700,
                color: glass.textPrimary,
              ),
            ),
          ),
        ],
      ),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: insetBg,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: glass.divider),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _InfoMetaRow(
                  label: l10n.tailscaleTofuDeviceLabel,
                  value: request.displayDeviceName,
                  mono: false,
                ),
                const SizedBox(height: 7),
                _InfoMetaRow(
                  label: l10n.tailscaleTofuAddressLabel,
                  value: request.tsIpMasked.isNotEmpty
                      ? request.tsIpMasked
                      : '-',
                  mono: true,
                ),
                const SizedBox(height: 7),
                _InfoMetaRow(
                  label: l10n.tailscaleTofuPathLabel,
                  value: pathLabel,
                  mono: false,
                ),
                const SizedBox(height: 10),
                Divider(height: 1, color: glass.divider),
                const SizedBox(height: 9),
                Text(
                  l10n.tailscaleTofuFingerprintLabel,
                  style: TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w600,
                    color: glass.textSecondary,
                  ),
                ),
                const SizedBox(height: 6),
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                  decoration: BoxDecoration(
                    color: glass.isDark
                        ? const Color.fromRGBO(255, 255, 255, 0.05)
                        : Colors.white,
                    borderRadius: BorderRadius.circular(9),
                    border: Border.all(
                      color: glass.isDark
                          ? const Color.fromRGBO(255, 255, 255, 0.14)
                          : const Color.fromRGBO(15, 23, 42, 0.10),
                    ),
                  ),
                  child: SelectableText(
                    request.pkFingerprint,
                    key: fingerprintKey,
                    style: glass.monoStyle(
                      fontSize: 13.5,
                      color: glass.textPrimary,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 12),
          Text(
            l10n.tailscaleTofuRiskNotice,
            style: TextStyle(
              fontSize: 12,
              height: 1.48,
              color: glass.textSecondary,
            ),
          ),
        ],
      ),
      actions: [
        VibeGlassDialogButton(
          key: cancelButtonKey,
          label: l10n.tailscaleTofuCancelButton,
          variant: VibeGlassButtonVariant.secondary,
          onPressed: onCancel,
        ),
        VibeGlassDialogButton(
          key: trustButtonKey,
          label: l10n.tailscaleTofuTrustButton,
          variant: VibeGlassButtonVariant.primary,
          icon: const Icon(Icons.verified_user_rounded),
          onPressed: onTrust,
        ),
      ],
    );
  }
}

/// Displays the high-contrast coral security alert when a pinned Tailscale
/// device's Ed25519 fingerprint changes unexpectedly (`ui-ux-spec.md §3.5`).
///
/// Strictly forbids any silent overwrite / "trust anyway" action.
Future<void> showVibeTailscalePkChangedDialog(
  BuildContext context, {
  required VibeTailscalePkChangedAlert alert,
  VoidCallback? onManageTrustedCache,
  VoidCallback? onDismissed,
}) async {
  await showDialog<void>(
    context: context,
    barrierDismissible: true,
    builder: (dialogContext) => VibeTailscalePkChangedDialog(
      alert: alert,
      onCancel: () => Navigator.of(dialogContext).pop(),
      onManageTrustedCache: onManageTrustedCache != null
          ? () {
              Navigator.of(dialogContext).pop();
              onManageTrustedCache();
            }
          : null,
    ),
  );
  onDismissed?.call();
}

/// Coral-red high-contrast public-key-changed security modal built on
/// [VibeGlassDialogShell] with zero `BackdropFilter` and zero bare `AlertDialog`.
class VibeTailscalePkChangedDialog extends StatelessWidget {
  const VibeTailscalePkChangedDialog({
    super.key,
    required this.alert,
    required this.onCancel,
    this.onManageTrustedCache,
  });

  final VibeTailscalePkChangedAlert alert;
  final VoidCallback onCancel;
  final VoidCallback? onManageTrustedCache;

  static const Key dialogKey = Key('vibe-tailscale-pk-changed-dialog');
  static const Key expectedFpKey = Key('vibe-tailscale-pk-expected');
  static const Key observedFpKey = Key('vibe-tailscale-pk-observed');
  static const Key cancelButtonKey = Key('vibe-tailscale-pk-cancel');
  static const Key manageCacheButtonKey = Key('vibe-tailscale-pk-manage');

  @override
  Widget build(BuildContext context) {
    final glass = VibeGlassTheme.of(context);
    final l10n = context.vibeL10n;
    final insetBg = glass.surfaceInset;

    return VibeGlassDialogShell(
      key: dialogKey,
      onCancel: onCancel,
      contentBoxConstraints: const BoxConstraints(maxWidth: 460),
      title: Container(
        padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 9),
        decoration: BoxDecoration(
          color: glass.coralSoft,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(
            color: glass.coral.withAlpha(glass.isDark ? 145 : 115),
            width: 1,
          ),
        ),
        child: Row(
          children: [
            Icon(
              Icons.gpp_bad_rounded,
              size: 20,
              color: glass.coral,
            ),
            const SizedBox(width: 9),
            Expanded(
              child: Text(
                l10n.tailscalePkChangedTitle,
                style: TextStyle(
                  fontSize: 14.5,
                  fontWeight: FontWeight.w700,
                  color: glass.coral,
                ),
              ),
            ),
          ],
        ),
      ),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            l10n.tailscalePkChangedWarning,
            style: TextStyle(
              fontSize: 12,
              height: 1.5,
              color: glass.textPrimary,
            ),
          ),
          const SizedBox(height: 12),
          Container(
            padding: const EdgeInsets.all(11),
            decoration: BoxDecoration(
              color: insetBg,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: glass.divider),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _InfoMetaRow(
                  label: l10n.tailscalePkChangedPeerLabel,
                  value: alert.peerId.isNotEmpty ? alert.peerId : '-',
                  mono: true,
                ),
                const SizedBox(height: 10),
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(
                      child: _FingerprintCompareBox(
                        fpKey: expectedFpKey,
                        label: l10n.tailscalePkChangedExpectedLabel,
                        fingerprint: alert.expectedFp,
                        highlightedDanger: false,
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: _FingerprintCompareBox(
                        fpKey: observedFpKey,
                        label: l10n.tailscalePkChangedObservedLabel,
                        fingerprint: alert.observedFp,
                        highlightedDanger: true,
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ],
      ),
      actions: [
        if (onManageTrustedCache != null)
          VibeGlassDialogButton(
            key: manageCacheButtonKey,
            label: l10n.tailscalePkChangedManageButton,
            variant: VibeGlassButtonVariant.secondary,
            onPressed: onManageTrustedCache,
          ),
        VibeGlassDialogButton(
          key: cancelButtonKey,
          label: l10n.tailscalePkChangedCancelButton,
          variant: VibeGlassButtonVariant.danger,
          icon: const Icon(Icons.block_rounded),
          onPressed: onCancel,
        ),
      ],
    );
  }
}

class _InfoMetaRow extends StatelessWidget {
  const _InfoMetaRow({
    required this.label,
    required this.value,
    required this.mono,
  });

  final String label;
  final String value;
  final bool mono;

  @override
  Widget build(BuildContext context) {
    final glass = VibeGlassTheme.of(context);
    return Row(
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        Text(
          label,
          style: TextStyle(
            fontSize: 11.5,
            color: glass.textSecondary,
          ),
        ),
        const SizedBox(width: 10),
        Expanded(
          child: Text(
            value,
            textAlign: TextAlign.right,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: mono
                ? glass.monoStyle(
                    fontSize: 12,
                    color: glass.textPrimary,
                    fontWeight: FontWeight.w600,
                  )
                : TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                    color: glass.textPrimary,
                  ),
          ),
        ),
      ],
    );
  }
}

class _FingerprintCompareBox extends StatelessWidget {
  const _FingerprintCompareBox({
    required this.fpKey,
    required this.label,
    required this.fingerprint,
    required this.highlightedDanger,
  });

  final Key fpKey;
  final String label;
  final String fingerprint;
  final bool highlightedDanger;

  @override
  Widget build(BuildContext context) {
    final glass = VibeGlassTheme.of(context);
    return Container(
      padding: const EdgeInsets.all(9),
      decoration: BoxDecoration(
        color: highlightedDanger ? glass.coralSoft : glass.glassElevated,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(
          color: highlightedDanger
              ? glass.coral.withAlpha(glass.isDark ? 140 : 110)
              : glass.divider,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            label,
            style: TextStyle(
              fontSize: 10.5,
              fontWeight: FontWeight.w600,
              color: highlightedDanger ? glass.coral : glass.textSecondary,
            ),
          ),
          const SizedBox(height: 5),
          SelectableText(
            fingerprint.isNotEmpty ? fingerprint : '-',
            key: fpKey,
            style: glass.monoStyle(
              fontSize: 11.5,
              color: highlightedDanger ? glass.coral : glass.textPrimary,
              fontWeight: FontWeight.w700,
            ),
          ),
        ],
      ),
    );
  }
}
