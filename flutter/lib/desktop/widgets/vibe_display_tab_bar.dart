import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_hbb/common.dart';
import 'package:flutter_hbb/common/shared_state.dart';
import 'package:flutter_hbb/common/vibe_display_utils.dart';
import 'package:flutter_hbb/common/vibe_glass/vibe_glass_theme.dart';
import 'package:flutter_hbb/common/vibe_l10n/vibe_l10n.dart';
import 'package:flutter_hbb/common/widgets/keyboard_shortcuts/display.dart';
import 'package:flutter_hbb/common/widgets/toolbar.dart'
    show allowDisplaySwitchInPrivacyMode;
import 'package:flutter_hbb/consts.dart';
import 'package:flutter_hbb/desktop/widgets/vibe_network_hud.dart';
import 'package:flutter_hbb/models/model.dart';
import 'package:flutter_hbb/models/platform_model.dart';
import 'package:get/get.dart';
import 'package:provider/provider.dart';

/// Live session adapter connecting [RemotePage]'s [FFI] state to [VibeDisplayTabBar].
class VibeRemoteDisplayTabBar extends StatefulWidget {
  const VibeRemoteDisplayTabBar({
    super.key,
    required this.id,
    required this.ffi,
    this.showOrbRecallButton = false,
    this.orbShortcutHint,
    this.onRecallOrb,
    this.controlCenterExpanded = false,
    this.onToggleControlCenter,
    this.sessionStartedAt,
    this.switchPrevShortcutHintOverride,
    this.switchNextShortcutHintOverride,
    this.inputEscaped = false,
    this.onResumeEscapedInput,
    this.onHudTap,
    this.diagnosticsOpen = false,
    this.onPopupMenuOpenChanged,
  });

  final String id;
  final FFI ffi;
  final bool showOrbRecallButton;
  final String? orbShortcutHint;
  final VoidCallback? onRecallOrb;
  final bool controlCenterExpanded;
  final VoidCallback? onToggleControlCenter;
  final DateTime? sessionStartedAt;
  final String? switchPrevShortcutHintOverride;
  final String? switchNextShortcutHintOverride;
  final bool inputEscaped;
  final VoidCallback? onResumeEscapedInput;
  final VoidCallback? onHudTap;
  final bool diagnosticsOpen;
  final ValueChanged<bool>? onPopupMenuOpenChanged;

  @override
  State<VibeRemoteDisplayTabBar> createState() =>
      _VibeRemoteDisplayTabBarState();
}

class _VibeRemoteDisplayTabBarState extends State<VibeRemoteDisplayTabBar> {
  Set<String>? _pendingAutoSwitchPrevVirtualKeys;
  Timer? _pendingAutoSwitchTimer;

  @override
  void didUpdateWidget(covariant VibeRemoteDisplayTabBar oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.id != widget.id || oldWidget.ffi != widget.ffi) {
      _cancelPendingAutoSwitch();
    }
  }

  @override
  void dispose() {
    _cancelPendingAutoSwitch();
    super.dispose();
  }

  void _cancelPendingAutoSwitch() {
    _pendingAutoSwitchTimer?.cancel();
    _pendingAutoSwitchTimer = null;
    _pendingAutoSwitchPrevVirtualKeys = null;
  }

  Resolution? _resolveLocalLogical(BuildContext context) {
    final flutterView = View.maybeOf(context);
    final displaySize = flutterView?.display.size;
    final dpr = flutterView?.display.devicePixelRatio ??
        MediaQuery.maybeDevicePixelRatioOf(context) ??
        1.0;
    String? mainDisplayJson;
    if (displaySize == null || displaySize.isEmpty) {
      try {
        mainDisplayJson = bind.mainGetMainDisplay();
      } catch (_) {
        mainDisplayJson = null;
      }
    }
    return resolveLocalLogicalResolution(
      displayPhysicalSize: displaySize,
      devicePixelRatio: dpr,
      mainDisplayJson: mainDisplayJson,
      isMacOSHost: isMacOS,
    );
  }

  String? _safeShortcutHint(String actionId) {
    try {
      return ShortcutDisplay.formatFor(actionId);
    } catch (_) {
      return null;
    }
  }

  void _handleSwitchDisplay(int displayIndex) {
    final pi = widget.ffi.ffiModel.pi;
    final privacyMode = PrivacyModeState.find(widget.id).value;
    if (privacyMode.isNotEmpty &&
        !allowDisplaySwitchInPrivacyMode(pi, privacyMode)) {
      return;
    }
    if (displayIndex == pi.currentDisplay) return;
    openMonitorInTheSameTab(displayIndex, widget.ffi, pi,
        updateCursorPos: false);
  }

  void _handleDetachDisplay(int displayIndex) {
    final pi = widget.ffi.ffiModel.pi;
    final privacyMode = PrivacyModeState.find(widget.id).value;
    if (!pi.isSupportMultiDisplay || pi.displays.length <= 1) return;
    if (privacyMode.isNotEmpty &&
        !allowDisplaySwitchInPrivacyMode(pi, privacyMode)) {
      return;
    }
    final peerSessionCount = bind.peerGetSessionsCount(
      id: widget.ffi.id,
      connType: widget.ffi.connType.index,
    );
    final switchBack = pickAdjacentDisplayAfterDetach(
      detachedDisplay: displayIndex,
      currentDisplay: pi.currentDisplay,
      displayCount: pi.displays.length,
      peerSessionCount: peerSessionCount,
    );
    if (switchBack != null) {
      openMonitorInTheSameTab(switchBack, widget.ffi, pi,
          updateCursorPos: false);
    }
    openMonitorInNewTabOrWindow(displayIndex, widget.ffi.id, pi);
  }

  void _handleChangeResolution(int width, int height) {
    final pi = widget.ffi.ffiModel.pi;
    if (pi.currentDisplay == kAllDisplayValue) return;
    unawaited(bind.sessionChangeResolution(
      sessionId: widget.ffi.sessionId,
      display: pi.currentDisplay,
      width: width,
      height: height,
    ));
  }

  void _handleCreateVirtualDisplay(int width, int height, bool hidpi) {
    final pi = widget.ffi.ffiModel.pi;
    final existingVirtual = parseMacosVirtualDisplays(pi.platformAdditions);
    _pendingAutoSwitchTimer?.cancel();
    _pendingAutoSwitchPrevVirtualKeys =
        collectVirtualDisplayKeys(existingVirtual);
    _pendingAutoSwitchTimer = Timer(const Duration(seconds: 5), () {
      _pendingAutoSwitchPrevVirtualKeys = null;
      _pendingAutoSwitchTimer = null;
    });

    unawaited(bind.sessionSetCommon(
      sessionId: widget.ffi.sessionId,
      key: kSessionCommonCreateVirtualDisplay,
      value: encodeCreateVirtualDisplayPayload(
        width: width,
        height: height,
        hidpi: hidpi,
      ),
    ));
    showToast(VibeL10n.current.displayVirtualCreatingToast);
  }

  void _handleRemoveVirtualDisplay(int slot) {
    final pi = widget.ffi.ffiModel.pi;
    final displays = pi.displays.toList(growable: false);
    final virtualDisplays = parseMacosVirtualDisplays(pi.platformAdditions);
    final fallback = pickFallbackDisplayAfterVirtualRemove(
      removingSlot: slot,
      currentDisplay: pi.currentDisplay,
      displays: displays,
      virtualDisplays: virtualDisplays,
    );
    if (fallback != null && fallback != pi.currentDisplay) {
      openMonitorInTheSameTab(fallback, widget.ffi, pi, updateCursorPos: false);
    }
    unawaited(bind.sessionToggleVirtualDisplay(
      sessionId: widget.ffi.sessionId,
      index: slot,
      on: false,
    ));
    showToast(VibeL10n.current.displayVirtualRemovingToast);
  }

  void _handleRemoveAllVirtualDisplays() {
    final pi = widget.ffi.ffiModel.pi;
    final displays = pi.displays.toList(growable: false);
    final virtualDisplays = parseMacosVirtualDisplays(pi.platformAdditions);
    final fallback = pickFallbackDisplayAfterVirtualRemove(
      removingSlot: null,
      currentDisplay: pi.currentDisplay,
      displays: displays,
      virtualDisplays: virtualDisplays,
      removeAll: true,
    );
    if (fallback != null && fallback != pi.currentDisplay) {
      openMonitorInTheSameTab(fallback, widget.ffi, pi, updateCursorPos: false);
    }
    unawaited(bind.sessionToggleVirtualDisplay(
      sessionId: widget.ffi.sessionId,
      index: kAllVirtualDisplay,
      on: false,
    ));
    showToast(VibeL10n.current.displayVirtualRemovingToast);
  }

  @override
  Widget build(BuildContext context) {
    final ffiModel = Provider.of<FfiModel>(context);
    final pi = ffiModel.pi;
    final currentDisplayState = CurrentDisplayState.find(widget.id);
    final privacyModeState = PrivacyModeState.find(widget.id);

    return Obx(() {
      final displays = pi.displays.toList(growable: false);
      final currentDisplay = currentDisplayState.value;
      final privacyMode = privacyModeState.value;
      final canSwitch = privacyMode.isEmpty ||
          allowDisplaySwitchInPrivacyMode(pi, privacyMode);
      final canDetach = pi.isSupportMultiDisplay && displays.length > 1;

      final prevHint = widget.switchPrevShortcutHintOverride != null
          ? (widget.switchPrevShortcutHintOverride!.trim().isEmpty
              ? null
              : widget.switchPrevShortcutHintOverride!.trim())
          : _safeShortcutHint(kShortcutActionSwitchDisplayPrev);
      final nextHint = widget.switchNextShortcutHintOverride != null
          ? (widget.switchNextShortcutHintOverride!.trim().isEmpty
              ? null
              : widget.switchNextShortcutHintOverride!.trim())
          : _safeShortcutHint(kShortcutActionSwitchDisplayNext);

      final activeDisplay =
          (currentDisplay >= 0 && currentDisplay < displays.length)
              ? displays[currentDisplay]
              : null;
      final activeDisplayPhysicalHiDpi = activeDisplay == null
          ? null
          : resolveDisplayPhysicalHiDpi(
              display: activeDisplay,
              displayIndex: currentDisplay,
              platformAdditions: pi.platformAdditions,
            );
      final supportVirtualDisplay =
          pi.platformAdditions[kPlatformAdditionsSupportVirtualDisplay] == true;
      final macosVirtualDisplays =
          parseMacosVirtualDisplays(pi.platformAdditions);
      final maxVirtualDisplays =
          parseMacosVirtualDisplayMaxCount(pi.platformAdditions);
      final canManageVirtualDisplays = ffiModel.keyboard && !ffiModel.viewOnly;

      final pendingPrevKeys = _pendingAutoSwitchPrevVirtualKeys;
      if (pendingPrevKeys != null) {
        final newDisplayIdx = findNewlyAddedVirtualDisplayIndex(
          displays: displays,
          virtualDisplays: macosVirtualDisplays,
          previousVirtualKeys: pendingPrevKeys,
        );
        if (newDisplayIdx != null) {
          _cancelPendingAutoSwitch();
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (!mounted) return;
            _handleSwitchDisplay(newDisplayIdx);
          });
        }
      }

      String peerTitle = '';
      try {
        peerTitle = bind.mainGetPeerOptionSync(id: widget.id, key: 'alias').trim();
      } catch (_) {}
      if (peerTitle.isEmpty) {
        peerTitle = pi.hostname.trim();
      }

      return VibeDisplayTabBar(
        displays: displays,
        currentDisplay: currentDisplay,
        peerTitle: peerTitle,
        privacyModeActive: privacyMode.isNotEmpty,
        sessionStartedAt: widget.sessionStartedAt,
        controlCenterExpanded: widget.controlCenterExpanded,
        onToggleControlCenter: widget.onToggleControlCenter,
        resolutions: pi.resolutions,
        canSwitchDisplay: canSwitch,
        canDetachDisplay: canDetach,
        canChangeResolution: ffiModel.keyboard,
        isVirtualDisplayResolution: ffiModel.isVirtualDisplayResolution,
        isOriginalResolutionSet: ffiModel.isOriginalResolutionSet,
        isOriginalResolution: ffiModel.isOriginalResolution,
        localLogicalResolution: _resolveLocalLogical(context),
        activeDisplayPhysicalHiDpi: activeDisplayPhysicalHiDpi,
        showVirtualDisplayButton: supportVirtualDisplay,
        macosVirtualDisplays: macosVirtualDisplays,
        maxVirtualDisplays: maxVirtualDisplays,
        canManageVirtualDisplays: canManageVirtualDisplays,
        qualityMonitorModel: widget.ffi.qualityMonitorModel,
        switchPrevShortcutHint: prevHint,
        switchNextShortcutHint: nextHint,
        onSwitchDisplay: _handleSwitchDisplay,
        onDetachDisplay: _handleDetachDisplay,
        onChangeResolution: _handleChangeResolution,
        onCreateVirtualDisplay: _handleCreateVirtualDisplay,
        onRemoveVirtualDisplay: _handleRemoveVirtualDisplay,
        onRemoveAllVirtualDisplays: _handleRemoveAllVirtualDisplays,
        showOrbRecallButton: widget.showOrbRecallButton,
        orbShortcutHint: widget.orbShortcutHint,
        onRecallOrb: widget.onRecallOrb,
        inputEscaped: widget.inputEscaped,
        onResumeEscapedInput: widget.onResumeEscapedInput,
        onHudTap: widget.onHudTap,
        diagnosticsOpen: widget.diagnosticsOpen,
        onPopupMenuOpenChanged: widget.onPopupMenuOpenChanged,
      );
    });
  }
}

/// Ultra-thin Liquid Glass multi-display tab bar for macOS remote desktop sessions.
///
/// Positioned directly above the remote video canvas (38px height) so it never
/// occludes the remote macOS menu bar. Avoids per-frame [BackdropFilter] passes
/// to keep 60fps remote video playback smooth.
class VibeDisplayTabBar extends StatelessWidget {
  const VibeDisplayTabBar({
    super.key,
    required this.displays,
    required this.currentDisplay,
    this.peerTitle = '',
    this.privacyModeActive = false,
    this.sessionStartedAt,
    this.controlCenterExpanded = false,
    this.onToggleControlCenter,
    this.resolutions = const [],
    this.canSwitchDisplay = true,
    this.canDetachDisplay = true,
    this.canChangeResolution = true,
    this.isVirtualDisplayResolution = false,
    this.isOriginalResolutionSet = false,
    this.isOriginalResolution = true,
    this.localLogicalResolution,
    this.activeDisplayPhysicalHiDpi,
    this.showVirtualDisplayButton = false,
    this.macosVirtualDisplays = const <VibeMacosVirtualDisplayInfo>[],
    this.maxVirtualDisplays = kDefaultMacosVirtualDisplayMaxCount,
    this.canManageVirtualDisplays = true,
    this.qualityMonitorModel,
    this.switchPrevShortcutHint,
    this.switchNextShortcutHint,
    this.onSwitchDisplay,
    this.onDetachDisplay,
    this.onChangeResolution,
    this.onVirtualDisplayPressed,
    this.onCreateVirtualDisplay,
    this.onRemoveVirtualDisplay,
    this.onRemoveAllVirtualDisplays,
    this.showOrbRecallButton = false,
    this.orbShortcutHint,
    this.onRecallOrb,
    this.inputEscaped = false,
    this.onResumeEscapedInput,
    this.onHudTap,
    this.diagnosticsOpen = false,
    this.onPopupMenuOpenChanged,
  });

  final List<Display> displays;
  final int currentDisplay;
  final String peerTitle;
  final bool privacyModeActive;
  final DateTime? sessionStartedAt;
  final bool controlCenterExpanded;
  final VoidCallback? onToggleControlCenter;
  final List<Resolution> resolutions;
  final bool canSwitchDisplay;
  final bool canDetachDisplay;
  final bool canChangeResolution;
  final bool isVirtualDisplayResolution;
  final bool isOriginalResolutionSet;
  final bool isOriginalResolution;
  final Resolution? localLogicalResolution;
  final bool? activeDisplayPhysicalHiDpi;
  final bool showVirtualDisplayButton;
  final List<VibeMacosVirtualDisplayInfo> macosVirtualDisplays;
  final int maxVirtualDisplays;
  final bool canManageVirtualDisplays;
  final QualityMonitorModel? qualityMonitorModel;
  final String? switchPrevShortcutHint;
  final String? switchNextShortcutHint;
  final ValueChanged<int>? onSwitchDisplay;
  final ValueChanged<int>? onDetachDisplay;
  final void Function(int width, int height)? onChangeResolution;
  final VoidCallback? onVirtualDisplayPressed;
  final void Function(int width, int height, bool hidpi)?
      onCreateVirtualDisplay;
  final ValueChanged<int>? onRemoveVirtualDisplay;
  final VoidCallback? onRemoveAllVirtualDisplays;
  final bool showOrbRecallButton;
  final String? orbShortcutHint;
  final VoidCallback? onRecallOrb;
  final bool inputEscaped;
  final VoidCallback? onResumeEscapedInput;
  final VoidCallback? onHudTap;
  final bool diagnosticsOpen;
  final ValueChanged<bool>? onPopupMenuOpenChanged;

  static const Key barKey = Key('vibe_display_tab_bar');
  static const Key allDisplaysTabKey = Key('vibe_display_tab_all');
  static const Key addVirtualDisplayKey = Key('vibe_display_add_virtual');
  static const Key addVirtualLocalKey = Key('vibe_virtual_add_local');
  static const Key removeAllVirtualKey = Key('vibe_virtual_remove_all');
  static const Key virtualLimitReachedKey = Key('vibe_virtual_limit_reached');
  static const Key virtualHeadlessHintKey = Key('vibe_virtual_headless_hint');
  static const Key hidpiCapsuleKey = Key('vibe_hidpi_capsule');
  static const Key hidpiMatchLocalKey = Key('vibe_hidpi_match_local');
  static const Key hidpiRestoreOriginalKey = Key('vibe_hidpi_restore_original');
  static const Key hudSlotKey = Key('vibe_tab_bar_hud_slot');
  static const Key recallOrbButtonKey = Key('vibe_tab_bar_recall_orb');
  static const Key controlCenterButtonKey = Key('vibe_tab_bar_control_center');
  static const Key privacyShieldIndicatorKey =
      Key('vibe_tab_bar_privacy_shield');
  static const Key escapedInputPillKey = Key('vibe_display_bar_escaped_pill');

  static Key displayTabKey(int index) => Key('vibe_display_tab_$index');
  static Key detachButtonKey(int index) => Key('vibe_display_detach_$index');
  static Key addVirtualPresetKey(int width, int height) =>
      Key('vibe_virtual_add_${width}x$height');
  static Key removeVirtualSlotKey(int slot) =>
      Key('vibe_virtual_remove_slot_$slot');
  static Key removeVirtualTabKey(int slot) =>
      Key('vibe_virtual_tab_remove_$slot');
  static Key virtualTabBadgeKey(int index) =>
      Key('vibe_virtual_tab_badge_$index');

  Display? get _activeDisplay {
    if (currentDisplay == kAllDisplayValue) return null;
    if (currentDisplay >= 0 && currentDisplay < displays.length) {
      return displays[currentDisplay];
    }
    return null;
  }

  bool get _showHiDpiCapsule =>
      canChangeResolution &&
      currentDisplay != kAllDisplayValue &&
      _activeDisplay != null &&
      (isVirtualDisplayResolution || resolutions.length > 1);

  String? _shortcutHintSuffix(VibeStrings l10n) {
    final prev = switchPrevShortcutHint?.trim() ?? '';
    final next = switchNextShortcutHint?.trim() ?? '';
    if (prev.isNotEmpty && next.isNotEmpty) {
      return l10n.displaySwitchShortcutBoth(prev, next);
    }
    if (next.isNotEmpty) {
      return l10n.displaySwitchShortcutSingle(next);
    }
    if (prev.isNotEmpty) {
      return l10n.displaySwitchShortcutSingle(prev);
    }
    return null;
  }

  @override
  Widget build(BuildContext context) {
    final glass = VibeGlassTheme.of(context);
    final l10n = context.vibeL10n;
    final primaryIndex = resolvePrimaryDisplayIndex(displays);
    final shortcutHint = _shortcutHintSuffix(l10n);
    final canDetachTab =
        canDetachDisplay && canSwitchDisplay && displays.length > 1;
    final showAllPill = displays.length > 1 && canDetachDisplay;

    final barBg = glass.isDark
        ? const Color(0xFF14171F)
        : const Color(0xFFECEEF3);

    return RepaintBoundary(
      child: Container(
        key: barKey,
        height: kVibeDisplayTabBarHeight,
        decoration: BoxDecoration(
          color: barBg,
          border: Border(
            bottom: BorderSide(
              color: glass.borderHairline,
              width: 1,
            ),
          ),
        ),
        padding: const EdgeInsets.symmetric(horizontal: 10),
        child: LayoutBuilder(
          builder: (context, constraints) {
            final budget = _computeTabBarBudget(
              innerWidth: constraints.maxWidth.isFinite
                  ? constraints.maxWidth
                  : 1280.0,
              hasPeerTitle: peerTitle.trim().isNotEmpty,
              privacyModeActive: privacyModeActive,
              inputEscaped: inputEscaped,
              hasHiDpiCapsule: _showHiDpiCapsule,
              hasQualityHud: qualityMonitorModel != null,
              hasSessionDuration: sessionStartedAt != null,
              hasControlCenterButton: onToggleControlCenter != null,
              hasRecallOrbButton:
                  onToggleControlCenter == null && showOrbRecallButton,
            );
            final showPeerCluster = budget.showPeerTitle;
            return Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (showPeerCluster) ...[
                  Center(
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        ConstrainedBox(
                          constraints: BoxConstraints(
                            maxWidth: budget.peerTitleMaxWidth,
                          ),
                          child: Text(
                            peerTitle.trim(),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.w600,
                              color: glass.textPrimary,
                            ),
                          ),
                        ),
                        if (privacyModeActive) ...[
                          const SizedBox(width: 6),
                          Tooltip(
                            message: l10n.ccTabPrivacyBadge,
                            child: Icon(
                              Icons.shield_rounded,
                              key: privacyShieldIndicatorKey,
                              size: 13.5,
                              color: glass.coral,
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                  const SizedBox(width: 10),
                ] else if (privacyModeActive) ...[
                  Center(
                    child: Tooltip(
                      message: l10n.ccTabPrivacyBadge,
                      child: Icon(
                        Icons.shield_rounded,
                        key: privacyShieldIndicatorKey,
                        size: 13.5,
                        color: glass.coral,
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                ],
                Expanded(
                  child: SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    physics: const ClampingScrollPhysics(),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.end,
                      children: [
                        for (int i = 0; i < displays.length; i++) ...[
                          () {
                            final virtualInfo = findVirtualDisplayForDisplay(
                              displays[i],
                              macosVirtualDisplays,
                            );
                            final canRemoveVirtualTab = virtualInfo != null &&
                                !virtualInfo.headless &&
                                displays.length > 1 &&
                                canManageVirtualDisplays &&
                                onRemoveVirtualDisplay != null;
                            return _DisplayTabPill(
                              key: displayTabKey(i),
                              index: i,
                              display: displays[i],
                              isPrimary: i == primaryIndex,
                              selected: currentDisplay == i,
                              canSwitch: canSwitchDisplay,
                              canDetach: canDetachTab,
                              shortcutHint: shortcutHint,
                              virtualDisplayInfo: virtualInfo,
                              onTap: canSwitchDisplay
                                  ? () => onSwitchDisplay?.call(i)
                                  : null,
                              onDetach: canDetachTab
                                  ? () => onDetachDisplay?.call(i)
                                  : null,
                              onRemoveVirtual: canRemoveVirtualTab
                                  ? () =>
                                      onRemoveVirtualDisplay!(virtualInfo.slot)
                                  : null,
                            );
                          }(),
                          const SizedBox(width: 4),
                        ],
                        if (showAllPill) ...[
                          Padding(
                            padding: const EdgeInsets.only(bottom: 5),
                            child: _AllDisplaysPill(
                              key: allDisplaysTabKey,
                              selected: currentDisplay == kAllDisplayValue,
                              canSwitch: canSwitchDisplay,
                              displayCount: displays.length,
                              onTap: canSwitchDisplay
                                  ? () =>
                                      onSwitchDisplay?.call(kAllDisplayValue)
                                  : null,
                            ),
                          ),
                          const SizedBox(width: 4),
                        ],
                        if (showVirtualDisplayButton)
                          Padding(
                            padding: const EdgeInsets.only(bottom: 5),
                            child: _AddVirtualDisplayMenuPill(
                              key: addVirtualDisplayKey,
                              localLogicalResolution: localLogicalResolution,
                              macosVirtualDisplays: macosVirtualDisplays,
                              maxVirtualDisplays: maxVirtualDisplays,
                              canManageVirtualDisplays:
                                  canManageVirtualDisplays,
                              onLegacyPressed: onVirtualDisplayPressed,
                              onCreateVirtualDisplay: onCreateVirtualDisplay,
                              onRemoveVirtualDisplay: onRemoveVirtualDisplay,
                              onRemoveAllVirtualDisplays:
                                  onRemoveAllVirtualDisplays,
                              onPopupMenuOpenChanged: onPopupMenuOpenChanged,
                            ),
                          ),
                      ],
                    ),
                  ),
                ),
                if (inputEscaped) ...[
                  const SizedBox(width: 6),
                  Center(
                    child: _EscapedInputPill(
                      key: escapedInputPillKey,
                      onPressed: onResumeEscapedInput,
                    ),
                  ),
                ],
                if (budget.showHiDpi) ...[
                  const SizedBox(width: 6),
                  Center(
                    child: _HiDpiResolutionCapsule(
                      key: hidpiCapsuleKey,
                      activeDisplay: _activeDisplay!,
                      physicalHiDpi: activeDisplayPhysicalHiDpi,
                      resolutions: resolutions,
                      localLogicalResolution: localLogicalResolution,
                      isVirtualDisplayResolution: isVirtualDisplayResolution,
                      isOriginalResolutionSet: isOriginalResolutionSet,
                      isOriginalResolution: isOriginalResolution,
                      onChangeResolution: onChangeResolution,
                      onPopupMenuOpenChanged: onPopupMenuOpenChanged,
                    ),
                  ),
                ],
                if (budget.showHud) ...[
                  const SizedBox(width: 6),
                  Center(
                    child: ConstrainedBox(
                      key: hudSlotKey,
                      constraints: BoxConstraints(maxWidth: budget.hudMaxWidth),
                      child: VibeNetworkHud(
                        qualityMonitorModel: qualityMonitorModel!,
                        onTap: onHudTap,
                        diagnosticsOpen: diagnosticsOpen,
                      ),
                    ),
                  ),
                ],
                if (budget.showSessionDuration) ...[
                  const SizedBox(width: 6),
                  Center(
                    child: _SessionDurationLabel(
                      startedAt: sessionStartedAt!,
                      onTap: onHudTap,
                    ),
                  ),
                ],
                if (onToggleControlCenter != null) ...[
                  const SizedBox(width: 8),
                  Center(
                    child: _ControlCenterCapsuleButton(
                      key: controlCenterButtonKey,
                      expanded: controlCenterExpanded,
                      shortcutHint: orbShortcutHint,
                      onPressed: onToggleControlCenter!,
                    ),
                  ),
                ] else if (showOrbRecallButton) ...[
                  const SizedBox(width: 6),
                  Center(
                    child: _RecallOrbButton(
                      key: recallOrbButtonKey,
                      shortcutHint: orbShortcutHint,
                      onPressed: onRecallOrb,
                    ),
                  ),
                ],
              ],
            );
          },
        ),
      ),
    );
  }
  static _TabBarLayoutBudget _computeTabBarBudget({
    required double innerWidth,
    required bool hasPeerTitle,
    required bool privacyModeActive,
    required bool inputEscaped,
    required bool hasHiDpiCapsule,
    required bool hasQualityHud,
    required bool hasSessionDuration,
    required bool hasControlCenterButton,
    required bool hasRecallOrbButton,
  }) {
    final double minTabWidth =
        innerWidth >= 520 ? 180.0 : (innerWidth >= 360 ? 120.0 : 80.0);
    double mandatory = 0.0;
    if (privacyModeActive) mandatory += 22.0;
    if (inputEscaped) mandatory += 128.0;
    if (hasControlCenterButton) {
      mandatory += 148.0;
    } else if (hasRecallOrbButton) {
      mandatory += 98.0;
    }

    double remaining =
        (innerWidth - minTabWidth - mandatory).clamp(0.0, double.infinity);

    bool showHud = false;
    double hudBaseAlloc = 0.0;
    if (hasQualityHud && remaining >= 96.0) {
      showHud = true;
      hudBaseAlloc = remaining < 128.0 ? remaining : 128.0;
      remaining -= hudBaseAlloc;
    }

    bool showHiDpi = false;
    const double hiDpiSlot = 132.0;
    if (hasHiDpiCapsule && remaining >= hiDpiSlot) {
      showHiDpi = true;
      remaining -= hiDpiSlot;
    }

    bool showPeerTitle = false;
    double peerTitleMaxWidth = 0.0;
    if (hasPeerTitle && remaining >= 90.0) {
      showPeerTitle = true;
      final alloc = remaining.clamp(90.0, 150.0);
      peerTitleMaxWidth = alloc - 10.0;
      remaining -= alloc;
    }

    bool showSessionDuration = false;
    const double durationSlot = 72.0;
    if (hasSessionDuration && remaining >= durationSlot) {
      showSessionDuration = true;
      remaining -= durationSlot;
    }

    final double hudMaxWidth = showHud
        ? ((hudBaseAlloc - 6.0) + remaining).clamp(90.0, 420.0)
        : 0.0;

    return (
      showPeerTitle: showPeerTitle,
      peerTitleMaxWidth: peerTitleMaxWidth,
      showHiDpi: showHiDpi,
      showHud: showHud,
      hudMaxWidth: hudMaxWidth,
      showSessionDuration: showSessionDuration,
    );
  }
}

typedef _TabBarLayoutBudget = ({
  bool showPeerTitle,
  double peerTitleMaxWidth,
  bool showHiDpi,
  bool showHud,
  double hudMaxWidth,
  bool showSessionDuration,
});

class _DisplayTabPill extends StatefulWidget {
  const _DisplayTabPill({
    super.key,
    required this.index,
    required this.display,
    required this.isPrimary,
    required this.selected,
    required this.canSwitch,
    required this.canDetach,
    required this.shortcutHint,
    this.virtualDisplayInfo,
    required this.onTap,
    required this.onDetach,
    this.onRemoveVirtual,
  });

  final int index;
  final Display display;
  final bool isPrimary;
  final bool selected;
  final bool canSwitch;
  final bool canDetach;
  final String? shortcutHint;
  final VibeMacosVirtualDisplayInfo? virtualDisplayInfo;
  final VoidCallback? onTap;
  final VoidCallback? onDetach;
  final VoidCallback? onRemoveVirtual;

  @override
  State<_DisplayTabPill> createState() => _DisplayTabPillState();
}

class _DisplayTabPillState extends State<_DisplayTabPill> {
  bool _hovered = false;
  bool _detachHovered = false;
  bool _removeHovered = false;
  Offset? _dragOriginGlobal;
  Offset? _dragStartGlobal;
  Offset _dragCurrentGlobal = Offset.zero;
  OverlayEntry? _dragOverlayEntry;

  @override
  void didUpdateWidget(covariant _DisplayTabPill oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!widget.canDetach &&
        (_dragOverlayEntry != null ||
            _dragStartGlobal != null ||
            _dragOriginGlobal != null)) {
      _removeDragOverlay();
    }
  }

  @override
  void dispose() {
    _removeDragOverlay();
    super.dispose();
  }

  void _removeDragOverlay() {
    _dragOverlayEntry?.remove();
    _dragOverlayEntry = null;
    _dragOriginGlobal = null;
    _dragStartGlobal = null;
    _dragCurrentGlobal = Offset.zero;
  }

  void _onVerticalDragDown(DragDownDetails details) {
    if (!widget.canDetach) return;
    _dragOriginGlobal = details.globalPosition;
  }

  void _onVerticalDragStart(DragStartDetails details) {
    if (!widget.canDetach) return;
    _dragStartGlobal = _dragOriginGlobal ?? details.globalPosition;
    _dragCurrentGlobal = details.globalPosition;
    _showOrUpdateDragOverlay();
  }

  void _onVerticalDragUpdate(DragUpdateDetails details) {
    if (_dragStartGlobal == null) return;
    _dragCurrentGlobal = details.globalPosition;
    _showOrUpdateDragOverlay();
  }

  void _onVerticalDragEnd(DragEndDetails details) {
    final start = _dragStartGlobal;
    final current = _dragCurrentGlobal;
    _removeDragOverlay();
    if (start == null) return;
    final delta = current - start;
    if (shouldDetachDisplayOnDrag(delta)) {
      widget.onDetach?.call();
    }
  }

  void _onVerticalDragCancel() {
    _removeDragOverlay();
  }

  void _showOrUpdateDragOverlay() {
    final start = _dragStartGlobal;
    if (start == null) return;
    final delta = _dragCurrentGlobal - start;
    final readyToDetach = shouldDetachDisplayOnDrag(delta);
    final label = formatDisplayTabLabel(
      widget.index,
      isPrimary: widget.isPrimary,
      l10n: context.vibeL10n,
    );

    if (_dragOverlayEntry == null) {
      final overlay = Overlay.maybeOf(context, rootOverlay: true);
      if (overlay == null) return;
      _dragOverlayEntry = OverlayEntry(
        builder: (ctx) => _DetachDragPreviewOverlay(
          position: _dragCurrentGlobal,
          label: label,
          readyToDetach: shouldDetachDisplayOnDrag(
            _dragCurrentGlobal - (_dragStartGlobal ?? _dragCurrentGlobal),
          ),
        ),
      );
      overlay.insert(_dragOverlayEntry!);
    } else {
      _dragOverlayEntry!.markNeedsBuild();
    }
    // Keep readyToDetach referenced for semantic clarity.
    assert(readyToDetach == shouldDetachDisplayOnDrag(delta));
  }

  String _buildTooltip(VibeStrings l10n, String label, String resLabel) {
    final lines = <String>[
      resLabel.isNotEmpty ? '$label ($resLabel)' : label,
    ];
    if (!widget.canSwitch) {
      lines.add(l10n.displayPrivacySwitchDisabled);
    } else {
      if (widget.canDetach) {
        lines.add(l10n.displayClickOrDragDetach);
      }
      if (widget.shortcutHint != null && widget.shortcutHint!.isNotEmpty) {
        lines.add(widget.shortcutHint!);
      }
    }
    return lines.join('\n');
  }

  @override
  Widget build(BuildContext context) {
    final glass = VibeGlassTheme.of(context);
    final l10n = context.vibeL10n;
    final label = formatDisplayTabLabel(
      widget.index,
      isPrimary: widget.isPrimary,
      l10n: l10n,
    );
    final logicalRes = logicalResolutionOfDisplay(widget.display);
    final resLabel = formatResolutionLabel(logicalRes.width, logicalRes.height);
    final virtualInfo = widget.virtualDisplayInfo;
    final showDetach = widget.canDetach && (widget.selected || _hovered);
    final showRemoveVirtual = virtualInfo != null &&
        !virtualInfo.headless &&
        widget.onRemoveVirtual != null &&
        (widget.selected || _hovered);

    final Color bgColor;
    final Color borderColor;
    if (widget.selected) {
      bgColor = glass.isDark
          ? const Color(0xFF232630)
          : const Color(0xFFFFFFFF);
      borderColor = glass.isDark
          ? const Color.fromRGBO(255, 255, 255, 0.14)
          : const Color.fromRGBO(15, 23, 42, 0.10);
    } else if (_hovered && widget.canSwitch) {
      bgColor = glass.isDark
          ? const Color.fromRGBO(255, 255, 255, 0.07)
          : const Color.fromRGBO(15, 23, 42, 0.05);
      borderColor = Colors.transparent;
    } else {
      bgColor = Colors.transparent;
      borderColor = Colors.transparent;
    }

    Widget pill = AnimatedContainer(
      duration: const Duration(milliseconds: 130),
      curve: Curves.easeOutCubic,
      height: widget.selected ? 31 : 27,
      margin: EdgeInsets.only(bottom: widget.selected ? 0 : 4),
      padding: EdgeInsets.only(
        left: 10,
        right: (showDetach || showRemoveVirtual) ? 6 : 10,
      ),
      decoration: BoxDecoration(
        color: bgColor,
        borderRadius: widget.selected
            ? const BorderRadius.vertical(top: Radius.circular(8))
            : BorderRadius.circular(7),
        border: widget.selected
            ? Border(
                top: BorderSide(color: borderColor, width: 1),
                left: BorderSide(color: borderColor, width: 1),
                right: BorderSide(color: borderColor, width: 1),
              )
            : null,
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          Icon(
            Icons.desktop_mac_outlined,
            size: 12.5,
            color: widget.selected
                ? glass.textPrimary
                : (widget.canSwitch ? glass.textSecondary : glass.textMuted),
          ),
          const SizedBox(width: 6),
          Text(
            label,
            style: TextStyle(
              fontSize: 11.5,
              fontWeight: widget.selected ? FontWeight.w600 : FontWeight.w500,
              color: widget.canSwitch ? glass.textPrimary : glass.textMuted,
              height: 1.1,
            ),
          ),
          if (virtualInfo != null) ...[
            const SizedBox(width: 5),
            Container(
              key: VibeDisplayTabBar.virtualTabBadgeKey(widget.index),
              padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
              decoration: BoxDecoration(
                color: virtualInfo.headless ? glass.mintSoft : glass.brandSoft,
                borderRadius: BorderRadius.circular(glass.pillRadius),
              ),
              child: Text(
                virtualInfo.headless
                    ? l10n.displayVirtualHeadlessBadge
                    : l10n.displayVirtualBadge,
                style: TextStyle(
                  fontSize: 9.5,
                  fontWeight: FontWeight.w600,
                  color: virtualInfo.headless
                      ? glass.mint
                      : glass.brandOrbitStart,
                  height: 1.1,
                ),
              ),
            ),
          ],
          if (resLabel.isNotEmpty) ...[
            const SizedBox(width: 5),
            Text(
              resLabel,
              style: glass.monoStyle(
                fontSize: 10,
                color:
                    widget.selected ? glass.textSecondary : glass.textMuted,
              ),
            ),
          ],
          if (showDetach) ...[
            const SizedBox(width: 4),
            Tooltip(
              message: l10n.displayDetachTooltip,
              waitDuration: const Duration(milliseconds: 350),
              child: MouseRegion(
                cursor: SystemMouseCursors.click,
                onEnter: (_) => setState(() => _detachHovered = true),
                onExit: (_) => setState(() => _detachHovered = false),
                child: GestureDetector(
                  key: VibeDisplayTabBar.detachButtonKey(widget.index),
                  behavior: HitTestBehavior.opaque,
                  onTap: widget.onDetach,
                  child: Container(
                    width: 18,
                    height: 18,
                    alignment: Alignment.center,
                    decoration: BoxDecoration(
                      color: _detachHovered
                          ? glass.brandOrbitStart
                              .withAlpha(glass.isDark ? 85 : 40)
                          : Colors.transparent,
                      shape: BoxShape.circle,
                    ),
                    child: Icon(
                      Icons.open_in_new_rounded,
                      size: 11.5,
                      color: _detachHovered
                          ? glass.brandOrbitStart
                          : glass.textSecondary,
                    ),
                  ),
                ),
              ),
            ),
          ],
          if (showRemoveVirtual) ...[
            const SizedBox(width: 2),
            Tooltip(
              message: l10n.displayVirtualRemoveTooltip,
              waitDuration: const Duration(milliseconds: 350),
              child: MouseRegion(
                cursor: SystemMouseCursors.click,
                onEnter: (_) => setState(() => _removeHovered = true),
                onExit: (_) => setState(() => _removeHovered = false),
                child: GestureDetector(
                  key: VibeDisplayTabBar.removeVirtualTabKey(virtualInfo.slot),
                  behavior: HitTestBehavior.opaque,
                  onTap: widget.onRemoveVirtual,
                  child: Container(
                    width: 18,
                    height: 18,
                    alignment: Alignment.center,
                    decoration: BoxDecoration(
                      color: _removeHovered
                          ? glass.amber.withAlpha(glass.isDark ? 75 : 38)
                          : Colors.transparent,
                      shape: BoxShape.circle,
                    ),
                    child: Icon(
                      Icons.close_rounded,
                      size: 12,
                      color:
                          _removeHovered ? glass.amber : glass.textSecondary,
                    ),
                  ),
                ),
              ),
            ),
          ],
        ],
      ),
    );

    return Tooltip(
      message: _buildTooltip(l10n, label, resLabel),
      waitDuration: const Duration(milliseconds: 550),
      child: MouseRegion(
        cursor: widget.canSwitch
            ? SystemMouseCursors.click
            : SystemMouseCursors.basic,
        onEnter: (_) => setState(() => _hovered = true),
        onExit: (_) => setState(() => _hovered = false),
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: widget.onTap,
          onVerticalDragDown: widget.canDetach ? _onVerticalDragDown : null,
          onVerticalDragStart: widget.canDetach ? _onVerticalDragStart : null,
          onVerticalDragUpdate: widget.canDetach ? _onVerticalDragUpdate : null,
          onVerticalDragEnd: widget.canDetach ? _onVerticalDragEnd : null,
          onVerticalDragCancel: widget.canDetach ? _onVerticalDragCancel : null,
          child: pill,
        ),
      ),
    );
  }
}

class _DetachDragPreviewOverlay extends StatelessWidget {
  const _DetachDragPreviewOverlay({
    required this.position,
    required this.label,
    required this.readyToDetach,
  });

  final Offset position;
  final String label;
  final bool readyToDetach;

  @override
  Widget build(BuildContext context) {
    final glass = VibeGlassTheme.of(context);
    final surface = glass.isDark
        ? const Color.fromRGBO(22, 30, 48, 0.94)
        : const Color.fromRGBO(255, 255, 255, 0.96);

    return Positioned(
      left: position.dx - 88,
      top: position.dy + 14,
      child: IgnorePointer(
        child: Material(
          color: Colors.transparent,
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
            decoration: BoxDecoration(
              color: surface,
              gradient: readyToDetach
                  ? LinearGradient(
                      colors: [
                        glass.brandOrbitStart.withAlpha(glass.isDark ? 72 : 34),
                        glass.brandOrbitEnd.withAlpha(glass.isDark ? 56 : 28),
                      ],
                    )
                  : null,
              borderRadius: BorderRadius.circular(glass.pillRadius),
              border: Border.all(
                color: readyToDetach
                    ? glass.brandOrbitStart
                    : glass.glassBorderOuter,
                width: readyToDetach ? 1.2 : 1.0,
              ),
              boxShadow: [
                BoxShadow(
                  color: glass.glassShadow,
                  blurRadius: 16,
                  offset: const Offset(0, 6),
                ),
              ],
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  Icons.open_in_new_rounded,
                  size: 13,
                  color: readyToDetach
                      ? glass.brandOrbitStart
                      : glass.textSecondary,
                ),
                const SizedBox(width: 6),
                Text(
                  readyToDetach
                      ? context.vibeL10n.displayDragReleaseDetach(label)
                      : context.vibeL10n.displayDragDownDetach(label),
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
    );
  }
}

class _AllDisplaysPill extends StatefulWidget {
  const _AllDisplaysPill({
    super.key,
    required this.selected,
    required this.canSwitch,
    required this.displayCount,
    required this.onTap,
  });

  final bool selected;
  final bool canSwitch;
  final int displayCount;
  final VoidCallback? onTap;

  @override
  State<_AllDisplaysPill> createState() => _AllDisplaysPillState();
}

class _AllDisplaysPillState extends State<_AllDisplaysPill> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final glass = VibeGlassTheme.of(context);
    final bgColor = widget.selected
        ? Color.alphaBlend(
            glass.brandOrbitStart.withAlpha(glass.isDark ? 48 : 26),
            glass.isDark
                ? const Color.fromRGBO(28, 36, 56, 0.90)
                : const Color.fromRGBO(255, 255, 255, 0.94),
          )
        : (_hovered && widget.canSwitch
            ? (glass.isDark
                ? const Color.fromRGBO(36, 46, 70, 0.84)
                : const Color.fromRGBO(255, 255, 255, 0.88))
            : (glass.isDark
                ? const Color.fromRGBO(24, 32, 50, 0.72)
                : const Color.fromRGBO(255, 255, 255, 0.68)));
    final borderColor = widget.selected
        ? glass.brandOrbitStart.withAlpha(glass.isDark ? 190 : 160)
        : (glass.isDark ? glass.glassBorderInner : glass.glassBorderOuter);

    return Tooltip(
      message: context.vibeL10n.displayAllTooltip(widget.displayCount),
      waitDuration: const Duration(milliseconds: 450),
      child: MouseRegion(
        cursor: widget.canSwitch
            ? SystemMouseCursors.click
            : SystemMouseCursors.basic,
        onEnter: (_) => setState(() => _hovered = true),
        onExit: (_) => setState(() => _hovered = false),
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: widget.onTap,
          child: Container(
            height: 26,
            padding: const EdgeInsets.symmetric(horizontal: 9),
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: bgColor,
              borderRadius: BorderRadius.circular(glass.pillRadius),
              border: Border.all(
                color: borderColor,
                width: widget.selected ? 1.1 : 0.9,
              ),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  Icons.grid_view_rounded,
                  size: 12,
                  color: widget.selected
                      ? glass.brandOrbitStart
                      : glass.textSecondary,
                ),
                const SizedBox(width: 4),
                Text(
                  context.vibeL10n.displayAllLabel,
                  style: TextStyle(
                    fontSize: 11.5,
                    fontWeight:
                        widget.selected ? FontWeight.w600 : FontWeight.w500,
                    color:
                        widget.canSwitch ? glass.textPrimary : glass.textMuted,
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

enum _VirtualDisplayMenuActionType { create, removeSlot, removeAll }

class _VirtualDisplayMenuAction {
  const _VirtualDisplayMenuAction.create({
    required this.width,
    required this.height,
    required this.hidpi,
  })  : type = _VirtualDisplayMenuActionType.create,
        slot = 0;

  const _VirtualDisplayMenuAction.removeSlot(this.slot)
      : type = _VirtualDisplayMenuActionType.removeSlot,
        width = 0,
        height = 0,
        hidpi = false;

  const _VirtualDisplayMenuAction.removeAll()
      : type = _VirtualDisplayMenuActionType.removeAll,
        slot = kAllVirtualDisplay,
        width = 0,
        height = 0,
        hidpi = false;

  final _VirtualDisplayMenuActionType type;
  final int slot;
  final int width;
  final int height;
  final bool hidpi;
}

class _AddVirtualDisplayMenuPill extends StatefulWidget {
  const _AddVirtualDisplayMenuPill({
    super.key,
    required this.localLogicalResolution,
    required this.macosVirtualDisplays,
    required this.maxVirtualDisplays,
    required this.canManageVirtualDisplays,
    this.onLegacyPressed,
    this.onCreateVirtualDisplay,
    this.onRemoveVirtualDisplay,
    this.onRemoveAllVirtualDisplays,
    this.onPopupMenuOpenChanged,
  });

  final Resolution? localLogicalResolution;
  final List<VibeMacosVirtualDisplayInfo> macosVirtualDisplays;
  final int maxVirtualDisplays;
  final bool canManageVirtualDisplays;
  final VoidCallback? onLegacyPressed;
  final void Function(int width, int height, bool hidpi)?
      onCreateVirtualDisplay;
  final ValueChanged<int>? onRemoveVirtualDisplay;
  final VoidCallback? onRemoveAllVirtualDisplays;
  final ValueChanged<bool>? onPopupMenuOpenChanged;

  @override
  State<_AddVirtualDisplayMenuPill> createState() =>
      _AddVirtualDisplayMenuPillState();
}

class _AddVirtualDisplayMenuPillState
    extends State<_AddVirtualDisplayMenuPill> {
  bool _hovered = false;
  bool _menuOpen = false;

  void _setMenuOpen(bool open) {
    if (_menuOpen == open) return;
    _menuOpen = open;
    widget.onPopupMenuOpenChanged?.call(open);
  }

  @override
  void dispose() {
    if (_menuOpen) {
      _menuOpen = false;
      widget.onPopupMenuOpenChanged?.call(false);
    }
    super.dispose();
  }

  Widget _buildPillButton(VibeGlassTheme glass) {
    final bgColor = _hovered
        ? (glass.isDark
            ? const Color.fromRGBO(36, 46, 70, 0.86)
            : const Color.fromRGBO(255, 255, 255, 0.92))
        : (glass.isDark
            ? const Color.fromRGBO(24, 32, 50, 0.65)
            : const Color.fromRGBO(255, 255, 255, 0.64));

    return Container(
      width: 26,
      height: 26,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: bgColor,
        borderRadius: BorderRadius.circular(glass.pillRadius),
        border: Border.all(
          color: _hovered
              ? glass.brandOrbitStart.withAlpha(glass.isDark ? 120 : 90)
              : (glass.isDark
                  ? glass.glassBorderInner
                  : glass.glassBorderOuter),
          width: 0.9,
        ),
      ),
      child: Icon(
        Icons.add_rounded,
        size: 14.5,
        color: _hovered ? glass.textPrimary : glass.textSecondary,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final glass = VibeGlassTheme.of(context);
    final l10n = context.vibeL10n;
    final pill = _buildPillButton(glass);

    if (widget.onCreateVirtualDisplay == null) {
      return Tooltip(
        message: l10n.displayAddVirtualTooltip,
        waitDuration: const Duration(milliseconds: 350),
        child: MouseRegion(
          cursor: SystemMouseCursors.click,
          onEnter: (_) => setState(() => _hovered = true),
          onExit: (_) => setState(() => _hovered = false),
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: widget.onLegacyPressed,
            child: pill,
          ),
        ),
      );
    }

    return Tooltip(
      message: l10n.displayAddVirtualTooltip,
      waitDuration: const Duration(milliseconds: 350),
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        onEnter: (_) => setState(() => _hovered = true),
        onExit: (_) => setState(() => _hovered = false),
        child: PopupMenuButton<_VirtualDisplayMenuAction>(
          tooltip: '',
          padding: EdgeInsets.zero,
          constraints: const BoxConstraints(minWidth: 250, maxWidth: 340),
          offset: const Offset(0, 32),
          color: glass.isDark
              ? const Color(0xFF1A2236)
              : const Color(0xFFFBFCFF),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(14),
            side: BorderSide(
              color: glass.isDark
                  ? glass.glassBorderInner
                  : glass.glassBorderOuter,
            ),
          ),
          onOpened: () => _setMenuOpen(true),
          onCanceled: () => _setMenuOpen(false),
          onSelected: (action) {
            _setMenuOpen(false);
            switch (action.type) {
              case _VirtualDisplayMenuActionType.create:
                widget.onCreateVirtualDisplay?.call(
                  action.width,
                  action.height,
                  action.hidpi,
                );
              case _VirtualDisplayMenuActionType.removeSlot:
                widget.onRemoveVirtualDisplay?.call(action.slot);
              case _VirtualDisplayMenuActionType.removeAll:
                widget.onRemoveAllVirtualDisplays?.call();
            }
          },
          itemBuilder: (ctx) {
            final menuL10n = ctx.vibeL10n;
            final manualDisplays = widget.macosVirtualDisplays
                .where((v) => !v.headless)
                .toList(growable: false);
            final hasHeadless =
                widget.macosVirtualDisplays.any((v) => v.headless);
            final limitReached =
                manualDisplays.length >= widget.maxVirtualDisplays;
            final canCreate =
                widget.canManageVirtualDisplays && !limitReached;
            final presets =
                buildMacosVirtualDisplayPresets(widget.localLogicalResolution);

            final items = <PopupMenuEntry<_VirtualDisplayMenuAction>>[
              PopupMenuItem<_VirtualDisplayMenuAction>(
                enabled: false,
                height: 28,
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      Icons.monitor_rounded,
                      size: 13.5,
                      color: glass.brandOrbitStart,
                    ),
                    const SizedBox(width: 6),
                    Flexible(
                      child: Text(
                        menuL10n.displayVirtualMenuHeader,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 11.5,
                          fontWeight: FontWeight.w600,
                          color: glass.textSecondary,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ];

            for (final preset in presets) {
              final resLabel =
                  formatResolutionLabel(preset.width, preset.height);
              items.add(
                PopupMenuItem<_VirtualDisplayMenuAction>(
                  key: preset.isMatchLocal
                      ? VibeDisplayTabBar.addVirtualLocalKey
                      : VibeDisplayTabBar.addVirtualPresetKey(
                          preset.width,
                          preset.height,
                        ),
                  enabled: canCreate,
                  height: 36,
                  value: _VirtualDisplayMenuAction.create(
                    width: preset.width,
                    height: preset.height,
                    hidpi: preset.hidpi,
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        preset.isMatchLocal
                            ? Icons.fit_screen_rounded
                            : Icons.add_to_queue_rounded,
                        size: 15,
                        color: canCreate
                            ? (preset.isMatchLocal
                                ? glass.brandOrbitStart
                                : glass.textSecondary)
                            : glass.textMuted,
                      ),
                      const SizedBox(width: 8),
                      Flexible(
                        child: Text(
                          preset.isMatchLocal
                              ? menuL10n.displayVirtualMatchLocal(resLabel)
                              : menuL10n.displayVirtualPresetHiDpi(resLabel),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 12.5,
                            fontWeight: preset.isMatchLocal
                                ? FontWeight.w600
                                : FontWeight.w500,
                            color: canCreate
                                ? glass.textPrimary
                                : glass.textMuted,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              );
            }

            if (limitReached) {
              items.add(
                PopupMenuItem<_VirtualDisplayMenuAction>(
                  key: VibeDisplayTabBar.virtualLimitReachedKey,
                  enabled: false,
                  height: 32,
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        Icons.info_outline_rounded,
                        size: 14,
                        color: glass.amber,
                      ),
                      const SizedBox(width: 7),
                      Flexible(
                        child: Text(
                          menuL10n.displayVirtualLimitReached(
                            widget.maxVirtualDisplays,
                          ),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 11.5,
                            fontWeight: FontWeight.w500,
                            color: glass.amber,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              );
            }

            if (manualDisplays.isNotEmpty) {
              items.add(const PopupMenuDivider(height: 10));
              items.add(
                PopupMenuItem<_VirtualDisplayMenuAction>(
                  enabled: false,
                  height: 26,
                  child: Text(
                    menuL10n.displayVirtualActiveSection(
                      manualDisplays.length,
                      widget.maxVirtualDisplays,
                    ),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w600,
                      color: glass.textMuted,
                    ),
                  ),
                ),
              );
              for (final v in manualDisplays) {
                final resLabel = formatResolutionLabel(v.width, v.height);
                final displayRes =
                    resLabel.isNotEmpty ? resLabel : v.matchKey;
                final canRemove = widget.canManageVirtualDisplays &&
                    widget.onRemoveVirtualDisplay != null;
                items.add(
                  PopupMenuItem<_VirtualDisplayMenuAction>(
                    key: VibeDisplayTabBar.removeVirtualSlotKey(v.slot),
                    enabled: canRemove,
                    height: 34,
                    value: _VirtualDisplayMenuAction.removeSlot(v.slot),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          Icons.remove_circle_outline_rounded,
                          size: 15,
                          color: canRemove
                              ? glass.textSecondary
                              : glass.textMuted,
                        ),
                        const SizedBox(width: 8),
                        Flexible(
                          child: Text(
                            menuL10n.displayVirtualRemoveItem(
                              v.slot,
                              displayRes,
                            ),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.w500,
                              color: canRemove
                                  ? glass.textPrimary
                                  : glass.textMuted,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                );
              }
              if (widget.onRemoveAllVirtualDisplays != null) {
                items.add(
                  PopupMenuItem<_VirtualDisplayMenuAction>(
                    key: VibeDisplayTabBar.removeAllVirtualKey,
                    enabled: widget.canManageVirtualDisplays,
                    height: 34,
                    value: const _VirtualDisplayMenuAction.removeAll(),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          Icons.delete_sweep_rounded,
                          size: 15,
                          color: widget.canManageVirtualDisplays
                              ? glass.amber
                              : glass.textMuted,
                        ),
                        const SizedBox(width: 8),
                        Flexible(
                          child: Text(
                            menuL10n.displayVirtualRemoveAll,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.w600,
                              color: widget.canManageVirtualDisplays
                                  ? glass.amber
                                  : glass.textMuted,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                );
              }
            }

            if (hasHeadless) {
              items.add(const PopupMenuDivider(height: 10));
              items.add(
                PopupMenuItem<_VirtualDisplayMenuAction>(
                  key: VibeDisplayTabBar.virtualHeadlessHintKey,
                  enabled: false,
                  height: 36,
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        Icons.desktop_mac_rounded,
                        size: 14,
                        color: glass.mint,
                      ),
                      const SizedBox(width: 7),
                      Flexible(
                        child: Text(
                          menuL10n.displayVirtualHeadlessHint,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 11,
                            color: glass.textMuted,
                            height: 1.25,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              );
            }

            return items;
          },
          child: pill,
        ),
      ),
    );
  }
}

enum _HiDpiMenuActionType { matchLocal, restoreOriginal, selectResolution }

class _HiDpiMenuAction {
  const _HiDpiMenuAction({
    required this.type,
    required this.width,
    required this.height,
  });

  final _HiDpiMenuActionType type;
  final int width;
  final int height;
}

class _HiDpiResolutionCapsule extends StatefulWidget {
  const _HiDpiResolutionCapsule({
    super.key,
    required this.activeDisplay,
    this.physicalHiDpi,
    required this.resolutions,
    required this.localLogicalResolution,
    required this.isVirtualDisplayResolution,
    required this.isOriginalResolutionSet,
    required this.isOriginalResolution,
    required this.onChangeResolution,
    this.onPopupMenuOpenChanged,
  });

  final Display activeDisplay;
  final bool? physicalHiDpi;
  final List<Resolution> resolutions;
  final Resolution? localLogicalResolution;
  final bool isVirtualDisplayResolution;
  final bool isOriginalResolutionSet;
  final bool isOriginalResolution;
  final void Function(int width, int height)? onChangeResolution;
  final ValueChanged<bool>? onPopupMenuOpenChanged;

  @override
  State<_HiDpiResolutionCapsule> createState() =>
      _HiDpiResolutionCapsuleState();
}

class _HiDpiResolutionCapsuleState extends State<_HiDpiResolutionCapsule> {
  bool _hovered = false;
  bool _menuOpen = false;

  void _setMenuOpen(bool open) {
    if (_menuOpen == open) return;
    _menuOpen = open;
    widget.onPopupMenuOpenChanged?.call(open);
  }

  @override
  void dispose() {
    if (_menuOpen) {
      _menuOpen = false;
      widget.onPopupMenuOpenChanged?.call(false);
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final glass = VibeGlassTheme.of(context);
    final currentLogical = logicalResolutionOfDisplay(widget.activeDisplay);
    final currentLabel =
        formatResolutionLabel(currentLogical.width, currentLogical.height);
    final isHiDpi =
        widget.physicalHiDpi ?? isDisplayHiDpi(widget.activeDisplay);

    final bestFit = pickBestFitResolution(
      widget.localLogicalResolution,
      widget.resolutions,
      isVirtualDisplay: widget.isVirtualDisplayResolution,
    );
    final alreadyMatched = isCurrentResolutionMatched(
      currentDisplay: widget.activeDisplay,
      targetResolution: bestFit,
      isPhysicalHiDpi: isHiDpi,
    );
    final canRestoreOriginal = widget.isOriginalResolutionSet &&
        !widget.isOriginalResolution &&
        widget.activeDisplay.originalWidth > 0 &&
        widget.activeDisplay.originalHeight > 0;

    final surfaceColor = _hovered
        ? (glass.isDark
            ? const Color.fromRGBO(34, 44, 68, 0.90)
            : const Color.fromRGBO(255, 255, 255, 0.94))
        : (glass.isDark
            ? const Color.fromRGBO(22, 30, 48, 0.82)
            : const Color.fromRGBO(255, 255, 255, 0.84));

    final l10n = context.vibeL10n;
    return Tooltip(
      message: l10n.displayHiDpiTooltip,
      waitDuration: const Duration(milliseconds: 450),
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        onEnter: (_) => setState(() => _hovered = true),
        onExit: (_) => setState(() => _hovered = false),
        child: PopupMenuButton<_HiDpiMenuAction>(
          tooltip: '',
          padding: EdgeInsets.zero,
          constraints: const BoxConstraints(minWidth: 230, maxWidth: 340),
          offset: const Offset(0, 32),
          color: glass.isDark
              ? const Color(0xFF1A2236)
              : const Color(0xFFFBFCFF),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(14),
            side: BorderSide(
              color: glass.isDark
                  ? glass.glassBorderInner
                  : glass.glassBorderOuter,
            ),
          ),
          onOpened: () => _setMenuOpen(true),
          onCanceled: () => _setMenuOpen(false),
          onSelected: (action) {
            _setMenuOpen(false);
            widget.onChangeResolution?.call(action.width, action.height);
          },
          itemBuilder: (ctx) {
            final menuL10n = ctx.vibeL10n;
            final items = <PopupMenuEntry<_HiDpiMenuAction>>[];
            if (bestFit != null) {
              final targetLabel =
                  formatResolutionLabel(bestFit.width, bestFit.height);
              items.add(
                PopupMenuItem<_HiDpiMenuAction>(
                  key: VibeDisplayTabBar.hidpiMatchLocalKey,
                  enabled: !alreadyMatched,
                  height: 36,
                  value: _HiDpiMenuAction(
                    type: _HiDpiMenuActionType.matchLocal,
                    width: bestFit.width,
                    height: bestFit.height,
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        alreadyMatched
                            ? Icons.check_circle_rounded
                            : Icons.fit_screen_rounded,
                        size: 15,
                        color: alreadyMatched
                            ? glass.mint
                            : glass.brandOrbitStart,
                      ),
                      const SizedBox(width: 8),
                      Flexible(
                        child: Text(
                          alreadyMatched
                              ? menuL10n.displayHiDpiMatched(targetLabel)
                              : menuL10n.displayHiDpiMatch(targetLabel),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 12.5,
                            fontWeight: FontWeight.w600,
                            color: glass.textPrimary,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              );
            }
            if (canRestoreOriginal) {
              final origLabel = formatResolutionLabel(
                widget.activeDisplay.originalWidth,
                widget.activeDisplay.originalHeight,
              );
              items.add(
                PopupMenuItem<_HiDpiMenuAction>(
                  key: VibeDisplayTabBar.hidpiRestoreOriginalKey,
                  height: 36,
                  value: _HiDpiMenuAction(
                    type: _HiDpiMenuActionType.restoreOriginal,
                    width: widget.activeDisplay.originalWidth,
                    height: widget.activeDisplay.originalHeight,
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        Icons.settings_backup_restore_rounded,
                        size: 15,
                        color: glass.amber,
                      ),
                      const SizedBox(width: 8),
                      Flexible(
                        child: Text(
                          menuL10n.displayHiDpiRestore(origLabel),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 12.5,
                            fontWeight: FontWeight.w600,
                            color: glass.textPrimary,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              );
            }
            if (items.isNotEmpty && widget.resolutions.isNotEmpty) {
              items.add(const PopupMenuDivider(height: 8));
            }
            for (final r in widget.resolutions) {
              final isCurrent = r.width == currentLogical.width &&
                  r.height == currentLogical.height;
              items.add(
                PopupMenuItem<_HiDpiMenuAction>(
                  enabled: !(isCurrent && isHiDpi),
                  height: 32,
                  value: _HiDpiMenuAction(
                    type: _HiDpiMenuActionType.selectResolution,
                    width: r.width,
                    height: r.height,
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      SizedBox(
                        width: 16,
                        child: isCurrent
                            ? Icon(
                                Icons.check_rounded,
                                size: 14,
                                color: glass.brandOrbitStart,
                              )
                            : null,
                      ),
                      const SizedBox(width: 6),
                      Flexible(
                        child: Text(
                          formatResolutionLabel(r.width, r.height),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: glass.monoStyle(
                            fontSize: 12,
                            color: isCurrent
                                ? glass.textPrimary
                                : glass.textSecondary,
                            fontWeight:
                                isCurrent ? FontWeight.w700 : FontWeight.w500,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              );
            }
            return items;
          },
          child: Container(
            height: 26,
            padding: const EdgeInsets.symmetric(horizontal: 9),
            decoration: BoxDecoration(
              color: surfaceColor,
              borderRadius: BorderRadius.circular(glass.pillRadius),
              border: Border.all(
                color: canRestoreOriginal
                    ? glass.amber.withAlpha(glass.isDark ? 150 : 120)
                    : (glass.isDark
                        ? glass.glassBorderInner
                        : glass.glassBorderOuter),
                width: 0.9,
              ),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                if (canRestoreOriginal) ...[
                  Container(
                    width: 5.5,
                    height: 5.5,
                    decoration: BoxDecoration(
                      color: glass.amber,
                      shape: BoxShape.circle,
                    ),
                  ),
                  const SizedBox(width: 5),
                ],
                Text(
                  currentLabel.isNotEmpty
                      ? currentLabel
                      : l10n.displayResolutionFallback,
                  style: glass.monoStyle(
                    fontSize: 11,
                    color: glass.textPrimary,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(width: 5),
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 5,
                    vertical: 1,
                  ),
                  decoration: BoxDecoration(
                    color: isHiDpi ? glass.brandSoft : glass.amberSoft,
                    borderRadius: BorderRadius.circular(glass.pillRadius),
                  ),
                  child: Text(
                    isHiDpi ? 'HiDPI' : '1x',
                    style: glass.monoStyle(
                      fontSize: 9.5,
                      color: isHiDpi ? glass.brandOrbitStart : glass.amber,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
                const SizedBox(width: 2),
                Icon(
                  Icons.keyboard_arrow_down_rounded,
                  size: 14,
                  color: glass.textMuted,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _EscapedInputPill extends StatefulWidget {
  const _EscapedInputPill({
    super.key,
    required this.onPressed,
  });

  final VoidCallback? onPressed;

  @override
  State<_EscapedInputPill> createState() => _EscapedInputPillState();
}

class _EscapedInputPillState extends State<_EscapedInputPill> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final glass = VibeGlassTheme.of(context);
    final l10n = context.vibeL10n;
    return Tooltip(
      message: l10n.displayEscapedInputTooltip,
      waitDuration: const Duration(milliseconds: 350),
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        onEnter: (_) => setState(() => _hovered = true),
        onExit: (_) => setState(() => _hovered = false),
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: widget.onPressed,
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 120),
            height: 26,
            padding: const EdgeInsets.symmetric(horizontal: 9),
            decoration: BoxDecoration(
              color: _hovered
                  ? glass.amber.withAlpha(glass.isDark ? 68 : 44)
                  : glass.amberSoft,
              borderRadius: BorderRadius.circular(glass.pillRadius),
              border: Border.all(
                color: glass.amber.withAlpha(_hovered ? 220 : 155),
                width: 0.95,
              ),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                Icon(
                  Icons.keyboard_return_rounded,
                  size: 13,
                  color: glass.amber,
                ),
                const SizedBox(width: 5),
                Text(
                  l10n.displayEscapedInputPill,
                  style: TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w600,
                    color: glass.amber,
                    height: 1.1,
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

class _SessionDurationLabel extends StatefulWidget {
  const _SessionDurationLabel({
    required this.startedAt,
    this.onTap,
  });

  final DateTime startedAt;
  final VoidCallback? onTap;

  @override
  State<_SessionDurationLabel> createState() => _SessionDurationLabelState();
}

class _SessionDurationLabelState extends State<_SessionDurationLabel> {
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    _timer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  String _formatElapsed() {
    final elapsed = DateTime.now().difference(widget.startedAt);
    final totalSecs = elapsed.inSeconds < 0 ? 0 : elapsed.inSeconds;
    final h = (totalSecs ~/ 3600).toString().padLeft(2, '0');
    final m = ((totalSecs % 3600) ~/ 60).toString().padLeft(2, '0');
    final s = (totalSecs % 60).toString().padLeft(2, '0');
    return '$h:$m:$s';
  }

  @override
  Widget build(BuildContext context) {
    final glass = VibeGlassTheme.of(context);
    final text = Text(
      _formatElapsed(),
      style: glass.monoStyle(
        fontSize: 11,
        color: glass.textSecondary,
        fontWeight: FontWeight.w500,
      ),
    );
    if (widget.onTap == null) return text;
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      child: GestureDetector(
        onTap: widget.onTap,
        child: text,
      ),
    );
  }
}

class _ControlCenterCapsuleButton extends StatefulWidget {
  const _ControlCenterCapsuleButton({
    super.key,
    required this.expanded,
    required this.shortcutHint,
    required this.onPressed,
  });

  final bool expanded;
  final String? shortcutHint;
  final VoidCallback onPressed;

  @override
  State<_ControlCenterCapsuleButton> createState() =>
      _ControlCenterCapsuleButtonState();
}

class _ControlCenterCapsuleButtonState
    extends State<_ControlCenterCapsuleButton> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final glass = VibeGlassTheme.of(context);
    final l10n = context.vibeL10n;
    final hint = (widget.shortcutHint?.trim().isNotEmpty ?? false)
        ? widget.shortcutHint!.trim()
        : '⌃ ⌥ G';
    final active = widget.expanded;

    final Color fg = active ? glass.primaryCtaFg : glass.textPrimary;

    return Tooltip(
      message: '${l10n.ccTitle} ($hint)',
      waitDuration: const Duration(milliseconds: 350),
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        onEnter: (_) => setState(() => _hovered = true),
        onExit: (_) => setState(() => _hovered = false),
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: widget.onPressed,
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 120),
            height: 26,
            padding: const EdgeInsets.symmetric(horizontal: 10),
            decoration: BoxDecoration(
              gradient: active ? glass.primaryCtaGradient : null,
              color: active
                  ? null
                  : (_hovered
                      ? (glass.isDark
                          ? const Color.fromRGBO(255, 255, 255, 0.14)
                          : const Color.fromRGBO(255, 255, 255, 0.96))
                      : (glass.isDark
                          ? const Color.fromRGBO(255, 255, 255, 0.08)
                          : const Color.fromRGBO(255, 255, 255, 0.78))),
              borderRadius: BorderRadius.circular(999),
              border: Border.all(
                color: active
                    ? glass.primaryCtaTopHighlight
                    : (glass.isDark
                        ? const Color.fromRGBO(255, 255, 255, 0.14)
                        : const Color.fromRGBO(15, 23, 42, 0.10)),
                width: 0.9,
              ),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(Icons.tune_rounded, size: 12.5, color: fg),
                const SizedBox(width: 5),
                Text(
                  l10n.ccTitle,
                  style: TextStyle(
                    fontSize: 11.5,
                    fontWeight: FontWeight.w600,
                    color: fg,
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

class _RecallOrbButton extends StatefulWidget {
  const _RecallOrbButton({
    super.key,
    required this.shortcutHint,
    required this.onPressed,
  });

  final String? shortcutHint;
  final VoidCallback? onPressed;

  @override
  State<_RecallOrbButton> createState() => _RecallOrbButtonState();
}

class _RecallOrbButtonState extends State<_RecallOrbButton> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final glass = VibeGlassTheme.of(context);
    final hint = (widget.shortcutHint?.trim().isNotEmpty ?? false)
        ? widget.shortcutHint!.trim()
        : '⌃ ⌥ G';

    return Tooltip(
      message: context.vibeL10n.displayRecallOrbTooltip(hint),
      waitDuration: const Duration(milliseconds: 350),
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        onEnter: (_) => setState(() => _hovered = true),
        onExit: (_) => setState(() => _hovered = false),
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: widget.onPressed,
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 120),
            width: 26,
            height: 26,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              gradient: _hovered ? glass.orbitGradient : null,
              color: _hovered ? null : glass.brandSoft,
              border: Border.all(
                color: glass.brandOrbitStart.withAlpha(_hovered ? 230 : 120),
                width: 0.9,
              ),
            ),
            child: Icon(
              Icons.blur_circular_rounded,
              size: 14,
              color: _hovered ? glass.primaryCtaFg : glass.brandOrbitStart,
            ),
          ),
        ),
      ),
    );
  }
}

/// Zero-`BackdropFilter` fullscreen top-edge hover overlay hosting
/// [VibeDisplayTabBar] without reserving 38px in the layout column.
///
/// Uses a **single** [MouseRegion] whose height switches between the 8px
/// top-edge trigger band (`opaque: false`) and the full 38px bar
/// (`opaque: true`) so [RenderMouseRegion] enter/exit events remain strictly
/// paired and popup menus inside the bar keep it mounted until dismissed.
class VibeFullscreenTopBarOverlay extends StatefulWidget {
  const VibeFullscreenTopBarOverlay({
    super.key,
    required this.inputEscaped,
    required this.diagnosticsOpen,
    required this.barBuilder,
    this.controlCenterExpanded = false,
    this.hideDelay = const Duration(milliseconds: 320),
  });

  final bool inputEscaped;
  final bool diagnosticsOpen;
  final bool controlCenterExpanded;
  final Widget Function(ValueChanged<bool> onPopupMenuOpenChanged) barBuilder;
  final Duration hideDelay;

  static const Key overlayRegionKey = Key('vibe_fullscreen_topbar_overlay');

  @override
  State<VibeFullscreenTopBarOverlay> createState() =>
      _VibeFullscreenTopBarOverlayState();
}

class _VibeFullscreenTopBarOverlayState
    extends State<VibeFullscreenTopBarOverlay> {
  bool _pointerInOverlay = false;
  bool _hoverRevealed = false;
  int _openPopupMenuCount = 0;
  Timer? _hideTimer;

  @override
  void dispose() {
    _hideTimer?.cancel();
    _hideTimer = null;
    super.dispose();
  }

  void _handleEnter() {
    _pointerInOverlay = true;
    _hideTimer?.cancel();
    _hideTimer = null;
    if (!_hoverRevealed) {
      setState(() => _hoverRevealed = true);
    }
  }

  void _handleExit() {
    _pointerInOverlay = false;
    if (_openPopupMenuCount == 0) {
      _scheduleHide();
    }
  }

  void _handlePopupMenuOpenChanged(bool open) {
    final nextCount = open
        ? _openPopupMenuCount + 1
        : (_openPopupMenuCount - 1).clamp(0, 99);
    if (nextCount == _openPopupMenuCount) return;
    _openPopupMenuCount = nextCount;
    if (_openPopupMenuCount > 0) {
      _hideTimer?.cancel();
      _hideTimer = null;
    } else if (!_pointerInOverlay) {
      _scheduleHide();
    }
    if (mounted) {
      setState(() {});
    }
  }

  void _scheduleHide() {
    _hideTimer?.cancel();
    _hideTimer = Timer(widget.hideDelay, () {
      _hideTimer = null;
      if (!mounted) return;
      if (!_pointerInOverlay && _openPopupMenuCount == 0 && _hoverRevealed) {
        setState(() => _hoverRevealed = false);
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final revealed = shouldRevealFullscreenVibeDisplayTabBar(
      pointerHoveringOverlay: _hoverRevealed,
      inputEscaped: widget.inputEscaped,
      diagnosticsOpen: widget.diagnosticsOpen,
      popupMenuOpen: _openPopupMenuCount > 0,
      controlCenterExpanded: widget.controlCenterExpanded,
    );
    return MouseRegion(
      key: VibeFullscreenTopBarOverlay.overlayRegionKey,
      opaque: revealed,
      onEnter: (_) => _handleEnter(),
      onExit: (_) => _handleExit(),
      child: revealed
          ? DecoratedBox(
              decoration: const BoxDecoration(
                boxShadow: [
                  BoxShadow(
                    color: Color(0x40000000),
                    blurRadius: 12,
                    offset: Offset(0, 4),
                  ),
                ],
              ),
              child: widget.barBuilder(_handlePopupMenuOpenChanged),
            )
          : const SizedBox(
              width: double.infinity,
              height: kVibeFullscreenTopBarRevealTriggerPx,
            ),
    );
  }
}

