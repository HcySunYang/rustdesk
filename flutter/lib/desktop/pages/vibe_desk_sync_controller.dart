import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart' show ThemeMode;
import 'package:flutter/services.dart';
import 'package:flutter_hbb/common.dart';
import 'package:flutter_hbb/common/vibe_l10n/vibe_l10n.dart';
import 'package:flutter_hbb/desktop/pages/vibe_kvm_controller.dart';
import 'package:flutter_hbb/models/platform_model.dart';

/// Global event name pushed by `src/vibe_desk_sync/coordinator.rs`.
const String kVibeDeskSyncStateEventName = 'desk_sync_state';

/// macOS Carbon virtual keycodes mirroring `src/vibe_desk_sync/config.rs`.
const int kMacVkAnsiQ = 12;
const int kMacVkAnsiL = 37;
const int kMacVkAnsiM = 46;

const int kDefaultDeskSyncKeepAwakeLockMins = 30;
const int kDefaultDeskSyncKeepAwakeLunchMins = 120;
const int kMaxDeskSyncKeepAwakeMins = 480;
const int kMaxDeskSyncMeetingMins = 480;

enum VibeDeskSyncDirection {
  bidirectional,
  sendOnly,
  receiveOnly,
  off;

  static VibeDeskSyncDirection fromWire(String? raw) {
    return switch (raw?.trim().toLowerCase()) {
      'send_only' => VibeDeskSyncDirection.sendOnly,
      'receive_only' => VibeDeskSyncDirection.receiveOnly,
      'off' => VibeDeskSyncDirection.off,
      _ => VibeDeskSyncDirection.bidirectional,
    };
  }

  String get wireValue => switch (this) {
        VibeDeskSyncDirection.bidirectional => 'bidirectional',
        VibeDeskSyncDirection.sendOnly => 'send_only',
        VibeDeskSyncDirection.receiveOnly => 'receive_only',
        VibeDeskSyncDirection.off => 'off',
      };
}

enum VibeDeskSyncHotkeyError {
  reservedHardEscape,
  reservedSystemLock,
  missingModifier,
  duplicateSlot,
}

@immutable
class VibeDeskSyncHotkey {
  const VibeDeskSyncHotkey({
    required this.keycode,
    this.control = false,
    this.option = false,
    this.command = false,
    this.shift = false,
  });

  static const VibeDeskSyncHotkey defaultLockDesk = VibeDeskSyncHotkey(
    keycode: kMacVkAnsiL,
    control: true,
    option: true,
  );

  static const VibeDeskSyncHotkey defaultMeetingMode = VibeDeskSyncHotkey(
    keycode: kMacVkAnsiM,
    control: true,
    option: true,
  );

  factory VibeDeskSyncHotkey.fromJson(Map<String, dynamic> json) {
    return VibeDeskSyncHotkey(
      keycode: (json['keycode'] as num?)?.toInt() ?? 0,
      control: json['control'] == true,
      option: json['option'] == true,
      command: json['command'] == true,
      shift: json['shift'] == true,
    );
  }

  final int keycode;
  final bool control;
  final bool option;
  final bool command;
  final bool shift;

  List<String> get keycapTokens {
    final tokens = <String>[];
    if (control) tokens.add('Ctrl');
    if (option) tokens.add('Opt');
    if (command) tokens.add('Cmd');
    if (shift) tokens.add('Shift');
    tokens.add(vibeKvmMacKeyCodeLabel(keycode));
    return tokens;
  }

  String get compactLabel {
    final buf = StringBuffer();
    if (control) buf.write('⌃');
    if (option) buf.write('⌥');
    if (command) buf.write('⌘');
    if (shift) buf.write('⇧');
    buf.write(vibeKvmMacKeyCodeCompactLabel(keycode));
    return buf.toString();
  }

  Map<String, dynamic> toJson() => {
        'keycode': keycode,
        'control': control,
        'option': option,
        'command': command,
        'shift': shift,
      };

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is VibeDeskSyncHotkey &&
        other.keycode == keycode &&
        other.control == control &&
        other.option == option &&
        other.command == command &&
        other.shift == shift;
  }

  @override
  int get hashCode => Object.hash(keycode, control, option, command, shift);
}

/// Validates a Desk Sync global hotkey candidate against macOS & VibeRemote
/// reserved shortcuts, mirroring `DeskSyncHotkeyConfig::validate()` in Rust.
VibeDeskSyncHotkeyError? validateVibeDeskSyncHotkey(
  VibeDeskSyncHotkey candidate, {
  VibeDeskSyncHotkey? otherSlot,
}) {
  if (candidate.keycode == kMacVkEscape) {
    final isHardEscape =
        candidate.control && candidate.option && candidate.command;
    final isBareEsc = !candidate.control &&
        !candidate.option &&
        !candidate.command &&
        !candidate.shift;
    if (isHardEscape || isBareEsc) {
      return VibeDeskSyncHotkeyError.reservedHardEscape;
    }
  }
  if (candidate.keycode == kMacVkAnsiQ &&
      candidate.control &&
      candidate.command &&
      !candidate.option &&
      !candidate.shift) {
    return VibeDeskSyncHotkeyError.reservedSystemLock;
  }
  if (!candidate.control && !candidate.option && !candidate.command) {
    return VibeDeskSyncHotkeyError.missingModifier;
  }
  if (otherSlot != null && candidate == otherSlot) {
    return VibeDeskSyncHotkeyError.duplicateSlot;
  }
  return null;
}

/// Resolves localized bilingual error copy for a [VibeDeskSyncHotkeyError].
String formatVibeDeskSyncHotkeyError(
  VibeStrings l10n,
  VibeDeskSyncHotkeyError error,
) {
  return switch (error) {
    VibeDeskSyncHotkeyError.reservedHardEscape =>
      l10n.deskSyncHotkeyErrHardEscape,
    VibeDeskSyncHotkeyError.reservedSystemLock =>
      l10n.deskSyncHotkeyErrSystemLock,
    VibeDeskSyncHotkeyError.missingModifier =>
      l10n.deskSyncHotkeyErrMissingModifier,
    VibeDeskSyncHotkeyError.duplicateSlot => l10n.deskSyncHotkeyErrDuplicateSlot,
  };
}

/// Resolves macOS Carbon keycode from a Flutter [KeyEvent] using the shared
/// KVM keycode tables.
int? vibeDeskSyncKeyCodeFromEvent(KeyEvent event) {
  return vibeKvmMacKeyCodeFromEvent(event) ??
      vibeKvmLogicalKeyToMacKeyCode(event.logicalKey);
}

@immutable
class VibeDeskSyncConfig {
  const VibeDeskSyncConfig({
    this.enabled = true,
    this.direction = VibeDeskSyncDirection.bidirectional,
    this.syncLock = true,
    this.muteOnLock = true,
    this.turnOffPrivacyOnLock = true,
    this.syncWakeOnUnlock = true,
    this.keepAwakeLockMins = kDefaultDeskSyncKeepAwakeLockMins,
    this.keepAwakeLunchMins = kDefaultDeskSyncKeepAwakeLunchMins,
    this.meetingDefaultMins = 0,
    this.followSystemDnd = true,
    this.hotkeyLockDesk = VibeDeskSyncHotkey.defaultLockDesk,
    this.hotkeyMeetingMode = VibeDeskSyncHotkey.defaultMeetingMode,
    this.wolEnabled = false,
  });

  factory VibeDeskSyncConfig.fromJson(Map<String, dynamic> json) {
    VibeDeskSyncHotkey? parseHotkey(
      String key,
      VibeDeskSyncHotkey? fallback,
    ) {
      if (!json.containsKey(key)) return fallback;
      final raw = json[key];
      if (raw == null) return null;
      if (raw is Map) {
        return VibeDeskSyncHotkey.fromJson(Map<String, dynamic>.from(raw));
      }
      return fallback;
    }

    return VibeDeskSyncConfig(
      enabled: json['enabled'] is bool ? json['enabled'] as bool : true,
      direction: VibeDeskSyncDirection.fromWire(json['direction']?.toString()),
      syncLock: json['sync_lock'] is bool ? json['sync_lock'] as bool : true,
      muteOnLock:
          json['mute_on_lock'] is bool ? json['mute_on_lock'] as bool : true,
      turnOffPrivacyOnLock: json['turn_off_privacy_on_lock'] is bool
          ? json['turn_off_privacy_on_lock'] as bool
          : true,
      syncWakeOnUnlock: json['sync_wake_on_unlock'] is bool
          ? json['sync_wake_on_unlock'] as bool
          : true,
      keepAwakeLockMins: (json['keep_awake_lock_mins'] as num?)?.toInt() ??
          kDefaultDeskSyncKeepAwakeLockMins,
      keepAwakeLunchMins: (json['keep_awake_lunch_mins'] as num?)?.toInt() ??
          kDefaultDeskSyncKeepAwakeLunchMins,
      meetingDefaultMins: (json['meeting_default_mins'] as num?)?.toInt() ?? 0,
      followSystemDnd: json['follow_system_dnd'] is bool
          ? json['follow_system_dnd'] as bool
          : true,
      hotkeyLockDesk: parseHotkey(
        'hotkey_lock_desk',
        VibeDeskSyncHotkey.defaultLockDesk,
      ),
      hotkeyMeetingMode: parseHotkey(
        'hotkey_meeting_mode',
        VibeDeskSyncHotkey.defaultMeetingMode,
      ),
      wolEnabled: json['wol_enabled'] == true,
    ).sanitized();
  }

  final bool enabled;
  final VibeDeskSyncDirection direction;
  final bool syncLock;
  final bool muteOnLock;
  final bool turnOffPrivacyOnLock;
  final bool syncWakeOnUnlock;
  final int keepAwakeLockMins;
  final int keepAwakeLunchMins;
  final int meetingDefaultMins;
  final bool followSystemDnd;
  final VibeDeskSyncHotkey? hotkeyLockDesk;
  final VibeDeskSyncHotkey? hotkeyMeetingMode;
  final bool wolEnabled;

  VibeDeskSyncConfig sanitized() {
    var cleanLock = hotkeyLockDesk;
    if (cleanLock != null && validateVibeDeskSyncHotkey(cleanLock) != null) {
      cleanLock = null;
    }
    var cleanMeeting = hotkeyMeetingMode;
    if (cleanMeeting != null &&
        validateVibeDeskSyncHotkey(cleanMeeting, otherSlot: cleanLock) !=
            null) {
      cleanMeeting = null;
    }
    return VibeDeskSyncConfig(
      enabled: enabled,
      direction: direction,
      syncLock: syncLock,
      muteOnLock: muteOnLock,
      turnOffPrivacyOnLock: turnOffPrivacyOnLock,
      syncWakeOnUnlock: syncWakeOnUnlock,
      keepAwakeLockMins: keepAwakeLockMins.clamp(0, kMaxDeskSyncKeepAwakeMins),
      keepAwakeLunchMins:
          keepAwakeLunchMins.clamp(0, kMaxDeskSyncKeepAwakeMins),
      meetingDefaultMins: meetingDefaultMins.clamp(0, kMaxDeskSyncMeetingMins),
      followSystemDnd: followSystemDnd,
      hotkeyLockDesk: cleanLock,
      hotkeyMeetingMode: cleanMeeting,
      wolEnabled: wolEnabled,
    );
  }

  VibeDeskSyncConfig copyWith({
    bool? enabled,
    VibeDeskSyncDirection? direction,
    bool? syncLock,
    bool? muteOnLock,
    bool? turnOffPrivacyOnLock,
    bool? syncWakeOnUnlock,
    int? keepAwakeLockMins,
    int? keepAwakeLunchMins,
    int? meetingDefaultMins,
    bool? followSystemDnd,
    VibeDeskSyncHotkey? hotkeyLockDesk,
    bool clearHotkeyLockDesk = false,
    VibeDeskSyncHotkey? hotkeyMeetingMode,
    bool clearHotkeyMeetingMode = false,
    bool? wolEnabled,
  }) {
    return VibeDeskSyncConfig(
      enabled: enabled ?? this.enabled,
      direction: direction ?? this.direction,
      syncLock: syncLock ?? this.syncLock,
      muteOnLock: muteOnLock ?? this.muteOnLock,
      turnOffPrivacyOnLock: turnOffPrivacyOnLock ?? this.turnOffPrivacyOnLock,
      syncWakeOnUnlock: syncWakeOnUnlock ?? this.syncWakeOnUnlock,
      keepAwakeLockMins: keepAwakeLockMins ?? this.keepAwakeLockMins,
      keepAwakeLunchMins: keepAwakeLunchMins ?? this.keepAwakeLunchMins,
      meetingDefaultMins: meetingDefaultMins ?? this.meetingDefaultMins,
      followSystemDnd: followSystemDnd ?? this.followSystemDnd,
      hotkeyLockDesk:
          clearHotkeyLockDesk ? null : (hotkeyLockDesk ?? this.hotkeyLockDesk),
      hotkeyMeetingMode: clearHotkeyMeetingMode
          ? null
          : (hotkeyMeetingMode ?? this.hotkeyMeetingMode),
      wolEnabled: wolEnabled ?? this.wolEnabled,
    );
  }

  Map<String, dynamic> toJson() => {
        'enabled': enabled,
        'direction': direction.wireValue,
        'sync_lock': syncLock,
        'mute_on_lock': muteOnLock,
        'turn_off_privacy_on_lock': turnOffPrivacyOnLock,
        'sync_wake_on_unlock': syncWakeOnUnlock,
        'keep_awake_lock_mins': keepAwakeLockMins,
        'keep_awake_lunch_mins': keepAwakeLunchMins,
        'meeting_default_mins': meetingDefaultMins,
        'follow_system_dnd': followSystemDnd,
        'hotkey_lock_desk': hotkeyLockDesk?.toJson(),
        'hotkey_meeting_mode': hotkeyMeetingMode?.toJson(),
        'wol_enabled': wolEnabled,
      };

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is VibeDeskSyncConfig &&
        other.enabled == enabled &&
        other.direction == direction &&
        other.syncLock == syncLock &&
        other.muteOnLock == muteOnLock &&
        other.turnOffPrivacyOnLock == turnOffPrivacyOnLock &&
        other.syncWakeOnUnlock == syncWakeOnUnlock &&
        other.keepAwakeLockMins == keepAwakeLockMins &&
        other.keepAwakeLunchMins == keepAwakeLunchMins &&
        other.meetingDefaultMins == meetingDefaultMins &&
        other.followSystemDnd == followSystemDnd &&
        other.hotkeyLockDesk == hotkeyLockDesk &&
        other.hotkeyMeetingMode == hotkeyMeetingMode &&
        other.wolEnabled == wolEnabled;
  }

  @override
  int get hashCode => Object.hash(
        enabled,
        direction,
        syncLock,
        muteOnLock,
        turnOffPrivacyOnLock,
        syncWakeOnUnlock,
        keepAwakeLockMins,
        keepAwakeLunchMins,
        meetingDefaultMins,
        followSystemDnd,
        hotkeyLockDesk,
        hotkeyMeetingMode,
        wolEnabled,
      );
}

@immutable
class VibeDeskSyncEventSummary {
  const VibeDeskSyncEventSummary({
    required this.code,
    required this.timestampMs,
    this.peerName,
    this.resultCode,
    this.durationSecs,
  });

  factory VibeDeskSyncEventSummary.fromJson(Map<String, dynamic> json) {
    final rawPeer = json['peer_name']?.toString().trim();
    final rawResult = json['result_code']?.toString().trim();
    final rawDuration = (json['duration_secs'] as num?)?.toInt();
    return VibeDeskSyncEventSummary(
      code: json['code']?.toString().trim() ?? '',
      timestampMs: (json['timestamp_ms'] as num?)?.toInt() ?? 0,
      peerName: (rawPeer != null && rawPeer.isNotEmpty) ? rawPeer : null,
      resultCode: (rawResult != null && rawResult.isNotEmpty) ? rawResult : null,
      durationSecs: (rawDuration != null && rawDuration > 0) ? rawDuration : null,
    );
  }

  final String code;
  final int timestampMs;
  final String? peerName;
  final String? resultCode;
  final int? durationSecs;

  String get dedupKey => '$timestampMs|$code|${resultCode ?? ''}';

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is VibeDeskSyncEventSummary &&
        other.code == code &&
        other.timestampMs == timestampMs &&
        other.peerName == peerName &&
        other.resultCode == resultCode &&
        other.durationSecs == durationSecs;
  }

  @override
  int get hashCode =>
      Object.hash(code, timestampMs, peerName, resultCode, durationSecs);
}

@immutable
class VibeDeskSyncState {
  const VibeDeskSyncState({
    this.enabled = true,
    this.direction = VibeDeskSyncDirection.bidirectional,
    this.config = const VibeDeskSyncConfig(),
    this.peerConnected = false,
    this.peerName = '',
    this.peerSupportsDeskSync = false,
    this.peerDndReady = false,
    this.peerCapabilityFlags = 0,
    this.peerMeetingActive = false,
    this.peerDndActive = false,
    this.localShortcutsOnReady = false,
    this.localShortcutsOffReady = false,
    this.localScreenLocked = false,
    this.meetingActive = false,
    this.meetingRemainingSecs = 0,
    this.dndActive = false,
    this.audioMutedOwners = 0,
    this.keepAwakeActive = false,
    this.keepAwakeRemainingSecs = 0,
    this.lastEventSummary,
  });

  factory VibeDeskSyncState.fromJson(Map<String, dynamic> json) {
    final rawConfig = json['config'];
    final config = rawConfig is Map
        ? VibeDeskSyncConfig.fromJson(Map<String, dynamic>.from(rawConfig))
        : const VibeDeskSyncConfig();
    final rawSummary = json['last_event_summary'];
    final summary = rawSummary is Map
        ? VibeDeskSyncEventSummary.fromJson(
            Map<String, dynamic>.from(rawSummary),
          )
        : null;
    final enabled = json['enabled'] is bool
        ? json['enabled'] as bool
        : config.enabled;
    final direction = json.containsKey('direction')
        ? VibeDeskSyncDirection.fromWire(json['direction']?.toString())
        : config.direction;
    return VibeDeskSyncState(
      enabled: enabled,
      direction: direction,
      config: config,
      peerConnected: json['peer_connected'] == true,
      peerName: json['peer_name']?.toString().trim() ?? '',
      peerSupportsDeskSync: json['peer_supports_desk_sync'] == true,
      peerDndReady: json['peer_dnd_ready'] == true,
      peerCapabilityFlags:
          (json['peer_capability_flags'] as num?)?.toInt() ?? 0,
      peerMeetingActive: json['peer_meeting_active'] == true,
      peerDndActive: json['peer_dnd_active'] == true,
      localShortcutsOnReady: json['local_shortcuts_on_ready'] == true,
      localShortcutsOffReady: json['local_shortcuts_off_ready'] == true,
      localScreenLocked: json['local_screen_locked'] == true,
      meetingActive: json['meeting_active'] == true,
      meetingRemainingSecs:
          ((json['meeting_remaining_secs'] as num?)?.toInt() ?? 0).clamp(0, 86400),
      dndActive: json['dnd_active'] == true,
      audioMutedOwners: (json['audio_muted_owners'] as num?)?.toInt() ?? 0,
      keepAwakeActive: json['keep_awake_active'] == true,
      keepAwakeRemainingSecs:
          ((json['keep_awake_remaining_secs'] as num?)?.toInt() ?? 0)
              .clamp(0, 86400),
      lastEventSummary:
          (summary != null && summary.code.isNotEmpty) ? summary : null,
    );
  }

  final bool enabled;
  final VibeDeskSyncDirection direction;
  final VibeDeskSyncConfig config;
  final bool peerConnected;
  final String peerName;
  final bool peerSupportsDeskSync;
  final bool peerDndReady;
  final int peerCapabilityFlags;
  final bool peerMeetingActive;
  final bool peerDndActive;
  final bool localShortcutsOnReady;
  final bool localShortcutsOffReady;
  final bool localScreenLocked;
  final bool meetingActive;
  final int meetingRemainingSecs;
  final bool dndActive;
  final int audioMutedOwners;
  final bool keepAwakeActive;
  final int keepAwakeRemainingSecs;
  final VibeDeskSyncEventSummary? lastEventSummary;

  bool get localShortcutsReady =>
      localShortcutsOnReady && localShortcutsOffReady;

  String get effectivePeerName =>
      peerName.trim().isNotEmpty ? peerName.trim() : 'Mac';

  VibeDeskSyncState copyWith({
    bool? enabled,
    VibeDeskSyncDirection? direction,
    VibeDeskSyncConfig? config,
    bool? peerConnected,
    String? peerName,
    bool? peerSupportsDeskSync,
    bool? peerDndReady,
    int? peerCapabilityFlags,
    bool? peerMeetingActive,
    bool? peerDndActive,
    bool? localShortcutsOnReady,
    bool? localShortcutsOffReady,
    bool? localScreenLocked,
    bool? meetingActive,
    int? meetingRemainingSecs,
    bool? dndActive,
    int? audioMutedOwners,
    bool? keepAwakeActive,
    int? keepAwakeRemainingSecs,
    VibeDeskSyncEventSummary? lastEventSummary,
  }) {
    return VibeDeskSyncState(
      enabled: enabled ?? this.enabled,
      direction: direction ?? this.direction,
      config: config ?? this.config,
      peerConnected: peerConnected ?? this.peerConnected,
      peerName: peerName ?? this.peerName,
      peerSupportsDeskSync: peerSupportsDeskSync ?? this.peerSupportsDeskSync,
      peerDndReady: peerDndReady ?? this.peerDndReady,
      peerCapabilityFlags: peerCapabilityFlags ?? this.peerCapabilityFlags,
      peerMeetingActive: peerMeetingActive ?? this.peerMeetingActive,
      peerDndActive: peerDndActive ?? this.peerDndActive,
      localShortcutsOnReady:
          localShortcutsOnReady ?? this.localShortcutsOnReady,
      localShortcutsOffReady:
          localShortcutsOffReady ?? this.localShortcutsOffReady,
      localScreenLocked: localScreenLocked ?? this.localScreenLocked,
      meetingActive: meetingActive ?? this.meetingActive,
      meetingRemainingSecs: meetingRemainingSecs ?? this.meetingRemainingSecs,
      dndActive: dndActive ?? this.dndActive,
      audioMutedOwners: audioMutedOwners ?? this.audioMutedOwners,
      keepAwakeActive: keepAwakeActive ?? this.keepAwakeActive,
      keepAwakeRemainingSecs:
          keepAwakeRemainingSecs ?? this.keepAwakeRemainingSecs,
      lastEventSummary: lastEventSummary ?? this.lastEventSummary,
    );
  }
}

@immutable
class VibeDeskSyncCapsuleSpec {
  const VibeDeskSyncCapsuleSpec({
    required this.text,
    required this.tone,
    this.durationMs = 1600,
  });

  /// Visual tone: `'orbit'`, `'success'`, `'warning'`, or `'info'`.
  final String text;
  final String tone;
  final int durationMs;

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is VibeDeskSyncCapsuleSpec &&
        other.text == text &&
        other.tone == tone &&
        other.durationMs == durationMs;
  }

  @override
  int get hashCode => Object.hash(text, tone, durationMs);
}

String _formatCompactDurationBadge(int? secs) {
  if (secs == null || secs <= 0) return '';
  final mins = (secs + 59) ~/ 60;
  return '${mins}m';
}

/// Pure mapper translating `DeskSyncStateSnapshot.last_event_summary` into a
/// bilingual top-center toast capsule specification (`ui-ux-spec.md §3.4`).
VibeDeskSyncCapsuleSpec? formatDeskSyncCapsule(
  VibeStrings l10n,
  VibeDeskSyncState state,
) {
  final summary = state.lastEventSummary;
  if (summary == null || summary.code.isEmpty) return null;

  final peerLabel = (summary.peerName?.trim().isNotEmpty ?? false)
      ? summary.peerName!.trim()
      : state.effectivePeerName;
  final isLegacyPeer = state.peerConnected && !state.peerSupportsDeskSync;
  final durationLabel = _formatCompactDurationBadge(
    summary.durationSecs ??
        (state.meetingRemainingSecs > 0 ? state.meetingRemainingSecs : null),
  );
  final resultCode = summary.resultCode?.trim().toLowerCase() ?? '';

  switch (summary.code) {
    case 'lock_desk_sending':
      if (isLegacyPeer) {
        return VibeDeskSyncCapsuleSpec(
          text: l10n.deskSyncCapsuleLegacyPeerLocalOnly,
          tone: 'info',
          durationMs: 2400,
        );
      }
      return VibeDeskSyncCapsuleSpec(
        text: l10n.deskSyncCapsuleLockSendingDual,
        tone: 'orbit',
        durationMs: 1600,
      );
    case 'lock_desk_synced':
      if (isLegacyPeer) {
        return VibeDeskSyncCapsuleSpec(
          text: l10n.deskSyncCapsuleLegacyPeerLocalOnly,
          tone: 'info',
          durationMs: 2400,
        );
      }
      return VibeDeskSyncCapsuleSpec(
        text: l10n.deskSyncCapsuleLockSyncedDual,
        tone: 'orbit',
        durationMs: 1600,
      );
    case 'lock_desk_local':
      if (isLegacyPeer) {
        return VibeDeskSyncCapsuleSpec(
          text: l10n.deskSyncCapsuleLegacyPeerLocalOnly,
          tone: 'info',
          durationMs: 2400,
        );
      }
      return VibeDeskSyncCapsuleSpec(
        text: l10n.deskSyncCapsuleLockLocal,
        tone: 'orbit',
        durationMs: 1600,
      );
    case 'lunch_break_sending':
      if (isLegacyPeer) {
        return VibeDeskSyncCapsuleSpec(
          text: l10n.deskSyncCapsuleLegacyPeerLocalOnly,
          tone: 'info',
          durationMs: 2400,
        );
      }
      return VibeDeskSyncCapsuleSpec(
        text: l10n.deskSyncCapsuleLunchSendingDual,
        tone: 'orbit',
        durationMs: 1600,
      );
    case 'lunch_break_synced':
      if (isLegacyPeer) {
        return VibeDeskSyncCapsuleSpec(
          text: l10n.deskSyncCapsuleLegacyPeerLocalOnly,
          tone: 'info',
          durationMs: 2400,
        );
      }
      return VibeDeskSyncCapsuleSpec(
        text: l10n.deskSyncCapsuleLunchSyncedDual,
        tone: 'orbit',
        durationMs: 1600,
      );
    case 'lunch_break_local':
      if (isLegacyPeer) {
        return VibeDeskSyncCapsuleSpec(
          text: l10n.deskSyncCapsuleLegacyPeerLocalOnly,
          tone: 'info',
          durationMs: 2400,
        );
      }
      return VibeDeskSyncCapsuleSpec(
        text: l10n.deskSyncCapsuleLunchLocal,
        tone: 'orbit',
        durationMs: 1600,
      );
    case 'wake_ready_sent':
      if (isLegacyPeer) {
        return VibeDeskSyncCapsuleSpec(
          text: l10n.deskSyncCapsuleLegacyPeerLocalOnly,
          tone: 'info',
          durationMs: 2400,
        );
      }
      return VibeDeskSyncCapsuleSpec(
        text: l10n.deskSyncCapsuleWakeSent(peerLabel),
        tone: 'success',
        durationMs: 1600,
      );
    case 'remote_wake_ready_received':
      return VibeDeskSyncCapsuleSpec(
        text: l10n.deskSyncCapsuleWakeReceived,
        tone: 'success',
        durationMs: 1600,
      );
    case 'wol_sent':
      return VibeDeskSyncCapsuleSpec(
        text: l10n.deskSyncCapsuleWolSent(peerLabel),
        tone: 'success',
        durationMs: 2000,
      );
    case 'meeting_on_synced':
      if (isLegacyPeer) {
        return VibeDeskSyncCapsuleSpec(
          text: l10n.deskSyncCapsuleLegacyPeerLocalOnly,
          tone: 'info',
          durationMs: 2400,
        );
      }
      continue _meetingOnSyncedResolved;
    _meetingOnSyncedResolved:
    case 'remote_meeting_on_received':
      if (resultCode == 'dnd_shortcut_missing') {
        if (!state.localShortcutsReady) {
          return VibeDeskSyncCapsuleSpec(
            text: l10n.deskSyncCapsuleMeetingOnLocalNoDnd,
            tone: 'warning',
            durationMs: 2400,
          );
        }
        return VibeDeskSyncCapsuleSpec(
          text: l10n.deskSyncCapsuleMeetingOnPeerNoDnd,
          tone: 'warning',
          durationMs: 2400,
        );
      }
      if (!state.localShortcutsReady) {
        return VibeDeskSyncCapsuleSpec(
          text: l10n.deskSyncCapsuleMeetingOnLocalNoDnd,
          tone: 'warning',
          durationMs: 2400,
        );
      }
      if (state.peerConnected && !state.peerDndReady) {
        return VibeDeskSyncCapsuleSpec(
          text: l10n.deskSyncCapsuleMeetingOnPeerNoDnd,
          tone: 'warning',
          durationMs: 2400,
        );
      }
      return VibeDeskSyncCapsuleSpec(
        text: l10n.deskSyncCapsuleMeetingOnDual(durationLabel),
        tone: 'orbit',
        durationMs: 1600,
      );
    case 'meeting_on_local':
      if (isLegacyPeer) {
        return VibeDeskSyncCapsuleSpec(
          text: l10n.deskSyncCapsuleLegacyPeerLocalOnly,
          tone: 'info',
          durationMs: 2400,
        );
      }
      if (resultCode == 'dnd_shortcut_missing' || !state.localShortcutsReady) {
        return VibeDeskSyncCapsuleSpec(
          text: l10n.deskSyncCapsuleMeetingOnLocalNoDnd,
          tone: 'warning',
          durationMs: 2400,
        );
      }
      return VibeDeskSyncCapsuleSpec(
        text: l10n.deskSyncCapsuleMeetingOnLocal(durationLabel),
        tone: 'orbit',
        durationMs: 1600,
      );
    case 'meeting_off_synced':
      if (isLegacyPeer) {
        return VibeDeskSyncCapsuleSpec(
          text: l10n.deskSyncCapsuleLegacyPeerLocalOnly,
          tone: 'info',
          durationMs: 2400,
        );
      }
      return VibeDeskSyncCapsuleSpec(
        text: l10n.deskSyncCapsuleMeetingOffDual,
        tone: 'success',
        durationMs: 1600,
      );
    case 'remote_meeting_off_received':
      return VibeDeskSyncCapsuleSpec(
        text: l10n.deskSyncCapsuleMeetingOffDual,
        tone: 'success',
        durationMs: 1600,
      );
    case 'meeting_off_local':
      return VibeDeskSyncCapsuleSpec(
        text: l10n.deskSyncCapsuleMeetingOffLocal,
        tone: 'success',
        durationMs: 1600,
      );
    case 'meeting_auto_ended':
    case 'meeting_auto_ended_synced':
    case 'meeting_auto_ended_local':
    case 'meeting_auto_ended_safety_net':
      return VibeDeskSyncCapsuleSpec(
        text: l10n.deskSyncCapsuleMeetingAutoEnded,
        tone: 'success',
        durationMs: 1800,
      );
    case 'peer_dnd_shortcut_missing':
      return VibeDeskSyncCapsuleSpec(
        text: l10n.deskSyncCapsuleMeetingOnPeerNoDnd,
        tone: 'warning',
        durationMs: 2400,
      );
    case 'focus_on_synced':
      if (isLegacyPeer) {
        return VibeDeskSyncCapsuleSpec(
          text: l10n.deskSyncCapsuleLegacyPeerLocalOnly,
          tone: 'info',
          durationMs: 2400,
        );
      }
      continue _focusOnSyncedResolved;
    _focusOnSyncedResolved:
    case 'remote_focus_on_received':
      if (resultCode == 'dnd_shortcut_missing') {
        return VibeDeskSyncCapsuleSpec(
          text: state.localShortcutsReady
              ? l10n.deskSyncCapsuleMeetingOnPeerNoDnd
              : l10n.deskSyncCapsuleMeetingOnLocalNoDnd,
          tone: 'warning',
          durationMs: 2400,
        );
      }
      return VibeDeskSyncCapsuleSpec(
        text: l10n.deskSyncCapsuleFocusOnDual,
        tone: 'orbit',
        durationMs: 1600,
      );
    case 'focus_on_triggered':
      if (resultCode == 'dnd_shortcut_missing') {
        return VibeDeskSyncCapsuleSpec(
          text: l10n.deskSyncCapsuleMeetingOnLocalNoDnd,
          tone: 'warning',
          durationMs: 2400,
        );
      }
      return VibeDeskSyncCapsuleSpec(
        text: l10n.deskSyncCapsuleFocusOnLocal,
        tone: 'orbit',
        durationMs: 1600,
      );
    case 'focus_off_synced':
      if (isLegacyPeer) {
        return VibeDeskSyncCapsuleSpec(
          text: l10n.deskSyncCapsuleLegacyPeerLocalOnly,
          tone: 'info',
          durationMs: 2400,
        );
      }
      return VibeDeskSyncCapsuleSpec(
        text: l10n.deskSyncCapsuleFocusOffDual,
        tone: 'success',
        durationMs: 1600,
      );
    case 'remote_focus_off_received':
      return VibeDeskSyncCapsuleSpec(
        text: l10n.deskSyncCapsuleFocusOffDual,
        tone: 'success',
        durationMs: 1600,
      );
    case 'focus_off_triggered':
      return VibeDeskSyncCapsuleSpec(
        text: l10n.deskSyncCapsuleFocusOffLocal,
        tone: 'success',
        durationMs: 1600,
      );
    default:
      return null;
  }
}

/// Injectable platform bridge so [VibeDeskSyncController] is 100% unit-testable
/// without native FFI or AppKit MethodChannels.
abstract interface class VibeDeskSyncBridge {
  bool get isSupported;
  Future<String> getStateJson();
  Future<void> updateConfigJson(String json);
  Future<void> triggerJson(String json);
  Future<void> checkShortcuts();
  Future<void> installShortcutFallback(String kind);
  void registerStateListener(void Function(Map<String, dynamic> evt) onEvent);
  void unregisterStateListener();
  Future<void> updateNativeStatusBar(Map<String, dynamic> payload);
  Future<void> updateNativeHotkeys(Map<String, dynamic> payload);
  Future<void> setKvmHotkeysSuspended(bool suspended);
  Future<void> showNativeToastCapsule(Map<String, dynamic> payload);
  Future<bool> openBundledShortcut(String kind);
}

/// Production bridge using existing `bind.mainGetCommon` / `bind.mainSetCommon`
/// / `platformFFI.registerEventHandler` and the macOS `viberemote/host`
/// `MethodChannel` (zero new FRB exports).
class RustVibeDeskSyncBridge implements VibeDeskSyncBridge {
  RustVibeDeskSyncBridge({String listenerKey = 'vibe_desk_sync_controller'})
      : _listenerKey = listenerKey;

  static const MethodChannel _macHostChannel = MethodChannel('viberemote/host');

  final String _listenerKey;

  @override
  bool get isSupported => isMacOS && !isWeb;

  @override
  Future<String> getStateJson() async {
    if (!isSupported) return '{}';
    try {
      return await bind.mainGetCommon(key: 'desk_sync_get_state');
    } catch (_) {
      return '{}';
    }
  }

  @override
  Future<void> updateConfigJson(String json) async {
    if (!isSupported) return;
    try {
      await bind.mainSetCommon(key: 'desk_sync_update_config', value: json);
    } catch (_) {}
  }

  @override
  Future<void> triggerJson(String json) async {
    if (!isSupported) return;
    try {
      await bind.mainSetCommon(key: 'desk_sync_trigger', value: json);
    } catch (_) {}
  }

  @override
  Future<void> checkShortcuts() async {
    if (!isSupported) return;
    try {
      await bind.mainSetCommon(key: 'desk_sync_check_shortcuts', value: '');
    } catch (_) {}
  }

  @override
  Future<void> installShortcutFallback(String kind) async {
    if (!isSupported) return;
    try {
      await bind.mainSetCommon(key: 'desk_sync_install_shortcut', value: kind);
    } catch (_) {}
  }

  @override
  void registerStateListener(void Function(Map<String, dynamic> evt) onEvent) {
    if (!isSupported) return;
    try {
      platformFFI.registerEventHandler(
        kVibeDeskSyncStateEventName,
        _listenerKey,
        (evt) async => onEvent(evt),
        replace: true,
      );
    } catch (_) {}
  }

  @override
  void unregisterStateListener() {
    if (!isSupported) return;
    try {
      platformFFI.unregisterEventHandler(
        kVibeDeskSyncStateEventName,
        _listenerKey,
      );
    } catch (_) {}
  }

  @override
  Future<void> updateNativeStatusBar(Map<String, dynamic> payload) async {
    if (!isSupported) return;
    try {
      await _macHostChannel.invokeMethod<dynamic>(
        'deskSyncUpdateStatusBar',
        payload,
      );
    } catch (_) {}
  }

  @override
  Future<void> updateNativeHotkeys(Map<String, dynamic> payload) async {
    if (!isSupported) return;
    try {
      await _macHostChannel.invokeMethod<dynamic>(
        'deskSyncUpdateHotkeys',
        payload,
      );
    } catch (_) {}
  }

  @override
  Future<void> setKvmHotkeysSuspended(bool suspended) async {
    if (!isSupported) return;
    try {
      await bind.mainSetCommon(
        key: 'desk_sync_suspend_hotkeys',
        value: suspended ? '1' : '0',
      );
    } catch (_) {}
  }

  @override
  Future<void> showNativeToastCapsule(Map<String, dynamic> payload) async {
    if (!isSupported) return;
    try {
      await _macHostChannel.invokeMethod<dynamic>(
        'deskSyncShowToastCapsule',
        payload,
      );
    } catch (_) {}
  }

  @override
  Future<bool> openBundledShortcut(String kind) async {
    if (!isSupported) return false;
    try {
      final opened = await _macHostChannel.invokeMethod<dynamic>(
        'deskSyncOpenBundledShortcut',
        {'kind': kind},
      );
      return opened == true;
    } catch (_) {
      return false;
    }
  }
}

/// Live state controller for cross-Mac Desk Sync (Phase 1M · Task D4).
class VibeDeskSyncController extends ChangeNotifier {
  VibeDeskSyncController({
    VibeDeskSyncBridge? bridge,
    bool Function()? isDarkThemeProvider,
  })  : _bridge = bridge ?? RustVibeDeskSyncBridge(),
        _isDarkThemeProvider = isDarkThemeProvider;

  final VibeDeskSyncBridge _bridge;
  final bool Function()? _isDarkThemeProvider;

  VibeDeskSyncState _state = const VibeDeskSyncState();
  bool _initialized = false;
  bool _disposed = false;
  bool _hotkeyRecordingSuspended = false;
  String _lastCapsuleDedupKey = '';
  Map<String, dynamic>? _lastStatusBarPayload;
  Map<String, dynamic>? _lastHotkeyPayload;

  bool get isSupported => _bridge.isSupported;
  VibeDeskSyncState get state => _state;
  VibeDeskSyncConfig get config => _state.config;
  bool get isHotkeyRecordingSuspended => _hotkeyRecordingSuspended;

  /// Temporarily unregisters native macOS Carbon global hotkeys AND suspends
  /// Rust's `macos_kvm.mm` HID EventTap Desk Sync interception while the
  /// settings hotkey recorder is capturing keystrokes, preventing either layer
  /// from intercepting another slot's active shortcut (e.g. `⌃⌥L` locking the
  /// Mac while rebinding `⌃⌥M`).
  void setHotkeyRecordingSuspended(bool suspended) {
    if (_hotkeyRecordingSuspended == suspended) return;
    _hotkeyRecordingSuspended = suspended;
    _syncNativeHotkeys();
    if (isSupported && !_disposed) {
      unawaited(_bridge.setKvmHotkeysSuspended(suspended));
    }
  }

  Future<void> initialize() async {
    if (_initialized || _disposed) return;
    _initialized = true;
    if (!isSupported) return;

    _bridge.registerStateListener(_handleRawStateEvent);
    await _hydrateInitialState();
    _syncNativeHotkeys(force: true);
    _syncNativeStatusBar(force: true);
    await checkShortcuts();
  }

  Future<void> _hydrateInitialState() async {
    final raw = await _bridge.getStateJson();
    if (_disposed || raw.trim().isEmpty) return;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is Map) {
        _applyState(
          VibeDeskSyncState.fromJson(Map<String, dynamic>.from(decoded)),
          isInitialHydration: true,
        );
      }
    } catch (_) {}
  }

  Future<void> onAppResumed() async {
    if (!isSupported || _disposed) return;
    await checkShortcuts();
  }

  void syncNativePresentation() {
    if (!isSupported || _disposed) return;
    _syncNativeHotkeys(force: true);
    _syncNativeStatusBar(force: true);
  }

  Future<void> updateConfig(VibeDeskSyncConfig nextConfig) async {
    if (!isSupported || _disposed) return;
    final clean = nextConfig.sanitized();
    _state = _state.copyWith(
      enabled: clean.enabled,
      direction: clean.direction,
      config: clean,
    );
    _syncNativeHotkeys();
    _syncNativeStatusBar();
    if (!_disposed) notifyListeners();
    await _bridge.updateConfigJson(jsonEncode(clean.toJson()));
  }

  Future<void> triggerLockDesk() => _trigger('lock_desk');

  Future<void> triggerLunchBreak() => _trigger('lunch_break');

  Future<void> triggerWakeReady() => _trigger('wake_ready');

  Future<void> triggerMeetingToggle() => _trigger('meeting_toggle');

  Future<void> triggerMeetingOn({
    int autoEndSecs = 0,
    bool overrideDefault = true,
  }) =>
      _trigger(
        'meeting_on',
        autoEndSecs: autoEndSecs < 0 ? 0 : autoEndSecs,
        autoEndOverride: overrideDefault,
      );

  Future<void> triggerMeetingOff() => _trigger('meeting_off');

  Future<void> extendMeetingByMinutes(int mins) {
    final safeMins = mins <= 0 ? 15 : mins;
    final baseSecs =
        _state.meetingRemainingSecs > 0 ? _state.meetingRemainingSecs : 0;
    return triggerMeetingOn(
      autoEndSecs: baseSecs + safeMins * 60,
      overrideDefault: true,
    );
  }

  Future<void> checkShortcuts() async {
    if (!isSupported || _disposed) return;
    await _bridge.checkShortcuts();
  }

  Future<void> installShortcut(String kind) async {
    if (!isSupported || _disposed) return;
    final normalized = kind.trim().toLowerCase() == 'off' ? 'off' : 'on';
    final opened = await _bridge.openBundledShortcut(normalized);
    if (!opened && !_disposed) {
      await _bridge.installShortcutFallback(normalized);
    }
  }

  Future<void> handleNativeHotkey(String slot) async {
    switch (slot.trim()) {
      case 'lock_desk':
        await triggerLockDesk();
      case 'meeting_mode':
        await triggerMeetingToggle();
    }
  }

  Future<void> handleNativeMenuAction(
    String action, {
    int autoEndSecs = 0,
  }) async {
    switch (action.trim()) {
      case 'meetingToggle':
        await triggerMeetingToggle();
      case 'meetingOn':
        await triggerMeetingOn(autoEndSecs: autoEndSecs);
      case 'meetingOff':
        await triggerMeetingOff();
      case 'meetingExtend15m':
        await extendMeetingByMinutes(15);
      case 'lockDesk':
        await triggerLockDesk();
      case 'lunchBreak':
        await triggerLunchBreak();
      case 'wakeReady':
        await triggerWakeReady();
    }
  }

  Future<void> _trigger(
    String action, {
    int autoEndSecs = 0,
    bool autoEndOverride = false,
  }) async {
    if (!isSupported || _disposed) return;
    await _bridge.triggerJson(
      jsonEncode({
        'action': action,
        'auto_end_secs': autoEndSecs,
        if (autoEndOverride) 'auto_end_override': true,
      }),
    );
  }

  void _handleRawStateEvent(Map<String, dynamic> evt) {
    if (_disposed) return;
    _applyState(VibeDeskSyncState.fromJson(evt), isInitialHydration: false);
  }

  @visibleForTesting
  void handleStateEventForTest(Map<String, dynamic> evt) {
    _handleRawStateEvent(evt);
  }

  void _applyState(
    VibeDeskSyncState next, {
    required bool isInitialHydration,
  }) {
    _state = next;

    final summary = next.lastEventSummary;
    if (isInitialHydration) {
      if (summary != null) {
        _lastCapsuleDedupKey = summary.dedupKey;
      }
    } else if (summary != null && summary.dedupKey != _lastCapsuleDedupKey) {
      _lastCapsuleDedupKey = summary.dedupKey;
      final spec = formatDeskSyncCapsule(VibeL10n.current, next);
      if (spec != null) {
        unawaited(
          _bridge.showNativeToastCapsule({
            'text': spec.text,
            'tone': spec.tone,
            'durationMs': spec.durationMs,
            'isDark': _isDarkTheme(),
          }),
        );
      }
    }

    _syncNativeHotkeys();
    _syncNativeStatusBar();
    if (!_disposed) {
      notifyListeners();
    }
  }

  void _syncNativeHotkeys({bool force = false}) {
    if (!isSupported || _disposed) return;
    final cfg = _state.config;
    final payload = <String, dynamic>{
      'enabled': _state.enabled && cfg.enabled && !_hotkeyRecordingSuspended,
      'lockDesk': cfg.hotkeyLockDesk?.toJson(),
      'meetingMode': cfg.hotkeyMeetingMode?.toJson(),
    };
    if (!force && _deepMapEquals(_lastHotkeyPayload, payload)) {
      return;
    }
    _lastHotkeyPayload = payload;
    unawaited(_bridge.updateNativeHotkeys(payload));
  }

  void _syncNativeStatusBar({bool force = false}) {
    if (!isSupported || _disposed) return;
    final l10n = VibeL10n.current;
    final cfg = _state.config;
    final effectiveEnabled = _state.enabled && cfg.enabled;
    final meetingHotkey =
        effectiveEnabled ? (cfg.hotkeyMeetingMode?.compactLabel ?? '') : '';
    final lockHotkey =
        effectiveEnabled ? (cfg.hotkeyLockDesk?.compactLabel ?? '') : '';

    final String statusBarMeetingTitle;
    if (_state.meetingRemainingSecs > 0) {
      final mins = (_state.meetingRemainingSecs + 59) ~/ 60;
      statusBarMeetingTitle = l10n.deskSyncStatusBarMeetingCountdown(mins);
    } else {
      statusBarMeetingTitle = l10n.deskSyncStatusBarMeeting;
    }

    final header = !effectiveEnabled
        ? l10n.deskSyncTrayHeaderDisabled
        : (_state.peerConnected
            ? l10n.deskSyncTrayHeaderConnected(_state.effectivePeerName)
            : l10n.deskSyncTrayHeaderStandalone);

    final payload = <String, dynamic>{
      'enabled': effectiveEnabled,
      'peerConnected': _state.peerConnected,
      'peerName': _state.effectivePeerName,
      'meetingActive': _state.meetingActive,
      'meetingRemainingSecs': _state.meetingRemainingSecs,
      'dndActive': _state.dndActive,
      'localShortcutsReady': _state.localShortcutsReady,
      'labels': {
        'statusBarMeetingTitle': statusBarMeetingTitle,
        'header': header,
        'disabledHeader': l10n.deskSyncTrayHeaderDisabled,
        'startMeeting': l10n.deskSyncTrayStartMeeting(meetingHotkey),
        'endMeeting': l10n.deskSyncTrayEndMeeting(meetingHotkey),
        'extendMeeting15m': l10n.deskSyncTrayExtendMeeting15m,
        'timedMeetingMenu': l10n.deskSyncTrayTimedMeetingMenu,
        'meetingManual': l10n.deskSyncTrayMeetingManual,
        'meeting30m': l10n.deskSyncTrayMeeting30m,
        'meeting60m': l10n.deskSyncTrayMeeting60m,
        'lockDesk': l10n.deskSyncTrayLockDesk(lockHotkey),
        'lunchBreak': l10n.deskSyncTrayLunchBreak,
        'wakePeer': l10n.deskSyncTrayWakePeer,
        'openSettings': l10n.deskSyncTrayOpenSettings,
        'standaloneMeeting': l10n.deskSyncTrayStandaloneMeeting(meetingHotkey),
        'standaloneHint': l10n.deskSyncTrayStandaloneHint,
      },
    };
    if (!force && _deepMapEquals(_lastStatusBarPayload, payload)) {
      return;
    }
    _lastStatusBarPayload = payload;
    unawaited(_bridge.updateNativeStatusBar(payload));
  }

  bool _isDarkTheme() {
    final provider = _isDarkThemeProvider;
    if (provider != null) return provider();
    try {
      return MyTheme.currentThemeMode() == ThemeMode.dark;
    } catch (_) {
      return false;
    }
  }

  @override
  void dispose() {
    final wasSuspended = _hotkeyRecordingSuspended;
    _hotkeyRecordingSuspended = false;
    _disposed = true;
    if (isSupported && wasSuspended) {
      unawaited(_bridge.setKvmHotkeysSuspended(false));
    }
    if (_initialized && isSupported) {
      _bridge.unregisterStateListener();
      unawaited(
        _bridge.updateNativeHotkeys({
          'enabled': false,
          'lockDesk': null,
          'meetingMode': null,
        }),
      );
    }
    super.dispose();
  }
}

bool _deepMapEquals(Map<String, dynamic>? a, Map<String, dynamic>? b) {
  if (identical(a, b)) return true;
  if (a == null || b == null || a.length != b.length) return false;
  for (final key in a.keys) {
    if (!b.containsKey(key)) return false;
    final va = a[key];
    final vb = b[key];
    if (va is Map<String, dynamic> && vb is Map<String, dynamic>) {
      if (!_deepMapEquals(va, vb)) return false;
    } else if (va != vb) {
      return false;
    }
  }
  return true;
}
