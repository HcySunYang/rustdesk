import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_hbb/common.dart';
import 'package:flutter_hbb/common/formatter/id_formatter.dart';
import 'package:flutter_hbb/common/vibe_device_cover_store.dart';
import 'package:flutter_hbb/common/vibe_devices_controller.dart';
import 'package:flutter_hbb/common/vibe_glass/vibe_glass_dialogs.dart';
import 'package:flutter_hbb/common/vibe_glass/vibe_glass_theme.dart';
import 'package:flutter_hbb/common/vibe_glass/vibe_glass_widgets.dart';
import 'package:flutter_hbb/common/vibe_glass/vibe_takeover_dialogs.dart';
import 'package:flutter_hbb/common/vibe_l10n/vibe_l10n.dart';
import 'package:flutter_hbb/mobile/pages/vibe_ios_home_page.dart'
    show VibeIosConnectAction;
import 'package:image_picker/image_picker.dart';

/// Persistence key for iOS device detail quick-tools ordering (`I03`).
const String kVibeIosQuickToolsOrderKey = 'vibe-ios-quick-tools-order';

/// Canonical tool IDs available in the iOS device detail Bento grid &
/// reorderable More Tools sheet (`I02` / `I03`).
const List<String> kVibeIosDefaultQuickToolsOrder = <String>[
  'file',
  'terminal',
  'port',
  'copy_id',
];

/// Normalizes persisted tool ordering so missing entries are appended and
/// unknown or duplicate entries are stripped cleanly.
List<String> normalizeVibeIosQuickToolsOrder(Iterable<String> raw) {
  final valid = kVibeIosDefaultQuickToolsOrder.toSet();
  final seen = <String>{};
  final result = <String>[];
  for (final item in raw) {
    final trimmed = item.trim();
    if (valid.contains(trimmed) && seen.add(trimmed)) {
      result.add(trimmed);
    }
  }
  for (final fallback in kVibeIosDefaultQuickToolsOrder) {
    if (seen.add(fallback)) {
      result.add(fallback);
    }
  }
  return result;
}

typedef VibeIosPickCoverBytesCallback = Future<Uint8List?> Function();

/// Full-bleed immersive iOS / iPadOS Device Detail page (`I02` / `I02-Dark`).
///
/// - Extends the device's real cover artwork behind the status bar & Dynamic
///   Island with floating circular frosted back (`<`) and overflow (`⋮`)
///   buttons (`>= 44×44pt` touch targets, zero per-frame `BackdropFilter`).
/// - Transitions into a lifted Pure Liquid Glass card featuring a full-width
///   Smoked Obsidian / Frosted Crystal primary "Enter Remote Desktop" CTA and
///   a `2×2` Bento quick-tools grid synchronized with [VibeIosMoreToolsSheet].
class VibeIosDeviceDetailPage extends StatefulWidget {
  const VibeIosDeviceDetailPage({
    super.key,
    required this.device,
    required this.devicesController,
    required this.coverStore,
    required this.localDeviceId,
    required this.quickToolsOrder,
    required this.onQuickToolsOrderChanged,
    required this.onConnectAction,
    required this.onDisconnectAll,
    this.onPickCoverBytes,
    this.onNotice,
  });

  final VibeDeviceItem device;
  final VibeDevicesController devicesController;
  final VibeDeviceCoverStore coverStore;
  final String localDeviceId;
  final List<String> quickToolsOrder;
  final ValueChanged<List<String>> onQuickToolsOrderChanged;
  final Future<void> Function(VibeDeviceItem device, VibeIosConnectAction action)
      onConnectAction;
  final Future<void> Function(VibeDeviceItem device) onDisconnectAll;
  final VibeIosPickCoverBytesCallback? onPickCoverBytes;
  final void Function(String message, {VibeToastTone tone})? onNotice;

  static const Key pageKey = Key('vibe-ios-device-detail-page');
  static const Key backButtonKey = Key('vibe-ios-detail-back-btn');
  static const Key moreMenuButtonKey = Key('vibe-ios-detail-more-btn');
  static const Key enterDesktopButtonKey = Key('vibe-ios-detail-desktop-btn');
  static const Key bentoGridKey = Key('vibe-ios-detail-bento-grid');
  static const Key moreToolsTileKey = Key('vibe-ios-detail-tool-more');

  static Key toolTileKey(String toolId) => Key('vibe-ios-detail-tool-$toolId');

  @override
  State<VibeIosDeviceDetailPage> createState() =>
      _VibeIosDeviceDetailPageState();
}

class _VibeIosDeviceDetailPageState extends State<VibeIosDeviceDetailPage> {
  late List<String> _toolsOrder;
  bool _coverBusy = false;

  @override
  void initState() {
    super.initState();
    _toolsOrder = normalizeVibeIosQuickToolsOrder(widget.quickToolsOrder);
  }

  @override
  void didUpdateWidget(covariant VibeIosDeviceDetailPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.quickToolsOrder != widget.quickToolsOrder) {
      _toolsOrder = normalizeVibeIosQuickToolsOrder(widget.quickToolsOrder);
    }
  }

  VibeDeviceItem get _liveDevice {
    final targetId = trimID(widget.device.id);
    for (final d in widget.devicesController.devices) {
      if (trimID(d.id) == targetId) return d;
    }
    return widget.device;
  }

  void _emitNotice(String message, {VibeToastTone tone = VibeToastTone.neutral}) {
    if (widget.onNotice != null) {
      widget.onNotice!(message, tone: tone);
    } else {
      showToast(message, tone: tone);
    }
  }

  Future<void> _copyDeviceId(VibeDeviceItem device) async {
    await Clipboard.setData(ClipboardData(text: formatID(device.id)));
    if (!mounted) return;
    _emitNotice(
      context.vibeL10n.iosDetailCopiedIdToast,
      tone: VibeToastTone.success,
    );
  }

  Future<void> _handleChangeCover(VibeDeviceItem device) async {
    if (_coverBusy) return;
    final l10n = context.vibeL10n;
    Uint8List? picked;
    try {
      if (widget.onPickCoverBytes != null) {
        picked = await widget.onPickCoverBytes!();
      } else {
        final file = await ImagePicker().pickImage(
          source: ImageSource.gallery,
          maxWidth: 1920,
          maxHeight: 1920,
        );
        if (file != null) {
          picked = await file.readAsBytes();
        }
      }
    } catch (_) {
      if (!mounted) return;
      _emitNotice(l10n.deviceCoverUpdateFailedToast, tone: VibeToastTone.error);
      return;
    }

    if (picked == null || picked.isEmpty || !mounted) return;
    setState(() => _coverBusy = true);
    try {
      final result = await widget.coverStore.uploadCustomCover(
        deviceId: device.id,
        rawImageBytes: picked,
      );
      if (!mounted) return;
      if (result.ok) {
        _emitNotice(l10n.deviceCoverUpdatedToast, tone: VibeToastTone.success);
        unawaited(widget.devicesController.refresh());
      } else if (result.errorCode == 'INVALID_COVER_IMAGE') {
        _emitNotice(
          l10n.deviceCoverInvalidImageError,
          tone: VibeToastTone.warning,
        );
      } else {
        _emitNotice(
          l10n.deviceCoverUpdateFailedToast,
          tone: VibeToastTone.error,
        );
      }
    } finally {
      if (mounted) setState(() => _coverBusy = false);
    }
  }

  Future<void> _handleRestoreDefaultCover(VibeDeviceItem device) async {
    if (_coverBusy) return;
    final l10n = context.vibeL10n;
    setState(() => _coverBusy = true);
    try {
      final ok = await widget.coverStore.deleteCustomCover(deviceId: device.id);
      if (!mounted) return;
      if (ok) {
        _emitNotice(l10n.deviceCoverRestoredToast, tone: VibeToastTone.success);
        unawaited(widget.devicesController.refresh());
      } else {
        _emitNotice(
          l10n.deviceCoverRestoreFailedToast,
          tone: VibeToastTone.error,
        );
      }
    } finally {
      if (mounted) setState(() => _coverBusy = false);
    }
  }

  Future<void> _triggerTool(VibeDeviceItem device, String toolId) async {
    switch (toolId) {
      case 'file':
        await widget.onConnectAction(device, VibeIosConnectAction.fileTransfer);
        return;
      case 'terminal':
        await widget.onConnectAction(device, VibeIosConnectAction.terminal);
        return;
      case 'port':
        await widget.onConnectAction(device, VibeIosConnectAction.portForward);
        return;
      case 'copy_id':
        await _copyDeviceId(device);
        return;
    }
  }

  Future<void> _openMoreToolsSheet(VibeDeviceItem device) async {
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (ctx) => VibeIosMoreToolsSheet(
        device: device,
        initialOrder: _toolsOrder,
        onOrderChanged: (next) {
          if (mounted) {
            setState(() => _toolsOrder = next);
          }
          widget.onQuickToolsOrderChanged(next);
        },
        onSelectTool: (toolId) {
          Navigator.of(ctx).pop();
          unawaited(_triggerTool(device, toolId));
        },
        onChangeCover: () {
          Navigator.of(ctx).pop();
          unawaited(_handleChangeCover(device));
        },
        onRestoreDefaultCover: () {
          Navigator.of(ctx).pop();
          unawaited(_handleRestoreDefaultCover(device));
        },
      ),
    );
  }

  Future<void> _openOverflowMenu(VibeDeviceItem device) async {
    final l10n = context.vibeL10n;
    await showModalBottomSheet<void>(
      context: context,
      backgroundColor: Colors.transparent,
      builder: (ctx) {
        final glass = VibeGlassTheme.of(ctx);
        final sheetBg = glass.isDark
            ? const Color.fromRGBO(23, 25, 33, 0.97)
            : const Color.fromRGBO(255, 255, 255, 0.97);
        return SafeArea(
          top: false,
          child: Container(
            key: const Key('vibe-ios-detail-overflow-sheet'),
            margin: const EdgeInsets.fromLTRB(12, 0, 12, 12),
            padding: const EdgeInsets.fromLTRB(12, 10, 12, 12),
            decoration: BoxDecoration(
              color: sheetBg,
              borderRadius: BorderRadius.circular(24),
              border: Border.all(
                color: glass.isDark
                    ? glass.glassBorderInner
                    : glass.glassBorderOuter,
              ),
              boxShadow: [
                BoxShadow(
                  color: glass.glassShadow,
                  blurRadius: 24,
                  offset: const Offset(0, 10),
                ),
              ],
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Center(
                  child: Container(
                    width: 36,
                    height: 4,
                    margin: const EdgeInsets.only(bottom: 10),
                    decoration: BoxDecoration(
                      color: glass.textMuted.withAlpha(110),
                      borderRadius: BorderRadius.circular(999),
                    ),
                  ),
                ),
                _OverflowActionTile(
                  key: const Key('vibe-ios-detail-change-cover-action'),
                  icon: Icons.photo_library_outlined,
                  label: l10n.deviceCoverChangeAction,
                  onTap: () {
                    Navigator.of(ctx).pop();
                    unawaited(_handleChangeCover(device));
                  },
                ),
                _OverflowActionTile(
                  key: const Key('vibe-ios-detail-restore-cover-action'),
                  icon: Icons.restore_rounded,
                  label: l10n.deviceCoverRestoreDefaultAction,
                  onTap: () {
                    Navigator.of(ctx).pop();
                    unawaited(_handleRestoreDefaultCover(device));
                  },
                ),
                _OverflowActionTile(
                  key: const Key('vibe-ios-detail-copy-id-action'),
                  icon: Icons.copy_rounded,
                  label: l10n.iosDetailCopyIdAction,
                  onTap: () {
                    Navigator.of(ctx).pop();
                    unawaited(_copyDeviceId(device));
                  },
                ),
                if (device.isRemotelyControlled) ...[
                  Divider(height: 12, color: glass.divider),
                  _OverflowActionTile(
                    key: const Key('vibe-ios-detail-disconnect-all-action'),
                    icon: Icons.link_off_rounded,
                    label: l10n.deviceDisconnectAllButton,
                    danger: true,
                    onTap: () {
                      Navigator.of(ctx).pop();
                      unawaited(widget.onDisconnectAll(device));
                    },
                  ),
                ],
              ],
            ),
          ),
        );
      },
    );
  }

  _IosToolMeta _toolMeta(VibeStrings l10n, String toolId) {
    return switch (toolId) {
      'file' => _IosToolMeta(
          id: 'file',
          icon: Icons.folder_open_rounded,
          title: l10n.workbenchActionFileTransfer,
          subtitle: l10n.workbenchActionFileShort,
        ),
      'terminal' => _IosToolMeta(
          id: 'terminal',
          icon: Icons.terminal_rounded,
          title: l10n.workbenchActionTerminal,
          subtitle: l10n.workbenchActionTerminalShort,
        ),
      'port' => _IosToolMeta(
          id: 'port',
          icon: Icons.hub_outlined,
          title: l10n.workbenchActionPortForward,
          subtitle: l10n.workbenchActionPortShort,
        ),
      _ => _IosToolMeta(
          id: 'copy_id',
          icon: Icons.tag_rounded,
          title: l10n.iosDetailCopyIdAction,
          subtitle: formatID(_liveDevice.id),
        ),
    };
  }

  @override
  Widget build(BuildContext context) {
    final glass = VibeGlassTheme.of(context);
    final l10n = context.vibeL10n;
    final topPadding = MediaQuery.paddingOf(context).top;
    final bottomPadding = MediaQuery.paddingOf(context).bottom;
    final stageHeight = 236.0 + topPadding;

    return AnimatedBuilder(
      animation: Listenable.merge([widget.devicesController, widget.coverStore]),
      builder: (context, _) {
        final device = _liveDevice;
        final hwBadge = device.hardwareBadge;
        final heartbeat =
            device.heartbeatLabel(widget.devicesController.serverTime, l10n);
        final topThreeTools = _toolsOrder.take(3).toList(growable: false);

        return Scaffold(
          key: VibeIosDeviceDetailPage.pageKey,
          backgroundColor: glass.windowBg,
          body: CustomScrollView(
            physics: const AlwaysScrollableScrollPhysics(),
            slivers: [
              SliverToBoxAdapter(
                child: Stack(
                  clipBehavior: Clip.none,
                  children: [
                    // 1. Full-bleed cover artwork extending behind status bar / Dynamic Island
                    SizedBox(
                      width: double.infinity,
                      height: stageHeight,
                      child: Stack(
                        fit: StackFit.expand,
                        children: [
                          VibeDeviceCoverView(
                            store: widget.coverStore,
                            deviceId: device.id,
                            coverHash: device.coverHash,
                            isDark: glass.isDark,
                            offline: !device.online,
                          ),
                          // Top & bottom subtle readability scrims
                          DecoratedBox(
                            decoration: BoxDecoration(
                              gradient: LinearGradient(
                                begin: Alignment.topCenter,
                                end: Alignment.bottomCenter,
                                colors: [
                                  const Color.fromRGBO(0, 0, 0, 0.34),
                                  Colors.transparent,
                                  glass.isDark
                                      ? const Color.fromRGBO(14, 16, 21, 0.56)
                                      : const Color.fromRGBO(244, 245, 248, 0.42),
                                ],
                                stops: const [0.0, 0.46, 1.0],
                              ),
                            ),
                          ),
                          // Floating circular frosted back & overflow buttons
                          Positioned(
                            top: topPadding + 8,
                            left: 14,
                            right: 14,
                            child: Row(
                              children: [
                                _StageCircleGlassButton(
                                  key: VibeIosDeviceDetailPage.backButtonKey,
                                  icon: Icons.arrow_back_ios_new_rounded,
                                  tooltip: l10n.iosDetailBackTooltip,
                                  onTap: () => Navigator.of(context).maybePop(),
                                ),
                                const Spacer(),
                                if (_coverBusy)
                                  Container(
                                    width: 38,
                                    height: 38,
                                    margin: const EdgeInsets.only(right: 8),
                                    decoration: const BoxDecoration(
                                      color: Color.fromRGBO(17, 19, 24, 0.56),
                                      shape: BoxShape.circle,
                                    ),
                                    padding: const EdgeInsets.all(10),
                                    child: const CircularProgressIndicator(
                                      strokeWidth: 2,
                                      valueColor: AlwaysStoppedAnimation<Color>(
                                        Colors.white,
                                      ),
                                    ),
                                  ),
                                _StageCircleGlassButton(
                                  key: VibeIosDeviceDetailPage.moreMenuButtonKey,
                                  icon: Icons.more_horiz_rounded,
                                  tooltip: l10n.iosDetailMoreMenuTooltip,
                                  onTap: () => unawaited(
                                    _openOverflowMenu(device),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                    // 2. Lifted rounded card overlapping the bottom edge of the cover stage
                    Padding(
                      padding: EdgeInsets.only(top: stageHeight - 28),
                      child: Container(
                        width: double.infinity,
                        decoration: BoxDecoration(
                          color: glass.windowBg,
                          borderRadius: const BorderRadius.vertical(
                            top: Radius.circular(28),
                          ),
                          border: Border(
                            top: BorderSide(
                              color: glass.isDark
                                  ? glass.glassBorderInner
                                  : const Color.fromRGBO(255, 255, 255, 0.85),
                              width: 1,
                            ),
                          ),
                        ),
                        padding: EdgeInsets.fromLTRB(
                          18,
                          22,
                          18,
                          bottomPadding + 28,
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            // Device title + status pill
                            Row(
                              crossAxisAlignment: CrossAxisAlignment.center,
                              children: [
                                Expanded(
                                  child: Text(
                                    device.displayTitle,
                                    maxLines: 2,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      fontSize: 22,
                                      fontWeight: FontWeight.w800,
                                      letterSpacing: -0.4,
                                      color: glass.textPrimary,
                                    ),
                                  ),
                                ),
                                const SizedBox(width: 10),
                                _DeviceOnlinePill(
                                  online: device.online,
                                  glass: glass,
                                  l10n: l10n,
                                ),
                              ],
                            ),
                            const SizedBox(height: 8),
                            Wrap(
                              spacing: 8,
                              runSpacing: 6,
                              crossAxisAlignment: WrapCrossAlignment.center,
                              children: [
                                if (hwBadge.isNotEmpty)
                                  Container(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 8,
                                      vertical: 3,
                                    ),
                                    decoration: BoxDecoration(
                                      color: glass.surfaceInset,
                                      borderRadius: BorderRadius.circular(8),
                                      border: Border.all(color: glass.divider),
                                    ),
                                    child: Text(
                                      hwBadge,
                                      style: TextStyle(
                                        fontSize: 11.5,
                                        fontWeight: FontWeight.w600,
                                        color: glass.textPrimary,
                                      ),
                                    ),
                                  ),
                                Text(
                                  formatID(device.id),
                                  style: glass.monoStyle(
                                    fontSize: 12,
                                    fontWeight: FontWeight.w600,
                                    color: glass.textSecondary,
                                  ),
                                ),
                                if (heartbeat.isNotEmpty)
                                  Text(
                                    '· $heartbeat',
                                    style: TextStyle(
                                      fontSize: 12,
                                      color: glass.textMuted,
                                    ),
                                  ),
                              ],
                            ),

                            if (device.isRemotelyControlled) ...[
                              const SizedBox(height: 14),
                              VibeDeviceControlledStrip(
                                deviceId: device.id,
                                sessions: device.remoteSessions,
                                localDeviceId: widget.localDeviceId,
                                isDisconnecting: widget.devicesController
                                    .isDisconnecting(device.id),
                                compact: true,
                                onDisconnectAll: () => unawaited(
                                  widget.onDisconnectAll(device),
                                ),
                              ),
                            ],

                            const SizedBox(height: 18),

                            // Primary full-width Obsidian / Frosted Crystal CTA
                            SizedBox(
                              height: 52,
                              child: VibeOrbitButton(
                                key: VibeIosDeviceDetailPage
                                    .enterDesktopButtonKey,
                                label: l10n.iosDetailEnterDesktopBtn,
                                icon: Icons.play_arrow_rounded,
                                borderRadius: 16,
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 20,
                                  vertical: 12,
                                ),
                                onPressed: () => unawaited(
                                  widget.onConnectAction(
                                    device,
                                    VibeIosConnectAction.desktop,
                                  ),
                                ),
                              ),
                            ),

                            const SizedBox(height: 18),

                            // 2x2 Frosted Bento Quick Tools Grid
                            Column(
                              key: VibeIosDeviceDetailPage.bentoGridKey,
                              children: [
                                Row(
                                  children: [
                                    Expanded(
                                      child: _BentoToolCard(
                                        key: VibeIosDeviceDetailPage.toolTileKey(
                                          topThreeTools[0],
                                        ),
                                        meta: _toolMeta(l10n, topThreeTools[0]),
                                        onTap: () => unawaited(
                                          _triggerTool(
                                            device,
                                            topThreeTools[0],
                                          ),
                                        ),
                                      ),
                                    ),
                                    const SizedBox(width: 12),
                                    Expanded(
                                      child: _BentoToolCard(
                                        key: VibeIosDeviceDetailPage.toolTileKey(
                                          topThreeTools[1],
                                        ),
                                        meta: _toolMeta(l10n, topThreeTools[1]),
                                        onTap: () => unawaited(
                                          _triggerTool(
                                            device,
                                            topThreeTools[1],
                                          ),
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                                const SizedBox(height: 12),
                                Row(
                                  children: [
                                    Expanded(
                                      child: _BentoToolCard(
                                        key: VibeIosDeviceDetailPage.toolTileKey(
                                          topThreeTools[2],
                                        ),
                                        meta: _toolMeta(l10n, topThreeTools[2]),
                                        onTap: () => unawaited(
                                          _triggerTool(
                                            device,
                                            topThreeTools[2],
                                          ),
                                        ),
                                      ),
                                    ),
                                    const SizedBox(width: 12),
                                    Expanded(
                                      child: _BentoToolCard(
                                        key: VibeIosDeviceDetailPage
                                            .moreToolsTileKey,
                                        meta: _IosToolMeta(
                                          id: 'more',
                                          icon: Icons.grid_view_rounded,
                                          title: l10n.iosDetailMoreToolsTitle,
                                          subtitle:
                                              l10n.iosDetailMoreToolsSubtitle,
                                        ),
                                        onTap: () => unawaited(
                                          _openMoreToolsSheet(device),
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                              ],
                            ),

                            const SizedBox(height: 18),

                            // Compact device metadata summary card
                            Container(
                              padding: const EdgeInsets.all(16),
                              decoration: BoxDecoration(
                                color: glass.surfaceCard,
                                borderRadius: BorderRadius.circular(20),
                                border: Border.all(
                                  color: glass.isDark
                                      ? glass.glassBorderInner
                                      : glass.glassBorderOuter,
                                ),
                              ),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    l10n.iosDetailDeviceInfoTitle,
                                    style: TextStyle(
                                      fontSize: 13,
                                      fontWeight: FontWeight.w700,
                                      color: glass.textPrimary,
                                    ),
                                  ),
                                  const SizedBox(height: 8),
                                  Text(
                                    device.metadataLine,
                                    style: glass.monoStyle(
                                      fontSize: 12,
                                      color: glass.textSecondary,
                                      height: 1.5,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}

/// Reorderable More Tools bottom sheet (`I03`).
///
/// Removes the redundant "Customize / Reorder" mode button: every tool row
/// displays a right-aligned `≡` drag handle supporting direct press-and-drag
/// reordering via [ReorderableListView], persisted immediately on drop.
class VibeIosMoreToolsSheet extends StatefulWidget {
  const VibeIosMoreToolsSheet({
    super.key,
    required this.device,
    required this.initialOrder,
    required this.onOrderChanged,
    required this.onSelectTool,
    required this.onChangeCover,
    required this.onRestoreDefaultCover,
  });

  final VibeDeviceItem device;
  final List<String> initialOrder;
  final ValueChanged<List<String>> onOrderChanged;
  final ValueChanged<String> onSelectTool;
  final VoidCallback onChangeCover;
  final VoidCallback onRestoreDefaultCover;

  static const Key sheetKey = Key('vibe-ios-more-tools-sheet');
  static const Key reorderListKey = Key('vibe-ios-more-tools-reorder-list');
  static const Key changeCoverKey = Key('vibe-ios-more-tools-change-cover');
  static const Key restoreCoverKey = Key('vibe-ios-more-tools-restore-cover');

  static Key rowKey(String toolId) => Key('vibe-ios-more-tool-row-$toolId');
  static Key dragHandleKey(String toolId) =>
      Key('vibe-ios-more-tool-handle-$toolId');

  @override
  State<VibeIosMoreToolsSheet> createState() => _VibeIosMoreToolsSheetState();
}

class _VibeIosMoreToolsSheetState extends State<VibeIosMoreToolsSheet> {
  late List<String> _order;

  @override
  void initState() {
    super.initState();
    _order = normalizeVibeIosQuickToolsOrder(widget.initialOrder);
  }

  void _onReorderItem(int oldIndex, int newIndex) {
    setState(() {
      final moved = _order.removeAt(oldIndex);
      _order.insert(newIndex, moved);
    });
    widget.onOrderChanged(List<String>.unmodifiable(_order));
  }

  (IconData, String) _resolveToolRow(VibeStrings l10n, String toolId) {
    return switch (toolId) {
      'file' => (Icons.folder_open_rounded, l10n.workbenchActionFileTransfer),
      'terminal' => (Icons.terminal_rounded, l10n.workbenchActionTerminal),
      'port' => (Icons.hub_outlined, l10n.workbenchActionPortForward),
      _ => (Icons.copy_rounded, l10n.iosDetailCopyIdAction),
    };
  }

  @override
  Widget build(BuildContext context) {
    final glass = VibeGlassTheme.of(context);
    final l10n = context.vibeL10n;
    final sheetBg = glass.isDark
        ? const Color.fromRGBO(23, 25, 33, 0.98)
        : const Color.fromRGBO(255, 255, 255, 0.98);

    return SafeArea(
      top: false,
      child: Container(
        key: VibeIosMoreToolsSheet.sheetKey,
        margin: const EdgeInsets.fromLTRB(12, 0, 12, 12),
        padding: const EdgeInsets.fromLTRB(16, 10, 16, 16),
        decoration: BoxDecoration(
          color: sheetBg,
          borderRadius: BorderRadius.circular(26),
          border: Border.all(
            color:
                glass.isDark ? glass.glassBorderInner : glass.glassBorderOuter,
          ),
          boxShadow: [
            BoxShadow(
              color: glass.glassShadow,
              blurRadius: 24,
              offset: const Offset(0, 10),
            ),
          ],
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Center(
              child: Container(
                width: 36,
                height: 4,
                margin: const EdgeInsets.only(bottom: 12),
                decoration: BoxDecoration(
                  color: glass.textMuted.withAlpha(110),
                  borderRadius: BorderRadius.circular(999),
                ),
              ),
            ),
            Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        l10n.iosDetailMoreToolsTitle,
                        style: TextStyle(
                          fontSize: 17,
                          fontWeight: FontWeight.w700,
                          color: glass.textPrimary,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        l10n.toolsDragToReorderHint,
                        style: TextStyle(
                          fontSize: 12,
                          color: glass.textSecondary,
                        ),
                      ),
                    ],
                  ),
                ),
                SizedBox(
                  width: 44,
                  height: 44,
                  child: IconButton(
                    onPressed: () => Navigator.of(context).pop(),
                    icon: Icon(
                      Icons.close_rounded,
                      size: 20,
                      color: glass.textSecondary,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 12),
            ConstrainedBox(
              constraints: const BoxConstraints(maxHeight: 260),
              child: ReorderableListView.builder(
                key: VibeIosMoreToolsSheet.reorderListKey,
                shrinkWrap: true,
                buildDefaultDragHandles: false,
                onReorderItem: _onReorderItem,
                itemCount: _order.length,
                itemBuilder: (context, index) {
                  final toolId = _order[index];
                  final (icon, label) = _resolveToolRow(l10n, toolId);
                  return Container(
                    key: VibeIosMoreToolsSheet.rowKey(toolId),
                    margin: const EdgeInsets.only(bottom: 8),
                    decoration: BoxDecoration(
                      color: glass.surfaceInset,
                      borderRadius: BorderRadius.circular(14),
                      border: Border.all(color: glass.divider),
                    ),
                    child: Row(
                      children: [
                        Expanded(
                          child: InkWell(
                            borderRadius: BorderRadius.circular(14),
                            onTap: () => widget.onSelectTool(toolId),
                            child: ConstrainedBox(
                              constraints: const BoxConstraints(minHeight: 50),
                              child: Padding(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 14,
                                  vertical: 10,
                                ),
                                child: Row(
                                  children: [
                                    Icon(
                                      icon,
                                      size: 19,
                                      color: glass.textPrimary,
                                    ),
                                    const SizedBox(width: 12),
                                    Expanded(
                                      child: Text(
                                        label,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: TextStyle(
                                          fontSize: 14,
                                          fontWeight: FontWeight.w600,
                                          color: glass.textPrimary,
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          ),
                        ),
                        ReorderableDragStartListener(
                          key: VibeIosMoreToolsSheet.dragHandleKey(toolId),
                          index: index,
                          child: SizedBox(
                            width: 44,
                            height: 50,
                            child: Center(
                              child: Icon(
                                Icons.drag_handle_rounded,
                                size: 20,
                                color: glass.textMuted,
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                  );
                },
              ),
            ),
            Divider(height: 18, color: glass.divider),
            _OverflowActionTile(
              key: VibeIosMoreToolsSheet.changeCoverKey,
              icon: Icons.photo_library_outlined,
              label: l10n.deviceCoverChangeAction,
              onTap: widget.onChangeCover,
            ),
            _OverflowActionTile(
              key: VibeIosMoreToolsSheet.restoreCoverKey,
              icon: Icons.restore_rounded,
              label: l10n.deviceCoverRestoreDefaultAction,
              onTap: widget.onRestoreDefaultCover,
            ),
          ],
        ),
      ),
    );
  }
}

class _IosToolMeta {
  const _IosToolMeta({
    required this.id,
    required this.icon,
    required this.title,
    required this.subtitle,
  });

  final String id;
  final IconData icon;
  final String title;
  final String subtitle;
}

class _BentoToolCard extends StatelessWidget {
  const _BentoToolCard({
    super.key,
    required this.meta,
    required this.onTap,
  });

  final _IosToolMeta meta;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final glass = VibeGlassTheme.of(context);
    return Material(
      color: glass.surfaceCard,
      borderRadius: BorderRadius.circular(20),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(20),
        child: Container(
          constraints: const BoxConstraints(minHeight: 88),
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(20),
            border: Border.all(
              color: glass.isDark
                  ? glass.glassBorderInner
                  : glass.glassBorderOuter,
            ),
            boxShadow: [
              BoxShadow(
                color: glass.glassShadow,
                blurRadius: 14,
                offset: const Offset(0, 4),
              ),
            ],
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Container(
                width: 34,
                height: 34,
                decoration: BoxDecoration(
                  color: glass.surfaceInset,
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: glass.divider),
                ),
                alignment: Alignment.center,
                child: Icon(meta.icon, size: 18, color: glass.textPrimary),
              ),
              const SizedBox(height: 10),
              Text(
                meta.title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 13.5,
                  fontWeight: FontWeight.w700,
                  color: glass.textPrimary,
                ),
              ),
              const SizedBox(height: 2),
              Text(
                meta.subtitle,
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
      ),
    );
  }
}

class _StageCircleGlassButton extends StatelessWidget {
  const _StageCircleGlassButton({
    super.key,
    required this.icon,
    required this.tooltip,
    required this.onTap,
  });

  final IconData icon;
  final String tooltip;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: tooltip,
      child: Semantics(
        button: true,
        label: tooltip,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: onTap,
          child: SizedBox(
            width: 44,
            height: 44,
            child: Center(
              child: Container(
                width: 38,
                height: 38,
                decoration: BoxDecoration(
                  color: const Color.fromRGBO(17, 19, 24, 0.54),
                  shape: BoxShape.circle,
                  border: Border.all(
                    color: const Color.fromRGBO(255, 255, 255, 0.28),
                    width: 0.75,
                  ),
                ),
                alignment: Alignment.center,
                child: Icon(icon, size: 18, color: Colors.white),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _DeviceOnlinePill extends StatelessWidget {
  const _DeviceOnlinePill({
    required this.online,
    required this.glass,
    required this.l10n,
  });

  final bool online;
  final VibeGlassTheme glass;
  final VibeStrings l10n;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      decoration: BoxDecoration(
        color: online ? glass.mintSoft : glass.surfaceInset,
        borderRadius: BorderRadius.circular(999),
        border: Border.all(
          color: online ? glass.mint.withAlpha(70) : glass.divider,
        ),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 7,
            height: 7,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: online ? glass.mint : glass.textMuted,
            ),
          ),
          const SizedBox(width: 5),
          Text(
            online ? l10n.deviceStatusOnline : l10n.deviceStatusOffline,
            style: TextStyle(
              fontSize: 11.5,
              fontWeight: FontWeight.w600,
              color: online ? glass.mint : glass.textMuted,
            ),
          ),
        ],
      ),
    );
  }
}

class _OverflowActionTile extends StatelessWidget {
  const _OverflowActionTile({
    super.key,
    required this.icon,
    required this.label,
    required this.onTap,
    this.danger = false,
  });

  final IconData icon;
  final String label;
  final VoidCallback onTap;
  final bool danger;

  @override
  Widget build(BuildContext context) {
    final glass = VibeGlassTheme.of(context);
    final fg = danger ? glass.coral : glass.textPrimary;
    return InkWell(
      borderRadius: BorderRadius.circular(14),
      onTap: onTap,
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 48),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
          child: Row(
            children: [
              Icon(icon, size: 19, color: fg),
              const SizedBox(width: 12),
              Expanded(
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w600,
                    color: fg,
                  ),
                ),
              ),
              Icon(
                Icons.chevron_right_rounded,
                size: 18,
                color: glass.textMuted,
              ),
            ],
          ),
        ),
      ),
    );
  }
}
