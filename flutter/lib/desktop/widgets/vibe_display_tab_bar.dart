import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_hbb/common.dart';
import 'package:flutter_hbb/common/shared_state.dart';
import 'package:flutter_hbb/common/vibe_display_utils.dart';
import 'package:flutter_hbb/common/vibe_glass/vibe_glass_theme.dart';
import 'package:flutter_hbb/common/vibe_l10n/vibe_l10n.dart';
import 'package:flutter_hbb/common/vibe_quality.dart';
import 'package:flutter_hbb/common/widgets/keyboard_shortcuts/display.dart';
import 'package:flutter_hbb/common/widgets/toolbar.dart'
    show allowDisplaySwitchInPrivacyMode;
import 'package:flutter_hbb/consts.dart';
import 'package:flutter_hbb/desktop/widgets/tabbar_widget.dart'
    show setMovable, startDragging, toggleMaximize;
import 'package:flutter_hbb/models/model.dart';
import 'package:flutter_hbb/models/platform_model.dart';
import 'package:flutter_hbb/models/state_model.dart';
import 'package:get/get.dart';
import 'package:provider/provider.dart';

/// Live session adapter connecting [RemotePage]'s [FFI] state to [VibeDisplayTabBar].
class VibeRemoteDisplayTabBar extends StatefulWidget {
  const VibeRemoteDisplayTabBar({
    super.key,
    required this.id,
    required this.ffi,
    this.isConnecting = false,
    this.showTrafficLightInset = false,
    this.enableWindowDrag = false,
    this.showOrbRecallButton = false,
    this.orbShortcutHint,
    this.onRecallOrb,
    this.controlCenterExpanded = false,
    this.onToggleControlCenter,
    this.onTogglePrivacyMode,
    this.onPeerTitleSecondaryTap,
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
  final bool isConnecting;
  final bool showTrafficLightInset;
  final bool enableWindowDrag;
  final bool showOrbRecallButton;
  final String? orbShortcutHint;
  final VoidCallback? onRecallOrb;
  final bool controlCenterExpanded;
  final VoidCallback? onToggleControlCenter;
  final VoidCallback? onTogglePrivacyMode;
  final ValueChanged<Offset>? onPeerTitleSecondaryTap;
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

      final supportVirtualDisplay = !widget.isConnecting &&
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

      String alias = '';
      try {
        alias = bind.mainGetPeerOptionSync(id: widget.id, key: 'alias').trim();
      } catch (_) {}
      final peerTitle = formatShortRemotePeerTitle(
        peerId: widget.id,
        alias: alias,
        hostname: pi.hostname,
      );
      final privacyActive = !widget.isConnecting && privacyMode.isNotEmpty;
      final privacyAvailable = !widget.isConnecting &&
          isVibePrivacyModeAvailable(
            viewOnly: ffiModel.viewOnly,
            permissions: ffiModel.permissions,
            platformAdditions: pi.platformAdditions,
            privacyActive: privacyActive,
          );

      return VibeDisplayTabBar(
        displays: widget.isConnecting ? const [] : displays,
        currentDisplay: currentDisplay,
        peerTitle: peerTitle,
        showTrafficLightInset: widget.showTrafficLightInset,
        enableWindowDrag: widget.enableWindowDrag,
        onStartWindowDrag:
            widget.enableWindowDrag ? () => startDragging(false) : null,
        onEndWindowDrag:
            widget.enableWindowDrag ? () => setMovable(false, false) : null,
        onDoubleTapTitleBar: widget.enableWindowDrag
            ? () => toggleMaximize(false).then(stateGlobal.setMaximized)
            : null,
        onPeerTitleSecondaryTap: widget.isConnecting
            ? null
            : widget.onPeerTitleSecondaryTap,
        privacyModeActive: privacyActive,
        onTogglePrivacyMode:
            privacyAvailable ? widget.onTogglePrivacyMode : null,
        sessionStartedAt: widget.isConnecting ? null : widget.sessionStartedAt,
        controlCenterExpanded: widget.controlCenterExpanded,
        onToggleControlCenter:
            widget.isConnecting ? null : widget.onToggleControlCenter,
        canSwitchDisplay: canSwitch,
        canDetachDisplay: canDetach,
        localLogicalResolution: _resolveLocalLogical(context),
        showVirtualDisplayButton: supportVirtualDisplay,
        macosVirtualDisplays: macosVirtualDisplays,
        maxVirtualDisplays: maxVirtualDisplays,
        canManageVirtualDisplays: canManageVirtualDisplays,
        qualityMonitorModel:
            widget.isConnecting ? null : widget.ffi.qualityMonitorModel,
        switchPrevShortcutHint: prevHint,
        switchNextShortcutHint: nextHint,
        onSwitchDisplay: _handleSwitchDisplay,
        onDetachDisplay: _handleDetachDisplay,
        onCreateVirtualDisplay: _handleCreateVirtualDisplay,
        onRemoveVirtualDisplay: _handleRemoveVirtualDisplay,
        onRemoveAllVirtualDisplays: _handleRemoveAllVirtualDisplays,
        showOrbRecallButton:
            !widget.isConnecting && widget.showOrbRecallButton,
        orbShortcutHint: widget.orbShortcutHint,
        onRecallOrb: widget.onRecallOrb,
        inputEscaped: !widget.isConnecting && widget.inputEscaped,
        onResumeEscapedInput: widget.onResumeEscapedInput,
        onHudTap: widget.isConnecting ? null : widget.onHudTap,
        diagnosticsOpen: widget.diagnosticsOpen,
        onPopupMenuOpenChanged: widget.onPopupMenuOpenChanged,
      );
    });
  }
}

/// Unified `42px` Liquid Glass remote session titlebar & multi-display tab bar
/// for macOS ("one device, one window", matching Figma V2.1 `S06a`/`S06d`).
///
/// Positioned directly above the remote video canvas so it never occludes the
/// remote macOS menu bar, integrates traffic-light safe padding and native
/// window dragging, and strictly avoids per-frame [BackdropFilter] passes to
/// preserve 60fps remote video playback.
class VibeDisplayTabBar extends StatelessWidget {
  const VibeDisplayTabBar({
    super.key,
    required this.displays,
    required this.currentDisplay,
    this.peerTitle = '',
    this.showTrafficLightInset = false,
    this.enableWindowDrag = false,
    this.onStartWindowDrag,
    this.onEndWindowDrag,
    this.onDoubleTapTitleBar,
    this.onPeerTitleSecondaryTap,
    this.privacyModeActive = false,
    this.onTogglePrivacyMode,
    this.sessionStartedAt,
    this.controlCenterExpanded = false,
    this.onToggleControlCenter,
    this.canSwitchDisplay = true,
    this.canDetachDisplay = true,
    this.localLogicalResolution,
    this.showVirtualDisplayButton = false,
    this.macosVirtualDisplays = const <VibeMacosVirtualDisplayInfo>[],
    this.maxVirtualDisplays = kDefaultMacosVirtualDisplayMaxCount,
    this.canManageVirtualDisplays = true,
    this.qualityMonitorModel,
    this.switchPrevShortcutHint,
    this.switchNextShortcutHint,
    this.onSwitchDisplay,
    this.onDetachDisplay,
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
  final bool showTrafficLightInset;
  final bool enableWindowDrag;
  final VoidCallback? onStartWindowDrag;
  final VoidCallback? onEndWindowDrag;
  final VoidCallback? onDoubleTapTitleBar;
  final ValueChanged<Offset>? onPeerTitleSecondaryTap;
  final bool privacyModeActive;
  final VoidCallback? onTogglePrivacyMode;
  final DateTime? sessionStartedAt;
  final bool controlCenterExpanded;
  final VoidCallback? onToggleControlCenter;
  final bool canSwitchDisplay;
  final bool canDetachDisplay;
  final Resolution? localLogicalResolution;
  final bool showVirtualDisplayButton;
  final List<VibeMacosVirtualDisplayInfo> macosVirtualDisplays;
  final int maxVirtualDisplays;
  final bool canManageVirtualDisplays;
  final QualityMonitorModel? qualityMonitorModel;
  final String? switchPrevShortcutHint;
  final String? switchNextShortcutHint;
  final ValueChanged<int>? onSwitchDisplay;
  final ValueChanged<int>? onDetachDisplay;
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
    final showAllTab = displays.length > 1 && canDetachDisplay;
    final showShieldIcon = privacyModeActive || onTogglePrivacyMode != null;
    final hasMinimalStatusSlot =
        qualityMonitorModel != null || sessionStartedAt != null;

    final barBg = glass.isDark
        ? const Color(0xFF1C1E26)
        : const Color(0xFFE7E9EE);
    final leftPad = showTrafficLightInset ? 80.0 : 14.0;

    return RepaintBoundary(
      child: Container(
        key: barKey,
        height: kVibeDisplayTabBarHeight,
        color: barBg,
        child: Stack(
          children: [
            Positioned(
              left: 0,
              right: 0,
              bottom: 0,
              child: Container(
                height: 1,
                color: glass.borderHairline,
              ),
            ),
            if (enableWindowDrag)
              Positioned.fill(
                child: GestureDetector(
                  behavior: HitTestBehavior.translucent,
                  onPanStart: onStartWindowDrag == null
                      ? null
                      : (_) => onStartWindowDrag!(),
                  onPanEnd: onEndWindowDrag == null
                      ? null
                      : (_) => onEndWindowDrag!(),
                  onPanCancel: onEndWindowDrag,
                  onDoubleTap: onDoubleTapTitleBar,
                  child: const SizedBox.expand(),
                ),
              ),
            Padding(
              padding: EdgeInsets.only(left: leftPad, right: 12),
              child: LayoutBuilder(
                builder: (context, constraints) {
                  final budget = _computeTabBarBudget(
                    innerWidth: constraints.maxWidth.isFinite
                        ? constraints.maxWidth
                        : 1280.0,
                    hasPeerTitle: peerTitle.trim().isNotEmpty,
                    hasShieldIcon: showShieldIcon,
                    inputEscaped: inputEscaped,
                    hasStatusSlot: hasMinimalStatusSlot,
                    hasControlCenterButton: onToggleControlCenter != null,
                    hasRecallOrbButton:
                        onToggleControlCenter == null && showOrbRecallButton,
                  );

                  return Row(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      if (budget.showPeerTitle || showShieldIcon) ...[
                        Center(
                          child: _PeerIdentityCluster(
                            peerTitle:
                                budget.showPeerTitle ? peerTitle.trim() : '',
                            maxWidth: budget.peerTitleMaxWidth,
                            privacyModeActive: privacyModeActive,
                            showShieldIcon: showShieldIcon,
                            enableWindowDrag: enableWindowDrag,
                            onStartWindowDrag: onStartWindowDrag,
                            onEndWindowDrag: onEndWindowDrag,
                            onDoubleTapTitleBar: onDoubleTapTitleBar,
                            onTogglePrivacyMode: onTogglePrivacyMode,
                            onSecondaryTap: onPeerTitleSecondaryTap,
                          ),
                        ),
                        const SizedBox(width: 12),
                      ],
                      Expanded(
                        child: Align(
                          alignment: Alignment.bottomLeft,
                          child: SingleChildScrollView(
                            scrollDirection: Axis.horizontal,
                            physics: const ClampingScrollPhysics(),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              crossAxisAlignment: CrossAxisAlignment.end,
                              children: [
                                for (int i = 0; i < displays.length; i++) ...[
                                  () {
                                    final virtualInfo =
                                        findVirtualDisplayForDisplay(
                                      displays[i],
                                      macosVirtualDisplays,
                                    );
                                    final canRemoveVirtualTab =
                                        virtualInfo != null &&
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
                                          ? () => onRemoveVirtualDisplay!(
                                                virtualInfo.slot,
                                              )
                                          : null,
                                    );
                                  }(),
                                  const SizedBox(width: 4),
                                ],
                                if (showAllTab) ...[
                                  _AllDisplaysTab(
                                    key: allDisplaysTabKey,
                                    selected:
                                        currentDisplay == kAllDisplayValue,
                                    canSwitch: canSwitchDisplay,
                                    displayCount: displays.length,
                                    onTap: canSwitchDisplay
                                        ? () => onSwitchDisplay
                                            ?.call(kAllDisplayValue)
                                        : null,
                                  ),
                                  const SizedBox(width: 4),
                                ],
                                if (showVirtualDisplayButton)
                                  Padding(
                                    padding: const EdgeInsets.only(bottom: 4),
                                    child: Row(
                                      mainAxisSize: MainAxisSize.min,
                                      crossAxisAlignment:
                                          CrossAxisAlignment.center,
                                      children: [
                                        if (displays.isNotEmpty) ...[
                                          Container(
                                            width: 1,
                                            height: 16,
                                            margin: const EdgeInsets.symmetric(
                                              horizontal: 4,
                                            ),
                                            color: glass.borderHairline,
                                          ),
                                        ],
                                        _AddVirtualDisplayMenuPill(
                                          key: addVirtualDisplayKey,
                                          localLogicalResolution:
                                              localLogicalResolution,
                                          macosVirtualDisplays:
                                              macosVirtualDisplays,
                                          maxVirtualDisplays:
                                              maxVirtualDisplays,
                                          canManageVirtualDisplays:
                                              canManageVirtualDisplays,
                                          onLegacyPressed:
                                              onVirtualDisplayPressed,
                                          onCreateVirtualDisplay:
                                              onCreateVirtualDisplay,
                                          onRemoveVirtualDisplay:
                                              onRemoveVirtualDisplay,
                                          onRemoveAllVirtualDisplays:
                                              onRemoveAllVirtualDisplays,
                                          onPopupMenuOpenChanged:
                                              onPopupMenuOpenChanged,
                                        ),
                                      ],
                                    ),
                                  ),
                              ],
                            ),
                          ),
                        ),
                      ),
                      if (inputEscaped) ...[
                        const SizedBox(width: 8),
                        Center(
                          child: _EscapedInputPill(
                            key: escapedInputPillKey,
                            onPressed: onResumeEscapedInput,
                          ),
                        ),
                      ],
                      if (budget.showStatusSlot) ...[
                        const SizedBox(width: 8),
                        Center(
                          child: _MinimalSignalTimerSlot(
                            key: hudSlotKey,
                            qualityMonitorModel: qualityMonitorModel,
                            sessionStartedAt: sessionStartedAt,
                            diagnosticsOpen: diagnosticsOpen,
                            onTap: onHudTap,
                          ),
                        ),
                      ],
                      if (onToggleControlCenter != null) ...[
                        const SizedBox(width: 10),
                        Center(
                          child: _ControlCenterCapsuleButton(
                            key: controlCenterButtonKey,
                            expanded: controlCenterExpanded,
                            shortcutHint: orbShortcutHint,
                            onPressed: onToggleControlCenter!,
                          ),
                        ),
                      ] else if (showOrbRecallButton) ...[
                        const SizedBox(width: 8),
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
          ],
        ),
      ),
    );
  }

  static _TabBarLayoutBudget _computeTabBarBudget({
    required double innerWidth,
    required bool hasPeerTitle,
    required bool hasShieldIcon,
    required bool inputEscaped,
    required bool hasStatusSlot,
    required bool hasControlCenterButton,
    required bool hasRecallOrbButton,
  }) {
    final double minTabWidth =
        innerWidth >= 520 ? 180.0 : (innerWidth >= 360 ? 120.0 : 80.0);
    double mandatory = 0.0;
    if (hasShieldIcon) mandatory += 28.0;
    if (inputEscaped) mandatory += 128.0;
    if (hasControlCenterButton) {
      mandatory += 116.0;
    } else if (hasRecallOrbButton) {
      mandatory += 42.0;
    }

    double remaining =
        (innerWidth - minTabWidth - mandatory).clamp(0.0, double.infinity);

    bool showStatusSlot = false;
    const double statusSlotCost = 112.0;
    if (hasStatusSlot && remaining >= statusSlotCost) {
      showStatusSlot = true;
      remaining -= statusSlotCost;
    }

    bool showPeerTitle = false;
    double peerTitleMaxWidth = 0.0;
    if (hasPeerTitle && remaining >= 72.0) {
      showPeerTitle = true;
      final alloc = remaining.clamp(72.0, 146.0);
      peerTitleMaxWidth = alloc - 8.0;
      remaining -= alloc;
    }

    return (
      showPeerTitle: showPeerTitle,
      peerTitleMaxWidth: peerTitleMaxWidth,
      showStatusSlot: showStatusSlot,
    );
  }
}

typedef _TabBarLayoutBudget = ({
  bool showPeerTitle,
  double peerTitleMaxWidth,
  bool showStatusSlot,
});

class _PeerIdentityCluster extends StatefulWidget {
  const _PeerIdentityCluster({
    required this.peerTitle,
    required this.maxWidth,
    required this.privacyModeActive,
    required this.showShieldIcon,
    this.enableWindowDrag = false,
    this.onStartWindowDrag,
    this.onEndWindowDrag,
    this.onDoubleTapTitleBar,
    this.onTogglePrivacyMode,
    this.onSecondaryTap,
  });

  final String peerTitle;
  final double maxWidth;
  final bool privacyModeActive;
  final bool showShieldIcon;
  final bool enableWindowDrag;
  final VoidCallback? onStartWindowDrag;
  final VoidCallback? onEndWindowDrag;
  final VoidCallback? onDoubleTapTitleBar;
  final VoidCallback? onTogglePrivacyMode;
  final ValueChanged<Offset>? onSecondaryTap;

  @override
  State<_PeerIdentityCluster> createState() => _PeerIdentityClusterState();
}

class _PeerIdentityClusterState extends State<_PeerIdentityCluster> {
  bool _shieldHovered = false;

  @override
  Widget build(BuildContext context) {
    final glass = VibeGlassTheme.of(context);
    final l10n = context.vibeL10n;

    Widget? titleWidget;
    if (widget.peerTitle.isNotEmpty) {
      titleWidget = ConstrainedBox(
        constraints: BoxConstraints(maxWidth: widget.maxWidth),
        child: Text(
          widget.peerTitle,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            fontSize: 12.5,
            fontWeight: FontWeight.w600,
            color: glass.textPrimary,
            letterSpacing: -0.1,
          ),
        ),
      );
      if (widget.enableWindowDrag) {
        titleWidget = GestureDetector(
          behavior: HitTestBehavior.opaque,
          onPanStart: widget.onStartWindowDrag == null
              ? null
              : (_) => widget.onStartWindowDrag!(),
          onPanEnd: widget.onEndWindowDrag == null
              ? null
              : (_) => widget.onEndWindowDrag!(),
          onPanCancel: widget.onEndWindowDrag,
          onDoubleTap: widget.onDoubleTapTitleBar,
          child: titleWidget,
        );
      }
    }

    Widget content = Row(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        if (titleWidget != null) titleWidget,
        if (widget.showShieldIcon) ...[
          if (widget.peerTitle.isNotEmpty) const SizedBox(width: 6),
          Tooltip(
            message: widget.privacyModeActive
                ? l10n.ccTabPrivacyBadge
                : l10n.ccTabPrivacyOffTooltip,
            waitDuration: const Duration(milliseconds: 350),
            child: MouseRegion(
              cursor: widget.onTogglePrivacyMode != null
                  ? SystemMouseCursors.click
                  : SystemMouseCursors.basic,
              onEnter: (_) => setState(() => _shieldHovered = true),
              onExit: (_) => setState(() => _shieldHovered = false),
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: widget.onTogglePrivacyMode,
                child: AnimatedContainer(
                  duration: const Duration(milliseconds: 110),
                  width: 22,
                  height: 22,
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color: _shieldHovered && widget.onTogglePrivacyMode != null
                        ? (widget.privacyModeActive
                            ? glass.coralSoft
                            : (glass.isDark
                                ? const Color.fromRGBO(255, 255, 255, 0.08)
                                : const Color.fromRGBO(15, 23, 42, 0.06)))
                        : Colors.transparent,
                    borderRadius: BorderRadius.circular(6),
                  ),
                  child: Icon(
                    widget.privacyModeActive
                        ? Icons.shield_rounded
                        : Icons.verified_user_outlined,
                    key: VibeDisplayTabBar.privacyShieldIndicatorKey,
                    size: 14,
                    color: widget.privacyModeActive
                        ? glass.coral
                        : (_shieldHovered
                            ? glass.textPrimary
                            : glass.textSecondary),
                  ),
                ),
              ),
            ),
          ),
        ],
      ],
    );

    if (widget.onSecondaryTap != null) {
      content = Listener(
        onPointerDown: (e) {
          if (e.kind == ui.PointerDeviceKind.mouse && e.buttons == 2) {
            widget.onSecondaryTap!(e.position);
          }
        },
        child: content,
      );
    }

    return content;
  }
}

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
    final hasDetachSlot = widget.canDetach;
    final hasRemoveVirtualSlot = virtualInfo != null &&
        !virtualInfo.headless &&
        widget.onRemoveVirtual != null;

    final Color bgColor;
    final Color borderColor;
    if (widget.selected) {
      bgColor = glass.isDark
          ? const Color(0xFF2A2D38)
          : const Color(0xFFFFFFFF);
      borderColor = glass.isDark
          ? const Color.fromRGBO(255, 255, 255, 0.10)
          : const Color.fromRGBO(0, 0, 0, 0.06);
    } else if (_hovered && widget.canSwitch) {
      bgColor = glass.isDark
          ? const Color.fromRGBO(255, 255, 255, 0.06)
          : const Color.fromRGBO(15, 23, 42, 0.045);
      borderColor = Colors.transparent;
    } else {
      bgColor = Colors.transparent;
      borderColor = Colors.transparent;
    }

    // Reserve fixed right padding & fixed-width action slots regardless of
    // hover or selection state so display tabs NEVER jitter horizontally.
    Widget pill = AnimatedContainer(
      duration: const Duration(milliseconds: 120),
      curve: Curves.easeOutCubic,
      height: 34,
      margin: const EdgeInsets.only(top: 8),
      padding: EdgeInsets.only(
        left: 12,
        right: (hasDetachSlot || hasRemoveVirtualSlot) ? 6 : 12,
      ),
      decoration: BoxDecoration(
        color: bgColor,
        borderRadius: const BorderRadius.vertical(top: Radius.circular(10)),
        border: widget.selected
            ? Border(
                top: BorderSide(color: borderColor, width: 1),
                left: BorderSide(color: borderColor, width: 1),
                right: BorderSide(color: borderColor, width: 1),
              )
            : null,
        boxShadow: widget.selected && !glass.isDark
            ? const [
                BoxShadow(
                  color: Color.fromRGBO(15, 23, 42, 0.04),
                  blurRadius: 4,
                  offset: Offset(0, -1),
                ),
              ]
            : null,
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          Icon(
            Icons.desktop_mac_outlined,
            size: 13.5,
            color: widget.selected
                ? glass.textPrimary
                : (widget.canSwitch ? glass.textSecondary : glass.textMuted),
          ),
          const SizedBox(width: 6),
          Text(
            label,
            style: TextStyle(
              fontSize: 12,
              fontWeight: widget.selected ? FontWeight.w600 : FontWeight.w500,
              color: widget.selected
                  ? glass.textPrimary
                  : (widget.canSwitch ? glass.textSecondary : glass.textMuted),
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
          if (hasDetachSlot) ...[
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
                  child: AnimatedOpacity(
                    duration: const Duration(milliseconds: 120),
                    opacity: (_hovered || _detachHovered)
                        ? 1.0
                        : (widget.selected ? 0.55 : 0.36),
                    child: Container(
                      width: 20,
                      height: 20,
                      alignment: Alignment.center,
                      decoration: BoxDecoration(
                        color: _detachHovered
                            ? (glass.isDark
                                ? const Color.fromRGBO(255, 255, 255, 0.12)
                                : const Color.fromRGBO(15, 23, 42, 0.08))
                            : Colors.transparent,
                        shape: BoxShape.circle,
                      ),
                      child: Icon(
                        Icons.north_east_rounded,
                        size: 12.5,
                        color: _detachHovered
                            ? glass.textPrimary
                            : glass.textSecondary,
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ],
          if (hasRemoveVirtualSlot) ...[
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
                  child: AnimatedOpacity(
                    duration: const Duration(milliseconds: 120),
                    opacity: (_hovered || _removeHovered) ? 1.0 : 0.45,
                    child: Container(
                      width: 20,
                      height: 20,
                      alignment: Alignment.center,
                      decoration: BoxDecoration(
                        color: _removeHovered
                            ? glass.amber.withAlpha(glass.isDark ? 75 : 38)
                            : Colors.transparent,
                        shape: BoxShape.circle,
                      ),
                      child: Icon(
                        Icons.close_rounded,
                        size: 12.5,
                        color:
                            _removeHovered ? glass.amber : glass.textSecondary,
                      ),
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

class _AllDisplaysTab extends StatefulWidget {
  const _AllDisplaysTab({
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
  State<_AllDisplaysTab> createState() => _AllDisplaysTabState();
}

class _AllDisplaysTabState extends State<_AllDisplaysTab> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final glass = VibeGlassTheme.of(context);
    final Color bgColor;
    final Color borderColor;
    if (widget.selected) {
      bgColor = glass.isDark
          ? const Color(0xFF2A2D38)
          : const Color(0xFFFFFFFF);
      borderColor = glass.isDark
          ? const Color.fromRGBO(255, 255, 255, 0.10)
          : const Color.fromRGBO(0, 0, 0, 0.06);
    } else if (_hovered && widget.canSwitch) {
      bgColor = glass.isDark
          ? const Color.fromRGBO(255, 255, 255, 0.06)
          : const Color.fromRGBO(15, 23, 42, 0.045);
      borderColor = Colors.transparent;
    } else {
      bgColor = Colors.transparent;
      borderColor = Colors.transparent;
    }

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
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 120),
            curve: Curves.easeOutCubic,
            height: 34,
            margin: const EdgeInsets.only(top: 8),
            padding: const EdgeInsets.symmetric(horizontal: 11),
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: bgColor,
              borderRadius:
                  const BorderRadius.vertical(top: Radius.circular(10)),
              border: widget.selected
                  ? Border(
                      top: BorderSide(color: borderColor, width: 1),
                      left: BorderSide(color: borderColor, width: 1),
                      right: BorderSide(color: borderColor, width: 1),
                    )
                  : null,
              boxShadow: widget.selected && !glass.isDark
                  ? const [
                      BoxShadow(
                        color: Color.fromRGBO(15, 23, 42, 0.04),
                        blurRadius: 4,
                        offset: Offset(0, -1),
                      ),
                    ]
                  : null,
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                Icon(
                  Icons.grid_view_rounded,
                  size: 13,
                  color: widget.selected
                      ? glass.textPrimary
                      : (widget.canSwitch
                          ? glass.textSecondary
                          : glass.textMuted),
                ),
                const SizedBox(width: 5),
                Text(
                  context.vibeL10n.displayAllLabel,
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight:
                        widget.selected ? FontWeight.w600 : FontWeight.w500,
                    color: widget.selected
                        ? glass.textPrimary
                        : (widget.canSwitch
                            ? glass.textSecondary
                            : glass.textMuted),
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
            ? const Color.fromRGBO(255, 255, 255, 0.09)
            : const Color.fromRGBO(15, 23, 42, 0.06))
        : Colors.transparent;

    return AnimatedContainer(
      duration: const Duration(milliseconds: 110),
      width: 26,
      height: 26,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: bgColor,
        borderRadius: BorderRadius.circular(7),
      ),
      child: Icon(
        Icons.add_rounded,
        size: 16,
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

class _MinimalSignalTimerSlot extends StatefulWidget {
  const _MinimalSignalTimerSlot({
    super.key,
    required this.qualityMonitorModel,
    required this.sessionStartedAt,
    required this.diagnosticsOpen,
    this.onTap,
  });

  final QualityMonitorModel? qualityMonitorModel;
  final DateTime? sessionStartedAt;
  final bool diagnosticsOpen;
  final VoidCallback? onTap;

  @override
  State<_MinimalSignalTimerSlot> createState() =>
      _MinimalSignalTimerSlotState();
}

class _MinimalSignalTimerSlotState extends State<_MinimalSignalTimerSlot> {
  Timer? _timer;
  bool _hovered = false;

  @override
  void initState() {
    super.initState();
    _syncTimer();
  }

  @override
  void didUpdateWidget(covariant _MinimalSignalTimerSlot oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.sessionStartedAt != widget.sessionStartedAt) {
      _syncTimer();
    }
  }

  void _syncTimer() {
    _timer?.cancel();
    _timer = null;
    if (widget.sessionStartedAt != null) {
      _timer = Timer.periodic(const Duration(seconds: 1), (_) {
        if (mounted) setState(() {});
      });
    }
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  String _formatElapsed(DateTime startedAt) {
    final elapsed = DateTime.now().difference(startedAt);
    final totalSecs = elapsed.inSeconds < 0 ? 0 : elapsed.inSeconds;
    final h = (totalSecs ~/ 3600).toString().padLeft(2, '0');
    final m = ((totalSecs % 3600) ~/ 60).toString().padLeft(2, '0');
    final s = (totalSecs % 60).toString().padLeft(2, '0');
    return '$h:$m:$s';
  }

  VibeMetricSeverity _worstSeverity(
    VibeMetricSeverity a,
    VibeMetricSeverity b,
    VibeMetricSeverity c,
  ) {
    if (a == VibeMetricSeverity.critical ||
        b == VibeMetricSeverity.critical ||
        c == VibeMetricSeverity.critical) {
      return VibeMetricSeverity.critical;
    }
    if (a == VibeMetricSeverity.warn ||
        b == VibeMetricSeverity.warn ||
        c == VibeMetricSeverity.warn) {
      return VibeMetricSeverity.warn;
    }
    return VibeMetricSeverity.normal;
  }

  Widget _buildContent(BuildContext context) {
    final glass = VibeGlassTheme.of(context);
    final l10n = context.vibeL10n;
    final model = widget.qualityMonitorModel;

    int? rttMs;
    VibeMetricSeverity severity = VibeMetricSeverity.normal;
    bool showLatencyInline = false;

    if (model != null) {
      final data = model.data;
      final transport = model.hudTransportLabel(l10n);
      final isDirectRoute = resolveIsDirectRoute(transportLabel: transport);
      final qosDegraded = data.qosDegraded && isDirectRoute == true;

      rttMs = data.delayMs ??
          (data.delay != null ? int.tryParse(data.delay!.trim()) : null);
      final rttSeverity = classifyRttSeverity(rttMs);
      final frmSeverity = classifyFrameDelaySeverity(data.frameDelayMs);
      final lossSeverity = classifyPacketLossSeverity(data.packetLossPct);
      severity = qosDegraded
          ? VibeMetricSeverity.critical
          : _worstSeverity(rttSeverity, frmSeverity, lossSeverity);
      showLatencyInline = model.show && rttMs != null;
    }

    final (Color signalColor, int activeBars) = switch (severity) {
      VibeMetricSeverity.critical => (glass.coral, 1),
      VibeMetricSeverity.warn => (glass.amber, 2),
      VibeMetricSeverity.normal => (glass.mint, 3),
    };

    final Color bg = widget.diagnosticsOpen
        ? (glass.isDark
            ? const Color.fromRGBO(255, 255, 255, 0.12)
            : const Color.fromRGBO(15, 23, 42, 0.08))
        : (_hovered
            ? (glass.isDark
                ? const Color.fromRGBO(255, 255, 255, 0.07)
                : const Color.fromRGBO(15, 23, 42, 0.05))
            : Colors.transparent);

    final monoBase = glass
        .monoStyle(
          fontSize: 11.5,
          color: glass.textSecondary,
          fontWeight: FontWeight.w500,
        )
        .copyWith(fontFeatures: const [ui.FontFeature.tabularFigures()]);

    final latencyColor = switch (severity) {
      VibeMetricSeverity.critical => glass.coral,
      VibeMetricSeverity.warn => glass.amber,
      VibeMetricSeverity.normal => glass.textSecondary,
    };

    final child = AnimatedContainer(
      duration: const Duration(milliseconds: 110),
      height: 26,
      padding: const EdgeInsets.symmetric(horizontal: 7),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(7),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          _SignalBarsIcon(
            activeBars: activeBars,
            activeColor: signalColor,
            inactiveColor: glass.isDark
                ? const Color.fromRGBO(255, 255, 255, 0.18)
                : const Color.fromRGBO(15, 23, 42, 0.16),
          ),
          if (showLatencyInline) ...[
            const SizedBox(width: 6),
            Text(
              '${rttMs}ms',
              style: monoBase.copyWith(
                color: latencyColor,
                fontWeight: severity == VibeMetricSeverity.normal
                    ? FontWeight.w500
                    : FontWeight.w600,
              ),
            ),
          ],
          if (widget.sessionStartedAt != null) ...[
            if (showLatencyInline) ...[
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 5),
                child: Text(
                  '·',
                  style: monoBase.copyWith(color: glass.textMuted),
                ),
              ),
            ] else
              const SizedBox(width: 6),
            Text(
              _formatElapsed(widget.sessionStartedAt!),
              style: monoBase,
            ),
          ],
        ],
      ),
    );

    if (widget.onTap == null) return child;
    return Tooltip(
      message: l10n.hudClickForDiagnosticsTooltip,
      waitDuration: const Duration(milliseconds: 400),
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        onEnter: (_) => setState(() => _hovered = true),
        onExit: (_) => setState(() => _hovered = false),
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: widget.onTap,
          child: child,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final model = widget.qualityMonitorModel;
    if (model == null) {
      return _buildContent(context);
    }
    return ListenableBuilder(
      listenable: model,
      builder: (context, _) => _buildContent(context),
    );
  }
}

class _SignalBarsIcon extends StatelessWidget {
  const _SignalBarsIcon({
    required this.activeBars,
    required this.activeColor,
    required this.inactiveColor,
  });

  final int activeBars;
  final Color activeColor;
  final Color inactiveColor;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: 13,
      height: 12,
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          _bar(height: 5.0, active: activeBars >= 1),
          _bar(height: 8.5, active: activeBars >= 2),
          _bar(height: 12.0, active: activeBars >= 3),
        ],
      ),
    );
  }

  Widget _bar({required double height, required bool active}) {
    return Container(
      width: 2.6,
      height: height,
      decoration: BoxDecoration(
        color: active ? activeColor : inactiveColor,
        borderRadius: BorderRadius.circular(1.3),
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
            height: 28,
            padding: const EdgeInsets.symmetric(horizontal: 12),
            decoration: BoxDecoration(
              gradient: active ? glass.primaryCtaGradient : null,
              color: active
                  ? null
                  : (_hovered
                      ? (glass.isDark
                          ? const Color.fromRGBO(255, 255, 255, 0.16)
                          : const Color.fromRGBO(255, 255, 255, 0.98))
                      : (glass.isDark
                          ? const Color.fromRGBO(255, 255, 255, 0.10)
                          : const Color.fromRGBO(255, 255, 255, 0.86))),
              borderRadius: BorderRadius.circular(999),
              border: Border.all(
                color: active
                    ? glass.primaryCtaTopHighlight
                    : (glass.isDark
                        ? const Color.fromRGBO(255, 255, 255, 0.15)
                        : const Color.fromRGBO(15, 23, 42, 0.09)),
                width: 0.9,
              ),
              boxShadow: !active && !glass.isDark
                  ? const [
                      BoxShadow(
                        color: Color.fromRGBO(15, 23, 42, 0.05),
                        blurRadius: 6,
                        offset: Offset(0, 1),
                      ),
                    ]
                  : null,
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(Icons.tune_rounded, size: 13.5, color: fg),
                const SizedBox(width: 6),
                Text(
                  l10n.ccTitle,
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                    color: fg,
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

