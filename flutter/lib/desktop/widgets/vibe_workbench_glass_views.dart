import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_hbb/common/formatter/id_formatter.dart';
import 'package:flutter_hbb/common/vibe_device_cover_store.dart';
import 'package:flutter_hbb/common/vibe_devices_controller.dart';
import 'package:flutter_hbb/common/vibe_glass/vibe_glass_menu.dart';
import 'package:flutter_hbb/common/vibe_glass/vibe_glass_theme.dart';
import 'package:flutter_hbb/common/vibe_glass/vibe_glass_widgets.dart';
import 'package:flutter_hbb/common/vibe_l10n/vibe_l10n.dart';
import 'package:flutter_hbb/common/vibe_tailscale_controller.dart';
import 'package:flutter_hbb/desktop/pages/vibe_home_workbench.dart';
import 'package:flutter_hbb/desktop/pages/vibe_kvm_controller.dart';
import 'package:flutter_hbb/models/state_model.dart';

/// Quick tool identifiers shown in the `S01` floating command dock and `S03a`
/// reorderable quick-tools sheet.
const List<String> kVibeDefaultQuickToolsOrder = <String>[
  'kvm',
  'file',
  'terminal',
  'port',
];

/// Normalizes a persisted quick-tool order list so every known tool appears
/// exactly once and unknown entries are safely ignored.
List<String> normalizeVibeQuickToolsOrder(Iterable<String>? raw) {
  final seen = <String>{};
  final result = <String>[];
  if (raw != null) {
    for (final item in raw) {
      final clean = item.trim().toLowerCase();
      if (kVibeDefaultQuickToolsOrder.contains(clean) && seen.add(clean)) {
        result.add(clean);
      }
    }
  }
  for (final fallback in kVibeDefaultQuickToolsOrder) {
    if (seen.add(fallback)) {
      result.add(fallback);
    }
  }
  return List.unmodifiable(result);
}

/// Active right-pane surface inside the Pure Liquid Glass macOS main window.
enum VibeMacWorkspaceSection {
  deviceDetail,
  allDevices,
  remoteHelp,
}

/// Returns `true` when [device] is eligible as a macOS Input Share (KVM) peer
/// — rejecting mobile form factors (iPhone/iPad) and non-macOS platforms.
bool isVibeMacOsKvmEligibleDevice(VibeDeviceItem device) {
  if (device.formFactor == VibeDeviceFormFactor.mobile) return false;
  final plat = device.platform.trim().toLowerCase();
  final os = device.os.trim().toLowerCase();
  final combined = '$plat $os';
  if (combined.contains('windows') ||
      combined.contains('linux') ||
      combined.contains('android') ||
      combined.contains('ios')) {
    return false;
  }
  return true;
}

/// Detached `234px` floating frosted glass sidebar (inset `10px`, `R14`) matching
/// Figma `S01` / `S01-Dark` / `S02` / `S02b`.
class VibeDetachedGlassSidebar extends StatelessWidget {
  const VibeDetachedGlassSidebar({
    super.key,
    this.width = 234,
    required this.remoteDevices,
    required this.selectedDeviceId,
    required this.activeSection,
    required this.isLoggedIn,
    required this.userName,
    required this.permissions,
    required this.kvmSupported,
    required this.kvmState,
    required this.myId,
    required this.isTailnetTrusted,
    required this.onSelectDevice,
    required this.onSelectAllDevices,
    required this.onSelectRemoteHelp,
    this.onOpenKvm,
    required this.onOpenDeskSync,
    required this.onLogin,
    required this.onOpenAccountCenter,
    required this.onOpenPermissions,
    this.onStartWindowDrag,
    this.onEndWindowDrag,
    this.onToggleMaximize,
  });

  final double width;
  final List<VibeDeviceItem> remoteDevices;
  final String? selectedDeviceId;
  final VibeMacWorkspaceSection activeSection;
  final bool isLoggedIn;
  final String userName;
  final VibePermissionSnapshot permissions;
  final bool kvmSupported;
  final VibeKvmState kvmState;
  final String myId;
  final bool Function(VibeDeviceItem device) isTailnetTrusted;
  final ValueChanged<VibeDeviceItem> onSelectDevice;
  final VoidCallback onSelectAllDevices;
  final VoidCallback onSelectRemoteHelp;
  final VoidCallback? onOpenKvm;
  final VoidCallback onOpenDeskSync;
  final VoidCallback onLogin;
  final VoidCallback onOpenAccountCenter;
  final VoidCallback onOpenPermissions;
  final VoidCallback? onStartWindowDrag;
  final VoidCallback? onEndWindowDrag;
  final VoidCallback? onToggleMaximize;

  static const Key sidebarKey = Key('vibe_detached_glass_sidebar');
  static const Key allDevicesNavKey = Key('vibe_sidebar_all_devices');
  static const Key remoteHelpNavKey = Key('vibe_sidebar_remote_help');
  static const Key kvmNavKey = Key('vibe_sidebar_kvm');
  static const Key deskSyncNavKey = Key('vibe_sidebar_desk_sync');
  static const Key permissionsPillKey = Key('vibe_sidebar_permissions_pill');
  static Key deviceNavKey(String id) => Key('vibe_sidebar_device_$id');

  @override
  Widget build(BuildContext context) {
    final glass = VibeGlassTheme.of(context);
    final l10n = context.vibeL10n;
    final onlineCount = remoteDevices.where((d) => d.online).length;
    final sidebarDevices = remoteDevices.take(5).toList(growable: false);
    final kvmReady =
        kvmState.isRunning || kvmState.status == VibeKvmStatus.paused;

    return Container(
      key: sidebarKey,
      width: width,
      margin: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: glass.glassSidebar,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(
          color: glass.isDark ? glass.glassBorderInner : glass.glassBorderOuter,
          width: 1,
        ),
        boxShadow: [
          BoxShadow(
            color: glass.glassShadow,
            blurRadius: 18,
            offset: const Offset(0, 6),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // Top draggable macOS traffic-light clearance + brand header
          GestureDetector(
            key: const ValueKey('vibe-titlebar-drag-spacer'),
            behavior: HitTestBehavior.translucent,
            onPanStart: (_) => onStartWindowDrag?.call(),
            onPanEnd: (_) => onEndWindowDrag?.call(),
            onPanCancel: () => onEndWindowDrag?.call(),
            onDoubleTap: () => onToggleMaximize?.call(),
            child: Container(
              height: 44,
              padding: EdgeInsets.only(left: width < 220 ? 56 : 76, right: 12),
              alignment: Alignment.centerRight,
              child: Row(
                mainAxisAlignment: MainAxisAlignment.end,
                mainAxisSize: MainAxisSize.min,
                children: [
                  const VibeBotBadge(size: 18),
                  const SizedBox(width: 7),
                  Flexible(
                    child: Text(
                      'VibeRemote',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 13.5,
                        fontWeight: FontWeight.w700,
                        letterSpacing: -0.2,
                        color: glass.textPrimary,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),

          Expanded(
            child: ListView(
              padding: const EdgeInsets.fromLTRB(10, 4, 10, 8),
              children: [
                // Section 1: MY MACS
                Padding(
                  padding: const EdgeInsets.fromLTRB(8, 2, 8, 6),
                  child: Row(
                    children: [
                      Expanded(
                        child: Text(
                          l10n.workbenchSectionMyMacs,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 11,
                            fontWeight: FontWeight.w600,
                            letterSpacing: 0.3,
                            color: glass.textMuted,
                          ),
                        ),
                      ),
                      Text(
                        l10n.workbenchOnlineCount(onlineCount),
                        style: TextStyle(
                          fontSize: 11,
                          fontWeight: FontWeight.w600,
                          color: onlineCount > 0 ? glass.mint : glass.textMuted,
                        ),
                      ),
                    ],
                  ),
                ),
                for (final device in sidebarDevices) ...[
                  _SidebarDeviceRow(
                    key: deviceNavKey(device.id),
                    device: device,
                    selected:
                        activeSection == VibeMacWorkspaceSection.deviceDetail &&
                            trimID(selectedDeviceId ?? '') == trimID(device.id),
                    isDirect: device.online && isTailnetTrusted(device),
                    isOccupied: device.otherRemoteSessions(myId).isNotEmpty,
                    onTap: () => onSelectDevice(device),
                  ),
                  const SizedBox(height: 3),
                ],
                _SidebarActionRow(
                  key: allDevicesNavKey,
                  icon: Icons.grid_view_rounded,
                  label: l10n.workbenchAllDevicesNav,
                  selected: activeSection == VibeMacWorkspaceSection.allDevices,
                  trailing: Text(
                    '${remoteDevices.length}',
                    style: glass.monoStyle(
                      fontSize: 11.5,
                      color: activeSection == VibeMacWorkspaceSection.allDevices
                          ? glass.textPrimary
                          : glass.textMuted,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  onTap: onSelectAllDevices,
                ),

                const SizedBox(height: 16),

                // Section 2: CONTINUITY & HELP
                Padding(
                  padding: const EdgeInsets.fromLTRB(8, 2, 8, 6),
                  child: Text(
                    l10n.workbenchSectionContinuity,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w600,
                      letterSpacing: 0.3,
                      color: glass.textMuted,
                    ),
                  ),
                ),
                _SidebarActionRow(
                  key: remoteHelpNavKey,
                  icon: Icons.bolt_rounded,
                  label: l10n.workbenchQuickConnectOpen,
                  selected: activeSection == VibeMacWorkspaceSection.remoteHelp,
                  onTap: onSelectRemoteHelp,
                ),
                const SizedBox(height: 3),
                _SidebarActionRow(
                  key: kvmNavKey,
                  icon: Icons.devices_rounded,
                  label: l10n.workbenchNavKvm,
                  selected: false,
                  trailing: (kvmReady || kvmSupported) && onOpenKvm != null
                      ? Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 7,
                            vertical: 2,
                          ),
                          decoration: BoxDecoration(
                            color: kvmReady ? glass.mintSoft : glass.brandSoft,
                            borderRadius: BorderRadius.circular(999),
                          ),
                          child: Text(
                            l10n.workbenchStatusReadyBadge,
                            style: TextStyle(
                              fontSize: 10,
                              fontWeight: FontWeight.w600,
                              color: kvmReady ? glass.mint : glass.textSecondary,
                            ),
                          ),
                        )
                      : null,
                  onTap: onOpenKvm,
                ),
                const SizedBox(height: 3),
                _SidebarActionRow(
                  key: deskSyncNavKey,
                  icon: Icons.bedtime_outlined,
                  label: l10n.workbenchNavDeskSync,
                  selected: false,
                  onTap: onOpenDeskSync,
                ),
              ],
            ),
          ),

          // Bottom pinned user + 3/3 permissions capsule
          Padding(
            padding: const EdgeInsets.fromLTRB(10, 4, 10, 10),
            child: _buildBottomAccountCard(context, glass, l10n),
          ),
        ],
      ),
    );
  }

  Widget _buildBottomAccountCard(
    BuildContext context,
    VibeGlassTheme glass,
    VibeStrings l10n,
  ) {
    final permsReady = permissions.allReady;
    final permColor = permsReady ? glass.mint : glass.amber;
    final resolvedName = userName.trim().isNotEmpty
        ? userName.trim()
        : l10n.workbenchDefaultUserName;
    final initials = _initialsFor(resolvedName);

    return Container(
      key: permissionsPillKey,
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 9),
      decoration: BoxDecoration(
        color: glass.surfaceInset,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: glass.borderHairline, width: 1),
      ),
      child: Row(
        children: [
          MouseRegion(
            cursor: SystemMouseCursors.click,
            child: GestureDetector(
              onTap: isLoggedIn ? onOpenAccountCenter : onLogin,
              child: Container(
                width: 30,
                height: 30,
                decoration: BoxDecoration(
                  gradient: glass.primaryCtaGradient,
                  shape: BoxShape.circle,
                ),
                alignment: Alignment.center,
                child: isLoggedIn
                    ? Text(
                        initials,
                        style: TextStyle(
                          fontSize: 11,
                          fontWeight: FontWeight.w700,
                          color: glass.primaryCtaFg,
                        ),
                      )
                    : Icon(
                        Icons.person_outline_rounded,
                        size: 16,
                        color: glass.primaryCtaFg,
                      ),
              ),
            ),
          ),
          const SizedBox(width: 9),
          Expanded(
            child: MouseRegion(
              cursor: SystemMouseCursors.click,
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: isLoggedIn ? onOpenAccountCenter : onLogin,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      isLoggedIn ? resolvedName : l10n.workbenchLoginCardTitle,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w600,
                        color: glass.textPrimary,
                      ),
                    ),
                    const SizedBox(height: 1),
                    Text(
                      l10n.workbenchPermissionsSummary(permissions.readyCount),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 10.5,
                        fontWeight: FontWeight.w600,
                        color: permColor,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
          MouseRegion(
            cursor: SystemMouseCursors.click,
            child: Tooltip(
              message: l10n.workbenchPermissionsTitle,
              child: GestureDetector(
                onTap: onOpenPermissions,
                child: Padding(
                  padding: const EdgeInsets.all(4),
                  child: Icon(
                    permsReady
                        ? Icons.verified_user_outlined
                        : Icons.gpp_maybe_outlined,
                    size: 16,
                    color: permColor,
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  String _initialsFor(String name) {
    final trimmed = name.trim();
    if (trimmed.isEmpty) return 'VR';
    final parts = trimmed.split(RegExp(r'\s+'));
    if (parts.length >= 2 && parts[0].isNotEmpty && parts[1].isNotEmpty) {
      return '${parts[0][0]}${parts[1][0]}'.toUpperCase();
    }
    return trimmed.length >= 2
        ? trimmed.substring(0, 2).toUpperCase()
        : trimmed.toUpperCase();
  }
}

class _SidebarDeviceRow extends StatefulWidget {
  const _SidebarDeviceRow({
    super.key,
    required this.device,
    required this.selected,
    required this.isDirect,
    required this.isOccupied,
    required this.onTap,
  });

  final VibeDeviceItem device;
  final bool selected;
  final bool isDirect;
  final bool isOccupied;
  final VoidCallback onTap;

  @override
  State<_SidebarDeviceRow> createState() => _SidebarDeviceRowState();
}

class _SidebarDeviceRowState extends State<_SidebarDeviceRow> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final glass = VibeGlassTheme.of(context);
    final l10n = context.vibeL10n;
    final online = widget.device.online;

    final Color bg;
    if (widget.selected) {
      bg = glass.isDark
          ? const Color.fromRGBO(255, 255, 255, 0.10)
          : Colors.white;
    } else if (_hovered) {
      bg = glass.isDark
          ? const Color.fromRGBO(255, 255, 255, 0.05)
          : const Color.fromRGBO(15, 23, 42, 0.04);
    } else {
      bg = Colors.transparent;
    }

    final Color dotColor = !online
        ? glass.textMuted.withAlpha(130)
        : (widget.isOccupied ? glass.amber : glass.mint);
    final String? statusText = !online
        ? null
        : (widget.isOccupied
            ? l10n.workbenchStatusInUseShort
            : (widget.isDirect ? l10n.workbenchStatusDirectShort : null));

    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: widget.onTap,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 130),
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 7),
          decoration: BoxDecoration(
            color: bg,
            borderRadius: BorderRadius.circular(10),
            border: widget.selected
                ? Border.all(
                    color: glass.isDark
                        ? const Color.fromRGBO(255, 255, 255, 0.12)
                        : const Color.fromRGBO(15, 23, 42, 0.08),
                    width: 1,
                  )
                : null,
            boxShadow: widget.selected && !glass.isDark
                ? const [
                    BoxShadow(
                      color: Color.fromRGBO(15, 23, 42, 0.05),
                      blurRadius: 6,
                      offset: Offset(0, 2),
                    ),
                  ]
                : null,
          ),
          child: Row(
            children: [
              Container(
                width: 26,
                height: 26,
                decoration: BoxDecoration(
                  gradient: widget.selected ? glass.primaryCtaGradient : null,
                  color: widget.selected ? null : glass.surfaceInset,
                  borderRadius: BorderRadius.circular(7),
                  border: widget.selected
                      ? null
                      : Border.all(color: glass.borderHairline, width: 1),
                ),
                alignment: Alignment.center,
                child: Icon(
                  Icons.laptop_mac_rounded,
                  size: 14,
                  color: widget.selected
                      ? glass.primaryCtaFg
                      : glass.textSecondary,
                ),
              ),
              const SizedBox(width: 9),
              Expanded(
                child: Text(
                  widget.device.displayTitle,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 12.5,
                    fontWeight:
                        widget.selected ? FontWeight.w600 : FontWeight.w500,
                    color: online ? glass.textPrimary : glass.textMuted,
                  ),
                ),
              ),
              if (statusText != null) ...[
                const SizedBox(width: 4),
                Text(
                  statusText,
                  style: TextStyle(
                    fontSize: 10.5,
                    fontWeight: FontWeight.w600,
                    color: dotColor,
                  ),
                ),
              ],
              const SizedBox(width: 5),
              Container(
                width: 6.5,
                height: 6.5,
                decoration: BoxDecoration(
                  color: dotColor,
                  shape: BoxShape.circle,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _SidebarActionRow extends StatefulWidget {
  const _SidebarActionRow({
    super.key,
    required this.icon,
    required this.label,
    required this.selected,
    required this.onTap,
    this.trailing,
  });

  final IconData icon;
  final String label;
  final bool selected;
  final VoidCallback? onTap;
  final Widget? trailing;

  @override
  State<_SidebarActionRow> createState() => _SidebarActionRowState();
}

class _SidebarActionRowState extends State<_SidebarActionRow> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final glass = VibeGlassTheme.of(context);
    final enabled = widget.onTap != null;
    final Color bg;
    if (widget.selected) {
      bg = glass.isDark
          ? const Color.fromRGBO(255, 255, 255, 0.10)
          : Colors.white;
    } else if (_hovered && enabled) {
      bg = glass.isDark
          ? const Color.fromRGBO(255, 255, 255, 0.05)
          : const Color.fromRGBO(15, 23, 42, 0.04);
    } else {
      bg = Colors.transparent;
    }

    return MouseRegion(
      cursor: enabled ? SystemMouseCursors.click : SystemMouseCursors.basic,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: widget.onTap,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 130),
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 7),
          decoration: BoxDecoration(
            color: bg,
            borderRadius: BorderRadius.circular(10),
            border: widget.selected
                ? Border.all(
                    color: glass.isDark
                        ? const Color.fromRGBO(255, 255, 255, 0.12)
                        : const Color.fromRGBO(15, 23, 42, 0.08),
                    width: 1,
                  )
                : null,
          ),
          child: Row(
            children: [
              Container(
                width: 26,
                height: 26,
                decoration: BoxDecoration(
                  gradient: widget.selected ? glass.primaryCtaGradient : null,
                  color: widget.selected ? null : glass.surfaceInset,
                  borderRadius: BorderRadius.circular(7),
                  border: widget.selected
                      ? null
                      : Border.all(color: glass.borderHairline, width: 1),
                ),
                alignment: Alignment.center,
                child: Icon(
                  widget.icon,
                  size: 14,
                  color: widget.selected
                      ? glass.primaryCtaFg
                      : (enabled ? glass.textSecondary : glass.textMuted),
                ),
              ),
              const SizedBox(width: 9),
              Expanded(
                child: Text(
                  widget.label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 12.5,
                    fontWeight:
                        widget.selected ? FontWeight.w600 : FontWeight.w500,
                    color: !enabled
                        ? glass.textMuted
                        : (widget.selected
                            ? glass.textPrimary
                            : glass.textSecondary),
                  ),
                ),
              ),
              if (widget.trailing != null) ...[
                const SizedBox(width: 6),
                widget.trailing!,
              ],
            ],
          ),
        ),
      ),
    );
  }
}

/// `S01` / `S01-Dark` · Device Dedicated Home View:
/// `16:10` real device cover stage + floating Liquid Glass Command Dock +
/// single-line quiet device info bar (strictly zero redundant bottom dual cards).
class VibeDeviceHeroStageView extends StatelessWidget {
  const VibeDeviceHeroStageView({
    super.key,
    required this.device,
    required this.deviceIndex,
    required this.serverTime,
    required this.myId,
    required this.coverStore,
    required this.quickToolsOrder,
    required this.isDirect,
    required this.isRefreshing,
    required this.isDisconnecting,
    required this.onConnect,
    required this.onKvmPrimaryAction,
    required this.onOpenQuickTools,
    required this.onRefresh,
    required this.onCopyDeviceId,
    this.onDisconnectAll,
  });

  final VibeDeviceItem device;
  final int deviceIndex;
  final int serverTime;
  final String myId;
  final VibeDeviceCoverStore? coverStore;
  final List<String> quickToolsOrder;
  final bool isDirect;
  final bool isRefreshing;
  final bool isDisconnecting;
  final ValueChanged<VibeConnectAction> onConnect;
  final VoidCallback? onKvmPrimaryAction;
  final VoidCallback onOpenQuickTools;
  final VoidCallback onRefresh;
  final VoidCallback onCopyDeviceId;
  final VoidCallback? onDisconnectAll;

  static const Key stageKey = Key('vibe_s01_cover_stage');
  static const Key dockKey = Key('vibe_s01_command_dock');
  static const Key moreToolsBtnKey = Key('vibe_s01_more_tools_btn');
  static const Key infoBarKey = Key('vibe_s01_info_bar');

  @override
  Widget build(BuildContext context) {
    final glass = VibeGlassTheme.of(context);
    final l10n = context.vibeL10n;
    final online = device.online;
    final canConnect = online || isDirect;
    final otherSessions = device.otherRemoteSessions(myId);
    final isOccupied = otherSessions.isNotEmpty;
    final formattedId = formatID(device.id);
    final activity = device.heartbeatLabel(serverTime, l10n);
    final osSummary = device.os.trim().isNotEmpty ? device.os.trim() : 'macOS';

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // 16:10 real device cover stage with floating Liquid Glass command dock
        Expanded(
          child: Center(
            child: AspectRatio(
              aspectRatio: 16 / 10,
              child: Container(
                key: stageKey,
                clipBehavior: Clip.antiAlias,
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(18),
                  border: Border.all(
                    color: glass.isDark
                        ? const Color.fromRGBO(255, 255, 255, 0.12)
                        : const Color.fromRGBO(15, 23, 42, 0.08),
                    width: 1,
                  ),
                  boxShadow: [
                    BoxShadow(
                      color: glass.isDark
                          ? const Color.fromRGBO(0, 0, 0, 0.45)
                          : const Color.fromRGBO(15, 23, 42, 0.10),
                      blurRadius: 24,
                      offset: const Offset(0, 10),
                    ),
                  ],
                ),
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    if (coverStore != null)
                      VibeDeviceCoverView(
                        store: coverStore!,
                        deviceId: device.id,
                        coverHash: device.coverHash,
                        isDark: glass.isDark,
                        offline: !online,
                      )
                    else
                      Stack(
                        fit: StackFit.expand,
                        children: [
                          VibeDefaultDeviceCover(isDark: glass.isDark),
                          if (!online)
                            ColoredBox(
                              color: glass.isDark
                                  ? const Color.fromRGBO(15, 17, 23, 0.45)
                                  : const Color.fromRGBO(246, 247, 251, 0.45),
                            ),
                        ],
                      ),

                    // Subtle bottom scrim so floating dock has crisp separation
                    const Positioned.fill(
                      child: IgnorePointer(
                        child: DecoratedBox(
                          decoration: BoxDecoration(
                            gradient: LinearGradient(
                              begin: Alignment.topCenter,
                              end: Alignment.bottomCenter,
                              stops: [0.55, 1.0],
                              colors: [
                                Color.fromRGBO(0, 0, 0, 0.0),
                                Color.fromRGBO(0, 0, 0, 0.22),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ),

                    // Top-right crisp dark glass metadata HUD pill
                    Positioned(
                      top: 14,
                      right: 14,
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          if (isOccupied) ...[
                            Container(
                              key: const ValueKey('vibe-s01-in-use-badge'),
                              padding: const EdgeInsets.symmetric(
                                horizontal: 10,
                                vertical: 5,
                              ),
                              decoration: BoxDecoration(
                                color: const Color.fromRGBO(18, 20, 26, 0.72),
                                borderRadius: BorderRadius.circular(999),
                                border: Border.all(
                                  color: VibeGlassTheme.dark.amber.withAlpha(170),
                                  width: 1,
                                ),
                              ),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Container(
                                    width: 6,
                                    height: 6,
                                    decoration: BoxDecoration(
                                      color: VibeGlassTheme.dark.amber,
                                      shape: BoxShape.circle,
                                    ),
                                  ),
                                  const SizedBox(width: 6),
                                  Text(
                                    l10n.deviceInUseBadge,
                                    style: TextStyle(
                                      fontSize: 11.5,
                                      fontWeight: FontWeight.w600,
                                      color: VibeGlassTheme.dark.amber,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            const SizedBox(width: 8),
                          ],
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 11,
                              vertical: 5,
                            ),
                            decoration: BoxDecoration(
                              color: const Color.fromRGBO(18, 20, 26, 0.58),
                              borderRadius: BorderRadius.circular(999),
                              border: Border.all(
                                color: const Color.fromRGBO(255, 255, 255, 0.16),
                                width: 1,
                              ),
                            ),
                            child: Text(
                              device.cpu.trim().isNotEmpty
                                  ? '${device.cpu.trim()} · $osSummary'
                                  : osSummary,
                              style: const TextStyle(
                                fontSize: 11.5,
                                fontWeight: FontWeight.w500,
                                color: Color(0xFFF3F4F6),
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),

                    // Bottom-center Floating Liquid Glass Command Dock
                    Positioned(
                      left: 16,
                      right: 16,
                      bottom: 18,
                      child: Center(
                        child: SingleChildScrollView(
                          scrollDirection: Axis.horizontal,
                          child: _buildFloatingCommandDock(
                            glass,
                            l10n,
                            canConnect,
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),

        const SizedBox(height: 12),

        // Single-line quiet device info bar (no redundant bottom dual cards)
        Container(
          key: infoBarKey,
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
          decoration: BoxDecoration(
            color: glass.surfaceCard,
            borderRadius: BorderRadius.circular(13),
            border: Border.all(color: glass.borderHairline, width: 1),
          ),
          child: Row(
            children: [
              Expanded(
                child: Wrap(
                  spacing: 10,
                  runSpacing: 4,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          '${l10n.workbenchDeviceIdLabel}  ',
                          style: TextStyle(
                            fontSize: 12,
                            color: glass.textMuted,
                          ),
                        ),
                        Text(
                          formattedId,
                          style: glass.monoStyle(
                            fontSize: 12.5,
                            color: glass.textPrimary,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ],
                    ),
                    Text('·', style: TextStyle(color: glass.textMuted)),
                    Text(
                      osSummary,
                      style: TextStyle(
                        fontSize: 12,
                        color: glass.textSecondary,
                      ),
                    ),
                    if (device.memory.trim().isNotEmpty) ...[
                      Text('·', style: TextStyle(color: glass.textMuted)),
                      Text(
                        device.memory.trim(),
                        style: TextStyle(
                          fontSize: 12,
                          color: glass.textSecondary,
                        ),
                      ),
                    ],
                    if (activity.isNotEmpty) ...[
                      Text('·', style: TextStyle(color: glass.textMuted)),
                      Text(
                        activity,
                        style: TextStyle(
                          fontSize: 12,
                          color: glass.textMuted,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              const SizedBox(width: 10),
              if (isOccupied && onDisconnectAll != null) ...[
                VibeGlassCapsule(
                  key: ValueKey('vibe-device-disconnect-all-${device.id}'),
                  label: isDisconnecting
                      ? l10n.deviceDisconnectingLabel
                      : l10n.deviceDisconnectAllButton,
                  padding:
                      const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                  fontSize: 11.5,
                  fontWeight: FontWeight.w600,
                  textColor: glass.coral,
                  backgroundColor: glass.coralSoft,
                  borderColor: glass.coral.withAlpha(85),
                  onPressed: isDisconnecting ? null : onDisconnectAll,
                ),
                const SizedBox(width: 8),
              ],
              VibeGlassCapsule(
                label: l10n.workbenchCopyIdButton,
                icon: Icons.copy_rounded,
                padding:
                    const EdgeInsets.symmetric(horizontal: 11, vertical: 6),
                fontSize: 11.5,
                onPressed: onCopyDeviceId,
              ),
              const SizedBox(width: 8),
              VibeGlassCapsule(
                label: isRefreshing
                    ? l10n.workbenchRefreshingDevices
                    : l10n.workbenchRefreshDevices,
                icon: Icons.refresh_rounded,
                padding:
                    const EdgeInsets.symmetric(horizontal: 11, vertical: 6),
                fontSize: 11.5,
                onPressed: isRefreshing ? null : onRefresh,
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildFloatingCommandDock(
    VibeGlassTheme glass,
    VibeStrings l10n,
    bool online,
  ) {
    final shortcutNum = deviceIndex >= 0 && deviceIndex < 9
        ? '⌘${deviceIndex + 1}'
        : null;

    Widget buildToolButton(String toolId) {
      return switch (toolId) {
        'kvm' => _DockToolChip(
            key: ValueKey('vibe-action-kvm-${device.id}'),
            icon: Icons.devices_rounded,
            label: l10n.workbenchNavKvm,
            enabled: online && onKvmPrimaryAction != null,
            onTap: onKvmPrimaryAction,
          ),
        'file' => _DockToolChip(
            key: ValueKey('vibe-action-file-${device.id}'),
            icon: Icons.folder_outlined,
            label: l10n.workbenchActionFileShort,
            enabled: online,
            onTap: () => onConnect(VibeConnectAction.fileTransfer),
          ),
        'terminal' => _DockToolChip(
            key: ValueKey('vibe-action-terminal-${device.id}'),
            icon: Icons.terminal_rounded,
            label: l10n.workbenchActionTerminalShort,
            enabled: online,
            onTap: () => onConnect(VibeConnectAction.terminal),
          ),
        'port' => _DockToolChip(
            key: ValueKey('vibe-action-port-${device.id}'),
            icon: Icons.swap_horiz_rounded,
            label: l10n.workbenchActionPortShort,
            enabled: online,
            onTap: () => onConnect(VibeConnectAction.portForward),
          ),
        _ => const SizedBox.shrink(),
      };
    }

    return Container(
      key: dockKey,
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 7),
      decoration: BoxDecoration(
        gradient: glass.glassDockGradient,
        borderRadius: BorderRadius.circular(999),
        border: Border.all(
          color: glass.isDark
              ? const Color.fromRGBO(255, 255, 255, 0.16)
              : const Color.fromRGBO(255, 255, 255, 0.80),
          width: 1,
        ),
        boxShadow: [
          BoxShadow(
            color: glass.isDark
                ? const Color.fromRGBO(0, 0, 0, 0.45)
                : const Color.fromRGBO(15, 23, 42, 0.16),
            blurRadius: 24,
            offset: const Offset(0, 8),
          ),
        ],
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          // Primary CTA: Enter Desktop with ⌘N badge
          MouseRegion(
            cursor:
                online ? SystemMouseCursors.click : SystemMouseCursors.basic,
            child: GestureDetector(
              key: ValueKey('vibe-action-desktop-${device.id}'),
              onTap: online
                  ? () => onConnect(VibeConnectAction.desktop)
                  : null,
              child: Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 15, vertical: 9),
                decoration: BoxDecoration(
                  gradient: online ? glass.primaryCtaGradient : null,
                  color: online ? null : glass.surfaceInset,
                  borderRadius: BorderRadius.circular(999),
                  border: Border.all(
                    color: online
                        ? glass.primaryCtaTopHighlight
                        : glass.borderHairline,
                    width: 0.75,
                  ),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      Icons.play_arrow_rounded,
                      size: 16,
                      color: online ? glass.primaryCtaFg : glass.textMuted,
                    ),
                    const SizedBox(width: 5),
                    Text(
                      online
                          ? l10n.workbenchActionDesktop
                          : l10n.workbenchDeviceOfflineButton,
                      style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                        color: online ? glass.primaryCtaFg : glass.textMuted,
                      ),
                    ),
                    if (online && shortcutNum != null) ...[
                      const SizedBox(width: 7),
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 5.5,
                          vertical: 1.5,
                        ),
                        decoration: BoxDecoration(
                          color: glass.isDark
                              ? const Color.fromRGBO(17, 19, 24, 0.12)
                              : const Color.fromRGBO(255, 255, 255, 0.16),
                          borderRadius: BorderRadius.circular(5),
                        ),
                        child: Text(
                          shortcutNum,
                          style: glass.monoStyle(
                            fontSize: 10.5,
                            color: glass.primaryCtaFg,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ),
          ),

          // Divider
          Container(
            width: 1,
            height: 22,
            margin: const EdgeInsets.symmetric(horizontal: 8),
            color: glass.isDark
                ? const Color.fromRGBO(255, 255, 255, 0.14)
                : const Color.fromRGBO(15, 23, 42, 0.10),
          ),

          for (final toolId in quickToolsOrder.where(
            (id) => id != 'kvm' || onKvmPrimaryAction != null,
          )) ...[
            buildToolButton(toolId),
            const SizedBox(width: 2),
          ],

          // More tools sheet button (S03a)
          MouseRegion(
            cursor: SystemMouseCursors.click,
            child: GestureDetector(
              key: moreToolsBtnKey,
              onTap: onOpenQuickTools,
              child: Container(
                width: 32,
                height: 32,
                decoration: BoxDecoration(
                  color: glass.isDark
                      ? const Color.fromRGBO(255, 255, 255, 0.08)
                      : const Color.fromRGBO(15, 23, 42, 0.06),
                  shape: BoxShape.circle,
                ),
                alignment: Alignment.center,
                child: Icon(
                  Icons.more_horiz_rounded,
                  size: 16,
                  color: glass.textPrimary,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _DockToolChip extends StatefulWidget {
  const _DockToolChip({
    super.key,
    required this.icon,
    required this.label,
    required this.enabled,
    this.onTap,
  });

  final IconData icon;
  final String label;
  final bool enabled;
  final VoidCallback? onTap;

  @override
  State<_DockToolChip> createState() => _DockToolChipState();
}

class _DockToolChipState extends State<_DockToolChip> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final glass = VibeGlassTheme.of(context);
    final active = widget.enabled && widget.onTap != null;
    return MouseRegion(
      cursor: active ? SystemMouseCursors.click : SystemMouseCursors.basic,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: active ? widget.onTap : null,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 120),
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
          decoration: BoxDecoration(
            color: active && _hovered
                ? (glass.isDark
                    ? const Color.fromRGBO(255, 255, 255, 0.12)
                    : const Color.fromRGBO(15, 23, 42, 0.06))
                : Colors.transparent,
            borderRadius: BorderRadius.circular(999),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                widget.icon,
                size: 14.5,
                color: active ? glass.textPrimary : glass.textMuted,
              ),
              const SizedBox(width: 5),
              Text(
                widget.label,
                style: TextStyle(
                  fontSize: 12.5,
                  fontWeight: FontWeight.w500,
                  color: active ? glass.textPrimary : glass.textMuted,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// `S02` · Remote Help asymmetric dual-column view:
/// Left: Local identity & fixed password card; Right: 2×2 multi-mode direct
/// connect card; Bottom: Recent direct-connect device capsules.
class VibeRemoteHelpView extends StatefulWidget {
  const VibeRemoteHelpView({
    super.key,
    required this.myId,
    required this.allowIncoming,
    required this.svcStatus,
    required this.hasPermanentPassword,
    required this.recentDevices,
    required this.onCopyMyId,
    required this.onEditPermanentPassword,
    required this.onConnect,
  });

  final String myId;
  final bool allowIncoming;
  final SvcStatus svcStatus;
  final bool hasPermanentPassword;
  final List<VibeDeviceItem> recentDevices;
  final VoidCallback onCopyMyId;
  final VoidCallback? onEditPermanentPassword;
  final void Function(String peerId, VibeConnectAction action) onConnect;

  static const Key viewKey = Key('vibe_s02_remote_help_view');
  static const Key idInputKey = Key('vibe_remote_help_id_input');
  static const Key connectNowButtonKey = Key('vibe_remote_help_connect_now');

  @override
  State<VibeRemoteHelpView> createState() => _VibeRemoteHelpViewState();
}

class _VibeRemoteHelpViewState extends State<VibeRemoteHelpView> {
  final IDTextEditingController _idController = IDTextEditingController();
  VibeConnectAction _selectedAction = VibeConnectAction.desktop;

  @override
  void dispose() {
    _idController.dispose();
    super.dispose();
  }

  void _submit() {
    final target = _idController.id.trim();
    if (target.isEmpty) return;
    widget.onConnect(target, _selectedAction);
  }

  @override
  Widget build(BuildContext context) {
    final glass = VibeGlassTheme.of(context);
    final l10n = context.vibeL10n;
    final formattedMyId =
        widget.myId.trim().isEmpty ? l10n.workbenchIdAssigning : formatID(widget.myId);
    final Color statusBg;
    final Color statusFg;
    final String statusLabel;
    if (!widget.allowIncoming) {
      statusBg = glass.divider;
      statusFg = glass.textMuted;
      statusLabel = l10n.workbenchSvcIncomingOff;
    } else {
      switch (widget.svcStatus) {
        case SvcStatus.ready:
          statusBg = glass.mintSoft;
          statusFg = glass.mint;
          statusLabel = l10n.workbenchRemoteHelpConnectableBadge;
        case SvcStatus.connecting:
          statusBg = glass.amberSoft;
          statusFg = glass.amber;
          statusLabel = l10n.workbenchSvcConnecting;
        case SvcStatus.notReady:
          statusBg = glass.amberSoft;
          statusFg = glass.amber;
          statusLabel = l10n.settingsSvcNotReady;
      }
    }

    return SingleChildScrollView(
      key: VibeRemoteHelpView.viewKey,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              // Left card: Local identity & fixed password
              Expanded(
                flex: 5,
                child: Container(
                  padding: const EdgeInsets.all(20),
                  decoration: BoxDecoration(
                    color: glass.surfaceCard,
                    borderRadius: BorderRadius.circular(18),
                    border: Border.all(color: glass.borderHairline, width: 1),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Row(
                        children: [
                          Expanded(
                            child: Text(
                              l10n.workbenchRemoteHelpMyIdentityTitle,
                              style: TextStyle(
                                fontSize: 15,
                                fontWeight: FontWeight.w700,
                                color: glass.textPrimary,
                              ),
                            ),
                          ),
                          Container(
                            key: const ValueKey('vibe-remote-help-status-badge'),
                            padding: const EdgeInsets.symmetric(
                              horizontal: 9,
                              vertical: 3.5,
                            ),
                            decoration: BoxDecoration(
                              color: statusBg,
                              borderRadius: BorderRadius.circular(999),
                            ),
                            child: Text(
                              statusLabel,
                              style: TextStyle(
                                fontSize: 11,
                                fontWeight: FontWeight.w600,
                                color: statusFg,
                              ),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 16),

                      // Inset Device ID slot
                      Container(
                        padding: const EdgeInsets.all(14),
                        decoration: BoxDecoration(
                          color: glass.surfaceInset,
                          borderRadius: BorderRadius.circular(13),
                          border:
                              Border.all(color: glass.borderHairline, width: 1),
                        ),
                        child: Row(
                          children: [
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    l10n.workbenchRemoteHelpThisDeviceId,
                                    style: TextStyle(
                                      fontSize: 11.5,
                                      color: glass.textMuted,
                                    ),
                                  ),
                                  const SizedBox(height: 6),
                                  Text(
                                    formattedMyId,
                                    style: glass.monoStyle(
                                      fontSize: 22,
                                      color: glass.textPrimary,
                                      fontWeight: FontWeight.w700,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            VibeGlassCapsule(
                              label: '',
                              icon: Icons.copy_rounded,
                              padding: const EdgeInsets.all(8),
                              onPressed: widget.onCopyMyId,
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(height: 12),

                      // Inset Permanent Password slot
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 14,
                          vertical: 12,
                        ),
                        decoration: BoxDecoration(
                          color: glass.surfaceInset,
                          borderRadius: BorderRadius.circular(13),
                          border:
                              Border.all(color: glass.borderHairline, width: 1),
                        ),
                        child: Row(
                          children: [
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    l10n.workbenchRemoteHelpFixedPassword,
                                    style: TextStyle(
                                      fontSize: 11.5,
                                      color: glass.textMuted,
                                    ),
                                  ),
                                  const SizedBox(height: 4),
                                  Text(
                                    widget.hasPermanentPassword
                                        ? '••••••••••'
                                        : l10n.settingsPermanentPasswordUnset,
                                    style: glass.monoStyle(
                                      fontSize: 13.5,
                                      color: glass.textPrimary,
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            if (widget.onEditPermanentPassword != null)
                              VibeGlassCapsule(
                                label: l10n.workbenchRemoteHelpEditShort,
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 11,
                                  vertical: 6,
                                ),
                                fontSize: 11.5,
                                onPressed: widget.onEditPermanentPassword,
                              ),
                          ],
                        ),
                      ),
                      const SizedBox(height: 20),

                      VibeGlassCapsule(
                        label: l10n.workbenchRemoteHelpCopyIdentity,
                        icon: Icons.copy_all_rounded,
                        padding: const EdgeInsets.symmetric(
                          horizontal: 14,
                          vertical: 11,
                        ),
                        fontSize: 12.5,
                        fontWeight: FontWeight.w600,
                        onPressed: widget.onCopyMyId,
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(width: 14),

              // Right card: 2x2 multi-mode direct connect
              Expanded(
                flex: 6,
                child: Container(
                  padding: const EdgeInsets.all(20),
                  decoration: BoxDecoration(
                    color: glass.surfaceCard,
                    borderRadius: BorderRadius.circular(18),
                    border: Border.all(color: glass.borderHairline, width: 1),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Text(
                        l10n.workbenchRemoteHelpConnectCardTitle,
                        style: TextStyle(
                          fontSize: 15,
                          fontWeight: FontWeight.w700,
                          color: glass.textPrimary,
                        ),
                      ),
                      const SizedBox(height: 3),
                      Text(
                        l10n.workbenchRemoteHelpConnectCardSubtitle,
                        style: TextStyle(
                          fontSize: 12,
                          color: glass.textSecondary,
                        ),
                      ),
                      const SizedBox(height: 14),

                      TextField(
                        key: VibeRemoteHelpView.idInputKey,
                        controller: _idController,
                        style: glass.monoStyle(
                          fontSize: 14,
                          color: glass.textPrimary,
                          fontWeight: FontWeight.w600,
                        ),
                        decoration: InputDecoration(
                          hintText: l10n.workbenchRemoteHelpIdPlaceholder,
                          contentPadding: const EdgeInsets.symmetric(
                            horizontal: 14,
                            vertical: 12,
                          ),
                        ),
                        onSubmitted: (_) => _submit(),
                      ),
                      const SizedBox(height: 14),

                      // 2x2 Mode grid
                      Row(
                        children: [
                          Expanded(
                            child: _ModeTile(
                              icon: Icons.desktop_mac_outlined,
                              label: l10n.workbenchActionDesktop,
                              selected:
                                  _selectedAction == VibeConnectAction.desktop,
                              onTap: () => setState(() =>
                                  _selectedAction = VibeConnectAction.desktop),
                            ),
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: _ModeTile(
                              icon: Icons.folder_outlined,
                              label: l10n.workbenchActionFileTransfer,
                              selected: _selectedAction ==
                                  VibeConnectAction.fileTransfer,
                              onTap: () => setState(() => _selectedAction =
                                  VibeConnectAction.fileTransfer),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 10),
                      Row(
                        children: [
                          Expanded(
                            child: _ModeTile(
                              icon: Icons.terminal_rounded,
                              label: l10n.workbenchActionTerminal,
                              selected:
                                  _selectedAction == VibeConnectAction.terminal,
                              onTap: () => setState(() =>
                                  _selectedAction = VibeConnectAction.terminal),
                            ),
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: _ModeTile(
                              icon: Icons.swap_horiz_rounded,
                              label: l10n.workbenchActionPortForward,
                              selected: _selectedAction ==
                                  VibeConnectAction.portForward,
                              onTap: () => setState(() => _selectedAction =
                                  VibeConnectAction.portForward),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 18),

                      VibeOrbitButton(
                        key: VibeRemoteHelpView.connectNowButtonKey,
                        label: l10n.workbenchRemoteHelpConnectNow,
                        icon: Icons.play_arrow_rounded,
                        padding: const EdgeInsets.symmetric(
                          horizontal: 18,
                          vertical: 12,
                        ),
                        borderRadius: 12,
                        onPressed: _submit,
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),

          const SizedBox(height: 14),

          // Bottom recent direct-connect strip
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
            decoration: BoxDecoration(
              color: glass.surfaceCard,
              borderRadius: BorderRadius.circular(14),
              border: Border.all(color: glass.borderHairline, width: 1),
            ),
            child: Row(
              children: [
                Text(
                  l10n.workbenchRemoteHelpRecentTitle,
                  style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w600,
                    color: glass.textSecondary,
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: widget.recentDevices.isEmpty
                      ? Text(
                          l10n.workbenchRemoteHelpNoRecent,
                          style: TextStyle(
                            fontSize: 12,
                            color: glass.textMuted,
                          ),
                        )
                      : Wrap(
                          spacing: 8,
                          runSpacing: 6,
                          alignment: WrapAlignment.end,
                          children: [
                            for (final d in widget.recentDevices.take(4))
                              VibeGlassCapsule(
                                label: '${d.displayTitle} · ${formatID(d.id)}',
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 11,
                                  vertical: 5.5,
                                ),
                                fontSize: 11.5,
                                borderRadius: 999,
                                onPressed: () =>
                                    widget.onConnect(d.id, _selectedAction),
                              ),
                          ],
                        ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _ModeTile extends StatelessWidget {
  const _ModeTile({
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
    final glass = VibeGlassTheme.of(context);
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      child: GestureDetector(
        onTap: onTap,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 130),
          padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 11),
          decoration: BoxDecoration(
            color: selected ? glass.surfaceCard : glass.surfaceInset,
            borderRadius: BorderRadius.circular(11),
            border: Border.all(
              color: selected ? glass.textPrimary : glass.borderHairline,
              width: selected ? 1.4 : 1,
            ),
          ),
          child: Row(
            children: [
              Icon(
                icon,
                size: 16,
                color: selected ? glass.textPrimary : glass.textSecondary,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
                    color: selected ? glass.textPrimary : glass.textSecondary,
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

/// `S02b` · All Devices overview: 2-column real device cover thumbnail grid
/// (offline 45% frosted dim veil, occupied amber badge + coral disconnect bar)
/// + Tailnet LAN discovery footer banner.
class VibeAllDevicesCoverGridView extends StatelessWidget {
  const VibeAllDevicesCoverGridView({
    super.key,
    required this.devices,
    required this.serverTime,
    required this.myId,
    required this.coverStore,
    required this.disconnectingDeviceIds,
    required this.isTailnetTrusted,
    required this.tailscaleDiscoveredPeers,
    required this.isTailscaleScanning,
    required this.onSelectDevice,
    required this.onConnect,
    required this.onKvmPrimaryAction,
    required this.onDisconnectAll,
    required this.onChangeCover,
    required this.onRestoreDefaultCover,
    this.onScanTailnet,
    this.onConnectTailnetDiscovered,
  });

  final List<VibeDeviceItem> devices;
  final int serverTime;
  final String myId;
  final VibeDeviceCoverStore? coverStore;
  final Set<String> disconnectingDeviceIds;
  final bool Function(VibeDeviceItem device) isTailnetTrusted;
  final List<VibeTailscaleDiscoveredPeer> tailscaleDiscoveredPeers;
  final bool isTailscaleScanning;
  final ValueChanged<VibeDeviceItem> onSelectDevice;
  final void Function(VibeDeviceItem device, VibeConnectAction action)
      onConnect;
  final ValueChanged<VibeDeviceItem>? onKvmPrimaryAction;
  final ValueChanged<VibeDeviceItem>? onDisconnectAll;
  final ValueChanged<VibeDeviceItem>? onChangeCover;
  final ValueChanged<VibeDeviceItem>? onRestoreDefaultCover;
  final VoidCallback? onScanTailnet;
  final ValueChanged<VibeTailscaleDiscoveredPeer>? onConnectTailnetDiscovered;

  static const Key gridViewKey = Key('vibe_s02b_all_devices_grid');

  @override
  Widget build(BuildContext context) {
    final glass = VibeGlassTheme.of(context);
    final l10n = context.vibeL10n;
    final boundIds = devices.map((d) => trimID(d.id)).toSet();
    final uniqueDiscovered = tailscaleDiscoveredPeers
        .where((p) => !boundIds.contains(trimID(p.peerId)))
        .toList(growable: false);

    return SingleChildScrollView(
      key: gridViewKey,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (devices.isNotEmpty)
            LayoutBuilder(
              builder: (context, constraints) {
                const spacing = 14.0;
                final cols = constraints.maxWidth >= 560 ? 2 : 1;
                final cardWidth =
                    (constraints.maxWidth - spacing * (cols - 1)) / cols;
                return Wrap(
                  spacing: spacing,
                  runSpacing: spacing,
                  children: [
                    for (final device in devices)
                      SizedBox(
                        width: cardWidth,
                        child: _AllDeviceCoverCard(
                          device: device,
                          serverTime: serverTime,
                          myId: myId,
                          coverStore: coverStore,
                          isDirect: isTailnetTrusted(device),
                          isDisconnecting:
                              disconnectingDeviceIds.contains(trimID(device.id)),
                          onTapCard: () => onSelectDevice(device),
                          onConnect: (action) => onConnect(device, action),
                          onKvm: (onKvmPrimaryAction != null &&
                                  isVibeMacOsKvmEligibleDevice(device))
                              ? () => onKvmPrimaryAction!(device)
                              : null,
                          onDisconnectAll: onDisconnectAll == null
                              ? null
                              : () => onDisconnectAll!(device),
                          onChangeCover: (onChangeCover != null &&
                                  device.vrApiBacked)
                              ? () => onChangeCover!(device)
                              : null,
                          onRestoreDefaultCover:
                              (onRestoreDefaultCover != null &&
                                      device.vrApiBacked)
                                  ? () => onRestoreDefaultCover!(device)
                                  : null,
                        ),
                      ),
                  ],
                );
              },
            ),
          if (uniqueDiscovered.isNotEmpty) ...[
            if (devices.isNotEmpty) const SizedBox(height: 14),
            _buildTailnetDiscoveryStrip(glass, l10n, uniqueDiscovered),
          ],
        ],
      ),
    );
  }

  Widget _buildTailnetDiscoveryStrip(
    VibeGlassTheme glass,
    VibeStrings l10n,
    List<VibeTailscaleDiscoveredPeer> peers,
  ) {
    return Container(
      key: const ValueKey('vibe-tailscale-discovered-section'),
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 13),
      decoration: BoxDecoration(
        color: glass.surfaceCard,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: glass.borderHairline, width: 1),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  l10n.tailscaleDiscoveredSectionTitle,
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    color: glass.textPrimary,
                  ),
                ),
              ),
              if (onScanTailnet != null) ...[
                const SizedBox(width: 10),
                VibeGlassCapsule(
                  key: const ValueKey('vibe-tailscale-scan-button'),
                  label: isTailscaleScanning
                      ? l10n.tailscaleScanningButton
                      : l10n.tailscaleScanButton,
                  padding:
                      const EdgeInsets.symmetric(horizontal: 11, vertical: 6),
                  fontSize: 11.5,
                  onPressed: isTailscaleScanning ? null : onScanTailnet,
                ),
              ],
            ],
          ),
          const SizedBox(height: 10),
          for (var i = 0; i < peers.length; i++) ...[
            if (i > 0) Divider(height: 14, color: glass.borderHairline),
            _buildDiscoveredPeerRow(glass, l10n, peers[i]),
          ],
        ],
      ),
    );
  }

  Widget _buildDiscoveredPeerRow(
    VibeGlassTheme glass,
    VibeStrings l10n,
    VibeTailscaleDiscoveredPeer peer,
  ) {
    final canConnect =
        peer.acceptingIncoming && onConnectTailnetDiscovered != null;
    return Row(
      children: [
        Icon(
          Icons.laptop_mac_rounded,
          size: 15,
          color: peer.acceptingIncoming ? glass.mint : glass.textMuted,
        ),
        const SizedBox(width: 9),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                peer.displayName,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 12.5,
                  fontWeight: FontWeight.w600,
                  color: glass.textPrimary,
                ),
              ),
              const SizedBox(height: 1),
              Text(
                peer.acceptingIncoming
                    ? peer.displayAddress
                    : '${peer.displayAddress} · ${l10n.tailscaleDiscoveredNotAccepting}',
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
        if (onConnectTailnetDiscovered != null) ...[
          const SizedBox(width: 10),
          VibeOrbitButton(
            key: ValueKey('vibe-tailscale-discovered-connect-${peer.peerId}'),
            label: l10n.tailscaleDiscoveredConnectAction,
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6.5),
            borderRadius: 9,
            onPressed:
                canConnect ? () => onConnectTailnetDiscovered!(peer) : null,
          ),
        ],
      ],
    );
  }
}

class _AllDeviceCoverCard extends StatelessWidget {
  const _AllDeviceCoverCard({
    required this.device,
    required this.serverTime,
    required this.myId,
    required this.coverStore,
    required this.isDirect,
    required this.isDisconnecting,
    required this.onTapCard,
    required this.onConnect,
    this.onKvm,
    this.onDisconnectAll,
    this.onChangeCover,
    this.onRestoreDefaultCover,
  });

  final VibeDeviceItem device;
  final int serverTime;
  final String myId;
  final VibeDeviceCoverStore? coverStore;
  final bool isDirect;
  final bool isDisconnecting;
  final VoidCallback onTapCard;
  final ValueChanged<VibeConnectAction> onConnect;
  final VoidCallback? onKvm;
  final VoidCallback? onDisconnectAll;
  final VoidCallback? onChangeCover;
  final VoidCallback? onRestoreDefaultCover;

  void _showCardContextMenu(BuildContext context, Offset globalPos) {
    final l10n = context.vibeL10n;
    final entries = <VibeGlassMenuEntry>[
      if (device.online || isDirect) ...[
        VibeGlassMenuItem(
          label: l10n.workbenchActionDesktop,
          icon: Icons.play_arrow_rounded,
          onTap: () => onConnect(VibeConnectAction.desktop),
        ),
        VibeGlassMenuItem(
          label: l10n.workbenchActionFileTransfer,
          icon: Icons.folder_outlined,
          onTap: () => onConnect(VibeConnectAction.fileTransfer),
        ),
        VibeGlassMenuItem(
          label: l10n.workbenchActionTerminal,
          icon: Icons.terminal_rounded,
          onTap: () => onConnect(VibeConnectAction.terminal),
        ),
        VibeGlassMenuItem(
          label: l10n.workbenchActionPortForward,
          icon: Icons.swap_horiz_rounded,
          onTap: () => onConnect(VibeConnectAction.portForward),
        ),
        const VibeGlassMenuDivider(),
      ],
      if (onChangeCover != null)
        VibeGlassMenuItem(
          label: l10n.deviceCoverChangeAction,
          icon: Icons.image_outlined,
          onTap: onChangeCover,
        ),
      if (device.hasCustomCover && onRestoreDefaultCover != null)
        VibeGlassMenuItem(
          label: l10n.deviceCoverRestoreDefaultAction,
          icon: Icons.restore_rounded,
          onTap: onRestoreDefaultCover,
        ),
      if (device.otherRemoteSessions(myId).isNotEmpty &&
          onDisconnectAll != null) ...[
        const VibeGlassMenuDivider(),
        VibeGlassMenuItem(
          label: l10n.deviceDisconnectAllButton,
          icon: Icons.link_off_rounded,
          danger: true,
          onTap: onDisconnectAll,
        ),
      ],
    ];
    if (entries.isEmpty) return;
    unawaited(
      showVibeGlassContextMenu(
        context: context,
        globalPosition: globalPos,
        entries: entries,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final glass = VibeGlassTheme.of(context);
    final l10n = context.vibeL10n;
    final online = device.online;
    final canConnect = online || isDirect;
    final otherSessions = device.otherRemoteSessions(myId);
    final occupied = otherSessions.isNotEmpty;
    final subtitleParts = <String>[
      if (device.os.trim().isNotEmpty) device.os.trim(),
      if (isDirect)
        l10n.workbenchStatusDirectShort
      else if (device.heartbeatLabel(serverTime, l10n).isNotEmpty)
        device.heartbeatLabel(serverTime, l10n),
    ];

    // Status badge sits on a fixed dark frosted backdrop across Light & Dark themes.
    final Color statusColor = !online
        ? const Color(0xFFD1D5DB)
        : (occupied ? VibeGlassTheme.dark.amber : VibeGlassTheme.dark.mint);
    final String statusLabel = !online
        ? l10n.deviceStatusOffline
        : (occupied ? l10n.deviceInUseBadge : l10n.deviceStatusOnline);

    return GestureDetector(
      onSecondaryTapUp: (details) =>
          _showCardContextMenu(context, details.globalPosition),
      onTap: onTapCard,
      child: Container(
        key: ValueKey('vibe-all-device-card-${device.id}'),
        clipBehavior: Clip.antiAlias,
        decoration: BoxDecoration(
          color: glass.surfaceCard,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: glass.borderHairline, width: 1),
          boxShadow: [
            BoxShadow(
              color: glass.glassShadow,
              blurRadius: 12,
              offset: const Offset(0, 4),
            ),
          ],
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // Top real cover thumbnail (16:9)
            SizedBox(
              height: 118,
              child: Stack(
                fit: StackFit.expand,
                children: [
                  if (coverStore != null)
                    VibeDeviceCoverView(
                      store: coverStore!,
                      deviceId: device.id,
                      coverHash: device.coverHash,
                      isDark: glass.isDark,
                      offline: !online,
                    )
                  else
                    Stack(
                      fit: StackFit.expand,
                      children: [
                        VibeDefaultDeviceCover(isDark: glass.isDark),
                        if (!online)
                          ColoredBox(
                            color: glass.isDark
                                ? const Color.fromRGBO(15, 17, 23, 0.45)
                                : const Color.fromRGBO(246, 247, 251, 0.45),
                          ),
                      ],
                    ),
                  if (device.cpu.trim().isNotEmpty)
                    Positioned(
                      top: 9,
                      left: 10,
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 7,
                          vertical: 2.5,
                        ),
                        decoration: BoxDecoration(
                          color: const Color.fromRGBO(17, 19, 24, 0.62),
                          borderRadius: BorderRadius.circular(6),
                        ),
                        child: Text(
                          device.cpu.trim(),
                          style: const TextStyle(
                            fontSize: 10,
                            fontWeight: FontWeight.w600,
                            color: Colors.white,
                          ),
                        ),
                      ),
                    ),
                  Positioned(
                    top: 9,
                    right: 10,
                    child: Container(
                      key: ValueKey('vibe-all-device-status-${device.id}'),
                      padding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 3,
                      ),
                      decoration: BoxDecoration(
                        color: const Color.fromRGBO(17, 19, 24, 0.66),
                        borderRadius: BorderRadius.circular(999),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Container(
                            width: 5.5,
                            height: 5.5,
                            decoration: BoxDecoration(
                              color: statusColor,
                              shape: BoxShape.circle,
                            ),
                          ),
                          const SizedBox(width: 5),
                          Text(
                            statusLabel,
                            style: TextStyle(
                              fontSize: 10.5,
                              fontWeight: FontWeight.w600,
                              color: statusColor,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            ),

            Padding(
              padding: const EdgeInsets.fromLTRB(13, 11, 13, 12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              device.displayTitle,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 14,
                                fontWeight: FontWeight.w700,
                                color: glass.textPrimary,
                              ),
                            ),
                            const SizedBox(height: 2),
                            Text(
                              subtitleParts.join(' · '),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 11.5,
                                color: glass.textSecondary,
                              ),
                            ),
                          ],
                        ),
                      ),
                      if (occupied && onDisconnectAll != null) ...[
                        const SizedBox(width: 8),
                        VibeGlassCapsule(
                          label: isDisconnecting
                              ? l10n.deviceDisconnectingLabel
                              : l10n.deviceDisconnectAllButton,
                          padding: const EdgeInsets.symmetric(
                            horizontal: 9,
                            vertical: 4.5,
                          ),
                          fontSize: 11,
                          fontWeight: FontWeight.w600,
                          textColor: glass.coral,
                          backgroundColor: glass.coralSoft,
                          borderColor: glass.coral.withAlpha(80),
                          onPressed: isDisconnecting ? null : onDisconnectAll,
                        ),
                      ],
                    ],
                  ),
                  const SizedBox(height: 11),
                  SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    child: Row(
                      children: [
                        VibeOrbitButton(
                          key: ValueKey('vibe-action-desktop-${device.id}'),
                          label: canConnect
                              ? l10n.workbenchActionDesktop
                              : l10n.workbenchDeviceOfflineButton,
                          padding: const EdgeInsets.symmetric(
                            horizontal: 13,
                            vertical: 7,
                          ),
                          borderRadius: 9,
                          onPressed: canConnect
                              ? () => onConnect(VibeConnectAction.desktop)
                              : null,
                        ),
                        const SizedBox(width: 6),
                        if (onKvm != null) ...[
                          VibeGlassCapsule(
                            key: ValueKey('vibe-all-device-kvm-${device.id}'),
                            label: l10n.workbenchNavKvm,
                            padding: const EdgeInsets.symmetric(
                              horizontal: 9,
                              vertical: 6.5,
                            ),
                            fontSize: 11.5,
                            borderRadius: 9,
                            onPressed: canConnect ? onKvm : null,
                          ),
                          const SizedBox(width: 6),
                        ],
                        VibeGlassCapsule(
                          label: l10n.workbenchActionFileShort,
                          padding: const EdgeInsets.symmetric(
                            horizontal: 9,
                            vertical: 6.5,
                          ),
                          fontSize: 11.5,
                          borderRadius: 9,
                          onPressed: canConnect
                              ? () => onConnect(VibeConnectAction.fileTransfer)
                              : null,
                        ),
                        const SizedBox(width: 6),
                        VibeGlassCapsule(
                          label: l10n.workbenchActionTerminalShort,
                          padding: const EdgeInsets.symmetric(
                            horizontal: 9,
                            vertical: 6.5,
                          ),
                          fontSize: 11.5,
                          borderRadius: 9,
                          onPressed: canConnect
                              ? () => onConnect(VibeConnectAction.terminal)
                              : null,
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// `S03a` · Quick Tools Frosted Glass Sheet.
///
/// Strictly removes any redundant "Customize Order" button — the 4 common tools
/// support direct long-press drag-to-reorder via `≡` drag handles.
Future<void> showVibeQuickToolsSheet({
  required BuildContext context,
  required VibeDeviceItem device,
  bool? canConnect,
  required List<String> quickToolsOrder,
  required ValueChanged<List<String>> onReorderTools,
  required ValueChanged<VibeConnectAction> onConnect,
  required VoidCallback? onKvmPrimaryAction,
  required VoidCallback? onKvmConfigure,
  required VoidCallback onOpenDeskSync,
  required VoidCallback? onChangeCover,
  required VoidCallback? onRestoreDefaultCover,
  required VoidCallback? onDisconnectAll,
  required bool isOccupied,
}) async {
  await showDialog<void>(
    context: context,
    barrierDismissible: true,
    barrierColor: const Color.fromRGBO(10, 12, 18, 0.30),
    builder: (ctx) => _VibeQuickToolsSheetDialog(
      device: device,
      canConnect: canConnect ?? device.online,
      initialOrder: quickToolsOrder,
      onReorderTools: onReorderTools,
      onConnect: onConnect,
      onKvmPrimaryAction: onKvmPrimaryAction,
      onKvmConfigure: onKvmConfigure,
      onOpenDeskSync: onOpenDeskSync,
      onChangeCover: onChangeCover,
      onRestoreDefaultCover: onRestoreDefaultCover,
      onDisconnectAll: onDisconnectAll,
      isOccupied: isOccupied,
    ),
  );
}

class _VibeQuickToolsSheetDialog extends StatefulWidget {
  const _VibeQuickToolsSheetDialog({
    required this.device,
    required this.canConnect,
    required this.initialOrder,
    required this.onReorderTools,
    required this.onConnect,
    required this.onKvmPrimaryAction,
    required this.onKvmConfigure,
    required this.onOpenDeskSync,
    required this.onChangeCover,
    required this.onRestoreDefaultCover,
    required this.onDisconnectAll,
    required this.isOccupied,
  });

  final VibeDeviceItem device;
  final bool canConnect;
  final List<String> initialOrder;
  final ValueChanged<List<String>> onReorderTools;
  final ValueChanged<VibeConnectAction> onConnect;
  final VoidCallback? onKvmPrimaryAction;
  final VoidCallback? onKvmConfigure;
  final VoidCallback onOpenDeskSync;
  final VoidCallback? onChangeCover;
  final VoidCallback? onRestoreDefaultCover;
  final VoidCallback? onDisconnectAll;
  final bool isOccupied;

  @override
  State<_VibeQuickToolsSheetDialog> createState() =>
      _VibeQuickToolsSheetDialogState();
}

class _VibeQuickToolsSheetDialogState extends State<_VibeQuickToolsSheetDialog> {
  late List<String> _order;

  List<String> get _visibleOrder => widget.onKvmPrimaryAction != null
      ? _order
      : _order.where((id) => id != 'kvm').toList(growable: false);

  @override
  void initState() {
    super.initState();
    _order = List<String>.from(normalizeVibeQuickToolsOrder(widget.initialOrder));
  }

  void _handleReorderItem(int oldIndex, int newIndex) {
    setState(() {
      final visible = List<String>.from(_visibleOrder);
      final moved = visible.removeAt(oldIndex);
      visible.insert(newIndex, moved);
      if (widget.onKvmPrimaryAction != null) {
        _order = visible;
      } else {
        final kvmIndex = _order.indexOf('kvm');
        final merged = List<String>.from(visible);
        if (kvmIndex >= 0 && kvmIndex <= merged.length) {
          merged.insert(kvmIndex, 'kvm');
        } else {
          merged.add('kvm');
        }
        _order = merged;
      }
    });
    widget.onReorderTools(List<String>.unmodifiable(_order));
  }

  (IconData, String, String, VoidCallback?) _toolMeta(
    String id,
    VibeStrings l10n,
  ) {
    final canConnect = widget.canConnect;
    return switch (id) {
      'kvm' => (
          Icons.devices_rounded,
          l10n.workbenchNavKvm,
          l10n.workbenchQuickToolsKvmSub,
          canConnect && widget.onKvmPrimaryAction != null
              ? () {
                  Navigator.of(context).pop();
                  widget.onKvmPrimaryAction!();
                }
              : null,
        ),
      'file' => (
          Icons.folder_outlined,
          l10n.workbenchActionFileTransfer,
          l10n.workbenchQuickToolsFileSub,
          canConnect
              ? () {
                  Navigator.of(context).pop();
                  widget.onConnect(VibeConnectAction.fileTransfer);
                }
              : null,
        ),
      'terminal' => (
          Icons.terminal_rounded,
          l10n.workbenchActionTerminal,
          l10n.workbenchQuickToolsTerminalSub,
          canConnect
              ? () {
                  Navigator.of(context).pop();
                  widget.onConnect(VibeConnectAction.terminal);
                }
              : null,
        ),
      _ => (
          Icons.swap_horiz_rounded,
          l10n.workbenchActionPortForward,
          l10n.workbenchQuickToolsPortSub,
          canConnect
              ? () {
                  Navigator.of(context).pop();
                  widget.onConnect(VibeConnectAction.portForward);
                }
              : null,
        ),
    };
  }

  @override
  Widget build(BuildContext context) {
    final glass = VibeGlassTheme.of(context);
    final l10n = context.vibeL10n;

    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.escape): () =>
            Navigator.of(context).pop(),
      },
      child: Focus(
        autofocus: true,
        child: Dialog(
          backgroundColor: Colors.transparent,
          elevation: 0,
          child: Container(
            key: const Key('vibe_s03a_quick_tools_sheet'),
            width: 440,
            constraints: const BoxConstraints(maxHeight: 580),
            padding: const EdgeInsets.all(20),
            decoration: BoxDecoration(
              color: glass.surfaceCard,
              borderRadius: BorderRadius.circular(20),
              border: Border.all(
                color: glass.isDark
                    ? glass.glassBorderInner
                    : glass.glassBorderOuter,
                width: 1,
              ),
              boxShadow: [
                BoxShadow(
                  color: glass.isDark
                      ? const Color.fromRGBO(0, 0, 0, 0.56)
                      : const Color.fromRGBO(15, 23, 42, 0.16),
                  blurRadius: 32,
                  offset: const Offset(0, 14),
                ),
              ],
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        '${widget.device.displayTitle} · ${l10n.workbenchQuickToolsTitle}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 15,
                          fontWeight: FontWeight.w700,
                          color: glass.textPrimary,
                        ),
                      ),
                    ),
                    Text(
                      l10n.workbenchQuickToolsEscClose,
                      style: TextStyle(
                        fontSize: 11.5,
                        color: glass.textMuted,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 4),
                Text(
                  l10n.toolsDragToReorderHint,
                  style: TextStyle(
                    fontSize: 11.5,
                    color: glass.textSecondary,
                  ),
                ),
                const SizedBox(height: 12),

                // Reorderable 4 primary tools (long-press / ≡ handle drag, zero extra button)
                Flexible(
                  child: SingleChildScrollView(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        ReorderableListView.builder(
                          shrinkWrap: true,
                          physics: const NeverScrollableScrollPhysics(),
                          buildDefaultDragHandles: false,
                          onReorderItem: _handleReorderItem,
                          itemCount: _visibleOrder.length,
                          itemBuilder: (ctx, index) {
                            final id = _visibleOrder[index];
                            final (icon, title, subtitle, onTap) =
                                _toolMeta(id, l10n);
                            return Container(
                              key: ValueKey('vibe-quick-tool-row-$id'),
                              margin: const EdgeInsets.only(bottom: 7),
                              child: _QuickToolRow(
                                icon: icon,
                                title: title,
                                subtitle: subtitle,
                                insetStyle: true,
                                onTap: onTap,
                                dragHandle: ReorderableDelayedDragStartListener(
                                  index: index,
                                  child: Padding(
                                    padding: const EdgeInsets.only(right: 6),
                                    child: Icon(
                                      Icons.drag_handle_rounded,
                                      size: 16,
                                      color: glass.textMuted,
                                    ),
                                  ),
                                ),
                              ),
                            );
                          },
                        ),
                        const SizedBox(height: 4),
                        if (widget.onKvmConfigure != null) ...[
                          _QuickToolRow(
                            icon: Icons.view_quilt_outlined,
                            title: l10n.workbenchQuickToolsKvmLayoutTitle,
                            subtitle: l10n.workbenchQuickToolsKvmLayoutSub,
                            onTap: () {
                              Navigator.of(context).pop();
                              widget.onKvmConfigure!();
                            },
                          ),
                          const SizedBox(height: 7),
                        ],
                        _QuickToolRow(
                          icon: Icons.bedtime_outlined,
                          title: l10n.workbenchQuickToolsDeskSyncTitle,
                          subtitle: l10n.workbenchQuickToolsDeskSyncSub,
                          onTap: () {
                            Navigator.of(context).pop();
                            widget.onOpenDeskSync();
                          },
                        ),
                        if (widget.device.vrApiBacked &&
                            widget.onChangeCover != null) ...[
                          const SizedBox(height: 7),
                          _QuickToolRow(
                            icon: Icons.image_outlined,
                            title: l10n.deviceCoverChangeAction,
                            subtitle: l10n.deviceCoverPickDialogTitle,
                            onTap: () {
                              Navigator.of(context).pop();
                              widget.onChangeCover!();
                            },
                          ),
                        ],
                        if (widget.device.vrApiBacked &&
                            widget.device.hasCustomCover &&
                            widget.onRestoreDefaultCover != null) ...[
                          const SizedBox(height: 7),
                          _QuickToolRow(
                            icon: Icons.restore_rounded,
                            title: l10n.deviceCoverRestoreDefaultAction,
                            subtitle: widget.device.displayTitle,
                            onTap: () {
                              Navigator.of(context).pop();
                              widget.onRestoreDefaultCover!();
                            },
                          ),
                        ],
                        if (widget.isOccupied &&
                            widget.onDisconnectAll != null) ...[
                          const SizedBox(height: 7),
                          _QuickToolRow(
                            icon: Icons.power_settings_new_rounded,
                            title: l10n.workbenchQuickToolsRestartTitle,
                            subtitle: l10n.workbenchQuickToolsRestartSub,
                            danger: true,
                            onTap: () {
                              Navigator.of(context).pop();
                              widget.onDisconnectAll!();
                            },
                          ),
                        ],
                      ],
                    ),
                  ),
                ),

                const SizedBox(height: 14),
                Align(
                  alignment: Alignment.centerRight,
                  child: VibeOrbitButton(
                    label: l10n.commonDone,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 20,
                      vertical: 8,
                    ),
                    borderRadius: 10,
                    onPressed: () => Navigator.of(context).pop(),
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

class _QuickToolRow extends StatelessWidget {
  const _QuickToolRow({
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.onTap,
    this.insetStyle = false,
    this.danger = false,
    this.dragHandle,
  });

  final IconData icon;
  final String title;
  final String subtitle;
  final VoidCallback? onTap;
  final bool insetStyle;
  final bool danger;
  final Widget? dragHandle;

  @override
  Widget build(BuildContext context) {
    final glass = VibeGlassTheme.of(context);
    final enabled = onTap != null;
    final fg = !enabled
        ? glass.textMuted
        : (danger ? glass.coral : glass.textPrimary);

    return MouseRegion(
      cursor: enabled ? SystemMouseCursors.click : SystemMouseCursors.basic,
      child: GestureDetector(
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
          decoration: BoxDecoration(
            color: insetStyle ? glass.surfaceInset : glass.surfaceCard,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: glass.borderHairline, width: 1),
          ),
          child: Row(
            children: [
              Icon(icon, size: 17, color: fg),
              const SizedBox(width: 11),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                        color: fg,
                      ),
                    ),
                    const SizedBox(height: 1),
                    Text(
                      subtitle,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 11,
                        color: glass.textSecondary,
                      ),
                    ),
                  ],
                ),
              ),
              if (dragHandle != null) dragHandle!,
              Icon(
                Icons.chevron_right_rounded,
                size: 16,
                color: glass.textMuted,
              ),
            ],
          ),
        ),
      ),
    );
  }
}
