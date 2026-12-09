import 'dart:ui' as ui;

import 'package:bot_toast/bot_toast.dart';
import 'package:flutter/material.dart';
import 'package:flutter_hbb/common/shared_state.dart';
import 'package:flutter_hbb/common/vibe_glass/vibe_glass_theme.dart';
import 'package:flutter_hbb/common/vibe_glass/vibe_glass_widgets.dart';
import 'package:flutter_hbb/common/vibe_l10n/vibe_l10n.dart';
import 'package:flutter_hbb/consts.dart';
import 'package:flutter_hbb/desktop/widgets/tabbar_widget.dart';
import 'package:flutter_hbb/desktop/widgets/vibe_file_transfer_view.dart';
import 'package:flutter_hbb/models/state_model.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:get/get.dart';

/// Fixed height (`48px`) of [VibeSubWindowTitleBar] used by macOS Port Forward
/// and Terminal companion sub-windows.
const double kVibeSubWindowTitleBarHeight = 48.0;

/// Shared macOS Liquid Glass titlebar (`48px`) for companion sub-windows
/// (Port Forward & Terminal), matching `VibeFileTransferTitleBar`.
class VibeSubWindowTitleBar extends StatelessWidget {
  const VibeSubWindowTitleBar({
    super.key,
    required this.title,
    required this.tabController,
    required this.onAddTab,
    this.addTooltip,
    this.labelBuilder,
    this.onTabSecondaryTap,
  });

  final String title;
  final DesktopTabController tabController;
  final VoidCallback onAddTab;
  final String? addTooltip;
  final String Function(TabInfo tab)? labelBuilder;
  final void Function(String key, Offset globalPosition)? onTabSecondaryTap;

  @override
  Widget build(BuildContext context) {
    final glass = VibeGlassTheme.of(context);
    final resolvedAddTooltip =
        addTooltip ?? context.vibeL10n.subwindowNewSession;
    return Obx(() {
      final state = tabController.state.value;
      final tabs = state.tabs;
      final selectedIndex =
          tabs.isEmpty ? -1 : state.selected.clamp(0, tabs.length - 1);

      return Container(
        height: kVibeSubWindowTitleBarHeight,
        decoration: BoxDecoration(
          color: glass.isDark
              ? const Color.fromRGBO(22, 31, 51, 0.82)
              : const Color.fromRGBO(255, 255, 255, 0.76),
          border: Border(
            bottom: BorderSide(color: glass.divider, width: 1),
          ),
        ),
        child: Stack(
          children: [
            Positioned.fill(
              child: GestureDetector(
                behavior: HitTestBehavior.translucent,
                onPanStart: (_) => startDragging(false),
                onPanEnd: (_) => setMovable(false, false),
                onPanCancel: () => setMovable(false, false),
                onDoubleTap: () =>
                    toggleMaximize(false).then(stateGlobal.setMaximized),
                child: const SizedBox.expand(),
              ),
            ),
            Padding(
              padding: const EdgeInsets.only(left: 78, right: 14),
              child: Row(
                children: [
                  const VibeBotBadge(size: 22),
                  const SizedBox(width: 8),
                  Text(
                    title,
                    style: TextStyle(
                      fontSize: 13.5,
                      fontWeight: FontWeight.w700,
                      color: glass.textPrimary,
                      letterSpacing: -0.1,
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Align(
                      alignment: Alignment.centerLeft,
                      child: SingleChildScrollView(
                        scrollDirection: Axis.horizontal,
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            for (var i = 0; i < tabs.length; i++) ...[
                              _VibeSubTabPill(
                                label: labelBuilder?.call(tabs[i]) ??
                                    lookupFriendlyPeerLabel(tabs[i].key),
                                selected: i == selectedIndex,
                                closable: tabs[i].closable,
                                onTap: () => tabController.jumpTo(i),
                                onClose: () {
                                  if (tabs[i].onTabCloseButton != null) {
                                    tabs[i].onTabCloseButton!();
                                  } else {
                                    tabController.closeBy(tabs[i].key);
                                  }
                                },
                                onSecondaryTap: onTabSecondaryTap == null
                                    ? null
                                    : (pos) =>
                                        onTabSecondaryTap!(tabs[i].key, pos),
                              ),
                              const SizedBox(width: 6),
                            ],
                            _VibeSmallCircleButton(
                              tooltip: resolvedAddTooltip,
                              icon: Icons.add_rounded,
                              size: 26,
                              onPressed: onAddTab,
                            ),
                          ],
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
    });
  }
}

/// Compact (`kDesktopRemoteTabBarHeight = 28px`, zero BackdropFilter) macOS
/// VibeGlass titlebar for the Remote Desktop session window.
///
/// Strictly preserves `kDesktopRemoteTabBarHeight` so remote canvas pointer
/// coordinate mapping and fullscreen geometry remain pixel-accurate.
class VibeRemoteWindowTitleBar extends StatelessWidget {
  const VibeRemoteWindowTitleBar({
    super.key,
    required this.tabController,
    required this.onAddConnection,
    this.labelBuilder,
    this.onTabSecondaryTap,
    this.trailing,
  });

  final DesktopTabController tabController;
  final VoidCallback onAddConnection;
  final String Function(TabInfo tab)? labelBuilder;
  final void Function(String key, Offset globalPosition)? onTabSecondaryTap;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    final glass = VibeGlassTheme.of(context);
    return Obx(() {
      final state = tabController.state.value;
      final tabs = state.tabs;
      final selectedIndex =
          tabs.isEmpty ? -1 : state.selected.clamp(0, tabs.length - 1);

      return Container(
        height: kDesktopRemoteTabBarHeight,
        decoration: BoxDecoration(
          color: glass.isDark
              ? const Color.fromRGBO(18, 25, 42, 0.94)
              : const Color.fromRGBO(245, 248, 255, 0.95),
          border: Border(
            bottom: BorderSide(color: glass.divider, width: 1),
          ),
        ),
        child: Stack(
          children: [
            Positioned.fill(
              child: GestureDetector(
                behavior: HitTestBehavior.translucent,
                onPanStart: (_) => startDragging(false),
                onPanEnd: (_) => setMovable(false, false),
                onPanCancel: () => setMovable(false, false),
                onDoubleTap: () =>
                    toggleMaximize(false).then(stateGlobal.setMaximized),
                child: const SizedBox.expand(),
              ),
            ),
            Padding(
              padding: const EdgeInsets.only(left: 78, right: 10),
              child: Row(
                children: [
                  Expanded(
                    child: Align(
                      alignment: Alignment.centerLeft,
                      child: SingleChildScrollView(
                        scrollDirection: Axis.horizontal,
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            for (var i = 0; i < tabs.length; i++) ...[
                              _VibeRemoteTabPill(
                                tab: tabs[i],
                                selected: i == selectedIndex,
                                labelBuilder: labelBuilder,
                                onTap: () => tabController.jumpTo(i),
                                onClose: () {
                                  if (tabs[i].onTabCloseButton != null) {
                                    tabs[i].onTabCloseButton!();
                                  } else {
                                    tabController.closeBy(tabs[i].key);
                                  }
                                },
                                onSecondaryTap: onTabSecondaryTap == null
                                    ? null
                                    : (pos) =>
                                        onTabSecondaryTap!(tabs[i].key, pos),
                              ),
                              const SizedBox(width: 5),
                            ],
                            _VibeSmallCircleButton(
                              tooltip:
                                  context.vibeL10n.remoteConnectOtherDevice,
                              icon: Icons.add_rounded,
                              size: 20,
                              onPressed: onAddConnection,
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                  if (trailing != null) ...[
                    const SizedBox(width: 8),
                    trailing!,
                  ],
                ],
              ),
            ),
          ],
        ),
      );
    });
  }
}

class _VibeRemoteTabPill extends StatefulWidget {
  const _VibeRemoteTabPill({
    required this.tab,
    required this.selected,
    required this.onTap,
    required this.onClose,
    this.labelBuilder,
    this.onSecondaryTap,
  });

  final TabInfo tab;
  final bool selected;
  final VoidCallback onTap;
  final VoidCallback onClose;
  final String Function(TabInfo tab)? labelBuilder;
  final ValueChanged<Offset>? onSecondaryTap;

  @override
  State<_VibeRemoteTabPill> createState() => _VibeRemoteTabPillState();
}

class _VibeRemoteTabPillState extends State<_VibeRemoteTabPill> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final glass = VibeGlassTheme.of(context);
    final key = widget.tab.key;
    final label = widget.labelBuilder?.call(widget.tab) ??
        DesktopTab.tablabelGetter(key).value;

    return MouseRegion(
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: Listener(
        onPointerDown: (e) {
          if (e.kind == ui.PointerDeviceKind.mouse && e.buttons == 2) {
            widget.onSecondaryTap?.call(e.position);
          }
        },
        child: GestureDetector(
          onTap: widget.onTap,
          child: Container(
            height: 22,
            constraints: const BoxConstraints(maxWidth: 180),
            padding: const EdgeInsets.only(left: 8, right: 5),
            decoration: BoxDecoration(
              color: widget.selected
                  ? glass.brandSoft
                  : (_hovered ? glass.glassElevated : Colors.transparent),
              borderRadius: BorderRadius.circular(999),
              border: Border.all(
                color: widget.selected
                    ? glass.brandOrbitStart.withAlpha(130)
                    : (_hovered ? glass.glassBorderOuter : Colors.transparent),
                width: 1,
              ),
            ),
            child: Obx(() {
              final connectionType = ConnectionTypeState.find(key);
              final hasConnIcon = connectionType.isValid();
              return Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (hasConnIcon) ...[
                    SvgPicture.asset(
                      'assets/${connectionType.secure.value}${connectionType.direct.value}.svg',
                      width: 12,
                      height: 12,
                    ),
                    const SizedBox(width: 5),
                  ] else ...[
                    Icon(
                      Icons.desktop_mac_rounded,
                      size: 12,
                      color: widget.selected
                          ? glass.brandOrbitStart
                          : glass.textMuted,
                    ),
                    const SizedBox(width: 5),
                  ],
                  Flexible(
                    child: Text(
                      label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 11.5,
                        fontWeight:
                            widget.selected ? FontWeight.w700 : FontWeight.w500,
                        color: widget.selected
                            ? glass.textPrimary
                            : glass.textSecondary,
                      ),
                    ),
                  ),
                  if (widget.tab.closable) ...[
                    const SizedBox(width: 4),
                    InkWell(
                      borderRadius: BorderRadius.circular(999),
                      onTap: widget.onClose,
                      child: Padding(
                        padding: const EdgeInsets.all(1.5),
                        child: Icon(
                          Icons.close_rounded,
                          size: 12,
                          color: glass.textMuted,
                        ),
                      ),
                    ),
                  ],
                ],
              );
            }),
          ),
        ),
      ),
    );
  }
}

class _VibeSubTabPill extends StatefulWidget {
  const _VibeSubTabPill({
    required this.label,
    required this.selected,
    required this.closable,
    required this.onTap,
    required this.onClose,
    this.onSecondaryTap,
  });

  final String label;
  final bool selected;
  final bool closable;
  final VoidCallback onTap;
  final VoidCallback onClose;
  final ValueChanged<Offset>? onSecondaryTap;

  @override
  State<_VibeSubTabPill> createState() => _VibeSubTabPillState();
}

class _VibeSubTabPillState extends State<_VibeSubTabPill> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final glass = VibeGlassTheme.of(context);
    return MouseRegion(
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: Listener(
        onPointerDown: (e) {
          if (e.kind == ui.PointerDeviceKind.mouse && e.buttons == 2) {
            widget.onSecondaryTap?.call(e.position);
          }
        },
        child: GestureDetector(
          onTap: widget.onTap,
          child: Container(
            height: 28,
            constraints: const BoxConstraints(maxWidth: 190),
            padding: const EdgeInsets.only(left: 10, right: 6),
            decoration: BoxDecoration(
              color: widget.selected
                  ? glass.brandSoft
                  : (_hovered ? glass.glassElevated : glass.glassSurface),
              borderRadius: BorderRadius.circular(999),
              border: Border.all(
                color: widget.selected
                    ? glass.brandOrbitStart.withAlpha(140)
                    : glass.glassBorderOuter,
                width: 1,
              ),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Flexible(
                  child: Text(
                    widget.label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight:
                          widget.selected ? FontWeight.w700 : FontWeight.w500,
                      color: widget.selected
                          ? glass.textPrimary
                          : glass.textSecondary,
                    ),
                  ),
                ),
                if (widget.closable) ...[
                  const SizedBox(width: 4),
                  InkWell(
                    borderRadius: BorderRadius.circular(999),
                    onTap: widget.onClose,
                    child: Padding(
                      padding: const EdgeInsets.all(2),
                      child: Icon(
                        Icons.close_rounded,
                        size: 13,
                        color: glass.textMuted,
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

class _VibeSmallCircleButton extends StatelessWidget {
  const _VibeSmallCircleButton({
    required this.tooltip,
    required this.icon,
    required this.size,
    required this.onPressed,
  });

  final String tooltip;
  final IconData icon;
  final double size;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final glass = VibeGlassTheme.of(context);
    return Tooltip(
      message: tooltip,
      child: InkWell(
        borderRadius: BorderRadius.circular(999),
        onTap: onPressed,
        child: Container(
          width: size,
          height: size,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: glass.glassSurface,
            shape: BoxShape.circle,
            border: Border.all(color: glass.glassBorderOuter, width: 1),
          ),
          child: Icon(
            icon,
            size: size * 0.62,
            color: glass.textSecondary,
          ),
        ),
      ),
    );
  }
}

/// Helper to display a right-click context menu anchored to a global position.
void showVibeTabContextMenu(
  Widget Function(CancelFunc cancelFunc) builder,
  Offset target,
) {
  showRightMenu(builder, target: target);
}
