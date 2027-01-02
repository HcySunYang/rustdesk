import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_hbb/common.dart' show isAndroid;
import 'package:flutter_hbb/common/vibe_display_utils.dart';
import 'package:flutter_hbb/common/vibe_glass/vibe_glass_theme.dart';
import 'package:flutter_hbb/common/vibe_l10n/vibe_l10n.dart';
import 'package:flutter_hbb/common/vibe_quality.dart';
import 'package:flutter_hbb/consts.dart';
import 'package:flutter_hbb/mobile/widgets/vibe_ios_touch_controller.dart';
import 'package:flutter_hbb/models/model.dart';

/// Mobile orientation lock options for iOS / iPadOS remote sessions.
enum VibeIosOrientationLock {
  auto,
  landscape,
  portrait,
}

/// Internal navigation pages of [VibeIosActionSheet] (`P09` & `P12`).
enum VibeIosActionSubpage {
  root,
  quality,
  display,
  peripherals,
  security,
  tools,
  more,
}

/// Read-only display item rendered in the `Display` subpage multi-screen list.
@immutable
class VibeIosActionDisplayItem {
  const VibeIosActionDisplayItem({
    required this.index,
    required this.label,
    this.resolutionLabel = '',
    this.isPrimary = false,
    this.isVirtual = false,
    this.isSelected = false,
  });

  final int index;
  final String label;
  final String resolutionLabel;
  final bool isPrimary;
  final bool isVirtual;
  final bool isSelected;
}

/// Unified Always-Dark Action Sheet for iOS / iPadOS remote desktop sessions
/// (`P09` & `P12`).
///
/// Layout invariants:
/// - Portrait phone (`width < 700 && height >= width`): bottom sheet docked
///   directly above the fixed 4-slot action bar, occupying at most 56% of
///   screen height so the remote Mac canvas remains visible above.
/// - Landscape phone & iPadOS (`width >= 700 || width > height`): right-docked
///   darkroom drawer (`<= 360pt` wide, full available height) keeping the left
///   remote Mac canvas unobstructed.
/// - Strictly locked darkroom palette (`#1C1E24` surface, `#282B33`/`#2C2F38`
///   cards & tiles, `#353944` dividers, `#4F7CFF` active indigo), independent
///   of host Light/Dark system theme.
/// - Zero `BackdropFilter`, zero `VibeGlassCard`, `>= 44×44pt` touch targets,
///   100% `VibeL10n` bilingual, zero game key-mapping clutter.
class VibeIosActionSheet extends StatefulWidget {
  const VibeIosActionSheet({
    super.key,
    required this.onClose,
    required this.qualityMonitorModel,
    // Quick tiles
    required this.onExitRemote,
    required this.orientationLock,
    required this.onCycleOrientationLock,
    required this.remoteMuted,
    required this.onToggleRemoteMuted,
    required this.viewOnly,
    required this.onToggleViewOnly,
    required this.pipSupported,
    required this.pipActive,
    required this.onTapPip,
    required this.shortcutStripPinned,
    required this.onToggleShortcutStripPinned,
    this.onTapShowDesktop,
    this.canCreateVirtualDisplay = false,
    this.onOpenVirtualDisplay,
    // Direct controls section
    required this.touchMode,
    required this.onSelectTouchMode,
    required this.showMouseButtons,
    required this.onToggleShowMouseButtons,
    required this.pointerSensitivity,
    required this.onPointerSensitivityChanged,
    this.cursorSize = VibeIosCursorSizePreset.medium,
    this.onSelectCursorSize,
    // Quality subpage
    required this.qualityPreset,
    required this.onSelectQualityPreset,
    required this.maxBitrateMbps,
    required this.onBitrateChanged,
    required this.targetFps,
    required this.onSelectTargetFps,
    required this.isRetinaSupported,
    required this.retinaCaptureMode,
    required this.onSelectRetinaCaptureMode,
    // Display subpage
    this.currentDisplayNumber = 1,
    this.currentResolutionLabel = '',
    this.displays = const <VibeIosActionDisplayItem>[],
    this.onSelectDisplay,
    this.virtualDisplayPresets = const <VibeVirtualDisplayPreset>[],
    this.virtualDisplays = const <VibeMacosVirtualDisplayInfo>[],
    this.virtualDisplayMaxCount = 3,
    this.onCreateVirtualDisplay,
    this.onRemoveVirtualDisplaySlot,
    this.onRemoveAllVirtualDisplays,
    this.viewStyle = kRemoteViewStyleAdaptive,
    this.onSelectViewStyle,
    this.onResetZoom,
    this.quickResolutions = const <Resolution>[],
    this.bestFitResolution,
    this.originalResolution,
    this.onSelectResolution,
    this.onRestoreOriginalResolution,
    // Peripherals subpage
    required this.clipboardSyncEnabled,
    required this.onToggleClipboardSync,
    this.autoClipboardSyncEnabled = true,
    this.onToggleAutoClipboardSync,
    required this.onPasteToRemote,
    this.onSyncClipboardOnly,
    this.onOpenAppSettings,
    this.pasteToRemoteEnabled = true,
    this.externalPeripherals = VibeIosExternalPeripheralState.none,
    required this.naturalScroll,
    required this.onToggleNaturalScroll,
    // Security subpage
    required this.privacyModeActive,
    required this.privacyModeAvailable,
    required this.onTogglePrivacyMode,
    required this.lockAfterDisconnect,
    required this.onToggleLockAfterDisconnect,
    required this.onLockScreenNow,
    // Tools subpage
    required this.onOpenPortForward,
    required this.onOpenFileTransfer,
    required this.onOpenTerminal,
    required this.onOpenShortcutManager,
    required this.onOpenLongPromptDrawer,
    // More subpage
    required this.onOpenDiagnostics,
    required this.pipAutoStart,
    this.onTogglePipAutoStart,
    required this.showSignalBadge,
    required this.onToggleShowSignalBadge,
    required this.shortcutStripInKb,
    required this.onToggleShortcutStripInKb,
    this.showIosClipboardSettingsGuide,
    this.showAndroidPeripheralControls,
    this.androidPointerCaptureEnabled = true,
    this.onToggleAndroidPointerCapture,
    this.androidPcKeyboardSwapEnabled = false,
    this.onToggleAndroidPcKeyboardSwap,
    this.initialSubpage = VibeIosActionSubpage.root,
    this.panelKey,
  });

  final VoidCallback onClose;
  final QualityMonitorModel qualityMonitorModel;

  // Quick tiles
  final VoidCallback onExitRemote;
  final VibeIosOrientationLock orientationLock;
  final VoidCallback onCycleOrientationLock;
  final bool remoteMuted;
  final ValueChanged<bool> onToggleRemoteMuted;
  final bool viewOnly;
  final VoidCallback onToggleViewOnly;
  final bool pipSupported;
  final bool pipActive;
  final VoidCallback onTapPip;
  final bool shortcutStripPinned;
  final VoidCallback onToggleShortcutStripPinned;
  final VoidCallback? onTapShowDesktop;
  final bool canCreateVirtualDisplay;
  final VoidCallback? onOpenVirtualDisplay;

  // Direct controls
  final VibeIosTouchMode touchMode;
  final ValueChanged<VibeIosTouchMode> onSelectTouchMode;
  final bool showMouseButtons;
  final ValueChanged<bool> onToggleShowMouseButtons;
  final double pointerSensitivity;
  final ValueChanged<double> onPointerSensitivityChanged;
  final VibeIosCursorSizePreset cursorSize;
  final ValueChanged<VibeIosCursorSizePreset>? onSelectCursorSize;

  // Quality
  final VibeQualityPreset qualityPreset;
  final ValueChanged<VibeQualityPreset> onSelectQualityPreset;
  final int maxBitrateMbps;
  final ValueChanged<int> onBitrateChanged;
  final VibeTargetFps targetFps;
  final ValueChanged<VibeTargetFps> onSelectTargetFps;
  final bool isRetinaSupported;
  final VibeRetinaCaptureMode retinaCaptureMode;
  final ValueChanged<VibeRetinaCaptureMode> onSelectRetinaCaptureMode;

  // Display
  final int currentDisplayNumber;
  final String currentResolutionLabel;
  final List<VibeIosActionDisplayItem> displays;
  final ValueChanged<int>? onSelectDisplay;
  final List<VibeVirtualDisplayPreset> virtualDisplayPresets;
  final List<VibeMacosVirtualDisplayInfo> virtualDisplays;
  final int virtualDisplayMaxCount;
  final ValueChanged<VibeVirtualDisplayPreset>? onCreateVirtualDisplay;
  final ValueChanged<int>? onRemoveVirtualDisplaySlot;
  final VoidCallback? onRemoveAllVirtualDisplays;
  final String viewStyle;
  final ValueChanged<String>? onSelectViewStyle;
  final VoidCallback? onResetZoom;
  final List<Resolution> quickResolutions;
  final Resolution? bestFitResolution;
  final Resolution? originalResolution;
  final ValueChanged<Resolution>? onSelectResolution;
  final VoidCallback? onRestoreOriginalResolution;

  // Peripherals
  final bool clipboardSyncEnabled;
  final ValueChanged<bool> onToggleClipboardSync;
  final bool autoClipboardSyncEnabled;
  final ValueChanged<bool>? onToggleAutoClipboardSync;
  final VoidCallback onPasteToRemote;
  final VoidCallback? onSyncClipboardOnly;
  final VoidCallback? onOpenAppSettings;
  final bool pasteToRemoteEnabled;
  final VibeIosExternalPeripheralState externalPeripherals;
  final bool naturalScroll;
  final ValueChanged<bool> onToggleNaturalScroll;

  // Security
  final bool privacyModeActive;
  final bool privacyModeAvailable;
  final ValueChanged<bool> onTogglePrivacyMode;
  final bool lockAfterDisconnect;
  final ValueChanged<bool> onToggleLockAfterDisconnect;
  final VoidCallback onLockScreenNow;

  // Tools
  final VoidCallback onOpenPortForward;
  final VoidCallback onOpenFileTransfer;
  final VoidCallback onOpenTerminal;
  final VoidCallback onOpenShortcutManager;
  final VoidCallback onOpenLongPromptDrawer;

  // More
  final VoidCallback onOpenDiagnostics;
  final bool pipAutoStart;
  final ValueChanged<bool>? onTogglePipAutoStart;
  final bool showSignalBadge;
  final ValueChanged<bool> onToggleShowSignalBadge;
  final bool shortcutStripInKb;
  final ValueChanged<bool> onToggleShortcutStripInKb;
  final bool? showIosClipboardSettingsGuide;
  final bool? showAndroidPeripheralControls;
  final bool androidPointerCaptureEnabled;
  final ValueChanged<bool>? onToggleAndroidPointerCapture;
  final bool androidPcKeyboardSwapEnabled;
  final ValueChanged<bool>? onToggleAndroidPcKeyboardSwap;
  final VibeIosActionSubpage initialSubpage;
  final GlobalKey? panelKey;

  static const Key androidPointerCaptureSwitchKey =
      Key('vibe_android_action_pointer_capture');
  static const Key androidPcKeyboardSwapSwitchKey =
      Key('vibe_android_action_pc_keyboard_swap');

  // Locked Darkroom Palette (`remote-ux-v2-spec.md` §2)
  static const Color kSurfaceColor = Color.fromRGBO(28, 30, 36, 0.97);
  static const Color kSurfaceOpaque = Color(0xFF1A1D24);
  static const Color kCardColor = Color(0xFF232630);
  static const Color kTileColor = Color(0xFF262934);
  static const Color kDividerColor = Color.fromRGBO(255, 255, 255, 0.10);
  static const Color kAccentColor = Color(0xFFFFFFFF);
  static const Color kAccentOnColor = Color(0xFF111318);
  static const Color kSwitchTrackOn = Color(0xFFE5E7EB);
  static const Color kEmeraldColor = Color(0xFF34D399);
  static const Color kAmberColor = Color(0xFFFBBF24);
  static const Color kCoralColor = Color(0xFFFB7185);
  static const Color kTextPrimary = Color(0xFFF3F5F9);
  static const Color kTextSecondary = Color(0xFF9CA3AF);
  static const Color kTextMuted = Color(0xFF6B7280);

  static const double kDrawerBreakpointWidth = 700.0;
  static const double kSideDrawerWidth = 360.0;

  // Top-level & navigation Keys
  static const Key sheetKey = Key('vibe_ios_action_sheet');
  static const Key statusBannerKey = Key('vibe_ios_action_status_banner');
  static const Key externalBadgeKey = Key('vibe_ios_action_external_badge');
  static const Key backButtonKey = Key('vibe_ios_action_back_btn');
  static const Key closeButtonKey = Key('vibe_ios_action_close_btn');

  // Quick tile Keys
  static const Key tileExitKey = Key('vibe_ios_action_tile_exit');
  static const Key tileRotateKey = Key('vibe_ios_action_tile_rotate');
  static const Key tileSoundKey = Key('vibe_ios_action_tile_sound');
  static const Key tileViewOnlyKey = Key('vibe_ios_action_tile_view_only');
  static const Key tilePipKey = Key('vibe_ios_action_tile_pip');
  static const Key tileShortcutStripKey =
      Key('vibe_ios_action_tile_shortcut_strip');
  static const Key tileShowDesktopKey =
      Key('vibe_ios_action_tile_show_desktop');
  static const Key tileVirtualDisplayKey =
      Key('vibe_ios_action_tile_virtual_display');

  // Direct controls Keys
  static const Key touchDirectKey = Key('vibe_ios_action_touch_direct');
  static const Key touchPointerKey = Key('vibe_ios_action_touch_pointer');
  static const Key showMouseButtonsSwitchKey =
      Key('vibe_ios_action_show_mouse_buttons');
  static const Key pointerSensitivitySliderKey =
      Key('vibe_ios_action_pointer_sensitivity');
  static const Key cursorSizeSmallKey =
      Key('vibe_ios_action_cursor_size_small');
  static const Key cursorSizeMediumKey =
      Key('vibe_ios_action_cursor_size_medium');
  static const Key cursorSizeLargeKey =
      Key('vibe_ios_action_cursor_size_large');

  // 6 Category group entry Keys
  static const Key groupQualityKey = Key('vibe_ios_action_group_quality');
  static const Key groupDisplayKey = Key('vibe_ios_action_group_display');
  static const Key groupPeripheralsKey =
      Key('vibe_ios_action_group_peripherals');
  static const Key groupSecurityKey = Key('vibe_ios_action_group_security');
  static const Key groupToolsKey = Key('vibe_ios_action_group_tools');
  static const Key groupMoreKey = Key('vibe_ios_action_group_more');

  // Quality subpage Keys
  static const Key presetBalancedKey = Key('vibe_ios_action_preset_balanced');
  static const Key presetCodeClarityKey = Key('vibe_ios_action_preset_code');
  static const Key presetLowBandwidthKey = Key('vibe_ios_action_preset_low');
  static const Key bitrateSliderKey = Key('vibe_ios_action_bitrate_slider');
  static const Key fps30Key = Key('vibe_ios_action_fps_30');
  static const Key fps60Key = Key('vibe_ios_action_fps_60');
  static const Key fps120Key = Key('vibe_ios_action_fps_120');
  static const Key retinaSectionKey = Key('vibe_ios_action_retina_section');

  // Display subpage Keys
  static const Key nativeResolutionCardKey =
      Key('vibe_ios_action_display_native_card');
  static const Key viewStyleAdaptiveKey =
      Key('vibe_ios_action_display_view_adaptive');
  static const Key viewStyleOriginalKey =
      Key('vibe_ios_action_display_view_original');
  static const Key resetZoomButtonKey =
      Key('vibe_ios_action_display_reset_zoom');
  static const Key advancedResolutionToggleKey =
      Key('vibe_ios_action_display_adv_res_toggle');
  static const Key advancedResolutionBodyKey =
      Key('vibe_ios_action_display_adv_res_body');
  static const Key restoreResolutionButtonKey =
      Key('vibe_ios_action_display_restore_res');
  static const Key virtualRemoveAllKey =
      Key('vibe_ios_action_virtual_remove_all');

  static Key displayItemKey(int index) =>
      Key('vibe_ios_action_display_item_$index');
  static Key quickResolutionKey(int width, int height) =>
      Key('vibe_ios_action_res_${width}x$height');
  static Key virtualPresetKey(int width, int height) =>
      Key('vibe_ios_action_vpreset_${width}x$height');
  static Key virtualRemoveSlotKey(int slot) =>
      Key('vibe_ios_action_vremove_$slot');

  // Peripherals subpage Keys
  static const Key clipboardSyncSwitchKey =
      Key('vibe_ios_action_clipboard_sync');
  static const Key autoClipboardSyncSwitchKey =
      Key('vibe_ios_action_auto_clipboard_sync');
  static const Key pasteToRemoteButtonKey =
      Key('vibe_ios_action_paste_remote');
  static const Key syncClipboardOnlyButtonKey =
      Key('vibe_ios_action_sync_clipboard_only');
  static const Key clipboardSettingsGuideKey =
      Key('vibe_ios_action_clipboard_settings_guide');
  static const Key openClipboardSettingsButtonKey =
      Key('vibe_ios_action_open_clipboard_settings');
  static const Key externalPeripheralsCardKey =
      Key('vibe_ios_action_external_peripherals');
  static const Key scrollNaturalKey = Key('vibe_ios_action_scroll_natural');
  static const Key scrollTraditionalKey =
      Key('vibe_ios_action_scroll_traditional');

  // Security subpage Keys
  static const Key privacySwitchKey = Key('vibe_ios_action_privacy_switch');
  static const Key remoteMuteSwitchKey = Key('vibe_ios_action_mute_switch');
  static const Key lockAfterDisconnectSwitchKey =
      Key('vibe_ios_action_lock_after_end');
  static const Key lockScreenNowButtonKey = Key('vibe_ios_action_lock_now');

  // Tools subpage Keys
  static const Key toolPortForwardKey = Key('vibe_ios_action_tool_pf');
  static const Key toolFileTransferKey = Key('vibe_ios_action_tool_ft');
  static const Key toolTerminalKey = Key('vibe_ios_action_tool_terminal');
  static const Key toolShortcutManagerKey =
      Key('vibe_ios_action_tool_shortcuts');
  static const Key toolLongPromptKey = Key('vibe_ios_action_tool_long_prompt');

  // More subpage Keys
  static const Key moreDiagnosticsKey = Key('vibe_ios_action_more_diagnostics');
  static const Key morePipAutoStartSwitchKey =
      Key('vibe_ios_action_more_pip_auto');
  static const Key moreSignalBadgeSwitchKey =
      Key('vibe_ios_action_more_signal_badge');
  static const Key moreShortcutInKbSwitchKey =
      Key('vibe_ios_action_more_shortcut_in_kb');
  static const Key moreShortcutPinnedSwitchKey =
      Key('vibe_ios_action_more_shortcut_pinned');
  static const Key moreGesturesCardKey = Key('vibe_ios_action_more_gestures');

  /// Determines whether the sheet docks as a right-side `360pt` drawer
  /// (landscape phone or iPadOS) vs. a portrait bottom sheet.
  static bool useSideDrawerLayout(Size viewportSize) {
    return viewportSize.width >= kDrawerBreakpointWidth ||
        viewportSize.width > viewportSize.height;
  }

  @override
  State<VibeIosActionSheet> createState() => _VibeIosActionSheetState();
}

class _VibeIosActionSheetState extends State<VibeIosActionSheet> {
  late VibeIosActionSubpage _subpage;
  bool _advancedResolutionExpanded = false;

  @override
  void initState() {
    super.initState();
    _subpage = widget.initialSubpage;
  }

  void _openSubpage(VibeIosActionSubpage next) {
    if (_subpage == next) return;
    setState(() => _subpage = next);
  }

  ThemeData _buildLocalDarkroomTheme(ThemeData base) {
    final darkScheme = const ColorScheme.dark(
      primary: VibeIosActionSheet.kAccentColor,
      onPrimary: VibeIosActionSheet.kAccentOnColor,
      secondary: VibeIosActionSheet.kSwitchTrackOn,
      onSecondary: VibeIosActionSheet.kAccentOnColor,
      error: VibeIosActionSheet.kCoralColor,
      onError: Colors.white,
      surface: VibeIosActionSheet.kSurfaceOpaque,
      onSurface: VibeIosActionSheet.kTextPrimary,
    );
    final nextExtensions = Map<Object, ThemeExtension<dynamic>>.of(
      base.extensions,
    )..[VibeGlassTheme] = VibeGlassTheme.cinema;
    return base.copyWith(
      brightness: Brightness.dark,
      colorScheme: darkScheme,
      canvasColor: VibeIosActionSheet.kSurfaceOpaque,
      cardColor: VibeIosActionSheet.kCardColor,
      dividerColor: VibeIosActionSheet.kDividerColor,
      sliderTheme: base.sliderTheme.copyWith(
        activeTrackColor: VibeIosActionSheet.kAccentColor,
        inactiveTrackColor: VibeIosActionSheet.kDividerColor,
        thumbColor: VibeIosActionSheet.kAccentColor,
        overlayColor: VibeIosActionSheet.kAccentColor.withAlpha(36),
      ),
      extensions: nextExtensions.values,
    );
  }

  String _orientationShortLabel(VibeStrings l10n) {
    switch (widget.orientationLock) {
      case VibeIosOrientationLock.auto:
        return l10n.iosCcOrientationAuto;
      case VibeIosOrientationLock.landscape:
        return l10n.iosCcOrientationLandscape;
      case VibeIosOrientationLock.portrait:
        return l10n.iosCcOrientationPortrait;
    }
  }

  String _formatLiveLinkSummary(VibeStrings l10n) {
    final transport = widget.qualityMonitorModel.hudTransportLabel(l10n);
    final data = widget.qualityMonitorModel.data;
    final rttMs = data.delayMs ??
        (data.delay != null ? int.tryParse(data.delay!.trim()) : null);
    final isDirectRoute = resolveIsDirectRoute(transportLabel: transport);
    final routeLabel = switch (isDirectRoute) {
      true => l10n.iosDiagRouteDirect,
      false => l10n.iosDiagRouteRelay,
      null => '',
    };
    if (routeLabel.isNotEmpty && rttMs != null) {
      return '$routeLabel ${rttMs}ms';
    }
    if (routeLabel.isNotEmpty) return routeLabel;
    if (rttMs != null) return '${rttMs}ms';
    return '-';
  }

  String _displaySummary(VibeStrings l10n) {
    final num = widget.currentDisplayNumber > 0 ? widget.currentDisplayNumber : 1;
    final res = widget.currentResolutionLabel.trim();
    if (res.isNotEmpty) {
      return l10n.iosActionSummaryDisplayNative(num, res);
    }
    return l10n.iosActionSummaryDisplayNumberOnly(num);
  }

  String _peripheralsSummary(VibeStrings l10n) {
    if (widget.externalPeripherals.hasAnyPeripheral) {
      return widget.externalPeripherals.hasExternalMouse
          ? l10n.iosExternalInputBadge
          : l10n.iosExternalKeyboardOnlyBadge;
    }
    return widget.clipboardSyncEnabled
        ? l10n.iosActionSummaryClipboardOn
        : l10n.iosActionSummaryClipboardOff;
  }

  String _subpageTitle(VibeStrings l10n, VibeIosActionSubpage page) {
    switch (page) {
      case VibeIosActionSubpage.root:
        return l10n.iosBottomActions;
      case VibeIosActionSubpage.quality:
        return l10n.iosActionGroupQuality;
      case VibeIosActionSubpage.display:
        return l10n.iosActionGroupDisplay;
      case VibeIosActionSubpage.peripherals:
        return l10n.iosActionGroupPeripherals;
      case VibeIosActionSubpage.security:
        return l10n.iosActionGroupSecurity;
      case VibeIosActionSubpage.tools:
        return l10n.iosActionGroupTools;
      case VibeIosActionSubpage.more:
        return l10n.iosActionGroupMore;
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = VibeL10n.of(context);
    final screenSize = MediaQuery.sizeOf(context);
    final viewPadding = MediaQuery.paddingOf(context);
    final isSideDrawer = VibeIosActionSheet.useSideDrawerLayout(screenSize);
    final darkTheme = _buildLocalDarkroomTheme(Theme.of(context));

    return Theme(
      data: darkTheme,
      child: LayoutBuilder(
        builder: (context, constraints) {
          final availWidth = constraints.maxWidth.isFinite
              ? constraints.maxWidth
              : screenSize.width;
          final availHeight = constraints.maxHeight.isFinite
              ? constraints.maxHeight
              : screenSize.height;

          final double panelWidth;
          final BoxConstraints panelConstraints;
          final BorderRadius panelRadius;
          final Border panelBorder;

          if (isSideDrawer) {
            final safeRight = viewPadding.right;
            final safeTop = viewPadding.top;
            final usableWidth = math.max(240.0, availWidth - safeRight);
            final usableHeight = math.max(200.0, availHeight - safeTop);
            panelWidth = math.min(
              VibeIosActionSheet.kSideDrawerWidth,
              usableWidth,
            );
            panelConstraints = BoxConstraints(
              minHeight: usableHeight,
              maxHeight: usableHeight,
            );
            panelRadius = const BorderRadius.horizontal(
              left: Radius.circular(18),
            );
            panelBorder = const Border(
              left: BorderSide(
                color: VibeIosActionSheet.kDividerColor,
                width: 0.75,
              ),
              top: BorderSide(
                color: VibeIosActionSheet.kDividerColor,
                width: 0.5,
              ),
              bottom: BorderSide(
                color: VibeIosActionSheet.kDividerColor,
                width: 0.5,
              ),
            );
          } else {
            panelWidth = double.infinity;
            final maxSheetHeight = math.min(
              screenSize.height * 0.56,
              availHeight,
            );
            panelConstraints = BoxConstraints(
              maxHeight: math.max(220.0, maxSheetHeight),
            );
            panelRadius = const BorderRadius.vertical(
              top: Radius.circular(18),
            );
            panelBorder = const Border(
              top: BorderSide(
                color: VibeIosActionSheet.kDividerColor,
                width: 0.5,
              ),
            );
          }

          final panel = Container(
            key: VibeIosActionSheet.sheetKey,
            width: panelWidth,
            constraints: panelConstraints,
            decoration: BoxDecoration(
              color: VibeIosActionSheet.kSurfaceColor,
              borderRadius: panelRadius,
              border: panelBorder,
              boxShadow: const [
                BoxShadow(
                  color: Color.fromRGBO(0, 0, 0, 0.45),
                  blurRadius: 24,
                  offset: Offset(0, -4),
                ),
              ],
            ),
            child: ClipRRect(
              borderRadius: panelRadius,
              child: Material(
                color: Colors.transparent,
                child: Column(
                  mainAxisSize:
                      isSideDrawer ? MainAxisSize.max : MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (!isSideDrawer) _buildGrabber(),
                    if (_subpage != VibeIosActionSubpage.root)
                      _buildSubpageHeader(l10n, isSideDrawer: isSideDrawer),
                    if (isSideDrawer)
                      Expanded(
                        child: _buildAnimatedBody(l10n, isSideDrawer),
                      )
                    else
                      Flexible(
                        child: _buildAnimatedBody(l10n, isSideDrawer),
                      ),
                  ],
                ),
              ),
            ),
          );

          final Widget measuredPanel = widget.panelKey == null
              ? SizeChangedLayoutNotifier(child: panel)
              : KeyedSubtree(
                  key: widget.panelKey,
                  child: SizeChangedLayoutNotifier(child: panel),
                );

          if (isSideDrawer) {
            return Align(
              alignment: Alignment.centerRight,
              child: Padding(
                padding: EdgeInsets.only(
                  top: viewPadding.top,
                  right: viewPadding.right,
                ),
                child: measuredPanel,
              ),
            );
          }
          return Align(
            alignment: Alignment.bottomCenter,
            child: measuredPanel,
          );
        },
      ),
    );
  }

  Widget _buildGrabber() {
    return Padding(
      padding: const EdgeInsets.only(top: 8, bottom: 4),
      child: Center(
        child: Container(
          width: 36,
          height: 4,
          decoration: BoxDecoration(
            color: const Color(0xFF4B5263),
            borderRadius: BorderRadius.circular(999),
          ),
        ),
      ),
    );
  }

  Widget _buildSubpageHeader(
    VibeStrings l10n, {
    required bool isSideDrawer,
  }) {
    final topPad = isSideDrawer ? 4.0 : 0.0;
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Padding(
          padding: EdgeInsets.fromLTRB(4, topPad, 4, 2),
          child: Row(
            children: [
              Tooltip(
                message: l10n.iosActionBackTooltip,
                child: InkWell(
                  key: VibeIosActionSheet.backButtonKey,
                  onTap: () => _openSubpage(VibeIosActionSubpage.root),
                  borderRadius: BorderRadius.circular(999),
                  child: const SizedBox(
                    width: 44,
                    height: 44,
                    child: Center(
                      child: Icon(
                        Icons.chevron_left_rounded,
                        size: 26,
                        color: VibeIosActionSheet.kTextPrimary,
                      ),
                    ),
                  ),
                ),
              ),
              Expanded(
                child: Text(
                  _subpageTitle(l10n, _subpage),
                  textAlign: TextAlign.center,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 15,
                    fontWeight: FontWeight.w700,
                    color: VibeIosActionSheet.kTextPrimary,
                  ),
                ),
              ),
              Tooltip(
                message: l10n.iosActionCloseTooltip,
                child: InkWell(
                  key: VibeIosActionSheet.closeButtonKey,
                  onTap: widget.onClose,
                  borderRadius: BorderRadius.circular(999),
                  child: const SizedBox(
                    width: 44,
                    height: 44,
                    child: Center(
                      child: Icon(
                        Icons.close_rounded,
                        size: 20,
                        color: VibeIosActionSheet.kTextSecondary,
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
        const Divider(
          height: 0.5,
          thickness: 0.5,
          color: VibeIosActionSheet.kDividerColor,
        ),
      ],
    );
  }

  Widget _buildAnimatedBody(VibeStrings l10n, bool isSideDrawer) {
    return AnimatedSwitcher(
      duration: const Duration(milliseconds: 160),
      switchInCurve: Curves.easeOutCubic,
      switchOutCurve: Curves.easeInCubic,
      child: KeyedSubtree(
        key: ValueKey<VibeIosActionSubpage>(_subpage),
        child: _buildSubpageContent(l10n, isSideDrawer),
      ),
    );
  }

  Widget _buildSubpageContent(VibeStrings l10n, bool isSideDrawer) {
    const padding = EdgeInsets.fromLTRB(14, 10, 14, 16);

    switch (_subpage) {
      case VibeIosActionSubpage.root:
        return SingleChildScrollView(
          padding: padding,
          child: _buildRootContent(l10n, isSideDrawer: isSideDrawer),
        );
      case VibeIosActionSubpage.quality:
        return SingleChildScrollView(
          padding: padding,
          child: _buildQualitySubpage(l10n),
        );
      case VibeIosActionSubpage.display:
        return SingleChildScrollView(
          padding: padding,
          child: _buildDisplaySubpage(l10n),
        );
      case VibeIosActionSubpage.peripherals:
        return SingleChildScrollView(
          padding: padding,
          child: _buildPeripheralsSubpage(l10n),
        );
      case VibeIosActionSubpage.security:
        return SingleChildScrollView(
          padding: padding,
          child: _buildSecuritySubpage(l10n),
        );
      case VibeIosActionSubpage.tools:
        return SingleChildScrollView(
          padding: padding,
          child: _buildToolsSubpage(l10n),
        );
      case VibeIosActionSubpage.more:
        return SingleChildScrollView(
          padding: padding,
          child: _buildMoreSubpage(l10n),
        );
    }
  }

  // ---------------------------------------------------------------------------
  // Root Panel (`P09` & `P12`)
  // ---------------------------------------------------------------------------

  Widget _buildRootContent(VibeStrings l10n, {required bool isSideDrawer}) {
    final showPrivacyBanner =
        widget.privacyModeActive || widget.privacyModeAvailable;
    final hasExt = widget.externalPeripherals.hasAnyPeripheral;
    final showStatusRow = showPrivacyBanner || hasExt;

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (isSideDrawer) ...[
          Row(
            children: [
              Expanded(
                child: Text(
                  l10n.iosBottomActions,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 15,
                    fontWeight: FontWeight.w700,
                    color: VibeIosActionSheet.kTextPrimary,
                  ),
                ),
              ),
              Tooltip(
                message: l10n.iosActionCloseTooltip,
                child: InkWell(
                  key: VibeIosActionSheet.closeButtonKey,
                  onTap: widget.onClose,
                  borderRadius: BorderRadius.circular(999),
                  child: const SizedBox(
                    width: 44,
                    height: 44,
                    child: Center(
                      child: Icon(
                        Icons.close_rounded,
                        size: 20,
                        color: VibeIosActionSheet.kTextSecondary,
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
        ],

        // 1. Conditional top status banner (privacy shield + external peripheral)
        if (showStatusRow) ...[
          _buildStatusBanner(
            l10n,
            showPrivacyBanner: showPrivacyBanner,
            hasExternalPeripherals: hasExt,
          ),
          const SizedBox(height: 10),
        ],

        // 2. Horizontal quick tiles strip
        _buildQuickTilesRow(l10n),
        const SizedBox(height: 14),

        // 3. Direct "操作" controls section (zero game key mapping)
        Padding(
          padding: const EdgeInsets.only(left: 2, bottom: 7),
          child: Text(
            l10n.iosActionControlsSectionTitle,
            style: const TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w600,
              color: VibeIosActionSheet.kTextSecondary,
            ),
          ),
        ),
        _buildTouchModeSegmented(l10n),
        if (widget.touchMode == VibeIosTouchMode.trackpad) ...[
          const SizedBox(height: 8),
          _buildPointerControlsCard(l10n),
        ],
        const SizedBox(height: 14),

        // 4. 6 Grouped category rows
        _buildCategoriesCard(l10n),
      ],
    );
  }

  Widget _buildStatusBanner(
    VibeStrings l10n, {
    required bool showPrivacyBanner,
    required bool hasExternalPeripherals,
  }) {
    final privacyOn = widget.privacyModeActive;
    final bannerColor = privacyOn
        ? VibeIosActionSheet.kEmeraldColor
        : VibeIosActionSheet.kAmberColor;
    final extText = widget.externalPeripherals.hasExternalMouse
        ? l10n.iosExternalInputBadge
        : l10n.iosExternalKeyboardOnlyBadge;

    final inner = Container(
      constraints: const BoxConstraints(minHeight: 34),
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
      decoration: BoxDecoration(
        color: showPrivacyBanner
            ? bannerColor.withAlpha(24)
            : VibeIosActionSheet.kEmeraldColor.withAlpha(22),
        borderRadius: BorderRadius.circular(11),
        border: Border.all(
          color: (showPrivacyBanner
                  ? bannerColor
                  : VibeIosActionSheet.kEmeraldColor)
              .withAlpha(90),
          width: 0.75,
        ),
      ),
      child: Row(
        children: [
          if (showPrivacyBanner) ...[
            Icon(
              privacyOn
                  ? Icons.verified_user_rounded
                  : Icons.gpp_maybe_rounded,
              size: 16,
              color: bannerColor,
            ),
            const SizedBox(width: 7),
            Expanded(
              child: Text(
                privacyOn
                    ? l10n.iosActionBannerPrivacyOn
                    : l10n.iosActionBannerPrivacyOff,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                  color: bannerColor,
                ),
              ),
            ),
          ],
          if (hasExternalPeripherals) ...[
            if (showPrivacyBanner) const SizedBox(width: 6),
            Container(
              key: VibeIosActionSheet.externalBadgeKey,
              padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
              decoration: BoxDecoration(
                color: VibeIosActionSheet.kEmeraldColor.withAlpha(32),
                borderRadius: BorderRadius.circular(999),
                border: Border.all(
                  color: VibeIosActionSheet.kEmeraldColor.withAlpha(110),
                  width: 0.6,
                ),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Icon(
                    Icons.keyboard_rounded,
                    size: 11,
                    color: VibeIosActionSheet.kEmeraldColor,
                  ),
                  const SizedBox(width: 4),
                  Text(
                    extText,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: 10.5,
                      fontWeight: FontWeight.w700,
                      color: VibeIosActionSheet.kEmeraldColor,
                    ),
                  ),
                ],
              ),
            ),
            if (!showPrivacyBanner) const Spacer(),
          ],
          if (showPrivacyBanner) ...[
            const SizedBox(width: 2),
            Icon(
              Icons.chevron_right_rounded,
              size: 16,
              color: bannerColor,
            ),
          ],
        ],
      ),
    );

    if (!showPrivacyBanner) {
      return SizedBox(
        key: VibeIosActionSheet.statusBannerKey,
        child: inner,
      );
    }

    return ConstrainedBox(
      constraints: const BoxConstraints(minHeight: 44),
      child: InkWell(
        key: VibeIosActionSheet.statusBannerKey,
        onTap: () => _openSubpage(VibeIosActionSubpage.security),
        borderRadius: BorderRadius.circular(11),
        child: Center(
          child: inner,
        ),
      ),
    );
  }

  Widget _buildQuickTilesRow(VibeStrings l10n) {
    final soundActive = !widget.remoteMuted;
    final tiles = <Widget>[
      _QuickTile(
        key: VibeIosActionSheet.tileExitKey,
        icon: Icons.power_settings_new_rounded,
        label: l10n.iosActionTileExit,
        iconColor: VibeIosActionSheet.kCoralColor,
        active: false,
        onTap: widget.onExitRemote,
      ),
      _QuickTile(
        key: VibeIosActionSheet.tileRotateKey,
        icon: Icons.screen_rotation_rounded,
        label: l10n.iosActionTileRotate,
        subLabel: _orientationShortLabel(l10n),
        active: widget.orientationLock != VibeIosOrientationLock.auto,
        onTap: widget.onCycleOrientationLock,
      ),
      _QuickTile(
        key: VibeIosActionSheet.tileSoundKey,
        icon: soundActive
            ? Icons.volume_up_rounded
            : Icons.volume_off_rounded,
        label: l10n.iosActionTileSound,
        active: soundActive,
        onTap: () => widget.onToggleRemoteMuted(!widget.remoteMuted),
      ),
      _QuickTile(
        key: VibeIosActionSheet.tileViewOnlyKey,
        icon: Icons.visibility_rounded,
        label: l10n.iosActionTileViewOnly,
        active: widget.viewOnly,
        onTap: widget.onToggleViewOnly,
      ),
      _QuickTile(
        key: VibeIosActionSheet.tilePipKey,
        icon: Icons.picture_in_picture_alt_rounded,
        label: l10n.iosActionTilePip,
        active: widget.pipActive,
        onTap: widget.onTapPip,
      ),
      _QuickTile(
        key: VibeIosActionSheet.tileShortcutStripKey,
        icon: Icons.push_pin_rounded,
        label: l10n.iosActionTileShortcutStrip,
        active: widget.shortcutStripPinned,
        onTap: widget.onToggleShortcutStripPinned,
      ),
      _QuickTile(
        key: VibeIosActionSheet.tileShowDesktopKey,
        icon: Icons.desktop_mac_rounded,
        label: l10n.iosBottomShowDesktop,
        active: false,
        onTap: () => widget.onTapShowDesktop?.call(),
      ),
      if (widget.canCreateVirtualDisplay)
        _QuickTile(
          key: VibeIosActionSheet.tileVirtualDisplayKey,
          icon: Icons.desktop_mac_rounded,
          label: l10n.iosActionTileVirtualDisplay,
          active: false,
          onTap: () {
            if (widget.onOpenVirtualDisplay != null) {
              widget.onOpenVirtualDisplay!();
            } else {
              _openSubpage(VibeIosActionSubpage.display);
            }
          },
        ),
    ];

    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      physics: const BouncingScrollPhysics(),
      child: Row(
        children: [
          for (var i = 0; i < tiles.length; i++) ...[
            if (i > 0) const SizedBox(width: 10),
            tiles[i],
          ],
        ],
      ),
    );
  }

  Widget _buildTouchModeSegmented(VibeStrings l10n) {
    final isDirect = widget.touchMode == VibeIosTouchMode.direct;
    return Container(
      height: 46,
      padding: const EdgeInsets.all(3),
      decoration: BoxDecoration(
        color: VibeIosActionSheet.kCardColor,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(
          color: VibeIosActionSheet.kDividerColor,
          width: 0.5,
        ),
      ),
      child: Row(
        children: [
          Expanded(
            child: _TouchSegmentOption(
              key: VibeIosActionSheet.touchDirectKey,
              icon: Icons.touch_app_rounded,
              label: l10n.iosActionTouchDirect,
              selected: isDirect,
              onTap: () => widget.onSelectTouchMode(VibeIosTouchMode.direct),
            ),
          ),
          const SizedBox(width: 3),
          Expanded(
            child: _TouchSegmentOption(
              key: VibeIosActionSheet.touchPointerKey,
              icon: Icons.mouse_rounded,
              label: l10n.iosActionTouchPointer,
              selected: !isDirect,
              onTap: () => widget.onSelectTouchMode(VibeIosTouchMode.trackpad),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildPointerControlsCard(VibeStrings l10n) {
    final sensitivity = widget.pointerSensitivity.clamp(0.5, 2.0);
    return _DarkCard(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _DarkSwitchRow(
            title: l10n.iosActionShowMouseButtonsTitle,
            subtitle: l10n.iosActionShowMouseButtonsSubtitle,
            value: widget.showMouseButtons,
            switchKey: VibeIosActionSheet.showMouseButtonsSwitchKey,
            onChanged: widget.onToggleShowMouseButtons,
          ),
          const Divider(
            height: 8,
            thickness: 0.5,
            color: VibeIosActionSheet.kDividerColor,
          ),
          Padding(
            padding: const EdgeInsets.only(top: 4),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    l10n.iosActionPointerSensitivityTitle,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                      color: VibeIosActionSheet.kTextPrimary,
                    ),
                  ),
                ),
                Text(
                  '${sensitivity.toStringAsFixed(1)}×',
                  style: const TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w700,
                    fontFeatures: [FontFeature.tabularFigures()],
                    color: VibeIosActionSheet.kAccentColor,
                  ),
                ),
              ],
            ),
          ),
          Slider(
            key: VibeIosActionSheet.pointerSensitivitySliderKey,
            value: sensitivity,
            min: 0.5,
            max: 2.0,
            divisions: 15,
            onChanged: (v) {
              final rounded = (v * 10).round() / 10.0;
              widget.onPointerSensitivityChanged(rounded.clamp(0.5, 2.0));
            },
          ),
          const Divider(
            height: 8,
            thickness: 0.5,
            color: VibeIosActionSheet.kDividerColor,
          ),
          Padding(
            padding: const EdgeInsets.only(top: 4, bottom: 8),
            child: Text(
              l10n.iosActionCursorSizeTitle,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w600,
                color: VibeIosActionSheet.kTextPrimary,
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.only(bottom: 4),
            child: Row(
              children: [
                Expanded(
                  child: _DarkSegmentButton(
                    key: VibeIosActionSheet.cursorSizeSmallKey,
                    label: l10n.iosActionCursorSizeSmall,
                    selected:
                        widget.cursorSize == VibeIosCursorSizePreset.small,
                    onTap: () => widget.onSelectCursorSize
                        ?.call(VibeIosCursorSizePreset.small),
                  ),
                ),
                const SizedBox(width: 6),
                Expanded(
                  child: _DarkSegmentButton(
                    key: VibeIosActionSheet.cursorSizeMediumKey,
                    label: l10n.iosActionCursorSizeMedium,
                    selected:
                        widget.cursorSize == VibeIosCursorSizePreset.medium,
                    onTap: () => widget.onSelectCursorSize
                        ?.call(VibeIosCursorSizePreset.medium),
                  ),
                ),
                const SizedBox(width: 6),
                Expanded(
                  child: _DarkSegmentButton(
                    key: VibeIosActionSheet.cursorSizeLargeKey,
                    label: l10n.iosActionCursorSizeLarge,
                    selected:
                        widget.cursorSize == VibeIosCursorSizePreset.large,
                    onTap: () => widget.onSelectCursorSize
                        ?.call(VibeIosCursorSizePreset.large),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildCategoriesCard(VibeStrings l10n) {
    final privacyOn = widget.privacyModeActive;
    final rows = <Widget>[
      _CategoryRow(
        key: VibeIosActionSheet.groupQualityKey,
        icon: Icons.hd_outlined,
        iconColor: VibeIosActionSheet.kTextPrimary,
        title: l10n.iosActionGroupQuality,
        summary:
            '${widget.qualityPreset.localizedShortTitle(l10n)} · ${widget.targetFps.localizedShortTitle(l10n)}',
        onTap: () => _openSubpage(VibeIosActionSubpage.quality),
      ),
      _CategoryRow(
        key: VibeIosActionSheet.groupDisplayKey,
        icon: Icons.monitor_outlined,
        iconColor: VibeIosActionSheet.kTextPrimary,
        title: l10n.iosActionGroupDisplay,
        summary: _displaySummary(l10n),
        onTap: () => _openSubpage(VibeIosActionSubpage.display),
      ),
      _CategoryRow(
        key: VibeIosActionSheet.groupPeripheralsKey,
        icon: Icons.usb_outlined,
        iconColor: VibeIosActionSheet.kTextPrimary,
        title: l10n.iosActionGroupPeripherals,
        summary: _peripheralsSummary(l10n),
        onTap: () => _openSubpage(VibeIosActionSubpage.peripherals),
      ),
      _CategoryRow(
        key: VibeIosActionSheet.groupSecurityKey,
        icon: privacyOn
            ? Icons.verified_user_outlined
            : Icons.gpp_maybe_outlined,
        iconColor: privacyOn
            ? VibeIosActionSheet.kEmeraldColor
            : VibeIosActionSheet.kAmberColor,
        title: l10n.iosActionGroupSecurity,
        summary: privacyOn
            ? l10n.iosActionSummaryPrivacyOn
            : l10n.iosActionSummaryPrivacyOff,
        summaryColor: privacyOn
            ? VibeIosActionSheet.kEmeraldColor
            : VibeIosActionSheet.kAmberColor,
        onTap: () => _openSubpage(VibeIosActionSubpage.security),
      ),
      _CategoryRow(
        key: VibeIosActionSheet.groupToolsKey,
        icon: Icons.view_in_ar_outlined,
        iconColor: VibeIosActionSheet.kTextPrimary,
        title: l10n.iosActionGroupTools,
        summary: l10n.iosActionSummaryTools,
        onTap: () => _openSubpage(VibeIosActionSubpage.tools),
      ),
      ListenableBuilder(
        listenable: widget.qualityMonitorModel,
        builder: (context, _) => _CategoryRow(
          key: VibeIosActionSheet.groupMoreKey,
          icon: Icons.grid_view_outlined,
          iconColor: VibeIosActionSheet.kTextPrimary,
          title: l10n.iosActionGroupMore,
          summary: _formatLiveLinkSummary(l10n),
          onTap: () => _openSubpage(VibeIosActionSubpage.more),
        ),
      ),
    ];

    return _DarkCard(
      padding: EdgeInsets.zero,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (var i = 0; i < rows.length; i++) ...[
            if (i > 0)
              const Divider(
                height: 0.5,
                thickness: 0.5,
                indent: 46,
                color: VibeIosActionSheet.kDividerColor,
              ),
            rows[i],
          ],
        ],
      ),
    );
  }

  // ---------------------------------------------------------------------------
  // Subpage 1: Quality (`画质`)
  // ---------------------------------------------------------------------------

  Widget _buildQualitySubpage(VibeStrings l10n) {
    final promotionEligible = isVibePromotion120FpsEligibleClientSide(
      preset: widget.qualityPreset,
      nativeMetalCanvasEnabled: true,
    );

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _DarkCard(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Expanded(
                    child: _DarkSegmentButton(
                      key: VibeIosActionSheet.presetBalancedKey,
                      label:
                          VibeQualityPreset.balanced.localizedShortTitle(l10n),
                      selected:
                          widget.qualityPreset == VibeQualityPreset.balanced,
                      onTap: () => widget
                          .onSelectQualityPreset(VibeQualityPreset.balanced),
                    ),
                  ),
                  const SizedBox(width: 6),
                  Expanded(
                    child: _DarkSegmentButton(
                      key: VibeIosActionSheet.presetCodeClarityKey,
                      label: VibeQualityPreset.codeClarity
                          .localizedShortTitle(l10n),
                      selected:
                          widget.qualityPreset == VibeQualityPreset.codeClarity,
                      onTap: () => widget
                          .onSelectQualityPreset(VibeQualityPreset.codeClarity),
                    ),
                  ),
                  const SizedBox(width: 6),
                  Expanded(
                    child: _DarkSegmentButton(
                      key: VibeIosActionSheet.presetLowBandwidthKey,
                      label: VibeQualityPreset.lowBandwidth
                          .localizedShortTitle(l10n),
                      selected: widget.qualityPreset ==
                          VibeQualityPreset.lowBandwidth,
                      onTap: () => widget.onSelectQualityPreset(
                        VibeQualityPreset.lowBandwidth,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 6),
              Text(
                switch (widget.qualityPreset) {
                  VibeQualityPreset.balanced =>
                    l10n.iosQualityPresetBalancedSubtitle,
                  VibeQualityPreset.codeClarity =>
                    l10n.iosQualityPresetCodeSubtitle,
                  VibeQualityPreset.lowBandwidth =>
                    l10n.iosQualityPresetLowSubtitle,
                },
                style: const TextStyle(
                  fontSize: 11.5,
                  color: VibeIosActionSheet.kTextSecondary,
                ),
              ),
              const Divider(
                height: 20,
                thickness: 0.5,
                color: VibeIosActionSheet.kDividerColor,
              ),
              Row(
                children: [
                  Expanded(
                    child: Text(
                      l10n.qualityBitrateCeiling,
                      style: const TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                        color: VibeIosActionSheet.kTextPrimary,
                      ),
                    ),
                  ),
                  Text(
                    '${widget.maxBitrateMbps} Mbps',
                    style: const TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w700,
                      fontFeatures: [FontFeature.tabularFigures()],
                      color: VibeIosActionSheet.kAccentColor,
                    ),
                  ),
                ],
              ),
              Slider(
                key: VibeIosActionSheet.bitrateSliderKey,
                value: clampVibeBitrateMbps(widget.maxBitrateMbps).toDouble(),
                min: kVibeMinBitrateMbps.toDouble(),
                max: kVibeMaxBitrateMbps.toDouble(),
                divisions: kVibeMaxBitrateMbps - kVibeMinBitrateMbps,
                onChanged: (v) => widget.onBitrateChanged(v.round()),
              ),
              ListenableBuilder(
                listenable: widget.qualityMonitorModel,
                builder: (context, _) {
                  final bytes = widget.qualityMonitorModel.data.totalBytes;
                  return Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 8,
                    ),
                    decoration: BoxDecoration(
                      color: VibeIosActionSheet.kTileColor,
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(
                        color: VibeIosActionSheet.kDividerColor,
                        width: 0.5,
                      ),
                    ),
                    child: Row(
                      children: [
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                l10n.qualitySessionTraffic,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                  fontSize: 10.5,
                                  color: VibeIosActionSheet.kTextSecondary,
                                ),
                              ),
                              Text(
                                formatTrafficBytes(bytes),
                                style: const TextStyle(
                                  fontSize: 12.5,
                                  fontWeight: FontWeight.w700,
                                  fontFeatures: [FontFeature.tabularFigures()],
                                  color: VibeIosActionSheet.kTextPrimary,
                                ),
                              ),
                            ],
                          ),
                        ),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.end,
                            children: [
                              Text(
                                l10n.qualityEstMax,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                  fontSize: 10.5,
                                  color: VibeIosActionSheet.kTextSecondary,
                                ),
                              ),
                              Text(
                                formatHourlyTrafficEstimate(
                                  widget.maxBitrateMbps,
                                  l10n,
                                ),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                  fontSize: 11.5,
                                  fontWeight: FontWeight.w600,
                                  fontFeatures: [FontFeature.tabularFigures()],
                                  color: VibeIosActionSheet.kTextSecondary,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  );
                },
              ),
            ],
          ),
        ),
        const SizedBox(height: 10),
        _DarkCard(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      l10n.qualityTargetFpsTitle,
                      style: const TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                        color: VibeIosActionSheet.kTextPrimary,
                      ),
                    ),
                  ),
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 7,
                      vertical: 2,
                    ),
                    decoration: BoxDecoration(
                      color: VibeIosActionSheet.kAccentColor.withAlpha(38),
                      borderRadius: BorderRadius.circular(999),
                    ),
                    child: Text(
                      l10n.qualityTargetFpsPromotionBadge,
                      style: const TextStyle(
                        fontSize: 10,
                        fontWeight: FontWeight.w700,
                        color: VibeIosActionSheet.kAccentColor,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              Row(
                children: [
                  Expanded(
                    child: _DarkSegmentButton(
                      key: VibeIosActionSheet.fps30Key,
                      label: VibeTargetFps.fps30.localizedShortTitle(l10n),
                      selected: widget.targetFps == VibeTargetFps.fps30,
                      onTap: () => widget.onSelectTargetFps(VibeTargetFps.fps30),
                    ),
                  ),
                  const SizedBox(width: 6),
                  Expanded(
                    child: _DarkSegmentButton(
                      key: VibeIosActionSheet.fps60Key,
                      label: VibeTargetFps.fps60.localizedShortTitle(l10n),
                      selected: widget.targetFps == VibeTargetFps.fps60,
                      onTap: () => widget.onSelectTargetFps(VibeTargetFps.fps60),
                    ),
                  ),
                  const SizedBox(width: 6),
                  Expanded(
                    child: _DarkSegmentButton(
                      key: VibeIosActionSheet.fps120Key,
                      label: VibeTargetFps.fps120.localizedShortTitle(l10n),
                      selected: widget.targetFps == VibeTargetFps.fps120,
                      onTap: () =>
                          widget.onSelectTargetFps(VibeTargetFps.fps120),
                    ),
                  ),
                ],
              ),
              if (widget.targetFps == VibeTargetFps.fps120) ...[
                const SizedBox(height: 6),
                Text(
                  promotionEligible
                      ? l10n.iosQualityFps120Hint
                      : l10n.iosQualityFps120CodeClarityHint,
                  style: TextStyle(
                    fontSize: 11,
                    color: promotionEligible
                        ? VibeIosActionSheet.kTextSecondary
                        : VibeIosActionSheet.kAmberColor,
                  ),
                ),
              ],
              if (widget.isRetinaSupported) ...[
                const Divider(
                  height: 20,
                  thickness: 0.5,
                  color: VibeIosActionSheet.kDividerColor,
                ),
                Column(
                  key: VibeIosActionSheet.retinaSectionKey,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Text(
                      l10n.qualityRetinaCaptureTitle,
                      style: const TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                        color: VibeIosActionSheet.kTextPrimary,
                      ),
                    ),
                    const SizedBox(height: 8),
                    Row(
                      children: [
                        for (var i = 0;
                            i < VibeRetinaCaptureMode.values.length;
                            i++) ...[
                          if (i > 0) const SizedBox(width: 6),
                          Expanded(
                            child: _DarkSegmentButton(
                              label: VibeRetinaCaptureMode.values[i]
                                  .localizedShortTitle(l10n),
                              selected: widget.retinaCaptureMode ==
                                  VibeRetinaCaptureMode.values[i],
                              onTap: () => widget.onSelectRetinaCaptureMode(
                                VibeRetinaCaptureMode.values[i],
                              ),
                            ),
                          ),
                        ],
                      ],
                    ),
                    const SizedBox(height: 5),
                    Text(
                      widget.retinaCaptureMode.localizedHint(l10n),
                      style: const TextStyle(
                        fontSize: 11,
                        color: VibeIosActionSheet.kTextSecondary,
                      ),
                    ),
                  ],
                ),
              ],
            ],
          ),
        ),
      ],
    );
  }

  // ---------------------------------------------------------------------------
  // Subpage 2: Display (`屏幕`)
  // ---------------------------------------------------------------------------

  Widget _buildDisplaySubpage(VibeStrings l10n) {
    final manualVirtuals = widget.virtualDisplays
        .where((v) => !v.headless)
        .toList(growable: false);
    final showVirtualSection =
        widget.canCreateVirtualDisplay || manualVirtuals.isNotEmpty;
    final limitReached = manualVirtuals.length >= widget.virtualDisplayMaxCount;
    final canRestore = widget.originalResolution != null &&
        widget.onRestoreOriginalResolution != null &&
        formatResolutionLabel(
              widget.originalResolution!.width,
              widget.originalResolution!.height,
            ) !=
            widget.currentResolutionLabel;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // 1. Read-only Native Resolution Declaration Card (NO auto-change toggle)
        Container(
          key: VibeIosActionSheet.nativeResolutionCardKey,
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            color: VibeIosActionSheet.kEmeraldColor.withAlpha(20),
            borderRadius: BorderRadius.circular(14),
            border: Border.all(
              color: VibeIosActionSheet.kEmeraldColor.withAlpha(90),
              width: 0.75,
            ),
          ),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Padding(
                padding: EdgeInsets.only(top: 1),
                child: Icon(
                  Icons.verified_user_outlined,
                  size: 18,
                  color: VibeIosActionSheet.kEmeraldColor,
                ),
              ),
              const SizedBox(width: 9),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      l10n.iosActionDisplayNativeTitle,
                      style: const TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w700,
                        color: VibeIosActionSheet.kTextPrimary,
                      ),
                    ),
                    const SizedBox(height: 3),
                    Text(
                      l10n.iosActionDisplayNativeSubtitle,
                      style: const TextStyle(
                        fontSize: 11.5,
                        color: VibeIosActionSheet.kTextSecondary,
                      ),
                    ),
                    if (widget.currentResolutionLabel.isNotEmpty) ...[
                      const SizedBox(height: 6),
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 8,
                          vertical: 3,
                        ),
                        decoration: BoxDecoration(
                          color: VibeIosActionSheet.kCardColor,
                          borderRadius: BorderRadius.circular(999),
                          border: Border.all(
                            color: VibeIosActionSheet.kDividerColor,
                          ),
                        ),
                        child: Text(
                          l10n.ccHiDpiCurrent(widget.currentResolutionLabel),
                          style: const TextStyle(
                            fontSize: 11,
                            fontWeight: FontWeight.w600,
                            fontFeatures: [FontFeature.tabularFigures()],
                            color: VibeIosActionSheet.kEmeraldColor,
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ],
          ),
        ),

        // 2. Multi-display switch list
        if (widget.displays.isNotEmpty) ...[
          const SizedBox(height: 12),
          _SectionLabel(l10n.iosActionDisplaySwitchSection),
          const SizedBox(height: 6),
          _DarkCard(
            padding: EdgeInsets.zero,
            child: Column(
              children: [
                for (var i = 0; i < widget.displays.length; i++) ...[
                  if (i > 0)
                    const Divider(
                      height: 0.5,
                      thickness: 0.5,
                      indent: 42,
                      color: VibeIosActionSheet.kDividerColor,
                    ),
                  _buildDisplayItemRow(l10n, widget.displays[i]),
                ],
              ],
            ),
          ),
        ],

        // 3. Mac Virtual Extended Display Management
        if (showVirtualSection) ...[
          const SizedBox(height: 12),
          _SectionLabel(l10n.iosRemoteVirtualSheetTitle),
          const SizedBox(height: 6),
          _DarkCard(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  l10n.iosRemoteVirtualSheetSubtitle,
                  style: const TextStyle(
                    fontSize: 11.5,
                    color: VibeIosActionSheet.kTextSecondary,
                  ),
                ),
                if (widget.canCreateVirtualDisplay) ...[
                  const SizedBox(height: 10),
                  if (limitReached)
                    Container(
                      padding: const EdgeInsets.all(10),
                      decoration: BoxDecoration(
                        color: VibeIosActionSheet.kAmberColor.withAlpha(24),
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(
                          color: VibeIosActionSheet.kAmberColor.withAlpha(90),
                        ),
                      ),
                      child: Text(
                        l10n.displayVirtualLimitReached(
                          widget.virtualDisplayMaxCount,
                        ),
                        style: const TextStyle(
                          fontSize: 11.5,
                          fontWeight: FontWeight.w600,
                          color: VibeIosActionSheet.kAmberColor,
                        ),
                      ),
                    )
                  else
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        for (final preset in widget.virtualDisplayPresets)
                          _DarkChipButton(
                            key: VibeIosActionSheet.virtualPresetKey(
                              preset.width,
                              preset.height,
                            ),
                            icon: Icons.add_to_queue_rounded,
                            label: preset.isMatchLocal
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
                            highlighted: preset.isMatchLocal,
                            onTap: widget.onCreateVirtualDisplay != null
                                ? () => widget.onCreateVirtualDisplay!(preset)
                                : null,
                          ),
                      ],
                    ),
                ],
                if (manualVirtuals.isNotEmpty) ...[
                  const SizedBox(height: 12),
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          l10n.displayVirtualActiveSection(
                            manualVirtuals.length,
                            widget.virtualDisplayMaxCount,
                          ),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w600,
                            color: VibeIosActionSheet.kTextSecondary,
                          ),
                        ),
                      ),
                      if (manualVirtuals.length > 1 &&
                          widget.onRemoveAllVirtualDisplays != null)
                        InkWell(
                          key: VibeIosActionSheet.virtualRemoveAllKey,
                          onTap: widget.onRemoveAllVirtualDisplays,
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
                                  style: const TextStyle(
                                    fontSize: 11.5,
                                    fontWeight: FontWeight.w600,
                                    color: VibeIosActionSheet.kCoralColor,
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                    ],
                  ),
                  for (final v in manualVirtuals)
                    Padding(
                      padding: const EdgeInsets.only(top: 6),
                      child: Container(
                        padding: const EdgeInsets.fromLTRB(10, 2, 2, 2),
                        decoration: BoxDecoration(
                          color: VibeIosActionSheet.kTileColor,
                          borderRadius: BorderRadius.circular(10),
                          border: Border.all(
                            color: VibeIosActionSheet.kDividerColor,
                            width: 0.5,
                          ),
                        ),
                        child: Row(
                          children: [
                            const Icon(
                              Icons.monitor_rounded,
                              size: 16,
                              color: VibeIosActionSheet.kEmeraldColor,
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
                                style: const TextStyle(
                                  fontSize: 12.5,
                                  fontWeight: FontWeight.w600,
                                  color: VibeIosActionSheet.kTextPrimary,
                                ),
                              ),
                            ),
                            InkWell(
                              key: VibeIosActionSheet.virtualRemoveSlotKey(
                                v.slot,
                              ),
                              onTap: widget.onRemoveVirtualDisplaySlot != null
                                  ? () =>
                                      widget.onRemoveVirtualDisplaySlot!(v.slot)
                                  : null,
                              borderRadius: BorderRadius.circular(999),
                              child: const SizedBox(
                                width: 44,
                                height: 44,
                                child: Center(
                                  child: Icon(
                                    Icons.delete_outline_rounded,
                                    size: 18,
                                    color: VibeIosActionSheet.kCoralColor,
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
        ],

        // 4. Local View Scale
        const SizedBox(height: 12),
        _SectionLabel(l10n.iosActionDisplayLocalScaleSection),
        const SizedBox(height: 6),
        _DarkCard(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Expanded(
                    child: _DarkSegmentButton(
                      key: VibeIosActionSheet.viewStyleAdaptiveKey,
                      label: l10n.ccViewFit,
                      selected: widget.viewStyle != kRemoteViewStyleOriginal,
                      onTap: () => widget.onSelectViewStyle
                          ?.call(kRemoteViewStyleAdaptive),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: _DarkSegmentButton(
                      key: VibeIosActionSheet.viewStyleOriginalKey,
                      label: l10n.ccViewOriginal,
                      selected: widget.viewStyle == kRemoteViewStyleOriginal,
                      onTap: () => widget.onSelectViewStyle
                          ?.call(kRemoteViewStyleOriginal),
                    ),
                  ),
                ],
              ),
              if (widget.onResetZoom != null) ...[
                const SizedBox(height: 8),
                _DarkActionButton(
                  key: VibeIosActionSheet.resetZoomButtonKey,
                  icon: Icons.center_focus_strong_rounded,
                  label: l10n.iosActionDisplayResetZoomBtn,
                  onPressed: widget.onResetZoom,
                ),
              ],
            ],
          ),
        ),

        // 5. Collapsible Advanced Manual Resolution (collapsed by default!)
        const SizedBox(height: 12),
        _DarkCard(
          padding: EdgeInsets.zero,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              InkWell(
                key: VibeIosActionSheet.advancedResolutionToggleKey,
                onTap: () => setState(
                  () => _advancedResolutionExpanded =
                      !_advancedResolutionExpanded,
                ),
                borderRadius: BorderRadius.circular(14),
                child: ConstrainedBox(
                  constraints: const BoxConstraints(minHeight: 48),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 8,
                    ),
                    child: Row(
                      children: [
                        const Icon(
                          Icons.tune_rounded,
                          size: 17,
                          color: VibeIosActionSheet.kTextSecondary,
                        ),
                        const SizedBox(width: 9),
                        Expanded(
                          child: Text(
                            l10n.iosActionDisplayAdvancedTitle,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              fontSize: 13,
                              fontWeight: FontWeight.w600,
                              color: VibeIosActionSheet.kTextPrimary,
                            ),
                          ),
                        ),
                        Icon(
                          _advancedResolutionExpanded
                              ? Icons.expand_less_rounded
                              : Icons.expand_more_rounded,
                          size: 20,
                          color: VibeIosActionSheet.kTextSecondary,
                        ),
                      ],
                    ),
                  ),
                ),
              ),
              if (_advancedResolutionExpanded) ...[
                const Divider(
                  height: 0.5,
                  thickness: 0.5,
                  color: VibeIosActionSheet.kDividerColor,
                ),
                Padding(
                  key: VibeIosActionSheet.advancedResolutionBodyKey,
                  padding: const EdgeInsets.all(12),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Text(
                        l10n.iosActionDisplayAdvancedDisclaimer,
                        style: const TextStyle(
                          fontSize: 11.5,
                          color: VibeIosActionSheet.kAmberColor,
                        ),
                      ),
                      if (widget.quickResolutions.isNotEmpty) ...[
                        const SizedBox(height: 10),
                        Wrap(
                          spacing: 8,
                          runSpacing: 8,
                          children: [
                            for (final res in widget.quickResolutions)
                              _buildManualResolutionChip(l10n, res),
                          ],
                        ),
                      ],
                      if (canRestore) ...[
                        const SizedBox(height: 10),
                        _DarkActionButton(
                          key: VibeIosActionSheet.restoreResolutionButtonKey,
                          icon: Icons.settings_backup_restore_rounded,
                          label: l10n.displayHiDpiRestore(
                            formatResolutionLabel(
                              widget.originalResolution!.width,
                              widget.originalResolution!.height,
                            ),
                          ),
                          onPressed: widget.onRestoreOriginalResolution,
                        ),
                      ],
                    ],
                  ),
                ),
              ],
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildDisplayItemRow(
    VibeStrings l10n,
    VibeIosActionDisplayItem item,
  ) {
    return InkWell(
      key: VibeIosActionSheet.displayItemKey(item.index),
      onTap: widget.onSelectDisplay != null
          ? () => widget.onSelectDisplay!(item.index)
          : null,
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 50),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          child: Row(
            children: [
              Icon(
                item.isVirtual
                    ? Icons.desktop_mac_rounded
                    : Icons.monitor_rounded,
                size: 18,
                color: item.isSelected
                    ? VibeIosActionSheet.kAccentColor
                    : VibeIosActionSheet.kTextSecondary,
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Row(
                      children: [
                        Flexible(
                          child: Text(
                            item.label,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 13,
                              fontWeight: FontWeight.w600,
                              color: item.isSelected
                                  ? VibeIosActionSheet.kAccentColor
                                  : VibeIosActionSheet.kTextPrimary,
                            ),
                          ),
                        ),
                        if (item.isVirtual) ...[
                          const SizedBox(width: 6),
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 6,
                              vertical: 1.5,
                            ),
                            decoration: BoxDecoration(
                              color: VibeIosActionSheet.kEmeraldColor
                                  .withAlpha(32),
                              borderRadius: BorderRadius.circular(999),
                            ),
                            child: Text(
                              l10n.displayVirtualBadge,
                              style: const TextStyle(
                                fontSize: 10,
                                fontWeight: FontWeight.w700,
                                color: VibeIosActionSheet.kEmeraldColor,
                              ),
                            ),
                          ),
                        ],
                      ],
                    ),
                    if (item.resolutionLabel.isNotEmpty)
                      Text(
                        item.resolutionLabel,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 11,
                          fontFeatures: [FontFeature.tabularFigures()],
                          color: VibeIosActionSheet.kTextSecondary,
                        ),
                      ),
                  ],
                ),
              ),
              if (item.isSelected)
                const Icon(
                  Icons.check_circle_rounded,
                  size: 19,
                  color: VibeIosActionSheet.kAccentColor,
                ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildManualResolutionChip(VibeStrings l10n, Resolution res) {
    final label = formatResolutionLabel(res.width, res.height);
    final isCurrent = label == widget.currentResolutionLabel;
    final isBestFit = widget.bestFitResolution != null &&
        widget.bestFitResolution!.width == res.width &&
        widget.bestFitResolution!.height == res.height;

    return _DarkChipButton(
      key: VibeIosActionSheet.quickResolutionKey(res.width, res.height),
      label: isBestFit ? '$label · ${l10n.iosCcHiDpiAutoBestTag}' : label,
      highlighted: isCurrent,
      onTap: widget.onSelectResolution != null
          ? () => widget.onSelectResolution!(res)
          : null,
    );
  }

  // ---------------------------------------------------------------------------
  // Subpage 3: Peripherals (`外设`)
  // ---------------------------------------------------------------------------

  Widget _buildPeripheralsSubpage(VibeStrings l10n) {
    final ext = widget.externalPeripherals;
    final extStatusBody = ext.hasExternalKeyboard && ext.hasExternalMouse
        ? l10n.iosExternalInputStatusBoth
        : ext.hasExternalKeyboard
            ? l10n.iosExternalInputStatusKeyboard
            : ext.hasExternalMouse
                ? l10n.iosExternalInputStatusMouse
                : l10n.iosExternalInputStatusNone;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _DarkCard(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _DarkSwitchRow(
                title: l10n.ccClipboardTitle,
                subtitle: l10n.ccClipboardSubtitle,
                value: widget.clipboardSyncEnabled,
                switchKey: VibeIosActionSheet.clipboardSyncSwitchKey,
                onChanged: widget.onToggleClipboardSync,
              ),
              const Divider(
                height: 14,
                thickness: 0.5,
                color: VibeIosActionSheet.kDividerColor,
              ),
              _DarkSwitchRow(
                title: l10n.iosCcAutoClipboardSyncTitle,
                subtitle: l10n.iosCcAutoClipboardSyncSubtitle,
                value: widget.clipboardSyncEnabled &&
                    widget.autoClipboardSyncEnabled,
                switchKey: VibeIosActionSheet.autoClipboardSyncSwitchKey,
                onChanged: widget.clipboardSyncEnabled
                    ? widget.onToggleAutoClipboardSync
                    : null,
              ),
              const SizedBox(height: 10),
              _DarkActionButton(
                key: VibeIosActionSheet.pasteToRemoteButtonKey,
                icon: Icons.content_paste_go_rounded,
                label: l10n.iosCcPasteToRemoteBtn,
                accentColor: VibeIosActionSheet.kAccentColor,
                onPressed:
                    widget.pasteToRemoteEnabled ? widget.onPasteToRemote : null,
              ),
              const SizedBox(height: 6),
              Text(
                l10n.iosCcPasteToRemoteSubtitle,
                style: const TextStyle(
                  fontSize: 11,
                  color: VibeIosActionSheet.kTextSecondary,
                ),
              ),
              const SizedBox(height: 8),
              _DarkActionButton(
                key: VibeIosActionSheet.syncClipboardOnlyButtonKey,
                icon: Icons.sync_rounded,
                label: l10n.iosCcSyncClipboardOnlyBtn,
                onPressed: widget.pasteToRemoteEnabled &&
                        widget.onSyncClipboardOnly != null
                    ? widget.onSyncClipboardOnly
                    : null,
              ),
              if (widget.showIosClipboardSettingsGuide ?? !isAndroid) ...[
                const SizedBox(height: 10),
                Container(
                  key: VibeIosActionSheet.clipboardSettingsGuideKey,
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: VibeIosActionSheet.kTileColor,
                    borderRadius: BorderRadius.circular(11),
                    border: Border.all(
                      color: VibeIosActionSheet.kDividerColor,
                      width: 0.75,
                    ),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          const Padding(
                            padding: EdgeInsets.only(top: 1),
                            child: Icon(
                              Icons.info_outline_rounded,
                              size: 16,
                              color: VibeIosActionSheet.kAccentColor,
                            ),
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              l10n.iosCcClipboardSettingsTip,
                              style: const TextStyle(
                                fontSize: 11.5,
                                height: 1.35,
                                color: VibeIosActionSheet.kTextSecondary,
                              ),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 8),
                      _DarkActionButton(
                        key: VibeIosActionSheet.openClipboardSettingsButtonKey,
                        icon: Icons.settings_outlined,
                        label: l10n.iosCcClipboardOpenSettingsBtn,
                        onPressed: widget.onOpenAppSettings,
                      ),
                    ],
                  ),
                ),
              ],
            ],
          ),
        ),
        if (widget.showAndroidPeripheralControls ?? isAndroid) ...[
          const SizedBox(height: 10),
          _DarkCard(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _DarkSwitchRow(
                  title: l10n.androidPointerCaptureTitle,
                  subtitle: l10n.androidPointerCaptureSubtitle,
                  value: widget.androidPointerCaptureEnabled,
                  switchKey: VibeIosActionSheet.androidPointerCaptureSwitchKey,
                  onChanged: widget.onToggleAndroidPointerCapture,
                ),
                const Divider(
                  height: 8,
                  thickness: 0.5,
                  color: VibeIosActionSheet.kDividerColor,
                ),
                _DarkSwitchRow(
                  title: l10n.androidPcKeyboardSwapTitle,
                  subtitle: l10n.androidPcKeyboardSwapSubtitle,
                  value: widget.androidPcKeyboardSwapEnabled,
                  switchKey: VibeIosActionSheet.androidPcKeyboardSwapSwitchKey,
                  onChanged: widget.onToggleAndroidPcKeyboardSwap,
                ),
              ],
            ),
          ),
        ],
        const SizedBox(height: 10),
        Container(
          key: VibeIosActionSheet.externalPeripheralsCardKey,
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            color: ext.hasAnyPeripheral
                ? VibeIosActionSheet.kEmeraldColor.withAlpha(22)
                : VibeIosActionSheet.kCardColor,
            borderRadius: BorderRadius.circular(14),
            border: Border.all(
              color: ext.hasAnyPeripheral
                  ? VibeIosActionSheet.kEmeraldColor.withAlpha(95)
                  : VibeIosActionSheet.kDividerColor,
              width: 0.75,
            ),
          ),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(
                ext.hasAnyPeripheral
                    ? Icons.bluetooth_connected_rounded
                    : Icons.keyboard_alt_outlined,
                size: 18,
                color: ext.hasAnyPeripheral
                    ? VibeIosActionSheet.kEmeraldColor
                    : VibeIosActionSheet.kTextSecondary,
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      ext.hasAnyPeripheral
                          ? (ext.hasExternalMouse
                              ? l10n.iosExternalInputBadge
                              : l10n.iosExternalKeyboardOnlyBadge)
                          : l10n.iosCcExternalPeripheralsHintTitle,
                      style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w700,
                        color: ext.hasAnyPeripheral
                            ? VibeIosActionSheet.kEmeraldColor
                            : VibeIosActionSheet.kTextPrimary,
                      ),
                    ),
                    const SizedBox(height: 3),
                    Text(
                      extStatusBody,
                      style: const TextStyle(
                        fontSize: 11.5,
                        color: VibeIosActionSheet.kTextSecondary,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 10),
        _DarkCard(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                l10n.iosActionScrollDirectionTitle,
                style: const TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                  color: VibeIosActionSheet.kTextPrimary,
                ),
              ),
              const SizedBox(height: 8),
              Row(
                children: [
                  Expanded(
                    child: _DarkSegmentButton(
                      key: VibeIosActionSheet.scrollNaturalKey,
                      label: l10n.iosActionScrollNatural,
                      selected: widget.naturalScroll,
                      onTap: () => widget.onToggleNaturalScroll(true),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: _DarkSegmentButton(
                      key: VibeIosActionSheet.scrollTraditionalKey,
                      label: l10n.iosActionScrollTraditional,
                      selected: !widget.naturalScroll,
                      onTap: () => widget.onToggleNaturalScroll(false),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ],
    );
  }

  // ---------------------------------------------------------------------------
  // Subpage 4: Security (`安全`)
  // ---------------------------------------------------------------------------

  Widget _buildSecuritySubpage(VibeStrings l10n) {
    return _DarkCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _DarkSwitchRow(
            title: l10n.ccPrivacyTitle,
            subtitle: widget.privacyModeAvailable
                ? l10n.ccPrivacySubtitleAvailable
                : l10n.ccPrivacySubtitleUnavailable,
            value: widget.privacyModeActive,
            switchKey: VibeIosActionSheet.privacySwitchKey,
            activeColor: VibeIosActionSheet.kCoralColor,
            onChanged: widget.privacyModeAvailable
                ? widget.onTogglePrivacyMode
                : null,
          ),
          const Divider(
            height: 16,
            thickness: 0.5,
            color: VibeIosActionSheet.kDividerColor,
          ),
          _DarkSwitchRow(
            title: l10n.ccMuteRemoteTitle,
            subtitle: widget.remoteMuted
                ? l10n.ccMuteRemoteOn
                : l10n.ccMuteRemoteOff,
            value: widget.remoteMuted,
            switchKey: VibeIosActionSheet.remoteMuteSwitchKey,
            onChanged: widget.onToggleRemoteMuted,
          ),
          const Divider(
            height: 16,
            thickness: 0.5,
            color: VibeIosActionSheet.kDividerColor,
          ),
          _DarkSwitchRow(
            title: l10n.ccLockAfterEndTitle,
            subtitle: l10n.ccLockAfterEndSubtitle,
            value: widget.lockAfterDisconnect,
            switchKey: VibeIosActionSheet.lockAfterDisconnectSwitchKey,
            onChanged: widget.onToggleLockAfterDisconnect,
          ),
          const SizedBox(height: 12),
          _DarkActionButton(
            key: VibeIosActionSheet.lockScreenNowButtonKey,
            icon: Icons.lock_outline_rounded,
            label: l10n.iosCcLockScreenNowBtn,
            accentColor: VibeIosActionSheet.kAmberColor,
            onPressed: widget.onLockScreenNow,
          ),
        ],
      ),
    );
  }

  // ---------------------------------------------------------------------------
  // Subpage 5: Tools (`工具`)
  // ---------------------------------------------------------------------------

  Widget _buildToolsSubpage(VibeStrings l10n) {
    final items = <Widget>[
      _ToolActionRow(
        key: VibeIosActionSheet.toolPortForwardKey,
        icon: Icons.lan_outlined,
        iconColor: VibeIosActionSheet.kAccentColor,
        title: l10n.iosPfSheetTitle,
        subtitle: l10n.iosActionToolsPortForwardSubtitle,
        onTap: widget.onOpenPortForward,
      ),
      _ToolActionRow(
        key: VibeIosActionSheet.toolFileTransferKey,
        icon: Icons.folder_copy_outlined,
        iconColor: VibeIosActionSheet.kEmeraldColor,
        title: l10n.ccFileTransfer,
        subtitle: l10n.iosActionToolsFileTransferSubtitle,
        onTap: widget.onOpenFileTransfer,
      ),
      _ToolActionRow(
        key: VibeIosActionSheet.toolTerminalKey,
        icon: Icons.terminal_rounded,
        iconColor: VibeIosActionSheet.kAmberColor,
        title: l10n.ccTerminal,
        subtitle: l10n.iosActionToolsTerminalSubtitle,
        onTap: widget.onOpenTerminal,
      ),
      _ToolActionRow(
        key: VibeIosActionSheet.toolShortcutManagerKey,
        icon: Icons.keyboard_command_key_rounded,
        iconColor: VibeIosActionSheet.kAccentColor,
        title: l10n.iosShortcutManagerTitle,
        subtitle: l10n.iosActionToolsShortcutsSubtitle,
        onTap: widget.onOpenShortcutManager,
      ),
      _ToolActionRow(
        key: VibeIosActionSheet.toolLongPromptKey,
        icon: Icons.mic_none_rounded,
        iconColor: VibeIosActionSheet.kEmeraldColor,
        title: l10n.iosActionToolsLongPromptTitle,
        subtitle: l10n.iosActionToolsLongPromptSubtitle,
        onTap: widget.onOpenLongPromptDrawer,
      ),
    ];

    return _DarkCard(
      padding: EdgeInsets.zero,
      child: Column(
        children: [
          for (var i = 0; i < items.length; i++) ...[
            if (i > 0)
              const Divider(
                height: 0.5,
                thickness: 0.5,
                indent: 52,
                color: VibeIosActionSheet.kDividerColor,
              ),
            items[i],
          ],
        ],
      ),
    );
  }

  // ---------------------------------------------------------------------------
  // Subpage 6: More (`更多`)
  // ---------------------------------------------------------------------------

  Widget _buildMoreSubpage(VibeStrings l10n) {
    final gestures = <String>[
      l10n.iosActionGestureSingleFinger,
      l10n.iosActionGestureTwoFingerScroll,
      l10n.iosActionGesturePinchZoom,
      l10n.iosActionGestureHoldLeftDrag,
      l10n.iosActionGestureThreeFingerSwipe,
    ];

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _DarkCard(
          padding: EdgeInsets.zero,
          child: ListenableBuilder(
            listenable: widget.qualityMonitorModel,
            builder: (context, _) => _ToolActionRow(
              key: VibeIosActionSheet.moreDiagnosticsKey,
              icon: Icons.hub_outlined,
              iconColor: VibeIosActionSheet.kAccentColor,
              title: l10n.iosCcDiagnosticsTile,
              subtitle:
                  '${_formatLiveLinkSummary(l10n)} · ${l10n.iosCcDiagnosticsSubtitle}',
              onTap: widget.onOpenDiagnostics,
            ),
          ),
        ),
        const SizedBox(height: 10),
        _DarkCard(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _DarkSwitchRow(
                title: l10n.iosCcPipAutoStartTitle,
                subtitle: widget.pipSupported
                    ? l10n.iosCcPipAutoStartSubtitle
                    : l10n.iosCcPipUnsupportedBadge,
                value: widget.pipSupported && widget.pipAutoStart,
                switchKey: VibeIosActionSheet.morePipAutoStartSwitchKey,
                onChanged:
                    widget.pipSupported ? widget.onTogglePipAutoStart : null,
              ),
              const Divider(
                height: 14,
                thickness: 0.5,
                color: VibeIosActionSheet.kDividerColor,
              ),
              _DarkSwitchRow(
                title: l10n.iosActionMoreSignalBadgeTitle,
                subtitle: l10n.iosActionMoreSignalBadgeSubtitle,
                value: widget.showSignalBadge,
                switchKey: VibeIosActionSheet.moreSignalBadgeSwitchKey,
                onChanged: widget.onToggleShowSignalBadge,
              ),
              const Divider(
                height: 14,
                thickness: 0.5,
                color: VibeIosActionSheet.kDividerColor,
              ),
              _DarkSwitchRow(
                title: l10n.iosActionMoreShortcutInKbTitle,
                subtitle: l10n.iosActionMoreShortcutInKbSubtitle,
                value: widget.shortcutStripInKb,
                switchKey: VibeIosActionSheet.moreShortcutInKbSwitchKey,
                onChanged: widget.onToggleShortcutStripInKb,
              ),
              const Divider(
                height: 14,
                thickness: 0.5,
                color: VibeIosActionSheet.kDividerColor,
              ),
              _DarkSwitchRow(
                title: l10n.iosActionMoreShortcutPinnedTitle,
                subtitle: l10n.iosActionMoreShortcutPinnedSubtitle,
                value: widget.shortcutStripPinned,
                switchKey: VibeIosActionSheet.moreShortcutPinnedSwitchKey,
                onChanged: (_) => widget.onToggleShortcutStripPinned(),
              ),
            ],
          ),
        ),
        const SizedBox(height: 10),
        _DarkCard(
          key: VibeIosActionSheet.moreGesturesCardKey,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  const Icon(
                    Icons.swipe_rounded,
                    size: 16,
                    color: VibeIosActionSheet.kAccentColor,
                  ),
                  const SizedBox(width: 7),
                  Expanded(
                    child: Text(
                      l10n.iosActionMoreGesturesTitle,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w700,
                        color: VibeIosActionSheet.kTextPrimary,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              for (var i = 0; i < gestures.length; i++) ...[
                if (i > 0) const SizedBox(height: 5),
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text(
                      '• ',
                      style: TextStyle(
                        fontSize: 12,
                        color: VibeIosActionSheet.kAccentColor,
                      ),
                    ),
                    Expanded(
                      child: Text(
                        gestures[i],
                        style: const TextStyle(
                          fontSize: 11.5,
                          height: 1.35,
                          color: VibeIosActionSheet.kTextSecondary,
                        ),
                      ),
                    ),
                  ],
                ),
              ],
            ],
          ),
        ),
      ],
    );
  }
}

// -----------------------------------------------------------------------------
// Private Darkroom Primitives (zero BackdropFilter, all targets >= 44×44pt)
// -----------------------------------------------------------------------------

class _SectionLabel extends StatelessWidget {
  const _SectionLabel(this.text);

  final String text;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(left: 2),
      child: Text(
        text,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: const TextStyle(
          fontSize: 12,
          fontWeight: FontWeight.w600,
          color: VibeIosActionSheet.kTextSecondary,
        ),
      ),
    );
  }
}

class _DarkCard extends StatelessWidget {
  const _DarkCard({
    super.key,
    required this.child,
    this.padding = const EdgeInsets.all(12),
  });

  final Widget child;
  final EdgeInsetsGeometry padding;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: padding,
      decoration: BoxDecoration(
        color: VibeIosActionSheet.kCardColor,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(
          color: VibeIosActionSheet.kDividerColor,
          width: 0.5,
        ),
      ),
      child: child,
    );
  }
}

class _QuickTile extends StatelessWidget {
  const _QuickTile({
    super.key,
    required this.icon,
    required this.label,
    this.subLabel,
    this.iconColor,
    required this.active,
    required this.onTap,
  });

  final IconData icon;
  final String label;
  final String? subLabel;
  final Color? iconColor;
  final bool active;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final bg = active
        ? VibeIosActionSheet.kAccentColor
        : VibeIosActionSheet.kTileColor;
    final fg = active
        ? VibeIosActionSheet.kAccentOnColor
        : VibeIosActionSheet.kTextPrimary;
    final resolvedIconColor = active
        ? VibeIosActionSheet.kAccentOnColor
        : (iconColor ?? VibeIosActionSheet.kTextPrimary);

    return Material(
      color: bg,
      borderRadius: BorderRadius.circular(14),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(14),
        child: Container(
          width: 74,
          height: 72,
          padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 7),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(14),
            border: Border.all(
              color: active
                  ? VibeIosActionSheet.kAccentColor
                  : VibeIosActionSheet.kDividerColor,
              width: 0.5,
            ),
          ),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(icon, size: 22, color: resolvedIconColor),
              const SizedBox(height: 5),
              Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: 11,
                  fontWeight: FontWeight.w600,
                  color: fg,
                  height: 1.1,
                ),
              ),
              if (subLabel != null && subLabel!.isNotEmpty) ...[
                const SizedBox(height: 1),
                Text(
                  subLabel!,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontSize: 9.5,
                    fontWeight: FontWeight.w500,
                    color: active
                        ? VibeIosActionSheet.kAccentOnColor.withAlpha(190)
                        : VibeIosActionSheet.kTextSecondary,
                    height: 1.1,
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

class _TouchSegmentOption extends StatelessWidget {
  const _TouchSegmentOption({
    super.key,
    required this.icon,
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final IconData icon;
  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: selected ? VibeIosActionSheet.kAccentColor : Colors.transparent,
      borderRadius: BorderRadius.circular(8),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(8),
        child: SizedBox(
          height: 44,
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(
                icon,
                size: 16,
                color: selected
                    ? VibeIosActionSheet.kAccentOnColor
                    : VibeIosActionSheet.kTextSecondary,
              ),
              const SizedBox(width: 6),
              Flexible(
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w700,
                    color: selected
                        ? VibeIosActionSheet.kAccentOnColor
                        : VibeIosActionSheet.kTextSecondary,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _CategoryRow extends StatelessWidget {
  const _CategoryRow({
    super.key,
    required this.icon,
    required this.iconColor,
    required this.title,
    required this.summary,
    this.summaryColor,
    required this.onTap,
  });

  final IconData icon;
  final Color iconColor;
  final String title;
  final String summary;
  final Color? summaryColor;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onTap,
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 52),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
          child: Row(
            children: [
              Icon(icon, size: 20, color: iconColor),
              const SizedBox(width: 12),
              Text(
                title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w600,
                  color: VibeIosActionSheet.kTextPrimary,
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  summary,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  textAlign: TextAlign.right,
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w500,
                    color: summaryColor ?? VibeIosActionSheet.kTextSecondary,
                  ),
                ),
              ),
              const SizedBox(width: 4),
              const Icon(
                Icons.chevron_right_rounded,
                size: 18,
                color: VibeIosActionSheet.kTextMuted,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _DarkSegmentButton extends StatelessWidget {
  const _DarkSegmentButton({
    super.key,
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: selected
          ? VibeIosActionSheet.kAccentColor
          : VibeIosActionSheet.kTileColor,
      borderRadius: BorderRadius.circular(10),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(10),
        child: ConstrainedBox(
          constraints: const BoxConstraints(minWidth: 44, minHeight: 44),
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 8),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(10),
              border: Border.all(
                color: selected
                    ? VibeIosActionSheet.kAccentColor
                    : VibeIosActionSheet.kDividerColor,
                width: 0.6,
              ),
            ),
            alignment: Alignment.center,
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w700,
                color: selected
                    ? VibeIosActionSheet.kAccentOnColor
                    : VibeIosActionSheet.kTextPrimary,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _DarkSwitchRow extends StatelessWidget {
  const _DarkSwitchRow({
    required this.title,
    this.subtitle,
    required this.value,
    required this.onChanged,
    this.switchKey,
    this.activeColor = VibeIosActionSheet.kSwitchTrackOn,
  });

  final String title;
  final String? subtitle;
  final bool value;
  final ValueChanged<bool>? onChanged;
  final Key? switchKey;
  final Color activeColor;

  @override
  Widget build(BuildContext context) {
    final enabled = onChanged != null;
    final thumbOnColor = activeColor.computeLuminance() > 0.55
        ? VibeIosActionSheet.kAccentOnColor
        : Colors.white;
    return ConstrainedBox(
      constraints: const BoxConstraints(minHeight: 46),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  title,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    color: enabled
                        ? VibeIosActionSheet.kTextPrimary
                        : VibeIosActionSheet.kTextMuted,
                  ),
                ),
                if (subtitle != null && subtitle!.isNotEmpty) ...[
                  const SizedBox(height: 2),
                  Text(
                    subtitle!,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: 11,
                      color: VibeIosActionSheet.kTextSecondary,
                    ),
                  ),
                ],
              ],
            ),
          ),
          const SizedBox(width: 8),
          Switch.adaptive(
            key: switchKey,
            value: value,
            activeTrackColor: activeColor,
            activeThumbColor: thumbOnColor,
            onChanged: onChanged,
          ),
        ],
      ),
    );
  }
}

class _DarkActionButton extends StatelessWidget {
  const _DarkActionButton({
    super.key,
    required this.icon,
    required this.label,
    required this.onPressed,
    this.accentColor,
  });

  final IconData icon;
  final String label;
  final VoidCallback? onPressed;
  final Color? accentColor;

  @override
  Widget build(BuildContext context) {
    final enabled = onPressed != null;
    final fg = !enabled
        ? VibeIosActionSheet.kTextMuted
        : (accentColor ?? VibeIosActionSheet.kTextPrimary);
    final bg = !enabled
        ? VibeIosActionSheet.kTileColor.withAlpha(140)
        : (accentColor != null
            ? accentColor!.withAlpha(32)
            : VibeIosActionSheet.kTileColor);
    final border = !enabled
        ? VibeIosActionSheet.kDividerColor
        : (accentColor?.withAlpha(110) ?? VibeIosActionSheet.kDividerColor);

    return Material(
      color: bg,
      borderRadius: BorderRadius.circular(11),
      child: InkWell(
        onTap: onPressed,
        borderRadius: BorderRadius.circular(11),
        child: ConstrainedBox(
          constraints: const BoxConstraints(minWidth: 44, minHeight: 44),
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(11),
              border: Border.all(color: border, width: 0.75),
            ),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Icon(icon, size: 17, color: fg),
                const SizedBox(width: 7),
                Flexible(
                  child: Text(
                    label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                      color: fg,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _DarkChipButton extends StatelessWidget {
  const _DarkChipButton({
    super.key,
    required this.label,
    this.icon,
    this.highlighted = false,
    this.onTap,
  });

  final String label;
  final IconData? icon;
  final bool highlighted;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final fg = highlighted
        ? VibeIosActionSheet.kAccentOnColor
        : VibeIosActionSheet.kTextPrimary;
    return Material(
      color: highlighted
          ? VibeIosActionSheet.kAccentColor
          : VibeIosActionSheet.kTileColor,
      borderRadius: BorderRadius.circular(10),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(10),
        child: ConstrainedBox(
          constraints: const BoxConstraints(minWidth: 44, minHeight: 44),
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 9),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(10),
              border: Border.all(
                color: highlighted
                    ? VibeIosActionSheet.kAccentColor
                    : VibeIosActionSheet.kDividerColor,
                width: 0.6,
              ),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (icon != null) ...[
                  Icon(icon, size: 15, color: fg),
                  const SizedBox(width: 6),
                ],
                Flexible(
                  child: Text(
                    label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                      color: fg,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _ToolActionRow extends StatelessWidget {
  const _ToolActionRow({
    super.key,
    required this.icon,
    required this.iconColor,
    required this.title,
    required this.subtitle,
    required this.onTap,
  });

  final IconData icon;
  final Color iconColor;
  final String title;
  final String subtitle;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onTap,
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 56),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
          child: Row(
            children: [
              Container(
                width: 34,
                height: 34,
                decoration: BoxDecoration(
                  color: iconColor.withAlpha(30),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Icon(icon, size: 18, color: iconColor),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 13.5,
                        fontWeight: FontWeight.w600,
                        color: VibeIosActionSheet.kTextPrimary,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      subtitle,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 11,
                        color: VibeIosActionSheet.kTextSecondary,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 4),
              const Icon(
                Icons.chevron_right_rounded,
                size: 18,
                color: VibeIosActionSheet.kTextMuted,
              ),
            ],
          ),
        ),
      ),
    );
  }
}
