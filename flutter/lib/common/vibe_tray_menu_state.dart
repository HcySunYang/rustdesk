import 'package:flutter/foundation.dart';
import 'package:flutter_hbb/common/vibe_l10n/vibe_l10n.dart';
import 'package:flutter_hbb/desktop/pages/vibe_devices_controller.dart';
import 'package:flutter_hbb/models/state_model.dart';

/// Maximum number of online non-self devices pushed to the native macOS
/// menu bar status item.
const int kVibeTrayMaxOnlineDevices = 12;

/// One device entry pushed to the native macOS `NSStatusItem` quick-connect menu.
@immutable
class VibeTrayDeviceEntry {
  const VibeTrayDeviceEntry({
    required this.id,
    required this.title,
    required this.subtitle,
    required this.online,
    required this.isSelf,
  });

  final String id;
  final String title;
  final String subtitle;
  final bool online;
  final bool isSelf;

  Map<String, dynamic> toJson() => {
        'id': id,
        'title': title,
        'subtitle': subtitle,
        'online': online,
        'isSelf': isSelf,
      };

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is VibeTrayDeviceEntry &&
        other.id == id &&
        other.title == title &&
        other.subtitle == subtitle &&
        other.online == online &&
        other.isSelf == isSelf;
  }

  @override
  int get hashCode => Object.hash(id, title, subtitle, online, isSelf);
}

/// Immutable, value-equatable snapshot pushed to the native macOS
/// `NSStatusItem` via `vibeUpdateStatusBarMenu` only when values change.
@immutable
class VibeTrayMenuSnapshot {
  const VibeTrayMenuSnapshot({
    required this.allowIncoming,
    required this.svcStatus,
    required this.activeIncomingCount,
    required this.devices,
    required this.locale,
  });

  /// Builds a snapshot from workbench [VibeDeviceItem]s, filtering down to
  /// online non-self devices capped at [kVibeTrayMaxOnlineDevices].
  factory VibeTrayMenuSnapshot.fromDevices({
    required bool allowIncoming,
    required SvcStatus svcStatus,
    required int activeIncomingCount,
    required List<VibeDeviceItem> devices,
    required VibeLocale locale,
  }) {
    final normalizedCount = activeIncomingCount < 0 ? 0 : activeIncomingCount;
    final filtered = <VibeTrayDeviceEntry>[];
    for (final device in devices) {
      if (!device.online || device.isSelf) continue;
      if (device.id.trim().isEmpty) continue;
      filtered.add(
        VibeTrayDeviceEntry(
          id: device.id,
          title: device.displayTitle,
          subtitle: device.metadataLine,
          online: device.online,
          isSelf: device.isSelf,
        ),
      );
      if (filtered.length >= kVibeTrayMaxOnlineDevices) {
        break;
      }
    }
    return VibeTrayMenuSnapshot(
      allowIncoming: allowIncoming,
      svcStatus: svcStatus,
      activeIncomingCount: normalizedCount,
      devices: List.unmodifiable(filtered),
      locale: locale,
    );
  }

  final bool allowIncoming;
  final SvcStatus svcStatus;
  final int activeIncomingCount;
  final List<VibeTrayDeviceEntry> devices;
  final VibeLocale locale;

  String get svcStatusWireValue => switch (svcStatus) {
        SvcStatus.ready => 'ready',
        SvcStatus.connecting => 'connecting',
        SvcStatus.notReady => 'notReady',
      };

  Map<String, dynamic> toChannelPayload(VibeStrings l10n) {
    final svcStatusLabel = !allowIncoming
        ? l10n.traySvcIncomingOff
        : switch (svcStatus) {
            SvcStatus.ready => l10n.traySvcReady,
            SvcStatus.connecting => l10n.traySvcConnecting,
            SvcStatus.notReady => l10n.traySvcNotReady,
          };
    return {
      'allowIncoming': allowIncoming,
      'svcStatus': svcStatusWireValue,
      'activeIncomingCount': activeIncomingCount,
      'devices': devices.map((d) => d.toJson()).toList(growable: false),
      'labels': {
        'svcStatusLabel': svcStatusLabel,
        'onlineDevicesHeader': l10n.trayOnlineDevicesHeader,
        'moreActions': l10n.trayMoreActions,
        'noOnlineDevices': l10n.trayNoOnlineDevices,
        'actionDesktop': l10n.workbenchActionDesktop,
        'actionFileTransfer': l10n.workbenchActionFileTransfer,
        'actionTerminal': l10n.workbenchActionTerminal,
        'actionPortForward': l10n.workbenchActionPortForward,
        'allowIncoming': l10n.trayAllowIncoming,
        'activeSessions': l10n.trayActiveSessions(activeIncomingCount),
        'openWorkbench': l10n.trayOpenWorkbench,
        'checkUpdates': l10n.trayCheckUpdates,
        'quit': l10n.trayQuit,
        'tooltip': activeIncomingCount > 0
            ? l10n.trayTooltipActive(activeIncomingCount)
            : l10n.trayTooltipBase,
      },
    };
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is VibeTrayMenuSnapshot &&
        other.allowIncoming == allowIncoming &&
        other.svcStatus == svcStatus &&
        other.activeIncomingCount == activeIncomingCount &&
        other.locale == locale &&
        listEquals(other.devices, devices);
  }

  @override
  int get hashCode => Object.hash(
        allowIncoming,
        svcStatus,
        activeIncomingCount,
        locale,
        Object.hashAll(devices),
      );
}
