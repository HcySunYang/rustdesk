import 'package:flutter/material.dart';
import 'package:flutter_hbb/common/vibe_display_utils.dart';
import 'package:flutter_hbb/common/vibe_glass/vibe_glass_theme.dart';
import 'package:flutter_hbb/common/vibe_l10n/vibe_l10n.dart';
import 'package:flutter_hbb/common/vibe_quality.dart';
import 'package:flutter_hbb/models/model.dart';

/// Ultra-slim SafeArea-aware Liquid Glass top bar for iOS / iPadOS remote
/// sessions (`P03` & `P07b` Light & Dark).
///
/// Uses zero per-frame blur layers over remote video while ensuring every
/// interactive button/tab maintains a `>= 44×44pt` touch hit target.
class VibeIosTopBar extends StatelessWidget {
  const VibeIosTopBar({
    super.key,
    required this.displays,
    required this.currentDisplay,
    required this.qualityMonitorModel,
    required this.collapsed,
    required this.onBack,
    required this.onSelectDisplay,
    required this.onTapHud,
    required this.onTapPip,
    required this.onTapControlCenter,
    required this.onToggleCollapsed,
    this.virtualDisplays = const [],
    this.supportVirtualDisplay = false,
    this.canSwitchDisplay = true,
    this.showHud = true,
    this.diagnosticsOpen = false,
    this.pipActive = false,
    this.externalPeripheralBadgeText,
    this.onTapVirtualDisplayManager,
    this.onRemoveVirtualDisplay,
  });

  final List<Display> displays;
  final int currentDisplay;
  final QualityMonitorModel qualityMonitorModel;
  final bool collapsed;
  final VoidCallback onBack;
  final ValueChanged<int> onSelectDisplay;
  final VoidCallback onTapHud;
  final VoidCallback onTapPip;
  final VoidCallback onTapControlCenter;
  final VoidCallback onToggleCollapsed;
  final List<VibeMacosVirtualDisplayInfo> virtualDisplays;
  final bool supportVirtualDisplay;
  final bool canSwitchDisplay;
  final bool showHud;
  final bool diagnosticsOpen;
  final bool pipActive;
  final String? externalPeripheralBadgeText;
  final VoidCallback? onTapVirtualDisplayManager;
  final ValueChanged<int>? onRemoveVirtualDisplay;

  static const double kExternalBadgeMinWidth = 600.0;

  static const Key barKey = Key('vibe_ios_top_bar');
  static const Key backButtonKey = Key('vibe_ios_top_bar_back');
  static const Key addVirtualButtonKey = Key('vibe_ios_top_bar_add_virtual');
  static const Key externalInputBadgeKey =
      Key('vibe_ios_top_bar_external_input_badge');
  static const Key hudPillKey = Key('vibe_ios_top_bar_hud_pill');
  static const Key hudQosWarningKey = Key('vibe_ios_top_bar_hud_qos_warning');
  static const Key pipButtonKey = Key('vibe_ios_top_bar_pip');
  static const Key controlCenterButtonKey =
      Key('vibe_ios_top_bar_control_center');
  static const Key collapseButtonKey = Key('vibe_ios_top_bar_collapse');
  static const Key expandPillKey = Key('vibe_ios_top_bar_expand_pill');

  static Key displayTabKey(int index) => Key('vibe_ios_display_tab_$index');
  static Key removeVirtualTabKey(int slot) =>
      Key('vibe_ios_display_tab_remove_virtual_$slot');

  @override
  Widget build(BuildContext context) {
    final glass = VibeGlassTheme.of(context);
    final l10n = VibeL10n.of(context);

    if (collapsed) {
      return SafeArea(
        bottom: false,
        child: Align(
          alignment: Alignment.topCenter,
          heightFactor: 1.0,
          child: Padding(
            padding: const EdgeInsets.only(top: 2),
            child: Material(
              color: Colors.transparent,
              child: InkWell(
                key: expandPillKey,
                onTap: onToggleCollapsed,
                borderRadius: BorderRadius.circular(glass.pillRadius),
                child: ConstrainedBox(
                  constraints: const BoxConstraints(minWidth: 88, minHeight: 44),
                  child: Center(
                    widthFactor: 1.0,
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 5,
                      ),
                      decoration: BoxDecoration(
                        color: glass.isDark
                            ? const Color.fromRGBO(18, 25, 42, 0.88)
                            : const Color.fromRGBO(255, 255, 255, 0.92),
                        borderRadius: BorderRadius.circular(glass.pillRadius),
                        border: Border.all(
                          color: glass.isDark
                              ? glass.glassBorderInner
                              : glass.glassBorderOuter,
                          width: 1,
                        ),
                        boxShadow: [
                          BoxShadow(
                            color: glass.glassShadow,
                            blurRadius: 10,
                            offset: const Offset(0, 3),
                          ),
                        ],
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            Icons.keyboard_arrow_down_rounded,
                            size: 16,
                            color: glass.brandOrbitStart,
                          ),
                          const SizedBox(width: 4),
                          Text(
                            l10n.iosRemoteExpandTopBarLabel,
                            style: TextStyle(
                              fontSize: 11.5,
                              fontWeight: FontWeight.w600,
                              color: glass.textPrimary,
                            ),
                          ),
                        ],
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

    final primaryIndex = resolvePrimaryDisplayIndex(displays);
    final barBg = glass.isDark
        ? const Color.fromRGBO(16, 22, 38, 0.90)
        : const Color.fromRGBO(255, 255, 255, 0.92);
    final barBorder =
        glass.isDark ? glass.glassBorderInner : glass.glassBorderOuter;

    return SafeArea(
      bottom: false,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(8, 4, 8, 2),
        child: Material(
          color: Colors.transparent,
          child: Container(
            key: barKey,
            height: 46,
            decoration: BoxDecoration(
              color: barBg,
              borderRadius: BorderRadius.circular(glass.pillRadius),
              border: Border.all(color: barBorder, width: 1),
              boxShadow: [
                BoxShadow(
                  color: glass.glassShadow,
                  blurRadius: 14,
                  offset: const Offset(0, 4),
                ),
              ],
            ),
            child: Row(
              children: [
                _TopBarIconButton(
                  key: backButtonKey,
                  icon: Icons.chevron_left_rounded,
                  tooltip: l10n.iosRemoteBackTooltip,
                  color: glass.textPrimary,
                  onTap: onBack,
                ),
                Expanded(
                  child: SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    physics: const BouncingScrollPhysics(),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        for (int i = 0; i < displays.length; i++)
                          _buildDisplayTab(
                            context: context,
                            glass: glass,
                            l10n: l10n,
                            index: i,
                            isPrimary: i == primaryIndex,
                            isActive: i == currentDisplay,
                            virtualInfo: findVirtualDisplayForDisplay(
                              displays[i],
                              virtualDisplays,
                            ),
                          ),
                        if (supportVirtualDisplay &&
                            onTapVirtualDisplayManager != null)
                          _TopBarIconButton(
                            key: addVirtualButtonKey,
                            icon: Icons.add_rounded,
                            tooltip: l10n.displayAddVirtualTooltip,
                            color: glass.brandOrbitStart,
                            onTap: onTapVirtualDisplayManager!,
                          ),
                      ],
                    ),
                  ),
                ),
                if (externalPeripheralBadgeText != null &&
                    externalPeripheralBadgeText!.isNotEmpty &&
                    MediaQuery.sizeOf(context).width >= kExternalBadgeMinWidth)
                  Padding(
                    padding: const EdgeInsets.only(right: 4),
                    child: Container(
                      key: externalInputBadgeKey,
                      padding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 4,
                      ),
                      decoration: BoxDecoration(
                        color: glass.mintSoft,
                        borderRadius: BorderRadius.circular(glass.pillRadius),
                        border: Border.all(
                          color: glass.mint.withAlpha(125),
                        ),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            Icons.keyboard_rounded,
                            size: 12.5,
                            color: glass.mint,
                          ),
                          const SizedBox(width: 4),
                          Text(
                            externalPeripheralBadgeText!,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 10.5,
                              fontWeight: FontWeight.w700,
                              color: glass.mint,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                if (showHud)
                  _MiniNetworkHudPill(
                    qualityMonitorModel: qualityMonitorModel,
                    diagnosticsOpen: diagnosticsOpen,
                    onTap: onTapHud,
                  ),
                _TopBarIconButton(
                  key: pipButtonKey,
                  icon: Icons.picture_in_picture_alt_rounded,
                  tooltip: pipActive
                      ? l10n.iosRemotePipActiveTooltip
                      : l10n.iosRemotePipTooltip,
                  color: pipActive
                      ? glass.brandOrbitStart
                      : glass.textSecondary,
                  onTap: onTapPip,
                ),
                _TopBarIconButton(
                  key: controlCenterButtonKey,
                  icon: Icons.tune_rounded,
                  tooltip: l10n.iosRemoteControlCenterTooltip,
                  color: glass.brandOrbitStart,
                  onTap: onTapControlCenter,
                ),
                _TopBarIconButton(
                  key: collapseButtonKey,
                  icon: Icons.keyboard_arrow_up_rounded,
                  tooltip: l10n.iosRemoteCollapseTopBarTooltip,
                  color: glass.textMuted,
                  onTap: onToggleCollapsed,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildDisplayTab({
    required BuildContext context,
    required VibeGlassTheme glass,
    required VibeStrings l10n,
    required int index,
    required bool isPrimary,
    required bool isActive,
    required VibeMacosVirtualDisplayInfo? virtualInfo,
  }) {
    final label = formatDisplayTabLabel(
      index,
      isPrimary: isPrimary,
      l10n: l10n,
    );
    final isVirtual = virtualInfo != null;
    final canRemoveThisVirtual =
        isActive && isVirtual && !virtualInfo.headless && onRemoveVirtualDisplay != null;

    final chipBg = isActive
        ? glass.brandSoft
        : Colors.transparent;
    final chipBorder = isActive
        ? glass.brandOrbitStart.withAlpha(glass.isDark ? 150 : 120)
        : Colors.transparent;

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 2),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          InkWell(
            key: displayTabKey(index),
            onTap: canSwitchDisplay ? () => onSelectDisplay(index) : null,
            borderRadius: BorderRadius.circular(glass.pillRadius),
            child: ConstrainedBox(
              constraints: const BoxConstraints(minWidth: 44, minHeight: 44),
              child: Center(
                widthFactor: 1.0,
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 5,
                  ),
                  decoration: BoxDecoration(
                    color: chipBg,
                    borderRadius: BorderRadius.circular(glass.pillRadius),
                    border: Border.all(color: chipBorder, width: 1),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        label,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight:
                              isActive ? FontWeight.w700 : FontWeight.w500,
                          color: isActive
                              ? glass.brandOrbitStart
                              : glass.textSecondary,
                        ),
                      ),
                      if (isVirtual) ...[
                        const SizedBox(width: 5),
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 5,
                            vertical: 1,
                          ),
                          decoration: BoxDecoration(
                            color: glass.mintSoft,
                            borderRadius: BorderRadius.circular(glass.pillRadius),
                          ),
                          child: Text(
                            virtualInfo.headless
                                ? l10n.displayVirtualHeadlessBadge
                                : l10n.displayVirtualBadge,
                            style: TextStyle(
                              fontSize: 9.5,
                              fontWeight: FontWeight.w700,
                              color: glass.mint,
                            ),
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              ),
            ),
          ),
          if (canRemoveThisVirtual)
            Tooltip(
              message: l10n.displayVirtualRemoveTooltip,
              child: InkWell(
                key: removeVirtualTabKey(virtualInfo.slot),
                onTap: () => onRemoveVirtualDisplay!(virtualInfo.slot),
                borderRadius: BorderRadius.circular(glass.pillRadius),
                child: SizedBox(
                  width: 44,
                  height: 44,
                  child: Center(
                    child: Container(
                      width: 20,
                      height: 20,
                      decoration: BoxDecoration(
                        color: glass.coralSoft,
                        shape: BoxShape.circle,
                      ),
                      child: Icon(
                        Icons.close_rounded,
                        size: 13,
                        color: glass.coral,
                      ),
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class _TopBarIconButton extends StatelessWidget {
  const _TopBarIconButton({
    super.key,
    required this.icon,
    required this.tooltip,
    required this.color,
    required this.onTap,
  });

  final IconData icon;
  final String tooltip;
  final Color color;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: tooltip,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(999),
        child: SizedBox(
          width: 44,
          height: 44,
          child: Center(
            child: Icon(icon, size: 19, color: color),
          ),
        ),
      ),
    );
  }
}

class _MiniNetworkHudPill extends StatelessWidget {
  const _MiniNetworkHudPill({
    required this.qualityMonitorModel,
    required this.diagnosticsOpen,
    required this.onTap,
  });

  final QualityMonitorModel qualityMonitorModel;
  final bool diagnosticsOpen;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: qualityMonitorModel,
      builder: (context, _) {
        final glass = VibeGlassTheme.of(context);
        final l10n = VibeL10n.of(context);
        final data = qualityMonitorModel.data;
        final transport = qualityMonitorModel.hudTransportLabel(l10n);
        final qosDegraded = data.qosDegraded;

        final rttMs = data.delayMs ??
            (data.delay != null ? int.tryParse(data.delay!.trim()) : null);
        final rttText = rttMs != null ? '${rttMs}ms' : '--';
        final trafficText = formatTrafficBytes(data.totalBytes);

        final isDirect = isP2pTransportLabel(transport);
        final isRelay = transport == 'Relay' ||
            transport.startsWith('Relay · ') ||
            isTailscaleDerpLabel(transport);
        final dotColor = qosDegraded
            ? glass.coral
            : (isDirect
                ? glass.mint
                : (isRelay ? glass.amber : glass.brandOrbitStart));

        final borderColor = qosDegraded
            ? glass.coral.withAlpha(175)
            : (diagnosticsOpen
                ? glass.brandOrbitStart.withAlpha(175)
                : glass.divider);

        return Tooltip(
          message: l10n.hudClickForDiagnosticsTooltip,
          child: InkWell(
            key: VibeIosTopBar.hudPillKey,
            onTap: onTap,
            borderRadius: BorderRadius.circular(glass.pillRadius),
            child: ConstrainedBox(
              constraints: const BoxConstraints(minWidth: 44, minHeight: 44),
              child: Center(
                widthFactor: 1.0,
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 9,
                    vertical: 5,
                  ),
                  decoration: BoxDecoration(
                    color: glass.isDark
                        ? const Color.fromRGBO(255, 255, 255, 0.06)
                        : const Color.fromRGBO(15, 23, 42, 0.045),
                    borderRadius: BorderRadius.circular(glass.pillRadius),
                    border: Border.all(color: borderColor, width: 1),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Container(
                        width: 7,
                        height: 7,
                        decoration: BoxDecoration(
                          color: dotColor,
                          shape: BoxShape.circle,
                        ),
                      ),
                      if (qosDegraded) ...[
                        const SizedBox(width: 4),
                        Icon(
                          Icons.warning_amber_rounded,
                          key: VibeIosTopBar.hudQosWarningKey,
                          size: 13,
                          color: glass.coral,
                        ),
                      ],
                      const SizedBox(width: 5),
                      Text(
                        '$transport · $rttText · $trafficText',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: glass.monoStyle(
                          fontSize: 10.5,
                          fontWeight: FontWeight.w600,
                          color: glass.textPrimary,
                        ),
                      ),
                    ],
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

/// Liquid Glass Bottom Sheet for creating and removing remote Mac
/// `CGVirtualDisplay` extended screens from iOS / iPadOS (zero `BackdropFilter`).
class VibeIosVirtualDisplaySheet extends StatelessWidget {
  const VibeIosVirtualDisplaySheet({
    super.key,
    required this.presets,
    required this.virtualDisplays,
    required this.maxCount,
    required this.onCreatePreset,
    required this.onRemoveSlot,
    required this.onRemoveAll,
    required this.onClose,
  });

  final List<VibeVirtualDisplayPreset> presets;
  final List<VibeMacosVirtualDisplayInfo> virtualDisplays;
  final int maxCount;
  final ValueChanged<VibeVirtualDisplayPreset> onCreatePreset;
  final ValueChanged<int> onRemoveSlot;
  final VoidCallback onRemoveAll;
  final VoidCallback onClose;

  static const Key sheetKey = Key('vibe_ios_virtual_display_sheet');
  static const Key removeAllButtonKey =
      Key('vibe_ios_virtual_display_remove_all');
  static Key presetTileKey(int width, int height) =>
      Key('vibe_ios_virtual_preset_${width}x$height');
  static Key removeSlotKey(int slot) =>
      Key('vibe_ios_virtual_remove_slot_$slot');

  @override
  Widget build(BuildContext context) {
    final glass = VibeGlassTheme.of(context);
    final l10n = VibeL10n.of(context);
    final manualVirtuals = virtualDisplays
        .where((v) => !v.headless)
        .toList(growable: false);
    final limitReached = manualVirtuals.length >= maxCount;
    final surface = glass.isDark
        ? const Color.fromRGBO(20, 27, 45, 0.96)
        : const Color.fromRGBO(255, 255, 255, 0.97);
    final cardBg = glass.isDark
        ? const Color.fromRGBO(255, 255, 255, 0.05)
        : const Color.fromRGBO(243, 246, 252, 0.92);

    return SafeArea(
      top: false,
      child: Material(
        color: Colors.transparent,
        child: Container(
          key: sheetKey,
          constraints: const BoxConstraints(maxWidth: 520),
          decoration: BoxDecoration(
            color: surface,
            borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
            border: Border.all(
              color: glass.isDark
                  ? glass.glassBorderInner
                  : glass.glassBorderOuter,
              width: 1,
            ),
          ),
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(16, 10, 16, 18),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Center(
                  child: Container(
                    width: 36,
                    height: 4,
                    decoration: BoxDecoration(
                      color: glass.textMuted.withAlpha(110),
                      borderRadius: BorderRadius.circular(999),
                    ),
                  ),
                ),
                const SizedBox(height: 10),
                Row(
                  children: [
                    Container(
                      width: 32,
                      height: 32,
                      decoration: BoxDecoration(
                        color: glass.brandSoft,
                        borderRadius: BorderRadius.circular(10),
                      ),
                      child: Icon(
                        Icons.desktop_mac_rounded,
                        size: 18,
                        color: glass.brandOrbitStart,
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            l10n.iosRemoteVirtualSheetTitle,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 15,
                              fontWeight: FontWeight.w700,
                              color: glass.textPrimary,
                            ),
                          ),
                          Text(
                            l10n.iosRemoteVirtualSheetSubtitle,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 11.5,
                              color: glass.textSecondary,
                            ),
                          ),
                        ],
                      ),
                    ),
                    InkWell(
                      onTap: onClose,
                      borderRadius: BorderRadius.circular(999),
                      child: SizedBox(
                        width: 44,
                        height: 44,
                        child: Center(
                          child: Icon(
                            Icons.close_rounded,
                            size: 19,
                            color: glass.textSecondary,
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 14),
                Text(
                  l10n.iosRemoteVirtualCreateSection,
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w700,
                    color: glass.textSecondary,
                  ),
                ),
                const SizedBox(height: 8),
                if (limitReached)
                  Container(
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: glass.amberSoft,
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(color: glass.amber.withAlpha(110)),
                    ),
                    child: Text(
                      l10n.displayVirtualLimitReached(maxCount),
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                        color: glass.amber,
                      ),
                    ),
                  )
                else
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      for (final preset in presets)
                        InkWell(
                          key: presetTileKey(preset.width, preset.height),
                          onTap: () => onCreatePreset(preset),
                          borderRadius: BorderRadius.circular(12),
                          child: ConstrainedBox(
                            constraints: const BoxConstraints(
                              minWidth: 44,
                              minHeight: 44,
                            ),
                            child: Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 12,
                                vertical: 10,
                              ),
                              decoration: BoxDecoration(
                                color: preset.isMatchLocal
                                    ? glass.brandSoft
                                    : cardBg,
                                borderRadius: BorderRadius.circular(12),
                                border: Border.all(
                                  color: preset.isMatchLocal
                                      ? glass.brandOrbitStart.withAlpha(130)
                                      : glass.divider,
                                ),
                              ),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Icon(
                                    Icons.add_to_queue_rounded,
                                    size: 16,
                                    color: preset.isMatchLocal
                                        ? glass.brandOrbitStart
                                        : glass.textSecondary,
                                  ),
                                  const SizedBox(width: 6),
                                  Flexible(
                                    child: Text(
                                      preset.isMatchLocal
                                          ? l10n.displayVirtualMatchLocal(
                                              formatResolutionLabel(
                                                preset.width,
                                                preset.height,
                                              ),
                                            )
                                          : l10n.displayVirtualPresetHiDpi(
                                              formatResolutionLabel(
                                                preset.width,
                                                preset.height,
                                              ),
                                            ),
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(
                                        fontSize: 12.5,
                                        fontWeight: FontWeight.w600,
                                        color: preset.isMatchLocal
                                            ? glass.brandOrbitStart
                                            : glass.textPrimary,
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),
                    ],
                  ),
                if (manualVirtuals.isNotEmpty) ...[
                  const SizedBox(height: 16),
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          l10n.displayVirtualActiveSection(
                            manualVirtuals.length,
                            maxCount,
                          ),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w700,
                            color: glass.textSecondary,
                          ),
                        ),
                      ),
                      if (manualVirtuals.length > 1) ...[
                        const SizedBox(width: 8),
                        InkWell(
                          key: removeAllButtonKey,
                          onTap: onRemoveAll,
                          borderRadius: BorderRadius.circular(999),
                          child: ConstrainedBox(
                            constraints: const BoxConstraints(
                              minWidth: 44,
                              minHeight: 44,
                            ),
                            child: Center(
                              widthFactor: 1.0,
                              child: Padding(
                                padding:
                                    const EdgeInsets.symmetric(horizontal: 6),
                                child: Text(
                                  l10n.displayVirtualRemoveAll,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: 11.5,
                                    fontWeight: FontWeight.w600,
                                    color: glass.coral,
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                      ],
                    ],
                  ),
                  const SizedBox(height: 6),
                  for (final v in manualVirtuals)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 6),
                      child: Container(
                        padding: const EdgeInsets.fromLTRB(12, 4, 4, 4),
                        decoration: BoxDecoration(
                          color: cardBg,
                          borderRadius: BorderRadius.circular(12),
                          border: Border.all(color: glass.divider),
                        ),
                        child: Row(
                          children: [
                            Icon(
                              Icons.monitor_rounded,
                              size: 16,
                              color: glass.mint,
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Text(
                                l10n.displayVirtualRemoveItem(
                                  v.slot,
                                  formatResolutionLabel(v.width, v.height),
                                ),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 12.5,
                                  fontWeight: FontWeight.w600,
                                  color: glass.textPrimary,
                                ),
                              ),
                            ),
                            InkWell(
                              key: removeSlotKey(v.slot),
                              onTap: () => onRemoveSlot(v.slot),
                              borderRadius: BorderRadius.circular(999),
                              child: SizedBox(
                                width: 44,
                                height: 44,
                                child: Center(
                                  child: Icon(
                                    Icons.delete_outline_rounded,
                                    size: 18,
                                    color: glass.coral,
                                  ),
                                ),
                              ),
                            ),
                          ],
                        ),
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
