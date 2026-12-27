import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_hbb/common/vibe_display_utils.dart';
import 'package:flutter_hbb/common/vibe_glass/vibe_glass_theme.dart';
import 'package:flutter_hbb/common/vibe_l10n/vibe_l10n.dart';
import 'package:flutter_hbb/common/vibe_quality.dart';
import 'package:flutter_hbb/mobile/pages/vibe_ios_remote_page.dart';
import 'package:flutter_hbb/mobile/widgets/vibe_ios_combo_editor_sheet.dart';
import 'package:flutter_hbb/mobile/widgets/vibe_ios_control_center_sheet.dart';
import 'package:flutter_hbb/mobile/widgets/vibe_ios_prompt_bar.dart';
import 'package:flutter_hbb/mobile/widgets/vibe_ios_top_bar.dart';
import 'package:flutter_hbb/mobile/widgets/vibe_ios_touch_controller.dart';
import 'package:flutter_hbb/models/model.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:uuid/uuid.dart';

final _testSessionId = UuidValue('00000000-0000-4000-8000-000000000066');

class _FakeFFI implements FFI {
  _FakeFFI();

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

Widget _wrapGlassApp(
  Widget child, {
  Brightness brightness = Brightness.light,
  Size surfaceSize = const Size(852, 393),
  VibeLocale locale = VibeLocale.zhCn,
}) {
  VibeL10n.setTestLocale(locale);
  final glass =
      brightness == Brightness.dark ? VibeGlassTheme.dark : VibeGlassTheme.light;
  return MediaQuery(
    data: MediaQueryData(size: surfaceSize),
    child: MaterialApp(
      theme: ThemeData(
        brightness: brightness,
        useMaterial3: true,
        extensions: [glass],
      ),
      home: Scaffold(body: child),
    ),
  );
}

void main() {
  tearDown(() {
    VibeL10n.setTestLocale(null);
  });

  group('Trackpad acceleration physics', () {
    test('slow moves preserve precision and fast swipes scale smoothly', () {
      expect(computeVibeIosTrackpadDelta(Offset.zero, dtMs: 16), Offset.zero);

      final slow = computeVibeIosTrackpadDelta(const Offset(1, 0), dtMs: 16);
      // 62.5 pt/s -> gain in [0.85, 1.0]
      expect(slow.dx, greaterThan(0.84));
      expect(slow.dx, lessThan(1.01));

      final mid = computeVibeIosTrackpadDelta(const Offset(6, 0), dtMs: 16);
      // 375 pt/s -> gain clearly > 1.0
      expect(mid.dx, greaterThan(6.0));
      expect(mid.dx, lessThan(14.0));

      final fast = computeVibeIosTrackpadDelta(const Offset(30, 0), dtMs: 16);
      // 1875 pt/s -> capped around 3.2x
      expect(fast.dx, closeTo(96.0, 1.0));
    });
  });

  group('External peripheral detection & passthrough mode switching', () {
    test('parses native map and resolves effective input mode cleanly', () {
      final both = VibeIosExternalPeripheralState.fromMap({
        'hasExternalKeyboard': true,
        'hasExternalMouse': true,
        'keyboardName': 'Magic Keyboard',
        'mouseName': 'Magic Trackpad',
      });
      expect(both.hasAnyPeripheral, isTrue);
      expect(both.shouldSuppressTouchInterception, isTrue);
      expect(both.shouldAutoCollapseVirtualBar, isTrue);
      expect(
        resolveVibeIosEffectiveInputMode(
          preferredTouchMode: VibeIosTouchMode.trackpad,
          peripherals: both,
          isPhysicalMouseActive: false,
        ),
        VibeIosEffectiveInputMode.peripheralPassthrough,
      );

      final kbOnly = VibeIosExternalPeripheralState.fromMap({
        'hasExternalKeyboard': true,
        'hasExternalMouse': false,
      });
      expect(kbOnly.shouldAutoCollapseVirtualBar, isTrue);
      expect(kbOnly.shouldSuppressTouchInterception, isFalse);
      expect(
        resolveVibeIosEffectiveInputMode(
          preferredTouchMode: VibeIosTouchMode.direct,
          peripherals: kbOnly,
          isPhysicalMouseActive: false,
        ),
        VibeIosEffectiveInputMode.direct,
      );

      expect(
        resolveVibeIosEffectiveInputMode(
          preferredTouchMode: VibeIosTouchMode.trackpad,
          peripherals: VibeIosExternalPeripheralState.none,
          isPhysicalMouseActive: false,
        ),
        VibeIosEffectiveInputMode.trackpad,
      );
      expect(
        resolveVibeIosEffectiveInputMode(
          preferredTouchMode: VibeIosTouchMode.trackpad,
          peripherals: VibeIosExternalPeripheralState.none,
          isPhysicalMouseActive: true,
        ),
        VibeIosEffectiveInputMode.peripheralPassthrough,
      );
    });
  });

  group('VibeIosTouchGestureStateMachine', () {
    test('trackpad mode: move, tap, double-tap, tap-and-drag, cancel safety',
        () {
      final events = <String>[];
      final machine = VibeIosTouchGestureStateMachine(
        mode: VibeIosTouchMode.trackpad,
        callbacks: VibeIosTouchCallbacks(
          onRelativeCursorMove: (delta, _) =>
              events.add('move:${delta.dx.round()},${delta.dy.round()}'),
          onLeftClick: () => events.add('leftClick'),
          onLeftDoubleClick: () => events.add('leftDoubleClick'),
          onLeftDragStart: () => events.add('dragStart'),
          onLeftDragEnd: () => events.add('dragEnd'),
        ),
      );

      // Indirect mouse events must never be intercepted by touch state machine.
      machine.handlePointerDown(
        pointer: 99,
        kind: PointerDeviceKind.mouse,
        localPosition: const Offset(10, 10),
        globalPosition: const Offset(10, 10),
        timestampMs: 0,
      );
      machine.handlePointerUp(
        pointer: 99,
        kind: PointerDeviceKind.mouse,
        localPosition: const Offset(10, 10),
        timestampMs: 40,
      );
      expect(events, isEmpty);

      // Single tap -> leftClick
      machine.handlePointerDown(
        pointer: 1,
        kind: PointerDeviceKind.touch,
        localPosition: const Offset(100, 100),
        globalPosition: const Offset(100, 100),
        timestampMs: 100,
      );
      machine.handlePointerUp(
        pointer: 1,
        kind: PointerDeviceKind.touch,
        localPosition: const Offset(101, 101),
        timestampMs: 160,
      );
      expect(events, ['leftClick']);

      // Second quick tap within 280ms -> leftDoubleClick
      machine.handlePointerDown(
        pointer: 2,
        kind: PointerDeviceKind.touch,
        localPosition: const Offset(102, 100),
        globalPosition: const Offset(102, 100),
        timestampMs: 260,
      );
      machine.handlePointerUp(
        pointer: 2,
        kind: PointerDeviceKind.touch,
        localPosition: const Offset(102, 101),
        timestampMs: 310,
      );
      expect(events, ['leftClick', 'leftDoubleClick']);

      // Tap-and-drag: tap then quick second down + drag -> dragStart, move, dragEnd
      events.clear();
      machine.handlePointerDown(
        pointer: 3,
        kind: PointerDeviceKind.touch,
        localPosition: const Offset(50, 50),
        globalPosition: const Offset(50, 50),
        timestampMs: 1000,
      );
      machine.handlePointerUp(
        pointer: 3,
        kind: PointerDeviceKind.touch,
        localPosition: const Offset(50, 50),
        timestampMs: 1050,
      );
      machine.handlePointerDown(
        pointer: 4,
        kind: PointerDeviceKind.touch,
        localPosition: const Offset(52, 50),
        globalPosition: const Offset(52, 50),
        timestampMs: 1180,
      );
      machine.handlePointerMove(
        pointer: 4,
        kind: PointerDeviceKind.touch,
        localPosition: const Offset(72, 50),
        globalPosition: const Offset(72, 50),
        timestampMs: 1200,
      );
      expect(machine.isDragActive, isTrue);
      // Cancel must cleanly release active left mouse button.
      machine.cancelAll();
      expect(machine.isDragActive, isFalse);
      expect(events.first, 'leftClick');
      expect(events, contains('dragStart'));
      expect(events.last, 'dragEnd');
    });

    test(
        'two-finger right click, smooth scroll, pinch zoom, zoom reset & 3-finger swipe',
        () {
      final events = <String>[];
      var rightClicks = 0;
      var zoomResets = 0;
      var scrollDeltas = 0;
      var pinchUpdates = 0;
      bool? lastThreeFingerUp;

      final machine = VibeIosTouchGestureStateMachine(
        mode: VibeIosTouchMode.trackpad,
        isCanvasZoomed: () => false,
        callbacks: VibeIosTouchCallbacks(
          onRightClick: () {
            rightClicks++;
            events.add('rightClick');
          },
          onTwoFingerScrollStart: () => events.add('scrollStart'),
          onTwoFingerScrollUpdate: (_, __) => scrollDeltas++,
          onTwoFingerScrollEnd: () => events.add('scrollEnd'),
          onPinchZoom: (_, __, ___) => pinchUpdates++,
          onResetZoom: () {
            zoomResets++;
            events.add('resetZoom');
          },
          onThreeFingerSwipe: (up) {
            lastThreeFingerUp = up;
            events.add('threeFinger:${up ? "up" : "down"}');
          },
        ),
      );

      // 2-finger tap -> rightClick
      machine.handlePointerDown(
        pointer: 1,
        kind: PointerDeviceKind.touch,
        localPosition: const Offset(100, 100),
        globalPosition: const Offset(100, 100),
        timestampMs: 100,
      );
      machine.handlePointerDown(
        pointer: 2,
        kind: PointerDeviceKind.touch,
        localPosition: const Offset(160, 100),
        globalPosition: const Offset(160, 100),
        timestampMs: 120,
      );
      machine.handlePointerUp(
        pointer: 1,
        kind: PointerDeviceKind.touch,
        localPosition: const Offset(101, 100),
        timestampMs: 170,
      );
      machine.handlePointerUp(
        pointer: 2,
        kind: PointerDeviceKind.touch,
        localPosition: const Offset(161, 100),
        timestampMs: 180,
      );
      expect(rightClicks, 1);

      // Second 2-finger tap within 340ms -> zoom reset
      machine.handlePointerDown(
        pointer: 3,
        kind: PointerDeviceKind.touch,
        localPosition: const Offset(100, 100),
        globalPosition: const Offset(100, 100),
        timestampMs: 320,
      );
      machine.handlePointerDown(
        pointer: 4,
        kind: PointerDeviceKind.touch,
        localPosition: const Offset(160, 100),
        globalPosition: const Offset(160, 100),
        timestampMs: 330,
      );
      machine.handlePointerUp(
        pointer: 3,
        kind: PointerDeviceKind.touch,
        localPosition: const Offset(100, 100),
        timestampMs: 380,
      );
      machine.handlePointerUp(
        pointer: 4,
        kind: PointerDeviceKind.touch,
        localPosition: const Offset(160, 100),
        timestampMs: 390,
      );
      expect(zoomResets, 1);

      // 2-finger parallel drag -> continuous pixel scroll
      machine.handlePointerDown(
        pointer: 5,
        kind: PointerDeviceKind.touch,
        localPosition: const Offset(100, 200),
        globalPosition: const Offset(100, 200),
        timestampMs: 1000,
      );
      machine.handlePointerDown(
        pointer: 6,
        kind: PointerDeviceKind.touch,
        localPosition: const Offset(180, 200),
        globalPosition: const Offset(180, 200),
        timestampMs: 1010,
      );
      machine.handlePointerMove(
        pointer: 5,
        kind: PointerDeviceKind.touch,
        localPosition: const Offset(100, 170),
        globalPosition: const Offset(100, 170),
        timestampMs: 1030,
      );
      machine.handlePointerMove(
        pointer: 6,
        kind: PointerDeviceKind.touch,
        localPosition: const Offset(180, 170),
        globalPosition: const Offset(180, 170),
        timestampMs: 1040,
      );
      machine.handlePointerUp(
        pointer: 5,
        kind: PointerDeviceKind.touch,
        localPosition: const Offset(100, 170),
        timestampMs: 1060,
      );
      machine.handlePointerUp(
        pointer: 6,
        kind: PointerDeviceKind.touch,
        localPosition: const Offset(180, 170),
        timestampMs: 1070,
      );
      expect(scrollDeltas, greaterThan(0));
      expect(events, containsAllInOrder(['scrollStart', 'scrollEnd']));

      // 2-finger pinch -> zoom updates
      machine.handlePointerDown(
        pointer: 7,
        kind: PointerDeviceKind.touch,
        localPosition: const Offset(100, 200),
        globalPosition: const Offset(100, 200),
        timestampMs: 2000,
      );
      machine.handlePointerDown(
        pointer: 8,
        kind: PointerDeviceKind.touch,
        localPosition: const Offset(180, 200),
        globalPosition: const Offset(180, 200),
        timestampMs: 2010,
      );
      machine.handlePointerMove(
        pointer: 7,
        kind: PointerDeviceKind.touch,
        localPosition: const Offset(60, 200),
        globalPosition: const Offset(60, 200),
        timestampMs: 2030,
      );
      machine.handlePointerMove(
        pointer: 8,
        kind: PointerDeviceKind.touch,
        localPosition: const Offset(220, 200),
        globalPosition: const Offset(220, 200),
        timestampMs: 2040,
      );
      machine.handlePointerUp(
        pointer: 7,
        kind: PointerDeviceKind.touch,
        localPosition: const Offset(60, 200),
        timestampMs: 2060,
      );
      machine.handlePointerUp(
        pointer: 8,
        kind: PointerDeviceKind.touch,
        localPosition: const Offset(220, 200),
        timestampMs: 2070,
      );
      expect(pinchUpdates, greaterThan(0));

      // 3-finger swipe up -> toggle bar
      machine.handlePointerDown(
        pointer: 10,
        kind: PointerDeviceKind.touch,
        localPosition: const Offset(100, 220),
        globalPosition: const Offset(100, 220),
        timestampMs: 3000,
      );
      machine.handlePointerDown(
        pointer: 11,
        kind: PointerDeviceKind.touch,
        localPosition: const Offset(150, 220),
        globalPosition: const Offset(150, 220),
        timestampMs: 3005,
      );
      machine.handlePointerDown(
        pointer: 12,
        kind: PointerDeviceKind.touch,
        localPosition: const Offset(200, 220),
        globalPosition: const Offset(200, 220),
        timestampMs: 3010,
      );
      machine.handlePointerMove(
        pointer: 10,
        kind: PointerDeviceKind.touch,
        localPosition: const Offset(100, 150),
        globalPosition: const Offset(100, 150),
        timestampMs: 3040,
      );
      machine.handlePointerMove(
        pointer: 11,
        kind: PointerDeviceKind.touch,
        localPosition: const Offset(150, 150),
        globalPosition: const Offset(150, 150),
        timestampMs: 3045,
      );
      machine.handlePointerMove(
        pointer: 12,
        kind: PointerDeviceKind.touch,
        localPosition: const Offset(200, 150),
        globalPosition: const Offset(200, 150),
        timestampMs: 3050,
      );
      expect(lastThreeFingerUp, isTrue);
    });

    test('direct touch mode: tap, long-press right click & drag', () {
      final events = <String>[];
      VoidCallback? pendingTimerCb;
      final machine = VibeIosTouchGestureStateMachine(
        mode: VibeIosTouchMode.direct,
        scheduleTimer: (_, cb) {
          pendingTimerCb = cb;
          return Timer(const Duration(hours: 1), () {});
        },
        callbacks: VibeIosTouchCallbacks(
          onDirectTap: (p) => events.add('directTap:${p.dx.round()}'),
          onDirectRightClick: (p) => events.add('directRight:${p.dx.round()}'),
          onDirectDragStart: (_) => events.add('directDragStart'),
          onDirectDragUpdate: (_) => events.add('directDragUpdate'),
          onDirectDragEnd: () => events.add('directDragEnd'),
        ),
      );

      // Direct tap
      machine.handlePointerDown(
        pointer: 1,
        kind: PointerDeviceKind.touch,
        localPosition: const Offset(80, 90),
        globalPosition: const Offset(80, 90),
        timestampMs: 100,
      );
      machine.handlePointerUp(
        pointer: 1,
        kind: PointerDeviceKind.touch,
        localPosition: const Offset(80, 90),
        timestampMs: 150,
      );
      expect(events, ['directTap:80']);

      // Direct long press -> right click, lift must not emit left tap
      events.clear();
      machine.handlePointerDown(
        pointer: 2,
        kind: PointerDeviceKind.touch,
        localPosition: const Offset(140, 110),
        globalPosition: const Offset(140, 110),
        timestampMs: 1000,
      );
      pendingTimerCb?.call();
      machine.handlePointerUp(
        pointer: 2,
        kind: PointerDeviceKind.touch,
        localPosition: const Offset(140, 110),
        timestampMs: 1500,
      );
      expect(events, ['directRight:140']);

      // Direct drag
      events.clear();
      machine.handlePointerDown(
        pointer: 3,
        kind: PointerDeviceKind.touch,
        localPosition: const Offset(200, 100),
        globalPosition: const Offset(200, 100),
        timestampMs: 2000,
      );
      machine.handlePointerMove(
        pointer: 3,
        kind: PointerDeviceKind.touch,
        localPosition: const Offset(230, 100),
        globalPosition: const Offset(230, 100),
        timestampMs: 2030,
      );
      machine.handlePointerUp(
        pointer: 3,
        kind: PointerDeviceKind.touch,
        localPosition: const Offset(230, 100),
        timestampMs: 2060,
      );
      expect(
        events,
        ['directDragStart', 'directDragUpdate', 'directDragEnd'],
      );

      // Expert 5 P2-2: direct-touch 2-finger tap moves cursor to tap centroid
      // via `onDirectRightClick(centroid)` instead of firing at stale cursor.
      events.clear();
      machine.handlePointerDown(
        pointer: 4,
        kind: PointerDeviceKind.touch,
        localPosition: const Offset(300, 220),
        globalPosition: const Offset(300, 220),
        timestampMs: 3000,
      );
      machine.handlePointerDown(
        pointer: 5,
        kind: PointerDeviceKind.touch,
        localPosition: const Offset(360, 220),
        globalPosition: const Offset(360, 220),
        timestampMs: 3010,
      );
      machine.handlePointerUp(
        pointer: 4,
        kind: PointerDeviceKind.touch,
        localPosition: const Offset(300, 220),
        timestampMs: 3060,
      );
      machine.handlePointerUp(
        pointer: 5,
        kind: PointerDeviceKind.touch,
        localPosition: const Offset(360, 220),
        timestampMs: 3070,
      );
      expect(events, ['directRight:330']);

      machine.dispose();
    });
  });

  group('Soft keyboard anti-occlusion offset calculation', () {
    test('centers occluded remote cursor in 40%-55% golden band and resets', () {
      // Closed keyboard -> inactive
      final closed = computeVibeIosSoftKeyboardCanvasShift(
        viewportHeight: 393,
        keyboardInsetBottom: 0,
        promptBarHeight: 56,
        topBarHeight: 44,
        cursorScreenY: 310,
        currentCanvasY: 0,
        scaledContentHeight: 600,
      );
      expect(closed.active, isFalse);
      expect(closed.deltaY, 0.0);

      // Occluded cursor behind keyboard -> shifts canvas up into golden band
      final occluded = computeVibeIosSoftKeyboardCanvasShift(
        viewportHeight: 393,
        keyboardInsetBottom: 180,
        promptBarHeight: 56,
        topBarHeight: 44,
        cursorScreenY: 300,
        currentCanvasY: 0,
        scaledContentHeight: 600,
      );
      expect(occluded.active, isTrue);
      expect(occluded.deltaY, lessThan(-150));
      final newCursorY = 300 + occluded.deltaY;
      final visibleSpan = occluded.visibleBottom - occluded.visibleTop;
      final goldenLow = occluded.visibleTop + visibleSpan * 0.40;
      final goldenHigh = occluded.visibleTop + visibleSpan * 0.55;
      expect(newCursorY, greaterThanOrEqualTo(goldenLow - 1));
      expect(newCursorY, lessThanOrEqualTo(goldenHigh + 1));

      // Cursor already inside golden band -> zero shift
      final goldenMid = occluded.visibleTop + visibleSpan * 0.475;
      final alreadyCentered = computeVibeIosSoftKeyboardCanvasShift(
        viewportHeight: 393,
        keyboardInsetBottom: 180,
        promptBarHeight: 56,
        topBarHeight: 44,
        cursorScreenY: goldenMid,
        currentCanvasY: -50,
        scaledContentHeight: 600,
      );
      expect(alreadyCentered.active, isTrue);
      expect(alreadyCentered.deltaY, 0.0);
    });
  });

  group('Custom 2–4 key dev combos serialization & validation', () {
    test('round-trips valid 2–4 key combos and filters invalid entries', () {
      const valid1 = VibeIosDevCombo(
        id: 'c1',
        label: 'Cmd Palette',
        modifiers: [VibeIosComboModifier.shift, VibeIosComboModifier.command],
        keyCode: 'p',
        isCustom: true,
      );
      const valid2 = VibeIosDevCombo(
        id: 'c2',
        label: 'Format',
        modifiers: [
          VibeIosComboModifier.ctrl,
          VibeIosComboModifier.alt,
          VibeIosComboModifier.shift,
        ],
        keyCode: 'f',
        isCustom: true,
      );
      // Invalid: 0 modifiers (1 key total < 2)
      const invalidSingle = VibeIosDevCombo(
        id: 'bad1',
        label: 'Bad',
        modifiers: [],
        keyCode: 'p',
        isCustom: true,
      );
      // Invalid: 4 modifiers (5 keys total > 4)
      const invalidFiveKeys = VibeIosDevCombo(
        id: 'bad2',
        label: 'TooMany',
        modifiers: [
          VibeIosComboModifier.ctrl,
          VibeIosComboModifier.alt,
          VibeIosComboModifier.shift,
          VibeIosComboModifier.command,
        ],
        keyCode: 'p',
        isCustom: true,
      );

      expect(valid1.isValidCustomCombo, isTrue);
      expect(valid2.isValidCustomCombo, isTrue);
      expect(invalidSingle.isValidCustomCombo, isFalse);
      expect(invalidFiveKeys.isValidCustomCombo, isFalse);

      final encoded = encodeVibeIosCustomCombosJson([
        valid1,
        valid2,
        valid1, // duplicate signature
        invalidSingle,
        invalidFiveKeys,
      ]);
      final decoded = decodeVibeIosCustomCombosJson(encoded);
      expect(decoded.length, 2);
      expect(decoded[0].label, 'Cmd Palette');
      expect(decoded[0].signature, 'shift+cmd+p');
      expect(decoded[1].label, 'Format');
      expect(decoded[1].totalKeyCount, 4);

      // Malformed / unknown entries are ignored without throwing
      expect(decodeVibeIosCustomCombosJson('not-json'), isEmpty);
      expect(
        decodeVibeIosCustomCombosJson(
          '[{"label":"X","modifiers":["cmd"],"keyCode":"UNKNOWN_KEY"}]',
        ),
        isEmpty,
      );

      // Preference save/load round-trip
      var stored = '';
      VibeIosCustomCombosPreference.save(
        [valid1],
        writeLocalOption: (_, v) async => stored = v,
      );
      final reloaded = VibeIosCustomCombosPreference.load(
        readLocalOption: (_) => stored,
      );
      expect(reloaded.length, 1);
      expect(reloaded.first.label, 'Cmd Palette');
    });
  });

  group('Prompt direct delivery & explicit failure handling', () {
    test('handles direct UTF-8, direct+Enter, clipboard paste, and errors',
        () async {
      final calls = <String>[];

      // Empty text
      final emptyRes = await sendVibeIosPrompt(
        text: '',
        pressEnter: false,
        mode: VibeIosPromptDeliveryMode.directInput,
        viewOnly: false,
        keyboardPermissionAllowed: true,
        clipboardSyncEnabled: true,
        clipboardPermissionAllowed: true,
        sendDirectText: (v) async => calls.add('direct:$v'),
        sendClipboardText: (v) async => calls.add('clip:$v'),
        sendCmdV: () async => calls.add('cmdV'),
        sendReturnKey: () async => calls.add('enter'),
      );
      expect(emptyRes, VibeIosPromptDeliveryResult.empty);
      expect(calls, isEmpty);

      // View-only blocked explicitly
      final viewOnlyRes = await sendVibeIosPrompt(
        text: '重构登录模块并补充单测',
        pressEnter: true,
        mode: VibeIosPromptDeliveryMode.directInput,
        viewOnly: true,
        keyboardPermissionAllowed: true,
        clipboardSyncEnabled: true,
        clipboardPermissionAllowed: true,
        sendDirectText: (v) async => calls.add('direct:$v'),
        sendClipboardText: (v) async => calls.add('clip:$v'),
        sendCmdV: () async => calls.add('cmdV'),
        sendReturnKey: () async => calls.add('enter'),
      );
      expect(viewOnlyRes, VibeIosPromptDeliveryResult.viewOnlyOrDenied);

      // Direct Chinese prompt + Enter
      final directEnterRes = await sendVibeIosPrompt(
        text: '请帮我分析这个报错日志',
        pressEnter: true,
        mode: VibeIosPromptDeliveryMode.directInput,
        viewOnly: false,
        keyboardPermissionAllowed: true,
        clipboardSyncEnabled: true,
        clipboardPermissionAllowed: true,
        sendDirectText: (v) async => calls.add('direct:$v'),
        sendClipboardText: (v) async => calls.add('clip:$v'),
        sendCmdV: () async => calls.add('cmdV'),
        sendReturnKey: () async => calls.add('enter'),
      );
      expect(directEnterRes, VibeIosPromptDeliveryResult.sentDirectWithEnter);
      expect(calls, ['direct:请帮我分析这个报错日志', 'enter']);

      // Clipboard paste mode -> uploads clipboard + Cmd+V + Enter
      calls.clear();
      final clipRes = await sendVibeIosPrompt(
        text: 'Long multi-line prompt\nLine 2',
        pressEnter: true,
        mode: VibeIosPromptDeliveryMode.clipboardPaste,
        viewOnly: false,
        keyboardPermissionAllowed: true,
        clipboardSyncEnabled: true,
        clipboardPermissionAllowed: true,
        clipboardPasteDelay: Duration.zero,
        sendDirectText: (v) async => calls.add('direct:$v'),
        sendClipboardText: (v) async => calls.add('clip:$v'),
        sendCmdV: () async => calls.add('cmdV'),
        sendReturnKey: () async => calls.add('enter'),
      );
      expect(clipRes, VibeIosPromptDeliveryResult.sentClipboard);
      expect(calls, ['clip:Long multi-line prompt\nLine 2', 'cmdV', 'enter']);

      // Transport exception surfaces as failed (never silent)
      final failRes = await sendVibeIosPrompt(
        text: 'hello',
        pressEnter: false,
        mode: VibeIosPromptDeliveryMode.directInput,
        viewOnly: false,
        keyboardPermissionAllowed: true,
        clipboardSyncEnabled: true,
        clipboardPermissionAllowed: true,
        sendDirectText: (_) async => throw StateError('disconnected'),
        sendClipboardText: (_) async {},
        sendCmdV: () async {},
        sendReturnKey: () async {},
      );
      expect(failRes, VibeIosPromptDeliveryResult.failed);
    });
  });

  group('IOS-6 Widgets: PromptBar, ComboEditor, TopBar & ControlCenter', () {
    testWidgets(
      'VibeIosPromptBar sends prompts, triggers combos, collapses without overflow',
      (tester) async {
        String? sentText;
        bool? sentEnter;
        VibeIosDevCombo? triggeredCombo;
        var modeToggled = 0;
        var editorOpened = 0;
        var collapsed = false;

        for (final size in const [Size(852, 393), Size(393, 852)]) {
          for (final locale in const [VibeLocale.zhCn, VibeLocale.en]) {
            await tester.binding.setSurfaceSize(size);
            await tester.pumpWidget(
              _wrapGlassApp(
                StatefulBuilder(
                  builder: (ctx, setLocal) => Align(
                    alignment: Alignment.bottomCenter,
                    child: VibeIosPromptBar(
                      collapsed: collapsed,
                      onToggleCollapsed: () =>
                          setLocal(() => collapsed = !collapsed),
                      deliveryMode: VibeIosPromptDeliveryMode.directInput,
                      onToggleDeliveryMode: () => modeToggled++,
                      customCombos: const [
                        VibeIosDevCombo(
                          id: 'custom_1',
                          label: '⌘⇧P',
                          modifiers: [
                            VibeIosComboModifier.shift,
                            VibeIosComboModifier.command,
                          ],
                          keyCode: 'p',
                          isCustom: true,
                        ),
                      ],
                      externalKeyboardBadgeText: 'External Input',
                      onSendPrompt: (text, {required pressEnter}) async {
                        sentText = text;
                        sentEnter = pressEnter;
                        return text.isNotEmpty;
                      },
                      onTriggerCombo: (c) => triggeredCombo = c,
                      onOpenComboEditor: () => editorOpened++,
                    ),
                  ),
                ),
                surfaceSize: size,
                locale: locale,
              ),
            );
            await tester.pumpAndSettle();
            expect(tester.takeException(), isNull);
          }
        }

        // Test interactive controls on landscape surface
        await tester.binding.setSurfaceSize(const Size(852, 393));
        await tester.enterText(
          find.byKey(VibeIosPromptBar.inputFieldKey),
          'Fix build error',
        );
        await tester.tap(find.byKey(VibeIosPromptBar.sendEnterButtonKey));
        await tester.pumpAndSettle();
        expect(sentText, 'Fix build error');
        expect(sentEnter, isTrue);

        await tester.tap(find.byKey(VibeIosPromptBar.modeToggleKey));
        expect(modeToggled, 1);

        await tester.tap(find.byKey(VibeIosPromptBar.comboChipKey('preset_cmd_k')));
        expect(triggeredCombo?.keyCode, 'k');
        expect(triggeredCombo?.hasCommand, isTrue);

        await tester.tap(find.byKey(VibeIosPromptBar.collapseButtonKey));
        await tester.pumpAndSettle();
        expect(find.byKey(VibeIosPromptBar.expandPillKey), findsOneWidget);
        expect(find.byKey(VibeIosPromptBar.externalBadgeKey), findsOneWidget);

        await tester.tap(find.byKey(VibeIosPromptBar.expandPillKey));
        await tester.pumpAndSettle();
        await tester.ensureVisible(
          find.byKey(VibeIosPromptBar.addCustomComboKey),
        );
        await tester.tap(find.byKey(VibeIosPromptBar.addCustomComboKey));
        expect(editorOpened, 1);

        await tester.binding.setSurfaceSize(null);
      },
    );

    testWidgets(
      'VibeIosComboEditorSheet validates 2–4 keys, adds, deletes & resets combos',
      (tester) async {
        List<VibeIosDevCombo> saved = const [];
        await tester.binding.setSurfaceSize(const Size(393, 852));
        await tester.pumpWidget(
          _wrapGlassApp(
            VibeIosComboEditorSheet(
              customCombos: saved,
              onCombosChanged: (next) => saved = next,
              onClose: () {},
            ),
            surfaceSize: const Size(393, 852),
            brightness: Brightness.dark,
          ),
        );
        await tester.pumpAndSettle();

        // Regression (Expert 2 P2-1): Wrap chips must shrink-wrap horizontally
        // (never expand to full row width) and sit side-by-side on the same row.
        final ctrlRect = tester.getRect(
          find.byKey(
            VibeIosComboEditorSheet.modifierChipKey(VibeIosComboModifier.ctrl),
          ),
        );
        final altRect = tester.getRect(
          find.byKey(
            VibeIosComboEditorSheet.modifierChipKey(VibeIosComboModifier.alt),
          ),
        );
        final keyARect = tester.getRect(
          find.byKey(VibeIosComboEditorSheet.primaryKeyChipKey('a')),
        );
        final keyBRect = tester.getRect(
          find.byKey(VibeIosComboEditorSheet.primaryKeyChipKey('b')),
        );
        expect(ctrlRect.width, lessThan(120));
        expect(ctrlRect.height, greaterThanOrEqualTo(44));
        expect(altRect.top, closeTo(ctrlRect.top, 0.5));
        expect(altRect.left, greaterThan(ctrlRect.right));
        expect(keyARect.width, lessThan(80));
        expect(keyARect.height, greaterThanOrEqualTo(44));
        expect(keyBRect.top, closeTo(keyARect.top, 0.5));
        expect(keyBRect.left, greaterThan(keyARect.right));

        // Uncheck default Cmd modifier -> 0 modifiers -> validation error (<2 keys)
        await tester.tap(
          find.byKey(
            VibeIosComboEditorSheet.modifierChipKey(
              VibeIosComboModifier.command,
            ),
          ),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(VibeIosComboEditorSheet.addButtonKey));
        await tester.pumpAndSettle();
        expect(
          find.byKey(VibeIosComboEditorSheet.validationBannerKey),
          findsOneWidget,
        );
        expect(saved, isEmpty);

        // Select Cmd + Shift + P with custom name -> valid 3-key combo
        await tester.tap(
          find.byKey(
            VibeIosComboEditorSheet.modifierChipKey(
              VibeIosComboModifier.command,
            ),
          ),
        );
        await tester.tap(
          find.byKey(
            VibeIosComboEditorSheet.modifierChipKey(VibeIosComboModifier.shift),
          ),
        );
        await tester.enterText(
          find.byKey(VibeIosComboEditorSheet.nameFieldKey),
          'Cmd Palette',
        );
        await tester.tap(find.byKey(VibeIosComboEditorSheet.addButtonKey));
        await tester.pumpAndSettle();
        expect(saved.length, 1);
        expect(saved.first.label, 'Cmd Palette');
        expect(saved.first.signature, 'shift+cmd+p');

        // Restore defaults clears list
        await tester.ensureVisible(
          find.byKey(VibeIosComboEditorSheet.resetButtonKey),
        );
        await tester.tap(find.byKey(VibeIosComboEditorSheet.resetButtonKey));
        await tester.pumpAndSettle();
        expect(saved, isEmpty);

        await tester.binding.setSurfaceSize(null);
      },
    );

    testWidgets(
      'VibeIosTopBar & VibeIosControlCenterSheet display external input badge and combo controls',
      (tester) async {
        final fakeFfi = _FakeFFI();
        final qm = fakeFfi.qualityMonitorModel;
        final display = fakeFfi.ffiModel.evtToDisplay({
          'x': 0,
          'y': 0,
          'width': 1920,
          'height': 1080,
          'name': 'Main',
          'scale': 1.0,
        });
        var comboEditorOpened = 0;
        var promptBarToggled = false;

        await tester.binding.setSurfaceSize(const Size(1194, 834));
        await tester.pumpWidget(
          _wrapGlassApp(
            Stack(
              children: [
                VibeIosTopBar(
                  displays: [display],
                  currentDisplay: 0,
                  qualityMonitorModel: qm,
                  collapsed: false,
                  externalPeripheralBadgeText: '外接键鼠直通中',
                  onBack: () {},
                  onSelectDisplay: (_) {},
                  onTapHud: () {},
                  onTapPip: () {},
                  onTapControlCenter: () {},
                  onToggleCollapsed: () {},
                ),
                VibeIosControlCenterSheet(
                  onClose: () {},
                  qualityMonitorModel: qm,
                  touchMode: VibeIosTouchMode.trackpad,
                  onSelectTouchMode: (_) {},
                  autoHiDpiEnabled: true,
                  onToggleAutoHiDpi: (_) {},
                  currentResolutionLabel: '1440×900',
                  quickResolutions: const [],
                  onSelectResolution: (_) {},
                  onTapPip: () {},
                  orientationLock: VibeIosOrientationLock.auto,
                  onSelectOrientationLock: (_) {},
                  topBarVisible: true,
                  onToggleTopBarVisible: (_) {},
                  qualityPreset: VibeQualityPreset.balanced,
                  onSelectQualityPreset: (_) {},
                  maxBitrateMbps: 20,
                  onBitrateChanged: (_) {},
                  targetFps: VibeTargetFps.fps60,
                  onSelectTargetFps: (_) {},
                  isRetinaSupported: true,
                  retinaCaptureMode: VibeRetinaCaptureMode.auto,
                  onSelectRetinaCaptureMode: (_) {},
                  hudVisible: true,
                  onToggleHudVisible: (_) {},
                  nativeMetalEnabled: true,
                  onToggleNativeMetal: (_) {},
                  metalScalingFilter: 'bicubic',
                  onSelectMetalScalingFilter: (_) {},
                  metalCasPercent: 0,
                  onMetalCasPercentChanged: (_) {},
                  clipboardSyncEnabled: true,
                  onToggleClipboardSync: (_) {},
                  onPasteToRemote: () {},
                  onOpenSoftKeyboard: () {},
                  externalPeripherals: const VibeIosExternalPeripheralState(
                    hasExternalKeyboard: true,
                    hasExternalMouse: true,
                  ),
                  promptBarVisible: true,
                  onTogglePromptBarVisible: (v) => promptBarToggled = !v,
                  onOpenComboEditor: () => comboEditorOpened++,
                  privacyModeActive: false,
                  privacyModeAvailable: true,
                  onTogglePrivacyMode: (_) {},
                  remoteMuted: false,
                  onToggleRemoteMuted: (_) {},
                  onLockScreenNow: () {},
                  lockAfterDisconnect: false,
                  onToggleLockAfterDisconnect: (_) {},
                  onOpenPortForward: () {},
                  onOpenFileTransfer: () {},
                  onOpenTerminal: () {},
                  onOpenDiagnostics: () {},
                ),
              ],
            ),
            surfaceSize: const Size(1194, 834),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.byKey(VibeIosTopBar.externalInputBadgeKey), findsOneWidget);

        await tester.ensureVisible(
          find.byKey(VibeIosControlCenterSheet.customizeCombosButtonKey),
        );
        await tester.tap(
          find.byKey(VibeIosControlCenterSheet.customizeCombosButtonKey),
        );
        expect(comboEditorOpened, 1);

        await tester.ensureVisible(
          find.byKey(VibeIosControlCenterSheet.promptBarVisibleSwitchKey),
        );
        await tester.tap(
          find.byKey(VibeIosControlCenterSheet.promptBarVisibleSwitchKey),
        );
        expect(promptBarToggled, isTrue);

        await tester.binding.setSurfaceSize(null);
      },
    );
  });

  group('Expert review regressions (P1-1, P1-2, P2-1)', () {
    test(
      'P1-1: VibeIosDirectDragGuard prevents stuck left-down on fast drag & out-of-bounds touch',
      () async {
        final guard = VibeIosDirectDragGuard();
        final mouseEvents = <String>[];

        // Case 1: finger lifts BEFORE async cursorModel.move resolves.
        final slowMove = Completer<bool>();
        final startFuture = guard.start(
          moveCursor: () => slowMove.future,
          sendLeftDown: () async => mouseEvents.add('down'),
        );
        await guard.end(
          sendLeftUp: () async => mouseEvents.add('up'),
        );
        slowMove.complete(true);
        await startFuture;
        expect(mouseEvents, isEmpty);
        expect(guard.isActive, isFalse);
        expect(guard.isDownSent, isFalse);

        // Case 2: drag starts outside remote rect (moveCursor returns false).
        await guard.start(
          moveCursor: () async => false,
          sendLeftDown: () async => mouseEvents.add('down'),
        );
        await guard.end(
          sendLeftUp: () async => mouseEvents.add('up'),
        );
        expect(mouseEvents, isEmpty);

        // Case 3: normal drag emits balanced down -> up.
        await guard.start(
          moveCursor: () async => true,
          sendLeftDown: () async => mouseEvents.add('down'),
        );
        expect(guard.isDownSent, isTrue);
        await guard.end(
          sendLeftUp: () async => mouseEvents.add('up'),
        );
        expect(mouseEvents, ['down', 'up']);
        expect(guard.isDownSent, isFalse);
      },
    );

    test(
      'P1-2: isVibeIosCanvasZoomed uses relative baseline and live getter prevents spurious right-click on 2-finger zoom reset',
      () {
        // Adaptive iPhone fit scale ~0.35 (never compare against hardcoded 1.0).
        expect(
          isVibeIosCanvasZoomed(currentScale: 0.35, baseScale: 0.35),
          isFalse,
        );
        expect(
          isVibeIosCanvasZoomed(currentScale: 1.0, baseScale: 0.35),
          isTrue,
        );
        expect(
          isVibeIosCanvasZoomed(currentScale: 0.50, baseScale: 0.35),
          isTrue,
        );
        expect(
          isVibeIosCanvasZoomed(currentScale: 0.36, baseScale: 0.35),
          isFalse,
        );

        // Live getter updates after pinch without rebuilding state machine:
        // 2-finger double-tap resets zoom with ZERO spurious right-clicks.
        var currentScale = 0.35;
        const baseScale = 0.35;
        var rightClicks = 0;
        var zoomResets = 0;
        Duration? deferredRightClickDuration;
        final scheduled = <Timer>[];
        final machine = VibeIosTouchGestureStateMachine(
          mode: VibeIosTouchMode.trackpad,
          isCanvasZoomed: () => isVibeIosCanvasZoomed(
            currentScale: currentScale,
            baseScale: baseScale,
          ),
          scheduleTimer: (dur, cb) {
            deferredRightClickDuration = dur;
            final t = Timer(const Duration(hours: 1), cb);
            scheduled.add(t);
            return t;
          },
          callbacks: VibeIosTouchCallbacks(
            onRightClick: () => rightClicks++,
            onResetZoom: () {
              zoomResets++;
              currentScale = baseScale;
            },
          ),
        );

        // User pinches in -> scale becomes 1.0 (2.86x over adaptive fit 0.35).
        currentScale = 1.0;

        // First 2-finger tap (zoomed) -> right-click deferred for at least the
        // full double-tap window so (220ms, 340ms] double-taps never misfire.
        machine.handlePointerDown(
          pointer: 1,
          kind: PointerDeviceKind.touch,
          localPosition: const Offset(100, 100),
          globalPosition: const Offset(100, 100),
          timestampMs: 100,
        );
        machine.handlePointerDown(
          pointer: 2,
          kind: PointerDeviceKind.touch,
          localPosition: const Offset(160, 100),
          globalPosition: const Offset(160, 100),
          timestampMs: 110,
        );
        machine.handlePointerUp(
          pointer: 1,
          kind: PointerDeviceKind.touch,
          localPosition: const Offset(100, 100),
          timestampMs: 160,
        );
        machine.handlePointerUp(
          pointer: 2,
          kind: PointerDeviceKind.touch,
          localPosition: const Offset(160, 100),
          timestampMs: 170,
        );
        expect(rightClicks, 0);
        expect(
          deferredRightClickDuration,
          const Duration(
            milliseconds:
                VibeIosTouchGestureStateMachine.kTwoFingerDoubleTapWindowMs,
          ),
        );

        // Relaxed second 2-finger tap at +290ms (170ms -> 460ms, inside 340ms
        // window) cancels deferred right-click & resets zoom with 0 right-clicks.
        machine.handlePointerDown(
          pointer: 3,
          kind: PointerDeviceKind.touch,
          localPosition: const Offset(100, 100),
          globalPosition: const Offset(100, 100),
          timestampMs: 390,
        );
        machine.handlePointerDown(
          pointer: 4,
          kind: PointerDeviceKind.touch,
          localPosition: const Offset(160, 100),
          globalPosition: const Offset(160, 100),
          timestampMs: 400,
        );
        machine.handlePointerUp(
          pointer: 3,
          kind: PointerDeviceKind.touch,
          localPosition: const Offset(100, 100),
          timestampMs: 450,
        );
        machine.handlePointerUp(
          pointer: 4,
          kind: PointerDeviceKind.touch,
          localPosition: const Offset(160, 100),
          timestampMs: 460,
        );
        expect(zoomResets, 1);
        expect(rightClicks, 0);
        for (final t in scheduled) {
          t.cancel();
        }
        machine.dispose();
      },
    );

    testWidgets(
      'P2-1: tapping remote canvas unfocuses Prompt TextField while preserving active Control-Center soft keyboard',
      (tester) async {
        final physicalFocus = FocusNode();
        final mobileFocus = FocusNode();
        final chatFocus = FocusNode();
        var promptFocused = false;
        addTearDown(physicalFocus.dispose);
        addTearDown(mobileFocus.dispose);
        addTearDown(chatFocus.dispose);

        await tester.binding.setSurfaceSize(const Size(393, 852));
        await tester.pumpWidget(
          _wrapGlassApp(
            Stack(
              fit: StackFit.expand,
              children: [
                Listener(
                  key: const Key('mock_remote_canvas'),
                  behavior: HitTestBehavior.opaque,
                  onPointerDown: (_) => handleVibeIosCanvasPointerDownFocus(
                    comboEditorOpen: false,
                    promptFieldFocused: promptFocused,
                    physicalFocusNode: physicalFocus,
                    mobileFocusNode: mobileFocus,
                    chatInputNode: chatFocus,
                  ),
                  child: Focus(
                    focusNode: physicalFocus,
                    child: Stack(
                      children: [
                        SizedBox(
                          width: 0,
                          height: 0,
                          child: TextField(focusNode: mobileFocus),
                        ),
                        const SizedBox.expand(),
                      ],
                    ),
                  ),
                ),
                Positioned(
                  left: 0,
                  right: 0,
                  bottom: 0,
                  child: VibeIosPromptBar(
                    collapsed: false,
                    onToggleCollapsed: () {},
                    deliveryMode: VibeIosPromptDeliveryMode.directInput,
                    onToggleDeliveryMode: () {},
                    onInputFocusChanged: (f) => promptFocused = f,
                    onSendPrompt: (_, {required pressEnter}) async => true,
                    onTriggerCombo: (_) {},
                    onOpenComboEditor: () {},
                  ),
                ),
              ],
            ),
            surfaceSize: const Size(393, 852),
          ),
        );
        await tester.pumpAndSettle();

        // 1. Tap into Prompt TextField -> promptFocused becomes true.
        await tester.tap(find.byKey(VibeIosPromptBar.inputFieldKey));
        await tester.pumpAndSettle();
        expect(promptFocused, isTrue);

        // Tap remote canvas above the bottom bar -> Prompt unfocuses & physicalFocus reclaims focus.
        await tester.tapAt(const Offset(180, 200));
        await tester.pumpAndSettle();
        expect(promptFocused, isFalse);
        expect(physicalFocus.hasPrimaryFocus, isTrue);

        // 2. Expert 3 P2-1: Control Center opens hidden soft keyboard (`mobileFocus`).
        // Touching/panning the remote canvas must NOT steal focus away from `mobileFocus`.
        mobileFocus.requestFocus();
        await tester.pumpAndSettle();
        expect(mobileFocus.hasPrimaryFocus, isTrue);

        await tester.tapAt(const Offset(180, 200));
        await tester.pumpAndSettle();
        expect(mobileFocus.hasPrimaryFocus, isTrue);
        expect(physicalFocus.hasPrimaryFocus, isFalse);

        await tester.binding.setSurfaceSize(null);
      },
    );

    testWidgets(
      'Expert 5 P2-1: VibeIosTopBar hides inline external badge on 393pt narrow screen with zero overflow and visible display tab',
      (tester) async {
        final fakeFfi = _FakeFFI();
        final qm = fakeFfi.qualityMonitorModel;
        final display = fakeFfi.ffiModel.evtToDisplay({
          'x': 0,
          'y': 0,
          'width': 1920,
          'height': 1080,
          'name': 'Main',
          'scale': 1.0,
        });

        await tester.binding.setSurfaceSize(const Size(393, 852));
        await tester.pumpWidget(
          _wrapGlassApp(
            VibeIosTopBar(
              displays: [display],
              currentDisplay: 0,
              qualityMonitorModel: qm,
              collapsed: false,
              showHud: true,
              externalPeripheralBadgeText: '外接键鼠直通中',
              onBack: () {},
              onSelectDisplay: (_) {},
              onTapHud: () {},
              onTapPip: () {},
              onTapControlCenter: () {},
              onToggleCollapsed: () {},
            ),
            surfaceSize: const Size(393, 852),
          ),
        );
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        expect(find.byKey(VibeIosTopBar.externalInputBadgeKey), findsNothing);
        final tabRect =
            tester.getRect(find.byKey(VibeIosTopBar.displayTabKey(0)));
        expect(tabRect.width, greaterThan(30));

        await tester.binding.setSurfaceSize(null);
      },
    );
  });
}
