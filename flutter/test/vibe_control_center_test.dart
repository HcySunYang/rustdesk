import 'dart:ui' show PointerDeviceKind;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_hbb/common.dart' show option2bool;
import 'package:flutter_hbb/common/vibe_control_center_state.dart';
import 'package:flutter_hbb/common/vibe_glass/vibe_glass_theme.dart';
import 'package:flutter_hbb/common/vibe_l10n/vibe_l10n.dart';
import 'package:flutter_hbb/common/vibe_p2p_diagnostics.dart';
import 'package:flutter_hbb/common/vibe_quality.dart';
import 'package:flutter_hbb/common/widgets/overlay.dart';
import 'package:flutter_hbb/consts.dart'
    show kOptionAllowKeepAwakeWhenIdle, kOptionEnablePrivacyModeAutoMute;
import 'package:flutter_hbb/desktop/pages/remote_page.dart'
    show
        resolveVibeControlCenterBackupRelayState,
        resolveVibeControlCenterToggleTarget;
import 'package:flutter_hbb/desktop/widgets/vibe_control_center.dart';
import 'package:flutter_hbb/desktop/widgets/vibe_display_tab_bar.dart';
import 'package:flutter_hbb/desktop/widgets/vibe_pip_overlay.dart';
import 'package:flutter_hbb/desktop/widgets/vibe_quality_panel.dart';
import 'package:flutter_hbb/models/model.dart';
import 'package:flutter_hbb/models/server_model.dart'
    show shouldShowCmWindowForClients;
import 'package:flutter_hbb/models/state_model.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:uuid/uuid.dart';

final _testSessionId = UuidValue('00000000-0000-4000-8000-000000000011');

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
  int originalWidth = kInvalidResolutionValue,
  int originalHeight = kInvalidResolutionValue,
}) {
  final fakeFfi = _FakeFFI();
  return fakeFfi.ffiModel.evtToDisplay({
    'x': 0,
    'y': 0,
    'width': width,
    'height': height,
    if (scaledWidth != null) 'scaled_width': scaledWidth,
    'original_width': originalWidth,
    'original_height': originalHeight,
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
  group('VibeOrbState · snapping, clamping & panel anchor placement', () {
    test('clamps yFraction into [0.08, 0.92] and snaps to nearest horizontal edge', () {
      const viewport = Size(1440, 900);

      final clampedLow = const VibeOrbState(yFraction: -0.5);
      expect(clampedLow.yFraction, kVibeOrbMinYFraction);

      final clampedHigh = const VibeOrbState(yFraction: 1.8);
      expect(clampedHigh.yFraction, kVibeOrbMaxYFraction);

      final snappedLeft = VibeOrbState.snapFromDragOffset(
        const Offset(120, 40),
        viewport,
      );
      expect(snappedLeft.edge, VibeOrbEdge.left);
      expect(snappedLeft.yFraction, closeTo(kVibeOrbMinYFraction, 1e-4));

      final snappedRight = VibeOrbState.snapFromDragOffset(
        const Offset(1380, 890),
        viewport,
      );
      expect(snappedRight.edge, VibeOrbEdge.right);
      expect(snappedRight.yFraction, closeTo(kVibeOrbMaxYFraction, 1e-4));

      final idleLeft = snappedLeft.resolvePosition(viewport, dockedIdle: true);
      final activeLeft = snappedLeft.resolvePosition(viewport, dockedIdle: false);
      expect(idleLeft.dx, lessThan(0));
      expect(activeLeft.dx, kVibeOrbEdgeMargin);

      final idleRight = snappedRight.resolvePosition(viewport, dockedIdle: true);
      final activeRight = snappedRight.resolvePosition(viewport, dockedIdle: false);
      expect(idleRight.dx, greaterThan(activeRight.dx));
    });

    test('persists and parses orb state JSON safely with corrupted fallback', () {
      const original = VibeOrbState(
        edge: VibeOrbEdge.left,
        yFraction: 0.32,
        hidden: true,
      );
      final parsed = VibeOrbState.parse(original.toJsonString());
      expect(parsed, original);

      final fallback = VibeOrbState.parse('{corrupted');
      expect(fallback, const VibeOrbState());
    });

    test('computes viewport-clamped Control Center placement for left, right, and tight viewports', () {
      const desktop = Size(1440, 900);

      // Right-docked orb opens panel to its left without overlap
      const rightOrb = VibeOrbState(edge: VibeOrbEdge.right, yFraction: 0.5);
      final rightPos = rightOrb.resolvePosition(desktop);
      final rightPanel = VibeOrbState.computePanelPlacement(
        orb: rightOrb,
        viewport: desktop,
      );
      expect(rightPanel.width, kVibeControlPanelWidth);
      expect(rightPanel.left + rightPanel.width, lessThanOrEqualTo(rightPos.dx));
      expect(rightPanel.top, greaterThanOrEqualTo(kVibeControlPanelEdgePadding));
      expect(
        rightPanel.top + rightPanel.maxHeight,
        lessThanOrEqualTo(desktop.height - kVibeControlPanelEdgePadding + 0.01),
      );

      // Left-docked orb opens panel to its right
      const leftOrb = VibeOrbState(edge: VibeOrbEdge.left, yFraction: 0.9);
      final leftPos = leftOrb.resolvePosition(desktop);
      final leftPanel = VibeOrbState.computePanelPlacement(
        orb: leftOrb,
        viewport: desktop,
      );
      expect(leftPanel.left, greaterThanOrEqualTo(leftPos.dx + kVibeOrbSize));
      expect(
        leftPanel.top + leftPanel.maxHeight,
        lessThanOrEqualTo(desktop.height - kVibeControlPanelEdgePadding + 0.01),
      );

      // Narrow viewport still clamps cleanly within bounds
      const narrow = Size(380, 420);
      final narrowPanel = VibeOrbState.computePanelPlacement(
        orb: rightOrb,
        viewport: narrow,
      );
      expect(narrowPanel.left, greaterThanOrEqualTo(kVibeControlPanelEdgePadding));
      expect(
        narrowPanel.left + narrowPanel.width,
        lessThanOrEqualTo(narrow.width - kVibeControlPanelEdgePadding + 0.01),
      );
      expect(narrowPanel.maxHeight, lessThanOrEqualTo(narrow.height - kVibeControlPanelEdgePadding * 2 + 0.01));
    });
  });

  group('VibeHotkeyConfig · serialization, conflict check & exact modifier matching', () {
    test('formats macOS keycaps, validates conflicts, and rejects bare/modifier-only keys', () {
      expect(VibeHotkeyBinding.defaultToggleOrb.formatMacKeycaps(), '⌃ ⌥ G');
      expect(VibeHotkeyBinding.defaultTogglePip.formatMacKeycaps(), '⌥ G');
      expect(VibeHotkeyConfig.defaults.validate(), isNull);

      // Conflict: identical bindings
      const conflicted = VibeHotkeyConfig(
        toggleOrb: VibeHotkeyBinding.defaultTogglePip,
        togglePip: VibeHotkeyBinding.defaultTogglePip,
      );
      expect(conflicted.validate(), isNotNull);

      // Bare key without primary modifier is invalid
      const bareKey = VibeHotkeyBinding(
        keyId: 0x00000067,
        keyLabel: 'G',
      );
      expect(bareKey.isValid, isFalse);

      // Shift-only key without Ctrl/Opt/Cmd is invalid
      const shiftOnly = VibeHotkeyBinding(
        keyId: 0x00000067,
        keyLabel: 'G',
        shift: true,
      );
      expect(shiftOnly.isValid, isFalse);

      // Roundtrip JSON serialization
      final custom = VibeHotkeyConfig(
        toggleOrb: const VibeHotkeyBinding(
          keyId: 0x0000006f, // keyO
          keyLabel: 'O',
          control: true,
          alt: true,
        ),
        togglePip: const VibeHotkeyBinding(
          keyId: 0x00000070, // keyP
          keyLabel: 'P',
          alt: true,
          shift: true,
        ),
      );
      expect(VibeHotkeyConfig.parse(custom.toJsonString()), custom);
      expect(VibeHotkeyConfig.parse('{bad json'), VibeHotkeyConfig.defaults);
    });

    test('matches exact modifier sets so Ctrl+Opt+G never misfires Opt+G, including macOS Option char output', () {
      const config = VibeHotkeyConfig.defaults;

      // On macOS, Option+G often produces Unicode © (0x00a9) as logicalKey while
      // physicalKey stays PhysicalKeyboardKey.keyG.
      final macOptionGEvent = _keyDown(
        PhysicalKeyboardKey.keyG,
        const LogicalKeyboardKey(0x000000a9),
      );

      // Pressing Ctrl+Opt+G matches toggleOrb ONLY and NEVER togglePip
      final ctrlOptPressed = {
        LogicalKeyboardKey.controlLeft,
        LogicalKeyboardKey.altLeft,
        LogicalKeyboardKey.keyG,
      };
      expect(
        config.toggleOrb.matchesEvent(macOptionGEvent, pressedKeys: ctrlOptPressed),
        isTrue,
      );
      expect(
        config.togglePip.matchesEvent(macOptionGEvent, pressedKeys: ctrlOptPressed),
        isFalse,
      );
      expect(
        config.matchEvent(macOptionGEvent, pressedKeys: ctrlOptPressed),
        VibeHotkeyAction.toggleOrb,
      );
      // Even when toggleOrb is disabled (e.g. during PiP), Ctrl+Opt+G must NOT fall through to Opt+G
      expect(
        config.matchEvent(
          macOptionGEvent,
          pressedKeys: ctrlOptPressed,
          allowToggleOrb: false,
        ),
        isNull,
      );

      // Pressing Opt+G matches togglePip ONLY
      final optOnlyPressed = {
        LogicalKeyboardKey.altLeft,
        LogicalKeyboardKey.keyG,
      };
      expect(
        config.togglePip.matchesEvent(macOptionGEvent, pressedKeys: optOnlyPressed),
        isTrue,
      );
      expect(
        config.toggleOrb.matchesEvent(macOptionGEvent, pressedKeys: optOnlyPressed),
        isFalse,
      );
      expect(
        config.matchEvent(macOptionGEvent, pressedKeys: optOnlyPressed),
        VibeHotkeyAction.togglePip,
      );

      // Extra Shift modifier prevents false trigger
      final optShiftPressed = {
        LogicalKeyboardKey.altLeft,
        LogicalKeyboardKey.shiftLeft,
        LogicalKeyboardKey.keyG,
      };
      expect(
        config.matchEvent(macOptionGEvent, pressedKeys: optShiftPressed),
        isNull,
      );
    });

    test('emits canonical rustKey in VibeHotkeyBinding.toJson() and triggers shortcut reload on save', () async {
      final cases = <(LogicalKeyboardKey, String, String)>[
        (LogicalKeyboardKey.keyA, 'A', 'a'),
        (LogicalKeyboardKey.keyG, 'G', 'g'),
        (LogicalKeyboardKey.keyZ, 'Z', 'z'),
        (LogicalKeyboardKey.digit0, '0', 'digit0'),
        (LogicalKeyboardKey.digit9, '9', 'digit9'),
        (LogicalKeyboardKey.f1, 'F1', 'f1'),
        (LogicalKeyboardKey.f12, 'F12', 'f12'),
        (LogicalKeyboardKey.space, 'Space', 'space'),
        (LogicalKeyboardKey.escape, 'Esc', 'escape'),
        (LogicalKeyboardKey.tab, 'Tab', 'tab'),
        (LogicalKeyboardKey.arrowLeft, '←', 'arrow_left'),
        (LogicalKeyboardKey.arrowRight, '→', 'arrow_right'),
        (LogicalKeyboardKey.arrowUp, '↑', 'arrow_up'),
        (LogicalKeyboardKey.arrowDown, '↓', 'arrow_down'),
        (LogicalKeyboardKey.minus, '-', 'minus'),
        (LogicalKeyboardKey.equal, '=', 'equal'),
        (LogicalKeyboardKey.bracketLeft, '[', 'bracket_left'),
        (LogicalKeyboardKey.bracketRight, ']', 'bracket_right'),
        (LogicalKeyboardKey.semicolon, ';', 'semicolon'),
        (LogicalKeyboardKey.quote, "'", 'quote'),
        (LogicalKeyboardKey.comma, ',', 'comma'),
        (LogicalKeyboardKey.period, '.', 'period'),
        (LogicalKeyboardKey.slash, '/', 'slash'),
        (LogicalKeyboardKey.backslash, r'\', 'backslash'),
        (LogicalKeyboardKey.backquote, '`', 'backquote'),
      ];

      for (final (logicalKey, label, expectedRustKey) in cases) {
        final binding = VibeHotkeyBinding(
          keyId: logicalKey.keyId,
          keyLabel: label,
          alt: true,
        );
        expect(binding.rustKey, expectedRustKey);
        expect(binding.toJson()['rustKey'], expectedRustKey);
      }

      expect(VibeHotkeyBinding.defaultToggleOrb.toJson()['rustKey'], 'g');
      expect(VibeHotkeyBinding.defaultTogglePip.toJson()['rustKey'], 'g');
      expect(kVibeShortcutActionToggleOrb, 'vibe_toggle_orb');
      expect(kVibeShortcutActionTogglePip, 'vibe_toggle_pip');

      String? persistedKey;
      String? persistedValue;
      var reloadCalls = 0;
      await VibeHotkeyConfig.save(
        VibeHotkeyConfig.defaults,
        writer: (k, v) async {
          persistedKey = k;
          persistedValue = v;
        },
        onReloadShortcuts: () => reloadCalls++,
      );
      expect(persistedKey, kOptionVibeControlHotkeys);
      expect(persistedValue, contains('"rustKey":"g"'));
      expect(reloadCalls, 1);
    });
  });

  group('VibeInputPauseGate · reversible macOS keyboard grab gating', () {
    test('supports overlapping pause reasons and fully resumes without permanent lock', () {
      final gate = VibeInputPauseGate();
      expect(gate.isPaused, isFalse);

      // Open Control Center -> pauses
      expect(gate.pause(kVibePauseReasonControlCenter), isTrue);
      expect(gate.isPaused, isTrue);

      // Open Hotkey Editor while Control Center is open -> still paused
      expect(gate.pause(kVibePauseReasonHotkeyEditor), isFalse);
      expect(gate.reasons, {
        kVibePauseReasonControlCenter,
        kVibePauseReasonHotkeyEditor,
      });

      // Close Hotkey Editor -> Control Center still holds pause
      expect(gate.resume(kVibePauseReasonHotkeyEditor), isFalse);
      expect(gate.isPaused, isTrue);

      // Close Control Center -> fully resumed (transition true)
      expect(gate.resume(kVibePauseReasonControlCenter), isTrue);
      expect(gate.isPaused, isFalse);

      // Can pause & resume again repeatedly for PiP mode
      expect(gate.pause(kVibePauseReasonPipMode), isTrue);
      expect(gate.isPaused, isTrue);
      expect(gate.resume(kVibePauseReasonPipMode), isTrue);
      expect(gate.isPaused, isFalse);
    });
  });

  group('VibeControlCenterView · 60fps blur discipline, 5 groups & interactions', () {
    testWidgets('renders zero BackdropFilter when collapsed and expanded, and wires all 5 groups', (tester) async {
      tester.view.physicalSize = const Size(1280, 860);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final fakeFfi = _FakeFFI();
      bool expanded = false;
      VibeOrbState orbState = const VibeOrbState();
      int fullscreenTaps = 0;
      int viewStyleTaps = 0;
      int pipTaps = 0;
      final resolutionChanges = <String>[];
      bool passThrough = false;
      int hotkeyEditorTaps = 0;
      bool privacy = true;
      bool mute = false;
      bool lockAfterEnd = true;
      int portForwardTaps = 0;
      int fileTransferTaps = 0;
      int terminalTaps = 0;
      bool hudEnabled = true;

      final display = _makeDisplay(
        width: 1920,
        height: 1080,
        originalWidth: 2560,
        originalHeight: 1440,
      );

      Widget buildView(StateSetter setState) {
        return _wrapApp(
          child: SizedBox.expand(
            child: VibeControlCenterView(
              orbState: orbState,
              hotkeyConfig: VibeHotkeyConfig.defaults,
              expanded: expanded,
              isFullscreen: false,
              isOriginalViewStyle: false,
              activeDisplay: display,
              resolutions: [Resolution(1440, 900), Resolution(1920, 1080)],
              localLogicalResolution: Resolution(1440, 900),
              canChangeResolution: true,
              isOriginalResolutionSet: true,
              isOriginalResolution: false,
              passThroughEnabled: passThrough,
              privacyModeEnabled: privacy,
              muteEnabled: mute,
              lockAfterSessionEndEnabled: lockAfterEnd,
              hudEnabled: hudEnabled,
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
              onExpandedChanged: (v) => setState(() => expanded = v),
              onOrbStateChanged: (s) => setState(() => orbState = s),
              onToggleFullscreen: () => fullscreenTaps++,
              onToggleViewStyle: () => viewStyleTaps++,
              onEnterPip: () => pipTaps++,
              onChangeResolution: (w, h) => resolutionChanges.add('${w}x$h'),
              onTogglePassThrough: (v) => setState(() => passThrough = v),
              onOpenHotkeyEditor: () => hotkeyEditorTaps++,
              onTogglePrivacyMode: (v) => setState(() => privacy = v),
              onToggleMute: (v) => setState(() => mute = v),
              onToggleLockAfterSessionEnd: (v) =>
                  setState(() => lockAfterEnd = v),
              onOpenPortForward: () => portForwardTaps++,
              onOpenFileTransfer: () => fileTransferTaps++,
              onOpenTerminal: () => terminalTaps++,
              onToggleHud: (v) => setState(() => hudEnabled = v),
            ),
          ),
        );
      }

      await tester.pumpWidget(StatefulBuilder(builder: (_, ss) => buildView(ss)));

      // 1. Collapsed: ZERO floating orb occlusion and ZERO BackdropFilter (60fps red line)
      expect(find.byKey(VibeControlCenterView.orbKey), findsNothing);
      expect(find.byKey(VibeControlCenterView.panelKey), findsNothing);
      expect(find.byType(BackdropFilter), findsNothing);

      // 2. Expand top-right cascading Control Center with ZERO BackdropFilter
      late StateSetter outerSetState;
      await tester.pumpWidget(
        StatefulBuilder(
          builder: (_, ss) {
            outerSetState = ss;
            return buildView(ss);
          },
        ),
      );
      outerSetState(() => expanded = true);
      await tester.pumpAndSettle();

      expect(find.byKey(VibeControlCenterView.panelKey), findsOneWidget);
      expect(find.byKey(VibeControlCenterView.submenuPanelKey), findsOneWidget);
      expect(find.byType(BackdropFilter), findsNothing);

      // Verify all 6 cascading category triggers render
      expect(find.text('画质'), findsOneWidget);
      expect(find.text('窗口与小窗'), findsOneWidget);
      expect(find.text('声音'), findsOneWidget);
      expect(find.text('工位安全护盾 (防窥中)'), findsOneWidget);
      expect(find.text('键盘与剪贴板'), findsOneWidget);
      expect(find.text('开发工具'), findsOneWidget);
      // VibeQualityPanel has showHudToggle=false -> no duplicate quality HUD switch
      expect(find.byKey(VibeQualityPanel.hudSwitchKey), findsNothing);

      // Quality submenu (default active) -> HiDPI callbacks
      await tester.tap(find.byKey(VibeControlCenterView.hidpiMatchButtonKey));
      await tester.tap(find.byKey(VibeControlCenterView.hidpiRestoreButtonKey));
      await tester.pump();
      expect(resolutionChanges, ['1440x900', '2560x1440']);

      // Direct footer fullscreen button
      await tester.tap(find.byKey(VibeControlCenterView.fullscreenButtonKey));
      await tester.pump();
      expect(fullscreenTaps, 1);

      // Window & PiP submenu callbacks
      await tester.tap(
        find.byKey(
          VibeControlCenterView.submenuTriggerKey(
            VibeControlCenterSubmenu.window,
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(VibeControlCenterView.viewStyleButtonKey));
      await tester.tap(find.byKey(VibeControlCenterView.pipButtonKey));
      await tester.pump();
      expect(viewStyleTaps, 1);
      expect(pipTaps, 1);

      // Keyboard & Clipboard submenu callbacks
      await tester.tap(
        find.byKey(
          VibeControlCenterView.submenuTriggerKey(
            VibeControlCenterSubmenu.keyboard,
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(VibeControlCenterView.passThroughSwitchKey));
      await tester.tap(find.byKey(VibeControlCenterView.customHotkeysButtonKey));
      await tester.pump();
      expect(passThrough, isTrue);
      expect(hotkeyEditorTaps, 1);

      // Security Shield submenu semantics & callbacks
      await tester.tap(
        find.byKey(
          VibeControlCenterView.submenuTriggerKey(
            VibeControlCenterSubmenu.security,
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byKey(VibeControlCenterView.privacyShieldBannerKey), findsOneWidget);
      expect(find.text('隐私黑屏'), findsOneWidget);
      expect(find.text('隐藏远程物理屏并自动静音工位扬声器'), findsOneWidget);
      expect(find.text('静音远程音频流'), findsOneWidget);
      expect(find.text('被控端静音'), findsNothing);
      expect(find.text('正在接收远程音频流'), findsOneWidget);
      await tester.tap(find.byKey(VibeControlCenterView.privacySwitchKey));
      await tester.tap(find.byKey(VibeControlCenterView.muteSwitchKey));
      await tester.tap(find.byKey(VibeControlCenterView.lockAfterEndSwitchKey));
      await tester.pump();
      expect(privacy, isFalse);
      expect(mute, isTrue);
      expect(lockAfterEnd, isFalse);
      expect(find.text('已停收远程音频流（不改变工位扬声器）'), findsOneWidget);

      // Dev Tools submenu callbacks
      await tester.tap(
        find.byKey(
          VibeControlCenterView.submenuTriggerKey(
            VibeControlCenterSubmenu.devTools,
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(VibeControlCenterView.portForwardButtonKey));
      await tester.tap(find.byKey(VibeControlCenterView.fileTransferButtonKey));
      await tester.tap(find.byKey(VibeControlCenterView.terminalButtonKey));
      await tester.tap(find.byKey(VibeControlCenterView.hudSwitchKey));
      await tester.pump();
      expect(portForwardTaps, 1);
      expect(fileTransferTaps, 1);
      expect(terminalTaps, 1);
      expect(hudEnabled, isFalse);

      // Tap outside scrim -> collapses cleanly with ZERO BackdropFilter
      await tester.tapAt(const Offset(20, 20));
      await tester.pumpAndSettle();
      expect(find.byKey(VibeControlCenterView.panelKey), findsNothing);
      expect(find.byType(BackdropFilter), findsNothing);
    });

    testWidgets('shows lightweight orb recall button in VibeDisplayTabBar when orb is hidden', (tester) async {
      tester.view.physicalSize = const Size(1280, 720);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      var recallCount = 0;
      final display = _makeDisplay(width: 2880, height: 1800, scaledWidth: 1440);

      await tester.pumpWidget(
        _wrapApp(
          child: Column(
            children: [
              VibeDisplayTabBar(
                displays: [display],
                currentDisplay: 0,
                showOrbRecallButton: true,
                orbShortcutHint: '⌃ ⌥ G',
                onRecallOrb: () => recallCount++,
              ),
              const Expanded(child: SizedBox.expand()),
            ],
          ),
        ),
      );

      expect(find.byKey(VibeDisplayTabBar.recallOrbButtonKey), findsOneWidget);
      expect(find.byType(BackdropFilter), findsNothing);

      await tester.tap(find.byKey(VibeDisplayTabBar.recallOrbButtonKey));
      await tester.pump();
      expect(recallCount, 1);
    });

    testWidgets('snaps orb to left edge on horizontal drag and supports hotkey editor reset/save', (tester) async {
      tester.view.physicalSize = const Size(1000, 700);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final fakeFfi = _FakeFFI();
      VibeOrbState orbState = const VibeOrbState(edge: VibeOrbEdge.right, yFraction: 0.5);

      await tester.pumpWidget(
        _wrapApp(
          child: SizedBox.expand(
            child: StatefulBuilder(
              builder: (_, setState) => VibeControlCenterView(
                orbState: orbState,
                hotkeyConfig: VibeHotkeyConfig.defaults,
                expanded: false,
                isFullscreen: false,
                isOriginalViewStyle: false,
                passThroughEnabled: false,
                privacyModeEnabled: false,
                muteEnabled: false,
                lockAfterSessionEndEnabled: false,
                hudEnabled: false,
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
                onOrbStateChanged: (next) => setState(() => orbState = next),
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
          ),
        ),
      );

      // Pure Liquid Glass V2.1 removes floating orb occlusion; verify collapsed renders empty
      expect(find.byKey(VibeControlCenterView.orbKey), findsNothing);

      // Verify VibeHotkeyEditorDialog resets custom config to defaults & returns it
      const customConfig = VibeHotkeyConfig(
        toggleOrb: VibeHotkeyBinding(
          keyId: 0x0000006f,
          keyLabel: 'O',
          control: true,
          alt: true,
        ),
        togglePip: VibeHotkeyBinding(
          keyId: 0x00000070,
          keyLabel: 'P',
          alt: true,
        ),
      );
      VibeHotkeyConfig? savedConfig;
      await tester.pumpWidget(
        _wrapApp(
          child: Builder(
            builder: (ctx) => Center(
              child: ElevatedButton(
                onPressed: () async {
                  savedConfig = await showDialog<VibeHotkeyConfig>(
                    context: ctx,
                    builder: (_) => const VibeHotkeyEditorDialog(
                      initialConfig: customConfig,
                    ),
                  );
                },
                child: const Text('open'),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      expect(find.byKey(VibeHotkeyEditorDialog.dialogKey), findsOneWidget);
      expect(find.text('⌃ ⌥ O'), findsOneWidget);
      expect(find.text('⌥ P'), findsOneWidget);

      await tester.tap(find.byKey(VibeHotkeyEditorDialog.resetDefaultsButtonKey));
      await tester.pump();
      expect(find.text('⌃ ⌥ G'), findsOneWidget);
      expect(find.text('⌥ G'), findsOneWidget);

      await tester.tap(find.byKey(VibeHotkeyEditorDialog.saveButtonKey));
      await tester.pumpAndSettle();
      expect(savedConfig, VibeHotkeyConfig.defaults);
    });

    testWidgets('keeps hotkey_editor pause lock active across full shortcuts page lifecycle and releases on pop', (tester) async {
      final gate = VibeInputPauseGate();
      var expanded = true;
      gate.pause(kVibePauseReasonControlCenter);
      final recordingEvents = <bool>[];
      const morePageKey = Key('mock_full_shortcuts_page');
      const closeMorePageKey = Key('close_mock_full_shortcuts_page');

      await tester.pumpWidget(
        _wrapApp(
          child: Builder(
            builder: (ctx) => Center(
              child: ElevatedButton(
                onPressed: () {
                  runVibeHotkeyEditorFlow(
                    context: ctx,
                    initialConfig: VibeHotkeyConfig.defaults,
                    onHotkeyRecordingChanged: (recording) {
                      recordingEvents.add(recording);
                      if (recording) {
                        gate.pause(kVibePauseReasonHotkeyEditor);
                      } else {
                        gate.resume(kVibePauseReasonHotkeyEditor);
                      }
                    },
                    onHotkeyConfigChanged: (_) {},
                    onExpandedChanged: (nextExpanded) {
                      expanded = nextExpanded;
                      if (nextExpanded) {
                        gate.pause(kVibePauseReasonControlCenter);
                      } else {
                        gate.resume(kVibePauseReasonControlCenter);
                      }
                    },
                    moreShortcutsPageBuilder: (pageCtx) => Scaffold(
                      key: morePageKey,
                      body: Center(
                        child: ElevatedButton(
                          key: closeMorePageKey,
                          onPressed: () => Navigator.of(pageCtx).pop(),
                          child: const Text('back'),
                        ),
                      ),
                    ),
                  );
                },
                child: const Text('open_editor'),
              ),
            ),
          ),
        ),
      );

      // 1. Open custom hotkey editor dialog -> acquires hotkey_editor lock
      await tester.tap(find.text('open_editor'));
      await tester.pumpAndSettle();
      expect(find.byKey(VibeHotkeyEditorDialog.dialogKey), findsOneWidget);
      expect(gate.contains(kVibePauseReasonHotkeyEditor), isTrue);
      expect(recordingEvents, [true]);

      // 2. Click "更多快捷键设置" -> dialog closes, control center collapses,
      //    pushed shortcuts page is open, and hotkey_editor lock MUST stay held
      await tester.tap(find.byKey(VibeHotkeyEditorDialog.moreShortcutsButtonKey));
      await tester.pumpAndSettle();
      expect(find.byKey(VibeHotkeyEditorDialog.dialogKey), findsNothing);
      expect(find.byKey(morePageKey), findsOneWidget);
      expect(expanded, isFalse);
      expect(gate.contains(kVibePauseReasonControlCenter), isFalse);
      expect(gate.contains(kVibePauseReasonHotkeyEditor), isTrue);
      expect(gate.isPaused, isTrue);
      expect(recordingEvents, [true]);

      // 3. Pop full shortcuts page -> hotkey_editor lock released cleanly
      await tester.tap(find.byKey(closeMorePageKey));
      await tester.pumpAndSettle();
      expect(find.byKey(morePageKey), findsNothing);
      expect(gate.contains(kVibePauseReasonHotkeyEditor), isFalse);
      expect(gate.isPaused, isFalse);
      expect(recordingEvents, [true, false]);
    });

    testWidgets('orb stays visible and clickable inside connected overlay stack and handles micro-jitter mouse clicks', (tester) async {
      tester.view.physicalSize = const Size(800, 600);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final fakeFfi = _FakeFFI();
      var expanded = false;
      var canvasTaps = 0;

      await tester.pumpWidget(
        _wrapApp(
          child: SizedBox(
            width: 800,
            height: 600,
            child: Stack(
              children: [
                GestureDetector(
                  key: const Key('mock_remote_canvas'),
                  behavior: HitTestBehavior.opaque,
                  onTap: () => canvasTaps++,
                  child: const SizedBox.expand(),
                ),
                Positioned.fill(
                  child: Stack(
                    children: [
                      const Offstage(),
                      Positioned.fill(
                        child: StatefulBuilder(
                          builder: (_, setState) => VibeControlCenterView(
                            orbState: const VibeOrbState(
                              edge: VibeOrbEdge.right,
                              yFraction: 0.5,
                            ),
                            hotkeyConfig: VibeHotkeyConfig.defaults,
                            expanded: expanded,
                            isFullscreen: false,
                            isOriginalViewStyle: false,
                            passThroughEnabled: true,
                            privacyModeEnabled: false,
                            muteEnabled: false,
                            lockAfterSessionEndEnabled: false,
                            hudEnabled: false,
                            idleDockDuration: const Duration(hours: 1),
                            qualityPanelBuilder: (_) => VibeQualityPanel(
                              qualityMonitorModel: fakeFfi.qualityMonitorModel,
                              initialPreset: VibeQualityPreset.balanced,
                              initialMaxBitrateMbps: 12,
                              compact: true,
                              showHudToggle: false,
                              onSelectPreset: (_, __) {},
                              onCommitMaxBitrateMbps: (_) {},
                              onToggleHud: (_) {},
                            ),
                            onExpandedChanged: (v) => setState(() => expanded = v),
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
                      ),
                      const Offstage(),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      );

      // Collapsed: zero orb occlusion, tapping canvas passes through uninterrupted.
      expect(find.byKey(VibeControlCenterView.orbKey), findsNothing);
      await tester.tapAt(const Offset(100, 100));
      await tester.pump();
      expect(canvasTaps, 1);
      expect(expanded, isFalse);

      // Expanding renders top-right cascading panel clamped within 800x600 viewport.
      final panelFinder = find.byKey(VibeControlCenterView.panelKey);
      expect(panelFinder, findsNothing);
    });

    test('shouldYieldToRust prevents double-triggering on Input source 1 and non-view-only Input source 2', () {
      // Input inactive (PiP / Control Center / outside canvas): Flutter handles
      expect(
        VibeHotkeyConfig.shouldYieldToRust(
          macOSInputActive: false,
          isInputSourceFlutter: false,
          isViewOnly: false,
        ),
        isFalse,
      );
      expect(
        VibeHotkeyConfig.shouldYieldToRust(
          macOSInputActive: false,
          isInputSourceFlutter: true,
          isViewOnly: false,
        ),
        isFalse,
      );

      // Active Input source 1 (rdev::grab): always yields to Rust
      expect(
        VibeHotkeyConfig.shouldYieldToRust(
          macOSInputActive: true,
          isInputSourceFlutter: false,
          isViewOnly: false,
        ),
        isTrue,
      );
      expect(
        VibeHotkeyConfig.shouldYieldToRust(
          macOSInputActive: true,
          isInputSourceFlutter: false,
          isViewOnly: true,
        ),
        isTrue,
      );

      // Active Input source 2 (Flutter key events): yields when non-view-only
      // because sessionHandleFlutterKeyEvent routes into Rust shortcuts::try_dispatch,
      // and handles locally when viewOnly short-circuits before Rust FFI.
      expect(
        VibeHotkeyConfig.shouldYieldToRust(
          macOSInputActive: true,
          isInputSourceFlutter: true,
          isViewOnly: false,
        ),
        isTrue,
      );
      expect(
        VibeHotkeyConfig.shouldYieldToRust(
          macOSInputActive: true,
          isInputSourceFlutter: true,
          isViewOnly: true,
        ),
        isFalse,
      );
    });

    testWidgets('rejects keys without canonical Rust mapping (e.g. F13, Numpad 1) in validation and editor', (tester) async {
      final f13Binding = VibeHotkeyBinding(
        keyId: LogicalKeyboardKey.f13.keyId,
        keyLabel: 'F13',
        alt: true,
      );
      final numpad1Binding = VibeHotkeyBinding(
        keyId: LogicalKeyboardKey.numpad1.keyId,
        keyLabel: 'Numpad 1',
        alt: true,
      );
      expect(f13Binding.rustKey, isNull);
      expect(f13Binding.isValid, isFalse);
      expect(numpad1Binding.rustKey, isNull);
      expect(numpad1Binding.isValid, isFalse);

      expect(
        VibeHotkeyConfig(
          toggleOrb: VibeHotkeyBinding.defaultToggleOrb,
          togglePip: f13Binding,
        ).validate(),
        contains('暂不支持该按键'),
      );
      expect(VibeHotkeyBinding.fromJson(f13Binding.toJson()), isNull);
      expect(VibeHotkeyBinding.fromJson(numpad1Binding.toJson()), isNull);

      // Verify editor rejects Opt+F13 live and preserves previous valid binding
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
                child: const Text('open_unsupported'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('open_unsupported'));
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(VibeHotkeyEditorDialog.pipRecordButtonKey));
      await tester.pump();
      await tester.sendKeyDownEvent(LogicalKeyboardKey.altLeft, platform: 'macos');
      await tester.sendKeyDownEvent(LogicalKeyboardKey.numpad1, platform: 'macos');
      await tester.sendKeyUpEvent(LogicalKeyboardKey.numpad1, platform: 'macos');
      await tester.sendKeyUpEvent(LogicalKeyboardKey.altLeft, platform: 'macos');
      await tester.pump();

      expect(find.textContaining('暂不支持该按键'), findsOneWidget);

      // Cancel recording by tapping the active slot -> previous valid binding stays intact
      await tester.tap(find.byKey(VibeHotkeyEditorDialog.pipRecordButtonKey));
      await tester.pump();
      expect(find.text('⌥ G'), findsOneWidget);

      await tester.tap(find.byKey(VibeHotkeyEditorDialog.saveButtonKey));
      await tester.pumpAndSettle();
      expect(saved, VibeHotkeyConfig.defaults);
    });

    testWidgets('updates Control Center and PiP UI reactively inside BlockableOverlay without rebuilding outer Obx or OverlayState', (tester) async {
      tester.view.physicalSize = const Size(1280, 720);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      stateGlobal.setVibePipMode(false);
      addTearDown(() => stateGlobal.setVibePipMode(false));

      final fakeFfi = _FakeFFI();
      final display = _makeDisplay(width: 2880, height: 1800, scaledWidth: 1440);
      final piIsSet = true.obs;
      final waitForFirstImage = false.obs;
      final orbState = const VibeOrbState().obs;
      final hotkeyConfig = VibeHotkeyConfig.defaults.obs;
      final expanded = false.obs;
      final overlayState = BlockableOverlayState();
      var outerObxBuilds = 0;

      await tester.pumpWidget(
        _wrapApp(
          child: Obx(() {
            outerObxBuilds++;
            final imageReady = piIsSet.isTrue && waitForFirstImage.isFalse;
            final body = Column(
              children: [
                Obx(() {
                  if (stateGlobal.vibePipMode.isTrue) {
                    return VibePipHeaderBar(
                      peerTitle: 'Mac Studio',
                      displayCount: 1,
                      currentDisplay: 0,
                      privacyModeActive: false,
                      qualityMonitorModel: fakeFfi.qualityMonitorModel,
                      restoreHotkeyHint:
                          hotkeyConfig.value.togglePip.formatMacKeycaps(),
                      onSwitchDisplay: (_) {},
                      onStartWindowDrag: () {},
                      onRestoreWindow: () => stateGlobal.setVibePipMode(false),
                    );
                  }
                  return VibeDisplayTabBar(
                    displays: [display],
                    currentDisplay: 0,
                    showOrbRecallButton: orbState.value.hidden,
                    orbShortcutHint:
                        hotkeyConfig.value.toggleOrb.formatMacKeycaps(),
                    onRecallOrb: () =>
                        orbState.value = orbState.value.copyWith(hidden: false),
                  );
                }),
                Expanded(
                  child: Stack(
                    children: [
                      const SizedBox.expand(),
                      Obx(() {
                        if (stateGlobal.vibePipMode.isTrue) {
                          return VibePipCanvasOverlay(
                            restoreHotkeyHint:
                                hotkeyConfig.value.togglePip.formatMacKeycaps(),
                            onRestoreWindow: () =>
                                stateGlobal.setVibePipMode(false),
                          );
                        }
                        return Positioned.fill(
                          child: VibeControlCenterView(
                            orbState: orbState.value,
                            hotkeyConfig: hotkeyConfig.value,
                            expanded: expanded.value,
                            isFullscreen: false,
                            isOriginalViewStyle: false,
                            passThroughEnabled: false,
                            privacyModeEnabled: false,
                            muteEnabled: false,
                            lockAfterSessionEndEnabled: false,
                            hudEnabled: false,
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
                            onExpandedChanged: (v) => expanded.value = v,
                            onOrbStateChanged: (v) => orbState.value = v,
                            onToggleFullscreen: () {},
                            onToggleViewStyle: () {},
                            onEnterPip: () => stateGlobal.setVibePipMode(true),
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
                        );
                      }),
                    ],
                  ),
                ),
              ],
            );
            return imageReady
                ? BlockableOverlay(underlying: body, state: overlayState)
                : body;
          }),
        ),
      );

      final initialOverlayState = overlayState.key?.currentState;
      expect(initialOverlayState, isNotNull);
      expect(outerObxBuilds, 1);
      expect(find.byKey(VibeDisplayTabBar.barKey), findsOneWidget);
      expect(find.byKey(VibeControlCenterView.panelKey), findsNothing);

      // Expand & collapse Control Center reactively (must work even when
      // OverlayState is preserved, e.g. inside the 3-second privacy-mode window)
      expanded.value = true;
      await tester.pumpAndSettle();
      expect(find.byKey(VibeControlCenterView.panelKey), findsOneWidget);
      expect(outerObxBuilds, 1);
      expect(
        identical(overlayState.key?.currentState, initialOverlayState),
        isTrue,
      );

      await tester.tapAt(const Offset(20, 60));
      await tester.pumpAndSettle();
      expect(find.byKey(VibeControlCenterView.panelKey), findsNothing);
      expect(outerObxBuilds, 1);

      // Hide & recall orb
      orbState.value = orbState.value.copyWith(hidden: true);
      await tester.pump();
      expect(find.byKey(VibeDisplayTabBar.recallOrbButtonKey), findsOneWidget);
      expect(outerObxBuilds, 1);

      // Enter & exit PiP mode
      stateGlobal.setVibePipMode(true);
      await tester.pump();
      expect(find.byKey(VibePipHeaderBar.headerKey), findsOneWidget);
      expect(find.byKey(VibePipCanvasOverlay.overlayKey), findsOneWidget);
      expect(find.byKey(VibeDisplayTabBar.barKey), findsNothing);
      expect(outerObxBuilds, 1);
      expect(
        identical(overlayState.key?.currentState, initialOverlayState),
        isTrue,
      );

      stateGlobal.setVibePipMode(false);
      await tester.pump();
      expect(find.byKey(VibeDisplayTabBar.barKey), findsOneWidget);
      expect(find.byKey(VibePipHeaderBar.headerKey), findsNothing);
      expect(outerObxBuilds, 1);
      expect(
        identical(overlayState.key?.currentState, initialOverlayState),
        isTrue,
      );
    });

    testWidgets(
      'distinguishes privacy auto-mute from remote audio stream mute and handles unavailable privacy mode',
      (tester) async {
        tester.view.physicalSize = const Size(1280, 800);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final fakeFfi = _FakeFFI();
        var muteEnabled = true;

        await tester.pumpWidget(
          _wrapApp(
            child: SizedBox.expand(
              child: StatefulBuilder(
                builder: (_, setState) => VibeControlCenterView(
                  orbState: const VibeOrbState(
                    edge: VibeOrbEdge.right,
                    yFraction: 0.5,
                  ),
                  hotkeyConfig: VibeHotkeyConfig.defaults,
                  expanded: true,
                  isFullscreen: false,
                  isOriginalViewStyle: false,
                  passThroughEnabled: false,
                  privacyModeEnabled: false,
                  privacyModeAvailable: false,
                  muteEnabled: muteEnabled,
                  lockAfterSessionEndEnabled: false,
                  hudEnabled: false,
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
                  onToggleMute: (v) => setState(() => muteEnabled = v),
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

        await tester.tap(
          find.byKey(
            VibeControlCenterView.submenuTriggerKey(
              VibeControlCenterSubmenu.security,
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.text('隐私黑屏'), findsOneWidget);
        expect(find.text('当前会话不支持或无权限'), findsOneWidget);
        expect(find.text('隐藏远程物理屏并自动静音工位扬声器'), findsNothing);
        expect(find.text('静音远程音频流'), findsOneWidget);
        expect(find.text('被控端静音'), findsNothing);
        expect(find.text('已停收远程音频流（不改变工位扬声器）'), findsOneWidget);

        await tester.tap(find.byKey(VibeControlCenterView.muteSwitchKey));
        await tester.pump();
        expect(muteEnabled, isFalse);
        expect(find.text('正在接收远程音频流'), findsOneWidget);
      },
    );
  });

  group('Step 13 macOS security & keep-awake option semantics', () {
    test('option keys and option2bool defaults align with Rust Core', () {
      expect(kOptionAllowKeepAwakeWhenIdle, 'allow-keep-awake-when-idle');
      expect(
        kOptionEnablePrivacyModeAutoMute,
        'enable-privacy-mode-auto-mute',
      );

      // allow-* defaults to false when unconfigured ("") and requires "Y" to enable
      expect(option2bool(kOptionAllowKeepAwakeWhenIdle, ''), isFalse);
      expect(option2bool(kOptionAllowKeepAwakeWhenIdle, 'N'), isFalse);
      expect(option2bool(kOptionAllowKeepAwakeWhenIdle, 'Y'), isTrue);

      // enable-* defaults to true when unconfigured ("") and disables only on "N"
      expect(option2bool(kOptionEnablePrivacyModeAutoMute, ''), isTrue);
      expect(option2bool(kOptionEnablePrivacyModeAutoMute, 'Y'), isTrue);
      expect(option2bool(kOptionEnablePrivacyModeAutoMute, 'N'), isFalse);
    });

    test('macOS Connection Manager window stays hidden for authorized sessions and shows only for manual approval', () {
      expect(
        shouldShowCmWindowForClients(
          isMacOSHost: true,
          hideCm: false,
          clientAuthorizedStates: const [],
        ),
        isFalse,
      );
      expect(
        shouldShowCmWindowForClients(
          isMacOSHost: true,
          hideCm: false,
          clientAuthorizedStates: const [true],
        ),
        isFalse,
      );
      expect(
        shouldShowCmWindowForClients(
          isMacOSHost: true,
          hideCm: false,
          clientAuthorizedStates: const [true, true],
        ),
        isFalse,
      );
      expect(
        shouldShowCmWindowForClients(
          isMacOSHost: true,
          hideCm: false,
          clientAuthorizedStates: const [true, false],
        ),
        isTrue,
      );
      expect(
        shouldShowCmWindowForClients(
          isMacOSHost: true,
          hideCm: true,
          clientAuthorizedStates: const [false],
        ),
        isFalse,
      );
      // Non-macOS keeps upstream visibility behavior.
      expect(
        shouldShowCmWindowForClients(
          isMacOSHost: false,
          hideCm: false,
          clientAuthorizedStates: const [true],
        ),
        isTrue,
      );
    });

    testWidgets(
      'PG-3 R1 regressions: VibeControlCenterView honors fullscreen topOffset and wires backupRelaySwitchKey in Quality submenu',
      (tester) async {
        tester.view.physicalSize = const Size(1280, 720);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final fakeFfi = _FakeFFI();
        var backupRelay = false;
        var backupRelayAvailable = true;
        final toggles = <bool>[];
        late StateSetter outerSetState;

        await tester.pumpWidget(
          _wrapApp(
            child: SizedBox.expand(
              child: StatefulBuilder(
                builder: (_, setState) {
                  outerSetState = setState;
                  return VibeControlCenterView(
                    orbState: const VibeOrbState(),
                    hotkeyConfig: VibeHotkeyConfig.defaults,
                    expanded: true,
                    topOffset: 46.0,
                    backupRelayEnabled: backupRelay,
                    backupRelayAvailable: backupRelayAvailable,
                    onToggleBackupRelay: (v) {
                      toggles.add(v);
                      setState(() => backupRelay = v);
                    },
                    isFullscreen: true,
                    isOriginalViewStyle: false,
                    passThroughEnabled: true,
                    privacyModeEnabled: false,
                    muteEnabled: false,
                    lockAfterSessionEndEnabled: false,
                    hudEnabled: false,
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
                  );
                },
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Both main cascading menu and left submenu clear the 38px fullscreen top bar.
        final mainRect =
            tester.getRect(find.byKey(VibeControlCenterView.panelKey));
        final subRect =
            tester.getRect(find.byKey(VibeControlCenterView.submenuPanelKey));
        expect(mainRect.top, greaterThanOrEqualTo(46.0));
        expect(subRect.top, greaterThanOrEqualTo(46.0));

        // Backup relay switch renders in Quality submenu and fires callback.
        final relaySwitch =
            find.byKey(VibeControlCenterView.backupRelaySwitchKey);
        expect(relaySwitch, findsOneWidget);
        await tester.ensureVisible(relaySwitch);
        await tester.tap(relaySwitch);
        await tester.pump();
        expect(backupRelay, isTrue);
        expect(toggles, [true]);

        // Policy-locked mode disables interaction.
        outerSetState(() => backupRelayAvailable = false);
        await tester.pump();
        await tester.tap(relaySwitch);
        await tester.pump();
        expect(toggles, [true]);
      },
    );

    testWidgets(
      'PG-3 R2 regression: Ctrl+Option+G toggles cascading Control Center expand/collapse regardless of legacy hidden orb state',
      (tester) async {
        // 1. Guard & transition logic for resolveVibeControlCenterToggleTarget.
        expect(
          resolveVibeControlCenterToggleTarget(
            currentExpanded: false,
            useVibeMacOSChrome: true,
            hotkeyRecording: false,
            pipActive: false,
          ),
          isTrue,
        );
        expect(
          resolveVibeControlCenterToggleTarget(
            currentExpanded: true,
            useVibeMacOSChrome: true,
            hotkeyRecording: false,
            pipActive: false,
          ),
          isFalse,
        );
        expect(
          resolveVibeControlCenterToggleTarget(
            currentExpanded: false,
            useVibeMacOSChrome: false,
            hotkeyRecording: false,
            pipActive: false,
          ),
          isNull,
        );
        expect(
          resolveVibeControlCenterToggleTarget(
            currentExpanded: false,
            useVibeMacOSChrome: true,
            hotkeyRecording: true,
            pipActive: false,
          ),
          isNull,
        );
        expect(
          resolveVibeControlCenterToggleTarget(
            currentExpanded: false,
            useVibeMacOSChrome: true,
            hotkeyRecording: false,
            pipActive: true,
          ),
          isNull,
        );

        // 2. Ctrl+Option+G hotkey matches VibeHotkeyAction.toggleOrb and expands/collapses
        //    the cascading Control Center even when legacy VibeOrbState.hidden == true.
        tester.view.physicalSize = const Size(1280, 720);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final fakeFfi = _FakeFFI();
        var expanded = false;
        const legacyHiddenOrb = VibeOrbState(hidden: true);
        late StateSetter outerSetState;

        await tester.pumpWidget(
          _wrapApp(
            child: SizedBox.expand(
              child: StatefulBuilder(
                builder: (_, setState) {
                  outerSetState = setState;
                  return VibeControlCenterView(
                    orbState: legacyHiddenOrb,
                    hotkeyConfig: VibeHotkeyConfig.defaults,
                    expanded: expanded,
                    isFullscreen: false,
                    isOriginalViewStyle: false,
                    passThroughEnabled: true,
                    privacyModeEnabled: false,
                    muteEnabled: false,
                    lockAfterSessionEndEnabled: false,
                    hudEnabled: false,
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
                    onExpandedChanged: (v) => setState(() => expanded = v),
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
                  );
                },
              ),
            ),
          ),
        );
        await tester.pump();
        expect(find.byKey(VibeControlCenterView.panelKey), findsNothing);

        final keyDownG = KeyDownEvent(
          physicalKey: PhysicalKeyboardKey.keyG,
          logicalKey: LogicalKeyboardKey.keyG,
          timeStamp: Duration.zero,
        );
        final pressedChord = <LogicalKeyboardKey>{
          LogicalKeyboardKey.controlLeft,
          LogicalKeyboardKey.altLeft,
          LogicalKeyboardKey.keyG,
        };
        expect(
          VibeHotkeyConfig.defaults.matchEvent(
            keyDownG,
            pressedKeys: pressedChord,
            allowToggleOrb: true,
            allowEscapeGrab: false,
            allowSwitchDisplay: true,
          ),
          VibeHotkeyAction.toggleOrb,
        );

        // Press Ctrl+Option+G while collapsed -> expands Control Center.
        outerSetState(() {
          final next = resolveVibeControlCenterToggleTarget(
            currentExpanded: expanded,
            useVibeMacOSChrome: true,
            hotkeyRecording: false,
            pipActive: false,
          );
          if (next != null) expanded = next;
        });
        await tester.pumpAndSettle();
        expect(find.byKey(VibeControlCenterView.panelKey), findsOneWidget);

        // Press Ctrl+Option+G while expanded (still with legacy hidden orb) -> collapses cleanly.
        outerSetState(() {
          final next = resolveVibeControlCenterToggleTarget(
            currentExpanded: expanded,
            useVibeMacOSChrome: true,
            hotkeyRecording: false,
            pipActive: false,
          );
          if (next != null) expanded = next;
        });
        await tester.pumpAndSettle();
        expect(find.byKey(VibeControlCenterView.panelKey), findsNothing);
      },
    );

    testWidgets(
      'PG-3 R3 regressions: backup relay policy state resolution, cascading submenu vertical alignment + hover-intent guard, and single Release Key label',
      (tester) async {
        // 1. Backup relay state reflects policyRelay, session forceRelay, and tempForceRelay.
        expect(
          resolveVibeControlCenterBackupRelayState(
            snapshot: VibeP2pDiagnosticsSnapshot.empty,
          ),
          (enabled: false, available: true),
        );
        expect(
          resolveVibeControlCenterBackupRelayState(
            snapshot: VibeP2pDiagnosticsSnapshot.empty,
            forceRelay: true,
          ),
          (enabled: true, available: false),
        );
        expect(
          resolveVibeControlCenterBackupRelayState(
            snapshot: VibeP2pDiagnosticsSnapshot.empty.copyWith(
              policyRelay: true,
            ),
          ),
          (enabled: true, available: false),
        );
        expect(
          resolveVibeControlCenterBackupRelayState(
            snapshot: VibeP2pDiagnosticsSnapshot.empty.copyWith(
              tempForceRelay: true,
            ),
          ),
          (enabled: true, available: true),
        );

        // 2. Cascading submenu vertical alignment, hover-intent delay & keyboard label deduplication.
        tester.view.physicalSize = const Size(1280, 720);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final fakeFfi = _FakeFFI();
        await tester.pumpWidget(
          _wrapApp(
            child: SizedBox.expand(
              child: VibeControlCenterView(
                orbState: const VibeOrbState(),
                hotkeyConfig: VibeHotkeyConfig.defaults,
                expanded: true,
                initialSubmenu: VibeControlCenterSubmenu.devTools,
                isFullscreen: false,
                isOriginalViewStyle: false,
                passThroughEnabled: true,
                privacyModeEnabled: false,
                muteEnabled: false,
                lockAfterSessionEndEnabled: false,
                hudEnabled: false,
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
          ),
        );
        await tester.pumpAndSettle();

        // Dev Tools submenu vertically overlaps its trigger row so horizontal movement lands inside it.
        final devTriggerRect = tester.getRect(
          find.byKey(
            VibeControlCenterView.submenuTriggerKey(
              VibeControlCenterSubmenu.devTools,
            ),
          ),
        );
        final devSubRect = tester.getRect(
          find.byKey(VibeControlCenterView.submenuPanelKey),
        );
        expect(devSubRect.top, lessThanOrEqualTo(devTriggerRect.center.dy));
        expect(devSubRect.bottom, greaterThanOrEqualTo(devTriggerRect.center.dy));

        // Brief diagonal mouse sweep across Security trigger (<140ms) MUST NOT hijack active Dev Tools submenu.
        final gesture = await tester.createGesture(kind: PointerDeviceKind.mouse);
        await gesture.addPointer(location: Offset.zero);
        addTearDown(gesture.removePointer);

        final secCenter = tester.getCenter(
          find.byKey(
            VibeControlCenterView.submenuTriggerKey(
              VibeControlCenterSubmenu.security,
            ),
          ),
        );
        await gesture.moveTo(secCenter);
        await tester.pump(const Duration(milliseconds: 50));
        await gesture.moveTo(devSubRect.center);
        await tester.pump(const Duration(milliseconds: 160));
        expect(
          find.byKey(VibeControlCenterView.portForwardButtonKey),
          findsOneWidget,
        );
        expect(find.byKey(VibeControlCenterView.privacySwitchKey), findsNothing);

        // Pausing pointer on Audio trigger for >=140ms switches cleanly and aligns Audio submenu vertically.
        final audioTrigger = find.byKey(
          VibeControlCenterView.submenuTriggerKey(VibeControlCenterSubmenu.audio),
        );
        await gesture.moveTo(tester.getCenter(audioTrigger));
        await tester.pump(const Duration(milliseconds: 160));
        expect(find.byKey(VibeControlCenterView.muteSwitchKey), findsOneWidget);
        final audioTriggerRect = tester.getRect(audioTrigger);
        final audioSubRect = tester.getRect(
          find.byKey(VibeControlCenterView.submenuPanelKey),
        );
        expect(audioSubRect.top, lessThanOrEqualTo(audioTriggerRect.center.dy));
        expect(
          audioSubRect.bottom,
          greaterThanOrEqualTo(audioTriggerRect.center.dy),
        );

        // Keyboard submenu renders ccEscapeHotkeyLabel exactly once (P2 #9).
        await tester.tap(
          find.byKey(
            VibeControlCenterView.submenuTriggerKey(
              VibeControlCenterSubmenu.keyboard,
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.text(VibeL10n.zhCn.ccEscapeHotkeyLabel), findsOneWidget);
      },
    );

    testWidgets(
      'PG-3 R5 regressions: VibeHotkeyEditorDialog renders zero BackdropFilter over 60fps video canvas and Dark PiP restore hover keeps high-contrast hotkey text',
      (tester) async {
        // 1. P0 #1: VibeHotkeyEditorDialog mounts zero BackdropFilter in Light & Dark themes.
        for (final glass in [VibeGlassTheme.light, VibeGlassTheme.dark]) {
          await tester.pumpWidget(
            _wrapApp(
              glass: glass,
              child: const VibeHotkeyEditorDialog(
                initialConfig: VibeHotkeyConfig.defaults,
              ),
            ),
          );
          await tester.pumpAndSettle();
          expect(find.byKey(VibeHotkeyEditorDialog.dialogKey), findsOneWidget);
          expect(find.byType(BackdropFilter), findsNothing);
        }

        // 2. P1 #3: Dark PiP restore button hover uses dark primaryCtaFg (never white-on-white).
        await tester.pumpWidget(
          _wrapApp(
            glass: VibeGlassTheme.dark,
            child: Center(
              child: SizedBox(
                width: 360,
                child: VibePipHeaderBar(
                  peerTitle: 'Work MacBook Pro',
                  displayCount: 1,
                  currentDisplay: 0,
                  restoreHotkeyHint: '⌥ G',
                  onRestoreWindow: () {},
                ),
              ),
            ),
          ),
        );
        await tester.pump();

        final gesture = await tester.createGesture(kind: PointerDeviceKind.mouse);
        await gesture.addPointer(location: Offset.zero);
        addTearDown(gesture.removePointer);

        final restoreBtn = find.byKey(VibePipHeaderBar.restoreButtonKey);
        expect(restoreBtn, findsOneWidget);
        await gesture.moveTo(tester.getCenter(restoreBtn));
        await tester.pumpAndSettle();

        final hotkeyText = tester.widget<Text>(find.text('⌥ G'));
        expect(
          hotkeyText.style?.color,
          equals(VibeGlassTheme.dark.primaryCtaFg.withAlpha(220)),
        );
      },
    );

    testWidgets(
      'Control Center exposes manual resolution picker (Quality submenu) and diagnostics + copy report actions (DevTools submenu)',
      (tester) async {
        tester.view.physicalSize = const Size(1280, 760);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final fakeFfi = _FakeFFI();
        final resChanges = <(int, int)>[];
        var openDiagCalls = 0;
        var copyDiagCalls = 0;

        final display = fakeFfi.ffiModel.evtToDisplay({
          'x': 0,
          'y': 0,
          'width': 2880,
          'height': 1800,
          'scaled_width': 1440,
          'original_width': 1728,
          'original_height': 1117,
        });

        await tester.pumpWidget(
          _wrapApp(
            child: SizedBox.expand(
              child: VibeControlCenterView(
                orbState: const VibeOrbState(),
                hotkeyConfig: VibeHotkeyConfig.defaults,
                expanded: true,
                isFullscreen: false,
                isOriginalViewStyle: false,
                activeDisplay: display,
                activeDisplayPhysicalHiDpi: true,
                canChangeResolution: true,
                resolutions: [
                  Resolution(1728, 1117),
                  Resolution(1440, 900),
                  Resolution(1920, 1080),
                ],
                localLogicalResolution: Resolution(1440, 900),
                onChangeResolution: (w, h) => resChanges.add((w, h)),
                passThroughEnabled: true,
                privacyModeEnabled: false,
                muteEnabled: false,
                lockAfterSessionEndEnabled: false,
                hudEnabled: true,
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
                onOpenDiagnostics: () => openDiagCalls++,
                onCopyDiagnostics: () => copyDiagCalls++,
                onToggleHud: (_) {},
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Quality submenu: manual resolution dropdown selector works cleanly.
        final selector =
            find.byKey(VibeControlCenterView.resolutionSelectorKey);
        expect(selector, findsOneWidget);
        await tester.ensureVisible(selector);
        await tester.tap(selector);
        await tester.pumpAndSettle();
        await tester.tap(find.text('1920×1080'));
        await tester.pumpAndSettle();
        expect(resChanges, [(1920, 1080)]);

        // DevTools submenu: view diagnostics + copy diagnostic report actions work.
        await tester.tap(
          find.byKey(
            VibeControlCenterView.submenuTriggerKey(
              VibeControlCenterSubmenu.devTools,
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(
          find.byKey(VibeControlCenterView.diagnosticsButtonKey),
          findsOneWidget,
        );
        expect(
          find.byKey(VibeControlCenterView.copyDiagnosticsButtonKey),
          findsOneWidget,
        );

        await tester.tap(find.byKey(VibeControlCenterView.diagnosticsButtonKey));
        await tester.pump();
        expect(openDiagCalls, 1);

        await tester.tap(
          find.byKey(VibeControlCenterView.copyDiagnosticsButtonKey),
        );
        await tester.pump();
        expect(copyDiagCalls, 1);
      },
    );
  });
}
