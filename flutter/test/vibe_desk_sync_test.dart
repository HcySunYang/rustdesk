import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_hbb/common/vibe_glass/vibe_glass_theme.dart';
import 'package:flutter_hbb/common/vibe_l10n/vibe_l10n.dart';
import 'package:flutter_hbb/desktop/pages/vibe_desk_sync_controller.dart';
import 'package:flutter_hbb/desktop/pages/vibe_kvm_controller.dart';
import 'package:flutter_hbb/desktop/widgets/vibe_desk_sync_settings_card.dart';
import 'package:flutter_hbb/desktop/widgets/vibe_desk_sync_shortcut_dialog.dart';
import 'package:flutter_test/flutter_test.dart';

class _FakeDeskSyncBridge implements VibeDeskSyncBridge {
  _FakeDeskSyncBridge({
    this.initialStateJson = '{}',
    this.openBundledShortcutResult = true,
  });

  String initialStateJson;
  bool openBundledShortcutResult;

  void Function(Map<String, dynamic> evt)? _listener;
  bool listenerRegistered = false;

  final List<Map<String, dynamic>> savedConfigs = [];
  final List<Map<String, dynamic>> triggeredRequests = [];
  final List<String> openedBundledShortcuts = [];
  final List<String> fallbackInstallShortcuts = [];
  final List<Map<String, dynamic>> statusBarPayloads = [];
  final List<Map<String, dynamic>> hotkeyPayloads = [];
  final List<bool> kvmHotkeysSuspendedCalls = [];
  final List<Map<String, dynamic>> toastCapsules = [];
  int checkShortcutsCalls = 0;

  void emitStateEvent(Map<String, dynamic> evt) {
    _listener?.call(evt);
  }

  @override
  bool get isSupported => true;

  @override
  Future<String> getStateJson() async => initialStateJson;

  @override
  Future<void> updateConfigJson(String json) async {
    savedConfigs.add(Map<String, dynamic>.from(jsonDecode(json) as Map));
  }

  @override
  Future<void> triggerJson(String json) async {
    triggeredRequests.add(Map<String, dynamic>.from(jsonDecode(json) as Map));
  }

  @override
  Future<void> checkShortcuts() async {
    checkShortcutsCalls++;
  }

  @override
  Future<void> installShortcutFallback(String kind) async {
    fallbackInstallShortcuts.add(kind);
  }

  @override
  void registerStateListener(void Function(Map<String, dynamic> evt) onEvent) {
    _listener = onEvent;
    listenerRegistered = true;
  }

  @override
  void unregisterStateListener() {
    _listener = null;
    listenerRegistered = false;
  }

  @override
  Future<void> updateNativeStatusBar(Map<String, dynamic> payload) async {
    statusBarPayloads.add(Map<String, dynamic>.from(payload));
  }

  @override
  Future<void> updateNativeHotkeys(Map<String, dynamic> payload) async {
    hotkeyPayloads.add(Map<String, dynamic>.from(payload));
  }

  @override
  Future<void> setKvmHotkeysSuspended(bool suspended) async {
    kvmHotkeysSuspendedCalls.add(suspended);
  }

  @override
  Future<void> showNativeToastCapsule(Map<String, dynamic> payload) async {
    toastCapsules.add(Map<String, dynamic>.from(payload));
  }

  @override
  Future<bool> openBundledShortcut(String kind) async {
    openedBundledShortcuts.add(kind);
    return openBundledShortcutResult;
  }
}

Map<String, dynamic> _sampleSnapshot({
  bool enabled = true,
  String direction = 'bidirectional',
  bool peerConnected = true,
  String peerName = 'Studio MacBook Pro',
  bool peerSupportsDeskSync = true,
  bool peerDndReady = true,
  bool localOnReady = false,
  bool localOffReady = false,
  bool meetingActive = false,
  int meetingRemainingSecs = 0,
  bool dndActive = false,
  Map<String, dynamic>? lastEventSummary,
  Map<String, dynamic>? configOverride,
}) {
  final cfg = <String, dynamic>{
    'enabled': enabled,
    'direction': direction,
    'sync_lock': true,
    'mute_on_lock': true,
    'turn_off_privacy_on_lock': true,
    'sync_wake_on_unlock': true,
    'keep_awake_lock_mins': 30,
    'keep_awake_lunch_mins': 120,
    'meeting_default_mins': 0,
    'follow_system_dnd': true,
    'hotkey_lock_desk': VibeDeskSyncHotkey.defaultLockDesk.toJson(),
    'hotkey_meeting_mode': VibeDeskSyncHotkey.defaultMeetingMode.toJson(),
    'wol_enabled': false,
    if (configOverride != null) ...configOverride,
  };
  return {
    'name': 'desk_sync_state',
    'enabled': enabled,
    'direction': direction,
    'config': cfg,
    'peer_connected': peerConnected,
    'peer_name': peerName,
    'peer_supports_desk_sync': peerSupportsDeskSync,
    'peer_dnd_ready': peerDndReady,
    'peer_capability_flags': peerSupportsDeskSync ? 0x0F : 0,
    'peer_meeting_active': meetingActive && peerConnected,
    'peer_dnd_active': dndActive && peerConnected,
    'local_shortcuts_on_ready': localOnReady,
    'local_shortcuts_off_ready': localOffReady,
    'local_screen_locked': false,
    'meeting_active': meetingActive,
    'meeting_remaining_secs': meetingRemainingSecs,
    'dnd_active': dndActive,
    'audio_muted_owners': meetingActive ? 4 : 0,
    'keep_awake_active': false,
    'keep_awake_remaining_secs': 0,
    if (lastEventSummary != null) 'last_event_summary': lastEventSummary,
  };
}

Widget _wrapTestApp({
  required Widget child,
  required Brightness brightness,
  required VibeLocale locale,
  double width = 620,
}) {
  VibeL10n.setTestLocale(locale);
  final glass =
      brightness == Brightness.dark ? VibeGlassTheme.dark : VibeGlassTheme.light;
  final theme = ThemeData(
    brightness: brightness,
    useMaterial3: false,
    extensions: [glass],
  );
  return VibeL10nScope(
    locale: locale,
    child: MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: theme,
      home: Scaffold(
        backgroundColor: glass.windowBg,
        body: Center(
          child: SizedBox(
            width: width,
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(16),
              child: child,
            ),
          ),
        ),
      ),
    ),
  );
}

void main() {
  tearDown(() {
    VibeL10n.setTestLocale(null);
  });

  group('VibeDeskSyncHotkey validation', () {
    test('rejects reserved hard escape, system lock, missing modifier, and duplicate slot', () {
      // ⌃⌥⌘Esc
      expect(
        validateVibeDeskSyncHotkey(
          const VibeDeskSyncHotkey(
            keycode: kMacVkEscape,
            control: true,
            option: true,
            command: true,
          ),
        ),
        VibeDeskSyncHotkeyError.reservedHardEscape,
      );
      // Bare Esc
      expect(
        validateVibeDeskSyncHotkey(
          const VibeDeskSyncHotkey(keycode: kMacVkEscape),
        ),
        VibeDeskSyncHotkeyError.reservedHardEscape,
      );
      // ⌃⌘Q
      expect(
        validateVibeDeskSyncHotkey(
          const VibeDeskSyncHotkey(
            keycode: kMacVkAnsiQ,
            control: true,
            command: true,
          ),
        ),
        VibeDeskSyncHotkeyError.reservedSystemLock,
      );
      // Unmodified key
      expect(
        validateVibeDeskSyncHotkey(
          const VibeDeskSyncHotkey(keycode: kMacVkAnsiM),
        ),
        VibeDeskSyncHotkeyError.missingModifier,
      );
      // Shift-only key (must include Control / Option / Command)
      expect(
        validateVibeDeskSyncHotkey(
          const VibeDeskSyncHotkey(keycode: kMacVkAnsiM, shift: true),
        ),
        VibeDeskSyncHotkeyError.missingModifier,
      );
      // Duplicate slot
      expect(
        validateVibeDeskSyncHotkey(
          VibeDeskSyncHotkey.defaultLockDesk,
          otherSlot: VibeDeskSyncHotkey.defaultLockDesk,
        ),
        VibeDeskSyncHotkeyError.duplicateSlot,
      );
    });

    test('accepts valid Desk Sync hotkeys', () {
      expect(
        validateVibeDeskSyncHotkey(
          VibeDeskSyncHotkey.defaultMeetingMode,
          otherSlot: VibeDeskSyncHotkey.defaultLockDesk,
        ),
        isNull,
      );
      expect(
        validateVibeDeskSyncHotkey(
          VibeDeskSyncHotkey.defaultLockDesk,
          otherSlot: VibeDeskSyncHotkey.defaultMeetingMode,
        ),
        isNull,
      );
      expect(
        validateVibeDeskSyncHotkey(
          const VibeDeskSyncHotkey(
            keycode: 40, // K
            control: true,
            option: true,
            shift: true,
          ),
          otherSlot: VibeDeskSyncHotkey.defaultLockDesk,
        ),
        isNull,
      );
      expect(VibeDeskSyncHotkey.defaultMeetingMode.compactLabel, '⌃⌥M');
      expect(VibeDeskSyncHotkey.defaultLockDesk.compactLabel, '⌃⌥L');
    });
  });

  group('formatDeskSyncCapsule bilingual coverage', () {
    const zh = VibeStringsZhCn();
    const en = VibeStringsEn();

    test('formats dual-Mac lock, wake, meeting countdown, missing shortcuts, legacy peer, and local events', () {
      // 1. Lock sending dual
      final lockState = VibeDeskSyncState.fromJson(
        _sampleSnapshot(
          lastEventSummary: {
            'code': 'lock_desk_sending',
            'timestamp_ms': 1001,
          },
        ),
      );
      final lockZh = formatDeskSyncCapsule(zh, lockState)!;
      final lockEn = formatDeskSyncCapsule(en, lockState)!;
      expect(lockZh.tone, 'orbit');
      expect(lockZh.text, contains('2 台 Mac'));
      expect(lockEn.text, contains('2 Macs'));

      // 2. Wake ready sent
      final wakeState = VibeDeskSyncState.fromJson(
        _sampleSnapshot(
          peerName: 'Office MBP',
          lastEventSummary: {
            'code': 'wake_ready_sent',
            'timestamp_ms': 1002,
            'peer_name': 'Office MBP',
          },
        ),
      );
      expect(formatDeskSyncCapsule(zh, wakeState)!.tone, 'success');
      expect(formatDeskSyncCapsule(zh, wakeState)!.text, contains('Office MBP'));
      expect(formatDeskSyncCapsule(en, wakeState)!.text, contains('Office MBP'));

      // 3. Meeting on synced with 60m duration & both ready
      final meetingReadyState = VibeDeskSyncState.fromJson(
        _sampleSnapshot(
          localOnReady: true,
          localOffReady: true,
          peerDndReady: true,
          meetingActive: true,
          meetingRemainingSecs: 3600,
          lastEventSummary: {
            'code': 'meeting_on_synced',
            'timestamp_ms': 1003,
            'duration_secs': 3600,
          },
        ),
      );
      final meetZh = formatDeskSyncCapsule(zh, meetingReadyState)!;
      final meetEn = formatDeskSyncCapsule(en, meetingReadyState)!;
      expect(meetZh.tone, 'orbit');
      expect(meetZh.text, contains('60m'));
      expect(meetEn.text, contains('60m'));

      // 4. Meeting on with peer missing DND shortcut
      final peerNoDndState = VibeDeskSyncState.fromJson(
        _sampleSnapshot(
          localOnReady: true,
          localOffReady: true,
          peerDndReady: false,
          meetingActive: true,
          lastEventSummary: {
            'code': 'meeting_on_synced',
            'timestamp_ms': 1004,
            'result_code': 'dnd_shortcut_missing',
          },
        ),
      );
      expect(formatDeskSyncCapsule(zh, peerNoDndState)!.tone, 'warning');
      expect(formatDeskSyncCapsule(en, peerNoDndState)!.tone, 'warning');
      expect(
        formatDeskSyncCapsule(en, peerNoDndState)!.text,
        contains('Peer DND Shortcut'),
      );

      // 5. Legacy peer (connected but unsupported) across real Rust *_synced / *_sending codes
      for (final legacyCode in const [
        'lock_desk_sending',
        'lock_desk_synced',
        'lunch_break_sending',
        'lunch_break_synced',
        'wake_ready_sent',
        'meeting_on_synced',
        'meeting_off_synced',
        'focus_on_synced',
        'focus_off_synced',
        'meeting_on_local',
      ]) {
        final legacyPeerState = VibeDeskSyncState.fromJson(
          _sampleSnapshot(
            peerConnected: true,
            peerSupportsDeskSync: false,
            peerDndReady: false,
            localOnReady: true,
            localOffReady: true,
            lastEventSummary: {
              'code': legacyCode,
              'timestamp_ms': 1005,
            },
          ),
        );
        final zhLegacy = formatDeskSyncCapsule(zh, legacyPeerState)!;
        final enLegacy = formatDeskSyncCapsule(en, legacyPeerState)!;
        expect(zhLegacy.tone, 'info', reason: 'legacy code=$legacyCode');
        expect(enLegacy.tone, 'info', reason: 'legacy code=$legacyCode');
        expect(
          zhLegacy.text,
          zh.deskSyncCapsuleLegacyPeerLocalOnly,
          reason: 'legacy code=$legacyCode',
        );
        expect(
          enLegacy.text,
          en.deskSyncCapsuleLegacyPeerLocalOnly,
          reason: 'legacy code=$legacyCode',
        );
      }

      // 6. Single-Mac local execution
      final localOnlyState = VibeDeskSyncState.fromJson(
        _sampleSnapshot(
          peerConnected: false,
          peerSupportsDeskSync: false,
          localOnReady: true,
          localOffReady: true,
          lastEventSummary: {
            'code': 'lock_desk_local',
            'timestamp_ms': 1006,
          },
        ),
      );
      expect(formatDeskSyncCapsule(zh, localOnlyState)!.tone, 'orbit');
      expect(formatDeskSyncCapsule(en, localOnlyState)!.text, contains('local'));

      // 7. Meeting auto-ended across real Rust initiator + safety-net codes
      for (final endedCode in const [
        'meeting_auto_ended_synced',
        'meeting_auto_ended_local',
        'meeting_auto_ended_safety_net',
      ]) {
        final endedState = VibeDeskSyncState.fromJson(
          _sampleSnapshot(
            lastEventSummary: {
              'code': endedCode,
              'timestamp_ms': 1007,
            },
          ),
        );
        expect(
          formatDeskSyncCapsule(zh, endedState)!.tone,
          'success',
          reason: 'ended code=$endedCode',
        );
        expect(
          formatDeskSyncCapsule(en, endedState)!.tone,
          'success',
          reason: 'ended code=$endedCode',
        );
      }

      // 8. Wired Wake-on-LAN fallback capsule & keep-awake snapshot hydration
      final wolState = VibeDeskSyncState.fromJson({
        ..._sampleSnapshot(
          peerConnected: false,
          peerName: 'Mac mini',
          lastEventSummary: {
            'code': 'wol_sent',
            'timestamp_ms': 1008,
            'peer_name': 'Mac mini',
          },
          configOverride: {'wol_enabled': true},
        ),
        'keep_awake_active': true,
        'keep_awake_remaining_secs': 1740,
      });
      expect(wolState.keepAwakeActive, isTrue);
      expect(wolState.keepAwakeRemainingSecs, 1740);
      expect(wolState.config.wolEnabled, isTrue);
      final zhWol = formatDeskSyncCapsule(zh, wolState)!;
      final enWol = formatDeskSyncCapsule(en, wolState)!;
      expect(zhWol.tone, 'success');
      expect(enWol.tone, 'success');
      expect(zhWol.text, contains('Mac mini'));
      expect(enWol.text, contains('Wake-on-LAN'));
      expect(enWol.text, contains('Mac mini'));
    });
  });

  group('VibeDeskSyncController behavior', () {
    test('hydrates without firing stale capsule, syncs hotkeys/status bar, and deduplicates live capsules', () async {
      VibeL10n.setTestLocale(VibeLocale.en);
      final bridge = _FakeDeskSyncBridge(
        initialStateJson: jsonEncode(
          _sampleSnapshot(
            localOnReady: true,
            localOffReady: true,
            lastEventSummary: {
              'code': 'meeting_off_synced',
              'timestamp_ms': 9999,
            },
          ),
        ),
      );
      final controller = VibeDeskSyncController(
        bridge: bridge,
        isDarkThemeProvider: () => true,
      );

      await controller.initialize();
      expect(bridge.listenerRegistered, isTrue);
      expect(bridge.checkShortcutsCalls, 1);
      expect(bridge.toastCapsules, isEmpty);
      expect(bridge.hotkeyPayloads, isNotEmpty);
      expect(bridge.statusBarPayloads, isNotEmpty);
      expect(bridge.hotkeyPayloads.last['enabled'], isTrue);
      expect(
        (bridge.hotkeyPayloads.last['lockDesk'] as Map)['keycode'],
        kMacVkAnsiL,
      );

      // Re-emitting the same event summary timestamp+code must not fire a capsule.
      bridge.emitStateEvent(
        _sampleSnapshot(
          localOnReady: true,
          localOffReady: true,
          lastEventSummary: {
            'code': 'meeting_off_synced',
            'timestamp_ms': 9999,
          },
        ),
      );
      expect(bridge.toastCapsules, isEmpty);

      // New live event fires exactly one capsule with dark theme flag.
      bridge.emitStateEvent(
        _sampleSnapshot(
          localOnReady: true,
          localOffReady: true,
          meetingActive: true,
          meetingRemainingSecs: 1680, // 28m
          lastEventSummary: {
            'code': 'meeting_on_synced',
            'timestamp_ms': 10001,
            'duration_secs': 1800,
          },
        ),
      );
      expect(bridge.toastCapsules, hasLength(1));
      expect(bridge.toastCapsules.single['isDark'], isTrue);
      expect(bridge.toastCapsules.single['tone'], 'orbit');
      expect(
        (bridge.statusBarPayloads.last['labels'] as Map)['statusBarMeetingTitle'],
        ' 🔕 28m',
      );

      // Extend meeting by 15m adds 900s to existing 1680s -> 2580s.
      await controller.extendMeetingByMinutes(15);
      expect(bridge.triggeredRequests.last, {
        'action': 'meeting_on',
        'auto_end_secs': 2580,
        'auto_end_override': true,
      });

      // Explicit menu "Until Turned Off" sends auto_end_override: true so
      // Rust does not fall back to config.meeting_default_mins.
      await controller.handleNativeMenuAction('meetingOn', autoEndSecs: 0);
      expect(bridge.triggeredRequests.last, {
        'action': 'meeting_on',
        'auto_end_secs': 0,
        'auto_end_override': true,
      });

      // Hotkey / primary toggle omits auto_end_override to honor default duration.
      await controller.handleNativeHotkey('meeting_mode');
      expect(bridge.triggeredRequests.last, {
        'action': 'meeting_toggle',
        'auto_end_secs': 0,
      });

      controller.dispose();
      expect(bridge.listenerRegistered, isFalse);
      expect(bridge.hotkeyPayloads.last['enabled'], isFalse);
    });

    test('dispatches native hotkeys, tray actions, resume recheck, config persistence, and shortcut fallback', () async {
      final bridge = _FakeDeskSyncBridge(
        initialStateJson: jsonEncode(_sampleSnapshot()),
        openBundledShortcutResult: false,
      );
      final controller = VibeDeskSyncController(
        bridge: bridge,
        isDarkThemeProvider: () => false,
      );
      await controller.initialize();

      await controller.handleNativeHotkey('lock_desk');
      await controller.handleNativeHotkey('meeting_mode');
      await controller.handleNativeMenuAction('meetingOn', autoEndSecs: 1800);
      await controller.handleNativeMenuAction('meetingOff');
      await controller.handleNativeMenuAction('meetingExtend15m');
      await controller.handleNativeMenuAction('lunchBreak');
      await controller.handleNativeMenuAction('wakeReady');

      expect(
        bridge.triggeredRequests.map((e) => e['action']).toList(),
        [
          'lock_desk',
          'meeting_toggle',
          'meeting_on',
          'meeting_off',
          'meeting_on',
          'lunch_break',
          'wake_ready',
        ],
      );
      expect(bridge.triggeredRequests[2]['auto_end_secs'], 1800);
      expect(bridge.triggeredRequests[4]['auto_end_secs'], 900);

      await controller.onAppResumed();
      expect(bridge.checkShortcutsCalls, 2);

      // Bundled open returned false -> falls back to Rust installer
      await controller.installShortcut('on');
      expect(bridge.openedBundledShortcuts, ['on']);
      expect(bridge.fallbackInstallShortcuts, ['on']);

      // Persist config updates optimistic state + Carbon hotkeys
      await controller.updateConfig(
        controller.config.copyWith(
          direction: VibeDeskSyncDirection.sendOnly,
          wolEnabled: true,
        ),
      );
      expect(controller.state.direction, VibeDeskSyncDirection.sendOnly);
      expect(controller.config.wolEnabled, isTrue);
      expect(bridge.savedConfigs.last['direction'], 'send_only');
      expect(bridge.savedConfigs.last['wol_enabled'], isTrue);

      controller.dispose();
    });
  });

  group('VibeDeskSyncShortcutDialog widget tests', () {
    testWidgets('switches between missing and ready states, invokes install and recheck, and rechecks on resume', (tester) async {
      final bridge = _FakeDeskSyncBridge(
        initialStateJson: jsonEncode(
          _sampleSnapshot(localOnReady: false, localOffReady: false),
        ),
      );
      final controller = VibeDeskSyncController(
        bridge: bridge,
        isDarkThemeProvider: () => false,
      );
      await controller.initialize();

      await tester.pumpWidget(
        _wrapTestApp(
          brightness: Brightness.light,
          locale: VibeLocale.en,
          width: 680,
          child: VibeDeskSyncShortcutDialog(controller: controller),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byKey(VibeDeskSyncShortcutDialog.addOnButtonKey), findsOneWidget);
      expect(find.byKey(VibeDeskSyncShortcutDialog.addOffButtonKey), findsOneWidget);
      expect(find.byKey(VibeDeskSyncShortcutDialog.allReadyBannerKey), findsNothing);

      await tester.tap(find.byKey(VibeDeskSyncShortcutDialog.addOnButtonKey));
      await tester.pump();
      await tester.tap(find.byKey(VibeDeskSyncShortcutDialog.addOffButtonKey));
      await tester.pump();
      expect(bridge.openedBundledShortcuts, ['on', 'off']);

      final beforeRecheck = bridge.checkShortcutsCalls;
      await tester.tap(find.byKey(VibeDeskSyncShortcutDialog.recheckButtonKey));
      await tester.pump();
      expect(bridge.checkShortcutsCalls, beforeRecheck + 1);

      // Simulate app returning from Shortcuts app
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pump();
      expect(bridge.checkShortcutsCalls, beforeRecheck + 2);

      // Emit state with both shortcuts ready -> green badges + all-ready banner appear
      bridge.emitStateEvent(
        _sampleSnapshot(localOnReady: true, localOffReady: true),
      );
      await tester.pumpAndSettle();

      expect(find.byKey(VibeDeskSyncShortcutDialog.readyOnBadgeKey), findsOneWidget);
      expect(find.byKey(VibeDeskSyncShortcutDialog.readyOffBadgeKey), findsOneWidget);
      expect(find.byKey(VibeDeskSyncShortcutDialog.allReadyBannerKey), findsOneWidget);
      expect(find.byKey(VibeDeskSyncShortcutDialog.addOnButtonKey), findsNothing);

      controller.dispose();
    });
  });

  group('VibeDeskSyncSettingsCard widget tests', () {
    testWidgets('updates direction, toggles, dropdowns, and validates hotkey conflicts inline', (tester) async {
      tester.view.physicalSize = const Size(900, 1200);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final bridge = _FakeDeskSyncBridge(
        initialStateJson: jsonEncode(
          _sampleSnapshot(localOnReady: false, localOffReady: false),
        ),
      );
      final controller = VibeDeskSyncController(
        bridge: bridge,
        isDarkThemeProvider: () => false,
      );
      await controller.initialize();

      await tester.pumpWidget(
        _wrapTestApp(
          brightness: Brightness.light,
          locale: VibeLocale.en,
          width: 720,
          child: VibeDeskSyncSettingsCard(controller: controller),
        ),
      );
      await tester.pumpAndSettle();

      // DND missing status shows amber warning & setup button
      expect(find.byKey(VibeDeskSyncSettingsCard.dndMissingPillKey), findsOneWidget);
      expect(find.byKey(VibeDeskSyncSettingsCard.dndReadyPillKey), findsNothing);

      // Switch direction to Send Only
      await tester.tap(find.byKey(VibeDeskSyncSettingsCard.directionSendOnlyKey));
      await tester.pump();
      expect(controller.config.direction, VibeDeskSyncDirection.sendOnly);

      // Toggle WoL switch
      await tester.tap(find.byKey(VibeDeskSyncSettingsCard.wolSwitchKey));
      await tester.pump();
      expect(controller.config.wolEnabled, isTrue);

      // Change Meeting default duration dropdown to 60m
      await tester.tap(find.byKey(VibeDeskSyncSettingsCard.meetingDefaultDropdownKey));
      await tester.pumpAndSettle();
      await tester.tap(find.text('60 min').last);
      await tester.pumpAndSettle();
      expect(controller.config.meetingDefaultMins, 60);

      // Start recording Meeting hotkey -> suspends Carbon AND KVM HID EventTap hotkeys immediately
      expect(bridge.hotkeyPayloads.last['enabled'], isTrue);
      await tester.tap(find.byKey(VibeDeskSyncSettingsCard.hotkeyMeetingRecorderKey));
      await tester.pump();
      expect(controller.isHotkeyRecordingSuspended, isTrue);
      expect(bridge.hotkeyPayloads.last['enabled'], isFalse);
      expect(bridge.kvmHotkeysSuspendedCalls.last, isTrue);

      // Press ⌃⌘Q -> rejected with inline error, Carbon + KVM hotkeys remain suspended
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.keyQ);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.keyQ);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pump();
      expect(find.byKey(VibeDeskSyncSettingsCard.hotkeyErrorTextKey), findsOneWidget);
      expect(bridge.hotkeyPayloads.last['enabled'], isFalse);
      expect(bridge.kvmHotkeysSuspendedCalls.last, isTrue);
      expect(
        controller.config.hotkeyMeetingMode,
        VibeDeskSyncHotkey.defaultMeetingMode,
      );

      // Press duplicate slot (⌃⌥L which is assigned to Lock Desk) -> rejected
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.altLeft);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.keyL);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.keyL);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.altLeft);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pump();
      expect(find.byKey(VibeDeskSyncSettingsCard.hotkeyErrorTextKey), findsOneWidget);
      expect(
        find.text(const VibeStringsEn().deskSyncHotkeyErrDuplicateSlot),
        findsOneWidget,
      );

      // Press valid combo ⌃⌥K -> accepted, error cleared, and Carbon + KVM hotkeys re-enabled
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.altLeft);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.keyK);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.keyK);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.altLeft);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pump();
      expect(find.byKey(VibeDeskSyncSettingsCard.hotkeyErrorTextKey), findsNothing);
      expect(controller.config.hotkeyMeetingMode?.keycode, 40);
      expect(controller.isHotkeyRecordingSuspended, isFalse);
      expect(bridge.hotkeyPayloads.last['enabled'], isTrue);
      expect(bridge.kvmHotkeysSuspendedCalls.last, isFalse);
      expect((bridge.hotkeyPayloads.last['meetingMode'] as Map)['keycode'], 40);

      // Enter recording again and dispose widget mid-recording -> Carbon + KVM hotkeys restored
      await tester.tap(find.byKey(VibeDeskSyncSettingsCard.hotkeyLockRecorderKey));
      await tester.pump();
      expect(controller.isHotkeyRecordingSuspended, isTrue);
      expect(bridge.hotkeyPayloads.last['enabled'], isFalse);
      expect(bridge.kvmHotkeysSuspendedCalls.last, isTrue);

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
      expect(controller.isHotkeyRecordingSuspended, isFalse);
      expect(bridge.hotkeyPayloads.last['enabled'], isTrue);
      expect(bridge.kvmHotkeysSuspendedCalls.last, isFalse);

      // Re-mount, enter recording, then toggle master switch OFF -> stops recording & disables status bar menu
      await tester.pumpWidget(
        _wrapTestApp(
          brightness: Brightness.light,
          locale: VibeLocale.en,
          width: 720,
          child: VibeDeskSyncSettingsCard(controller: controller),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(VibeDeskSyncSettingsCard.hotkeyLockRecorderKey));
      await tester.pump();
      expect(controller.isHotkeyRecordingSuspended, isTrue);
      expect(bridge.kvmHotkeysSuspendedCalls.last, isTrue);

      await tester.tap(find.byKey(VibeDeskSyncSettingsCard.masterSwitchKey));
      await tester.pump();
      expect(controller.config.enabled, isFalse);
      expect(controller.isHotkeyRecordingSuspended, isFalse);
      expect(bridge.kvmHotkeysSuspendedCalls.last, isFalse);
      expect(bridge.hotkeyPayloads.last['enabled'], isFalse);

      final disabledMenuPayload = bridge.statusBarPayloads.last;
      expect(disabledMenuPayload['enabled'], isFalse);
      final disabledLabels = disabledMenuPayload['labels'] as Map;
      expect(disabledLabels['header'], const VibeStringsEn().deskSyncTrayHeaderDisabled);
      expect(disabledLabels['startMeeting'], isNot(contains('⌃⌥')));
      expect(disabledLabels['lockDesk'], isNot(contains('⌃⌥')));
      expect(disabledLabels['standaloneMeeting'], isNot(contains('⌃⌥')));

      // Re-enable master switch and clear Meeting hotkey
      await tester.tap(find.byKey(VibeDeskSyncSettingsCard.masterSwitchKey));
      await tester.pump();
      expect(controller.config.enabled, isTrue);
      expect(bridge.statusBarPayloads.last['enabled'], isTrue);
      await tester.tap(find.byKey(VibeDeskSyncSettingsCard.hotkeyMeetingClearKey));
      await tester.pump();
      expect(controller.config.hotkeyMeetingMode, isNull);

      controller.dispose();
    });

    for (final brightness in [Brightness.light, Brightness.dark]) {
      for (final locale in [VibeLocale.zhCn, VibeLocale.en]) {
        testWidgets(
          'renders SettingsCard & ShortcutDialog cleanly without RenderFlex overflow ($brightness, $locale)',
          (tester) async {
            tester.view.physicalSize = const Size(860, 1200);
            tester.view.devicePixelRatio = 1.0;
            addTearDown(tester.view.reset);

            final bridge = _FakeDeskSyncBridge(
              initialStateJson: jsonEncode(
                _sampleSnapshot(localOnReady: false, localOffReady: true),
              ),
            );
            final controller = VibeDeskSyncController(
              bridge: bridge,
              isDarkThemeProvider: () => brightness == Brightness.dark,
            );
            await controller.initialize();

            await tester.pumpWidget(
              _wrapTestApp(
                brightness: brightness,
                locale: locale,
                width: 580,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    VibeDeskSyncSettingsCard(controller: controller),
                    const SizedBox(height: 16),
                    VibeDeskSyncShortcutDialog(controller: controller),
                  ],
                ),
              ),
            );
            await tester.pumpAndSettle();

            expect(tester.takeException(), isNull);
            expect(find.byKey(VibeDeskSyncSettingsCard.cardKey), findsOneWidget);
            expect(
              find.byKey(VibeDeskSyncShortcutDialog.dialogKey),
              findsOneWidget,
            );

            controller.dispose();
          },
        );
      }
    }
  });
}
