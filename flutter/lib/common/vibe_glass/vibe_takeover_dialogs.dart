import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_hbb/common/formatter/id_formatter.dart';
import 'package:flutter_hbb/common/vibe_devices_controller.dart';
import 'package:flutter_hbb/common/vibe_glass/vibe_glass_dialogs.dart';
import 'package:flutter_hbb/common/vibe_glass/vibe_glass_form_dialogs.dart';
import 'package:flutter_hbb/common/vibe_glass/vibe_glass_theme.dart';
import 'package:flutter_hbb/common/vibe_l10n/vibe_l10n.dart';

/// One-shot session common key consumed by Rust `session_set_common` before a
/// confirmed session takeover handshake (`TO-1` Contract A).
const String kVibeTakeoverActiveSessionKey = 'vibe-takeover-active-session';

/// Structured msgbox types emitted by Rust client signaling (`TO-1` Contract A).
const String kVibeMsgTypeRemoteOccupied = 'vibe-remote-occupied';
const String kVibeMsgTypeTakenOver = 'vibe-taken-over';
const String kVibeMsgTypeDisconnectedByOwner = 'vibe-disconnected-by-owner';

/// Maps a controller platform label onto a clean Apple-centric device glyph.
IconData vibeControllerPlatformIcon(String platform) {
  final lower = platform.trim().toLowerCase();
  if (lower.contains('ipad')) {
    return Icons.tablet_mac_rounded;
  }
  if (lower.contains('iphone') || lower.contains('ios')) {
    return Icons.phone_iphone_rounded;
  }
  if (lower.contains('mac') || lower.contains('darwin')) {
    return Icons.laptop_mac_rounded;
  }
  return Icons.devices_rounded;
}

/// Sanitized controller metadata included in `VIBE_REMOTE_OCCUPIED` payloads.
@immutable
class VibeOccupiedControllerInfo {
  const VibeOccupiedControllerInfo({
    this.name = '',
    this.platform = '',
  });

  final String name;
  final String platform;

  String displayName(VibeStrings l10n) {
    final trimmed = name.trim();
    return trimmed.isNotEmpty ? trimmed : l10n.deviceSessionUnknownController;
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is VibeOccupiedControllerInfo &&
        other.name == name &&
        other.platform == platform;
  }

  @override
  int get hashCode => Object.hash(name, platform);
}

/// Parsed payload for `vibe-remote-occupied` handshake msgboxes and card-level
/// preemptive takeover confirmation prompts.
@immutable
class VibeRemoteOccupiedPayload {
  const VibeRemoteOccupiedPayload({
    this.count = 1,
    this.controllers = const [],
    this.privacyMode = false,
  });

  final int count;
  final List<VibeOccupiedControllerInfo> controllers;
  final bool privacyMode;

  int get effectiveCount =>
      count > 0 ? count : (controllers.isNotEmpty ? controllers.length : 1);

  List<VibeOccupiedControllerInfo> get namedControllers => controllers
      .where((c) => c.name.trim().isNotEmpty)
      .toList(growable: false);

  factory VibeRemoteOccupiedPayload.fromRemoteSessions(
    List<VibeRemoteSessionInfo> sessions, {
    VibeStrings? l10n,
  }) {
    final list = sessions.map((s) {
      final resolvedName = s.peerName.trim().isNotEmpty
          ? s.peerName.trim()
          : (s.peerId.trim().isNotEmpty ? formatID(s.peerId) : '');
      return VibeOccupiedControllerInfo(
        name: resolvedName,
        platform: s.platform.trim(),
      );
    }).toList(growable: false);
    final anyPrivacy = sessions.any((s) => s.privacyMode);
    return VibeRemoteOccupiedPayload(
      count: sessions.length,
      controllers: List<VibeOccupiedControllerInfo>.unmodifiable(list),
      privacyMode: anyPrivacy,
    );
  }

  static VibeRemoteOccupiedPayload parse(String rawText) {
    final trimmed = rawText.trim();
    if (trimmed.isEmpty) {
      return const VibeRemoteOccupiedPayload();
    }
    try {
      final decoded = jsonDecode(trimmed);
      if (decoded is! Map) {
        return const VibeRemoteOccupiedPayload();
      }
      final rawCount = decoded['count'];
      final parsedCount = rawCount is num
          ? rawCount.toInt()
          : int.tryParse(rawCount?.toString() ?? '') ?? 0;
      final controllers = <VibeOccupiedControllerInfo>[];
      final rawControllers = decoded['controllers'];
      if (rawControllers is List) {
        for (final entry in rawControllers) {
          if (entry is! Map) continue;
          final name = (entry['name'] ?? '').toString().trim();
          final platform = (entry['platform'] ?? '').toString().trim();
          if (name.isEmpty && platform.isEmpty) continue;
          controllers.add(
            VibeOccupiedControllerInfo(name: name, platform: platform),
          );
        }
      }
      final count = parsedCount > 0
          ? parsedCount
          : (controllers.isNotEmpty ? controllers.length : 1);
      return VibeRemoteOccupiedPayload(
        count: count,
        controllers: List<VibeOccupiedControllerInfo>.unmodifiable(controllers),
        privacyMode: decoded['privacy_mode'] == true,
      );
    } catch (_) {
      return const VibeRemoteOccupiedPayload();
    }
  }
}

/// Parsed payload for `vibe-taken-over` close-reason msgboxes.
@immutable
class VibeTakenOverPayload {
  const VibeTakenOverPayload({
    this.byName = '',
    this.byPlatform = '',
  });

  final String byName;
  final String byPlatform;

  static VibeTakenOverPayload parse(String rawText) {
    final trimmed = rawText.trim();
    if (trimmed.isEmpty) {
      return const VibeTakenOverPayload();
    }
    try {
      final decoded = jsonDecode(trimmed);
      if (decoded is! Map) {
        return const VibeTakenOverPayload();
      }
      return VibeTakenOverPayload(
        byName: (decoded['by_name'] ?? '').toString().trim(),
        byPlatform: (decoded['by_platform'] ?? '').toString().trim(),
      );
    } catch (_) {
      return const VibeTakenOverPayload();
    }
  }
}

/// Unified VibeGlass confirmation dialog for taking over an occupied Mac
/// (used for both home-card preemptive confirmation and P2P handshake fallback).
class VibeTakeoverConfirmDialog extends StatelessWidget {
  const VibeTakeoverConfirmDialog({
    super.key,
    required this.payload,
    required this.onConfirm,
    required this.onCancel,
  });

  final VibeRemoteOccupiedPayload payload;
  final VoidCallback onConfirm;
  final VoidCallback onCancel;

  String _resolveBody(VibeStrings l10n) {
    final count = payload.effectiveCount;
    final named = payload.namedControllers;
    if (count == 1 && named.isNotEmpty) {
      return l10n.takeoverConfirmBodyWithName(named.first.name);
    }
    if (count > 1) {
      return l10n.takeoverConfirmBodyMultiple(count);
    }
    return l10n.takeoverConfirmBodyGeneric;
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.vibeL10n;
    final glass = VibeGlassTheme.of(context);
    final named = payload.namedControllers;

    return VibeGlassDialogShell(
      key: const ValueKey('vibe-takeover-confirm-dialog'),
      contentBoxConstraints:
          const BoxConstraints(minWidth: 320, maxWidth: 400),
      onSubmit: onConfirm,
      onCancel: onCancel,
      title: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          VibeGlassSemanticPill(
            icon: Icons.circle,
            label: l10n.takeoverOccupiedBadge,
            tone: VibeGlassBadgeTone.amber,
          ),
          const SizedBox(height: 10),
          Text(
            l10n.takeoverConfirmTitle,
            style: TextStyle(
              fontSize: 15.5,
              fontWeight: FontWeight.w700,
              color: glass.textPrimary,
              height: 1.3,
            ),
          ),
        ],
      ),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            _resolveBody(l10n),
            style: TextStyle(
              fontSize: 13,
              height: 1.5,
              color: glass.textSecondary,
            ),
          ),
          if (named.isNotEmpty) ...[
            const SizedBox(height: 12),
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: [
                for (final controller in named.take(4))
                  VibeGlassSemanticPill(
                    icon: vibeControllerPlatformIcon(controller.platform),
                    label: controller.platform.isNotEmpty
                        ? '${controller.name} · ${controller.platform}'
                        : controller.name,
                    tone: VibeGlassBadgeTone.neutral,
                  ),
              ],
            ),
          ],
        ],
      ),
      actions: [
        VibeGlassDialogButton(
          key: const ValueKey('vibe-takeover-cancel-btn'),
          label: l10n.commonCancel,
          variant: VibeGlassButtonVariant.secondary,
          onPressed: onCancel,
        ),
        VibeGlassDialogButton(
          key: const ValueKey('vibe-takeover-confirm-btn'),
          label: l10n.takeoverConfirmButton,
          variant: VibeGlassButtonVariant.primary,
          onPressed: onConfirm,
        ),
      ],
    );
  }
}

/// Presents [VibeTakeoverConfirmDialog] as a modal route on home screens.
Future<bool> showVibeTakeoverConfirmDialog(
  BuildContext context, {
  required VibeRemoteOccupiedPayload payload,
}) async {
  final isDark = Theme.of(context).brightness == Brightness.dark;
  final result = await showGeneralDialog<bool>(
    context: context,
    barrierDismissible: true,
    barrierLabel: context.vibeL10n.takeoverConfirmTitle,
    barrierColor: Colors.black.withAlpha(isDark ? 145 : 75),
    transitionDuration: const Duration(milliseconds: 150),
    pageBuilder: (ctx, animation, secondaryAnimation) {
      return VibeTakeoverConfirmDialog(
        payload: payload,
        onConfirm: () => Navigator.of(ctx).pop(true),
        onCancel: () => Navigator.of(ctx).pop(false),
      );
    },
  );
  return result == true;
}

/// Calm info-tone dialog displayed on the displaced controller when another
/// device takes over the remote desktop session (`vibe-taken-over`).
class VibeTakenOverDialog extends StatelessWidget {
  const VibeTakenOverDialog({
    super.key,
    required this.payload,
    required this.onTakeBack,
    required this.onClose,
  });

  final VibeTakenOverPayload payload;
  final VoidCallback onTakeBack;
  final VoidCallback onClose;

  @override
  Widget build(BuildContext context) {
    final l10n = context.vibeL10n;
    final glass = VibeGlassTheme.of(context);
    final hasName = payload.byName.trim().isNotEmpty;
    final body = hasName
        ? l10n.takenOverDialogBodyWithName(payload.byName.trim())
        : l10n.takenOverDialogBodyGeneric;

    return VibeGlassDialogShell(
      key: const ValueKey('vibe-taken-over-dialog'),
      contentBoxConstraints:
          const BoxConstraints(minWidth: 320, maxWidth: 400),
      onSubmit: onTakeBack,
      onCancel: onClose,
      title: VibeGlassDialogHeader(
        icon: Icons.info_outline_rounded,
        title: l10n.takenOverDialogTitle,
        tone: VibeGlassBadgeTone.neutral,
      ),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            body,
            style: TextStyle(
              fontSize: 13,
              height: 1.5,
              color: glass.textSecondary,
            ),
          ),
          if (hasName) ...[
            const SizedBox(height: 12),
            VibeGlassSemanticPill(
              icon: vibeControllerPlatformIcon(payload.byPlatform),
              label: payload.byPlatform.trim().isNotEmpty
                  ? '${payload.byName.trim()} · ${payload.byPlatform.trim()}'
                  : payload.byName.trim(),
              tone: VibeGlassBadgeTone.neutral,
            ),
          ],
        ],
      ),
      actions: [
        VibeGlassDialogButton(
          key: const ValueKey('vibe-taken-over-close-btn'),
          label: l10n.remoteClose,
          variant: VibeGlassButtonVariant.secondary,
          onPressed: onClose,
        ),
        VibeGlassDialogButton(
          key: const ValueKey('vibe-taken-over-takeback-btn'),
          label: l10n.takenOverTakeBackButton,
          variant: VibeGlassButtonVariant.primary,
          onPressed: onTakeBack,
        ),
      ],
    );
  }
}

/// Calm info-tone dialog displayed when the active session was disconnected
/// remotely from another device (`vibe-disconnected-by-owner`).
class VibeDisconnectedByOwnerDialog extends StatelessWidget {
  const VibeDisconnectedByOwnerDialog({
    super.key,
    required this.onReconnect,
    required this.onClose,
  });

  final VoidCallback onReconnect;
  final VoidCallback onClose;

  @override
  Widget build(BuildContext context) {
    final l10n = context.vibeL10n;
    final glass = VibeGlassTheme.of(context);

    return VibeGlassDialogShell(
      key: const ValueKey('vibe-disconnected-by-owner-dialog'),
      contentBoxConstraints:
          const BoxConstraints(minWidth: 320, maxWidth: 400),
      onSubmit: onReconnect,
      onCancel: onClose,
      title: VibeGlassDialogHeader(
        icon: Icons.link_off_rounded,
        title: l10n.disconnectedByOwnerDialogTitle,
        tone: VibeGlassBadgeTone.neutral,
      ),
      content: Text(
        l10n.disconnectedByOwnerDialogBody,
        style: TextStyle(
          fontSize: 13,
          height: 1.5,
          color: glass.textSecondary,
        ),
      ),
      actions: [
        VibeGlassDialogButton(
          key: const ValueKey('vibe-disconnected-close-btn'),
          label: l10n.remoteClose,
          variant: VibeGlassButtonVariant.secondary,
          onPressed: onClose,
        ),
        VibeGlassDialogButton(
          key: const ValueKey('vibe-disconnected-reconnect-btn'),
          label: l10n.disconnectedByOwnerReconnectButton,
          variant: VibeGlassButtonVariant.primary,
          onPressed: onReconnect,
        ),
      ],
    );
  }
}

/// Lightweight VibeGlass confirmation modal before triggering remote
/// "Disconnect All" on a device card.
class VibeDisconnectAllConfirmDialog extends StatelessWidget {
  const VibeDisconnectAllConfirmDialog({
    super.key,
    required this.deviceTitle,
    required this.sessionCount,
    required this.onConfirm,
    required this.onCancel,
  });

  final String deviceTitle;
  final int sessionCount;
  final VoidCallback onConfirm;
  final VoidCallback onCancel;

  @override
  Widget build(BuildContext context) {
    final l10n = context.vibeL10n;
    final glass = VibeGlassTheme.of(context);

    return VibeGlassDialogShell(
      key: const ValueKey('vibe-disconnect-all-confirm-dialog'),
      contentBoxConstraints:
          const BoxConstraints(minWidth: 320, maxWidth: 400),
      onSubmit: onConfirm,
      onCancel: onCancel,
      title: VibeGlassDialogHeader(
        icon: Icons.link_off_rounded,
        title: l10n.deviceDisconnectAllConfirmTitle,
        tone: VibeGlassBadgeTone.amber,
      ),
      content: Text(
        l10n.deviceDisconnectAllConfirmBody(deviceTitle, sessionCount),
        style: TextStyle(
          fontSize: 13,
          height: 1.5,
          color: glass.textSecondary,
        ),
      ),
      actions: [
        VibeGlassDialogButton(
          key: const ValueKey('vibe-disconnect-all-cancel-btn'),
          label: l10n.commonCancel,
          variant: VibeGlassButtonVariant.secondary,
          onPressed: onCancel,
        ),
        VibeGlassDialogButton(
          key: const ValueKey('vibe-disconnect-all-confirm-btn'),
          label: l10n.deviceDisconnectAllButton,
          variant: VibeGlassButtonVariant.dangerSoft,
          onPressed: onConfirm,
        ),
      ],
    );
  }
}

/// Presents [VibeDisconnectAllConfirmDialog] as a modal route on home screens.
Future<bool> showVibeDisconnectAllConfirmDialog(
  BuildContext context, {
  required String deviceTitle,
  required int sessionCount,
}) async {
  final isDark = Theme.of(context).brightness == Brightness.dark;
  final result = await showGeneralDialog<bool>(
    context: context,
    barrierDismissible: true,
    barrierLabel: context.vibeL10n.deviceDisconnectAllConfirmTitle,
    barrierColor: Colors.black.withAlpha(isDark ? 145 : 75),
    transitionDuration: const Duration(milliseconds: 150),
    pageBuilder: (ctx, animation, secondaryAnimation) {
      return VibeDisconnectAllConfirmDialog(
        deviceTitle: deviceTitle,
        sessionCount: sessionCount,
        onConfirm: () => Navigator.of(ctx).pop(true),
        onCancel: () => Navigator.of(ctx).pop(false),
      );
    },
  );
  return result == true;
}

/// Soft-blue VibeGlass "In Use" status strip rendered inside macOS and iOS
/// device cards whenever an online Mac has active desktop video controllers.
///
/// Contains zero `BackdropFilter` so card scrolling stays silky on both macOS
/// and iOS.
class VibeDeviceControlledStrip extends StatefulWidget {
  const VibeDeviceControlledStrip({
    super.key,
    required this.deviceId,
    required this.sessions,
    this.localDeviceId = '',
    this.isDisconnecting = false,
    this.compact = false,
    this.onDisconnectAll,
  });

  final String deviceId;
  final List<VibeRemoteSessionInfo> sessions;
  final String localDeviceId;
  final bool isDisconnecting;
  final bool compact;
  final VoidCallback? onDisconnectAll;

  @override
  State<VibeDeviceControlledStrip> createState() =>
      _VibeDeviceControlledStripState();
}

class _VibeDeviceControlledStripState extends State<VibeDeviceControlledStrip> {
  bool _expanded = false;

  @override
  Widget build(BuildContext context) {
    if (widget.sessions.isEmpty) return const SizedBox.shrink();
    final glass = VibeGlassTheme.of(context);
    final l10n = context.vibeL10n;
    final normalizedLocal = trimID(widget.localDeviceId);
    final singleSession =
        widget.sessions.length == 1 ? widget.sessions.first : null;
    final summaryText = singleSession != null
        ? '${l10n.deviceInUseSummary(1)} · ${singleSession.displayLabel(l10n)}'
        : l10n.deviceInUseSummary(widget.sessions.length);

    return Container(
      key: ValueKey('vibe-device-inuse-strip-${widget.deviceId}'),
      padding: EdgeInsets.symmetric(
        horizontal: widget.compact ? 11 : 12,
        vertical: widget.compact ? 9 : 8,
      ),
      decoration: BoxDecoration(
        color: glass.brandSoft,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: glass.brandOrbitStart.withAlpha(glass.isDark ? 105 : 75),
          width: 1,
        ),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          LayoutBuilder(
            builder: (context, constraints) {
              final isNarrow = constraints.maxWidth < 210;
              final disconnectBtn = widget.onDisconnectAll != null
                  ? VibeGlassDialogButton(
                      key: ValueKey(
                        'vibe-device-disconnect-all-${widget.deviceId}',
                      ),
                      label: widget.isDisconnecting
                          ? l10n.deviceDisconnectingLabel
                          : l10n.deviceDisconnectAllButton,
                      variant: VibeGlassButtonVariant.secondary,
                      minHeight: widget.compact ? 32 : 26,
                      horizontalPadding: widget.compact ? 8 : 10,
                      icon: widget.isDisconnecting
                          ? SizedBox(
                              width: 12,
                              height: 12,
                              child: CircularProgressIndicator(
                                strokeWidth: 1.8,
                                valueColor: AlwaysStoppedAnimation<Color>(
                                  glass.brandOrbitStart,
                                ),
                              ),
                            )
                          : Icon(
                              Icons.link_off_rounded,
                              size: 13.5,
                              color: glass.textPrimary,
                            ),
                      textStyle: const TextStyle(
                        fontSize: 11.5,
                        fontWeight: FontWeight.w600,
                      ),
                      onPressed: widget.isDisconnecting
                          ? null
                          : widget.onDisconnectAll,
                    )
                  : null;
              return Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    children: [
                      Icon(
                        Icons.cast_connected_rounded,
                        size: 15,
                        color: glass.amber,
                      ),
                      const SizedBox(width: 6),
                      Expanded(
                        child: Text(
                          l10n.deviceInUseBadge,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w700,
                            color: glass.amber,
                          ),
                        ),
                      ),
                      if (!isNarrow && disconnectBtn != null) ...[
                        const SizedBox(width: 8),
                        disconnectBtn,
                      ],
                    ],
                  ),
                  if (isNarrow && disconnectBtn != null) ...[
                    const SizedBox(height: 6),
                    SizedBox(width: double.infinity, child: disconnectBtn),
                  ],
                ],
              );
            },
          ),
          const SizedBox(height: 5),
          MouseRegion(
            cursor: SystemMouseCursors.click,
            child: GestureDetector(
              key: ValueKey('vibe-device-inuse-expand-${widget.deviceId}'),
              behavior: HitTestBehavior.opaque,
              onTap: () => setState(() => _expanded = !_expanded),
              child: Padding(
                padding: EdgeInsets.symmetric(vertical: widget.compact ? 3 : 2),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        summaryText,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 11.5,
                          color: glass.textSecondary,
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                    ),
                    const SizedBox(width: 4),
                    Icon(
                      _expanded
                          ? Icons.expand_less_rounded
                          : Icons.expand_more_rounded,
                      size: 16,
                      color: glass.textSecondary,
                    ),
                  ],
                ),
              ),
            ),
          ),
          if (_expanded) ...[
            const SizedBox(height: 6),
            Container(
              key: ValueKey('vibe-device-inuse-list-${widget.deviceId}'),
              padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 7),
              decoration: BoxDecoration(
                color: glass.isDark
                    ? const Color.fromRGBO(15, 23, 42, 0.45)
                    : const Color.fromRGBO(255, 255, 255, 0.72),
                borderRadius: BorderRadius.circular(9),
                border: Border.all(color: glass.divider, width: 0.8),
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  for (var i = 0; i < widget.sessions.length; i++) ...[
                    if (i > 0) const SizedBox(height: 5),
                    _buildControllerRow(
                      glass,
                      l10n,
                      widget.sessions[i],
                      isSelf: normalizedLocal.isNotEmpty &&
                          widget.sessions[i].peerId.isNotEmpty &&
                          trimID(widget.sessions[i].peerId) == normalizedLocal,
                    ),
                  ],
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildControllerRow(
    VibeGlassTheme glass,
    VibeStrings l10n,
    VibeRemoteSessionInfo session, {
    required bool isSelf,
  }) {
    final platformText = session.platform.trim();
    return Row(
      children: [
        Icon(
          vibeControllerPlatformIcon(platformText),
          size: 14,
          color: glass.brandOrbitStart,
        ),
        const SizedBox(width: 6),
        Expanded(
          child: Text(
            session.displayLabel(l10n),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w600,
              color: glass.textPrimary,
            ),
          ),
        ),
        if (isSelf) ...[
          const SizedBox(width: 6),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1.5),
            decoration: BoxDecoration(
              color: glass.mintSoft,
              borderRadius: BorderRadius.circular(999),
            ),
            child: Text(
              l10n.deviceInUseCurrentDeviceTag,
              style: TextStyle(
                fontSize: 10,
                fontWeight: FontWeight.w600,
                color: glass.mint,
              ),
            ),
          ),
        ],
        if (platformText.isNotEmpty) ...[
          const SizedBox(width: 6),
          Text(
            platformText,
            style: TextStyle(
              fontSize: 11,
              color: glass.textMuted,
            ),
          ),
        ],
      ],
    );
  }
}
