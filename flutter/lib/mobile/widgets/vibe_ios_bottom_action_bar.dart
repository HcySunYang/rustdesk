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

/// Fixed 4-slot darkroom bottom action bar (`P08` / `P12`):
/// `Windows` (`Ctrl+Up`) | `Desktop` (`Cmd+F3`) | `Keyboard` | `Actions`.
///
/// Always uses locked darkroom palette tokens regardless of system Light/Dark
/// mode, guarantees `>= 44 × 44 pt` hit targets for every slot, and renders
/// zero per-frame blur layers over remote video.
class VibeIosBottomActionBar extends StatelessWidget {
  const VibeIosBottomActionBar({
    super.key,
    required this.onTapMissionControl,
    required this.onTapShowDesktop,
    required this.onTapKeyboard,
    required this.onTapActions,
    this.keyboardActive = false,
    this.actionsActive = false,
    this.landscapeCollapsed = false,
    this.onToggleLandscapeCollapsed,
  });

  final VoidCallback onTapMissionControl;
  final VoidCallback onTapShowDesktop;
  final VoidCallback onTapKeyboard;
  final VoidCallback onTapActions;
  final bool keyboardActive;
  final bool actionsActive;
  final bool landscapeCollapsed;
  final VoidCallback? onToggleLandscapeCollapsed;

  static const Color kBarBackground = Color(0xFF0A0B0E);
  static const Color kBarBorder = Color(0xFF222630);
  static const Color kAccentActive = Color(0xFF4F7CFF);
  static const Color kTextPrimary = Color(0xFFF3F5F9);
  static const Color kTextSecondary = Color(0xFF9CA3B2);
  static const Color kHandleBackground = Color.fromRGBO(10, 11, 14, 0.84);

  static const double kPortraitContentHeight = 54.0;
  static const double kLandscapeVisualHeight = 42.0;
  static const double kIpadIslandWidth = 420.0;
  static const double kIpadIslandHeight = 56.0;
  static const double kIpadIslandBottomGap = 10.0;
  static const double kIpadIslandRadius = 18.0;

  static const Key barKey = Key('vibe_ios_bottom_action_bar');
  static const Key islandKey = Key('vibe_ios_bottom_action_island');
  static const Key missionControlKey = Key('vibe_ios_bottom_mission_control');
  static const Key showDesktopKey = Key('vibe_ios_bottom_show_desktop');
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
              child: _PortraitSlotButton(
                key: missionControlKey,
                icon: Icons.grid_view_rounded,
                label: l10n.iosBottomMissionControl,
                active: false,
                onTap: onTapMissionControl,
              ),
            ),
            Expanded(
              child: _PortraitSlotButton(
                key: showDesktopKey,
                icon: Icons.desktop_mac_rounded,
                label: l10n.iosBottomShowDesktop,
                active: false,
                onTap: onTapShowDesktop,
              ),
            ),
            Expanded(
              child: _PortraitSlotButton(
                key: keyboardKey,
                icon: Icons.keyboard_rounded,
                label: l10n.iosBottomKeyboard,
                active: keyboardActive,
                onTap: onTapKeyboard,
              ),
            ),
            Expanded(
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
                  child: _LandscapeSlotButton(
                    key: missionControlKey,
                    icon: Icons.grid_view_rounded,
                    label: l10n.iosBottomMissionControl,
                    active: false,
                    onTap: onTapMissionControl,
                  ),
                ),
                Expanded(
                  child: _LandscapeSlotButton(
                    key: showDesktopKey,
                    icon: Icons.desktop_mac_rounded,
                    label: l10n.iosBottomShowDesktop,
                    active: false,
                    onTap: onTapShowDesktop,
                  ),
                ),
                Expanded(
                  child: _LandscapeSlotButton(
                    key: keyboardKey,
                    icon: Icons.keyboard_rounded,
                    label: l10n.iosBottomKeyboard,
                    active: keyboardActive,
                    onTap: onTapKeyboard,
                  ),
                ),
                Expanded(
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
                child: _PortraitSlotButton(
                  key: missionControlKey,
                  icon: Icons.grid_view_rounded,
                  label: l10n.iosBottomMissionControl,
                  active: false,
                  onTap: onTapMissionControl,
                ),
              ),
              Expanded(
                child: _PortraitSlotButton(
                  key: showDesktopKey,
                  icon: Icons.desktop_mac_rounded,
                  label: l10n.iosBottomShowDesktop,
                  active: false,
                  onTap: onTapShowDesktop,
                ),
              ),
              Expanded(
                child: _PortraitSlotButton(
                  key: keyboardKey,
                  icon: Icons.keyboard_rounded,
                  label: l10n.iosBottomKeyboard,
                  active: keyboardActive,
                  onTap: onTapKeyboard,
                ),
              ),
              Expanded(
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
