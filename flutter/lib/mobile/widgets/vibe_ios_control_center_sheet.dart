import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_hbb/common/vibe_display_utils.dart';
import 'package:flutter_hbb/common/vibe_glass/vibe_glass_theme.dart';
import 'package:flutter_hbb/common/vibe_l10n/vibe_l10n.dart';
import 'package:flutter_hbb/common/vibe_quality.dart';
import 'package:flutter_hbb/mobile/widgets/vibe_ios_touch_controller.dart';
import 'package:flutter_hbb/models/model.dart';

/// Mobile orientation lock options for iOS / iPadOS remote sessions.
enum VibeIosOrientationLock {
  auto,
  landscape,
  portrait,
}

/// Edge-snapping breathing Star-Core floating orb (`44×44pt`, `P03` & `P07b`).
///
/// Vertically draggable, automatically snaps `10pt` inside the left or right
/// SafeArea edge, gently dims to a breathing translucent state when idle, and
/// avoids per-frame blur layers.
class VibeIosFloatingOrb extends StatefulWidget {
  const VibeIosFloatingOrb({
    super.key,
    required this.onTap,
    this.initialVerticalFraction = 0.45,
    this.initialDockRight = true,
  });

  final VoidCallback onTap;
  final double initialVerticalFraction;
  final bool initialDockRight;

  static const Key orbKey = Key('vibe_ios_floating_orb');

  @override
  State<VibeIosFloatingOrb> createState() => _VibeIosFloatingOrbState();
}

class _VibeIosFloatingOrbState extends State<VibeIosFloatingOrb> {
  static const double _orbSize = 44.0;
  static const double _edgeInset = 10.0;

  late bool _dockRight;
  double? _dragX;
  double? _dragY;
  late double _verticalFraction;
  bool _isDragging = false;
  bool _idleDimmed = true;
  Timer? _idleTimer;

  @override
  void initState() {
    super.initState();
    _dockRight = widget.initialDockRight;
    _verticalFraction = widget.initialVerticalFraction.clamp(0.15, 0.85);
  }

  @override
  void dispose() {
    _idleTimer?.cancel();
    super.dispose();
  }

  void _wakeOrb() {
    _idleTimer?.cancel();
    if (_idleDimmed) {
      setState(() => _idleDimmed = false);
    }
    _idleTimer = Timer(const Duration(seconds: 3), () {
      if (mounted && !_isDragging) {
        setState(() => _idleDimmed = true);
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final glass = VibeGlassTheme.of(context);
    final l10n = VibeL10n.of(context);
    final media = MediaQuery.of(context);
    final size = media.size;
    final padding = media.padding;

    final minX = padding.left + _edgeInset;
    final maxX =
        (size.width - padding.right - _edgeInset - _orbSize).clamp(minX, size.width);
    final minY = padding.top + 56.0;
    final maxY =
        (size.height - padding.bottom - 64.0 - _orbSize).clamp(minY, size.height);

    final restX = _dockRight ? maxX : minX;
    final restY = minY + (maxY - minY) * _verticalFraction;

    final currentX = (_isDragging && _dragX != null)
        ? _dragX!.clamp(minX, maxX)
        : restX;
    final currentY = (_isDragging && _dragY != null)
        ? _dragY!.clamp(minY, maxY)
        : restY;

    return Positioned(
      left: currentX,
      top: currentY,
      child: AnimatedOpacity(
        duration: const Duration(milliseconds: 260),
        opacity: _isDragging ? 1.0 : (_idleDimmed ? 0.62 : 0.96),
        child: Tooltip(
          message: l10n.iosCcOrbTooltip,
          child: GestureDetector(
            key: VibeIosFloatingOrb.orbKey,
            behavior: HitTestBehavior.opaque,
            onTap: () {
              _wakeOrb();
              widget.onTap();
            },
            onPanStart: (_) {
              _wakeOrb();
              setState(() {
                _isDragging = true;
                _dragX = restX;
                _dragY = restY;
              });
            },
            onPanUpdate: (details) {
              setState(() {
                _dragX = ((_dragX ?? restX) + details.delta.dx).clamp(minX, maxX);
                _dragY = ((_dragY ?? restY) + details.delta.dy).clamp(minY, maxY);
              });
            },
            onPanEnd: (_) {
              final endX = _dragX ?? restX;
              final endY = _dragY ?? restY;
              final spanY = (maxY - minY).abs();
              setState(() {
                _isDragging = false;
                _dockRight = endX + (_orbSize / 2) >= size.width / 2;
                _verticalFraction = spanY > 1
                    ? ((endY - minY) / spanY).clamp(0.0, 1.0)
                    : _verticalFraction;
                _dragX = null;
                _dragY = null;
              });
              _wakeOrb();
            },
            child: Container(
              width: _orbSize,
              height: _orbSize,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                gradient: glass.orbitGradient,
                border: Border.all(
                  color: Colors.white.withAlpha(glass.isDark ? 160 : 210),
                  width: 1.5,
                ),
                boxShadow: [
                  BoxShadow(
                    color: glass.brandOrbitStart.withAlpha(115),
                    blurRadius: 16,
                    offset: const Offset(0, 4),
                  ),
                ],
              ),
              child: const Center(
                child: Icon(
                  Icons.auto_awesome_rounded,
                  size: 20,
                  color: Colors.white,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Adaptive 5-group Star-Core Control Center for iOS / iPadOS (`P04` & `P07b`
/// Light & Dark).
///
/// Renders as a Liquid Glass Bottom Sheet with drag Grabber on iPhone
/// (`width < 700`) and a right-docked `360pt` floating glass panel on iPad
/// (`width >= 700`). Zero per-frame blur layers; all touch controls `>= 44×44pt`.
class VibeIosControlCenterSheet extends StatelessWidget {
  const VibeIosControlCenterSheet({
    super.key,
    required this.onClose,
    required this.qualityMonitorModel,
    // Group 1: View & Touch
    required this.touchMode,
    required this.onSelectTouchMode,
    required this.autoHiDpiEnabled,
    required this.onToggleAutoHiDpi,
    required this.currentResolutionLabel,
    required this.quickResolutions,
    required this.onSelectResolution,
    required this.onTapPip,
    this.pipSupported = true,
    this.pipActive = false,
    this.pipAutoStart = false,
    this.onTogglePipAutoStart,
    required this.orientationLock,
    required this.onSelectOrientationLock,
    required this.topBarVisible,
    required this.onToggleTopBarVisible,
    this.bestFitResolution,
    this.originalResolution,
    this.onRestoreOriginalResolution,
    // Group 2: Quality & Bitrate
    required this.qualityPreset,
    required this.onSelectQualityPreset,
    required this.maxBitrateMbps,
    required this.onBitrateChanged,
    required this.targetFps,
    required this.onSelectTargetFps,
    required this.isRetinaSupported,
    required this.retinaCaptureMode,
    required this.onSelectRetinaCaptureMode,
    required this.hudVisible,
    required this.onToggleHudVisible,
    required this.nativeMetalEnabled,
    required this.onToggleNativeMetal,
    required this.metalScalingFilter,
    required this.onSelectMetalScalingFilter,
    required this.metalCasPercent,
    required this.onMetalCasPercentChanged,
    // Group 3: Input & Clipboard
    required this.clipboardSyncEnabled,
    required this.onToggleClipboardSync,
    required this.onPasteToRemote,
    this.pasteToRemoteEnabled = true,
    required this.onOpenSoftKeyboard,
    this.externalPeripherals = VibeIosExternalPeripheralState.none,
    this.promptBarVisible = true,
    this.onTogglePromptBarVisible,
    this.onOpenComboEditor,
    // Group 4: Desk Security Shield
    required this.privacyModeActive,
    required this.privacyModeAvailable,
    required this.onTogglePrivacyMode,
    required this.remoteMuted,
    required this.onToggleRemoteMuted,
    required this.onLockScreenNow,
    required this.lockAfterDisconnect,
    required this.onToggleLockAfterDisconnect,
    // Group 5: Dev Tools & Diagnostics
    required this.onOpenPortForward,
    required this.onOpenFileTransfer,
    required this.onOpenTerminal,
    required this.onOpenDiagnostics,
  });

  final VoidCallback onClose;
  final QualityMonitorModel qualityMonitorModel;

  // Group 1
  final VibeIosTouchMode touchMode;
  final ValueChanged<VibeIosTouchMode> onSelectTouchMode;
  final bool autoHiDpiEnabled;
  final ValueChanged<bool> onToggleAutoHiDpi;
  final String currentResolutionLabel;
  final List<Resolution> quickResolutions;
  final ValueChanged<Resolution> onSelectResolution;
  final Resolution? bestFitResolution;
  final Resolution? originalResolution;
  final VoidCallback? onRestoreOriginalResolution;
  final VoidCallback onTapPip;
  final bool pipSupported;
  final bool pipActive;
  final bool pipAutoStart;
  final ValueChanged<bool>? onTogglePipAutoStart;
  final VibeIosOrientationLock orientationLock;
  final ValueChanged<VibeIosOrientationLock> onSelectOrientationLock;
  final bool topBarVisible;
  final ValueChanged<bool> onToggleTopBarVisible;

  // Group 2
  final VibeQualityPreset qualityPreset;
  final ValueChanged<VibeQualityPreset> onSelectQualityPreset;
  final int maxBitrateMbps;
  final ValueChanged<int> onBitrateChanged;
  final VibeTargetFps targetFps;
  final ValueChanged<VibeTargetFps> onSelectTargetFps;
  final bool isRetinaSupported;
  final VibeRetinaCaptureMode retinaCaptureMode;
  final ValueChanged<VibeRetinaCaptureMode> onSelectRetinaCaptureMode;
  final bool hudVisible;
  final ValueChanged<bool> onToggleHudVisible;
  final bool nativeMetalEnabled;
  final ValueChanged<bool> onToggleNativeMetal;
  final String metalScalingFilter;
  final ValueChanged<String> onSelectMetalScalingFilter;
  final int metalCasPercent;
  final ValueChanged<int> onMetalCasPercentChanged;

  // Group 3
  final bool clipboardSyncEnabled;
  final ValueChanged<bool> onToggleClipboardSync;
  final VoidCallback onPasteToRemote;
  final bool pasteToRemoteEnabled;
  final VoidCallback onOpenSoftKeyboard;
  final VibeIosExternalPeripheralState externalPeripherals;
  final bool promptBarVisible;
  final ValueChanged<bool>? onTogglePromptBarVisible;
  final VoidCallback? onOpenComboEditor;

  // Group 4
  final bool privacyModeActive;
  final bool privacyModeAvailable;
  final ValueChanged<bool> onTogglePrivacyMode;
  final bool remoteMuted;
  final ValueChanged<bool> onToggleRemoteMuted;
  final VoidCallback onLockScreenNow;
  final bool lockAfterDisconnect;
  final ValueChanged<bool> onToggleLockAfterDisconnect;

  // Group 5
  final VoidCallback onOpenPortForward;
  final VoidCallback onOpenFileTransfer;
  final VoidCallback onOpenTerminal;
  final VoidCallback onOpenDiagnostics;

  static const double tabletBreakpoint = 700.0;

  static const Key sheetKey = Key('vibe_ios_cc_sheet');
  static const Key closeButtonKey = Key('vibe_ios_cc_close');
  static const Key touchModeTrackpadKey = Key('vibe_ios_cc_touch_trackpad');
  static const Key touchModeDirectKey = Key('vibe_ios_cc_touch_direct');
  static const Key autoHiDpiSwitchKey = Key('vibe_ios_cc_auto_hidpi');
  static const Key restoreResolutionKey = Key('vibe_ios_cc_restore_res');
  static const Key pipEntryKey = Key('vibe_ios_cc_pip_entry');
  static const Key pipAutoStartSwitchKey = Key('vibe_ios_cc_pip_auto_start');
  static const Key pipStatusBadgeKey = Key('vibe_ios_cc_pip_status_badge');
  static const Key orientationAutoKey = Key('vibe_ios_cc_orient_auto');
  static const Key orientationLandscapeKey =
      Key('vibe_ios_cc_orient_landscape');
  static const Key orientationPortraitKey = Key('vibe_ios_cc_orient_portrait');
  static const Key topBarVisibleSwitchKey = Key('vibe_ios_cc_topbar_visible');

  static const Key presetBalancedKey = Key('vibe_ios_cc_preset_balanced');
  static const Key presetCodeClarityKey = Key('vibe_ios_cc_preset_code');
  static const Key presetLowBandwidthKey = Key('vibe_ios_cc_preset_low');
  static const Key bitrateSliderKey = Key('vibe_ios_cc_bitrate_slider');
  static const Key fps30Key = Key('vibe_ios_cc_fps_30');
  static const Key fps60Key = Key('vibe_ios_cc_fps_60');
  static const Key fps120Key = Key('vibe_ios_cc_fps_120');
  static const Key retinaSectionKey = Key('vibe_ios_cc_retina_section');
  static const Key hudSwitchKey = Key('vibe_ios_cc_hud_switch');
  static const Key nativeMetalSwitchKey = Key('vibe_ios_cc_native_metal');
  static const Key scalingBicubicKey = Key('vibe_ios_cc_scaling_bicubic');
  static const Key scalingBilinearKey = Key('vibe_ios_cc_scaling_bilinear');
  static const Key casSliderKey = Key('vibe_ios_cc_cas_slider');

  static const Key clipboardSyncSwitchKey = Key('vibe_ios_cc_clipboard_sync');
  static const Key pasteToRemoteButtonKey = Key('vibe_ios_cc_paste_remote');
  static const Key openKeyboardButtonKey = Key('vibe_ios_cc_open_keyboard');
  static const Key ios6ReservedHintKey = Key('vibe_ios_cc_ios6_reserved');
  static const Key promptBarVisibleSwitchKey =
      Key('vibe_ios_cc_prompt_bar_visible');
  static const Key customizeCombosButtonKey =
      Key('vibe_ios_cc_customize_combos');

  static const Key privacySwitchKey = Key('vibe_ios_cc_privacy_switch');
  static const Key privacyActiveBadgeKey = Key('vibe_ios_cc_privacy_badge');
  static const Key muteSwitchKey = Key('vibe_ios_cc_mute_switch');
  static const Key lockScreenNowKey = Key('vibe_ios_cc_lock_now');
  static const Key lockAfterDisconnectKey = Key('vibe_ios_cc_lock_after_end');

  static const Key portForwardTileKey = Key('vibe_ios_cc_dev_port_forward');
  static const Key fileTransferTileKey = Key('vibe_ios_cc_dev_file_transfer');
  static const Key terminalTileKey = Key('vibe_ios_cc_dev_terminal');
  static const Key diagnosticsTileKey = Key('vibe_ios_cc_dev_diagnostics');

  static Key quickResolutionKey(int width, int height) =>
      Key('vibe_ios_cc_res_${width}x$height');

  @override
  Widget build(BuildContext context) {
    final glass = VibeGlassTheme.of(context);
    final l10n = VibeL10n.of(context);
    final screenSize = MediaQuery.sizeOf(context);
    final isTablet = screenSize.width >= tabletBreakpoint;

    final surfaceColor = glass.isDark
        ? const Color.fromRGBO(20, 27, 45, 0.96)
        : const Color.fromRGBO(255, 255, 255, 0.97);
    final groupBg = glass.isDark
        ? const Color.fromRGBO(255, 255, 255, 0.045)
        : const Color.fromRGBO(243, 246, 252, 0.92);

    final panel = Container(
      key: sheetKey,
      width: isTablet ? 360 : double.infinity,
      constraints: BoxConstraints(
        maxHeight: isTablet
            ? screenSize.height * 0.90
            : screenSize.height * 0.85,
      ),
      decoration: BoxDecoration(
        color: surfaceColor,
        borderRadius: isTablet
            ? BorderRadius.circular(22)
            : const BorderRadius.vertical(top: Radius.circular(24)),
        border: Border.all(
          color: glass.isDark ? glass.glassBorderInner : glass.glassBorderOuter,
          width: 1,
        ),
        boxShadow: [
          BoxShadow(
            color: glass.isDark
                ? const Color.fromRGBO(2, 6, 23, 0.56)
                : const Color.fromRGBO(15, 23, 42, 0.16),
            blurRadius: 28,
            offset: const Offset(0, 10),
          ),
        ],
      ),
      child: ClipRRect(
        borderRadius: isTablet
            ? BorderRadius.circular(21)
            : const BorderRadius.vertical(top: Radius.circular(23)),
        child: Material(
          color: Colors.transparent,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (!isTablet)
                Padding(
                  padding: const EdgeInsets.only(top: 9, bottom: 2),
                  child: Center(
                    child: Container(
                      width: 36,
                      height: 4,
                      decoration: BoxDecoration(
                        color: glass.textMuted.withAlpha(110),
                        borderRadius: BorderRadius.circular(999),
                      ),
                    ),
                  ),
                ),
              _buildHeader(glass, l10n),
              Divider(height: 1, color: glass.divider),
              Flexible(
                child: SingleChildScrollView(
                  padding: const EdgeInsets.fromLTRB(14, 12, 14, 22),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      // Group 1 · View & Touch
                      _groupTitle(
                        glass,
                        Icons.touch_app_rounded,
                        l10n.iosCcGroupViewTouch,
                      ),
                      const SizedBox(height: 6),
                      _buildGroup1ViewTouch(glass, l10n, groupBg),
                      const SizedBox(height: 14),

                      // Group 2 · Quality & Bitrate
                      _groupTitle(
                        glass,
                        Icons.hd_rounded,
                        l10n.iosCcGroupQualityBitrate,
                      ),
                      const SizedBox(height: 6),
                      _buildGroup2QualityBitrate(glass, l10n, groupBg),
                      const SizedBox(height: 14),

                      // Group 3 · Input & Clipboard
                      _groupTitle(
                        glass,
                        Icons.keyboard_rounded,
                        l10n.iosCcGroupInputClipboard,
                      ),
                      const SizedBox(height: 6),
                      _buildGroup3InputClipboard(glass, l10n, groupBg),
                      const SizedBox(height: 14),

                      // Group 4 · Desk Security Shield
                      _groupTitle(
                        glass,
                        Icons.shield_rounded,
                        l10n.iosCcGroupSecurityShield,
                      ),
                      const SizedBox(height: 6),
                      _buildGroup4SecurityShield(glass, l10n, groupBg),
                      const SizedBox(height: 14),

                      // Group 5 · Dev Tools & Link Diagnostics
                      _groupTitle(
                        glass,
                        Icons.terminal_rounded,
                        l10n.iosCcGroupDevDiag,
                      ),
                      const SizedBox(height: 6),
                      _buildGroup5DevTools(glass, l10n, groupBg),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );

    if (isTablet) {
      return SafeArea(
        child: Align(
          alignment: Alignment.centerRight,
          child: Padding(
            padding: const EdgeInsets.only(right: 12, top: 8, bottom: 8),
            child: panel,
          ),
        ),
      );
    }

    return SafeArea(
      top: false,
      child: Align(
        alignment: Alignment.bottomCenter,
        child: panel,
      ),
    );
  }

  Widget _buildHeader(VibeGlassTheme glass, VibeStrings l10n) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(14, 6, 6, 6),
      child: Row(
        children: [
          Container(
            width: 28,
            height: 28,
            decoration: BoxDecoration(
              gradient: glass.orbitGradient,
              borderRadius: BorderRadius.circular(9),
            ),
            child: const Icon(
              Icons.auto_awesome_rounded,
              size: 16,
              color: Colors.white,
            ),
          ),
          const SizedBox(width: 9),
          Expanded(
            child: Text(
              l10n.ccTitle,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 15,
                fontWeight: FontWeight.w700,
                color: glass.textPrimary,
              ),
            ),
          ),
          if (privacyModeActive) ...[
            Container(
              key: privacyActiveBadgeKey,
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
              decoration: BoxDecoration(
                color: glass.coralSoft,
                borderRadius: BorderRadius.circular(glass.pillRadius),
                border: Border.all(color: glass.coral.withAlpha(115)),
              ),
              child: Text(
                l10n.ccPrivacyActiveBadge,
                style: TextStyle(
                  fontSize: 10.5,
                  fontWeight: FontWeight.w700,
                  color: glass.coral,
                ),
              ),
            ),
            const SizedBox(width: 4),
          ],
          InkWell(
            key: closeButtonKey,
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
    );
  }

  Widget _groupTitle(VibeGlassTheme glass, IconData icon, String title) {
    return Row(
      children: [
        Icon(icon, size: 14, color: glass.brandOrbitStart),
        const SizedBox(width: 6),
        Expanded(
          child: Text(
            title,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w700,
              color: glass.textSecondary,
            ),
          ),
        ),
      ],
    );
  }

  Widget _groupCard(VibeGlassTheme glass, Color bg, List<Widget> children) {
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(15),
        border: Border.all(color: glass.divider),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: children,
      ),
    );
  }

  Widget _buildGroup1ViewTouch(
    VibeGlassTheme glass,
    VibeStrings l10n,
    Color bg,
  ) {
    final canRestore = originalResolution != null &&
        onRestoreOriginalResolution != null &&
        formatResolutionLabel(
              originalResolution!.width,
              originalResolution!.height,
            ) !=
            currentResolutionLabel;

    return _groupCard(glass, bg, [
      Text(
        l10n.iosCcTouchModeTitle,
        style: TextStyle(
          fontSize: 12.5,
          fontWeight: FontWeight.w600,
          color: glass.textPrimary,
        ),
      ),
      const SizedBox(height: 8),
      Row(
        children: [
          Expanded(
            child: _SegmentChoiceButton(
              key: touchModeTrackpadKey,
              label: l10n.iosCcTouchModeTrackpad,
              icon: Icons.mouse_rounded,
              selected: touchMode == VibeIosTouchMode.trackpad,
              onTap: () => onSelectTouchMode(VibeIosTouchMode.trackpad),
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: _SegmentChoiceButton(
              key: touchModeDirectKey,
              label: l10n.iosCcTouchModeDirect,
              icon: Icons.touch_app_rounded,
              selected: touchMode == VibeIosTouchMode.direct,
              onTap: () => onSelectTouchMode(VibeIosTouchMode.direct),
            ),
          ),
        ],
      ),
      const SizedBox(height: 5),
      Text(
        touchMode == VibeIosTouchMode.trackpad
            ? l10n.iosCcTouchModeTrackpadDesc
            : l10n.iosCcTouchModeDirectDesc,
        style: TextStyle(fontSize: 11, color: glass.textSecondary),
      ),
      Divider(height: 18, color: glass.divider),
      _SwitchTileRow(
        title: l10n.iosCcAutoHiDpiTitle,
        subtitle: l10n.iosCcAutoHiDpiSubtitle,
        value: autoHiDpiEnabled,
        switchKey: autoHiDpiSwitchKey,
        onChanged: onToggleAutoHiDpi,
      ),
      if (currentResolutionLabel.isNotEmpty || quickResolutions.isNotEmpty) ...[
        const SizedBox(height: 8),
        Row(
          children: [
            Expanded(
              child: Text(
                l10n.iosCcHiDpiQuickPresetsLabel,
                style: TextStyle(
                  fontSize: 11.5,
                  fontWeight: FontWeight.w600,
                  color: glass.textSecondary,
                ),
              ),
            ),
            if (currentResolutionLabel.isNotEmpty)
              Text(
                l10n.ccHiDpiCurrent(currentResolutionLabel),
                style: glass.monoStyle(
                  fontSize: 10.5,
                  color: glass.textSecondary,
                ),
              ),
          ],
        ),
        if (quickResolutions.isNotEmpty) ...[
          const SizedBox(height: 8),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: [
              for (final res in quickResolutions)
                _buildResolutionChip(glass, l10n, res),
            ],
          ),
        ],
        if (canRestore) ...[
          const SizedBox(height: 8),
          _IosCcActionButton(
            key: restoreResolutionKey,
            label: l10n.displayHiDpiRestore(
              formatResolutionLabel(
                originalResolution!.width,
                originalResolution!.height,
              ),
            ),
            icon: Icons.settings_backup_restore_rounded,
            textColor: glass.textPrimary,
            backgroundColor: glass.glassElevated,
            borderColor: glass.divider,
            onPressed: onRestoreOriginalResolution,
          ),
        ],
      ],
      Divider(height: 18, color: glass.divider),
      InkWell(
        key: pipEntryKey,
        onTap: onTapPip,
        borderRadius: BorderRadius.circular(12),
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 44),
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 6, horizontal: 4),
            child: Row(
              children: [
                Container(
                  width: 32,
                  height: 32,
                  decoration: BoxDecoration(
                    color: pipActive ? glass.mintSoft : glass.brandSoft,
                    borderRadius: BorderRadius.circular(9),
                  ),
                  child: Icon(
                    Icons.picture_in_picture_alt_rounded,
                    size: 17,
                    color: pipActive ? glass.mint : glass.brandOrbitStart,
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        l10n.iosCcPipButtonTitle,
                        style: TextStyle(
                          fontSize: 12.5,
                          fontWeight: FontWeight.w600,
                          color: glass.textPrimary,
                        ),
                      ),
                      Text(
                        l10n.iosCcPipButtonSubtitle,
                        style: TextStyle(
                          fontSize: 11,
                          color: glass.textSecondary,
                        ),
                      ),
                    ],
                  ),
                ),
                if (pipActive) ...[
                  const SizedBox(width: 6),
                  Container(
                    key: pipStatusBadgeKey,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 7,
                      vertical: 2,
                    ),
                    decoration: BoxDecoration(
                      color: glass.mintSoft,
                      borderRadius: BorderRadius.circular(glass.pillRadius),
                      border: Border.all(color: glass.mint.withAlpha(115)),
                    ),
                    child: Text(
                      l10n.iosCcPipActiveBadge,
                      style: TextStyle(
                        fontSize: 10,
                        fontWeight: FontWeight.w700,
                        color: glass.mint,
                      ),
                    ),
                  ),
                ] else if (!pipSupported) ...[
                  const SizedBox(width: 6),
                  Container(
                    key: pipStatusBadgeKey,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 7,
                      vertical: 2,
                    ),
                    decoration: BoxDecoration(
                      color: glass.divider,
                      borderRadius: BorderRadius.circular(glass.pillRadius),
                    ),
                    child: Text(
                      l10n.iosCcPipUnsupportedBadge,
                      style: TextStyle(
                        fontSize: 10,
                        fontWeight: FontWeight.w600,
                        color: glass.textMuted,
                      ),
                    ),
                  ),
                ],
                const SizedBox(width: 4),
                Icon(
                  Icons.chevron_right_rounded,
                  size: 18,
                  color: glass.textMuted,
                ),
              ],
            ),
          ),
        ),
      ),
      const SizedBox(height: 6),
      _SwitchTileRow(
        title: l10n.iosCcPipAutoStartTitle,
        subtitle: l10n.iosCcPipAutoStartSubtitle,
        value: pipSupported && pipAutoStart,
        switchKey: pipAutoStartSwitchKey,
        onChanged: pipSupported ? onTogglePipAutoStart : null,
      ),
      Divider(height: 18, color: glass.divider),
      Text(
        l10n.iosCcOrientationTitle,
        style: TextStyle(
          fontSize: 12.5,
          fontWeight: FontWeight.w600,
          color: glass.textPrimary,
        ),
      ),
      const SizedBox(height: 8),
      Row(
        children: [
          Expanded(
            child: _SegmentChoiceButton(
              key: orientationAutoKey,
              label: l10n.iosCcOrientationAuto,
              selected: orientationLock == VibeIosOrientationLock.auto,
              onTap: () =>
                  onSelectOrientationLock(VibeIosOrientationLock.auto),
            ),
          ),
          const SizedBox(width: 6),
          Expanded(
            child: _SegmentChoiceButton(
              key: orientationLandscapeKey,
              label: l10n.iosCcOrientationLandscape,
              selected: orientationLock == VibeIosOrientationLock.landscape,
              onTap: () =>
                  onSelectOrientationLock(VibeIosOrientationLock.landscape),
            ),
          ),
          const SizedBox(width: 6),
          Expanded(
            child: _SegmentChoiceButton(
              key: orientationPortraitKey,
              label: l10n.iosCcOrientationPortrait,
              selected: orientationLock == VibeIosOrientationLock.portrait,
              onTap: () =>
                  onSelectOrientationLock(VibeIosOrientationLock.portrait),
            ),
          ),
        ],
      ),
      Divider(height: 18, color: glass.divider),
      _SwitchTileRow(
        title: l10n.iosCcTopBarVisibleTitle,
        subtitle: l10n.iosCcTopBarVisibleSubtitle,
        value: topBarVisible,
        switchKey: topBarVisibleSwitchKey,
        onChanged: onToggleTopBarVisible,
      ),
    ]);
  }

  Widget _buildResolutionChip(
    VibeGlassTheme glass,
    VibeStrings l10n,
    Resolution res,
  ) {
    final label = formatResolutionLabel(res.width, res.height);
    final isCurrent = label == currentResolutionLabel;
    final isBestFit = bestFitResolution != null &&
        bestFitResolution!.width == res.width &&
        bestFitResolution!.height == res.height;

    return InkWell(
      key: quickResolutionKey(res.width, res.height),
      onTap: () => onSelectResolution(res),
      borderRadius: BorderRadius.circular(glass.pillRadius),
      child: ConstrainedBox(
        constraints: const BoxConstraints(minWidth: 44, minHeight: 44),
        child: Center(
          widthFactor: 1.0,
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 8),
            decoration: BoxDecoration(
              color: isCurrent ? glass.brandSoft : glass.glassElevated,
              borderRadius: BorderRadius.circular(glass.pillRadius),
              border: Border.all(
                color: isCurrent
                    ? glass.brandOrbitStart.withAlpha(140)
                    : glass.divider,
              ),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  label,
                  style: glass.monoStyle(
                    fontSize: 11.5,
                    color:
                        isCurrent ? glass.brandOrbitStart : glass.textPrimary,
                    fontWeight: isCurrent ? FontWeight.w700 : FontWeight.w600,
                  ),
                ),
                if (isBestFit) ...[
                  const SizedBox(width: 5),
                  Text(
                    l10n.iosCcHiDpiAutoBestTag,
                    style: TextStyle(
                      fontSize: 10,
                      fontWeight: FontWeight.w700,
                      color: glass.mint,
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

  Widget _buildGroup2QualityBitrate(
    VibeGlassTheme glass,
    VibeStrings l10n,
    Color bg,
  ) {
    final promotionEligible = isVibePromotion120FpsEligibleClientSide(
      preset: qualityPreset,
      nativeMetalCanvasEnabled: nativeMetalEnabled,
    );

    return _groupCard(glass, bg, [
      Row(
        children: [
          Expanded(
            child: _SegmentChoiceButton(
              key: presetBalancedKey,
              label: VibeQualityPreset.balanced.localizedShortTitle(l10n),
              selected: qualityPreset == VibeQualityPreset.balanced,
              onTap: () => onSelectQualityPreset(VibeQualityPreset.balanced),
            ),
          ),
          const SizedBox(width: 6),
          Expanded(
            child: _SegmentChoiceButton(
              key: presetCodeClarityKey,
              label: VibeQualityPreset.codeClarity.localizedShortTitle(l10n),
              selected: qualityPreset == VibeQualityPreset.codeClarity,
              onTap: () => onSelectQualityPreset(VibeQualityPreset.codeClarity),
            ),
          ),
          const SizedBox(width: 6),
          Expanded(
            child: _SegmentChoiceButton(
              key: presetLowBandwidthKey,
              label: VibeQualityPreset.lowBandwidth.localizedShortTitle(l10n),
              selected: qualityPreset == VibeQualityPreset.lowBandwidth,
              onTap: () =>
                  onSelectQualityPreset(VibeQualityPreset.lowBandwidth),
            ),
          ),
        ],
      ),
      const SizedBox(height: 5),
      Text(
        qualityPreset.localizedSubtitle(l10n),
        style: TextStyle(fontSize: 11, color: glass.textSecondary),
      ),
      const SizedBox(height: 10),
      Row(
        children: [
          Expanded(
            child: Text(
              l10n.qualityBitrateCeiling,
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w600,
                color: glass.textPrimary,
              ),
            ),
          ),
          Text(
            '$maxBitrateMbps Mbps',
            style: glass.monoStyle(
              fontSize: 12,
              color: glass.brandOrbitStart,
              fontWeight: FontWeight.w700,
            ),
          ),
        ],
      ),
      Slider(
        key: bitrateSliderKey,
        value: clampVibeBitrateMbps(maxBitrateMbps).toDouble(),
        min: kVibeMinBitrateMbps.toDouble(),
        max: kVibeMaxBitrateMbps.toDouble(),
        divisions: kVibeMaxBitrateMbps - kVibeMinBitrateMbps,
        onChanged: (v) => onBitrateChanged(v.round()),
      ),
      Row(
        children: [
          Expanded(
            child: Text(
              l10n.qualityTargetFpsTitle,
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w600,
                color: glass.textPrimary,
              ),
            ),
          ),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
            decoration: BoxDecoration(
              color: glass.brandSoft,
              borderRadius: BorderRadius.circular(glass.pillRadius),
            ),
            child: Text(
              l10n.qualityTargetFpsPromotionBadge,
              style: TextStyle(
                fontSize: 10,
                fontWeight: FontWeight.w700,
                color: glass.brandOrbitStart,
              ),
            ),
          ),
        ],
      ),
      const SizedBox(height: 8),
      Row(
        children: [
          Expanded(
            child: _SegmentChoiceButton(
              key: fps30Key,
              label: VibeTargetFps.fps30.localizedShortTitle(l10n),
              selected: targetFps == VibeTargetFps.fps30,
              onTap: () => onSelectTargetFps(VibeTargetFps.fps30),
            ),
          ),
          const SizedBox(width: 6),
          Expanded(
            child: _SegmentChoiceButton(
              key: fps60Key,
              label: VibeTargetFps.fps60.localizedShortTitle(l10n),
              selected: targetFps == VibeTargetFps.fps60,
              onTap: () => onSelectTargetFps(VibeTargetFps.fps60),
            ),
          ),
          const SizedBox(width: 6),
          Expanded(
            child: _SegmentChoiceButton(
              key: fps120Key,
              label: VibeTargetFps.fps120.localizedShortTitle(l10n),
              selected: targetFps == VibeTargetFps.fps120,
              onTap: () => onSelectTargetFps(VibeTargetFps.fps120),
            ),
          ),
        ],
      ),
      if (targetFps == VibeTargetFps.fps120) ...[
        const SizedBox(height: 5),
        Text(
          promotionEligible
              ? l10n.qualityTargetFps120Hint
              : (qualityPreset == VibeQualityPreset.codeClarity
                  ? l10n.qualityTargetFps120CodeClarityHint
                  : l10n.qualityTargetFps120MetalDisabledHint),
          style: TextStyle(
            fontSize: 10.5,
            color: promotionEligible ? glass.textSecondary : glass.amber,
          ),
        ),
      ],
      if (isRetinaSupported) ...[
        Divider(height: 18, color: glass.divider),
        Column(
          key: retinaSectionKey,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              l10n.qualityRetinaCaptureTitle,
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w600,
                color: glass.textPrimary,
              ),
            ),
            const SizedBox(height: 8),
            Row(
              children: [
                for (var i = 0; i < VibeRetinaCaptureMode.values.length; i++) ...[
                  if (i > 0) const SizedBox(width: 6),
                  Expanded(
                    child: _SegmentChoiceButton(
                      label: VibeRetinaCaptureMode.values[i]
                          .localizedShortTitle(l10n),
                      selected:
                          retinaCaptureMode == VibeRetinaCaptureMode.values[i],
                      onTap: () => onSelectRetinaCaptureMode(
                        VibeRetinaCaptureMode.values[i],
                      ),
                    ),
                  ),
                ],
              ],
            ),
            const SizedBox(height: 4),
            Text(
              retinaCaptureMode.localizedHint(l10n),
              style: TextStyle(fontSize: 10.5, color: glass.textSecondary),
            ),
          ],
        ),
      ],
      Divider(height: 18, color: glass.divider),
      ListenableBuilder(
        listenable: qualityMonitorModel,
        builder: (context, _) {
          final bytes = qualityMonitorModel.data.totalBytes;
          return Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
            decoration: BoxDecoration(
              color: glass.isDark
                  ? const Color.fromRGBO(255, 255, 255, 0.04)
                  : const Color.fromRGBO(255, 255, 255, 0.85),
              borderRadius: BorderRadius.circular(11),
              border: Border.all(color: glass.divider),
            ),
            child: Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        l10n.qualitySessionTraffic,
                        style: TextStyle(
                          fontSize: 10.5,
                          color: glass.textSecondary,
                        ),
                      ),
                      Text(
                        formatTrafficBytes(bytes),
                        style: glass.monoStyle(
                          fontSize: 12.5,
                          color: glass.textPrimary,
                          fontWeight: FontWeight.w700,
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
                        style: TextStyle(
                          fontSize: 10.5,
                          color: glass.textSecondary,
                        ),
                      ),
                      Text(
                        formatHourlyTrafficEstimate(maxBitrateMbps, l10n),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: glass.monoStyle(
                          fontSize: 11.5,
                          color: glass.textSecondary,
                          fontWeight: FontWeight.w600,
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
      const SizedBox(height: 8),
      _SwitchTileRow(
        title: l10n.qualityNetworkHud,
        subtitle: l10n.ccHudSubtitle,
        value: hudVisible,
        switchKey: hudSwitchKey,
        onChanged: onToggleHudVisible,
      ),
      Divider(height: 18, color: glass.divider),
      _SwitchTileRow(
        title: l10n.iosCcNativeMetalIosTitle,
        subtitle: nativeMetalEnabled
            ? l10n.iosCcNativeMetalIosSubtitleOn
            : l10n.iosCcNativeMetalIosSubtitleOff,
        value: nativeMetalEnabled,
        switchKey: nativeMetalSwitchKey,
        onChanged: onToggleNativeMetal,
      ),
      if (nativeMetalEnabled) ...[
        const SizedBox(height: 10),
        Text(
          l10n.ccNativeMetalFilterTitle,
          style: TextStyle(
            fontSize: 12,
            fontWeight: FontWeight.w600,
            color: glass.textPrimary,
          ),
        ),
        const SizedBox(height: 6),
        Row(
          children: [
            Expanded(
              child: _SegmentChoiceButton(
                key: scalingBicubicKey,
                label: l10n.ccNativeMetalFilterBicubic,
                selected: metalScalingFilter != 'bilinear',
                onTap: () => onSelectMetalScalingFilter('bicubic'),
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: _SegmentChoiceButton(
                key: scalingBilinearKey,
                label: l10n.ccNativeMetalFilterBilinear,
                selected: metalScalingFilter == 'bilinear',
                onTap: () => onSelectMetalScalingFilter('bilinear'),
              ),
            ),
          ],
        ),
        const SizedBox(height: 10),
        Row(
          children: [
            Expanded(
              child: Text(
                l10n.ccNativeMetalCasTitle,
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                  color: glass.textPrimary,
                ),
              ),
            ),
            Text(
              '${metalCasPercent.clamp(0, 50)}%',
              style: glass.monoStyle(
                fontSize: 12,
                color: glass.brandOrbitStart,
                fontWeight: FontWeight.w700,
              ),
            ),
          ],
        ),
        Slider(
          key: casSliderKey,
          value: metalCasPercent.clamp(0, 50).toDouble(),
          min: 0,
          max: 50,
          divisions: 50,
          onChanged: (v) => onMetalCasPercentChanged(v.round()),
        ),
      ],
    ]);
  }

  Widget _buildGroup3InputClipboard(
    VibeGlassTheme glass,
    VibeStrings l10n,
    Color bg,
  ) {
    return _groupCard(glass, bg, [
      _SwitchTileRow(
        title: l10n.ccClipboardTitle,
        subtitle: l10n.ccClipboardSubtitle,
        value: clipboardSyncEnabled,
        switchKey: clipboardSyncSwitchKey,
        onChanged: onToggleClipboardSync,
      ),
      const SizedBox(height: 10),
      Row(
        children: [
          Expanded(
            child: _IosCcActionButton(
              key: pasteToRemoteButtonKey,
              label: l10n.iosCcPasteToRemoteBtn,
              icon: Icons.content_paste_go_rounded,
              textColor: glass.brandOrbitStart,
              backgroundColor: glass.brandSoft,
              borderColor: glass.brandOrbitStart.withAlpha(110),
              onPressed: pasteToRemoteEnabled ? onPasteToRemote : null,
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: _IosCcActionButton(
              key: openKeyboardButtonKey,
              label: l10n.iosCcOpenKeyboardBtn,
              icon: Icons.keyboard_alt_outlined,
              textColor: glass.textPrimary,
              backgroundColor: glass.glassElevated,
              borderColor: glass.divider,
              onPressed: onOpenSoftKeyboard,
            ),
          ),
        ],
      ),
      const SizedBox(height: 6),
      Text(
        l10n.iosCcPasteToRemoteSubtitle,
        style: TextStyle(fontSize: 10.5, color: glass.textSecondary),
      ),
      if (onTogglePromptBarVisible != null) ...[
        Divider(height: 18, color: glass.divider),
        _SwitchTileRow(
          title: l10n.iosCcPromptBarVisibleTitle,
          subtitle: l10n.iosCcPromptBarVisibleSubtitle,
          value: promptBarVisible,
          switchKey: promptBarVisibleSwitchKey,
          onChanged: onTogglePromptBarVisible!,
        ),
      ],
      if (onOpenComboEditor != null) ...[
        const SizedBox(height: 8),
        _IosCcActionButton(
          key: customizeCombosButtonKey,
          label: l10n.iosCcCustomizeCombosBtn,
          icon: Icons.keyboard_command_key_rounded,
          textColor: glass.brandOrbitStart,
          backgroundColor: glass.brandSoft,
          borderColor: glass.brandOrbitStart.withAlpha(110),
          onPressed: onOpenComboEditor,
        ),
      ],
      const SizedBox(height: 10),
      Container(
        key: ios6ReservedHintKey,
        padding: const EdgeInsets.all(10),
        decoration: BoxDecoration(
          color: externalPeripherals.hasAnyPeripheral
              ? glass.mintSoft
              : (glass.isDark
                  ? const Color.fromRGBO(255, 255, 255, 0.03)
                  : const Color.fromRGBO(255, 255, 255, 0.72)),
          borderRadius: BorderRadius.circular(11),
          border: Border.all(
            color: externalPeripherals.hasAnyPeripheral
                ? glass.mint.withAlpha(120)
                : glass.divider,
          ),
        ),
        child: Row(
          children: [
            Icon(
              externalPeripherals.hasAnyPeripheral
                  ? Icons.bluetooth_connected_rounded
                  : Icons.keyboard_alt_outlined,
              size: 16,
              color: externalPeripherals.hasAnyPeripheral
                  ? glass.mint
                  : glass.textMuted,
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    externalPeripherals.hasAnyPeripheral
                        ? (externalPeripherals.hasExternalMouse
                            ? l10n.iosExternalInputBadge
                            : l10n.iosExternalKeyboardOnlyBadge)
                        : l10n.iosCcExternalPeripheralsHintTitle,
                    style: TextStyle(
                      fontSize: 11.5,
                      fontWeight: FontWeight.w600,
                      color: externalPeripherals.hasAnyPeripheral
                          ? glass.mint
                          : glass.textSecondary,
                    ),
                  ),
                  Text(
                    externalPeripherals.hasExternalKeyboard &&
                            externalPeripherals.hasExternalMouse
                        ? l10n.iosExternalInputStatusBoth
                        : externalPeripherals.hasExternalKeyboard
                            ? l10n.iosExternalInputStatusKeyboard
                            : externalPeripherals.hasExternalMouse
                                ? l10n.iosExternalInputStatusMouse
                                : l10n.iosExternalInputStatusNone,
                    style: TextStyle(
                      fontSize: 10.5,
                      color: externalPeripherals.hasAnyPeripheral
                          ? glass.textSecondary
                          : glass.textMuted,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    ]);
  }

  Widget _buildGroup4SecurityShield(
    VibeGlassTheme glass,
    VibeStrings l10n,
    Color bg,
  ) {
    return _groupCard(glass, bg, [
      _SwitchTileRow(
        title: l10n.ccPrivacyTitle,
        subtitle: privacyModeAvailable
            ? l10n.ccPrivacySubtitleAvailable
            : l10n.ccPrivacySubtitleUnavailable,
        value: privacyModeActive,
        switchKey: privacySwitchKey,
        activeAccent: glass.coral,
        onChanged: privacyModeAvailable ? onTogglePrivacyMode : null,
      ),
      Divider(height: 16, color: glass.divider),
      _SwitchTileRow(
        title: l10n.ccMuteRemoteTitle,
        subtitle: remoteMuted ? l10n.ccMuteRemoteOn : l10n.ccMuteRemoteOff,
        value: remoteMuted,
        switchKey: muteSwitchKey,
        onChanged: onToggleRemoteMuted,
      ),
      Divider(height: 16, color: glass.divider),
      _SwitchTileRow(
        title: l10n.ccLockAfterEndTitle,
        subtitle: l10n.ccLockAfterEndSubtitle,
        value: lockAfterDisconnect,
        switchKey: lockAfterDisconnectKey,
        onChanged: onToggleLockAfterDisconnect,
      ),
      const SizedBox(height: 10),
      _IosCcActionButton(
        key: lockScreenNowKey,
        label: l10n.iosCcLockScreenNowBtn,
        icon: Icons.lock_outline_rounded,
        textColor: glass.coral,
        backgroundColor: glass.coralSoft,
        borderColor: glass.coral.withAlpha(115),
        onPressed: onLockScreenNow,
      ),
    ]);
  }

  Widget _buildGroup5DevTools(
    VibeGlassTheme glass,
    VibeStrings l10n,
    Color bg,
  ) {
    return _groupCard(glass, bg, [
      Row(
        children: [
          Expanded(
            child: _DevToolActionTile(
              key: portForwardTileKey,
              icon: Icons.lan_rounded,
              label: l10n.ccPortForward,
              onTap: onOpenPortForward,
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: _DevToolActionTile(
              key: fileTransferTileKey,
              icon: Icons.folder_open_rounded,
              label: l10n.ccFileTransfer,
              onTap: onOpenFileTransfer,
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: _DevToolActionTile(
              key: terminalTileKey,
              icon: Icons.terminal_rounded,
              label: l10n.ccTerminal,
              onTap: onOpenTerminal,
            ),
          ),
        ],
      ),
      const SizedBox(height: 10),
      InkWell(
        key: diagnosticsTileKey,
        onTap: onOpenDiagnostics,
        borderRadius: BorderRadius.circular(12),
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 48),
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
            decoration: BoxDecoration(
              color: glass.brandSoft,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(
                color: glass.brandOrbitStart.withAlpha(105),
              ),
            ),
            child: Row(
              children: [
                Icon(
                  Icons.hub_outlined,
                  size: 18,
                  color: glass.brandOrbitStart,
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        l10n.iosCcDiagnosticsTile,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 12.5,
                          fontWeight: FontWeight.w700,
                          color: glass.brandOrbitStart,
                        ),
                      ),
                      Text(
                        l10n.iosCcDiagnosticsSubtitle,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 10.5,
                          color: glass.textSecondary,
                        ),
                      ),
                    ],
                  ),
                ),
                Icon(
                  Icons.chevron_right_rounded,
                  size: 18,
                  color: glass.brandOrbitStart,
                ),
              ],
            ),
          ),
        ),
      ),
    ]);
  }
}

class _SwitchTileRow extends StatelessWidget {
  const _SwitchTileRow({
    required this.title,
    required this.subtitle,
    required this.value,
    required this.switchKey,
    required this.onChanged,
    this.activeAccent,
  });

  final String title;
  final String subtitle;
  final bool value;
  final Key switchKey;
  final ValueChanged<bool>? onChanged;
  final Color? activeAccent;

  @override
  Widget build(BuildContext context) {
    final glass = VibeGlassTheme.of(context);
    return Row(
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                title,
                style: TextStyle(
                  fontSize: 12.5,
                  fontWeight: FontWeight.w600,
                  color: glass.textPrimary,
                ),
              ),
              const SizedBox(height: 1),
              Text(
                subtitle,
                style: TextStyle(fontSize: 11, color: glass.textSecondary),
              ),
            ],
          ),
        ),
        const SizedBox(width: 8),
        Switch.adaptive(
          key: switchKey,
          value: value,
          activeTrackColor: activeAccent,
          onChanged: onChanged,
        ),
      ],
    );
  }
}

class _SegmentChoiceButton extends StatelessWidget {
  const _SegmentChoiceButton({
    super.key,
    required this.label,
    required this.selected,
    required this.onTap,
    this.icon,
  });

  final String label;
  final bool selected;
  final VoidCallback onTap;
  final IconData? icon;

  @override
  Widget build(BuildContext context) {
    final glass = VibeGlassTheme.of(context);
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(11),
      child: ConstrainedBox(
        constraints: const BoxConstraints(minWidth: 44, minHeight: 44),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 8),
          decoration: BoxDecoration(
            color: selected ? glass.brandSoft : glass.glassElevated,
            borderRadius: BorderRadius.circular(11),
            border: Border.all(
              color: selected
                  ? glass.brandOrbitStart.withAlpha(150)
                  : glass.divider,
              width: selected ? 1.2 : 1,
            ),
          ),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            mainAxisSize: MainAxisSize.min,
            children: [
              if (icon != null) ...[
                Icon(
                  icon,
                  size: 14,
                  color: selected ? glass.brandOrbitStart : glass.textSecondary,
                ),
                const SizedBox(width: 5),
              ],
              Flexible(
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontSize: 11.5,
                    fontWeight: selected ? FontWeight.w700 : FontWeight.w600,
                    color:
                        selected ? glass.brandOrbitStart : glass.textPrimary,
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

class _DevToolActionTile extends StatelessWidget {
  const _DevToolActionTile({
    super.key,
    required this.icon,
    required this.label,
    required this.onTap,
  });

  final IconData icon;
  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final glass = VibeGlassTheme.of(context);
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(12),
      child: ConstrainedBox(
        constraints: const BoxConstraints(minWidth: 44, minHeight: 56),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 8),
          decoration: BoxDecoration(
            color: glass.glassElevated,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: glass.divider),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(icon, size: 18, color: glass.textPrimary),
              const SizedBox(height: 4),
              Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: 11,
                  fontWeight: FontWeight.w600,
                  color: glass.textPrimary,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _IosCcActionButton extends StatelessWidget {
  const _IosCcActionButton({
    super.key,
    required this.label,
    required this.icon,
    required this.textColor,
    required this.backgroundColor,
    required this.borderColor,
    required this.onPressed,
  });

  final String label;
  final IconData icon;
  final Color textColor;
  final Color backgroundColor;
  final Color borderColor;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) {
    return Opacity(
      opacity: onPressed != null ? 1.0 : 0.45,
      child: InkWell(
        onTap: onPressed,
        borderRadius: BorderRadius.circular(12),
        child: ConstrainedBox(
          constraints: const BoxConstraints(minWidth: 44, minHeight: 44),
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 10),
            decoration: BoxDecoration(
              color: backgroundColor,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: borderColor),
            ),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Icon(icon, size: 16, color: textColor),
                const SizedBox(width: 6),
                Flexible(
                  child: Text(
                    label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                      color: textColor,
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
