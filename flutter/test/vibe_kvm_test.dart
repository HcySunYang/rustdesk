import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_hbb/common.dart';
import 'package:flutter_hbb/common/vibe_glass/vibe_glass_widgets.dart';
import 'package:flutter_hbb/common/vibe_l10n/vibe_l10n.dart';
import 'package:flutter_hbb/common/vibe_devices_controller.dart';
import 'package:flutter_hbb/desktop/pages/vibe_home_workbench.dart';
import 'package:flutter_hbb/desktop/pages/vibe_kvm_controller.dart';
import 'package:flutter_hbb/desktop/widgets/vibe_kvm_setup_dialog.dart';
import 'package:flutter_hbb/desktop/widgets/vibe_workbench_glass_views.dart';
import 'package:flutter_hbb/models/state_model.dart';
import 'package:flutter_test/flutter_test.dart';

class _FakeKvmBridge implements VibeKvmBridge {
  _FakeKvmBridge({
    this.localDisplaysJson = '[]',
  });

  @override
  bool get isSupported => true;

  String initialStateJson = '{}';
  String localDisplaysJson;
  final Map<String, String> options = {};
  final Map<String, String> localOptions = {};
  final List<(String, String)> commands = [];
  final List<Map<String, dynamic>> statusBarUpdates = [];
  final List<Map<String, dynamic>> showGlowCalls = [];
  final List<Map<String, dynamic>> hideGlowCalls = [];
  final List<Map<String, dynamic>> triggerDragCalls = [];
  final List<String> cancelDragCalls = [];
  final List<Map<String, dynamic>> updateDragProgressCalls = [];
  int hideDragProgressCalls = 0;

  void Function(Map<String, dynamic> evt)? stateListener;

  @override
  Future<String> getStateJson() async => initialStateJson;

  @override
  Future<String> getLocalDisplaysJson() async => localDisplaysJson;

  @override
  Future<String> getOption(String key) async => options[key] ?? '';

  @override
  Future<void> setOption(String key, String value) async {
    options[key] = value;
  }

  @override
  String getLocalOption(String key) => localOptions[key] ?? '';

  @override
  Future<void> setLocalOption(String key, String value) async {
    localOptions[key] = value;
  }

  @override
  Future<void> sendCommand(String key, String value) async {
    commands.add((key, value));
  }

  @override
  void registerStateListener(void Function(Map<String, dynamic> evt) onEvent) {
    stateListener = onEvent;
  }

  @override
  void unregisterStateListener() {
    stateListener = null;
  }

  @override
  Future<void> updateNativeStatusBar(Map<String, dynamic> payload) async {
    statusBarUpdates.add(payload);
  }

  @override
  Future<void> showNativeEdgeGlow(Map<String, dynamic> payload) async {
    showGlowCalls.add(payload);
  }

  @override
  Future<void> hideNativeEdgeGlow(Map<String, dynamic> payload) async {
    hideGlowCalls.add(payload);
  }

  @override
  Future<bool> triggerNativeDragSession(Map<String, dynamic> payload) async {
    triggerDragCalls.add(payload);
    return true;
  }

  @override
  Future<void> cancelNativeDragSession([String dragId = '']) async {
    cancelDragCalls.add(dragId);
  }

  @override
  Future<void> updateNativeDragProgress(Map<String, dynamic> payload) async {
    updateDragProgressCalls.add(payload);
  }

  @override
  Future<void> hideNativeDragProgress() async {
    hideDragProgressCalls += 1;
  }
}

const List<VibeKvmDisplay> _dualLocalDisplays = [
  VibeKvmDisplay(
    displayId: 1,
    x: 0,
    y: 0,
    width: 2560,
    height: 1440,
    isPrimary: true,
  ),
  VibeKvmDisplay(
    displayId: 2,
    x: 2560,
    y: 0,
    width: 2560,
    height: 1440,
    isPrimary: false,
  ),
];

const List<VibeKvmDisplay> _dualRemoteDisplays = [
  VibeKvmDisplay(
    displayId: 10,
    x: 0,
    y: 0,
    width: 3840,
    height: 2160,
    isPrimary: true,
  ),
  VibeKvmDisplay(
    displayId: 11,
    x: 3840,
    y: 520,
    width: 1728,
    height: 1117,
    isPrimary: false,
  ),
];

VibeDeviceItem _macDevice({
  String id = '111222333',
  String alias = 'Work MacBook Pro',
}) {
  return VibeDeviceItem(
    id: id,
    alias: alias,
    hostname: 'work-mbp',
    username: 'dev',
    platform: 'Mac OS',
    os: 'macOS 15.3',
    cpu: 'Apple M3 Max',
    memory: '64 GB',
    version: '1.5.3',
    inAddressBook: true,
    online: true,
    lastHeartbeatAt: 1700000060,
    presenceSource: VibePresenceSource.vrApi,
    vrApiBacked: true,
  );
}

VibeDeviceItem _iosDevice() {
  return const VibeDeviceItem(
    id: '444555666',
    alias: 'My iPhone',
    hostname: 'iphone',
    platform: 'iOS',
    os: 'iOS 18',
    online: true,
  );
}

void main() {
  tearDown(() {
    VibeL10n.setTestLocale(null);
  });

  group('VibeKvm geometry & hotkey validation', () {
    test('blocks internal seam between side-by-side local displays', () {
      // Display 1 right edge borders Display 2 -> blocked.
      expect(
        isVibeKvmDisplayEdgeOpen(
          _dualLocalDisplays,
          _dualLocalDisplays[0],
          VibeKvmEdge.right,
        ),
        isFalse,
      );
      // Display 2 left edge borders Display 1 -> blocked.
      expect(
        isVibeKvmDisplayEdgeOpen(
          _dualLocalDisplays,
          _dualLocalDisplays[1],
          VibeKvmEdge.left,
        ),
        isFalse,
      );
      // Outer edges remain open.
      expect(
        isVibeKvmDisplayEdgeOpen(
          _dualLocalDisplays,
          _dualLocalDisplays[0],
          VibeKvmEdge.left,
        ),
        isTrue,
      );
      expect(
        isVibeKvmDisplayEdgeOpen(
          _dualLocalDisplays,
          _dualLocalDisplays[1],
          VibeKvmEdge.right,
        ),
        isTrue,
      );
    });

    test('clamps corner deadzone safely on small displays', () {
      const smallDisplay = [
        VibeKvmDisplay(
          displayId: 7,
          x: 0,
          y: 0,
          width: 300,
          height: 180,
          isPrimary: true,
        ),
      ];
      final seg = computeVibeKvmOpenEdgeSegment(
        smallDisplay,
        targetDisplayId: 7,
        edge: VibeKvmEdge.right,
        cornerDeadzonePx: 60,
      );
      expect(seg, isNotNull);
      expect(seg!.effectiveDeadzonePx, 30); // min(60, 180 ~/ 6)
      expect(seg.activeStart, 30);
      expect(seg.activeEnd, 150);
    });

    test('rejects Ctrl+Opt+Cmd+Esc and bare Esc as toggle hotkeys', () {
      const hardEscape = VibeKvmHotkey(
        keycode: kMacVkEscape,
        control: true,
        option: true,
        command: true,
      );
      const hardEscapeWithShift = VibeKvmHotkey(
        keycode: kMacVkEscape,
        control: true,
        option: true,
        command: true,
        shift: true,
      );
      const bareEscape = VibeKvmHotkey(keycode: kMacVkEscape);
      const validHotkey = VibeKvmHotkey(
        keycode: 124,
        control: true,
        option: true,
      );

      expect(hardEscape.isForbiddenEscape, isTrue);
      expect(hardEscapeWithShift.isForbiddenEscape, isTrue);
      expect(bareEscape.isForbiddenEscape, isTrue);
      expect(validHotkey.isForbiddenEscape, isFalse);

      // Sanitization strips forbidden escape from layout config.
      final sanitized = const VibeKvmLayoutConfig(
        toggleHotkey: hardEscape,
      ).sanitized();
      expect(sanitized.toggleHotkey, isNull);
    });
  });

  group('VibeKvmController state transitions & native sync', () {
    test('drives status bar, edge glow, hard escape capsule, and one-shot relay warning',
        () async {
      VibeL10n.setTestLocale(VibeLocale.zhCn);
      final bridge = _FakeKvmBridge(
        localDisplaysJson: jsonEncode(
          _dualLocalDisplays.map((d) => d.toJson()).toList(),
        ),
      );
      final controller = VibeKvmController(
        bridge: bridge,
        isDarkThemeProvider: () => false,
      );
      addTearDown(controller.dispose);

      await controller.initialize();
      expect(controller.localDisplays, hasLength(2));
      expect(controller.state.status, VibeKvmStatus.idle);
      expect(bridge.statusBarUpdates, isNotEmpty);

      // Save layout persists via kvm_update_layout + updates options.
      const customLayout = VibeKvmLayoutConfig(
        targetDisplayId: 2,
        edge: VibeKvmEdge.right,
        cornerDeadzonePx: 60,
        toggleHotkey: kDefaultVibeKvmToggleHotkey,
      );
      await controller.saveLayout(
        '111222333',
        customLayout,
        preferThunderboltBridge: true,
        dragDropEnabled: false,
      );
      expect(controller.hasSavedLayout('111222333'), isTrue);
      expect(bridge.options[kOptionVibeKvmDragDrop], 'N');
      expect(
        bridge.commands.any((c) => c.$1 == 'kvm_update_layout'),
        isTrue,
      );

      // Simulate active_local -> active_remote on high-latency relay (>60ms).
      bridge.stateListener!({
        'name': 'kvm_state',
        'status': 'active_local',
        'peer_id': '111222333',
        'peer_name': 'Company MacBook Pro',
        'focus': 'local',
        'route': 'relay',
        'rtt_ms': 146,
        'local_displays': _dualLocalDisplays.map((d) => d.toJson()).toList(),
        'remote_displays': _dualRemoteDisplays.map((d) => d.toJson()).toList(),
        'layout': customLayout.toJson(),
      });
      expect(controller.state.status, VibeKvmStatus.activeLocal);
      expect(controller.remoteDisplaysForPeer('111222333'), hasLength(2));

      // First switch to remote emits one-shot relay_warn capsule.
      bridge.stateListener!({
        'name': 'kvm_state',
        'status': 'active_remote',
        'peer_id': '111222333',
        'peer_name': 'Company MacBook Pro',
        'focus': 'remote',
        'route': 'relay',
        'rtt_ms': 146,
        'local_displays': _dualLocalDisplays.map((d) => d.toJson()).toList(),
        'remote_displays': _dualRemoteDisplays.map((d) => d.toJson()).toList(),
        'layout': customLayout.toJson(),
      });
      expect(bridge.showGlowCalls, hasLength(1));
      expect(bridge.showGlowCalls.last['capsuleTone'], 'relay_warn');
      expect(bridge.showGlowCalls.last['displayId'], 2);
      expect(bridge.showGlowCalls.last['edge'], 'right');
      expect(bridge.statusBarUpdates.last['shortPeerName'], 'MBP');
      expect(bridge.statusBarUpdates.last['status'], 'active_remote');

      // Hard escape back to local emits coral escape capsule.
      bridge.stateListener!({
        'name': 'kvm_state',
        'status': 'active_local',
        'peer_id': '111222333',
        'peer_name': 'Company MacBook Pro',
        'focus': 'local',
        'route': 'relay',
        'rtt_ms': 146,
        'local_displays': _dualLocalDisplays.map((d) => d.toJson()).toList(),
        'remote_displays': _dualRemoteDisplays.map((d) => d.toJson()).toList(),
        'layout': customLayout.toJson(),
        'last_focus_reason': 'hard_escape',
      });
      expect(bridge.hideGlowCalls, hasLength(1));
      expect(bridge.hideGlowCalls.last['capsuleTone'], 'escape');

      // Second switch to remote on same session uses normal remote tone (no repeat relay warning).
      bridge.stateListener!({
        'name': 'kvm_state',
        'status': 'active_remote',
        'peer_id': '111222333',
        'peer_name': 'Company MacBook Pro',
        'focus': 'remote',
        'route': 'relay',
        'rtt_ms': 146,
        'local_displays': _dualLocalDisplays.map((d) => d.toJson()).toList(),
        'remote_displays': _dualRemoteDisplays.map((d) => d.toJson()).toList(),
        'layout': customLayout.toJson(),
      });
      expect(bridge.showGlowCalls, hasLength(2));
      expect(bridge.showGlowCalls.last['capsuleTone'], 'remote');
    });

    test(
        'reloads saved peer layouts from LocalConfig even when daemon Config options are empty',
        () async {
      final bridge = _FakeKvmBridge(
        localDisplaysJson: jsonEncode(
          _dualLocalDisplays.map((d) => d.toJson()).toList(),
        ),
      );
      const savedLayout = VibeKvmLayoutConfig(
        targetDisplayId: 1,
        edge: VibeKvmEdge.left,
        scrollInvert: true,
        scrollMultiplier: 0.25,
        toggleHotkey: VibeKvmHotkey(keycode: 37, control: true, option: true),
      );
      bridge.localOptions[kOptionVibeKvmConfigJson] = jsonEncode({
        '111222333': savedLayout.toJson(),
      });
      // Daemon-synced Config options intentionally empty.
      bridge.options[kOptionVibeKvmConfigJson] = '';

      final controller = VibeKvmController(bridge: bridge);
      addTearDown(controller.dispose);
      await controller.initialize();

      expect(controller.hasSavedLayout('111222333'), isTrue);
      final restored = controller.layoutForPeer('111222333');
      expect(restored.targetDisplayId, 1);
      expect(restored.edge, VibeKvmEdge.left);
      expect(restored.scrollInvert, isTrue);
      expect(restored.scrollMultiplier, closeTo(0.25, 0.001));
      expect(restored.toggleHotkey?.keycode, 37);
    });
  });

  group('VibeKvm K4 drag progress, commands & bilingual error mapping', () {
    test('parses drag_progress fields, clamps fraction, distinguishes active/terminal, and handles null',
        () {
      // Null drag_progress in state JSON.
      final withoutDrag = VibeKvmState.fromJson({
        'status': 'active_remote',
        'peer_id': '111222333',
        'drag_progress': null,
      });
      expect(withoutDrag.dragProgress, isNull);

      // Full active transferring payload.
      final transferring = VibeKvmState.fromJson({
        'status': 'active_remote',
        'peer_id': '111222333',
        'drag_progress': {
          'drag_id': 'drag-uuid-001',
          'direction': 'outgoing',
          'phase': 'transferring',
          'file_count': 3,
          'primary_file_name': 'screenshot.png',
          'bytes_transferred': 102400,
          'total_bytes': 204800,
          'speed_bps': 28000000,
          'eager_transfer': true,
          'error_code': null,
        },
      });
      final dp = transferring.dragProgress;
      expect(dp, isNotNull);
      expect(dp!.dragId, 'drag-uuid-001');
      expect(dp.direction, VibeKvmDragDirection.outgoing);
      expect(dp.phase, VibeKvmDragPhase.transferring);
      expect(dp.fileCount, 3);
      expect(dp.primaryFileName, 'screenshot.png');
      expect(dp.bytesTransferred, 102400);
      expect(dp.totalBytes, 204800);
      expect(dp.speedBps, 28000000);
      expect(dp.eagerTransfer, isTrue);
      expect(dp.errorCode, isNull);
      expect(dp.fraction, closeTo(0.5, 0.0001));
      expect(dp.isActive, isTrue);
      expect(dp.isTerminal, isFalse);

      // Incoming + overflow bytes clamped to 1.0 + non-eager.
      final overflow = VibeKvmDragProgress.fromJson({
        'drag_id': 'drag-uuid-002',
        'direction': 'incoming',
        'phase': 'dragging',
        'file_count': 1,
        'primary_file_name': 'archive.tar.gz',
        'bytes_transferred': 500000,
        'total_bytes': 200000,
        'speed_bps': 1000000,
        'eager_transfer': false,
      });
      expect(overflow.direction, VibeKvmDragDirection.incoming);
      expect(overflow.eagerTransfer, isFalse);
      expect(overflow.fraction, 1.0);
      expect(overflow.isActive, isTrue);
      expect(overflow.isTerminal, isFalse);

      // Zero total_bytes: 0.0 while preparing, 1.0 when completed.
      final preparingZero = VibeKvmDragProgress.fromJson({
        'drag_id': 'drag-uuid-003',
        'phase': 'preparing',
        'bytes_transferred': -50,
        'total_bytes': 0,
      });
      expect(preparingZero.bytesTransferred, 0);
      expect(preparingZero.fraction, 0.0);
      expect(preparingZero.isActive, isTrue);
      expect(preparingZero.isTerminal, isFalse);

      final completedZero = VibeKvmDragProgress.fromJson({
        'drag_id': 'drag-uuid-004',
        'phase': 'completed',
        'bytes_transferred': 0,
        'total_bytes': 0,
      });
      expect(completedZero.fraction, 1.0);
      expect(completedZero.isActive, isFalse);
      expect(completedZero.isTerminal, isTrue);

      // Cancelled & error terminal phases.
      final cancelled = VibeKvmDragProgress.fromJson({
        'drag_id': 'drag-uuid-005',
        'phase': 'cancelled',
        'error_code': 'drag_cancelled',
      });
      expect(cancelled.isActive, isFalse);
      expect(cancelled.isTerminal, isTrue);
      expect(cancelled.errorCode, 'drag_cancelled');

      final errored = VibeKvmDragProgress.fromJson({
        'drag_id': 'drag-uuid-006',
        'phase': 'error',
        'error_code': 'drag_size_exceeded',
      });
      expect(errored.isActive, isFalse);
      expect(errored.isTerminal, isTrue);
      expect(errored.errorCode, 'drag_size_exceeded');

      // copyWith(clearDragProgress: true) clears dragProgress cleanly.
      final cleared = transferring.copyWith(clearDragProgress: true);
      expect(cleared.dragProgress, isNull);
      expect(cleared == transferring, isFalse);
    });

    test('cancelDrag dispatches kvm_cancel_drag with explicit or empty dragId',
        () async {
      final bridge = _FakeKvmBridge();
      final controller = VibeKvmController(bridge: bridge);
      addTearDown(controller.dispose);
      await controller.initialize();

      await controller.cancelDrag('drag-uuid-123');
      await controller.cancelDrag();

      expect(
        bridge.commands,
        containsAllInOrder([
          ('kvm_cancel_drag', 'drag-uuid-123'),
          ('kvm_cancel_drag', ''),
        ]),
      );
    });

    test(
        'saveLayout(dragDropEnabled: false/true) persists option and dispatches kvm_set_drag_drop live command',
        () async {
      final bridge = _FakeKvmBridge();
      final controller = VibeKvmController(bridge: bridge);
      addTearDown(controller.dispose);
      await controller.initialize();

      const layout = VibeKvmLayoutConfig(
        targetDisplayId: 1,
        edge: VibeKvmEdge.right,
      );
      await controller.saveLayout(
        '111222333',
        layout,
        dragDropEnabled: false,
      );
      expect(controller.dragDropEnabled, isFalse);
      expect(bridge.options[kOptionVibeKvmDragDrop], 'N');
      expect(bridge.commands, contains(('kvm_set_drag_drop', 'N')));

      await controller.saveLayout(
        '111222333',
        layout,
        dragDropEnabled: true,
      );
      expect(controller.dragDropEnabled, isTrue);
      expect(bridge.options[kOptionVibeKvmDragDrop], 'Y');
      expect(bridge.commands, contains(('kvm_set_drag_drop', 'Y')));
    });

    test('initialize syncs persisted kOptionVibeKvmDragDrop value to Rust live',
        () async {
      final bridge = _FakeKvmBridge();
      bridge.options[kOptionVibeKvmDragDrop] = 'N';
      final controller = VibeKvmController(bridge: bridge);
      addTearDown(controller.dispose);
      await controller.initialize();

      expect(controller.dragDropEnabled, isFalse);
      expect(bridge.commands, contains(('kvm_set_drag_drop', 'N')));
    });

    test(
        'formatVibeKvmDragError returns distinct non-empty localized strings for all 7 error codes in ZH and EN',
        () {
      const errorCodes = [
        'drag_too_many_files',
        'drag_size_exceeded',
        'drag_folder_too_large',
        'drag_symlink_rejected',
        'drag_permission_denied',
        'drag_cancelled',
        'drag_failed',
      ];

      for (final strings in [VibeL10n.zhCn, VibeL10n.en]) {
        final mapped = errorCodes
            .map((code) => formatVibeKvmDragError(strings, code))
            .toList(growable: false);
        for (final msg in mapped) {
          expect(msg.trim(), isNotEmpty);
        }
        expect(mapped.toSet(), hasLength(errorCodes.length));
        expect(
          formatVibeKvmDragError(strings, null),
          strings.kvmDragErrorFailed,
        );
        expect(
          formatVibeKvmDragError(strings, 'unknown_code'),
          strings.kvmDragErrorFailed,
        );
      }

      // ZH and EN strings differ from each other.
      for (final code in errorCodes) {
        expect(
          formatVibeKvmDragError(VibeL10n.zhCn, code),
          isNot(equals(formatVibeKvmDragError(VibeL10n.en, code))),
        );
      }
    });
  });

  group('VibeKvm K6 formatting helpers & drag progress overlay orchestration', () {
    test('formatVibeKvmTransferSpeed, ByteProgress, RouteTag, DragTitle & peer_unsupported',
        () {
      // Speed formatting
      expect(formatVibeKvmTransferSpeed(0), '');
      expect(formatVibeKvmTransferSpeed(-10), '');
      expect(formatVibeKvmTransferSpeed(512 * 1024), '512 KB/s');
      expect(
        formatVibeKvmTransferSpeed((28.4 * 1024 * 1024).round()),
        '28.4 MB/s',
      );
      expect(formatVibeKvmTransferSpeed(840 * 1024 * 1024), '840 MB/s');

      // Byte progress formatting
      expect(formatVibeKvmByteProgress(0, 0), '');
      expect(
        formatVibeKvmByteProgress(124 * 1024 * 1024, 320 * 1024 * 1024),
        '124 / 320 MB',
      );
      expect(
        formatVibeKvmByteProgress(512 * 1024, (1.2 * 1024 * 1024).round()),
        '512 KB / 1.2 MB',
      );

      // Route tags
      expect(formatVibeKvmRouteTag(VibeL10n.zhCn, 'thunderbolt'), '⚡ 雷雳');
      expect(formatVibeKvmRouteTag(VibeL10n.en, 'thunderbolt'), '⚡ TB');
      expect(formatVibeKvmRouteTag(VibeL10n.zhCn, 'lan'), 'LAN');
      expect(formatVibeKvmRouteTag(VibeL10n.en, 'p2p'), 'P2P');
      expect(formatVibeKvmRouteTag(VibeL10n.zhCn, 'relay'), '中继');
      expect(formatVibeKvmRouteTag(VibeL10n.en, 'relay'), 'Relay');
      expect(formatVibeKvmRouteTag(VibeL10n.en, ''), '');

      // Drag title formatting
      const single = VibeKvmDragProgress(
        dragId: 'd1',
        fileCount: 1,
        primaryFileName: 'demo.mov',
      );
      expect(formatVibeKvmDragTitle(VibeL10n.zhCn, single), 'demo.mov');
      const multi = VibeKvmDragProgress(
        dragId: 'd2',
        fileCount: 4,
        primaryFileName: 'shot.png',
      );
      expect(formatVibeKvmDragTitle(VibeL10n.zhCn, multi), 'shot.png 等 4 项');
      expect(formatVibeKvmDragTitle(VibeL10n.en, multi), 'shot.png + 3 more');
      const empty = VibeKvmDragProgress(dragId: 'd3', fileCount: 1);
      expect(
        formatVibeKvmDragTitle(VibeL10n.en, empty),
        VibeL10n.en.kvmDragPhaseTransferring,
      );

      // peer_unsupported maps to distinct localized ZH & EN messages
      const unsupportedState = VibeKvmState(
        status: VibeKvmStatus.error,
        errorCode: 'peer_unsupported',
      );
      final zhErr = formatVibeKvmErrorMessage(VibeL10n.zhCn, unsupportedState);
      final enErr = formatVibeKvmErrorMessage(VibeL10n.en, unsupportedState);
      expect(zhErr, VibeL10n.zhCn.kvmErrorPeerUnsupported);
      expect(enErr, VibeL10n.en.kvmErrorPeerUnsupported);
      expect(zhErr, isNot(equals(enErr)));
    });

    test(
        'large (>=50MB) or non-eager drag shows overlay immediately with speed + route tag and auto-hides on completed',
        () async {
      VibeL10n.setTestLocale(VibeLocale.zhCn);
      final bridge = _FakeKvmBridge(
        localDisplaysJson: jsonEncode(
          _dualLocalDisplays.map((d) => d.toJson()).toList(),
        ),
      );
      final controller = VibeKvmController(
        bridge: bridge,
        isDarkThemeProvider: () => true,
        slowDragOverlayDelay: const Duration(milliseconds: 40),
      );
      addTearDown(controller.dispose);
      await controller.initialize();

      // Non-eager Promise drag starts in `dragging` before drop -> must NOT flash 0% bar.
      bridge.stateListener!({
        'status': 'active_remote',
        'peer_id': '111222333',
        'peer_name': 'Work MacBook Pro',
        'route': 'thunderbolt',
        'rtt_ms': 0,
        'drag_progress': {
          'drag_id': 'drag-tb-1',
          'phase': 'dragging',
          'file_count': 1,
          'primary_file_name': 'archive.zip',
          'bytes_transferred': 0,
          'total_bytes': 120 * 1024 * 1024,
          'speed_bps': 0,
          'eager_transfer': false,
        },
      });
      expect(bridge.updateDragProgressCalls, isEmpty);

      // User drops -> `transferring` starts -> immediately pushes overlay with Thunderbolt tag.
      bridge.stateListener!({
        'status': 'active_remote',
        'peer_id': '111222333',
        'peer_name': 'Work MacBook Pro',
        'route': 'thunderbolt',
        'rtt_ms': 0,
        'drag_progress': {
          'drag_id': 'drag-tb-1',
          'phase': 'transferring',
          'file_count': 1,
          'primary_file_name': 'archive.zip',
          'bytes_transferred': 60 * 1024 * 1024,
          'total_bytes': 120 * 1024 * 1024,
          'speed_bps': 840 * 1024 * 1024,
          'eager_transfer': false,
        },
      });
      expect(bridge.updateDragProgressCalls, hasLength(1));
      final payload = bridge.updateDragProgressCalls.last;
      expect(payload['dragId'], 'drag-tb-1');
      expect(payload['title'], 'archive.zip');
      expect(payload['subtitle'], '840 MB/s · ⚡ 雷雳');
      expect(payload['percentText'], '50%');
      expect(payload['fraction'], closeTo(0.5, 0.001));
      expect(payload['phase'], 'transferring');
      expect(payload['isDark'], isTrue);
      expect(payload['isThunderbolt'], isTrue);
      expect(payload['autoHideDelayMs'], 0);

      // Completed sends final 100% payload with 1500ms autoHideDelayMs.
      bridge.stateListener!({
        'status': 'active_remote',
        'peer_id': '111222333',
        'peer_name': 'Work MacBook Pro',
        'route': 'thunderbolt',
        'rtt_ms': 0,
        'drag_progress': {
          'drag_id': 'drag-tb-1',
          'phase': 'completed',
          'file_count': 1,
          'primary_file_name': 'archive.zip',
          'bytes_transferred': 120 * 1024 * 1024,
          'total_bytes': 120 * 1024 * 1024,
          'speed_bps': 840 * 1024 * 1024,
          'eager_transfer': false,
        },
      });
      expect(bridge.updateDragProgressCalls, hasLength(2));
      final done = bridge.updateDragProgressCalls.last;
      expect(done['phase'], 'completed');
      expect(done['fraction'], 1.0);
      expect(done['percentText'], '100%');
      expect(done['subtitle'], VibeL10n.zhCn.kvmDragStatusCompleted);
      expect(done['autoHideDelayMs'], 1500);
    });

    test(
        'fast small eager transfer never flashes overlay; slow small eager transfer shows overlay and hides on cancel',
        () async {
      VibeL10n.setTestLocale(VibeLocale.en);
      final bridge = _FakeKvmBridge();
      final controller = VibeKvmController(
        bridge: bridge,
        isDarkThemeProvider: () => false,
        slowDragOverlayDelay: const Duration(milliseconds: 50),
      );
      addTearDown(controller.dispose);
      await controller.initialize();

      // 1) Fast small eager transfer completes before 50ms -> ZERO overlay calls.
      bridge.stateListener!({
        'status': 'active_remote',
        'peer_id': '111222333',
        'route': 'lan',
        'drag_progress': {
          'drag_id': 'fast-small',
          'phase': 'transferring',
          'file_count': 1,
          'primary_file_name': 'note.md',
          'bytes_transferred': 1024,
          'total_bytes': 4096,
          'speed_bps': 10 * 1024 * 1024,
          'eager_transfer': true,
        },
      });
      expect(bridge.updateDragProgressCalls, isEmpty);

      bridge.stateListener!({
        'status': 'active_remote',
        'peer_id': '111222333',
        'route': 'lan',
        'drag_progress': {
          'drag_id': 'fast-small',
          'phase': 'dragging',
          'file_count': 1,
          'primary_file_name': 'note.md',
          'bytes_transferred': 4096,
          'total_bytes': 4096,
          'eager_transfer': true,
        },
      });
      bridge.stateListener!({
        'status': 'active_remote',
        'peer_id': '111222333',
        'route': 'lan',
        'drag_progress': {
          'drag_id': 'fast-small',
          'phase': 'completed',
          'file_count': 1,
          'primary_file_name': 'note.md',
          'bytes_transferred': 4096,
          'total_bytes': 4096,
          'eager_transfer': true,
        },
      });
      await Future<void>.delayed(const Duration(milliseconds: 80));
      expect(bridge.updateDragProgressCalls, isEmpty);
      expect(bridge.hideDragProgressCalls, 0);

      // 2) Slow small eager transfer stays in transferring past 50ms -> shows overlay, then hides on cancel.
      bridge.stateListener!({
        'status': 'active_remote',
        'peer_id': '111222333',
        'route': 'lan',
        'drag_progress': {
          'drag_id': 'slow-small',
          'phase': 'transferring',
          'file_count': 2,
          'primary_file_name': 'design.fig',
          'bytes_transferred': 5 * 1024 * 1024,
          'total_bytes': 20 * 1024 * 1024,
          'speed_bps': 28 * 1024 * 1024,
          'eager_transfer': true,
        },
      });
      expect(bridge.updateDragProgressCalls, isEmpty);
      await Future<void>.delayed(const Duration(milliseconds: 80));
      expect(bridge.updateDragProgressCalls, hasLength(1));
      expect(bridge.updateDragProgressCalls.last['title'], 'design.fig + 1 more');
      expect(bridge.updateDragProgressCalls.last['subtitle'], '28.0 MB/s · LAN');

      bridge.stateListener!({
        'status': 'active_remote',
        'peer_id': '111222333',
        'route': 'lan',
        'drag_progress': {
          'drag_id': 'slow-small',
          'phase': 'cancelled',
          'file_count': 2,
          'primary_file_name': 'design.fig',
          'eager_transfer': true,
        },
      });
      expect(bridge.hideDragProgressCalls, 1);
    });

    test(
        'error phase hides visible drag overlay and invokes onDragFeedback once with localized error',
        () async {
      VibeL10n.setTestLocale(VibeLocale.zhCn);
      final bridge = _FakeKvmBridge();
      final feedbackCalls = <(String, bool)>[];
      final controller = VibeKvmController(
        bridge: bridge,
        onDragFeedback: (msg, {required bool isError}) {
          feedbackCalls.add((msg, isError));
        },
      );
      addTearDown(controller.dispose);
      await controller.initialize();

      // Start large drag so overlay is shown.
      bridge.stateListener!({
        'status': 'active_local',
        'peer_id': '111222333',
        'route': 'lan',
        'drag_progress': {
          'drag_id': 'err-drag-1',
          'phase': 'transferring',
          'file_count': 1,
          'primary_file_name': 'huge.dmg',
          'bytes_transferred': 10 * 1024 * 1024,
          'total_bytes': 100 * 1024 * 1024,
          'eager_transfer': false,
        },
      });
      expect(bridge.updateDragProgressCalls, hasLength(1));

      // Emit error twice with same dragId+errorCode -> deduplicated to 1 toast, overlay hidden once, glow untouched.
      for (var i = 0; i < 2; i++) {
        bridge.stateListener!({
          'status': 'active_local',
          'peer_id': '111222333',
          'route': 'lan',
          'drag_progress': {
            'drag_id': 'err-drag-1',
            'phase': 'error',
            'file_count': 1,
            'primary_file_name': 'huge.dmg',
            'error_code': 'drag_size_exceeded',
          },
        });
      }
      expect(bridge.hideDragProgressCalls, 1);
      expect(bridge.hideGlowCalls, isEmpty);
      expect(feedbackCalls, hasLength(1));
      expect(feedbackCalls.single.$1, VibeL10n.zhCn.kvmDragErrorSizeExceeded);
      expect(feedbackCalls.single.$2, isTrue);
    });
  });

  group('VibeKvmSetupDialog widget tests', () {
    Future<VibeKvmSetupResult?> openDialog(
      WidgetTester tester, {
      required ThemeData theme,
      required VibeLocale locale,
      bool isLiveSession = false,
    }) async {
      VibeL10n.setTestLocale(locale);
      tester.view.physicalSize = const Size(1280, 820);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      VibeKvmSetupResult? captured;
      await tester.pumpWidget(
        VibeL10nScope(
          locale: locale,
          child: MaterialApp(
            theme: theme,
            home: Builder(
              builder: (ctx) => Scaffold(
                body: Center(
                  child: ElevatedButton(
                    onPressed: () async {
                      captured = await showVibeKvmSetupDialog(
                        ctx,
                        peerId: '111222333',
                        peerName: 'Work MacBook Pro',
                        localDisplays: _dualLocalDisplays,
                        remoteDisplays: _dualRemoteDisplays,
                        initialLayout: const VibeKvmLayoutConfig(
                          targetDisplayId: 2,
                          edge: VibeKvmEdge.right,
                          toggleHotkey: kDefaultVibeKvmToggleHotkey,
                        ),
                        initialPreferThunderbolt: true,
                        initialDragDropEnabled: true,
                        isLiveSession: isLiveSession,
                      );
                    },
                    child: const Text('Open'),
                  ),
                ),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('Open'));
      await tester.pumpAndSettle();
      return captured;
    }

    testWidgets(
        'supports two-way dropdown/edge sync, blocks internal seam, and snaps on drag',
        (tester) async {
      VibeKvmSetupResult? result;
      VibeL10n.setTestLocale(VibeLocale.zhCn);
      tester.view.physicalSize = const Size(1280, 820);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      await tester.pumpWidget(
        VibeL10nScope(
          locale: VibeLocale.zhCn,
          child: MaterialApp(
            theme: MyTheme.lightTheme,
            home: Builder(
              builder: (ctx) => Scaffold(
                body: Center(
                  child: ElevatedButton(
                    onPressed: () async {
                      result = await showVibeKvmSetupDialog(
                        ctx,
                        peerId: '111222333',
                        peerName: 'Work MacBook Pro',
                        localDisplays: _dualLocalDisplays,
                        remoteDisplays: _dualRemoteDisplays,
                        initialLayout: const VibeKvmLayoutConfig(
                          targetDisplayId: 2,
                          edge: VibeKvmEdge.right,
                          toggleHotkey: kDefaultVibeKvmToggleHotkey,
                        ),
                        initialPreferThunderbolt: true,
                        initialDragDropEnabled: true,
                      );
                    },
                    child: const Text('Open'),
                  ),
                ),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('Open'));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('vibe-kvm-setup-dialog')), findsOneWidget);

      // Display 2 left edge is an internal seam -> tapping it should NOT change edge.
      await tester.tap(find.byKey(const ValueKey('vibe-kvm-edge-left')));
      await tester.pumpAndSettle();

      // Switch exit display to Display 1 by clicking its tile on the canvas;
      // its right edge is blocked so it auto-adjusts to an open edge.
      await tester.tap(find.byKey(const ValueKey('vibe-kvm-local-display-1')));
      await tester.pumpAndSettle();

      // Now select Top edge on Display 1.
      await tester.tap(find.byKey(const ValueKey('vibe-kvm-edge-top')));
      await tester.pumpAndSettle();

      // Drag remote display group far to the left so it snaps to Display 1's Left edge.
      final remoteGroup = find.byKey(const ValueKey('vibe-kvm-remote-drag-group'));
      await tester.drag(remoteGroup, const Offset(-320, 40));
      await tester.pumpAndSettle();

      // Save and start.
      await tester.tap(find.byKey(const ValueKey('vibe-kvm-setup-save-and-start')));
      await tester.pumpAndSettle();

      expect(result, isNotNull);
      expect(result!.startOrApplyLive, isTrue);
      expect(result!.layout.targetDisplayId, 1);
      expect(result!.layout.edge, VibeKvmEdge.left);
    });

    testWidgets('rejects hard escape combo Ctrl+Opt+Cmd+Esc in hotkey recorder',
        (tester) async {
      await openDialog(
        tester,
        theme: MyTheme.darkTheme,
        locale: VibeLocale.en,
        isLiveSession: true,
      );
      expect(find.byKey(const ValueKey('vibe-kvm-setup-dialog')), findsOneWidget);

      // Enter recording mode.
      await tester.tap(find.byKey(const ValueKey('vibe-kvm-hotkey-recorder')));
      await tester.pumpAndSettle();

      // Press Ctrl + Opt + Cmd + Esc.
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.altLeft);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();

      expect(find.byKey(const ValueKey('vibe-kvm-hotkey-error')), findsOneWidget);

      await tester.sendKeyUpEvent(LogicalKeyboardKey.escape);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.altLeft);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pumpAndSettle();

      // Zero RenderFlex overflow exceptions in Dark + English long text.
      expect(tester.takeException(), isNull);
    });

    testWidgets(
        'clamps contract-valid scrollMultiplier values [0.25, 4.0] cleanly when expanding advanced tuning',
        (tester) async {
      for (final mult in const [0.25, 4.0]) {
        VibeL10n.setTestLocale(VibeLocale.en);
        tester.view.physicalSize = const Size(1280, 820);
        tester.view.devicePixelRatio = 1.0;

        await tester.pumpWidget(
          VibeL10nScope(
            locale: VibeLocale.en,
            child: MaterialApp(
              theme: MyTheme.lightTheme,
              home: Scaffold(
                body: VibeKvmSetupDialog(
                  key: ValueKey('vibe-kvm-adv-clamp-$mult'),
                  peerId: '111222333',
                  peerName: 'Work MacBook Pro',
                  localDisplays: _dualLocalDisplays,
                  remoteDisplays: _dualRemoteDisplays,
                  initialLayout: VibeKvmLayoutConfig(
                    targetDisplayId: 2,
                    edge: VibeKvmEdge.right,
                    scrollMultiplier: mult,
                  ),
                  initialPreferThunderbolt: true,
                  initialDragDropEnabled: true,
                ),
              ),
            ),
          ),
        );

        final toggleFinder =
            find.byKey(const ValueKey('vibe-kvm-advanced-toggle'));
        await tester.ensureVisible(toggleFinder);
        await tester.pumpAndSettle();
        await tester.tap(toggleFinder);
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey('vibe-kvm-adv-scroll-speed')),
          findsOneWidget,
        );
        expect(tester.takeException(), isNull);
      }
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    testWidgets(
        'K6 advanced tuning renders all 5 controls, syncs corner deadzone switch, resets defaults, clamps out-of-range values, and submits cleanly in ZH/EN & Light/Dark',
        (tester) async {
      // 1) Out-of-range persisted values clamp cleanly without Slider assertions.
      for (final (locale, theme) in [
        (VibeLocale.zhCn, MyTheme.lightTheme),
        (VibeLocale.en, MyTheme.darkTheme),
      ]) {
        VibeL10n.setTestLocale(locale);
        tester.view.physicalSize = const Size(1280, 860);
        tester.view.devicePixelRatio = 1.0;

        await tester.pumpWidget(
          VibeL10nScope(
            locale: locale,
            child: MaterialApp(
              theme: theme,
              home: Scaffold(
                body: VibeKvmSetupDialog(
                  key: ValueKey('vibe-kvm-k6-clamp-${locale.name}'),
                  peerId: '111222333',
                  peerName: 'Work MacBook Pro',
                  localDisplays: _dualLocalDisplays,
                  remoteDisplays: _dualRemoteDisplays,
                  initialLayout: const VibeKvmLayoutConfig(
                    targetDisplayId: 2,
                    edge: VibeKvmEdge.right,
                    scrollMultiplier: 0.25,
                    edgePushThresholdPx: 1,
                    dwellMs: 500,
                    cornerDeadzonePx: 250,
                  ),
                  initialPreferThunderbolt: true,
                  initialDragDropEnabled: true,
                ),
              ),
            ),
          ),
        );

        final toggleFinder =
            find.byKey(const ValueKey('vibe-kvm-advanced-toggle'));
        await tester.ensureVisible(toggleFinder);
        await tester.pumpAndSettle();
        await tester.tap(toggleFinder);
        await tester.pumpAndSettle();

        expect(
          find.byKey(const ValueKey('vibe-kvm-adv-scroll-invert')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey('vibe-kvm-adv-scroll-speed')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey('vibe-kvm-adv-edge-push-px')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey('vibe-kvm-adv-dwell-ms')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey('vibe-kvm-adv-corner-deadzone-px')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey('vibe-kvm-adv-reset')),
          findsOneWidget,
        );
        expect(tester.takeException(), isNull);
      }

      // 2) Full interactive check: adjust controls, sync deadzone switch, reset, modify again, submit.
      VibeKvmSetupResult? captured;
      VibeL10n.setTestLocale(VibeLocale.zhCn);
      tester.view.physicalSize = const Size(1280, 860);
      tester.view.devicePixelRatio = 1.0;

      await tester.pumpWidget(
        VibeL10nScope(
          locale: VibeLocale.zhCn,
          child: MaterialApp(
            theme: MyTheme.lightTheme,
            home: Builder(
              builder: (ctx) => Scaffold(
                body: Center(
                  child: ElevatedButton(
                    onPressed: () async {
                      captured = await showVibeKvmSetupDialog(
                        ctx,
                        peerId: '111222333',
                        peerName: 'Work MacBook Pro',
                        localDisplays: _dualLocalDisplays,
                        remoteDisplays: _dualRemoteDisplays,
                        initialLayout: const VibeKvmLayoutConfig(
                          targetDisplayId: 2,
                          edge: VibeKvmEdge.right,
                          scrollInvert: true,
                          scrollMultiplier: 1.8,
                          edgePushThresholdPx: 32,
                          dwellMs: 150,
                          cornerDeadzonePx: 90,
                        ),
                        initialPreferThunderbolt: true,
                        initialDragDropEnabled: true,
                      );
                    },
                    child: const Text('OpenK6'),
                  ),
                ),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('OpenK6'));
      await tester.pumpAndSettle();

      // Summary badge shows all 4 metrics.
      expect(
        find.text('1.8x · 32 px · 150 ms · 90 px'),
        findsOneWidget,
      );

      final toggle = find.byKey(const ValueKey('vibe-kvm-advanced-toggle'));
      await tester.ensureVisible(toggle);
      await tester.pumpAndSettle();
      await tester.tap(toggle);
      await tester.pumpAndSettle();

      // Drag corner deadzone slider all the way left to 0 -> preferences switch turns OFF.
      final deadzoneSlider =
          find.byKey(const ValueKey('vibe-kvm-adv-corner-deadzone-px'));
      await tester.ensureVisible(deadzoneSlider);
      await tester.pumpAndSettle();
      await tester.drag(deadzoneSlider, const Offset(-300, 0));
      await tester.pumpAndSettle();

      final prefDeadzoneSwitch = tester.widget<VibeGlassSwitch>(
        find.byKey(const ValueKey('vibe-kvm-pref-corner-deadzone')),
      );
      expect(prefDeadzoneSwitch.value, isFalse);

      // Tap Reset Defaults -> restores all 5 advanced fields and turns deadzone switch back ON.
      final resetBtn = find.byKey(const ValueKey('vibe-kvm-adv-reset'));
      await tester.ensureVisible(resetBtn);
      await tester.pumpAndSettle();
      await tester.tap(resetBtn);
      await tester.pumpAndSettle();

      expect(
        find.text(
          '1.0x · $kDefaultVibeKvmEdgePushThresholdPx px · $kDefaultVibeKvmDwellMs ms · $kDefaultVibeKvmCornerDeadzonePx px',
        ),
        findsOneWidget,
      );
      final restoredSwitch = tester.widget<VibeGlassSwitch>(
        find.byKey(const ValueKey('vibe-kvm-pref-corner-deadzone')),
      );
      expect(restoredSwitch.value, isTrue);

      // Toggle scroll invert ON and drag all 4 sliders to their max, then submit.
      await tester.tap(find.byKey(const ValueKey('vibe-kvm-adv-scroll-invert')));
      await tester.pumpAndSettle();
      await tester.drag(
        find.byKey(const ValueKey('vibe-kvm-adv-scroll-speed')),
        const Offset(300, 0),
      );
      await tester.drag(
        find.byKey(const ValueKey('vibe-kvm-adv-edge-push-px')),
        const Offset(300, 0),
      );
      await tester.drag(
        find.byKey(const ValueKey('vibe-kvm-adv-dwell-ms')),
        const Offset(300, 0),
      );
      await tester.drag(deadzoneSlider, const Offset(300, 0));
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const ValueKey('vibe-kvm-setup-save-only')));
      await tester.pumpAndSettle();

      expect(captured, isNotNull);
      expect(captured!.startOrApplyLive, isFalse);
      expect(captured!.layout.scrollInvert, isTrue);
      expect(captured!.layout.scrollMultiplier, closeTo(2.0, 0.001));
      expect(captured!.layout.edgePushThresholdPx, 48);
      expect(captured!.layout.dwellMs, 200);
      expect(captured!.layout.cornerDeadzonePx, 120);
      expect(tester.takeException(), isNull);

      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
  });

  group('VibeHomeWorkbenchView Input Share entry & permission dialog', () {
    testWidgets('shows Input Share controls on macOS cards and hides on iOS cards',
        (tester) async {
      VibeL10n.setTestLocale(VibeLocale.en);
      tester.view.physicalSize = const Size(1160, 760);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      final mac = _macDevice();
      final phone = _iosDevice();
      var primaryTapped = false;
      var configTapped = false;

      await tester.pumpWidget(
        VibeL10nScope(
          locale: VibeLocale.en,
          child: MaterialApp(
            theme: MyTheme.lightTheme,
            home: VibeHomeWorkbenchView(
              devices: [mac, phone],
              serverTime: 1700000080,
              isLoading: false,
              isRefreshing: false,
              myId: '999888777',
              gatewayHost: 'vr.example.test:9443',
              svcStatus: SvcStatus.ready,
              svcStopped: false,
              wssEnabled: true,
              isLoggedIn: true,
              userName: 'dev',
              apiServerConfigured: true,
              hasWhitelist: true,
              hasPermanentPassword: true,
              permissions: const VibePermissionSnapshot(
                screenRecording: false,
                accessibility: true,
                inputMonitoring: true,
              ),
              activeNav: VibeHomeNavTab.devices,
              themeMode: ThemeMode.light,
              onSelectNav: (_) {},
              onToggleService: (_) {},
              onRefreshDevices: () {},
              onConnect: (_, __) {},
              onCopyMyId: () {},
              onLogin: () {},
              onLogout: () {},
              onRequestPermission: (_) {},
              onCycleThemeMode: () {},
              settingsBuilder: (_) => const SizedBox(),
              kvmSupported: true,
              kvmState: const VibeKvmState(
                status: VibeKvmStatus.activeRemote,
                peerId: '111222333',
                peerName: 'Work MacBook Pro',
                focus: VibeKvmFocus.remote,
                route: 'thunderbolt',
                rttMs: 0,
              ),
              onKvmPrimaryAction: (_) => primaryTapped = true,
              onKvmConfigure: (_) => configTapped = true,
              onKvmTogglePause: () {},
              onKvmStop: () {},
            ),
          ),
        ),
      );

      expect(find.text('Input Share Active'), findsOneWidget);
      expect(find.byKey(ValueKey('vibe-action-kvm-${mac.id}')), findsOneWidget);
      expect(find.byKey(ValueKey('vibe-action-kvm-${phone.id}')), findsNothing);

      await tester.tap(find.byKey(ValueKey('vibe-action-kvm-${mac.id}')));
      await tester.tap(find.byKey(const Key('vibe_sidebar_kvm')));
      await tester.pump();
      expect(primaryTapped, isTrue);
      expect(configTapped, isTrue);
      expect(tester.takeException(), isNull);
    });

    testWidgets(
      'PG-3 R4 regression: enforces macOS KVM eligibility & kvmSupported across S01, S02b, S03a, and sidebar',
      (tester) async {
        tester.view.physicalSize = const Size(1280, 820);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        final mac = VibeDeviceItem(
          id: '111222333',
          alias: 'Work MacBook Pro',
          hostname: 'work-mbp',
          username: 'dev',
          platform: 'macOS',
          os: 'macOS 15.3',
          cpu: 'Apple M3 Max',
          memory: '64 GB',
          version: '1.5.4',
          inAddressBook: true,
          online: true,
          lastHeartbeatAt: 1700000060,
          presenceSource: VibePresenceSource.vrApi,
          vrApiBacked: true,
        );
        final phone = VibeDeviceItem(
          id: '444555666',
          alias: 'My iPhone',
          hostname: 'iphone',
          username: 'dev',
          platform: 'iOS',
          os: 'iOS 18',
          cpu: 'A18 Pro',
          memory: '8 GB',
          version: '1.5.4',
          inAddressBook: true,
          online: true,
          lastHeartbeatAt: 1700000060,
          presenceSource: VibePresenceSource.vrApi,
          vrApiBacked: true,
        );

        expect(isVibeMacOsKvmEligibleDevice(mac), isTrue);
        expect(isVibeMacOsKvmEligibleDevice(phone), isFalse);

        final primaryTargets = <String>[];
        final configTargets = <String>[];

        Widget buildWorkbench({
          required List<VibeDeviceItem> devices,
          required bool kvmSupported,
        }) =>
            VibeL10nScope(
              locale: VibeLocale.zhCn,
              strings: VibeL10n.zhCn,
              child: MaterialApp(
                theme: MyTheme.lightTheme,
                home: VibeHomeWorkbenchView(
                  devices: devices,
                  serverTime: 1700000080,
                  isLoading: false,
                  isRefreshing: false,
                  myId: '999888777',
                  gatewayHost: 'vr.example.test:9443',
                  svcStatus: SvcStatus.ready,
                  svcStopped: false,
                  wssEnabled: true,
                  isLoggedIn: true,
                  userName: 'tester',
                  apiServerConfigured: true,
                  hasWhitelist: true,
                  hasPermanentPassword: true,
                  permissions: const VibePermissionSnapshot(
                    screenRecording: true,
                    accessibility: true,
                    inputMonitoring: true,
                  ),
                  activeNav: VibeHomeNavTab.devices,
                  themeMode: ThemeMode.light,
                  onSelectNav: (_) {},
                  onToggleService: (_) {},
                  onRefreshDevices: () {},
                  onConnect: (_, __) {},
                  onCopyMyId: () {},
                  onLogin: () {},
                  onLogout: () {},
                  onRequestPermission: (_) {},
                  onCycleThemeMode: () {},
                  settingsBuilder: (_) => const SizedBox(),
                  kvmSupported: kvmSupported,
                  onKvmPrimaryAction: (d) => primaryTargets.add(d.id),
                  onKvmConfigure: (d) => configTargets.add(d.id),
                ),
              ),
            );

        // 1. Account with Mac + iPhone (kvmSupported: true): select iPhone on S01.
        await tester.pumpWidget(
          buildWorkbench(devices: [mac, phone], kvmSupported: true),
        );
        await tester.pumpAndSettle();

        await tester.tap(find.byKey(VibeDetachedGlassSidebar.deviceNavKey(phone.id)));
        await tester.pumpAndSettle();

        // S01 dock omits KVM chip for iPhone.
        expect(find.byKey(ValueKey('vibe-action-kvm-${phone.id}')), findsNothing);

        // S03a Quick Tools omits both KVM tool row and KVM topology row for iPhone.
        await tester.tap(find.byKey(VibeDeviceHeroStageView.moreToolsBtnKey));
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey('vibe-quick-tool-row-kvm')), findsNothing);
        expect(
          find.text(VibeL10n.zhCn.workbenchQuickToolsKvmLayoutTitle),
          findsNothing,
        );
        await tester.tapAt(const Offset(10, 10));
        await tester.pumpAndSettle();

        // Clicking sidebar KVM while iPhone is selected routes to eligible Mac, NEVER iPhone.
        await tester.tap(find.byKey(VibeDetachedGlassSidebar.kvmNavKey));
        await tester.pump();
        expect(configTargets, [mac.id]);
        expect(primaryTargets, isEmpty);

        // S02b All Devices shows KVM capsule on Mac card and hides it on iPhone card.
        await tester.tap(find.byKey(VibeDetachedGlassSidebar.allDevicesNavKey));
        await tester.pumpAndSettle();
        expect(
          find.byKey(ValueKey('vibe-all-device-kvm-${mac.id}')),
          findsOneWidget,
        );
        expect(
          find.byKey(ValueKey('vibe-all-device-kvm-${phone.id}')),
          findsNothing,
        );

        // 2. When kvmSupported == false, all 4 KVM entry points are omitted/disabled even for a Mac.
        primaryTargets.clear();
        configTargets.clear();
        await tester.pumpWidget(
          buildWorkbench(devices: [mac], kvmSupported: false),
        );
        await tester.pumpAndSettle();

        // Still on S02b All Devices: KVM capsule on Mac card is now omitted.
        expect(
          find.byKey(ValueKey('vibe-all-device-kvm-${mac.id}')),
          findsNothing,
        );

        // Switch to S01 Mac detail: dock chip, sidebar badge/action, and S03a rows all omit/disable KVM.
        await tester.tap(find.byKey(VibeDetachedGlassSidebar.deviceNavKey(mac.id)));
        await tester.pumpAndSettle();

        expect(find.byKey(ValueKey('vibe-action-kvm-${mac.id}')), findsNothing);
        expect(
          find.text(VibeL10n.zhCn.workbenchStatusReadyBadge),
          findsNothing,
        );
        await tester.tap(find.byKey(VibeDetachedGlassSidebar.kvmNavKey));
        await tester.pump();
        expect(configTargets, isEmpty);
        expect(primaryTargets, isEmpty);

        await tester.tap(find.byKey(VibeDeviceHeroStageView.moreToolsBtnKey));
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey('vibe-quick-tool-row-kvm')), findsNothing);
        expect(
          find.text(VibeL10n.zhCn.workbenchQuickToolsKvmLayoutTitle),
          findsNothing,
        );
      },
    );

    testWidgets(
        'permission dialog checks Accessibility & Input Monitoring without falsely requiring Screen Recording',
        (tester) async {
      VibeL10n.setTestLocale(VibeLocale.zhCn);
      var currentPerms = const VibePermissionSnapshot(
        screenRecording: false,
        accessibility: false,
        inputMonitoring: false,
      );
      bool? dialogResult;

      await tester.pumpWidget(
        VibeL10nScope(
          locale: VibeLocale.zhCn,
          child: MaterialApp(
            theme: MyTheme.lightTheme,
            home: Builder(
              builder: (ctx) => Scaffold(
                body: ElevatedButton(
                  onPressed: () async {
                    dialogResult = await showVibeKvmPermissionDialog(
                      ctx,
                      probePermissions: () => currentPerms,
                      onRequestPermission: (kind) async {
                        if (kind == VibePermissionKind.accessibility) {
                          currentPerms = VibePermissionSnapshot(
                            screenRecording: false,
                            accessibility: true,
                            inputMonitoring: currentPerms.inputMonitoring,
                          );
                        } else if (kind == VibePermissionKind.inputMonitoring) {
                          currentPerms = VibePermissionSnapshot(
                            screenRecording: false,
                            accessibility: currentPerms.accessibility,
                            inputMonitoring: true,
                          );
                        }
                      },
                    );
                  },
                  child: const Text('CheckPerms'),
                ),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('CheckPerms'));
      await tester.pumpAndSettle();

      expect(find.byKey(const ValueKey('vibe-kvm-permission-dialog')), findsOneWidget);
      expect(find.byKey(const ValueKey('vibe-kvm-perm-accessibility')), findsOneWidget);
      expect(find.byKey(const ValueKey('vibe-kvm-perm-input-monitoring')), findsOneWidget);
      expect(
        find.text(VibeL10n.zhCn.kvmPermZeroScreenRecordingNote),
        findsOneWidget,
      );

      // Authorize Accessibility & Input Monitoring (leaving screenRecording == false!)
      await tester.tap(
        find.descendant(
          of: find.byKey(const ValueKey('vibe-kvm-perm-accessibility')),
          matching: find.text(VibeL10n.zhCn.kvmPermOpenSettings),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(
        find.descendant(
          of: find.byKey(const ValueKey('vibe-kvm-perm-input-monitoring')),
          matching: find.text(VibeL10n.zhCn.kvmPermOpenSettings),
        ),
      );
      await tester.pumpAndSettle();

      // Re-check succeeds even with screenRecording == false.
      await tester.tap(find.byKey(const ValueKey('vibe-kvm-perm-recheck')));
      await tester.pumpAndSettle();
      expect(dialogResult, isTrue);
    });
  });
}
