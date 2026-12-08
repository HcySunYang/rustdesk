import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_hbb/common.dart';
import 'package:flutter_hbb/common/formatter/id_formatter.dart';
import 'package:flutter_hbb/common/vibe_glass/vibe_glass_theme.dart';
import 'package:flutter_hbb/common/vibe_glass/vibe_glass_widgets.dart';
import 'package:flutter_hbb/common/vibe_l10n/vibe_l10n.dart';
import 'package:flutter_hbb/consts.dart';
import 'package:flutter_hbb/desktop/pages/server_page.dart';
import 'package:flutter_hbb/models/platform_model.dart';
import 'package:flutter_hbb/models/server_model.dart';
import 'package:get/get.dart';
import 'package:provider/provider.dart';
import 'package:window_manager/window_manager.dart';

/// VibeGlass macOS incoming connection manager (`--cm`) body.
///
/// Replaces the legacy RustDesk gradient card, voice-call controls, chat
/// sidebar, and Windows elevation chrome with a focused Apple-native incoming
/// session status and permission panel.
class VibeCmWindowBody extends StatefulWidget {
  const VibeCmWindowBody({
    super.key,
    required this.onCloseWindow,
    required this.panelBlock,
  });

  final Future<bool> Function() onCloseWindow;
  final RxBool panelBlock;

  @override
  State<VibeCmWindowBody> createState() => _VibeCmWindowBodyState();
}

class _VibeCmWindowBodyState extends State<VibeCmWindowBody> {
  Timer? _durationTimer;
  final Map<int, int> _elapsedSecondsByClient = <int, int>{};

  @override
  void initState() {
    super.initState();
    _durationTimer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (!mounted) return;
      final clients = gFFI.serverModel.clients;
      var changed = false;
      final activeIds = <int>{};
      for (final c in clients) {
        activeIds.add(c.id);
        if (c.authorized && !c.disconnected) {
          _elapsedSecondsByClient[c.id] =
              (_elapsedSecondsByClient[c.id] ?? 0) + 1;
          changed = true;
        }
      }
      _elapsedSecondsByClient.removeWhere((k, _) => !activeIds.contains(k));
      if (changed) {
        setState(() {});
      }
    });
  }

  @override
  void dispose() {
    _durationTimer?.cancel();
    super.dispose();
  }

  String _sessionKindLabel(Client client, VibeStrings l10n) {
    if (client.portForward.isNotEmpty) {
      return l10n.cmKindPortForwardDetail(client.portForward);
    }
    return switch (client.type_()) {
      ClientType.file => l10n.cmKindFile,
      ClientType.terminal => l10n.cmKindTerminal,
      ClientType.portForward => l10n.cmKindPortForward,
      ClientType.camera => l10n.cmKindCamera,
      ClientType.remote => l10n.cmKindRemote,
    };
  }

  Future<void> _handleCloseClient(Client client) async {
    await bind.cmRemoveDisconnectedConnection(connId: client.id);
    if (await bind.cmGetClientsLength() == 0) {
      windowManager.close();
    }
  }

  @override
  Widget build(BuildContext context) {
    final serverModel = Provider.of<ServerModel>(context);
    final glass = VibeGlassTheme.of(context);

    void onPointerActivity(PointerEvent _) {
      if (serverModel.cmHiddenTimer != null) {
        serverModel.cmHiddenTimer!.cancel();
        serverModel.cmHiddenTimer = null;
      }
    }

    final clients = serverModel.clients;
    final canModifyPermission =
        bind.mainGetBuildinOption(key: kOptionEnablePermChangeInAcceptWindow) !=
            'N';
    final privacySupported = bind.mainSupportedPrivacyModeImpls() != '[]';

    Widget content = Obx(() {
      final tabState = serverModel.tabController.state.value;
      final selectedIndex = clients.isEmpty
          ? -1
          : tabState.selected.clamp(0, clients.length - 1);
      final activeClient = selectedIndex >= 0 ? clients[selectedIndex] : null;
      return VibeAuroraBackdrop(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _buildTitleBar(context, glass, clients, selectedIndex, serverModel),
            Expanded(
              child: activeClient == null
                  ? _buildWaitingState(glass)
                  : _buildActiveClientPanel(
                      context,
                      glass,
                      serverModel,
                      activeClient,
                      canModifyPermission: canModifyPermission,
                      privacySupported: privacySupported,
                    ),
            ),
          ],
        ),
      );
    });

    if (!allowRemoteCMModification()) {
      content = buildRemoteBlock(
        child: ExcludeFocus(excluding: true, child: content),
        block: widget.panelBlock,
        mask: false,
      );
    }

    return Listener(
      onPointerDown: onPointerActivity,
      onPointerMove: onPointerActivity,
      child: content,
    );
  }

  Widget _buildTitleBar(
    BuildContext context,
    VibeGlassTheme glass,
    List<Client> clients,
    int selectedIndex,
    ServerModel serverModel,
  ) {
    return Container(
      height: 40,
      padding: const EdgeInsets.only(left: 78, right: 8),
      decoration: BoxDecoration(
        color: glass.isDark
            ? const Color.fromRGBO(22, 31, 51, 0.82)
            : const Color.fromRGBO(255, 255, 255, 0.78),
        border: Border(bottom: BorderSide(color: glass.divider, width: 1)),
      ),
      child: Row(
        children: [
          const VibeBotBadge(size: 20),
          const SizedBox(width: 7),
          if (clients.length <= 1) ...[
            Text(
              'VibeRemote',
              style: TextStyle(
                fontSize: 12.5,
                fontWeight: FontWeight.w700,
                color: glass.textPrimary,
              ),
            ),
            Expanded(
              child: GestureDetector(
                behavior: HitTestBehavior.translucent,
                onPanStart: (_) => windowManager.startDragging(),
                child: const SizedBox.expand(),
              ),
            ),
          ] else ...[
            Expanded(
              child: GestureDetector(
                behavior: HitTestBehavior.translucent,
                onPanStart: (_) => windowManager.startDragging(),
                child: SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: Row(
                    children: [
                      for (var i = 0; i < clients.length; i++) ...[
                        _CmTabPill(
                          label: clients[i].name.isNotEmpty
                              ? clients[i].name
                              : clients[i].peerId,
                          selected: i == selectedIndex,
                          onTap: () => serverModel.tabController.jumpTo(i),
                        ),
                        const SizedBox(width: 5),
                      ],
                    ],
                  ),
                ),
              ),
            ),
          ],
          Tooltip(
            message: context.vibeL10n.remoteClose,
            child: InkWell(
              borderRadius: BorderRadius.circular(8),
              onTap: () => widget.onCloseWindow(),
              child: Padding(
                padding: const EdgeInsets.all(5),
                child: Icon(
                  Icons.close_rounded,
                  size: 16,
                  color: glass.textSecondary,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildWaitingState(VibeGlassTheme glass) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const VibeBotBadge(size: 36),
            const SizedBox(height: 10),
            Text(
              context.vibeL10n.cmWaiting,
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w600,
                color: glass.textSecondary,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildActiveClientPanel(
    BuildContext context,
    VibeGlassTheme glass,
    ServerModel serverModel,
    Client client, {
    required bool canModifyPermission,
    required bool privacySupported,
  }) {
    final l10n = context.vibeL10n;
    final elapsed = _elapsedSecondsByClient[client.id] ?? 0;
    final showPermissions = !client.disconnected &&
        client.type_() == ClientType.remote;
    final formattedId = formatID(client.peerId);
    final statusColor = client.disconnected
        ? glass.textMuted
        : client.authorized
            ? glass.mint
            : glass.amber;
    final statusLabel = client.disconnected
        ? l10n.cmStatusDisconnected
        : client.authorized
            ? l10n.cmStatusConnected(
                formatDurationToTime(Duration(seconds: elapsed)),
              )
            : l10n.cmStatusRequesting;

    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 10, 12, 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // Peer summary glass card
          Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: glass.glassElevated,
              borderRadius: BorderRadius.circular(14),
              border: Border.all(color: glass.glassBorderOuter, width: 1),
            ),
            child: Row(
              children: [
                Container(
                  width: 44,
                  height: 44,
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment.topLeft,
                      end: Alignment.bottomRight,
                      colors: [glass.brandOrbitStart, glass.brandOrbitEnd],
                    ),
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Text(
                    client.name.isNotEmpty
                        ? client.name.characters.first.toUpperCase()
                        : 'V',
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 20,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        client.name.isNotEmpty ? client.name : formattedId,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 14.5,
                          fontWeight: FontWeight.w700,
                          color: glass.textPrimary,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        '$formattedId · ${_sessionKindLabel(client, l10n)}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: glass.monoStyle(
                          fontSize: 11,
                          color: glass.textMuted,
                        ),
                      ),
                      const SizedBox(height: 5),
                      Row(
                        children: [
                          Container(
                            width: 7,
                            height: 7,
                            decoration: BoxDecoration(
                              color: statusColor,
                              shape: BoxShape.circle,
                            ),
                          ),
                          const SizedBox(width: 6),
                          Flexible(
                            child: Text(
                              statusLabel,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 11.5,
                                fontWeight: FontWeight.w600,
                                color: statusColor,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 10),
          if (showPermissions) ...[
            Expanded(
              child: Container(
                padding: const EdgeInsets.fromLTRB(10, 8, 10, 8),
                decoration: BoxDecoration(
                  color: glass.glassSurface,
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(color: glass.glassBorderOuter, width: 1),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      l10n.cmPermissionsTitle,
                      style: TextStyle(
                        fontSize: 11.5,
                        fontWeight: FontWeight.w700,
                        color: glass.textSecondary,
                      ),
                    ),
                    const SizedBox(height: 8),
                    Expanded(
                      child: SingleChildScrollView(
                        child: Wrap(
                          spacing: 7,
                          runSpacing: 7,
                          children: [
                            _CmPermChip(
                              icon: Icons.keyboard_rounded,
                              label: l10n.cmPermInput,
                              enabled: client.keyboard,
                              canModify: canModifyPermission,
                              onToggle: (v) {
                                checkClickTime(client.id, () {
                                  bind.cmSwitchPermission(
                                      connId: client.id,
                                      name: 'keyboard',
                                      enabled: v);
                                  setState(() => client.keyboard = v);
                                });
                              },
                            ),
                            _CmPermChip(
                              icon: Icons.content_paste_rounded,
                              label: l10n.cmPermClipboard,
                              enabled: client.clipboard,
                              canModify: canModifyPermission,
                              onToggle: (v) {
                                checkClickTime(client.id, () {
                                  bind.cmSwitchPermission(
                                      connId: client.id,
                                      name: 'clipboard',
                                      enabled: v);
                                  setState(() => client.clipboard = v);
                                });
                              },
                            ),
                            _CmPermChip(
                              icon: Icons.volume_up_rounded,
                              label: l10n.cmPermAudio,
                              enabled: client.audio,
                              canModify: canModifyPermission,
                              onToggle: (v) {
                                checkClickTime(client.id, () {
                                  bind.cmSwitchPermission(
                                      connId: client.id,
                                      name: 'audio',
                                      enabled: v);
                                  setState(() => client.audio = v);
                                });
                              },
                            ),
                            _CmPermChip(
                              icon: Icons.folder_copy_rounded,
                              label: l10n.cmPermFiles,
                              enabled: client.file,
                              canModify: canModifyPermission,
                              onToggle: (v) {
                                checkClickTime(client.id, () {
                                  bind.cmSwitchPermission(
                                      connId: client.id,
                                      name: 'file',
                                      enabled: v);
                                  setState(() => client.file = v);
                                });
                              },
                            ),
                            if (privacySupported)
                              _CmPermChip(
                                icon: Icons.visibility_off_rounded,
                                label: l10n.cmPermPrivacy,
                                enabled: client.privacyMode,
                                canModify: canModifyPermission,
                                onToggle: (v) {
                                  checkClickTime(client.id, () {
                                    bind.cmSwitchPermission(
                                        connId: client.id,
                                        name: 'privacy_mode',
                                        enabled: v);
                                    setState(() => client.privacyMode = v);
                                  });
                                },
                              ),
                          ],
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 10),
          ] else
            const Spacer(),
          _buildActionBar(context, glass, serverModel, client),
        ],
      ),
    );
  }

  Widget _buildActionBar(
    BuildContext context,
    VibeGlassTheme glass,
    ServerModel serverModel,
    Client client,
  ) {
    final l10n = context.vibeL10n;
    if (client.authorized) {
      if (client.disconnected) {
        return VibeOrbitButton(
          label: l10n.cmCloseWindow,
          icon: Icons.close_rounded,
          onPressed: () => checkClickTime(
            client.id,
            () => _handleCloseClient(client),
          ),
        );
      }
      return SizedBox(
        height: 36,
        child: Material(
          color: glass.coralSoft,
          borderRadius: BorderRadius.circular(11),
          child: InkWell(
            borderRadius: BorderRadius.circular(11),
            onTap: () => checkClickTime(
              client.id,
              () => bind.cmCloseConnection(connId: client.id),
            ),
            child: Container(
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(11),
                border: Border.all(
                  color: glass.coral.withAlpha(110),
                  width: 1,
                ),
              ),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Icon(Icons.link_off_rounded, size: 15, color: glass.coral),
                  const SizedBox(width: 6),
                  Flexible(
                    child: Text(
                      l10n.cmDisconnect,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w700,
                        color: glass.coral,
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

    final showAccept = serverModel.approveMode != 'password';
    return Row(
      children: [
        if (showAccept) ...[
          Expanded(
            child: VibeOrbitButton(
              label: l10n.cmAccept,
              icon: Icons.check_rounded,
              onPressed: () => checkClickTime(client.id, () {
                serverModel.sendLoginResponse(client, true);
              }),
            ),
          ),
          const SizedBox(width: 8),
        ],
        Expanded(
          child: VibeGlassCapsule(
            label: l10n.cmDecline,
            icon: Icons.close_rounded,
            onPressed: () => checkClickTime(
              client.id,
              () => bind.cmCloseConnection(connId: client.id),
            ),
          ),
        ),
      ],
    );
  }
}

class _CmTabPill extends StatelessWidget {
  const _CmTabPill({
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final glass = VibeGlassTheme.of(context);
    return InkWell(
      borderRadius: BorderRadius.circular(999),
      onTap: onTap,
      child: Container(
        constraints: const BoxConstraints(maxWidth: 110),
        padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
        decoration: BoxDecoration(
          color: selected ? glass.brandSoft : glass.glassSurface,
          borderRadius: BorderRadius.circular(999),
          border: Border.all(
            color: selected
                ? glass.brandOrbitStart.withAlpha(140)
                : glass.glassBorderOuter,
            width: 1,
          ),
        ),
        child: Text(
          label,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            fontSize: 11.5,
            fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
            color: selected ? glass.brandOrbitStart : glass.textSecondary,
          ),
        ),
      ),
    );
  }
}

class _CmPermChip extends StatelessWidget {
  const _CmPermChip({
    required this.icon,
    required this.label,
    required this.enabled,
    required this.canModify,
    required this.onToggle,
  });

  final IconData icon;
  final String label;
  final bool enabled;
  final bool canModify;
  final ValueChanged<bool> onToggle;

  @override
  Widget build(BuildContext context) {
    final glass = VibeGlassTheme.of(context);
    final activeColor = glass.brandOrbitStart;
    return InkWell(
      borderRadius: BorderRadius.circular(10),
      onTap: canModify ? () => onToggle(!enabled) : null,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        decoration: BoxDecoration(
          color: enabled ? glass.brandSoft : glass.glassElevated,
          borderRadius: BorderRadius.circular(10),
          border: Border.all(
            color: enabled
                ? activeColor.withAlpha(130)
                : glass.glassBorderOuter,
            width: 1,
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              icon,
              size: 14,
              color: enabled ? activeColor : glass.textMuted,
            ),
            const SizedBox(width: 5),
            Text(
              label,
              style: TextStyle(
                fontSize: 11.5,
                fontWeight: enabled ? FontWeight.w600 : FontWeight.w500,
                color: enabled ? glass.textPrimary : glass.textMuted,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
