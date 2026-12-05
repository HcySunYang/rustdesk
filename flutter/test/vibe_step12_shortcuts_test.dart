import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_hbb/common/vibe_control_center_state.dart';
import 'package:flutter_hbb/common/vibe_glass/vibe_glass_theme.dart';
import 'package:flutter_hbb/common/vibe_quality.dart';
import 'package:flutter_hbb/common/widgets/keyboard_shortcuts/recording_dialog.dart';
import 'package:flutter_hbb/desktop/pages/macos_full_screen_focus_recovery.dart';
import 'package:flutter_hbb/desktop/widgets/vibe_control_center.dart';
import 'package:flutter_hbb/desktop/widgets/vibe_display_tab_bar.dart';
import 'package:flutter_hbb/desktop/widgets/vibe_quality_panel.dart';
import 'package:flutter_hbb/generated_bridge.dart' show RustdeskImpl;
import 'package:flutter_hbb/models/model.dart';
import 'package:flutter_hbb/models/platform_model.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:uuid/uuid.dart';

final _testSessionId = UuidValue('00000000-0000-4000-8000-000000000012');

class _TranslateBinding extends Fake implements RustdeskImpl {
  @override
  String translate({
    required String name,
    required String locale,
    dynamic hint,
  }) =>
      name;
}

class _FakeFFI implements FFI {
  @override
  ConnType connType = ConnType.defaultConn;

  @override
  UuidValue get sessionId => _testSessionId;

  @override
  late final FfiModel ffiModel = FfiModel(WeakReference(this));

  @override
  late final QualityMonitorModel qualityMonitorModel =
      QualityMonitorModel(WeakReference(this));

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

Display _makeDisplay({
  required int width,
  required int height,
  int? scaledWidth,
}) {
  final fakeFfi = _FakeFFI();
  return fakeFfi.ffiModel.evtToDisplay({
    'x': 0,
    'y': 0,
    'width': width,
    'height': height,
    if (scaledWidth != null) 'scaled_width': scaledWidth,
    'original_width': kInvalidResolutionValue,
    'original_height': kInvalidResolutionValue,
  });
}

KeyDownEvent _keyDown(
  PhysicalKeyboardKey physicalKey,
  LogicalKeyboardKey logicalKey,
) {
  return KeyDownEvent(
    physicalKey: physicalKey,
    logicalKey: logicalKey,
    timeStamp: Duration.zero,
  );
}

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

void main() {
  group('VibeSystemShortcutPassthrough · parse, load & save', () {
    test('defaults to true when empty/unset and returns false only for n/false/0', () {
      expect(VibeSystemShortcutPassthrough.parse(''), isTrue);
      expect(VibeSystemShortcutPassthrough.parse('   '), isTrue);
      expect(VibeSystemShortcutPassthrough.parse('Y'), isTrue);
      expect(VibeSystemShortcutPassthrough.parse('y'), isTrue);
      expect(VibeSystemShortcutPassthrough.parse('true'), isTrue);
      expect(VibeSystemShortcutPassthrough.parse('1'), isTrue);
      expect(VibeSystemShortcutPassthrough.parse('unexpected'), isTrue);

      expect(VibeSystemShortcutPassthrough.parse('N'), isFalse);
      expect(VibeSystemShortcutPassthrough.parse(' n '), isFalse);
      expect(VibeSystemShortcutPassthrough.parse('false'), isFalse);
      expect(VibeSystemShortcutPassthrough.parse('FALSE'), isFalse);
      expect(VibeSystemShortcutPassthrough.parse('0'), isFalse);
    });

    test('loads via option key and persists Y/N while invoking reloader', () async {
      String? readKey;
      expect(
        VibeSystemShortcutPassthrough.load(
          reader: (k) {
            readKey = k;
            return 'N';
          },
        ),
        isFalse,
      );
      expect(readKey, kOptionVibeSystemShortcutPassthrough);

      // Falls back to true when reader throws
      expect(
        VibeSystemShortcutPassthrough.load(
          reader: (_) => throw StateError('unavailable'),
        ),
        isTrue,
      );

      final writes = <(String, String)>[];
      var reloads = 0;
      await VibeSystemShortcutPassthrough.save(
        false,
        writer: (k, v) async => writes.add((k, v)),
        reloader: () => reloads++,
      );
      await VibeSystemShortcutPassthrough.save(
        true,
        writer: (k, v) async => writes.add((k, v)),
        reloader: () => reloads++,
      );
      expect(writes, [
        (kOptionVibeSystemShortcutPassthrough, 'N'),
        (kOptionVibeSystemShortcutPassthrough, 'Y'),
      ]);
      expect(reloads, 2);
    });
  });

  group('VibeHotkeyConfig · 5 hotkeys, backward-compat parse, conflicts & matching', () {
    test('exposes all 5 default bindings with canonical Rust key names', () {
      expect(kVibeShortcutActionEscapeGrab, 'vibe_escape_grab');
      expect(kVibePauseReasonEscape, 'escape_grab');

      expect(VibeHotkeyBinding.defaultToggleOrb.formatMacKeycaps(), '⌃ ⌥ G');
      expect(VibeHotkeyBinding.defaultTogglePip.formatMacKeycaps(), '⌥ G');
      expect(VibeHotkeyBinding.defaultEscapeGrab.formatMacKeycaps(), '⌃ ⌥ Esc');
      expect(
        VibeHotkeyBinding.defaultEscapeGrab.keyId,
        LogicalKeyboardKey.escape.keyId,
      );
      expect(VibeHotkeyBinding.defaultEscapeGrab.rustKey, 'escape');
      expect(
        VibeHotkeyBinding.defaultSwitchDisplayPrev.formatMacKeycaps(),
        '⌥ ⌘ B',
      );
      expect(VibeHotkeyBinding.defaultSwitchDisplayPrev.rustKey, 'b');
      expect(
        VibeHotkeyBinding.defaultSwitchDisplayNext.formatMacKeycaps(),
        '⌥ ⌘ N',
      );
      expect(VibeHotkeyBinding.defaultSwitchDisplayNext.rustKey, 'n');
      expect(VibeHotkeyConfig.defaults.validate(), isNull);
    });

    test('parses legacy 2-key JSON by filling new 3 defaults and roundtrips 5-key JSON', () {
      final legacyJson = jsonEncode({
        'toggleOrb': const VibeHotkeyBinding(
          keyId: 0x0000006f,
          keyLabel: 'O',
          control: true,
          alt: true,
        ).toJson(),
        'togglePip': const VibeHotkeyBinding(
          keyId: 0x00000070,
          keyLabel: 'P',
          alt: true,
        ).toJson(),
      });

      final parsedLegacy = VibeHotkeyConfig.parse(legacyJson);
      expect(parsedLegacy.toggleOrb.keyLabel, 'O');
      expect(parsedLegacy.togglePip.keyLabel, 'P');
      expect(parsedLegacy.escapeGrab, VibeHotkeyBinding.defaultEscapeGrab);
      expect(
        parsedLegacy.switchDisplayPrev,
        VibeHotkeyBinding.defaultSwitchDisplayPrev,
      );
      expect(
        parsedLegacy.switchDisplayNext,
        VibeHotkeyBinding.defaultSwitchDisplayNext,
      );

      final customAll5 = VibeHotkeyConfig(
        toggleOrb: const VibeHotkeyBinding(
          keyId: 0x0000006f,
          keyLabel: 'O',
          control: true,
          alt: true,
        ),
        togglePip: const VibeHotkeyBinding(
          keyId: 0x00000070,
          keyLabel: 'P',
          alt: true,
        ),
        escapeGrab: VibeHotkeyBinding(
          keyId: LogicalKeyboardKey.escape.keyId,
          keyLabel: 'Esc',
          alt: true,
          meta: true,
        ),
        switchDisplayPrev: VibeHotkeyBinding(
          keyId: LogicalKeyboardKey.arrowLeft.keyId,
          keyLabel: '←',
          control: true,
          alt: true,
        ),
        switchDisplayNext: VibeHotkeyBinding(
          keyId: LogicalKeyboardKey.arrowRight.keyId,
          keyLabel: '→',
          control: true,
          alt: true,
        ),
      );
      expect(customAll5.validate(), isNull);
      expect(VibeHotkeyConfig.parse(customAll5.toJsonString()), customAll5);
    });

    test('detects pairwise conflicts across all 5 actions with clear Chinese labels', () {
      final conflictEscapeOrb = VibeHotkeyConfig.defaults.copyWith(
        escapeGrab: VibeHotkeyBinding.defaultToggleOrb,
      );
      expect(conflictEscapeOrb.validate(), contains('显隐悬浮球'));
      expect(conflictEscapeOrb.validate(), contains('本地逃逸安全阀'));

      final conflictDisplays = VibeHotkeyConfig.defaults.copyWith(
        switchDisplayNext: VibeHotkeyBinding.defaultSwitchDisplayPrev,
      );
      expect(conflictDisplays.validate(), contains('切换上一屏'));
      expect(conflictDisplays.validate(), contains('切换下一屏'));

      final conflictPipPrev = VibeHotkeyConfig.defaults.copyWith(
        switchDisplayPrev: VibeHotkeyBinding.defaultTogglePip,
      );
      expect(conflictPipPrev.validate(), contains('巡航小窗'));
      expect(conflictPipPrev.validate(), contains('切换上一屏'));
    });

    test('matches escapeGrab, switchDisplayPrev and switchDisplayNext with exact modifiers', () {
      const config = VibeHotkeyConfig.defaults;

      final escEvent = _keyDown(
        PhysicalKeyboardKey.escape,
        LogicalKeyboardKey.escape,
      );
      expect(
        config.matchEvent(
          escEvent,
          pressedKeys: {
            LogicalKeyboardKey.controlLeft,
            LogicalKeyboardKey.altLeft,
            LogicalKeyboardKey.escape,
          },
        ),
        VibeHotkeyAction.escapeGrab,
      );
      expect(
        config.matchEvent(
          escEvent,
          pressedKeys: {
            LogicalKeyboardKey.controlLeft,
            LogicalKeyboardKey.altLeft,
            LogicalKeyboardKey.escape,
          },
          allowEscapeGrab: false,
        ),
        isNull,
      );
      // Bare Escape must NOT trigger escapeGrab
      expect(
        config.matchEvent(
          escEvent,
          pressedKeys: {LogicalKeyboardKey.escape},
        ),
        isNull,
      );

      // macOS Option+Cmd+B may produce ∫ in logicalKey while physicalKey stays keyB
      final prevEvent = _keyDown(
        PhysicalKeyboardKey.keyB,
        const LogicalKeyboardKey(0x0000222b),
      );
      final nextEvent = _keyDown(
        PhysicalKeyboardKey.keyN,
        const LogicalKeyboardKey(0x000002dc),
      );
      final optCmd = {
        LogicalKeyboardKey.altLeft,
        LogicalKeyboardKey.metaLeft,
      };
      expect(
        config.matchEvent(
          prevEvent,
          pressedKeys: {...optCmd, LogicalKeyboardKey.keyB},
        ),
        VibeHotkeyAction.switchDisplayPrev,
      );
      expect(
        config.matchEvent(
          nextEvent,
          pressedKeys: {...optCmd, LogicalKeyboardKey.keyN},
        ),
        VibeHotkeyAction.switchDisplayNext,
      );
      expect(
        config.matchEvent(
          nextEvent,
          pressedKeys: {...optCmd, LogicalKeyboardKey.keyN},
          allowSwitchDisplay: false,
        ),
        isNull,
      );
    });
  });

  group('MacOSFullScreenFocusRecovery · bounded retry behavior', () {
    test('retries up to maxRetries then cancels, and resets on queue/consume/cancel', () {
      final recovery = MacOSFullScreenFocusRecovery();
      final gen1 = recovery.queue();
      expect(recovery.pendingGeneration, gen1);
      expect(recovery.retryCount, 0);

      for (var i = 1; i <= MacOSFullScreenFocusRecovery.maxRetries; i++) {
        expect(recovery.retry(gen1), isTrue);
        expect(recovery.retryCount, i);
        expect(recovery.isCurrent(gen1), isTrue);
      }

      // Exceeding maxRetries cancels the pending generation
      expect(recovery.retry(gen1), isFalse);
      expect(recovery.pendingGeneration, isNull);
      expect(recovery.retryCount, 0);

      // Superseding queue resets retryCount and invalidates stale generation
      final gen2 = recovery.queue();
      expect(recovery.retry(gen2), isTrue);
      expect(recovery.retryCount, 1);
      final gen3 = recovery.queue();
      expect(recovery.retryCount, 0);
      expect(recovery.retry(gen2), isFalse);
      expect(recovery.isCurrent(gen3), isTrue);

      // Consume clears both pendingGeneration and retryCount
      expect(recovery.retry(gen3), isTrue);
      expect(recovery.retryCount, 1);
      expect(recovery.consume(gen3), isTrue);
      expect(recovery.pendingGeneration, isNull);
      expect(recovery.retryCount, 0);

      // Cancel clears pendingGeneration and retryCount
      final gen4 = recovery.queue();
      expect(recovery.retry(gen4), isTrue);
      recovery.cancel();
      expect(recovery.pendingGeneration, isNull);
      expect(recovery.retryCount, 0);
    });
  });

  group('VibeHotkeyEditorDialog · 5-row recording, conflict rejection & reset', () {
    testWidgets('records escapeGrab, switchDisplayPrev and switchDisplayNext and resets all 5 defaults', (tester) async {
      tester.view.physicalSize = const Size(1280, 760);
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
                    ),
                  );
                },
                child: const Text('open_dialog'),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('open_dialog'));
      await tester.pumpAndSettle();

      // All 5 rows exist
      expect(find.byKey(VibeHotkeyEditorDialog.orbRecordButtonKey), findsOneWidget);
      expect(find.byKey(VibeHotkeyEditorDialog.pipRecordButtonKey), findsOneWidget);
      expect(find.byKey(VibeHotkeyEditorDialog.escapeRecordButtonKey), findsOneWidget);
      expect(
        find.byKey(VibeHotkeyEditorDialog.prevDisplayRecordButtonKey),
        findsOneWidget,
      );
      expect(
        find.byKey(VibeHotkeyEditorDialog.nextDisplayRecordButtonKey),
        findsOneWidget,
      );

      // Record Cmd+Opt+Esc for escapeGrab
      await tester.tap(find.byKey(VibeHotkeyEditorDialog.escapeRecordButtonKey));
      await tester.pump();
      await tester.sendKeyDownEvent(LogicalKeyboardKey.altLeft, platform: 'macos');
      await tester.sendKeyDownEvent(LogicalKeyboardKey.metaLeft, platform: 'macos');
      await tester.sendKeyDownEvent(LogicalKeyboardKey.escape, platform: 'macos');
      await tester.sendKeyUpEvent(LogicalKeyboardKey.escape, platform: 'macos');
      await tester.sendKeyUpEvent(LogicalKeyboardKey.metaLeft, platform: 'macos');
      await tester.sendKeyUpEvent(LogicalKeyboardKey.altLeft, platform: 'macos');
      await tester.pump();
      expect(find.text('⌥ ⌘ Esc'), findsOneWidget);

      // Record Ctrl+Opt+ArrowLeft for switchDisplayPrev
      await tester.ensureVisible(
        find.byKey(VibeHotkeyEditorDialog.prevDisplayRecordButtonKey),
      );
      await tester.tap(
        find.byKey(VibeHotkeyEditorDialog.prevDisplayRecordButtonKey),
      );
      await tester.pump();
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft, platform: 'macos');
      await tester.sendKeyDownEvent(LogicalKeyboardKey.altLeft, platform: 'macos');
      await tester.sendKeyDownEvent(LogicalKeyboardKey.arrowLeft, platform: 'macos');
      await tester.sendKeyUpEvent(LogicalKeyboardKey.arrowLeft, platform: 'macos');
      await tester.sendKeyUpEvent(LogicalKeyboardKey.altLeft, platform: 'macos');
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft, platform: 'macos');
      await tester.pump();
      expect(find.text('⌃ ⌥ ←'), findsOneWidget);

      // Attempt conflicting binding (assign switchDisplayNext to Ctrl+Opt+ArrowLeft)
      await tester.ensureVisible(
        find.byKey(VibeHotkeyEditorDialog.nextDisplayRecordButtonKey),
      );
      await tester.tap(
        find.byKey(VibeHotkeyEditorDialog.nextDisplayRecordButtonKey),
      );
      await tester.pump();
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft, platform: 'macos');
      await tester.sendKeyDownEvent(LogicalKeyboardKey.altLeft, platform: 'macos');
      await tester.sendKeyDownEvent(LogicalKeyboardKey.arrowLeft, platform: 'macos');
      await tester.sendKeyUpEvent(LogicalKeyboardKey.arrowLeft, platform: 'macos');
      await tester.sendKeyUpEvent(LogicalKeyboardKey.altLeft, platform: 'macos');
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft, platform: 'macos');
      await tester.pump();
      expect(find.byKey(VibeHotkeyEditorDialog.errorTextKey), findsOneWidget);
      expect(find.textContaining('切换上一屏'), findsWidgets);

      // Bare Esc cancels recording cleanly
      await tester.sendKeyDownEvent(LogicalKeyboardKey.escape, platform: 'macos');
      await tester.sendKeyUpEvent(LogicalKeyboardKey.escape, platform: 'macos');
      await tester.pump();
      expect(find.byKey(VibeHotkeyEditorDialog.errorTextKey), findsNothing);

      // Save customized bindings
      await tester.tap(find.byKey(VibeHotkeyEditorDialog.saveButtonKey));
      await tester.pumpAndSettle();
      expect(saved, isNotNull);
      expect(saved!.escapeGrab.formatMacKeycaps(), '⌥ ⌘ Esc');
      expect(saved!.switchDisplayPrev?.formatMacKeycaps(), '⌃ ⌥ ←');
      expect(saved!.switchDisplayNext, VibeHotkeyBinding.defaultSwitchDisplayNext);
    });

    testWidgets('clearing 切换上一屏 via clearPrevDisplayButtonKey saves switchDisplayPrev == null', (tester) async {
      tester.view.physicalSize = const Size(1280, 760);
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
                    ),
                  );
                },
                child: const Text('open_dialog'),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('open_dialog'));
      await tester.pumpAndSettle();

      await tester.ensureVisible(
        find.byKey(VibeHotkeyEditorDialog.clearPrevDisplayButtonKey),
      );
      await tester.tap(
        find.byKey(VibeHotkeyEditorDialog.clearPrevDisplayButtonKey),
      );
      await tester.pump();

      expect(find.text('未设置'), findsOneWidget);
      expect(
        find.byKey(VibeHotkeyEditorDialog.clearPrevDisplayButtonKey),
        findsNothing,
      );

      await tester.tap(find.byKey(VibeHotkeyEditorDialog.saveButtonKey));
      await tester.pumpAndSettle();
      expect(saved, isNotNull);
      expect(saved!.switchDisplayPrev, isNull);
      expect(saved!.switchDisplayNext, VibeHotkeyBinding.defaultSwitchDisplayNext);
      expect(saved!.validate(), isNull);
    });
  });

  group('VibeControlCenterView · Step 12 passthrough, input monitoring warning & clipboard controls', () {
    testWidgets('shows dynamic escape keycap, input-monitoring warning, clipboard sync & file copy-paste switches', (tester) async {
      tester.view.physicalSize = const Size(1280, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final fakeFfi = _FakeFFI();
      var passThrough = true;
      var inputMonitoringWarning = true;
      var clipboardSync = true;
      var fileCopyPaste = false;
      var fileCopyPasteToggleCalls = 0;

      final customHotkeys = VibeHotkeyConfig.defaults.copyWith(
        escapeGrab: VibeHotkeyBinding(
          keyId: LogicalKeyboardKey.escape.keyId,
          keyLabel: 'Esc',
          alt: true,
          meta: true,
        ),
      );

      await tester.pumpWidget(
        StatefulBuilder(
          builder: (_, setState) => _wrapApp(
            child: SizedBox.expand(
              child: VibeControlCenterView(
                orbState: const VibeOrbState(),
                hotkeyConfig: customHotkeys,
                expanded: true,
                isFullscreen: false,
                isOriginalViewStyle: false,
                passThroughEnabled: passThrough,
                inputMonitoringRequiredWarning: inputMonitoringWarning,
                clipboardSyncEnabled: clipboardSync,
                clipboardSyncAvailable: true,
                fileCopyPasteEnabled: fileCopyPaste,
                fileCopyPasteAvailable: true,
                privacyModeEnabled: false,
                muteEnabled: false,
                lockAfterSessionEndEnabled: false,
                hudEnabled: true,
                idleDockDuration: const Duration(hours: 1),
                qualityPanelBuilder: (_) => VibeQualityPanel(
                  qualityMonitorModel: fakeFfi.qualityMonitorModel,
                  initialPreset: VibeQualityPreset.codeClarity,
                  initialMaxBitrateMbps: 30,
                  compact: true,
                  showHudToggle: false,
                  onSelectPreset: (_, __) {},
                  onCommitMaxBitrateMbps: (_) {},
                  onToggleHud: (_) {},
                ),
                onExpandedChanged: (_) {},
                onOrbStateChanged: (_) {},
                onToggleFullscreen: () {},
                onToggleViewStyle: () {},
                onEnterPip: () {},
                onTogglePassThrough: (v) => setState(() => passThrough = v),
                onToggleClipboardSync: (v) => setState(() => clipboardSync = v),
                onToggleFileCopyPaste: (v) {
                  fileCopyPasteToggleCalls++;
                  setState(() => fileCopyPaste = v);
                },
                onOpenHotkeyEditor: () {},
                onTogglePrivacyMode: (_) {},
                onToggleMute: (_) {},
                onToggleLockAfterSessionEnd: (_) {},
                onOpenPortForward: () {},
                onOpenFileTransfer: () {},
                onOpenTerminal: () {},
                onToggleHud: (_) {},
              ),
            ),
          ),
        ),
      );

      // Dynamic escape keycap reflects customized binding
      expect(find.text('⌥ ⌘ Esc'), findsOneWidget);

      // Amber Input Monitoring warning visible while passthrough is ON & permission missing
      expect(
        find.byKey(VibeControlCenterView.inputMonitoringHintKey),
        findsOneWidget,
      );
      expect(
        find.textContaining('输入监控'),
        findsOneWidget,
      );

      // Turning passthrough OFF hides the warning
      await tester.ensureVisible(
        find.byKey(VibeControlCenterView.passThroughSwitchKey),
      );
      await tester.tap(find.byKey(VibeControlCenterView.passThroughSwitchKey));
      await tester.pump();
      expect(passThrough, isFalse);
      expect(
        find.byKey(VibeControlCenterView.inputMonitoringHintKey),
        findsNothing,
      );

      // File copy-paste toggle works while bidirectional clipboard is ON
      await tester.ensureVisible(
        find.byKey(VibeControlCenterView.fileClipboardSwitchKey),
      );
      await tester.tap(find.byKey(VibeControlCenterView.fileClipboardSwitchKey));
      await tester.pump();
      expect(fileCopyPaste, isTrue);
      expect(fileCopyPasteToggleCalls, 1);

      // Turning bidirectional clipboard OFF disables file copy-paste interaction
      await tester.tap(find.byKey(VibeControlCenterView.clipboardSwitchKey));
      await tester.pump();
      expect(clipboardSync, isFalse);

      await tester.tap(find.byKey(VibeControlCenterView.fileClipboardSwitchKey));
      await tester.pump();
      expect(fileCopyPasteToggleCalls, 1);
    });
  });

  group('VibeDisplayTabBar · escaped input pill & custom display-switch tooltips', () {
    testWidgets('shows zero-blur amber escape pill when inputEscaped is true and invokes resume callback', (tester) async {
      tester.view.physicalSize = const Size(1280, 720);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      var resumeCalls = 0;
      final displays = [
        _makeDisplay(width: 2880, height: 1800, scaledWidth: 1440),
        _makeDisplay(width: 1920, height: 1080),
      ];

      await tester.pumpWidget(
        _wrapApp(
          child: Column(
            children: [
              VibeDisplayTabBar(
                displays: displays,
                currentDisplay: 0,
                switchPrevShortcutHint: '⌥ ⌘ B',
                switchNextShortcutHint: '⌥ ⌘ N',
                inputEscaped: true,
                onResumeEscapedInput: () => resumeCalls++,
              ),
              const Expanded(child: SizedBox.expand()),
            ],
          ),
        ),
      );

      // Zero BackdropFilter in top bar
      expect(find.byType(BackdropFilter), findsNothing);
      expect(find.byKey(VibeDisplayTabBar.escapedInputPillKey), findsOneWidget);
      expect(find.text('键盘已释放 · 点击恢复'), findsOneWidget);

      // Custom shortcut hint appears in display tab tooltip
      final tabTooltip = tester.widget<Tooltip>(
        find
            .descendant(
              of: find.byKey(VibeDisplayTabBar.displayTabKey(0)),
              matching: find.byType(Tooltip),
            )
            .first,
      );
      expect(tabTooltip.message, contains('⌥ ⌘ B / ⌥ ⌘ N'));

      // Tapping amber pill resumes remote keyboard input
      await tester.tap(find.byKey(VibeDisplayTabBar.escapedInputPillKey));
      await tester.pump();
      expect(resumeCalls, 1);

      // Hidden when inputEscaped is false
      await tester.pumpWidget(
        _wrapApp(
          child: Column(
            children: [
              VibeDisplayTabBar(
                displays: displays,
                currentDisplay: 0,
                inputEscaped: false,
              ),
              const Expanded(child: SizedBox.expand()),
            ],
          ),
        ),
      );
      expect(find.byKey(VibeDisplayTabBar.escapedInputPillKey), findsNothing);
    });
  });

  group('resolveVibeInputMonitoringStatus · 4-state semantics (P1-2)', () {
    test('distinguishes ready, missingPermission, flutterInputSource and passthrough OFF', () {
      expect(kVibeInputSourceGrab, 'Input source 1');

      expect(
        resolveVibeInputMonitoringStatus(
          isMacOSHost: true,
          passthroughEnabled: true,
          hasInputMonitoring: true,
          usingFlutterInputSource: false,
        ),
        VibeInputMonitoringStatus.ready,
      );
      expect(
        resolveVibeInputMonitoringStatus(
          isMacOSHost: true,
          passthroughEnabled: true,
          hasInputMonitoring: false,
          usingFlutterInputSource: true,
        ),
        VibeInputMonitoringStatus.missingPermission,
      );
      expect(
        resolveVibeInputMonitoringStatus(
          isMacOSHost: true,
          passthroughEnabled: true,
          hasInputMonitoring: true,
          usingFlutterInputSource: true,
        ),
        VibeInputMonitoringStatus.flutterInputSource,
      );
      expect(
        resolveVibeInputMonitoringStatus(
          isMacOSHost: true,
          passthroughEnabled: false,
          hasInputMonitoring: false,
          usingFlutterInputSource: true,
        ),
        VibeInputMonitoringStatus.ready,
      );
      expect(
        resolveVibeInputMonitoringStatus(
          isMacOSHost: false,
          passthroughEnabled: true,
          hasInputMonitoring: false,
          usingFlutterInputSource: true,
        ),
        VibeInputMonitoringStatus.ready,
      );
    });
  });

  group('VibeControlCenterView · split missingPermission vs flutterInputSource banners (P1-2)', () {
    testWidgets('renders distinct banners and invokes onSwitchToGrabInputSource on tap', (tester) async {
      tester.view.physicalSize = const Size(1280, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final fakeFfi = _FakeFFI();
      var status = VibeInputMonitoringStatus.missingPermission;
      var switchCalls = 0;

      Widget buildView(StateSetter setState) {
        return _wrapApp(
          child: SizedBox.expand(
            child: VibeControlCenterView(
              orbState: const VibeOrbState(),
              hotkeyConfig: VibeHotkeyConfig.defaults,
              expanded: true,
              isFullscreen: false,
              isOriginalViewStyle: false,
              passThroughEnabled: true,
              inputMonitoringStatus: status,
              onSwitchToGrabInputSource: () {
                switchCalls++;
                setState(() => status = VibeInputMonitoringStatus.ready);
              },
              privacyModeEnabled: false,
              muteEnabled: false,
              lockAfterSessionEndEnabled: false,
              hudEnabled: true,
              idleDockDuration: const Duration(hours: 1),
              qualityPanelBuilder: (_) => VibeQualityPanel(
                qualityMonitorModel: fakeFfi.qualityMonitorModel,
                initialPreset: VibeQualityPreset.codeClarity,
                initialMaxBitrateMbps: 30,
                compact: true,
                showHudToggle: false,
                onSelectPreset: (_, __) {},
                onCommitMaxBitrateMbps: (_) {},
                onToggleHud: (_) {},
              ),
              onExpandedChanged: (_) {},
              onOrbStateChanged: (_) {},
              onToggleFullscreen: () {},
              onToggleViewStyle: () {},
              onEnterPip: () {},
              onTogglePassThrough: (_) {},
              onOpenHotkeyEditor: () {},
              onTogglePrivacyMode: (_) {},
              onToggleMute: (_) {},
              onToggleLockAfterSessionEnd: (_) {},
              onOpenPortForward: () {},
              onOpenFileTransfer: () {},
              onOpenTerminal: () {},
              onToggleHud: (_) {},
            ),
          ),
        );
      }

      late StateSetter outerSetState;
      await tester.pumpWidget(
        StatefulBuilder(
          builder: (_, setState) {
            outerSetState = setState;
            return buildView(setState);
          },
        ),
      );

      // missingPermission banner only
      expect(
        find.byKey(VibeControlCenterView.inputMonitoringHintKey),
        findsOneWidget,
      );
      expect(
        find.byKey(VibeControlCenterView.flutterInputSourceHintKey),
        findsNothing,
      );

      // Switch to flutterInputSource status -> distinct banner + action pill
      outerSetState(
        () => status = VibeInputMonitoringStatus.flutterInputSource,
      );
      await tester.pump();
      expect(
        find.byKey(VibeControlCenterView.inputMonitoringHintKey),
        findsNothing,
      );
      expect(
        find.byKey(VibeControlCenterView.flutterInputSourceHintKey),
        findsOneWidget,
      );
      expect(
        find.byKey(VibeControlCenterView.switchGrabInputSourceButtonKey),
        findsOneWidget,
      );
      expect(find.textContaining('Flutter 输入源'), findsOneWidget);
      expect(find.text('立即切换'), findsOneWidget);

      await tester.ensureVisible(
        find.byKey(VibeControlCenterView.switchGrabInputSourceButtonKey),
      );
      await tester.tap(
        find.byKey(VibeControlCenterView.switchGrabInputSourceButtonKey),
      );
      await tester.pump();
      expect(switchCalls, 1);
      expect(
        find.byKey(VibeControlCenterView.flutterInputSourceHintKey),
        findsNothing,
      );
      expect(
        find.byKey(VibeControlCenterView.inputMonitoringHintKey),
        findsNothing,
      );
    });
  });

  group('VibeHotkeyConfig · clearable display-switch & cross-store reserved bindings (P2-1)', () {
    test('serializes explicit null, keeps legacy 2-key defaults, skips null in validate/match/reserved', () {
      final cleared = VibeHotkeyConfig.defaults.copyWith(
        clearSwitchDisplayPrev: true,
        clearSwitchDisplayNext: true,
      );
      expect(cleared.switchDisplayPrev, isNull);
      expect(cleared.switchDisplayNext, isNull);
      expect(cleared.validate(), isNull);

      final encoded = cleared.toJsonString();
      final decodedMap = jsonDecode(encoded) as Map<String, dynamic>;
      expect(decodedMap.containsKey('switchDisplayPrev'), isTrue);
      expect(decodedMap['switchDisplayPrev'], isNull);
      expect(decodedMap.containsKey('switchDisplayNext'), isTrue);
      expect(decodedMap['switchDisplayNext'], isNull);

      final roundTripped = VibeHotkeyConfig.parse(encoded);
      expect(roundTripped, cleared);
      expect(roundTripped.switchDisplayPrev, isNull);
      expect(roundTripped.switchDisplayNext, isNull);

      // Explicit null on escapeGrab still falls back to mandatory default
      final nullEscapeRaw = jsonEncode({
        'toggleOrb': VibeHotkeyBinding.defaultToggleOrb.toJson(),
        'togglePip': VibeHotkeyBinding.defaultTogglePip.toJson(),
        'escapeGrab': null,
        'switchDisplayPrev': null,
      });
      final parsedNullEscape = VibeHotkeyConfig.parse(nullEscapeRaw);
      expect(parsedNullEscape.escapeGrab, VibeHotkeyBinding.defaultEscapeGrab);
      expect(parsedNullEscape.switchDisplayPrev, isNull);
      expect(
        parsedNullEscape.switchDisplayNext,
        VibeHotkeyBinding.defaultSwitchDisplayNext,
      );

      // Cleared display-switch chords do not match
      final prevEvent = _keyDown(
        PhysicalKeyboardKey.keyB,
        LogicalKeyboardKey.keyB,
      );
      expect(
        cleared.matchEvent(
          prevEvent,
          pressedKeys: {
            LogicalKeyboardKey.altLeft,
            LogicalKeyboardKey.metaLeft,
            LogicalKeyboardKey.keyB,
          },
        ),
        isNull,
      );

      // toUpstreamReservedBindings includes all 7 by default and omits cleared entries
      final allReserved = VibeHotkeyConfig.defaults.toUpstreamReservedBindings();
      expect(allReserved.length, 7);
      final prevEntry = allReserved.firstWhere(
        (b) => b['action'] == VibeHotkeyConfig.kReservedSwitchDisplayPrevId,
      );
      expect(prevEntry['key'], 'b');
      expect(prevEntry['mods'], containsAll(['primary', 'alt']));

      final clearedReserved = cleared.toUpstreamReservedBindings();
      expect(clearedReserved.length, 5);
      expect(
        clearedReserved.any(
          (b) =>
              b['action'] == VibeHotkeyConfig.kReservedSwitchDisplayPrevId ||
              b['action'] == VibeHotkeyConfig.kReservedSwitchDisplayNextId,
        ),
        isFalse,
      );
    });
  });

  group('showRecordingDialog · cross-store nonReplaceableConflictIds guard (P2-1)', () {
    testWidgets(
      'blocks reserved VibeRemote chord (⌥⌘B) and allows it once cleared',
      variant: TargetPlatformVariant.only(TargetPlatform.macOS),
      (tester) async {
      platformFFI.setBindingForTesting(_TranslateBinding());

      final reservedIds = VibeHotkeyConfig.reservedActionLabels.keys.toSet();
      final activeReserved =
          VibeHotkeyConfig.defaults.toUpstreamReservedBindings();
      RecordingResult? result;

      await tester.pumpWidget(
        _wrapApp(
          child: Builder(
            builder: (ctx) => Center(
              child: ElevatedButton(
                onPressed: () async {
                  result = await showRecordingDialog(
                    context: ctx,
                    actionId: 'toggle_mute',
                    actionLabel: 'Mute',
                    existingBindings: activeReserved,
                    actionLabelLookup: (id) =>
                        VibeHotkeyConfig.reservedActionLabels[id] ?? id,
                    nonReplaceableConflictIds: reservedIds,
                  );
                },
                child: const Text('open_rec'),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('open_rec'));
      await tester.pumpAndSettle();

      // Press Option+Cmd+B (conflicts with reserved switchDisplayPrev)
      await tester.sendKeyDownEvent(LogicalKeyboardKey.altLeft, platform: 'macos');
      await tester.sendKeyDownEvent(LogicalKeyboardKey.metaLeft, platform: 'macos');
      await tester.sendKeyDownEvent(LogicalKeyboardKey.keyB, platform: 'macos');
      await tester.sendKeyUpEvent(LogicalKeyboardKey.keyB, platform: 'macos');
      await tester.sendKeyUpEvent(LogicalKeyboardKey.metaLeft, platform: 'macos');
      await tester.sendKeyUpEvent(LogicalKeyboardKey.altLeft, platform: 'macos');
      await tester.pump();

      expect(
        find.text('与 "控制中心 · 切换上一屏" 冲突，请先在控制中心修改或清空'),
        findsOneWidget,
      );
      expect(find.text('Replace'), findsNothing);
      final saveButton = tester.widget<ElevatedButton>(
        find.widgetWithText(ElevatedButton, 'Save'),
      );
      expect(saveButton.onPressed, isNull);

      // Dismiss dialog
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(result, isNull);

      // Now clear switchDisplayPrev so ⌥⌘B is no longer reserved
      final clearedReserved = VibeHotkeyConfig.defaults
          .copyWith(clearSwitchDisplayPrev: true)
          .toUpstreamReservedBindings();

      await tester.pumpWidget(
        _wrapApp(
          child: Builder(
            builder: (ctx) => Center(
              child: ElevatedButton(
                onPressed: () async {
                  result = await showRecordingDialog(
                    context: ctx,
                    actionId: 'toggle_mute',
                    actionLabel: 'Mute',
                    existingBindings: clearedReserved,
                    actionLabelLookup: (id) =>
                        VibeHotkeyConfig.reservedActionLabels[id] ?? id,
                    nonReplaceableConflictIds: reservedIds,
                  );
                },
                child: const Text('open_rec_cleared'),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('open_rec_cleared'));
      await tester.pumpAndSettle();

      await tester.sendKeyDownEvent(LogicalKeyboardKey.altLeft, platform: 'macos');
      await tester.sendKeyDownEvent(LogicalKeyboardKey.metaLeft, platform: 'macos');
      await tester.sendKeyDownEvent(LogicalKeyboardKey.keyB, platform: 'macos');
      await tester.sendKeyUpEvent(LogicalKeyboardKey.keyB, platform: 'macos');
      await tester.sendKeyUpEvent(LogicalKeyboardKey.metaLeft, platform: 'macos');
      await tester.sendKeyUpEvent(LogicalKeyboardKey.altLeft, platform: 'macos');
      await tester.pump();

      final saveButtonCleared = tester.widget<ElevatedButton>(
        find.widgetWithText(ElevatedButton, 'Save'),
      );
      expect(saveButtonCleared.onPressed, isNotNull);

      await tester.tap(find.text('Save'));
      await tester.pumpAndSettle();
      expect(result, isNotNull);
      expect(result!.binding['action'], 'toggle_mute');
      expect(result!.binding['key'], 'b');
      expect(result!.clearActionId, isNull);
    });
  });
}
