import 'package:flutter/material.dart';
import 'package:flutter_hbb/common/vibe_glass/vibe_glass_theme.dart';
import 'package:flutter_hbb/common/vibe_glass/vibe_glass_widgets.dart';
import 'package:flutter_hbb/common/vibe_l10n/vibe_l10n.dart';
import 'package:flutter_hbb/common/vibe_port_forward_controller.dart';

/// Opens the embedded Figma M05 Card 1 Port Forwarding Liquid Glass popover.
///
/// Wraps the dialog lifecycle in a `try / finally` scope so the caller's
/// macOS keyboard-grab pause reason (`kVibePauseReasonPortForward`) is
/// deterministically restored when the popover closes.
Future<void> showVibePortForwardPopover({
  required BuildContext context,
  required VibePortForwardTunnelController controller,
  required ValueChanged<bool> onPauseGrabChanged,
  VoidCallback? onOpenStandaloneWindow,
}) async {
  controller.loadSaved();
  onPauseGrabChanged(true);
  try {
    await showDialog<void>(
      context: context,
      barrierColor: const Color.fromRGBO(10, 14, 24, 0.36),
      builder: (ctx) => Dialog(
        backgroundColor: Colors.transparent,
        elevation: 0,
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxWidth: 468,
            maxHeight: (MediaQuery.sizeOf(ctx).height - 64).clamp(360.0, 680.0),
          ),
          child: ListenableBuilder(
            listenable: controller,
            builder: (context, _) => VibePortForwardCardView(
              entries: controller.entries,
              isTunnelRunning: controller.isTunnelRunning,
              isBusy: controller.isBusy,
              muxEnabled: controller.muxEnabled,
              lastErrorState: controller.lastErrorState,
              onTogglePreset: (port, enabled) {
                controller.togglePreset(port, enabled);
              },
              onActivateSaved: () {
                controller.activateSaved();
              },
              onAddCustomMapping: (input) => controller.addCustomMapping(input),
              onRemovePort: (port) {
                controller.removePort(port);
              },
              onOpenInBrowser: (port) {
                controller.openInBrowser(port);
              },
              onDismissError: controller.clearError,
              onOpenStandaloneWindow: onOpenStandaloneWindow == null
                  ? null
                  : () {
                      Navigator.of(ctx).pop();
                      onOpenStandaloneWindow();
                    },
              onClose: () => Navigator.of(ctx).pop(),
            ),
          ),
        ),
      ),
    );
  } finally {
    onPauseGrabChanged(false);
  }
}

/// Pure, testable Figma M05 Card 1 Liquid Glass Port Forwarding card.
///
/// Used both in the embedded remote-session popover and in the standalone
/// macOS `PortForwardPage` so the experience is 100% consistent.
class VibePortForwardCardView extends StatefulWidget {
  const VibePortForwardCardView({
    super.key,
    required this.entries,
    required this.isTunnelRunning,
    required this.onTogglePreset,
    required this.onAddCustomMapping,
    required this.onRemovePort,
    required this.onOpenInBrowser,
    this.isBusy = false,
    this.muxEnabled = false,
    this.lastError,
    this.lastErrorState,
    this.onActivateSaved,
    this.onDismissError,
    this.onOpenStandaloneWindow,
    this.onClose,
    this.statusRightTag,
  });

  final List<VibePortForwardEntry> entries;
  final bool isTunnelRunning;
  final bool isBusy;
  final bool muxEnabled;
  final String? lastError;
  final VibePortForwardError? lastErrorState;
  final void Function(int port, bool enabled) onTogglePreset;
  final Future<bool> Function(String rawInput) onAddCustomMapping;
  final ValueChanged<int> onRemovePort;
  final ValueChanged<int> onOpenInBrowser;
  final VoidCallback? onActivateSaved;
  final VoidCallback? onDismissError;
  final VoidCallback? onOpenStandaloneWindow;
  final VoidCallback? onClose;
  final String? statusRightTag;

  static const Key cardKey = Key('vibe_pf_card');
  static const Key activeBannerKey = Key('vibe_pf_active_banner');
  static const Key activateSavedButtonKey = Key('vibe_pf_activate_saved');
  static const Key errorBannerKey = Key('vibe_pf_error_banner');
  static const Key errorDismissButtonKey = Key('vibe_pf_error_dismiss');
  static const Key customInputKey = Key('vibe_pf_custom_input');
  static const Key customAddButtonKey = Key('vibe_pf_custom_add');
  static const Key customValidationErrorKey = Key('vibe_pf_custom_error');
  static const Key standaloneWindowButtonKey = Key('vibe_pf_standalone_window');
  static const Key closeButtonKey = Key('vibe_pf_close');

  static Key presetSwitchKey(int port) => Key('vibe_pf_preset_switch_$port');
  static Key presetOpenBrowserKey(int port) => Key('vibe_pf_preset_open_$port');
  static Key customOpenBrowserKey(int port) => Key('vibe_pf_custom_open_$port');
  static Key customRemoveButtonKey(int port) =>
      Key('vibe_pf_custom_remove_$port');

  @override
  State<VibePortForwardCardView> createState() =>
      _VibePortForwardCardViewState();
}

class _VibePortForwardCardViewState extends State<VibePortForwardCardView> {
  final TextEditingController _customController = TextEditingController();
  VibePortForwardError? _inlineValidationError;

  @override
  void dispose() {
    _customController.dispose();
    super.dispose();
  }

  Future<void> _submitCustomPort() async {
    final raw = _customController.text.trim();
    final parsed = parseVibeCustomPortInput(raw);
    if (!parsed.isOk) {
      setState(() => _inlineValidationError = parsed.errorState);
      return;
    }
    setState(() => _inlineValidationError = null);
    final ok = await widget.onAddCustomMapping(raw);
    if (ok && mounted) {
      _customController.clear();
    }
  }

  @override
  Widget build(BuildContext context) {
    final glass = VibeGlassTheme.of(context);
    final l10n = context.vibeL10n;
    final activeCount = widget.isTunnelRunning ? widget.entries.length : 0;
    final customEntries =
        widget.entries.where((e) => !e.isPreset).toList(growable: false);
    final resolvedError =
        widget.lastErrorState?.localize(l10n) ?? widget.lastError;
    final inlineValidationText = _inlineValidationError?.localize(l10n);
    final surfaceBg = glass.isDark
        ? const Color.fromRGBO(22, 30, 48, 0.96)
        : const Color.fromRGBO(249, 251, 255, 0.97);
    final borderColor = glass.isDark
        ? const Color.fromRGBO(255, 255, 255, 0.14)
        : const Color.fromRGBO(15, 23, 42, 0.09);

    return Container(
      key: VibePortForwardCardView.cardKey,
      decoration: BoxDecoration(
        color: surfaceBg,
        borderRadius: BorderRadius.circular(glass.panelRadius),
        border: Border.all(color: borderColor, width: 1),
        boxShadow: [
          BoxShadow(
            color: glass.isDark
                ? const Color.fromRGBO(2, 6, 23, 0.60)
                : const Color.fromRGBO(15, 23, 42, 0.16),
            blurRadius: 30,
            offset: const Offset(0, 12),
          ),
        ],
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(glass.panelRadius - 1),
        child: Padding(
          padding: const EdgeInsets.all(18),
          child: Material(
            type: MaterialType.transparency,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _buildHeader(glass, l10n),
                const SizedBox(height: 12),
                _buildStatusBanner(glass, l10n, activeCount),
                if (resolvedError != null &&
                    resolvedError.trim().isNotEmpty) ...[
                  const SizedBox(height: 10),
                  _buildErrorBanner(glass, resolvedError),
                ],
                const SizedBox(height: 12),
                Flexible(
                  child: SingleChildScrollView(
                    physics: const ClampingScrollPhysics(),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        for (var i = 0;
                            i < kVibePortForwardPresets.length;
                            i++) ...[
                          _buildPresetCard(
                            glass,
                            l10n,
                            kVibePortForwardPresets[i],
                          ),
                          if (i < kVibePortForwardPresets.length - 1)
                            const SizedBox(height: 9),
                        ],
                        if (customEntries.isNotEmpty) ...[
                          const SizedBox(height: 12),
                          Text(
                            l10n.pfCustomRulesHeader,
                            style: TextStyle(
                              fontSize: 11.5,
                              fontWeight: FontWeight.w600,
                              color: glass.textSecondary,
                            ),
                          ),
                          const SizedBox(height: 8),
                          for (var i = 0; i < customEntries.length; i++) ...[
                            _buildCustomEntryCard(
                              glass,
                              l10n,
                              customEntries[i],
                            ),
                            if (i < customEntries.length - 1)
                              const SizedBox(height: 8),
                          ],
                        ],
                      ],
                    ),
                  ),
                ),
                const SizedBox(height: 12),
                _buildCustomInputRow(glass, l10n),
                if (inlineValidationText != null) ...[
                  const SizedBox(height: 6),
                  Text(
                    inlineValidationText,
                    key: VibePortForwardCardView.customValidationErrorKey,
                    style: TextStyle(
                      fontSize: 11.5,
                      fontWeight: FontWeight.w500,
                      color: glass.coral,
                    ),
                  ),
                ],
                const SizedBox(height: 10),
                Text(
                  l10n.pfFooterNote,
                  style: TextStyle(
                    fontSize: 11,
                    color: glass.textMuted,
                    height: 1.35,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildHeader(VibeGlassTheme glass, VibeStrings l10n) {
    return Row(
      children: [
        Container(
          width: 36,
          height: 36,
          decoration: BoxDecoration(
            gradient: glass.orbitGradient,
            borderRadius: BorderRadius.circular(11),
            boxShadow: [
              BoxShadow(
                color: glass.brandOrbitStart.withAlpha(65),
                blurRadius: 10,
                offset: const Offset(0, 3),
              ),
            ],
          ),
          child: const Icon(
            Icons.swap_horiz_rounded,
            size: 19,
            color: Colors.white,
          ),
        ),
        const SizedBox(width: 11),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                l10n.pfPopoverTitle,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 15.5,
                  fontWeight: FontWeight.w700,
                  color: glass.textPrimary,
                ),
              ),
              const SizedBox(height: 2),
              Text(
                l10n.pfPopoverSubtitle,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 11.5,
                  color: glass.textSecondary,
                ),
              ),
            ],
          ),
        ),
        if (widget.onOpenStandaloneWindow != null) ...[
          Tooltip(
            message: l10n.pfOpenStandaloneTooltip,
            child: _IconBadgeButton(
              key: VibePortForwardCardView.standaloneWindowButtonKey,
              icon: Icons.open_in_new_rounded,
              onPressed: widget.onOpenStandaloneWindow!,
            ),
          ),
          const SizedBox(width: 6),
        ],
        if (widget.onClose != null)
          Tooltip(
            message: l10n.remoteClose,
            child: _IconBadgeButton(
              key: VibePortForwardCardView.closeButtonKey,
              icon: Icons.close_rounded,
              onPressed: widget.onClose!,
            ),
          ),
      ],
    );
  }

  Widget _buildStatusBanner(
    VibeGlassTheme glass,
    VibeStrings l10n,
    int activeCount,
  ) {
    final hasSavedPending =
        !widget.isTunnelRunning && widget.entries.isNotEmpty;
    final dotColor = activeCount > 0
        ? glass.mint
        : (hasSavedPending ? glass.amber : glass.textMuted);
    final bgColor = activeCount > 0
        ? glass.mintSoft
        : (hasSavedPending
            ? glass.amberSoft
            : (glass.isDark
                ? const Color.fromRGBO(255, 255, 255, 0.05)
                : const Color.fromRGBO(15, 23, 42, 0.04)));
    final statusText = activeCount > 0
        ? l10n.pfBannerActive(activeCount)
        : (hasSavedPending
            ? l10n.pfBannerSaved(widget.entries.length)
            : l10n.pfBannerEmpty);
    final rightTag = widget.statusRightTag ?? l10n.pfStatusIsolatedTag;

    return Container(
      key: VibePortForwardCardView.activeBannerKey,
      padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 8),
      decoration: BoxDecoration(
        color: bgColor,
        borderRadius: BorderRadius.circular(11),
        border: Border.all(
          color: activeCount > 0
              ? glass.mint.withAlpha(85)
              : (hasSavedPending
                  ? glass.amber.withAlpha(85)
                  : glass.divider),
          width: 1,
        ),
      ),
      child: Row(
        children: [
          Container(
            width: 7,
            height: 7,
            decoration: BoxDecoration(
              color: dotColor,
              shape: BoxShape.circle,
            ),
          ),
          const SizedBox(width: 7),
          Expanded(
            child: Text(
              statusText,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 11.5,
                fontWeight: FontWeight.w600,
                color: activeCount > 0
                    ? glass.mint
                    : (hasSavedPending ? glass.amber : glass.textSecondary),
              ),
            ),
          ),
          if (hasSavedPending && widget.onActivateSaved != null) ...[
            const SizedBox(width: 6),
            VibeGlassCapsule(
              key: VibePortForwardCardView.activateSavedButtonKey,
              label: l10n.pfActivateSaved,
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
              fontSize: 10.5,
              fontWeight: FontWeight.w600,
              textColor: glass.amber,
              backgroundColor: glass.glassElevated,
              borderColor: glass.amber.withAlpha(110),
              onPressed: widget.isBusy ? null : widget.onActivateSaved,
            ),
          ] else ...[
            const SizedBox(width: 6),
            Flexible(
              flex: 0,
              child: Text(
                rightTag,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: glass.monoStyle(
                  fontSize: 10,
                  color: glass.textMuted,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildErrorBanner(VibeGlassTheme glass, String error) {
    return Container(
      key: VibePortForwardCardView.errorBannerKey,
      padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 8),
      decoration: BoxDecoration(
        color: glass.coralSoft,
        borderRadius: BorderRadius.circular(11),
        border: Border.all(color: glass.coral.withAlpha(110), width: 1),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.only(top: 1),
            child: Icon(
              Icons.error_outline_rounded,
              size: 15,
              color: glass.coral,
            ),
          ),
          const SizedBox(width: 7),
          Expanded(
            child: Text(
              error,
              style: TextStyle(
                fontSize: 11.5,
                fontWeight: FontWeight.w500,
                color: glass.coral,
                height: 1.35,
              ),
            ),
          ),
          if (widget.onDismissError != null) ...[
            const SizedBox(width: 6),
            InkWell(
              key: VibePortForwardCardView.errorDismissButtonKey,
              onTap: widget.onDismissError,
              borderRadius: BorderRadius.circular(6),
              child: Padding(
                padding: const EdgeInsets.all(2),
                child: Icon(Icons.close_rounded, size: 14, color: glass.coral),
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildPresetCard(
    VibeGlassTheme glass,
    VibeStrings l10n,
    VibePortForwardPreset preset,
  ) {
    final saved = widget.entries.any((e) => e.matchesPreset(preset.port));
    final active = widget.isTunnelRunning && saved;

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: active
            ? Color.alphaBlend(
                glass.mint.withAlpha(glass.isDark ? 16 : 10),
                glass.glassSurface,
              )
            : (glass.isDark
                ? const Color.fromRGBO(255, 255, 255, 0.04)
                : const Color.fromRGBO(255, 255, 255, 0.62)),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(
          color: active ? glass.mint.withAlpha(110) : glass.divider,
          width: 1,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                decoration: BoxDecoration(
                  color: active ? glass.mintSoft : glass.brandSoft,
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Text(
                  ':${preset.port}',
                  style: glass.monoStyle(
                    fontSize: 12.5,
                    color: active ? glass.mint : glass.brandOrbitStart,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              const SizedBox(width: 9),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      preset.localizedTitle(l10n),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                        color: glass.textPrimary,
                      ),
                    ),
                    const SizedBox(height: 1),
                    Text(
                      l10n.pfPresetRoute(preset.port),
                      style: glass.monoStyle(
                        fontSize: 10.5,
                        color: glass.textMuted,
                      ),
                    ),
                  ],
                ),
              ),
              SizedBox(
                height: 26,
                child: Transform.scale(
                  scale: 0.78,
                  alignment: Alignment.centerRight,
                  child: Switch(
                    key: VibePortForwardCardView.presetSwitchKey(preset.port),
                    value: active,
                    activeThumbColor: Colors.white,
                    activeTrackColor: glass.mint,
                    inactiveThumbColor: glass.textMuted,
                    inactiveTrackColor: glass.divider,
                    onChanged: widget.isBusy
                        ? null
                        : (v) => widget.onTogglePreset(preset.port, v),
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Row(
            children: [
              if (active) ...[
                Container(
                  width: 6.5,
                  height: 6.5,
                  decoration: BoxDecoration(
                    color: glass.mint,
                    shape: BoxShape.circle,
                  ),
                ),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    l10n.pfTunnelActiveHint,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w500,
                      color: glass.mint,
                    ),
                  ),
                ),
                const SizedBox(width: 6),
                VibeOrbitButton(
                  key: VibePortForwardCardView.presetOpenBrowserKey(preset.port),
                  label: l10n.pfOpenLocalBrowser,
                  padding:
                      const EdgeInsets.symmetric(horizontal: 11, vertical: 5),
                  borderRadius: 9,
                  onPressed: () => widget.onOpenInBrowser(preset.port),
                ),
              ] else ...[
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                  decoration: BoxDecoration(
                    color: saved ? glass.amberSoft : glass.divider,
                    borderRadius: BorderRadius.circular(glass.pillRadius),
                  ),
                  child: Text(
                    saved ? l10n.pfSavedPending : l10n.pfDisabled,
                    style: TextStyle(
                      fontSize: 10.5,
                      fontWeight: FontWeight.w600,
                      color: saved ? glass.amber : glass.textMuted,
                    ),
                  ),
                ),
                const Spacer(),
                Text(
                  preset.localizedTag(l10n),
                  style: glass.monoStyle(fontSize: 10.5, color: glass.textMuted),
                ),
              ],
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildCustomEntryCard(
    VibeGlassTheme glass,
    VibeStrings l10n,
    VibePortForwardEntry entry,
  ) {
    final active = widget.isTunnelRunning;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
      decoration: BoxDecoration(
        color: glass.isDark
            ? const Color.fromRGBO(255, 255, 255, 0.04)
            : const Color.fromRGBO(255, 255, 255, 0.62),
        borderRadius: BorderRadius.circular(13),
        border: Border.all(
          color: active ? glass.brandOrbitStart.withAlpha(90) : glass.divider,
          width: 1,
        ),
      ),
      child: Row(
        children: [
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
            decoration: BoxDecoration(
              color: active ? glass.mintSoft : glass.brandSoft,
              borderRadius: BorderRadius.circular(8),
            ),
            child: Text(
              ':${entry.localPort}',
              style: glass.monoStyle(
                fontSize: 12,
                color: active ? glass.mint : glass.brandOrbitStart,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
          const SizedBox(width: 9),
          Expanded(
            child: Text(
              '${entry.normalizedRemoteHost}:${entry.remotePort} → 127.0.0.1:${entry.localPort}',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: glass.monoStyle(
                fontSize: 11,
                color: glass.textSecondary,
              ),
            ),
          ),
          if (active) ...[
            const SizedBox(width: 8),
            VibeGlassCapsule(
              key: VibePortForwardCardView.customOpenBrowserKey(entry.localPort),
              label: l10n.pfOpenBrowserShort,
              padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
              fontSize: 11,
              fontWeight: FontWeight.w600,
              textColor: glass.brandOrbitStart,
              backgroundColor: glass.brandSoft,
              borderColor: glass.brandOrbitStart.withAlpha(85),
              onPressed: () => widget.onOpenInBrowser(entry.localPort),
            ),
          ],
          const SizedBox(width: 6),
          Tooltip(
            message: l10n.pfRemovePortTooltip,
            child: _IconBadgeButton(
              key: VibePortForwardCardView.customRemoveButtonKey(
                entry.localPort,
              ),
              icon: Icons.close_rounded,
              onPressed: widget.isBusy
                  ? null
                  : () => widget.onRemovePort(entry.localPort),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildCustomInputRow(VibeGlassTheme glass, VibeStrings l10n) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 5),
      decoration: BoxDecoration(
        color: glass.isDark
            ? const Color.fromRGBO(255, 255, 255, 0.05)
            : const Color.fromRGBO(255, 255, 255, 0.78),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: glass.glassBorderOuter, width: 1),
      ),
      child: Row(
        children: [
          Expanded(
            child: TextField(
              key: VibePortForwardCardView.customInputKey,
              controller: _customController,
              style: glass.monoStyle(
                fontSize: 12.5,
                color: glass.textPrimary,
                fontWeight: FontWeight.w500,
              ),
              decoration: InputDecoration(
                isDense: true,
                filled: false,
                border: InputBorder.none,
                hintText: l10n.pfCustomInputHint,
                hintStyle: TextStyle(fontSize: 12, color: glass.textMuted),
              ),
              onChanged: (_) {
                if (_inlineValidationError != null) {
                  setState(() => _inlineValidationError = null);
                }
              },
              onSubmitted: (_) => _submitCustomPort(),
            ),
          ),
          const SizedBox(width: 8),
          VibeGlassCapsule(
            key: VibePortForwardCardView.customAddButtonKey,
            label: l10n.pfCustomAddButton,
            padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 6),
            fontSize: 12,
            fontWeight: FontWeight.w600,
            textColor: glass.brandOrbitStart,
            backgroundColor: glass.brandSoft,
            borderColor: glass.brandOrbitStart.withAlpha(90),
            onPressed: widget.isBusy ? null : _submitCustomPort,
          ),
        ],
      ),
    );
  }
}

class _IconBadgeButton extends StatelessWidget {
  const _IconBadgeButton({
    super.key,
    required this.icon,
    required this.onPressed,
  });

  final IconData icon;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) {
    final glass = VibeGlassTheme.of(context);
    return MouseRegion(
      cursor:
          onPressed != null ? SystemMouseCursors.click : SystemMouseCursors.basic,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onPressed,
        child: Container(
          width: 26,
          height: 26,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: glass.isDark
                ? const Color.fromRGBO(255, 255, 255, 0.08)
                : const Color.fromRGBO(15, 23, 42, 0.05),
          ),
          child: Icon(
            icon,
            size: 14.5,
            color: onPressed != null ? glass.textSecondary : glass.textMuted,
          ),
        ),
      ),
    );
  }
}
