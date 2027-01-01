import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_hbb/common/vibe_glass/vibe_glass_theme.dart';
import 'package:flutter_hbb/common/vibe_l10n/vibe_l10n.dart';
import 'package:flutter_hbb/common/vibe_port_forward_controller.dart';

/// Responsive breakpoint matching `kVibeIosTabletBreakpoint` (iPhone sheet vs
/// iPad centered glass dialog).
const double _kIosPortForwardTabletBreakpoint = 700.0;

/// Opens the iOS / iPadOS Liquid Glass port-forwarding sheet (`P05` Panel 1)
/// backed by an isolated [VibePortForwardTunnelController].
///
/// iPhone uses a modal bottom sheet with grabber handle; iPad uses a centered
/// floating Liquid Glass dialog (`maxWidth: 480`). Zero per-frame
/// `BackdropFilter` is mounted so remote video sessions stay at 60/120fps.
Future<void> showVibeIosPortForwardSheet({
  required BuildContext context,
  required VibePortForwardTunnelController controller,
  required String deviceTitle,
  bool disposeControllerOnClose = false,
}) async {
  controller.loadSaved();
  final width = MediaQuery.sizeOf(context).width;
  final isTablet = width >= _kIosPortForwardTabletBreakpoint;
  final isDark = Theme.of(context).brightness == Brightness.dark;

  try {
    if (isTablet) {
      await showGeneralDialog<void>(
        context: context,
        barrierDismissible: true,
        barrierLabel: context.vibeL10n.iosPfSheetTitle,
        barrierColor: Colors.black.withAlpha(isDark ? 150 : 80),
        transitionDuration: const Duration(milliseconds: 180),
        pageBuilder: (ctx, _, __) {
          return Center(
            child: Padding(
              padding: EdgeInsets.only(
                left: 24,
                right: 24,
                top: 24,
                bottom: 24 + MediaQuery.viewInsetsOf(ctx).bottom,
              ),
              child: ConstrainedBox(
                constraints: BoxConstraints(
                  maxWidth: 480,
                  maxHeight:
                      (MediaQuery.sizeOf(ctx).height - 80).clamp(360.0, 720.0),
                ),
                child: Material(
                  type: MaterialType.transparency,
                  child: VibeIosPortForwardSheet(
                    controller: controller,
                    deviceTitle: deviceTitle,
                    isDialogPresentation: true,
                    onClose: () => Navigator.of(ctx).pop(),
                  ),
                ),
              ),
            ),
          );
        },
      );
    } else {
      await showModalBottomSheet<void>(
        context: context,
        isScrollControlled: true,
        useSafeArea: true,
        backgroundColor: Colors.transparent,
        barrierColor: Colors.black.withAlpha(isDark ? 155 : 85),
        builder: (ctx) {
          final bottomInset = MediaQuery.viewInsetsOf(ctx).bottom;
          final maxHeight = (MediaQuery.sizeOf(ctx).height * 0.88).clamp(
            360.0,
            760.0,
          );
          return Padding(
            padding: EdgeInsets.only(bottom: bottomInset),
            child: ConstrainedBox(
              constraints: BoxConstraints(maxHeight: maxHeight),
              child: VibeIosPortForwardSheet(
                controller: controller,
                deviceTitle: deviceTitle,
                isDialogPresentation: false,
                onClose: () => Navigator.of(ctx).pop(),
              ),
            ),
          );
        },
      );
    }
  } finally {
    if (disposeControllerOnClose && !controller.isDisposed) {
      controller.dispose();
    }
  }
}

/// Mobile Liquid Glass Port Forwarding + In-App Safari H5 Preview sheet
/// (`P05` Panel 1 Light & Dark).
///
/// Reuses [VibePortForwardTunnelController] (strictly isolated `SessionID`,
/// loopback `127.0.0.1` binding) with `>= 44pt` touch targets, 100% [VibeL10n]
/// bilingual copy, and zero per-frame `BackdropFilter`.
class VibeIosPortForwardSheet extends StatefulWidget {
  const VibeIosPortForwardSheet({
    super.key,
    required this.controller,
    required this.deviceTitle,
    this.isDialogPresentation = false,
    this.onClose,
  });

  final VibePortForwardTunnelController controller;
  final String deviceTitle;
  final bool isDialogPresentation;
  final VoidCallback? onClose;

  static const Key sheetKey = Key('vibe_ios_pf_sheet');
  static const Key closeButtonKey = Key('vibe_ios_pf_close');
  static const Key statusBannerKey = Key('vibe_ios_pf_status_banner');
  static const Key activateSavedButtonKey = Key('vibe_ios_pf_activate_saved');
  static const Key errorBannerKey = Key('vibe_ios_pf_error_banner');
  static const Key customInputKey = Key('vibe_ios_pf_custom_input');
  static const Key customAddButtonKey = Key('vibe_ios_pf_custom_add');
  static const Key customValidationErrorKey = Key('vibe_ios_pf_custom_error');

  static Key presetSwitchKey(int port) => Key('vibe_ios_pf_preset_switch_$port');
  static Key presetPreviewButtonKey(int port) =>
      Key('vibe_ios_pf_preset_preview_$port');
  static Key customPreviewButtonKey(int port) =>
      Key('vibe_ios_pf_custom_preview_$port');
  static Key customRemoveButtonKey(int port) =>
      Key('vibe_ios_pf_custom_remove_$port');

  @override
  State<VibeIosPortForwardSheet> createState() =>
      _VibeIosPortForwardSheetState();
}

class _VibeIosPortForwardSheetState extends State<VibeIosPortForwardSheet> {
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
    final ok = await widget.controller.addCustomMapping(raw);
    if (ok && mounted) {
      _customController.clear();
    }
  }

  Future<void> _handlePresetPreview(int port) async {
    final ctrl = widget.controller;
    if (!ctrl.isPresetActive(port)) {
      final started = await ctrl.togglePreset(port, true);
      if (!started || !mounted) return;
    }
    await ctrl.openInBrowser(port);
  }

  @override
  Widget build(BuildContext context) {
    final glass = VibeGlassTheme.of(context);
    final l10n = context.vibeL10n;
    final bgColor = glass.isDark
        ? const Color.fromRGBO(16, 23, 41, 0.96)
        : const Color.fromRGBO(248, 250, 255, 0.97);
    final borderColor = glass.isDark
        ? const Color.fromRGBO(255, 255, 255, 0.16)
        : const Color.fromRGBO(15, 23, 42, 0.11);
    final radius = widget.isDialogPresentation
        ? BorderRadius.circular(24)
        : const BorderRadius.vertical(top: Radius.circular(24));

    return ListenableBuilder(
      listenable: widget.controller,
      builder: (context, _) {
        final ctrl = widget.controller;
        final activeCount = ctrl.activeCount;
        final savedCount = ctrl.savedCount;
        final customEntries = ctrl.customEntries;
        final resolvedError = ctrl.localizedLastError(l10n);
        final inlineValidationText = _inlineValidationError?.localize(l10n);

        return Container(
          key: VibeIosPortForwardSheet.sheetKey,
          decoration: BoxDecoration(
            color: bgColor,
            borderRadius: radius,
            border: Border.all(color: borderColor, width: 1),
            boxShadow: [
              BoxShadow(
                color: glass.isDark
                    ? const Color.fromRGBO(2, 6, 23, 0.72)
                    : const Color.fromRGBO(15, 23, 42, 0.18),
                blurRadius: 28,
                offset: const Offset(0, -4),
              ),
            ],
          ),
          child: SafeArea(
            top: false,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (!widget.isDialogPresentation)
                  Center(
                    child: Container(
                      margin: const EdgeInsets.only(top: 10, bottom: 4),
                      width: 36,
                      height: 4,
                      decoration: BoxDecoration(
                        color: glass.textMuted.withAlpha(110),
                        borderRadius: BorderRadius.circular(999),
                      ),
                    ),
                  ),
                Padding(
                  padding: EdgeInsets.fromLTRB(
                    18,
                    widget.isDialogPresentation ? 18 : 8,
                    12,
                    10,
                  ),
                  child: _buildHeader(glass, l10n),
                ),
                Flexible(
                  child: SingleChildScrollView(
                    physics: const ClampingScrollPhysics(),
                    padding: const EdgeInsets.fromLTRB(18, 0, 18, 16),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        _buildStatusBanner(
                          glass,
                          l10n,
                          isRunning: ctrl.isTunnelRunning,
                          activeCount: activeCount,
                          savedCount: savedCount,
                          isBusy: ctrl.isBusy,
                        ),
                        const SizedBox(height: 10),
                        _buildInAppSafariTip(glass, l10n),
                        if (resolvedError != null &&
                            resolvedError.trim().isNotEmpty) ...[
                          const SizedBox(height: 10),
                          _buildErrorBanner(glass, resolvedError),
                        ],
                        const SizedBox(height: 12),
                        for (var i = 0;
                            i < kVibePortForwardPresets.length;
                            i++) ...[
                          _buildPresetTile(
                            glass,
                            l10n,
                            kVibePortForwardPresets[i],
                            isActive: ctrl.isPresetActive(
                              kVibePortForwardPresets[i].port,
                            ),
                            isSaved: ctrl.isPresetSaved(
                              kVibePortForwardPresets[i].port,
                            ),
                            isBusy: ctrl.isBusy,
                          ),
                          if (i < kVibePortForwardPresets.length - 1)
                            const SizedBox(height: 9),
                        ],
                        if (customEntries.isNotEmpty) ...[
                          const SizedBox(height: 14),
                          Text(
                            l10n.pfCustomRulesHeader,
                            style: TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.w600,
                              color: glass.textSecondary,
                            ),
                          ),
                          const SizedBox(height: 8),
                          for (var i = 0; i < customEntries.length; i++) ...[
                            _buildCustomEntryTile(
                              glass,
                              l10n,
                              customEntries[i],
                              isRunning: ctrl.isTunnelRunning,
                              isBusy: ctrl.isBusy,
                            ),
                            if (i < customEntries.length - 1)
                              const SizedBox(height: 8),
                          ],
                        ],
                        const SizedBox(height: 14),
                        _buildCustomInputRow(glass, l10n, isBusy: ctrl.isBusy),
                        if (inlineValidationText != null) ...[
                          const SizedBox(height: 6),
                          Text(
                            inlineValidationText,
                            key: VibeIosPortForwardSheet
                                .customValidationErrorKey,
                            style: TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.w500,
                              color: glass.coral,
                            ),
                          ),
                        ],
                        const SizedBox(height: 12),
                        Text(
                          l10n.iosPfLoopbackSecurityNote,
                          style: TextStyle(
                            fontSize: 11.5,
                            color: glass.textMuted,
                            height: 1.4,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _buildHeader(VibeGlassTheme glass, VibeStrings l10n) {
    return Row(
      children: [
        Container(
          width: 38,
          height: 38,
          decoration: BoxDecoration(
            gradient: glass.primaryCtaGradient,
            borderRadius: BorderRadius.circular(11),
          ),
          alignment: Alignment.center,
          child: Icon(
            Icons.hub_outlined,
            size: 20,
            color: glass.primaryCtaFg,
          ),
        ),
        const SizedBox(width: 11),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                l10n.iosPfSheetTitle,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 16,
                  fontWeight: FontWeight.w700,
                  color: glass.textPrimary,
                ),
              ),
              const SizedBox(height: 2),
              Text(
                l10n.iosPfSheetSubtitle(widget.deviceTitle),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 12,
                  color: glass.textSecondary,
                ),
              ),
            ],
          ),
        ),
        if (widget.onClose != null)
          SizedBox(
            width: 44,
            height: 44,
            child: IconButton(
              key: VibeIosPortForwardSheet.closeButtonKey,
              onPressed: widget.onClose,
              tooltip: l10n.remoteClose,
              icon: Icon(
                Icons.close_rounded,
                size: 20,
                color: glass.textSecondary,
              ),
            ),
          ),
      ],
    );
  }

  Widget _buildStatusBanner(
    VibeGlassTheme glass,
    VibeStrings l10n, {
    required bool isRunning,
    required int activeCount,
    required int savedCount,
    required bool isBusy,
  }) {
    final active = isRunning && activeCount > 0;
    final tint = active ? glass.mint : glass.brandOrbitStart;
    final label = active
        ? l10n.pfBannerActive(activeCount)
        : (savedCount > 0 ? l10n.pfBannerSaved(savedCount) : l10n.pfBannerEmpty);

    return Container(
      key: VibeIosPortForwardSheet.statusBannerKey,
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: tint.withAlpha(glass.isDark ? 36 : 20),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(
          color: tint.withAlpha(glass.isDark ? 96 : 64),
          width: 1,
        ),
      ),
      child: Row(
        children: [
          Container(
            width: 8,
            height: 8,
            decoration: BoxDecoration(
              color: active ? glass.mint : glass.textMuted,
              shape: BoxShape.circle,
            ),
          ),
          const SizedBox(width: 9),
          Expanded(
            child: Text(
              label,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 12.5,
                fontWeight: FontWeight.w600,
                color: glass.textPrimary,
              ),
            ),
          ),
          if (!isRunning && savedCount > 0) ...[
            const SizedBox(width: 8),
            SizedBox(
              height: 44,
              child: TextButton(
                key: VibeIosPortForwardSheet.activateSavedButtonKey,
                onPressed: isBusy ? null : () => widget.controller.activateSaved(),
                style: TextButton.styleFrom(
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                  foregroundColor: glass.brandOrbitStart,
                  backgroundColor: glass.brandSoft,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(10),
                  ),
                ),
                child: Text(
                  l10n.pfActivateSaved,
                  style: const TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildInAppSafariTip(VibeGlassTheme glass, VibeStrings l10n) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: glass.isDark
            ? const Color.fromRGBO(255, 255, 255, 0.05)
            : glass.surfaceInset,
        borderRadius: BorderRadius.circular(13),
        border: Border.all(
          color: glass.isDark
              ? const Color.fromRGBO(255, 255, 255, 0.10)
              : glass.glassBorderOuter,
        ),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.only(top: 1),
            child: Icon(
              Icons.explore_outlined,
              size: 16,
              color: glass.brandOrbitStart,
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  l10n.iosPfInAppSafariBannerTitle,
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                    color: glass.textPrimary,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  l10n.iosPfInAppSafariBannerSubtitle,
                  style: TextStyle(
                    fontSize: 11,
                    color: glass.textSecondary,
                    height: 1.35,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildErrorBanner(VibeGlassTheme glass, String message) {
    return Container(
      key: VibeIosPortForwardSheet.errorBannerKey,
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
      decoration: BoxDecoration(
        color: glass.coral.withAlpha(glass.isDark ? 44 : 22),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: glass.coral.withAlpha(110)),
      ),
      child: Row(
        children: [
          Icon(Icons.error_outline_rounded, size: 17, color: glass.coral),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              message,
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w500,
                color: glass.textPrimary,
                height: 1.35,
              ),
            ),
          ),
          SizedBox(
            width: 44,
            height: 44,
            child: IconButton(
              onPressed: widget.controller.clearError,
              icon: Icon(Icons.close_rounded, size: 16, color: glass.textSecondary),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildPresetTile(
    VibeGlassTheme glass,
    VibeStrings l10n,
    VibePortForwardPreset preset, {
    required bool isActive,
    required bool isSaved,
    required bool isBusy,
  }) {
    final surface = glass.isDark
        ? const Color.fromRGBO(255, 255, 255, 0.05)
        : const Color.fromRGBO(255, 255, 255, 0.90);
    final borderColor = isActive
        ? glass.mint.withAlpha(glass.isDark ? 120 : 90)
        : (glass.isDark
            ? const Color.fromRGBO(255, 255, 255, 0.11)
            : const Color.fromRGBO(15, 23, 42, 0.09));

    return Container(
      padding: const EdgeInsets.fromLTRB(13, 11, 10, 11),
      decoration: BoxDecoration(
        color: surface,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: borderColor, width: 1),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                decoration: BoxDecoration(
                  color: isActive
                      ? glass.mint.withAlpha(glass.isDark ? 46 : 24)
                      : glass.brandSoft,
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Text(
                  ':${preset.port}',
                  style: glass.monoStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w700,
                    color: isActive ? glass.mint : glass.brandOrbitStart,
                  ),
                ),
              ),
              const SizedBox(width: 9),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      preset.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 13.5,
                        fontWeight: FontWeight.w600,
                        color: glass.textPrimary,
                      ),
                    ),
                    const SizedBox(height: 1),
                    Text(
                      '127.0.0.1:${preset.port} · ${preset.tag}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: glass.monoStyle(
                        fontSize: 11,
                        color: glass.textSecondary,
                      ),
                    ),
                  ],
                ),
              ),
              SizedBox(
                height: 44,
                child: Center(
                  child: Switch.adaptive(
                    key: VibeIosPortForwardSheet.presetSwitchKey(preset.port),
                    value: isActive,
                    activeTrackColor: glass.switchOnTrackStart,
                    activeThumbColor: glass.switchOnThumb,
                    onChanged: isBusy
                        ? null
                        : (v) {
                            unawaited(
                              widget.controller.togglePreset(preset.port, v),
                            );
                          },
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Row(
            children: [
              Expanded(
                child: Text(
                  isActive
                      ? 'http://127.0.0.1:${preset.port}'
                      : (isSaved ? l10n.pfSavedPending : l10n.pfDisabled),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: glass.monoStyle(
                    fontSize: 11,
                    color: isActive ? glass.mint : glass.textMuted,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              SizedBox(
                height: 44,
                child: TextButton.icon(
                  key: VibeIosPortForwardSheet.presetPreviewButtonKey(
                    preset.port,
                  ),
                  onPressed:
                      isBusy ? null : () => _handlePresetPreview(preset.port),
                  style: TextButton.styleFrom(
                    padding: const EdgeInsets.symmetric(horizontal: 12),
                    backgroundColor: isActive
                        ? glass.primaryCtaStart
                        : glass.brandSoft,
                    foregroundColor: isActive
                        ? glass.primaryCtaFg
                        : glass.brandOrbitStart,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(11),
                    ),
                  ),
                  icon: Icon(
                    Icons.open_in_browser_rounded,
                    size: 16,
                    color: isActive
                        ? glass.primaryCtaFg
                        : glass.brandOrbitStart,
                  ),
                  label: Text(
                    isActive
                        ? l10n.iosPfOpenInSafariBtn
                        : l10n.iosPfEnableAndPreviewBtn,
                    style: const TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildCustomEntryTile(
    VibeGlassTheme glass,
    VibeStrings l10n,
    VibePortForwardEntry entry, {
    required bool isRunning,
    required bool isBusy,
  }) {
    final surface = glass.isDark
        ? const Color.fromRGBO(255, 255, 255, 0.05)
        : const Color.fromRGBO(255, 255, 255, 0.88);
    return Container(
      padding: const EdgeInsets.fromLTRB(12, 8, 6, 8),
      decoration: BoxDecoration(
        color: surface,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(
          color: glass.isDark
              ? const Color.fromRGBO(255, 255, 255, 0.10)
              : const Color.fromRGBO(15, 23, 42, 0.09),
        ),
      ),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '127.0.0.1:${entry.localPort}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: glass.monoStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w700,
                    color: isRunning ? glass.mint : glass.textPrimary,
                  ),
                ),
                const SizedBox(height: 1),
                Text(
                  '→ ${entry.normalizedRemoteHost}:${entry.remotePort}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: glass.monoStyle(
                    fontSize: 11,
                    color: glass.textSecondary,
                  ),
                ),
              ],
            ),
          ),
          SizedBox(
            height: 44,
            child: TextButton(
              key: VibeIosPortForwardSheet.customPreviewButtonKey(
                entry.localPort,
              ),
              onPressed: isBusy
                  ? null
                  : () async {
                      if (!isRunning) {
                        final ok = await widget.controller.activateSaved();
                        if (!ok || !mounted) return;
                      }
                      await widget.controller.openInBrowser(entry.localPort);
                    },
              style: TextButton.styleFrom(
                padding: const EdgeInsets.symmetric(horizontal: 10),
                foregroundColor: glass.brandOrbitStart,
              ),
              child: Text(
                l10n.iosPfOpenInSafariBtn,
                style: const TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          ),
          SizedBox(
            width: 44,
            height: 44,
            child: IconButton(
              key: VibeIosPortForwardSheet.customRemoveButtonKey(
                entry.localPort,
              ),
              tooltip: l10n.iosFtDeleteBtn,
              onPressed: isBusy
                  ? null
                  : () => unawaited(
                        widget.controller.removePort(entry.localPort),
                      ),
              icon: Icon(
                Icons.delete_outline_rounded,
                size: 19,
                color: glass.coral,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildCustomInputRow(
    VibeGlassTheme glass,
    VibeStrings l10n, {
    required bool isBusy,
  }) {
    return Row(
      children: [
        Expanded(
          child: SizedBox(
            height: 44,
            child: TextField(
              key: VibeIosPortForwardSheet.customInputKey,
              controller: _customController,
              enabled: !isBusy,
              keyboardType: TextInputType.text,
              textInputAction: TextInputAction.done,
              onSubmitted: (_) => _submitCustomPort(),
              onChanged: (_) {
                if (_inlineValidationError != null) {
                  setState(() => _inlineValidationError = null);
                }
              },
              style: glass.monoStyle(
                fontSize: 13,
                color: glass.textPrimary,
              ),
              decoration: InputDecoration(
                hintText: l10n.pfCustomInputHint,
                hintStyle: TextStyle(
                  fontSize: 12,
                  color: glass.textMuted,
                ),
                filled: true,
                fillColor: glass.isDark
                    ? const Color.fromRGBO(255, 255, 255, 0.06)
                    : const Color.fromRGBO(255, 255, 255, 0.92),
                contentPadding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 10,
                ),
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(12),
                  borderSide: BorderSide(
                    color: glass.isDark
                        ? const Color.fromRGBO(255, 255, 255, 0.12)
                        : const Color.fromRGBO(15, 23, 42, 0.12),
                  ),
                ),
                enabledBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(12),
                  borderSide: BorderSide(
                    color: glass.isDark
                        ? const Color.fromRGBO(255, 255, 255, 0.12)
                        : const Color.fromRGBO(15, 23, 42, 0.12),
                  ),
                ),
                focusedBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(12),
                  borderSide: BorderSide(
                    color: glass.brandOrbitStart,
                    width: 1.4,
                  ),
                ),
              ),
            ),
          ),
        ),
        const SizedBox(width: 8),
        SizedBox(
          height: 44,
          child: ElevatedButton(
            key: VibeIosPortForwardSheet.customAddButtonKey,
            onPressed: isBusy ? null : _submitCustomPort,
            style: ElevatedButton.styleFrom(
              elevation: 0,
              backgroundColor: glass.primaryCtaStart,
              foregroundColor: glass.primaryCtaFg,
              padding: const EdgeInsets.symmetric(horizontal: 14),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(12),
              ),
            ),
            child: Text(
              l10n.pfCustomAddButton,
              style: const TextStyle(
                fontSize: 12.5,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
        ),
      ],
    );
  }
}
