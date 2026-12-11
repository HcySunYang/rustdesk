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
class VibeRemoteDisplayTabBar extends StatelessWidget {
  const VibeRemoteDisplayTabBar({
    super.key,
    required this.id,
    required this.ffi,
    this.showOrbRecallButton = false,
    this.orbShortcutHint,
    this.onRecallOrb,
    this.switchPrevShortcutHintOverride,
    this.switchNextShortcutHintOverride,
    this.inputEscaped = false,
    this.onResumeEscapedInput,
    this.onHudTap,
    this.diagnosticsOpen = false,
  });

  final String id;
  final FFI ffi;
  final bool showOrbRecallButton;
  final String? orbShortcutHint;
  final VoidCallback? onRecallOrb;
  final String? switchPrevShortcutHintOverride;
  final String? switchNextShortcutHintOverride;
  final bool inputEscaped;
  final VoidCallback? onResumeEscapedInput;
  final VoidCallback? onHudTap;
  final bool diagnosticsOpen;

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
    final pi = ffi.ffiModel.pi;
    final privacyMode = PrivacyModeState.find(id).value;
    if (privacyMode.isNotEmpty &&
        !allowDisplaySwitchInPrivacyMode(pi, privacyMode)) {
      return;
    }
    if (displayIndex == pi.currentDisplay) return;
    openMonitorInTheSameTab(displayIndex, ffi, pi, updateCursorPos: false);
  }

  void _handleDetachDisplay(int displayIndex) {
    final pi = ffi.ffiModel.pi;
    final privacyMode = PrivacyModeState.find(id).value;
    if (!pi.isSupportMultiDisplay || pi.displays.length <= 1) return;
    if (privacyMode.isNotEmpty &&
        !allowDisplaySwitchInPrivacyMode(pi, privacyMode)) {
      return;
    }
    final peerSessionCount = bind.peerGetSessionsCount(
      id: ffi.id,
      connType: ffi.connType.index,
    );
    final switchBack = pickAdjacentDisplayAfterDetach(
      detachedDisplay: displayIndex,
      currentDisplay: pi.currentDisplay,
      displayCount: pi.displays.length,
      peerSessionCount: peerSessionCount,
    );
    if (switchBack != null) {
      openMonitorInTheSameTab(switchBack, ffi, pi, updateCursorPos: false);
    }
    openMonitorInNewTabOrWindow(displayIndex, ffi.id, pi);
  }

  void _handleChangeResolution(int width, int height) {
    final pi = ffi.ffiModel.pi;
    if (pi.currentDisplay == kAllDisplayValue) return;
    unawaited(bind.sessionChangeResolution(
      sessionId: ffi.sessionId,
      display: pi.currentDisplay,
      width: width,
      height: height,
    ));
  }

  void _handleVirtualDisplayPressed() {
    showToast(VibeL10n.current.displayVirtualComingSoonToast);
  }

  @override
  Widget build(BuildContext context) {
    final ffiModel = Provider.of<FfiModel>(context);
    final pi = ffiModel.pi;
    final currentDisplayState = CurrentDisplayState.find(id);
    final privacyModeState = PrivacyModeState.find(id);

    return Obx(() {
      final displays = pi.displays.toList(growable: false);
      final currentDisplay = currentDisplayState.value;
      final privacyMode = privacyModeState.value;
      final canSwitch = privacyMode.isEmpty ||
          allowDisplaySwitchInPrivacyMode(pi, privacyMode);
      final canDetach = pi.isSupportMultiDisplay && displays.length > 1;

      final prevHint = switchPrevShortcutHintOverride != null
          ? (switchPrevShortcutHintOverride!.trim().isEmpty
              ? null
              : switchPrevShortcutHintOverride!.trim())
          : _safeShortcutHint(kShortcutActionSwitchDisplayPrev);
      final nextHint = switchNextShortcutHintOverride != null
          ? (switchNextShortcutHintOverride!.trim().isEmpty
              ? null
              : switchNextShortcutHintOverride!.trim())
          : _safeShortcutHint(kShortcutActionSwitchDisplayNext);

      final activeDisplay = (currentDisplay >= 0 && currentDisplay < displays.length)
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

      return VibeDisplayTabBar(
        displays: displays,
        currentDisplay: currentDisplay,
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
        qualityMonitorModel: ffi.qualityMonitorModel,
        switchPrevShortcutHint: prevHint,
        switchNextShortcutHint: nextHint,
        onSwitchDisplay: _handleSwitchDisplay,
        onDetachDisplay: _handleDetachDisplay,
        onChangeResolution: _handleChangeResolution,
        onVirtualDisplayPressed: _handleVirtualDisplayPressed,
        showOrbRecallButton: showOrbRecallButton,
        orbShortcutHint: orbShortcutHint,
        onRecallOrb: onRecallOrb,
        inputEscaped: inputEscaped,
        onResumeEscapedInput: onResumeEscapedInput,
        onHudTap: onHudTap,
        diagnosticsOpen: diagnosticsOpen,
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
    this.qualityMonitorModel,
    this.switchPrevShortcutHint,
    this.switchNextShortcutHint,
    this.onSwitchDisplay,
    this.onDetachDisplay,
    this.onChangeResolution,
    this.onVirtualDisplayPressed,
    this.showOrbRecallButton = false,
    this.orbShortcutHint,
    this.onRecallOrb,
    this.inputEscaped = false,
    this.onResumeEscapedInput,
    this.onHudTap,
    this.diagnosticsOpen = false,
  });

  final List<Display> displays;
  final int currentDisplay;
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
  final QualityMonitorModel? qualityMonitorModel;
  final String? switchPrevShortcutHint;
  final String? switchNextShortcutHint;
  final ValueChanged<int>? onSwitchDisplay;
  final ValueChanged<int>? onDetachDisplay;
  final void Function(int width, int height)? onChangeResolution;
  final VoidCallback? onVirtualDisplayPressed;
  final bool showOrbRecallButton;
  final String? orbShortcutHint;
  final VoidCallback? onRecallOrb;
  final bool inputEscaped;
  final VoidCallback? onResumeEscapedInput;
  final VoidCallback? onHudTap;
  final bool diagnosticsOpen;

  static const Key barKey = Key('vibe_display_tab_bar');
  static const Key allDisplaysTabKey = Key('vibe_display_tab_all');
  static const Key addVirtualDisplayKey = Key('vibe_display_add_virtual');
  static const Key hidpiCapsuleKey = Key('vibe_hidpi_capsule');
  static const Key hidpiMatchLocalKey = Key('vibe_hidpi_match_local');
  static const Key hidpiRestoreOriginalKey = Key('vibe_hidpi_restore_original');
  static const Key hudSlotKey = Key('vibe_tab_bar_hud_slot');
  static const Key recallOrbButtonKey = Key('vibe_tab_bar_recall_orb');
  static const Key escapedInputPillKey = Key('vibe_display_bar_escaped_pill');

  static Key displayTabKey(int index) => Key('vibe_display_tab_$index');
  static Key detachButtonKey(int index) => Key('vibe_display_detach_$index');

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
        ? const Color.fromRGBO(16, 22, 37, 0.94)
        : const Color.fromRGBO(244, 247, 253, 0.96);

    return RepaintBoundary(
      child: Container(
        key: barKey,
        height: kVibeDisplayTabBarHeight,
        decoration: BoxDecoration(
          color: barBg,
          border: Border(
            bottom: BorderSide(
              color: glass.isDark
                  ? glass.glassBorderInner
                  : glass.glassBorderOuter,
              width: 1,
            ),
          ),
        ),
        padding: const EdgeInsets.symmetric(horizontal: 10),
        child: LayoutBuilder(
          builder: (context, constraints) {
            final hudMaxWidth =
                (constraints.maxWidth * 0.46).clamp(110.0, 480.0);
            return Row(
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                Expanded(
                  child: SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    physics: const ClampingScrollPhysics(),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.center,
                      children: [
                        for (int i = 0; i < displays.length; i++) ...[
                          _DisplayTabPill(
                            key: displayTabKey(i),
                            index: i,
                            display: displays[i],
                            isPrimary: i == primaryIndex,
                            selected: currentDisplay == i,
                            canSwitch: canSwitchDisplay,
                            canDetach: canDetachTab,
                            shortcutHint: shortcutHint,
                            onTap: canSwitchDisplay
                                ? () => onSwitchDisplay?.call(i)
                                : null,
                            onDetach: canDetachTab
                                ? () => onDetachDisplay?.call(i)
                                : null,
                          ),
                          const SizedBox(width: 6),
                        ],
                        if (showAllPill) ...[
                          _AllDisplaysPill(
                            key: allDisplaysTabKey,
                            selected: currentDisplay == kAllDisplayValue,
                            canSwitch: canSwitchDisplay,
                            displayCount: displays.length,
                            onTap: canSwitchDisplay
                                ? () => onSwitchDisplay?.call(kAllDisplayValue)
                                : null,
                          ),
                          const SizedBox(width: 6),
                        ],
                        if (showVirtualDisplayButton)
                          _AddVirtualDisplayPill(
                            key: addVirtualDisplayKey,
                            onPressed: onVirtualDisplayPressed,
                          ),
                      ],
                    ),
                  ),
                ),
                if (inputEscaped) ...[
                  const SizedBox(width: 8),
                  _EscapedInputPill(
                    key: escapedInputPillKey,
                    onPressed: onResumeEscapedInput,
                  ),
                ],
                if (_showHiDpiCapsule) ...[
                  const SizedBox(width: 8),
                  _HiDpiResolutionCapsule(
                    key: hidpiCapsuleKey,
                    activeDisplay: _activeDisplay!,
                    physicalHiDpi: activeDisplayPhysicalHiDpi,
                    resolutions: resolutions,
                    localLogicalResolution: localLogicalResolution,
                    isVirtualDisplayResolution: isVirtualDisplayResolution,
                    isOriginalResolutionSet: isOriginalResolutionSet,
                    isOriginalResolution: isOriginalResolution,
                    onChangeResolution: onChangeResolution,
                  ),
                ],
                if (qualityMonitorModel != null) ...[
                  const SizedBox(width: 8),
                  ConstrainedBox(
                    key: hudSlotKey,
                    constraints: BoxConstraints(maxWidth: hudMaxWidth),
                    child: VibeNetworkHud(
                      qualityMonitorModel: qualityMonitorModel!,
                      onTap: onHudTap,
                      diagnosticsOpen: diagnosticsOpen,
                    ),
                  ),
                ],
                if (showOrbRecallButton) ...[
                  const SizedBox(width: 6),
                  _RecallOrbButton(
                    key: recallOrbButtonKey,
                    shortcutHint: orbShortcutHint,
                    onPressed: onRecallOrb,
                  ),
                ],
              ],
            );
          },
        ),
      ),
    );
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
    required this.onTap,
    required this.onDetach,
  });

  final int index;
  final Display display;
  final bool isPrimary;
  final bool selected;
  final bool canSwitch;
  final bool canDetach;
  final String? shortcutHint;
  final VoidCallback? onTap;
  final VoidCallback? onDetach;

  @override
  State<_DisplayTabPill> createState() => _DisplayTabPillState();
}

class _DisplayTabPillState extends State<_DisplayTabPill> {
  bool _hovered = false;
  bool _detachHovered = false;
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
    final showDetach = widget.canDetach && (widget.selected || _hovered);

    final Color bgColor;
    final Color borderColor;
    if (widget.selected) {
      bgColor = Color.alphaBlend(
        glass.brandOrbitStart.withAlpha(glass.isDark ? 48 : 26),
        glass.isDark
            ? const Color.fromRGBO(28, 36, 56, 0.90)
            : const Color.fromRGBO(255, 255, 255, 0.94),
      );
      borderColor = Color.lerp(
        glass.brandOrbitStart,
        glass.brandOrbitEnd,
        0.35,
      )!
          .withAlpha(glass.isDark ? 195 : 165);
    } else if (_hovered && widget.canSwitch) {
      bgColor = glass.isDark
          ? const Color.fromRGBO(36, 46, 70, 0.84)
          : const Color.fromRGBO(255, 255, 255, 0.88);
      borderColor = glass.brandOrbitStart.withAlpha(glass.isDark ? 90 : 70);
    } else {
      bgColor = glass.isDark
          ? const Color.fromRGBO(24, 32, 50, 0.72)
          : const Color.fromRGBO(255, 255, 255, 0.68);
      borderColor =
          glass.isDark ? glass.glassBorderInner : glass.glassBorderOuter;
    }

    Widget pill = AnimatedContainer(
      duration: const Duration(milliseconds: 140),
      curve: Curves.easeOutCubic,
      height: 26,
      padding: EdgeInsets.only(
        left: 9,
        right: showDetach ? 5 : 9,
      ),
      decoration: BoxDecoration(
        color: bgColor,
        gradient: widget.selected
            ? LinearGradient(
                colors: [
                  glass.brandOrbitStart.withAlpha(glass.isDark ? 52 : 28),
                  glass.brandOrbitEnd.withAlpha(glass.isDark ? 36 : 22),
                ],
                begin: Alignment.centerLeft,
                end: Alignment.centerRight,
              )
            : null,
        borderRadius: BorderRadius.circular(glass.pillRadius),
        border: Border.all(
          color: borderColor,
          width: widget.selected ? 1.1 : 0.9,
        ),
        boxShadow: widget.selected
            ? [
                BoxShadow(
                  color: glass.brandOrbitStart.withAlpha(glass.isDark ? 45 : 22),
                  blurRadius: 8,
                  offset: const Offset(0, 2),
                ),
              ]
            : null,
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          Container(
            width: 6,
            height: 6,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: widget.selected
                  ? glass.brandOrbitEnd
                  : (widget.isPrimary ? glass.mint : glass.textMuted),
            ),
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

class _AddVirtualDisplayPill extends StatefulWidget {
  const _AddVirtualDisplayPill({
    super.key,
    required this.onPressed,
  });

  final VoidCallback? onPressed;

  @override
  State<_AddVirtualDisplayPill> createState() => _AddVirtualDisplayPillState();
}

class _AddVirtualDisplayPillState extends State<_AddVirtualDisplayPill> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final glass = VibeGlassTheme.of(context);
    final bgColor = _hovered
        ? (glass.isDark
            ? const Color.fromRGBO(36, 46, 70, 0.86)
            : const Color.fromRGBO(255, 255, 255, 0.92))
        : (glass.isDark
            ? const Color.fromRGBO(24, 32, 50, 0.65)
            : const Color.fromRGBO(255, 255, 255, 0.64));

    return Tooltip(
      message: context.vibeL10n.displayAddVirtualTooltip,
      waitDuration: const Duration(milliseconds: 350),
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        onEnter: (_) => setState(() => _hovered = true),
        onExit: (_) => setState(() => _hovered = false),
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: widget.onPressed,
          child: Container(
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
          ),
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
  });

  final Display activeDisplay;
  final bool? physicalHiDpi;
  final List<Resolution> resolutions;
  final Resolution? localLogicalResolution;
  final bool isVirtualDisplayResolution;
  final bool isOriginalResolutionSet;
  final bool isOriginalResolution;
  final void Function(int width, int height)? onChangeResolution;

  @override
  State<_HiDpiResolutionCapsule> createState() =>
      _HiDpiResolutionCapsuleState();
}

class _HiDpiResolutionCapsuleState extends State<_HiDpiResolutionCapsule> {
  bool _hovered = false;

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
          onSelected: (action) {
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
              color: _hovered ? Colors.white : glass.brandOrbitStart,
            ),
          ),
        ),
      ),
    );
  }
}

