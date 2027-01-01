import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_hbb/common/vibe_control_center_state.dart';
import 'package:flutter_hbb/common/vibe_glass/vibe_glass_theme.dart';
import 'package:flutter_hbb/common/vibe_glass/vibe_glass_widgets.dart';
import 'package:flutter_hbb/common/vibe_l10n/vibe_l10n.dart';
import 'package:flutter_hbb/common/vibe_port_forward_controller.dart';
import 'package:flutter_hbb/desktop/pages/vibe_home_workbench.dart';
import 'package:flutter_hbb/desktop/widgets/vibe_control_center.dart';
import 'package:flutter_hbb/desktop/widgets/vibe_local_settings_panel.dart';
import 'package:flutter_hbb/desktop/widgets/vibe_port_forward_popover.dart';
import 'package:flutter_hbb/models/state_model.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:uuid/uuid.dart';

Widget _wrapApp({
  required Widget child,
  VibeGlassTheme glass = VibeGlassTheme.light,
}) {
  return MaterialApp(
    theme: ThemeData(
      brightness: glass.brightness,
      extensions: [glass],
    ),
    home: Scaffold(body: child),
  );
}

class _FakePortForwardAdapter implements VibePortForwardSessionAdapter {
  _FakePortForwardAdapter({
    List<VibePortForwardEntry>? initialSaved,
    this.mux = false,
  }) : saved = List<VibePortForwardEntry>.from(initialSaved ?? const []);

  final List<VibePortForwardEntry> saved;
  bool mux;
  int startCalls = 0;
  int addCalls = 0;
  final List<VibePortForwardEntry?> initialEntries = [];
  final List<UuidValue> startedSessionIds = [];
  final List<UuidValue> closedSessionIds = [];
  final List<VibePortForwardEntry> addedEntries = [];
  final List<int> removedPorts = [];
  final List<(String, int)> removedSavedPorts = [];
  StreamController<VibePortForwardStreamEvent>? activeStream;
  Object? throwOnStart;
  Completer<void>? startGate;

  int get closeCalls => closedSessionIds.length;

  @override
  List<VibePortForwardEntry> loadSavedEntries(String peerId) =>
      List<VibePortForwardEntry>.from(saved);

  @override
  bool isMuxEnabled() => mux;

  @override
  Future<Stream<VibePortForwardStreamEvent>> startIsolatedTunnelSession({
    required UuidValue sessionId,
    required String peerId,
    required bool forceRelay,
    required String password,
    required bool isSharedPassword,
    required String? connToken,
    required String loginMethod,
    VibePortForwardEntry? initialEntry,
  }) async {
    if (startGate != null) {
      await startGate!.future;
    }
    if (throwOnStart != null) {
      throw throwOnStart!;
    }
    startCalls++;
    startedSessionIds.add(sessionId);
    initialEntries.add(initialEntry);
    if (initialEntry != null &&
        !saved.any((e) => e.localPort == initialEntry.localPort)) {
      saved.add(initialEntry);
    }
    activeStream = StreamController<VibePortForwardStreamEvent>();
    return activeStream!.stream;
  }

  @override
  Future<void> addPortForward({
    required UuidValue sessionId,
    required int localPort,
    required String remoteHost,
    required int remotePort,
  }) async {
    addCalls++;
    final entry = VibePortForwardEntry(
      localPort: localPort,
      remoteHost: remoteHost,
      remotePort: remotePort,
    );
    addedEntries.add(entry);
    if (!saved.any((e) => e.localPort == localPort)) {
      saved.add(entry);
    }
  }

  @override
  Future<void> removePortForward({
    required UuidValue sessionId,
    required int localPort,
  }) async {
    removedPorts.add(localPort);
    saved.removeWhere((e) => e.localPort == localPort);
  }

  @override
  Future<void> removeSavedPortForward({
    required String peerId,
    required int localPort,
  }) async {
    removedSavedPorts.add((peerId, localPort));
    saved.removeWhere((e) => e.localPort == localPort);
  }

  @override
  Future<void> closeSession({required UuidValue sessionId}) async {
    closedSessionIds.add(sessionId);
    await activeStream?.close();
  }
}

void main() {
  group('parseVibeCustomPortInput · strict validation', () {
    test('parses single port, local:remote, and local:host:remote cleanly', () {
      final single = parseVibeCustomPortInput('4000');
      expect(single.isOk, isTrue);
      expect(
        single.entry,
        const VibePortForwardEntry(
          localPort: 4000,
          remoteHost: 'localhost',
          remotePort: 4000,
        ),
      );
      expect(single.entry!.browserUrl, Uri.parse('http://127.0.0.1:4000'));

      final pair = parseVibeCustomPortInput('3001:3000');
      expect(pair.isOk, isTrue);
      expect(
        pair.entry,
        const VibePortForwardEntry(
          localPort: 3001,
          remoteHost: 'localhost',
          remotePort: 3000,
        ),
      );

      final triple = parseVibeCustomPortInput('8443:127.0.0.1:8080');
      expect(triple.isOk, isTrue);
      expect(
        triple.entry,
        const VibePortForwardEntry(
          localPort: 8443,
          remoteHost: '127.0.0.1',
          remotePort: 8080,
        ),
      );
    });

    test('rejects invalid ports 0, 70000, non-numeric, empty, and malformed host', () {
      expect(parseVibeCustomPortInput('').isOk, isFalse);
      expect(parseVibeCustomPortInput('0').isOk, isFalse);
      expect(parseVibeCustomPortInput('70000').isOk, isFalse);
      expect(parseVibeCustomPortInput('-1').isOk, isFalse);
      expect(parseVibeCustomPortInput('abc').isOk, isFalse);
      expect(parseVibeCustomPortInput('3001:70000').isOk, isFalse);
      expect(parseVibeCustomPortInput('3001::3000').isOk, isFalse);
      expect(parseVibeCustomPortInput('1:2:3:4').isOk, isFalse);
    });
  });

  group('VibePortForwardTunnelController · lazy isolated session & lifecycle isolation', () {
    test('lazily starts isolated session on preset toggle, adds/removes ports, opens browser & rejects duplicate port', () async {
      final adapter = _FakePortForwardAdapter(mux: true);
      final launchedUrls = <Uri>[];
      var sidSeq = 0;

      final controller = VibePortForwardTunnelController(
        peerId: '111222333',
        adapter: adapter,
        urlLauncher: (uri) async {
          launchedUrls.add(uri);
          return true;
        },
        sessionIdFactory: () => UuidValue(
          '00000000-0000-4000-8000-00000000000${++sidSeq}',
        ),
      );

      // Loading saved does NOT start a tunnel session.
      controller.loadSaved();
      expect(adapter.startCalls, 0);
      expect(controller.isTunnelRunning, isFalse);
      expect(controller.activeCount, 0);
      expect(controller.muxEnabled, isTrue);

      // Toggling :3000 starts one isolated session atomically with initialEntry(:3000)
      // and zero post-sessionStart addPortForward calls (P1-1 cold-start race fix).
      expect(await controller.togglePreset(3000, true), isTrue);
      expect(adapter.startCalls, 1);
      expect(adapter.addCalls, 0);
      expect(
        adapter.initialEntries,
        const [
          VibePortForwardEntry(
            localPort: 3000,
            remoteHost: 'localhost',
            remotePort: 3000,
          ),
        ],
      );
      expect(controller.isTunnelRunning, isTrue);
      expect(controller.activeCount, 1);
      expect(controller.isPresetActive(3000), isTrue);
      expect(controller.isPresetActive(5173), isFalse);

      // Toggling :5173 reuses the same isolated tunnel session and calls addPortForward once.
      expect(await controller.togglePreset(5173, true), isTrue);
      expect(adapter.startCalls, 1);
      expect(adapter.addCalls, 1);
      expect(controller.activeCount, 2);

      // Duplicate localPort is rejected without invoking addPortForward again.
      expect(await controller.addCustomMapping('3000:4000'), isFalse);
      expect(controller.lastError, contains('3000'));
      expect(adapter.addCalls, 1);
      expect(adapter.addedEntries.length, 1);

      // Adding valid custom mapping succeeds via warm-state addPortForward.
      expect(await controller.addCustomMapping('3001:3000'), isTrue);
      expect(adapter.startCalls, 1);
      expect(adapter.addCalls, 2);
      expect(controller.activeCount, 3);
      expect(controller.customEntries.length, 1);
      expect(controller.customEntries.first.localPort, 3001);

      // Launching browser opens http://127.0.0.1:3000
      expect(await controller.openInBrowser(3000), isTrue);
      expect(launchedUrls, [Uri.parse('http://127.0.0.1:3000')]);

      // Toggling :3000 off removes it cleanly.
      expect(await controller.togglePreset(3000, false), isTrue);
      expect(controller.isPresetActive(3000), isFalse);
      expect(controller.activeCount, 2);

      // Dispose closes the isolated session exactly once (idempotent).
      controller.dispose();
      controller.dispose();
      expect(adapter.closedSessionIds.length, 1);
      expect(adapter.closedSessionIds.single, adapter.startedSessionIds.single);
    });

    test('isolates msgbox errors, password prompts, and close events from main desktop session', () async {
      final adapter = _FakePortForwardAdapter();
      var mainSessionClosed = false;
      var sidSeq = 0;

      final controller = VibePortForwardTunnelController(
        peerId: '111222333',
        adapter: adapter,
        sessionIdFactory: () => UuidValue(
          '00000000-0000-4000-8000-00000000010${++sidSeq}',
        ),
      );

      expect(await controller.togglePreset(3000, true), isTrue);
      expect(controller.isTunnelRunning, isTrue);

      // 1. Inject Rust "Failed to listen on 3000: Address already in use" msgbox
      final parsedListenErr = parseVibePortForwardRawEvent(jsonEncode({
        'name': 'msgbox',
        'type': 'custom-nook-nocancel-hasclose-error',
        'title': 'Error',
        'text': 'Failed to listen on 3000: Address already in use',
      }));
      expect(parsedListenErr, isNotNull);
      adapter.activeStream!.add(parsedListenErr!);
      await Future<void>.delayed(Duration.zero);

      expect(
        controller.lastError,
        'Failed to listen on 3000: Address already in use',
      );
      expect(controller.isTunnelRunning, isTrue);
      expect(mainSessionClosed, isFalse);

      controller.clearError();
      expect(controller.lastError, isNull);

      // 2. Inject isolated 'close' event -> marks tunnel stopped locally, main untouched, recoverable
      adapter.activeStream!.add(parseVibePortForwardRawEvent('close')!);
      await Future<void>.delayed(Duration.zero);

      expect(controller.isTunnelRunning, isFalse);
      expect(controller.activeCount, 0);
      expect(mainSessionClosed, isFalse);

      // Recoverable: toggling :8080 starts a fresh isolated session cleanly.
      expect(await controller.togglePreset(8080, true), isTrue);
      expect(adapter.startCalls, 2);
      expect(controller.isTunnelRunning, isTrue);

      // 3. Inject password prompt msgbox -> surfaces clear local error & closes isolated tunnel only
      adapter.activeStream!.add(
        parseVibePortForwardRawEvent(jsonEncode({
          'name': 'msgbox',
          'type': 'input-password',
          'title': 'Password',
          'text': '',
        }))!,
      );
      await Future<void>.delayed(Duration.zero);

      expect(controller.lastError, VibeL10n.zhCn.pfErrPasswordRequired);
      expect(controller.isTunnelRunning, isFalse);
      expect(mainSessionClosed, isFalse);

      controller.dispose();
    });

    test('removes saved custom port while tunnel is stopped without starting tunnel or reviving later (P1-1)', () async {
      final adapter = _FakePortForwardAdapter(
        initialSaved: const [
          VibePortForwardEntry(
            localPort: 4000,
            remoteHost: 'localhost',
            remotePort: 4000,
          ),
        ],
      );

      final controller = VibePortForwardTunnelController(
        peerId: '111222333',
        adapter: adapter,
      );

      controller.loadSaved();
      expect(controller.isTunnelRunning, isFalse);
      expect(controller.entries.length, 1);
      expect(controller.entries.single.localPort, 4000);

      // Removing saved port while stopped deletes from PeerConfig without starting tunnel.
      expect(await controller.removePort(4000), isTrue);
      expect(adapter.startCalls, 0);
      expect(controller.isTunnelRunning, isFalse);
      expect(adapter.removedSavedPorts, [('111222333', 4000)]);
      expect(adapter.removedPorts, isEmpty);
      expect(controller.entries, isEmpty);

      // Starting tunnel later via a preset MUST NOT revive the deleted :4000 rule.
      expect(await controller.togglePreset(3000, true), isTrue);
      expect(adapter.startCalls, 1);
      expect(controller.isTunnelRunning, isTrue);
      expect(controller.entries.map((e) => e.localPort).toList(), [3000]);

      controller.dispose();
    });

    test('rejects preset toggle with explicit conflict error when local port is occupied by custom rule (P2-1)', () async {
      final adapter = _FakePortForwardAdapter(
        initialSaved: const [
          VibePortForwardEntry(
            localPort: 3000,
            remoteHost: 'localhost',
            remotePort: 8000,
          ),
        ],
      );

      final controller = VibePortForwardTunnelController(
        peerId: '111222333',
        adapter: adapter,
      );

      controller.loadSaved();
      expect(controller.isTunnelRunning, isFalse);

      // Toggling preset :3000 when custom 3000:8000 occupies :3000 fails cleanly without starting tunnel.
      expect(await controller.togglePreset(3000, true), isFalse);
      expect(controller.lastError, contains('本地端口 :3000 已被自定义转发规则占用'));
      expect(adapter.startCalls, 0);
      expect(controller.isTunnelRunning, isFalse);
      expect(adapter.addedEntries, isEmpty);

      // Even after tunnel is active via another preset (:5173), toggling :3000 still reports conflict.
      expect(await controller.togglePreset(5173, true), isTrue);
      expect(controller.isTunnelRunning, isTrue);
      expect(await controller.togglePreset(3000, true), isFalse);
      expect(controller.lastError, contains('本地端口 :3000 已被自定义转发规则占用'));

      controller.dispose();
    });

    test('cold-start togglePreset and addCustomMapping pass initialEntry atomically without duplicate addPortForward (P1-1)', () async {
      // Case A: Cold-start addCustomMapping('4000')
      final customAdapter = _FakePortForwardAdapter();
      final customController = VibePortForwardTunnelController(
        peerId: '111222333',
        adapter: customAdapter,
      );

      expect(await customController.addCustomMapping('4000'), isTrue);
      expect(customAdapter.startCalls, 1);
      expect(customAdapter.addCalls, 0);
      expect(
        customAdapter.initialEntries,
        const [
          VibePortForwardEntry(
            localPort: 4000,
            remoteHost: 'localhost',
            remotePort: 4000,
          ),
        ],
      );
      expect(customController.isTunnelRunning, isTrue);
      expect(customController.activeCount, 1);
      expect(customController.customEntries.single.localPort, 4000);

      // Warm-state togglePreset(5173, true) does not restart tunnel and uses addPortForward once.
      expect(await customController.togglePreset(5173, true), isTrue);
      expect(customAdapter.startCalls, 1);
      expect(customAdapter.addCalls, 1);
      expect(customController.isPresetActive(5173), isTrue);

      // Warm-state addCustomMapping('4001') does not restart tunnel and uses addPortForward once more.
      expect(await customController.addCustomMapping('4001'), isTrue);
      expect(customAdapter.startCalls, 1);
      expect(customAdapter.addCalls, 2);
      expect(customController.activeCount, 3);
      customController.dispose();

      // Case B: Cold-start togglePreset(3000, true) when :3000 is not saved yet,
      // followed by warm-state addCustomMapping('4000').
      final presetAdapter = _FakePortForwardAdapter();
      final presetController = VibePortForwardTunnelController(
        peerId: '111222333',
        adapter: presetAdapter,
      );

      expect(await presetController.togglePreset(3000, true), isTrue);
      expect(presetAdapter.startCalls, 1);
      expect(presetAdapter.addCalls, 0);
      expect(
        presetAdapter.initialEntries,
        const [
          VibePortForwardEntry(
            localPort: 3000,
            remoteHost: 'localhost',
            remotePort: 3000,
          ),
        ],
      );
      expect(presetController.isPresetActive(3000), isTrue);

      expect(await presetController.addCustomMapping('4000'), isTrue);
      expect(presetAdapter.startCalls, 1);
      expect(presetAdapter.addCalls, 1);
      expect(presetController.activeCount, 2);
      presetController.dispose();
    });

    test('disposing controller while cold-start startIsolatedTunnelSession is in flight cleans up session without mutating state', () async {
      final gate = Completer<void>();
      final adapter = _FakePortForwardAdapter()..startGate = gate;
      var notificationsAfterDispose = 0;

      final controller = VibePortForwardTunnelController(
        peerId: '111222333',
        adapter: adapter,
        sessionIdFactory: () =>
            UuidValue('00000000-0000-4000-8000-000000000999'),
      );
      controller.addListener(() {
        if (controller.isDisposed) {
          notificationsAfterDispose++;
        }
      });

      final pending = controller.togglePreset(3000, true);
      await Future<void>.delayed(Duration.zero);

      controller.dispose();
      gate.complete();

      expect(await pending, isFalse);
      expect(adapter.startCalls, 1);
      expect(adapter.addCalls, 0);
      expect(adapter.closeCalls, 1);
      expect(adapter.closedSessionIds.single, adapter.startedSessionIds.single);
      expect(controller.isDisposed, isTrue);
      expect(controller.isTunnelRunning, isFalse);
      expect(controller.activeCount, 0);
      expect(controller.entries, isEmpty);
      expect(controller.lastError, isNull);
      expect(notificationsAfterDispose, 0);
    });
  });

  group('VibePortForwardCardView · M05 Card 1 widget interactions', () {
    testWidgets('renders 3 presets, active/error banners, browser open, and custom port add/remove', (tester) async {
      tester.view.physicalSize = const Size(1280, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      var entries = <VibePortForwardEntry>[];
      var running = false;
      String? errorText = 'Failed to listen on 3000: Address already in use';
      final openedPorts = <int>[];

      await tester.pumpWidget(
        StatefulBuilder(
          builder: (context, setState) => _wrapApp(
            child: Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 468, maxHeight: 680),
                child: VibePortForwardCardView(
                  entries: entries,
                  isTunnelRunning: running,
                  lastError: errorText,
                  onTogglePreset: (port, enabled) {
                    setState(() {
                      if (enabled) {
                        running = true;
                        entries = [
                          ...entries,
                          VibePortForwardEntry(
                            localPort: port,
                            remoteHost: 'localhost',
                            remotePort: port,
                          ),
                        ];
                      } else {
                        entries =
                            entries.where((e) => e.localPort != port).toList();
                      }
                    });
                  },
                  onAddCustomMapping: (raw) async {
                    final parsed = parseVibeCustomPortInput(raw);
                    if (!parsed.isOk) return false;
                    setState(() {
                      running = true;
                      entries = [...entries, parsed.entry!];
                    });
                    return true;
                  },
                  onRemovePort: (port) {
                    setState(() {
                      entries =
                          entries.where((e) => e.localPort != port).toList();
                    });
                  },
                  onOpenInBrowser: openedPorts.add,
                  onDismissError: () => setState(() => errorText = null),
                ),
              ),
            ),
          ),
        ),
      );

      // 3 M05 presets visible (localized via VibeL10n)
      expect(find.text(VibeL10n.zhCn.pfPresetNextJsTitle), findsOneWidget);
      expect(find.text(VibeL10n.zhCn.pfPresetViteTitle), findsOneWidget);
      expect(find.text(VibeL10n.zhCn.pfPresetApiTitle), findsOneWidget);
      expect(find.byType(BackdropFilter), findsNothing);

      // Error banner visible & dismissible
      expect(find.byKey(VibePortForwardCardView.errorBannerKey), findsOneWidget);
      await tester.tap(find.byKey(VibePortForwardCardView.errorDismissButtonKey));
      await tester.pump();
      expect(find.byKey(VibePortForwardCardView.errorBannerKey), findsNothing);

      // Toggle :3000 ON -> active banner updates & browser button appears
      await tester.tap(find.byKey(VibePortForwardCardView.presetSwitchKey(3000)));
      await tester.pump();
      expect(find.text('当前活跃转发：1 个开发服务'), findsOneWidget);
      expect(
        find.byKey(VibePortForwardCardView.presetOpenBrowserKey(3000)),
        findsOneWidget,
      );

      await tester.tap(
        find.byKey(VibePortForwardCardView.presetOpenBrowserKey(3000)),
      );
      await tester.pump();
      expect(openedPorts, [3000]);

      // Add custom port 3001:3000
      await tester.enterText(
        find.byKey(VibePortForwardCardView.customInputKey),
        '3001:3000',
      );
      await tester.tap(find.byKey(VibePortForwardCardView.customAddButtonKey));
      await tester.pump();
      expect(find.text('当前活跃转发：2 个开发服务'), findsOneWidget);
      expect(
        find.byKey(VibePortForwardCardView.customRemoveButtonKey(3001)),
        findsOneWidget,
      );

      // Remove custom port 3001
      await tester.ensureVisible(
        find.byKey(VibePortForwardCardView.customRemoveButtonKey(3001)),
      );
      await tester.tap(
        find.byKey(VibePortForwardCardView.customRemoveButtonKey(3001)),
      );
      await tester.pump();
      expect(find.text('当前活跃转发：1 个开发服务'), findsOneWidget);
    });
  });

  group('VibeHotkeyConfig 7-key & VibeHotkeyEditorDialog M05 Card 2', () {
    test('loads legacy 5-key JSON without wiping user binding when Ctrl+Opt+F collides', () {
      // Old 5-key config where user intentionally bound toggleOrb to Ctrl+Opt+F
      final old5KeyJson = jsonEncode({
        'toggleOrb': const VibeHotkeyBinding(
          keyId: 0x00000066, // keyF
          keyLabel: 'F',
          control: true,
          alt: true,
        ).toJson(),
        'togglePip': VibeHotkeyBinding.defaultTogglePip.toJson(),
        'escapeGrab': VibeHotkeyBinding.defaultEscapeGrab.toJson(),
        'switchDisplayPrev': VibeHotkeyBinding.defaultSwitchDisplayPrev.toJson(),
        'switchDisplayNext': VibeHotkeyBinding.defaultSwitchDisplayNext.toJson(),
      });

      final parsed = VibeHotkeyConfig.fromJsonString(old5KeyJson);
      // User's custom toggleOrb (Ctrl+Opt+F) MUST be preserved!
      expect(parsed.toggleOrb.formatMacKeycaps(), '⌃ ⌥ F');
      // Omitted openFileTransfer defaulted to Ctrl+Opt+F -> collides -> cleared to null!
      expect(parsed.openFileTransfer, isNull);
      // Omitted toggleHud (Ctrl+Opt+N) does not collide -> filled with default!
      expect(parsed.toggleHud, VibeHotkeyBinding.defaultToggleHud);
      expect(parsed.validate(), isNull);
    });

    test('matches openFileTransfer and toggleHud with exact modifiers and roundtrips 7-key JSON', () {
      const config = VibeHotkeyConfig.defaults;
      expect(config.openFileTransfer?.formatMacKeycaps(), '⌃ ⌥ F');
      expect(config.toggleHud?.formatMacKeycaps(), '⌃ ⌥ N');
      expect(config.validate(), isNull);
      expect(VibeHotkeyConfig.fromJsonString(config.toJsonString()), config);

      final fileEvent = const KeyDownEvent(
        physicalKey: PhysicalKeyboardKey.keyF,
        logicalKey: LogicalKeyboardKey.keyF,
        timeStamp: Duration.zero,
      );
      expect(
        config.matchEvent(
          fileEvent,
          pressedKeys: {
            LogicalKeyboardKey.controlLeft,
            LogicalKeyboardKey.altLeft,
            LogicalKeyboardKey.keyF,
          },
        ),
        VibeHotkeyAction.openFileTransfer,
      );

      final hudEvent = const KeyDownEvent(
        physicalKey: PhysicalKeyboardKey.keyN,
        logicalKey: LogicalKeyboardKey.keyN,
        timeStamp: Duration.zero,
      );
      expect(
        config.matchEvent(
          hudEvent,
          pressedKeys: {
            LogicalKeyboardKey.controlLeft,
            LogicalKeyboardKey.altLeft,
            LogicalKeyboardKey.keyN,
          },
        ),
        VibeHotkeyAction.toggleHud,
      );
    });

    testWidgets('records and clears openFileTransfer & toggleHud, rejects conflict, and resets defaults', (tester) async {
      tester.view.physicalSize = const Size(1280, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      VibeHotkeyConfig? saved;
      await tester.pumpWidget(
        _wrapApp(
          child: Builder(
            builder: (ctx) => Center(
              child: ElevatedButton(
                onPressed: () async {
                  saved = await showDialog<VibeHotkeyConfig>(
                    context: ctx,
                    builder: (_) => const VibeHotkeyEditorDialog(
                      initialConfig: VibeHotkeyConfig.defaults,
                      passThroughEnabled: true,
                    ),
                  );
                },
                child: const Text('open_m05_hotkeys'),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('open_m05_hotkeys'));
      await tester.pumpAndSettle();

      // M05 Card 2 copy & passthrough box
      expect(find.text('切换多屏页签'), findsOneWidget);
      expect(find.text('打开双向文件传输'), findsOneWidget);
      expect(find.text('开关常驻网络 HUD'), findsOneWidget);
      expect(
        find.byKey(VibeHotkeyEditorDialog.passthroughInfoBoxKey),
        findsOneWidget,
      );
      expect(find.textContaining('系统级快捷键透传（已开启）'), findsOneWidget);
      expect(find.textContaining('CGEventTap'), findsNothing);

      // Record Ctrl+Opt+D for openFileTransfer
      await tester.ensureVisible(
        find.byKey(VibeHotkeyEditorDialog.fileTransferRecordButtonKey),
      );
      await tester.tap(
        find.byKey(VibeHotkeyEditorDialog.fileTransferRecordButtonKey),
      );
      await tester.pump();
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft, platform: 'macos');
      await tester.sendKeyDownEvent(LogicalKeyboardKey.altLeft, platform: 'macos');
      await tester.sendKeyDownEvent(LogicalKeyboardKey.keyD, platform: 'macos');
      await tester.sendKeyUpEvent(LogicalKeyboardKey.keyD, platform: 'macos');
      await tester.sendKeyUpEvent(LogicalKeyboardKey.altLeft, platform: 'macos');
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft, platform: 'macos');
      await tester.pump();
      expect(find.text('⌃ ⌥ D'), findsOneWidget);

      // Attempt conflict: assign toggleHud to Ctrl+Opt+D -> rejected
      await tester.ensureVisible(
        find.byKey(VibeHotkeyEditorDialog.hudRecordButtonKey),
      );
      await tester.tap(find.byKey(VibeHotkeyEditorDialog.hudRecordButtonKey));
      await tester.pump();
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft, platform: 'macos');
      await tester.sendKeyDownEvent(LogicalKeyboardKey.altLeft, platform: 'macos');
      await tester.sendKeyDownEvent(LogicalKeyboardKey.keyD, platform: 'macos');
      await tester.sendKeyUpEvent(LogicalKeyboardKey.keyD, platform: 'macos');
      await tester.sendKeyUpEvent(LogicalKeyboardKey.altLeft, platform: 'macos');
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft, platform: 'macos');
      await tester.pump();
      expect(find.byKey(VibeHotkeyEditorDialog.errorTextKey), findsOneWidget);
      expect(find.textContaining('打开双向文件传输'), findsWidgets);

      // Clear toggleHud cleanly
      await tester.tap(find.byKey(VibeHotkeyEditorDialog.clearHudButtonKey));
      await tester.pump();
      expect(find.text('未设置'), findsOneWidget);

      // Save customized 7-key config
      await tester.tap(find.byKey(VibeHotkeyEditorDialog.saveButtonKey));
      await tester.pumpAndSettle();
      expect(saved, isNotNull);
      expect(saved!.openFileTransfer?.formatMacKeycaps(), '⌃ ⌥ D');
      expect(saved!.toggleHud, isNull);

      // Re-open with customized config, tap 恢复默认, and verify all 7 defaults restore
      VibeHotkeyConfig? resetSaved;
      await tester.pumpWidget(
        _wrapApp(
          child: Builder(
            builder: (ctx) => Center(
              child: ElevatedButton(
                onPressed: () async {
                  resetSaved = await showDialog<VibeHotkeyConfig>(
                    context: ctx,
                    builder: (_) => VibeHotkeyEditorDialog(
                      initialConfig: saved!,
                      passThroughEnabled: false,
                    ),
                  );
                },
                child: const Text('reopen_m05_hotkeys'),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('reopen_m05_hotkeys'));
      await tester.pumpAndSettle();
      expect(find.text('系统级快捷键透传（当前已关闭）'), findsOneWidget);

      await tester.tap(find.byKey(VibeHotkeyEditorDialog.resetDefaultsButtonKey));
      await tester.pump();
      expect(find.text('⌃ ⌥ F'), findsOneWidget);
      expect(find.text('⌃ ⌥ N'), findsOneWidget);

      await tester.tap(find.byKey(VibeHotkeyEditorDialog.saveButtonKey));
      await tester.pumpAndSettle();
      expect(resetSaved, VibeHotkeyConfig.defaults);
    });
  });

  group('showVibePortForwardPopover · grab pause/restore lifecycle', () {
    testWidgets('pauses macOS grab on open and deterministically restores grab on close', (tester) async {
      tester.view.physicalSize = const Size(1280, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final adapter = _FakePortForwardAdapter();
      final controller = VibePortForwardTunnelController(
        peerId: '111222333',
        adapter: adapter,
      );
      addTearDown(controller.dispose);
      final pauseEvents = <bool>[];

      await tester.pumpWidget(
        _wrapApp(
          child: Builder(
            builder: (ctx) => Center(
              child: ElevatedButton(
                onPressed: () => showVibePortForwardPopover(
                  context: ctx,
                  controller: controller,
                  onPauseGrabChanged: pauseEvents.add,
                ),
                child: const Text('open_pf_popover'),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('open_pf_popover'));
      await tester.pumpAndSettle();
      expect(pauseEvents, [true]);
      expect(find.byKey(VibePortForwardCardView.cardKey), findsOneWidget);

      await tester.tap(find.byKey(VibePortForwardCardView.closeButtonKey));
      await tester.pumpAndSettle();
      expect(pauseEvents, [true, false]);
      expect(find.byKey(VibePortForwardCardView.cardKey), findsNothing);
    });
  });

  group('VibeLocalSettingsView · M05 Card 3 real toggles, preferences, collapsed single-node gateway & permissions', () {
    testWidgets('renders 5 real toggles, preferences card, clamshell tip, single-node collapsed gateway, hotkeys & permission jump without legacy advanced settings', (tester) async {
      tester.view.physicalSize = const Size(1120, 1080);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      var snap = const VibeLocalSettingsSnapshot(
        allowIncoming: true,
        privacyAutoMute: true,
        defaultPrivacyMode: false,
        defaultLockAfterSessionEnd: true,
        keepAwakeWhenIdle: false,
        gatewayHost: 'vr.example.test:9443',
        wssEnabled: true,
        svcStatus: SvcStatus.ready,
        idServerSummary: 'vr.example.test',
        relayServerSummary: 'vr.example.test',
        apiServerSummary: 'vr.example.test:9443',
        hasPermanentPassword: true,
        themeMode: ThemeMode.system,
        languageCode: '',
        appVersion: '1.5.9',
      );
      var hotkeyClicks = 0;
      var passwordClicks = 0;
      final requestedPerms = <VibePermissionKind>[];

      await tester.pumpWidget(
        StatefulBuilder(
          builder: (context, setState) => _wrapApp(
            child: VibeLocalSettingsView(
              snapshot: snap,
              permissions: const VibePermissionSnapshot(
                screenRecording: true,
                accessibility: false,
                inputMonitoring: true,
              ),
              hotkeyConfig: VibeHotkeyConfig.defaults,
              onToggleAllowIncoming: (v) =>
                  setState(() => snap = snap.copyWith(allowIncoming: v)),
              onTogglePrivacyAutoMute: (v) =>
                  setState(() => snap = snap.copyWith(privacyAutoMute: v)),
              onToggleDefaultPrivacyMode: (v) =>
                  setState(() => snap = snap.copyWith(defaultPrivacyMode: v)),
              onToggleDefaultLockAfterEnd: (v) => setState(
                () => snap = snap.copyWith(defaultLockAfterSessionEnd: v),
              ),
              onToggleKeepAwakeWhenIdle: (v) =>
                  setState(() => snap = snap.copyWith(keepAwakeWhenIdle: v)),
              onEditPermanentPassword: () => passwordClicks++,
              onChangeThemeMode: (mode) =>
                  setState(() => snap = snap.copyWith(themeMode: mode)),
              onChangeLanguage: (lang) =>
                  setState(() => snap = snap.copyWith(languageCode: lang)),
              onOpenHotkeyEditor: () => hotkeyClicks++,
              onRequestPermission: requestedPerms.add,
            ),
          ),
        ),
      );

      // 1. General tab: keepAwake, clamshellTip, preferencesCard, version; ZERO legacy gateway
      expect(find.text('空闲时防止系统休眠'), findsOneWidget);
      expect(find.byKey(VibeLocalSettingsView.clamshellTipKey), findsOneWidget);
      expect(find.byKey(VibeLocalSettingsView.preferencesCardKey), findsOneWidget);
      expect(find.text('v1.5.9'), findsOneWidget);
      expect(find.text('高级设置（原版）'), findsNothing);
      expect(find.text('打开高级网络设置'), findsNothing);

      // Production Settings omits Private Relay Gateway card, hostnames, WSS & backup relay.
      expect(find.byKey(VibeLocalSettingsView.gatewayExpandButtonKey), findsNothing);
      expect(find.byKey(VibeLocalSettingsView.gatewayDetailsKey), findsNothing);
      expect(find.textContaining('vr.example.test'), findsNothing);
      expect(find.text('WSS'), findsNothing);
      expect(find.textContaining('38ms'), findsNothing);
      expect(find.textContaining('62ms'), findsNothing);
      expect(find.textContaining('香港'), findsNothing);

      // Toggle keepAwake & preferences on General tab
      await tester.tap(find.byKey(VibeLocalSettingsView.keepAwakeWhenIdleSwitchKey));
      await tester.tap(find.text('深色'));
      await tester.tap(find.text('English'));
      await tester.pump();
      expect(snap.keepAwakeWhenIdle, isTrue);
      expect(snap.themeMode, ThemeMode.dark);
      expect(snap.languageCode, 'en');

      // 2. Security & Privacy tab: allowIncoming, permanent password, privacy switches & permissions
      await tester.tap(
        find.byKey(VibeLocalSettingsView.tabKey(VibeLocalSettingsTab.security)),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(VibeLocalSettingsView.allowIncomingSwitchKey));
      await tester.tap(find.byKey(VibeLocalSettingsView.privacyAutoMuteSwitchKey));
      await tester.tap(find.byKey(VibeLocalSettingsView.defaultPrivacyModeSwitchKey));
      await tester.tap(find.byKey(VibeLocalSettingsView.defaultLockAfterEndSwitchKey));
      await tester.tap(find.byKey(VibeLocalSettingsView.editPasswordButtonKey));
      await tester.pump();

      expect(snap.allowIncoming, isFalse);
      expect(snap.privacyAutoMute, isFalse);
      expect(snap.defaultPrivacyMode, isTrue);
      expect(snap.defaultLockAfterSessionEnd, isFalse);
      expect(passwordClicks, 1);

      // Permission quick jump targets first missing permission (accessibility)
      await tester.ensureVisible(
        find.byKey(VibeLocalSettingsView.openSystemSettingsButtonKey),
      );
      await tester.tap(
        find.byKey(VibeLocalSettingsView.openSystemSettingsButtonKey),
      );
      await tester.pump();
      expect(requestedPerms, [VibePermissionKind.accessibility]);

      // 3. Shortcuts tab: physical keycaps & custom hotkeys editor
      await tester.tap(
        find.byKey(VibeLocalSettingsView.tabKey(VibeLocalSettingsTab.shortcuts)),
      );
      await tester.pumpAndSettle();
      await tester.ensureVisible(
        find.byKey(VibeLocalSettingsView.openHotkeysButtonKey),
      );
      await tester.tap(find.byKey(VibeLocalSettingsView.openHotkeysButtonKey));
      await tester.pump();
      expect(hotkeyClicks, 1);
    });

    testWidgets(
      'PG-3 R1 regressions: reactive showVibeLocalSettingsModal updates allowIncoming/permissions live and shortcuts passthrough switch toggles state without opening hotkey editor',
      (tester) async {
        tester.view.physicalSize = const Size(1120, 820);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final allowIncoming = ValueNotifier<bool>(true);
        final perms = ValueNotifier<VibePermissionSnapshot>(
          const VibePermissionSnapshot(
            screenRecording: true,
            accessibility: false,
            inputMonitoring: true,
          ),
        );
        final passThrough = ValueNotifier<bool>(true);
        var hotkeyEditorOpens = 0;
        addTearDown(() {
          allowIncoming.dispose();
          perms.dispose();
          passThrough.dispose();
        });

        await tester.pumpWidget(
          _wrapApp(
            child: Builder(
              builder: (ctx) => Center(
                child: ElevatedButton(
                  key: const Key('open_reactive_settings_modal'),
                  onPressed: () => showVibeLocalSettingsModal(
                    ctx,
                    builder: (dialogCtx) => ListenableBuilder(
                      listenable: Listenable.merge([
                        allowIncoming,
                        perms,
                        passThrough,
                      ]),
                      builder: (_, __) => VibeLocalSettingsView(
                        initialTab: VibeLocalSettingsTab.security,
                        onClose: () => Navigator.of(dialogCtx).pop(),
                        passThroughEnabled: passThrough.value,
                        onTogglePassThrough: (v) => passThrough.value = v,
                        snapshot: VibeLocalSettingsSnapshot(
                          allowIncoming: allowIncoming.value,
                          privacyAutoMute: false,
                          defaultPrivacyMode: false,
                          defaultLockAfterSessionEnd: false,
                          keepAwakeWhenIdle: false,
                          gatewayHost: 'vr.example.test',
                          wssEnabled: true,
                          svcStatus: SvcStatus.ready,
                        ),
                        permissions: perms.value,
                        hotkeyConfig: VibeHotkeyConfig.defaults,
                        onToggleAllowIncoming: (v) => allowIncoming.value = v,
                        onTogglePrivacyAutoMute: (_) {},
                        onToggleDefaultPrivacyMode: (_) {},
                        onToggleDefaultLockAfterEnd: (_) {},
                        onToggleKeepAwakeWhenIdle: (_) {},
                        onOpenHotkeyEditor: () => hotkeyEditorOpens++,
                        onRequestPermission: (_) {},
                      ),
                    ),
                  ),
                  child: const Text('Open'),
                ),
              ),
            ),
          ),
        );

        await tester.tap(find.byKey(const Key('open_reactive_settings_modal')));
        await tester.pumpAndSettle();

        // 1. Toggling allowIncoming inside DialogRoute updates switch live.
        expect(
          tester
              .widget<VibeGlassSwitch>(
                find.byKey(VibeLocalSettingsView.allowIncomingSwitchKey),
              )
              .value,
          isTrue,
        );
        await tester.tap(find.byKey(VibeLocalSettingsView.allowIncomingSwitchKey));
        await tester.pumpAndSettle();
        expect(allowIncoming.value, isFalse);
        expect(
          tester
              .widget<VibeGlassSwitch>(
                find.byKey(VibeLocalSettingsView.allowIncomingSwitchKey),
              )
              .value,
          isFalse,
        );

        // 2. Updating macOS TCC permissions while modal remains open refreshes UI live.
        expect(find.text('所有系统权限已就绪'), findsNothing);
        perms.value = const VibePermissionSnapshot(
          screenRecording: true,
          accessibility: true,
          inputMonitoring: true,
        );
        await tester.pumpAndSettle();
        expect(find.text('所有系统权限已就绪'), findsOneWidget);

        // 3. Shortcuts tab: passthrough switch toggles state directly & never opens hotkey editor.
        await tester.tap(
          find.byKey(VibeLocalSettingsView.tabKey(VibeLocalSettingsTab.shortcuts)),
        );
        await tester.pumpAndSettle();
        expect(
          tester
              .widget<VibeGlassSwitch>(
                find.byKey(VibeLocalSettingsView.passThroughSwitchKey),
              )
              .value,
          isTrue,
        );
        await tester.tap(find.byKey(VibeLocalSettingsView.passThroughSwitchKey));
        await tester.pumpAndSettle();
        expect(passThrough.value, isFalse);
        expect(hotkeyEditorOpens, 0);
        expect(
          tester
              .widget<VibeGlassSwitch>(
                find.byKey(VibeLocalSettingsView.passThroughSwitchKey),
              )
              .value,
          isFalse,
        );
      },
    );

    testWidgets(
      'PG-3 R3 regressions: cleared display-switch hotkeys show ccHotkeyUnset and Network tab subtitle reflects paused / notReady states',
      (tester) async {
        tester.view.physicalSize = const Size(1120, 820);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final clearedHotkeys = VibeHotkeyConfig(
          toggleOrb: VibeHotkeyBinding.defaultToggleOrb,
          togglePip: VibeHotkeyBinding.defaultTogglePip,
          escapeGrab: VibeHotkeyBinding.defaultEscapeGrab,
          switchDisplayPrev: null,
          switchDisplayNext: null,
        );

        Widget buildSettings(
          VibeLocalSettingsSnapshot snap,
          VibeLocalSettingsTab tab,
        ) =>
            _wrapApp(
              child: VibeLocalSettingsView(
                initialTab: tab,
                snapshot: snap,
                permissions: const VibePermissionSnapshot(
                  screenRecording: true,
                  accessibility: true,
                  inputMonitoring: true,
                ),
                hotkeyConfig: clearedHotkeys,
                onToggleAllowIncoming: (_) {},
                onTogglePrivacyAutoMute: (_) {},
                onToggleDefaultPrivacyMode: (_) {},
                onToggleDefaultLockAfterEnd: (_) {},
                onToggleKeepAwakeWhenIdle: (_) {},
                onOpenHotkeyEditor: () {},
                onRequestPermission: (_) {},
              ),
            );

        // 1. Shortcuts tab shows ccHotkeyUnset for cleared Prev/Next display hotkeys (never fallback B/N).
        await tester.pumpWidget(
          buildSettings(
            const VibeLocalSettingsSnapshot(
              allowIncoming: true,
              privacyAutoMute: false,
              defaultPrivacyMode: false,
              defaultLockAfterSessionEnd: false,
              keepAwakeWhenIdle: false,
              gatewayHost: 'vr.example.test',
              wssEnabled: true,
              svcStatus: SvcStatus.ready,
            ),
            VibeLocalSettingsTab.shortcuts,
          ),
        );
        await tester.pumpAndSettle();
        expect(find.text(VibeL10n.zhCn.ccHotkeyUnset), findsNWidgets(2));
        expect(find.text('B'), findsNothing);
        expect(find.text('N'), findsNothing);

        // 2. Network tab when paused (allowIncoming: false) never claims "Connected".
        await tester.pumpWidget(
          buildSettings(
            const VibeLocalSettingsSnapshot(
              allowIncoming: false,
              privacyAutoMute: false,
              defaultPrivacyMode: false,
              defaultLockAfterSessionEnd: false,
              keepAwakeWhenIdle: false,
              gatewayHost: 'vr.example.test',
              wssEnabled: true,
              svcStatus: SvcStatus.ready,
            ),
            VibeLocalSettingsTab.network,
          ),
        );
        await tester.pumpAndSettle();
        expect(
          find.text(VibeL10n.zhCn.workbenchSettingsNetworkDirectPriority),
          findsNothing,
        );
        expect(
          find.text(VibeL10n.zhCn.workbenchSettingsNetworkPausedHint),
          findsOneWidget,
        );

        // 3. Network tab when notReady never claims "Connected".
        await tester.pumpWidget(
          buildSettings(
            const VibeLocalSettingsSnapshot(
              allowIncoming: true,
              privacyAutoMute: false,
              defaultPrivacyMode: false,
              defaultLockAfterSessionEnd: false,
              keepAwakeWhenIdle: false,
              gatewayHost: 'vr.example.test',
              wssEnabled: true,
              svcStatus: SvcStatus.notReady,
            ),
            VibeLocalSettingsTab.network,
          ),
        );
        await tester.pumpAndSettle();
        expect(
          find.text(VibeL10n.zhCn.workbenchSettingsNetworkDirectPriority),
          findsNothing,
        );
        expect(
          find.text(VibeL10n.zhCn.workbenchSettingsNetworkNotReadyHint),
          findsOneWidget,
        );
      },
    );
  });
}
