import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_hbb/common/vibe_l10n/vibe_l10n.dart';

/// Adaptive layout form factor for [VibeIosBottomActionBar].
enum VibeIosBottomBarLayoutMode {
  phonePortrait,
  phoneLandscape,
  ipadIsland,
}

/// Resolves the responsive layout form factor of the 4-slot darkroom action bar
/// from viewport dimensions (`P08` / `P12`).
VibeIosBottomBarLayoutMode resolveVibeIosBottomBarLayoutMode(
  Size viewportSize,
) {
  final shortSide = math.min(viewportSize.width, viewportSize.height);
  if (shortSide >= 600.0) {
    return VibeIosBottomBarLayoutMode.ipadIsland;
  }
  return viewportSize.width > viewportSize.height
      ? VibeIosBottomBarLayoutMode.phoneLandscape
      : VibeIosBottomBarLayoutMode.phonePortrait;
}

/// Fixed 4-slot darkroom bottom action bar (`P08` / `P12` · `IOS-19` A2):
/// `[◀ | ▶]` (`Ctrl+Left` / `Ctrl+Right`) | `Windows` (`Ctrl+Up`) | `Keyboard` | `Actions`.
///
/// Always uses locked darkroom palette tokens regardless of system Light/Dark
/// mode, guarantees `>= 44 × 44 pt` hit targets for every interactive button
/// (including both halves of the space-switch dual key), and renders zero
/// per-frame blur layers over remote video.
class VibeIosBottomActionBar extends StatelessWidget {
  const VibeIosBottomActionBar({
    super.key,
    required this.onTapSpacePrev,
    required this.onTapSpaceNext,
    required this.onTapMissionControl,
    required this.onTapKeyboard,
    required this.onTapActions,
    this.keyboardActive = false,
    this.actionsActive = false,
    this.landscapeCollapsed = false,
    this.onToggleLandscapeCollapsed,
  });

  final VoidCallback onTapSpacePrev;
  final VoidCallback onTapSpaceNext;
  final VoidCallback onTapMissionControl;
  final VoidCallback onTapKeyboard;
  final VoidCallback onTapActions;
  final bool keyboardActive;
  final bool actionsActive;
  final bool landscapeCollapsed;
  final VoidCallback? onToggleLandscapeCollapsed;

  static const Color kBarBackground = Color(0xFF0C0E12);
  static const Color kBarBorder = Color.fromRGBO(255, 255, 255, 0.10);
  static const Color kDualKeySurface = Color(0xFF1A1D24);
  static const Color kDualKeyBorder = Color.fromRGBO(255, 255, 255, 0.12);
  static const Color kDualKeyPressedFill = Color.fromRGBO(255, 255, 255, 0.18);
  static const Color kAccentActive = Color(0xFFFFFFFF);
  static const Color kTextPrimary = Color(0xFFF3F5F9);
  static const Color kTextSecondary = Color(0xFF9CA3AF);
  static const Color kHandleBackground = Color.fromRGBO(12, 14, 18, 0.88);

  static const double kPortraitContentHeight = 54.0;
  static const double kLandscapeVisualHeight = 42.0;
  static const double kIpadIslandWidth = 420.0;
  static const double kIpadIslandHeight = 56.0;
  static const double kIpadIslandBottomGap = 10.0;
  static const double kIpadIslandRadius = 18.0;

  static const Key barKey = Key('vibe_ios_bottom_action_bar');
  static const Key islandKey = Key('vibe_ios_bottom_action_island');
  static const Key spaceSwitchGroupKey = Key('vibe_ios_bottom_space_switch');
  static const Key spacePrevKey = Key('vibe_ios_bottom_space_prev');
  static const Key spaceNextKey = Key('vibe_ios_bottom_space_next');
  static const Key missionControlKey = Key('vibe_ios_bottom_mission_control');
  static const Key keyboardKey = Key('vibe_ios_bottom_keyboard');
  static const Key actionsKey = Key('vibe_ios_bottom_actions');
  static const Key landscapeCollapseKey =
      Key('vibe_ios_bottom_landscape_collapse');
  static const Key landscapeExpandHandleKey =
      Key('vibe_ios_bottom_landscape_expand_handle');

  /// Computes the bottom space occupied by the action bar so floating mouse
  /// buttons and docked overlays stay cleanly positioned above it.
  static double computeReservedBottomHeight({
    required Size viewportSize,
    required EdgeInsets viewPadding,
    bool landscapeCollapsed = false,
  }) {
    final mode = resolveVibeIosBottomBarLayoutMode(viewportSize);
    switch (mode) {
      case VibeIosBottomBarLayoutMode.ipadIsland:
        return viewPadding.bottom + kIpadIslandBottomGap + kIpadIslandHeight;
      case VibeIosBottomBarLayoutMode.phoneLandscape:
        if (landscapeCollapsed) {
          return viewPadding.bottom + 12.0;
        }
        return math.max(kLandscapeVisualHeight, 44.0) + viewPadding.bottom;
      case VibeIosBottomBarLayoutMode.phonePortrait:
        return kPortraitContentHeight + viewPadding.bottom;
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = VibeL10n.of(context);
    final viewportSize = MediaQuery.sizeOf(context);
    final viewPadding = MediaQuery.paddingOf(context);
    final mode = resolveVibeIosBottomBarLayoutMode(viewportSize);

    switch (mode) {
      case VibeIosBottomBarLayoutMode.ipadIsland:
        return _buildIpadIsland(l10n, viewPadding);
      case VibeIosBottomBarLayoutMode.phoneLandscape:
        return landscapeCollapsed
            ? _buildLandscapeCollapsedHandle(l10n, viewPadding)
            : _buildPhoneLandscapeBar(l10n, viewPadding);
      case VibeIosBottomBarLayoutMode.phonePortrait:
        return _buildPhonePortraitBar(l10n, viewPadding);
    }
  }

  Widget _buildPhonePortraitBar(VibeStrings l10n, EdgeInsets viewPadding) {
    return Container(
      key: barKey,
      width: double.infinity,
      decoration: const BoxDecoration(
        color: kBarBackground,
        border: Border(
          top: BorderSide(color: kBarBorder, width: 0.5),
        ),
      ),
      padding: EdgeInsets.only(
        left: viewPadding.left,
        right: viewPadding.right,
        bottom: viewPadding.bottom,
      ),
      child: SizedBox(
        height: kPortraitContentHeight,
        child: Row(
          children: [
            Expanded(
              flex: 12,
              child: _PortraitSpaceSwitchSlot(
                key: spaceSwitchGroupKey,
                label: l10n.iosBottomSpaceSwitch,
                prevTooltip: l10n.iosBottomSpacePrevTooltip,
                nextTooltip: l10n.iosBottomSpaceNextTooltip,
                onTapPrev: onTapSpacePrev,
                onTapNext: onTapSpaceNext,
              ),
            ),
            Expanded(
              flex: 10,
              child: _PortraitSlotButton(
                key: missionControlKey,
                icon: Icons.grid_view_rounded,
                label: l10n.iosBottomMissionControl,
                active: false,
                onTap: onTapMissionControl,
              ),
            ),
            Expanded(
              flex: 10,
              child: _PortraitSlotButton(
                key: keyboardKey,
                icon: Icons.keyboard_rounded,
                label: l10n.iosBottomKeyboard,
                active: keyboardActive,
                onTap: onTapKeyboard,
              ),
            ),
            Expanded(
              flex: 10,
              child: _PortraitSlotButton(
                key: actionsKey,
                icon: Icons.tune_rounded,
                label: l10n.iosBottomActions,
                active: actionsActive,
                onTap: onTapActions,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildPhoneLandscapeBar(VibeStrings l10n, EdgeInsets viewPadding) {
    final visualHeight = kLandscapeVisualHeight + viewPadding.bottom;
    final interactiveHeight =
        math.max(kLandscapeVisualHeight, 44.0) + viewPadding.bottom;

    return SizedBox(
      key: barKey,
      width: double.infinity,
      height: interactiveHeight,
      child: Stack(
        clipBehavior: Clip.none,
        alignment: Alignment.bottomCenter,
        children: [
          Positioned(
            left: 0,
            right: 0,
            bottom: 0,
            height: visualHeight,
            child: const DecoratedBox(
              decoration: BoxDecoration(
                color: kBarBackground,
                border: Border(
                  top: BorderSide(color: kBarBorder, width: 0.5),
                ),
              ),
            ),
          ),
          Positioned(
            left: viewPadding.left + 8,
            right: viewPadding.right + 8,
            bottom: viewPadding.bottom,
            height: 44,
            child: Row(
              children: [
                Expanded(
                  flex: 12,
                  child: _LandscapeSpaceSwitchSlot(
                    key: spaceSwitchGroupKey,
                    prevTooltip: l10n.iosBottomSpacePrevTooltip,
                    nextTooltip: l10n.iosBottomSpaceNextTooltip,
                    onTapPrev: onTapSpacePrev,
                    onTapNext: onTapSpaceNext,
                  ),
                ),
                Expanded(
                  flex: 10,
                  child: _LandscapeSlotButton(
                    key: missionControlKey,
                    icon: Icons.grid_view_rounded,
                    label: l10n.iosBottomMissionControl,
                    active: false,
                    onTap: onTapMissionControl,
                  ),
                ),
                Expanded(
                  flex: 10,
                  child: _LandscapeSlotButton(
                    key: keyboardKey,
                    icon: Icons.keyboard_rounded,
                    label: l10n.iosBottomKeyboard,
                    active: keyboardActive,
                    onTap: onTapKeyboard,
                  ),
                ),
                Expanded(
                  flex: 10,
                  child: _LandscapeSlotButton(
                    key: actionsKey,
                    icon: Icons.tune_rounded,
                    label: l10n.iosBottomActions,
                    active: actionsActive,
                    onTap: onTapActions,
                  ),
                ),
                if (onToggleLandscapeCollapsed != null)
                  Tooltip(
                    message: l10n.iosBottomCollapseTooltip,
                    child: Semantics(
                      button: true,
                      label: l10n.iosBottomCollapseTooltip,
                      child: GestureDetector(
                        key: landscapeCollapseKey,
                        behavior: HitTestBehavior.opaque,
                        onTap: onToggleLandscapeCollapsed,
                        child: const SizedBox(
                          width: 44,
                          height: 44,
                          child: Center(
                            child: Icon(
                              Icons.keyboard_arrow_down_rounded,
                              size: 20,
                              color: kTextSecondary,
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildLandscapeCollapsedHandle(
    VibeStrings l10n,
    EdgeInsets viewPadding,
  ) {
    return Align(
      alignment: Alignment.bottomRight,
      child: Padding(
        padding: EdgeInsets.only(
          right: viewPadding.right + 12,
          bottom: viewPadding.bottom + 8,
        ),
        child: Tooltip(
          message: l10n.iosBottomExpandTooltip,
          child: Semantics(
            button: true,
            label: l10n.iosBottomExpandTooltip,
            child: GestureDetector(
              key: landscapeExpandHandleKey,
              behavior: HitTestBehavior.opaque,
              onTap: onToggleLandscapeCollapsed,
              child: SizedBox(
                width: 44,
                height: 44,
                child: Center(
                  child: Container(
                    width: 36,
                    height: 30,
                    decoration: BoxDecoration(
                      color: kHandleBackground,
                      borderRadius: BorderRadius.circular(15),
                      border: Border.all(color: kBarBorder, width: 0.5),
                    ),
                    child: const Center(
                      child: Icon(
                        Icons.keyboard_arrow_up_rounded,
                        size: 20,
                        color: kTextPrimary,
                      ),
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

  Widget _buildIpadIsland(VibeStrings l10n, EdgeInsets viewPadding) {
    return Padding(
      padding: EdgeInsets.only(bottom: viewPadding.bottom + kIpadIslandBottomGap),
      child: Center(
        child: Container(
          key: islandKey,
          width: kIpadIslandWidth,
          height: kIpadIslandHeight,
          decoration: BoxDecoration(
            color: const Color.fromRGBO(10, 11, 14, 0.94),
            borderRadius: BorderRadius.circular(kIpadIslandRadius),
            border: Border.all(color: kBarBorder, width: 0.5),
            boxShadow: const [
              BoxShadow(
                color: Color.fromRGBO(0, 0, 0, 0.45),
                blurRadius: 18,
                offset: Offset(0, 6),
              ),
            ],
          ),
          child: Row(
            key: barKey,
            children: [
              Expanded(
                flex: 12,
                child: _PortraitSpaceSwitchSlot(
                  key: spaceSwitchGroupKey,
                  label: l10n.iosBottomSpaceSwitch,
                  prevTooltip: l10n.iosBottomSpacePrevTooltip,
                  nextTooltip: l10n.iosBottomSpaceNextTooltip,
                  onTapPrev: onTapSpacePrev,
                  onTapNext: onTapSpaceNext,
                ),
              ),
              Expanded(
                flex: 10,
                child: _PortraitSlotButton(
                  key: missionControlKey,
                  icon: Icons.grid_view_rounded,
                  label: l10n.iosBottomMissionControl,
                  active: false,
                  onTap: onTapMissionControl,
                ),
              ),
              Expanded(
                flex: 10,
                child: _PortraitSlotButton(
                  key: keyboardKey,
                  icon: Icons.keyboard_rounded,
                  label: l10n.iosBottomKeyboard,
                  active: keyboardActive,
                  onTap: onTapKeyboard,
                ),
              ),
              Expanded(
                flex: 10,
                child: _PortraitSlotButton(
                  key: actionsKey,
                  icon: Icons.tune_rounded,
                  label: l10n.iosBottomActions,
                  active: actionsActive,
                  onTap: onTapActions,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _PortraitSpaceSwitchSlot extends StatefulWidget {
  const _PortraitSpaceSwitchSlot({
    super.key,
    required this.label,
    required this.prevTooltip,
    required this.nextTooltip,
    required this.onTapPrev,
    required this.onTapNext,
  });

  final String label;
  final String prevTooltip;
  final String nextTooltip;
  final VoidCallback onTapPrev;
  final VoidCallback onTapNext;

  @override
  State<_PortraitSpaceSwitchSlot> createState() =>
      _PortraitSpaceSwitchSlotState();
}

class _PortraitSpaceSwitchSlotState extends State<_PortraitSpaceSwitchSlot> {
  bool _leftPressed = false;
  bool _rightPressed = false;

  void _setLeftPressed(bool value) {
    if (_leftPressed != value && mounted) {
      setState(() => _leftPressed = value);
    }
  }

  void _setRightPressed(bool value) {
    if (_rightPressed != value && mounted) {
      setState(() => _rightPressed = value);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Stack(
      fit: StackFit.expand,
      children: [
        IgnorePointer(
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 5),
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              mainAxisSize: MainAxisSize.min,
              children: [
                _DualArrowCapsule(
                  height: 24,
                  iconSize: 18,
                  leftPressed: _leftPressed,
                  rightPressed: _rightPressed,
                ),
                const SizedBox(height: 2),
                Text(
                  widget.label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  softWrap: false,
                  style: const TextStyle(
                    fontSize: 10.5,
                    height: 1.15,
                    fontWeight: FontWeight.w500,
                    color: VibeIosBottomActionBar.kTextPrimary,
                  ),
                ),
              ],
            ),
          ),
        ),
        Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Expanded(
              child: _SpaceSwitchHalfHitTarget(
                key: VibeIosBottomActionBar.spacePrevKey,
                tooltip: widget.prevTooltip,
                onPressedChanged: _setLeftPressed,
                onTap: widget.onTapPrev,
              ),
            ),
            Expanded(
              child: _SpaceSwitchHalfHitTarget(
                key: VibeIosBottomActionBar.spaceNextKey,
                tooltip: widget.nextTooltip,
                onPressedChanged: _setRightPressed,
                onTap: widget.onTapNext,
              ),
            ),
          ],
        ),
      ],
    );
  }
}

class _LandscapeSpaceSwitchSlot extends StatefulWidget {
  const _LandscapeSpaceSwitchSlot({
    super.key,
    required this.prevTooltip,
    required this.nextTooltip,
    required this.onTapPrev,
    required this.onTapNext,
  });

  final String prevTooltip;
  final String nextTooltip;
  final VoidCallback onTapPrev;
  final VoidCallback onTapNext;

  @override
  State<_LandscapeSpaceSwitchSlot> createState() =>
      _LandscapeSpaceSwitchSlotState();
}

class _LandscapeSpaceSwitchSlotState extends State<_LandscapeSpaceSwitchSlot> {
  bool _leftPressed = false;
  bool _rightPressed = false;

  void _setLeftPressed(bool value) {
    if (_leftPressed != value && mounted) {
      setState(() => _leftPressed = value);
    }
  }

  void _setRightPressed(bool value) {
    if (_rightPressed != value && mounted) {
      setState(() => _rightPressed = value);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Stack(
      fit: StackFit.expand,
      children: [
        IgnorePointer(
          child: Center(
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 6),
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 136),
                child: _DualArrowCapsule(
                  height: 30,
                  iconSize: 19,
                  leftPressed: _leftPressed,
                  rightPressed: _rightPressed,
                ),
              ),
            ),
          ),
        ),
        Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Expanded(
              child: _SpaceSwitchHalfHitTarget(
                key: VibeIosBottomActionBar.spacePrevKey,
                tooltip: widget.prevTooltip,
                onPressedChanged: _setLeftPressed,
                onTap: widget.onTapPrev,
              ),
            ),
            Expanded(
              child: _SpaceSwitchHalfHitTarget(
                key: VibeIosBottomActionBar.spaceNextKey,
                tooltip: widget.nextTooltip,
                onPressedChanged: _setRightPressed,
                onTap: widget.onTapNext,
              ),
            ),
          ],
        ),
      ],
    );
  }
}

class _DualArrowCapsule extends StatelessWidget {
  const _DualArrowCapsule({
    required this.height,
    required this.iconSize,
    required this.leftPressed,
    required this.rightPressed,
  });

  final double height;
  final double iconSize;
  final bool leftPressed;
  final bool rightPressed;

  @override
  Widget build(BuildContext context) {
    return Container(
      height: height,
      decoration: BoxDecoration(
        color: VibeIosBottomActionBar.kDualKeySurface,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(
          color: VibeIosBottomActionBar.kDualKeyBorder,
          width: 0.7,
        ),
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(7.3),
        child: Row(
          children: [
            Expanded(
              child: ColoredBox(
                color: leftPressed
                    ? VibeIosBottomActionBar.kDualKeyPressedFill
                    : Colors.transparent,
                child: Center(
                  child: Icon(
                    Icons.chevron_left_rounded,
                    size: iconSize,
                    color: leftPressed
                        ? VibeIosBottomActionBar.kAccentActive
                        : VibeIosBottomActionBar.kTextPrimary,
                  ),
                ),
              ),
            ),
            Container(
              width: 0.7,
              height: height * 0.58,
              color: VibeIosBottomActionBar.kDualKeyBorder,
            ),
            Expanded(
              child: ColoredBox(
                color: rightPressed
                    ? VibeIosBottomActionBar.kDualKeyPressedFill
                    : Colors.transparent,
                child: Center(
                  child: Icon(
                    Icons.chevron_right_rounded,
                    size: iconSize,
                    color: rightPressed
                        ? VibeIosBottomActionBar.kAccentActive
                        : VibeIosBottomActionBar.kTextPrimary,
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _SpaceSwitchHalfHitTarget extends StatelessWidget {
  const _SpaceSwitchHalfHitTarget({
    super.key,
    required this.tooltip,
    required this.onPressedChanged,
    required this.onTap,
  });

  final String tooltip;
  final ValueChanged<bool> onPressedChanged;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: tooltip,
      child: Semantics(
        button: true,
        label: tooltip,
        child: Listener(
          behavior: HitTestBehavior.opaque,
          onPointerDown: (_) => onPressedChanged(true),
          onPointerUp: (_) => onPressedChanged(false),
          onPointerCancel: (_) => onPressedChanged(false),
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: onTap,
            child: ConstrainedBox(
              constraints: const BoxConstraints(minWidth: 44, minHeight: 44),
            ),
          ),
        ),
      ),
    );
  }
}

class _PortraitSlotButton extends StatelessWidget {
  const _PortraitSlotButton({
    super.key,
    required this.icon,
    required this.label,
    required this.active,
    required this.onTap,
  });

  final IconData icon;
  final String label;
  final bool active;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final color = active
        ? VibeIosBottomActionBar.kAccentActive
        : VibeIosBottomActionBar.kTextSecondary;
    final labelColor = active
        ? VibeIosBottomActionBar.kAccentActive
        : VibeIosBottomActionBar.kTextPrimary;

    return Semantics(
      button: true,
      selected: active,
      label: label,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minWidth: 44, minHeight: 44),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 6),
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(icon, size: 20, color: color),
                const SizedBox(height: 3),
                Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  softWrap: false,
                  style: TextStyle(
                    fontSize: 10.5,
                    height: 1.15,
                    fontWeight: active ? FontWeight.w600 : FontWeight.w500,
                    color: labelColor,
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

class _LandscapeSlotButton extends StatelessWidget {
  const _LandscapeSlotButton({
    super.key,
    required this.icon,
    required this.label,
    required this.active,
    required this.onTap,
  });

  final IconData icon;
  final String label;
  final bool active;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final color = active
        ? VibeIosBottomActionBar.kAccentActive
        : VibeIosBottomActionBar.kTextSecondary;
    final labelColor = active
        ? VibeIosBottomActionBar.kAccentActive
        : VibeIosBottomActionBar.kTextPrimary;

    return Semantics(
      button: true,
      selected: active,
      label: label,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minWidth: 44, minHeight: 44),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 6),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(icon, size: 17, color: color),
                const SizedBox(width: 5),
                Flexible(
                  child: Text(
                    label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    softWrap: false,
                    style: TextStyle(
                      fontSize: 11.5,
                      height: 1.1,
                      fontWeight: active ? FontWeight.w600 : FontWeight.w500,
                      color: labelColor,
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
