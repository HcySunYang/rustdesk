import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_hbb/common/vibe_display_utils.dart';
import 'package:flutter_hbb/common/vibe_glass/vibe_glass_theme.dart';
import 'package:flutter_hbb/common/vibe_l10n/vibe_l10n.dart';
import 'package:flutter_hbb/mobile/pages/vibe_ios_remote_page.dart';
import 'package:flutter_hbb/mobile/widgets/vibe_ios_combo_editor_sheet.dart';
import 'package:flutter_hbb/mobile/widgets/vibe_ios_prompt_bar.dart';
import 'package:flutter_hbb/mobile/widgets/vibe_ios_touch_controller.dart';
import 'package:flutter_hbb/models/ios_render_texture.dart';
import 'package:flutter_test/flutter_test.dart';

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
        'IOS-17 G1: two-finger direct viewport pan/pinch, tap right-click, double-tap reset, 260ms hold locked 2D scroll & 3-finger swipe',
        () {
      final events = <String>[];
      var rightClicks = 0;
      var zoomResets = 0;
      var scrollDeltas = 0;
      var scrollHaptics = 0;
      var pinchUpdates = 0;
      var pinchEnds = 0;
      bool? lastThreeFingerUp;
      final pendingTimers = <(Duration, VoidCallback, Timer)>[];

      final machine = VibeIosTouchGestureStateMachine(
        mode: VibeIosTouchMode.trackpad,
        isCanvasZoomed: () => false,
        scheduleTimer: (dur, cb) {
          final t = Timer(const Duration(hours: 1), () {});
          pendingTimers.add((dur, cb, t));
          return t;
        },
        callbacks: VibeIosTouchCallbacks(
          onRightClick: () {
            rightClicks++;
            events.add('rightClick');
          },
          onTwoFingerScrollLockHaptic: () {
            scrollHaptics++;
            events.add('scrollHaptic');
          },
          onTwoFingerScrollStart: () => events.add('scrollStart'),
          onTwoFingerScrollUpdate: (_, __) => scrollDeltas++,
          onTwoFingerScrollEnd: () => events.add('scrollEnd'),
          onPinchZoom: (_, __, ___) => pinchUpdates++,
          onPinchEnd: () {
            pinchEnds++;
            events.add('pinchEnd');
          },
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

      // Immediate 2-finger parallel drag (before 260ms hold) -> local viewport
      // pan (NOT remote scroll), firing onPinchEnd once on first finger lift.
      pinchUpdates = 0;
      pinchEnds = 0;
      scrollDeltas = 0;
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
      expect(machine.isTwoFingerViewportActive, isTrue);
      machine.handlePointerUp(
        pointer: 5,
        kind: PointerDeviceKind.touch,
        localPosition: const Offset(100, 170),
        timestampMs: 1060,
      );
      expect(pinchEnds, 1);
      machine.handlePointerUp(
        pointer: 6,
        kind: PointerDeviceKind.touch,
        localPosition: const Offset(180, 170),
        timestampMs: 1070,
      );
      expect(pinchUpdates, greaterThan(0));
      expect(pinchEnds, 1);
      expect(scrollDeltas, 0);

      // 2-finger hold for 260ms -> haptic + locked 2D scroll; subsequent span
      // spread/pinch MUST NOT trigger onPinchZoom!
      pendingTimers.clear();
      pinchUpdates = 0;
      scrollDeltas = 0;
      scrollHaptics = 0;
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
      // Fire the 260ms two-finger hold timer.
      final holdTimerEntry = pendingTimers.lastWhere(
        (e) =>
            e.$1 ==
            const Duration(
              milliseconds:
                  VibeIosTouchGestureStateMachine.kTwoFingerLongPressScrollMs,
            ),
      );
      holdTimerEntry.$2();
      expect(scrollHaptics, 1);
      expect(machine.isTwoFingerScrollActive, isTrue);
      // Move both fingers diagonally AND change span wildly (80pt -> 180pt).
      machine.handlePointerMove(
        pointer: 7,
        kind: PointerDeviceKind.touch,
        localPosition: const Offset(60, 160),
        globalPosition: const Offset(60, 160),
        timestampMs: 2300,
      );
      machine.handlePointerMove(
        pointer: 8,
        kind: PointerDeviceKind.touch,
        localPosition: const Offset(240, 160),
        globalPosition: const Offset(240, 160),
        timestampMs: 2310,
      );
      expect(scrollDeltas, 2);
      expect(pinchUpdates, 0);
      machine.handlePointerUp(
        pointer: 7,
        kind: PointerDeviceKind.touch,
        localPosition: const Offset(60, 160),
        timestampMs: 2330,
      );
      machine.handlePointerUp(
        pointer: 8,
        kind: PointerDeviceKind.touch,
        localPosition: const Offset(240, 160),
        timestampMs: 2340,
      );
      expect(events, containsAllInOrder(['scrollHaptic', 'scrollStart', 'scrollEnd']));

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

      for (final e in pendingTimers) {
        e.$3.cancel();
      }
      machine.dispose();
    });

    test(
        'IOS-19: 3-finger (and 4-finger) horizontal swipe disambiguates cleanly from vertical swipe with zero residual pointer leak',
        () {
      final horizontalSwipes = <bool>[];
      final verticalSwipes = <bool>[];
      var relativeMoves = 0;
      var pinchUpdates = 0;
      var scrollDeltas = 0;
      var leftClicks = 0;
      var rightClicks = 0;

      final machine = VibeIosTouchGestureStateMachine(
        mode: VibeIosTouchMode.trackpad,
        callbacks: VibeIosTouchCallbacks(
          onRelativeCursorMove: (_, __) => relativeMoves++,
          onLeftClick: () => leftClicks++,
          onRightClick: () => rightClicks++,
          onPinchZoom: (_, __, ___) => pinchUpdates++,
          onTwoFingerScrollUpdate: (_, __) => scrollDeltas++,
          onThreeFingerHorizontalSwipe: horizontalSwipes.add,
          onThreeFingerSwipe: verticalSwipes.add,
        ),
      );

      void runMultiFingerSwipe({
        required List<int> pointers,
        required Offset delta,
        int baseMs = 100,
        bool extraContinuationMove = false,
      }) {
        for (var i = 0; i < pointers.length; i++) {
          final start = Offset(100.0 + i * 40.0, 220.0);
          machine.handlePointerDown(
            pointer: pointers[i],
            kind: PointerDeviceKind.touch,
            localPosition: start,
            globalPosition: start,
            timestampMs: baseMs + i * 5,
          );
        }
        for (var i = 0; i < pointers.length; i++) {
          final moved = Offset(100.0 + i * 40.0 + delta.dx, 220.0 + delta.dy);
          machine.handlePointerMove(
            pointer: pointers[i],
            kind: PointerDeviceKind.touch,
            localPosition: moved,
            globalPosition: moved,
            timestampMs: baseMs + 40 + i * 5,
          );
        }
        if (extraContinuationMove) {
          for (var i = 0; i < pointers.length; i++) {
            final moved2 = Offset(
              100.0 + i * 40.0 + delta.dx * 2.0,
              220.0 + delta.dy * 2.0,
            );
            machine.handlePointerMove(
              pointer: pointers[i],
              kind: PointerDeviceKind.touch,
              localPosition: moved2,
              globalPosition: moved2,
              timestampMs: baseMs + 80 + i * 5,
            );
          }
        }
        // Staggered lift + residual pointer movement must not leak 1/2-finger events.
        for (var i = 0; i < pointers.length; i++) {
          final end = Offset(100.0 + i * 40.0 + delta.dx, 220.0 + delta.dy);
          machine.handlePointerUp(
            pointer: pointers[i],
            kind: PointerDeviceKind.touch,
            localPosition: end,
            timestampMs: baseMs + 120 + i * 10,
          );
          if (i < pointers.length - 1) {
            final residual = Offset(
              100.0 + (i + 1) * 40.0 + delta.dx + 25.0,
              220.0 + delta.dy + 15.0,
            );
            machine.handlePointerMove(
              pointer: pointers[i + 1],
              kind: PointerDeviceKind.touch,
              localPosition: residual,
              globalPosition: residual,
              timestampMs: baseMs + 125 + i * 10,
            );
          }
        }
      }

      // 1. 3-finger swipe left (slight vertical drift) -> single horizontal left.
      runMultiFingerSwipe(
        pointers: const [1, 2, 3],
        delta: const Offset(-48, 12),
        baseMs: 100,
        extraContinuationMove: true,
      );
      expect(horizontalSwipes, [true]);
      expect(verticalSwipes, isEmpty);

      // 2. Consecutive 3-finger swipe right -> horizontal right.
      runMultiFingerSwipe(
        pointers: const [4, 5, 6],
        delta: const Offset(48, -10),
        baseMs: 400,
      );
      expect(horizontalSwipes, [true, false]);
      expect(verticalSwipes, isEmpty);

      // 3. 3-finger swipe down (slight horizontal drift) -> vertical down only.
      runMultiFingerSwipe(
        pointers: const [7, 8, 9],
        delta: const Offset(10, 48),
        baseMs: 700,
      );
      expect(horizontalSwipes, [true, false]);
      expect(verticalSwipes, [false]);

      // 4. 4-finger swipe left also switches Spaces seamlessly.
      runMultiFingerSwipe(
        pointers: const [10, 11, 12, 13],
        delta: const Offset(-50, 5),
        baseMs: 1000,
      );
      expect(horizontalSwipes, [true, false, true]);
      expect(verticalSwipes, [false]);

      // 5. Diagonal ~45° swipe waits past 36pt until 1.5x fallback (54pt),
      //    then resolves cleanly to dominant axis instead of dropping.
      for (var i = 0; i < 3; i++) {
        final start = Offset(100.0 + i * 40.0, 220.0);
        machine.handlePointerDown(
          pointer: 20 + i,
          kind: PointerDeviceKind.touch,
          localPosition: start,
          globalPosition: start,
          timestampMs: 1300 + i * 5,
        );
      }
      for (var i = 0; i < 3; i++) {
        // |dx| = 40, |dy| = 38 -> ratio 1.05 < 1.2 and < 54pt -> still pending.
        final mid = Offset(100.0 + i * 40.0 - 40.0, 220.0 - 38.0);
        machine.handlePointerMove(
          pointer: 20 + i,
          kind: PointerDeviceKind.touch,
          localPosition: mid,
          globalPosition: mid,
          timestampMs: 1330 + i * 5,
        );
      }
      expect(horizontalSwipes.length, 3);
      expect(verticalSwipes.length, 1);

      for (var i = 0; i < 3; i++) {
        // Extend to |dx| = 58, |dy| = 55 -> exceeds 54pt fallback & |dx| >= |dy|.
        final far = Offset(100.0 + i * 40.0 - 58.0, 220.0 - 55.0);
        machine.handlePointerMove(
          pointer: 20 + i,
          kind: PointerDeviceKind.touch,
          localPosition: far,
          globalPosition: far,
          timestampMs: 1360 + i * 5,
        );
      }
      expect(horizontalSwipes, [true, false, true, true]);
      expect(verticalSwipes, [false]);
      for (var i = 0; i < 3; i++) {
        machine.handlePointerUp(
          pointer: 20 + i,
          kind: PointerDeviceKind.touch,
          localPosition: Offset(100.0 + i * 40.0 - 58.0, 220.0 - 55.0),
          timestampMs: 1390 + i * 5,
        );
      }

      // Zero leaked 1-finger or 2-finger events across all multi-finger swipes.
      expect(relativeMoves, 0);
      expect(pinchUpdates, 0);
      expect(scrollDeltas, 0);
      expect(leftClicks, 0);
      expect(rightClicks, 0);
      machine.dispose();
    });

    test(
        'IOS-19 P1 regression: 4-finger staggered outer-finger lift never spuriously fires Space swipe, while real 4->3 and 3->4 swipes still trigger cleanly once',
        () {
      final horizontalSwipes = <bool>[];
      final verticalSwipes = <bool>[];

      final machine = VibeIosTouchGestureStateMachine(
        mode: VibeIosTouchMode.trackpad,
        callbacks: VibeIosTouchCallbacks(
          onThreeFingerHorizontalSwipe: horizontalSwipes.add,
          onThreeFingerSwipe: verticalSwipes.add,
        ),
      );

      // (a) Realistic iPad 4-finger hand span [100, 180, 260, 340]: touch down,
      // lift outermost finger first (centroid jumps -40pt if uncompensated!),
      // then micro-jitter remaining 3 fingers -> MUST emit 0 swipes.
      const ipadXs = [100.0, 180.0, 260.0, 340.0];
      for (var i = 0; i < 4; i++) {
        final pos = Offset(ipadXs[i], 300.0);
        machine.handlePointerDown(
          pointer: 100 + i,
          kind: PointerDeviceKind.touch,
          localPosition: pos,
          globalPosition: pos,
          timestampMs: 100 + i * 4,
        );
      }
      // Lift rightmost outer finger (x = 340).
      machine.handlePointerUp(
        pointer: 103,
        kind: PointerDeviceKind.touch,
        localPosition: const Offset(340.0, 300.0),
        timestampMs: 140,
      );
      // Micro-jitter on remaining 3 fingers before lifting them.
      for (var i = 0; i < 3; i++) {
        final jitter = Offset(ipadXs[i] - 0.5, 300.5);
        machine.handlePointerMove(
          pointer: 100 + i,
          kind: PointerDeviceKind.touch,
          localPosition: jitter,
          globalPosition: jitter,
          timestampMs: 150 + i * 2,
        );
      }
      for (var i = 0; i < 3; i++) {
        machine.handlePointerUp(
          pointer: 100 + i,
          kind: PointerDeviceKind.touch,
          localPosition: Offset(ipadXs[i] - 0.5, 300.5),
          timestampMs: 170 + i * 4,
        );
      }
      expect(horizontalSwipes, isEmpty);
      expect(verticalSwipes, isEmpty);

      // (b) Narrower iPhone 4-finger span [80, 130, 180, 230] with aborted 16pt
      // nudge followed by outer-finger lift + micro-jitter -> MUST emit 0 swipes.
      const phoneXs = [80.0, 130.0, 180.0, 230.0];
      for (var i = 0; i < 4; i++) {
        final pos = Offset(phoneXs[i], 280.0);
        machine.handlePointerDown(
          pointer: 200 + i,
          kind: PointerDeviceKind.touch,
          localPosition: pos,
          globalPosition: pos,
          timestampMs: 400 + i * 4,
        );
      }
      for (var i = 0; i < 4; i++) {
        final nudged = Offset(phoneXs[i] - 16.0, 280.0);
        machine.handlePointerMove(
          pointer: 200 + i,
          kind: PointerDeviceKind.touch,
          localPosition: nudged,
          globalPosition: nudged,
          timestampMs: 430 + i * 2,
        );
      }
      // Lift rightmost finger (230 - 16 = 214), then jitter remaining 3 by -1pt.
      machine.handlePointerUp(
        pointer: 203,
        kind: PointerDeviceKind.touch,
        localPosition: const Offset(214.0, 280.0),
        timestampMs: 450,
      );
      for (var i = 0; i < 3; i++) {
        final jitter = Offset(phoneXs[i] - 17.0, 280.0);
        machine.handlePointerMove(
          pointer: 200 + i,
          kind: PointerDeviceKind.touch,
          localPosition: jitter,
          globalPosition: jitter,
          timestampMs: 460 + i * 2,
        );
      }
      for (var i = 0; i < 3; i++) {
        machine.handlePointerUp(
          pointer: 200 + i,
          kind: PointerDeviceKind.touch,
          localPosition: Offset(phoneXs[i] - 17.0, 280.0),
          timestampMs: 480 + i * 4,
        );
      }
      expect(horizontalSwipes, isEmpty);
      expect(verticalSwipes, isEmpty);

      // (c) Real 4-finger swipe left where 1 finger lifts early at -20pt and
      // remaining 3 fingers continue another -22pt (total -42pt >= 36pt) ->
      // triggers smoothly exactly once.
      for (var i = 0; i < 4; i++) {
        final pos = Offset(ipadXs[i], 300.0);
        machine.handlePointerDown(
          pointer: 300 + i,
          kind: PointerDeviceKind.touch,
          localPosition: pos,
          globalPosition: pos,
          timestampMs: 700 + i * 4,
        );
      }
      for (var i = 0; i < 4; i++) {
        final mid = Offset(ipadXs[i] - 20.0, 300.0);
        machine.handlePointerMove(
          pointer: 300 + i,
          kind: PointerDeviceKind.touch,
          localPosition: mid,
          globalPosition: mid,
          timestampMs: 730 + i * 2,
        );
      }
      expect(horizontalSwipes, isEmpty);
      // Outer finger lifts early during the swipe.
      machine.handlePointerUp(
        pointer: 300,
        kind: PointerDeviceKind.touch,
        localPosition: Offset(ipadXs[0] - 20.0, 300.0),
        timestampMs: 745,
      );
      // Remaining 3 fingers continue moving left by another 22pt.
      for (var i = 1; i < 4; i++) {
        final end = Offset(ipadXs[i] - 42.0, 300.0);
        machine.handlePointerMove(
          pointer: 300 + i,
          kind: PointerDeviceKind.touch,
          localPosition: end,
          globalPosition: end,
          timestampMs: 760 + i * 2,
        );
      }
      expect(horizontalSwipes, [true]);
      expect(verticalSwipes, isEmpty);
      for (var i = 1; i < 4; i++) {
        machine.handlePointerUp(
          pointer: 300 + i,
          kind: PointerDeviceKind.touch,
          localPosition: Offset(ipadXs[i] - 42.0, 300.0),
          timestampMs: 790 + i * 4,
        );
      }

      // (d) Real 3-finger swipe right where 4th finger lands mid-swipe at +20pt
      // and all 4 continue another +20pt (total +40pt) -> preserves prior
      // motion and triggers once.
      for (var i = 0; i < 3; i++) {
        final pos = Offset(ipadXs[i], 300.0);
        machine.handlePointerDown(
          pointer: 400 + i,
          kind: PointerDeviceKind.touch,
          localPosition: pos,
          globalPosition: pos,
          timestampMs: 1000 + i * 4,
        );
      }
      for (var i = 0; i < 3; i++) {
        final mid = Offset(ipadXs[i] + 20.0, 300.0);
        machine.handlePointerMove(
          pointer: 400 + i,
          kind: PointerDeviceKind.touch,
          localPosition: mid,
          globalPosition: mid,
          timestampMs: 1030 + i * 2,
        );
      }
      // 4th finger lands mid-swipe.
      machine.handlePointerDown(
        pointer: 403,
        kind: PointerDeviceKind.touch,
        localPosition: Offset(ipadXs[3] + 20.0, 300.0),
        globalPosition: Offset(ipadXs[3] + 20.0, 300.0),
        timestampMs: 1045,
      );
      expect(horizontalSwipes, [true]);
      for (var i = 0; i < 4; i++) {
        final end = Offset(ipadXs[i] + 40.0, 300.0);
        machine.handlePointerMove(
          pointer: 400 + i,
          kind: PointerDeviceKind.touch,
          localPosition: end,
          globalPosition: end,
          timestampMs: 1060 + i * 2,
        );
      }
      expect(horizontalSwipes, [true, false]);
      expect(verticalSwipes, isEmpty);
      for (var i = 0; i < 4; i++) {
        machine.handlePointerUp(
          pointer: 400 + i,
          kind: PointerDeviceKind.touch,
          localPosition: Offset(ipadXs[i] + 40.0, 300.0),
          timestampMs: 1090 + i * 4,
        );
      }

      machine.dispose();
    });

    test(
        'IOS-17 G2: direct touch mode tap, 380ms long-press haptic drag (no right-click), immediate drag & 2-finger tap right-click',
        () {
      final events = <String>[];
      final timers = <(Duration, VoidCallback, Timer)>[];
      final machine = VibeIosTouchGestureStateMachine(
        mode: VibeIosTouchMode.direct,
        scheduleTimer: (dur, cb) {
          final t = Timer(const Duration(hours: 1), () {});
          timers.add((dur, cb, t));
          return t;
        },
        callbacks: VibeIosTouchCallbacks(
          onLongPressDragHaptic: () => events.add('longPressHaptic'),
          onDirectTap: (p) => events.add('directTap:${p.dx.round()}'),
          onDirectRightClick: (p) => events.add('directRight:${p.dx.round()}'),
          onDirectDragStart: (p) =>
              events.add('directDragStart:${p.dx.round()}'),
          onDirectDragUpdate: (p) =>
              events.add('directDragUpdate:${p.dx.round()}'),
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

      // Direct 380ms long press -> haptic + direct left drag (never right click!)
      events.clear();
      timers.clear();
      machine.handlePointerDown(
        pointer: 2,
        kind: PointerDeviceKind.touch,
        localPosition: const Offset(140, 110),
        globalPosition: const Offset(140, 110),
        timestampMs: 1000,
      );
      expect(
        timers.last.$1,
        const Duration(
          milliseconds: VibeIosTouchGestureStateMachine.kLongPressDragMs,
        ),
      );
      timers.last.$2();
      expect(machine.isDragActive, isTrue);
      machine.handlePointerMove(
        pointer: 2,
        kind: PointerDeviceKind.touch,
        localPosition: const Offset(190, 110),
        globalPosition: const Offset(190, 110),
        timestampMs: 1420,
      );
      machine.handlePointerUp(
        pointer: 2,
        kind: PointerDeviceKind.touch,
        localPosition: const Offset(190, 110),
        timestampMs: 1500,
      );
      expect(machine.isDragActive, isFalse);
      expect(events, [
        'longPressHaptic',
        'directDragStart:140',
        'directDragUpdate:190',
        'directDragEnd',
      ]);

      // Direct immediate drag still works cleanly without waiting 380ms.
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
        ['directDragStart:200', 'directDragUpdate:230', 'directDragEnd'],
      );

      // Direct-touch 2-finger tap moves cursor to tap centroid for right click.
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

      for (final e in timers) {
        e.$3.cancel();
      }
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

    test(
        'IOS-16: portrait Adaptive fit docks flush above keyboard/panel with zero black gap',
        () {
      // iPhone 393x852 portrait (59pt top safe area -> viewportHeight=793),
      // 16:10 Mac screen scaledContentHeight=255, centered baseCanvasY=269.
      const viewportHeight = 793.0;
      const contentHeight = 255.0;
      const centeredBaseY = (viewportHeight - contentHeight) / 2.0; // 269.0

      // 1. System IME + dock header + shortcut strip (424pt) -> visibleBottom=369.
      // Must NOT clamp to 0.0 (which leaves a 114pt black void); must dock flush
      // so targetCanvasY + contentHeight == visibleBottom (114 + 255 == 369).
      final imePlan = computeVibeIosSoftKeyboardCanvasShift(
        viewportHeight: viewportHeight,
        keyboardInsetBottom: 424.0,
        promptBarHeight: 0.0,
        topBarHeight: 0.0,
        cursorScreenY: centeredBaseY + 200.0,
        currentCanvasY: centeredBaseY,
        scaledContentHeight: contentHeight,
        baseCanvasY: centeredBaseY,
      );
      expect(imePlan.active, isTrue);
      expect(imePlan.visibleBottom, closeTo(369.0, 0.01));
      expect(imePlan.targetCanvasY, closeTo(114.0, 0.01));
      expect(
        imePlan.targetCanvasY + contentHeight,
        closeTo(imePlan.visibleBottom, 0.01),
      );

      // 2. Switching to shorter Virtual Mac Keyboard (394pt -> visibleBottom=399)
      // must follow the dock back down using baseCanvasY -> zero black gap!
      final virtualPlan = computeVibeIosSoftKeyboardCanvasShift(
        viewportHeight: viewportHeight,
        keyboardInsetBottom: 394.0,
        promptBarHeight: 0.0,
        topBarHeight: 0.0,
        cursorScreenY: imePlan.targetCanvasY + 120.0,
        currentCanvasY: imePlan.targetCanvasY,
        scaledContentHeight: contentHeight,
        baseCanvasY: centeredBaseY,
      );
      expect(virtualPlan.targetCanvasY, closeTo(144.0, 0.01));
      expect(virtualPlan.deltaY, closeTo(30.0, 0.01));
      expect(
        virtualPlan.targetCanvasY + contentHeight,
        closeTo(virtualPlan.visibleBottom, 0.01),
      );

      // 3. Initial frame before IME rises (or thin hardware-keyboard bar: 122pt,
      // visibleBottom=671 > centered bottom 524) must NOT jolt downward.
      final preContactPlan = computeVibeIosSoftKeyboardCanvasShift(
        viewportHeight: viewportHeight,
        keyboardInsetBottom: 122.0,
        promptBarHeight: 0.0,
        topBarHeight: 0.0,
        cursorScreenY: centeredBaseY + 100.0,
        currentCanvasY: centeredBaseY,
        scaledContentHeight: contentHeight,
        baseCanvasY: centeredBaseY,
      );
      expect(preContactPlan.targetCanvasY, closeTo(centeredBaseY, 0.01));
      expect(preContactPlan.deltaY, closeTo(0.0, 0.01));

      // 4. Without baseCanvasY, docks flush directly above the panel.
      final noBasePlan = computeVibeIosSoftKeyboardCanvasShift(
        viewportHeight: viewportHeight,
        keyboardInsetBottom: 424.0,
        promptBarHeight: 0.0,
        topBarHeight: 0.0,
        cursorScreenY: 500.0,
        currentCanvasY: 0.0,
        scaledContentHeight: contentHeight,
      );
      expect(noBasePlan.targetCanvasY, closeTo(114.0, 0.01));
    });

    test(
        'IOS-16: overflow regime clamps bottom edge flush when panel shrinks even if cursor is in golden band',
        () {
      // Zoomed-in content (600pt) in 793pt viewport; keyboard shrank so
      // visibleBottom rose to 400pt -> minCanvasY = 400 - 600 = -200.
      // Previous canvasY was -250 (bottom at 350, 50pt black gap above dock).
      final shrunkPlan = computeVibeIosSoftKeyboardCanvasShift(
        viewportHeight: 793.0,
        keyboardInsetBottom: 393.0,
        promptBarHeight: 0.0,
        topBarHeight: 0.0,
        cursorScreenY: 190.0, // inside [160, 220] golden band
        currentCanvasY: -250.0,
        scaledContentHeight: 600.0,
        baseCanvasY: 0.0,
      );
      expect(shrunkPlan.active, isTrue);
      expect(shrunkPlan.targetCanvasY, closeTo(-200.0, 0.01));
      expect(shrunkPlan.deltaY, closeTo(50.0, 0.01));
      expect(
        shrunkPlan.targetCanvasY + 600.0,
        closeTo(shrunkPlan.visibleBottom, 0.01),
      );
    });

    test(
        'IOS-16: computeVibeIosBottomOcclusionRestoreY restores base when unzoomed and clamps safely after pinch zoom',
        () {
      // Unchanged scale -> exact baseline restore
      expect(
        computeVibeIosBottomOcclusionRestoreY(
          viewportHeight: 793.0,
          currentCanvasY: 114.0,
          currentScale: 0.25,
          scaledContentHeight: 255.0,
          savedBaseCanvasY: 269.0,
          savedBaseScale: 0.25,
        ),
        closeTo(269.0, 0.01),
      );

      // User pinched to zoom in while keyboard open -> keep zoomed pan clamped
      // inside [viewportHeight - scaledContentHeight, 0.0] instead of jumping to +269.
      expect(
        computeVibeIosBottomOcclusionRestoreY(
          viewportHeight: 793.0,
          currentCanvasY: -500.0,
          currentScale: 0.90,
          scaledContentHeight: 1100.0,
          savedBaseCanvasY: 269.0,
          savedBaseScale: 0.25,
        ),
        closeTo(-307.0, 0.01),
      );

      // User zoomed out while keyboard open so content fits -> re-center cleanly.
      expect(
        computeVibeIosBottomOcclusionRestoreY(
          viewportHeight: 793.0,
          currentCanvasY: 80.0,
          currentScale: 0.20,
          scaledContentHeight: 200.0,
          savedBaseCanvasY: 269.0,
          savedBaseScale: 0.25,
        ),
        closeTo(296.5, 0.01),
      );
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

  group('IOS-6 Widgets: ComboEditor', () {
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
        final promptFocusNode = FocusNode();
        var promptFocused = false;
        promptFocusNode.addListener(() {
          promptFocused = promptFocusNode.hasFocus;
        });
        addTearDown(physicalFocus.dispose);
        addTearDown(mobileFocus.dispose);
        addTearDown(chatFocus.dispose);
        addTearDown(promptFocusNode.dispose);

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
                  child: Material(
                    child: TextField(
                      key: const Key('mock_prompt_input'),
                      focusNode: promptFocusNode,
                    ),
                  ),
                ),
              ],
            ),
            surfaceSize: const Size(393, 852),
          ),
        );
        await tester.pumpAndSettle();

        // 1. Tap into Prompt TextField -> promptFocused becomes true.
        await tester.tap(find.byKey(const Key('mock_prompt_input')));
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
  });

  group('IOS-17: Viewport rubber-band pinch & snap-back physics (G3)', () {
    test(
        'computeVibeIosRubberBandPinchScale preserves 1:1 in [s_fit, s_max], applies progressive damping below s_fit & recovers smoothly',
        () {
      final bounds = resolveVibeMobileScaleBounds(
        viewportWidth: 393,
        viewportHeight: 793,
        frameWidth: 2560,
        frameHeight: 1600,
      );
      final sFit = bounds.minScale;
      final sOver = bounds.minOvershootScale;
      final sMax = bounds.maxScale;

      // 1. Inside steady-state [s_fit, s_max]: exact 1:1 scaling.
      final zoomedIn = computeVibeIosRubberBandPinchScale(
        currentScale: 0.5,
        scaleRatio: 1.2,
        minScale: sFit,
        minOvershootScale: sOver,
        maxScale: sMax,
      );
      expect(zoomedIn, closeTo(0.6, 1e-6));

      // Clamped at s_max.
      final clampedMax = computeVibeIosRubberBandPinchScale(
        currentScale: 1.4,
        scaleRatio: 2.0,
        minScale: sFit,
        minOvershootScale: sOver,
        maxScale: sMax,
      );
      expect(clampedMax, closeTo(sMax, 1e-6));

      // 2. Shrinking below s_fit applies progressive resistance and NEVER
      // crosses below minOvershootScale (0.72 * s_fit).
      final step1 = computeVibeIosRubberBandPinchScale(
        currentScale: sFit,
        scaleRatio: 0.8,
        minScale: sFit,
        minOvershootScale: sOver,
        maxScale: sMax,
      );
      // Un-damped would be 0.8 * sFit; damped must sit strictly above 0.8*sFit
      // and strictly below sFit.
      expect(step1, greaterThan(sFit * 0.8));
      expect(step1, lessThan(sFit));
      expect(step1, greaterThan(sOver));

      // Progressive damping: a second identical 0.8 ratio loses strictly less
      // absolute scale than the first step.
      final step2 = computeVibeIosRubberBandPinchScale(
        currentScale: step1,
        scaleRatio: 0.8,
        minScale: sFit,
        minOvershootScale: sOver,
        maxScale: sMax,
      );
      expect(sFit - step1, greaterThan(step1 - step2));
      expect(step2, greaterThan(sOver));

      // Frame-rate invariance: 20 small steps totaling 0.5x match a single 0.5x step.
      final singleHalf = computeVibeIosRubberBandPinchScale(
        currentScale: sFit,
        scaleRatio: 0.5,
        minScale: sFit,
        minOvershootScale: sOver,
        maxScale: sMax,
      );
      var steppedHalf = sFit;
      final stepRatio = math.pow(0.5, 1.0 / 20.0).toDouble();
      for (var i = 0; i < 20; i++) {
        steppedHalf = computeVibeIosRubberBandPinchScale(
          currentScale: steppedHalf,
          scaleRatio: stepRatio,
          minScale: sFit,
          minOvershootScale: sOver,
          maxScale: sMax,
        );
      }
      expect(steppedHalf, closeTo(singleHalf, 1e-6));

      // Extreme pinch ratio still respects 0.72 * s_fit hard floor.
      final extreme = computeVibeIosRubberBandPinchScale(
        currentScale: sFit,
        scaleRatio: 0.001,
        minScale: sFit,
        minOvershootScale: sOver,
        maxScale: sMax,
      );
      expect(extreme, greaterThanOrEqualTo(sOver));

      // 3. Outward pinch from overshoot zone recovers smoothly above s_fit.
      final recovered = computeVibeIosRubberBandPinchScale(
        currentScale: sFit * 0.90,
        scaleRatio: 1.20,
        minScale: sFit,
        minOvershootScale: sOver,
        maxScale: sMax,
      );
      expect(recovered, closeTo(sFit * 0.90 * 1.20, 1e-6));
      expect(recovered, greaterThan(sFit));
    });

    test(
        'computeVibeIosViewportSnapTarget snaps undershoot with haptic, coordinates with §3.5 bottom panel & clamps zoomed 4 edges without haptic',
        () {
      const vw = 393.0;
      const vh = 793.0;
      const dw = 2560.0;
      const dh = 1600.0;
      final bounds = resolveVibeMobileScaleBounds(
        viewportWidth: vw,
        viewportHeight: vh,
        frameWidth: dw,
        frameHeight: dh,
      );
      final sFit = bounds.minScale; // 393 / 2560 = 0.153515625
      final fitH = dh * sFit; // 245.625

      // 1. Undershoot below s_fit without bottom panel -> haptic + snap to s_fit centered.
      final underNoPanel = computeVibeIosViewportSnapTarget(
        viewportWidth: vw,
        viewportHeight: vh,
        displayWidth: dw,
        displayHeight: dh,
        currentScale: sFit * 0.80,
        currentX: 40.0,
        currentY: 310.0,
        minScale: sFit,
        maxScale: bounds.maxScale,
      );
      expect(underNoPanel.needsSnap, isTrue);
      expect(underNoPanel.shouldTriggerHaptic, isTrue);
      expect(underNoPanel.targetScale, closeTo(sFit, 1e-6));
      expect(underNoPanel.targetX, closeTo(0.0, 0.01));
      expect(underNoPanel.targetY, closeTo((vh - fitH) / 2.0, 0.01));

      // 2. Undershoot with §3.5 bottom panel open (424pt) -> haptic + snap to
      // s_fit flush-docked right on top of the panel (zero black gap).
      final centeredY = (vh - fitH) / 2.0;
      final underWithPanel = computeVibeIosViewportSnapTarget(
        viewportWidth: vw,
        viewportHeight: vh,
        displayWidth: dw,
        displayHeight: dh,
        currentScale: sFit * 0.82,
        currentX: 35.0,
        currentY: 160.0,
        minScale: sFit,
        maxScale: bounds.maxScale,
        bottomOcclusionHeight: 424.0,
        baseCanvasY: centeredY,
        baseCanvasScale: sFit,
      );
      expect(underWithPanel.needsSnap, isTrue);
      expect(underWithPanel.shouldTriggerHaptic, isTrue);
      expect(underWithPanel.targetScale, closeTo(sFit, 1e-6));
      expect(underWithPanel.targetY + fitH, closeTo(vh - 424.0, 0.01));

      // 2b. Panel opened while zoomed in (baseCanvasY = -200 at scale 0.5),
      // then user pinched back down below s_fit -> stale zoomed baseCanvasY
      // MUST be ignored so screen flush-docks cleanly above the panel!
      final underAfterZoomedPanel = computeVibeIosViewportSnapTarget(
        viewportWidth: vw,
        viewportHeight: vh,
        displayWidth: dw,
        displayHeight: dh,
        currentScale: sFit * 0.82,
        currentX: 20.0,
        currentY: -40.0,
        minScale: sFit,
        maxScale: bounds.maxScale,
        bottomOcclusionHeight: 424.0,
        baseCanvasY: -200.0,
        baseCanvasScale: 0.5,
      );
      expect(underAfterZoomedPanel.needsSnap, isTrue);
      expect(underAfterZoomedPanel.shouldTriggerHaptic, isTrue);
      expect(underAfterZoomedPanel.targetScale, closeTo(sFit, 1e-6));
      expect(underAfterZoomedPanel.targetY + fitH, closeTo(vh - 424.0, 0.01));

      // 3. Zoomed-in 4-edge pan clamping (no haptic!):
      const zoomedScale = 0.6; // W_img = 1536, H_img = 960
      final clampedTopLeft = computeVibeIosViewportSnapTarget(
        viewportWidth: vw,
        viewportHeight: vh,
        displayWidth: dw,
        displayHeight: dh,
        currentScale: zoomedScale,
        currentX: 120.0, // dragged past left edge (max valid is 0)
        currentY: 85.0, // dragged past top edge (max valid is 0)
        minScale: sFit,
        maxScale: bounds.maxScale,
      );
      expect(clampedTopLeft.needsSnap, isTrue);
      expect(clampedTopLeft.shouldTriggerHaptic, isFalse);
      expect(clampedTopLeft.targetScale, closeTo(zoomedScale, 1e-6));
      expect(clampedTopLeft.targetX, closeTo(0.0, 0.01));
      expect(clampedTopLeft.targetY, closeTo(0.0, 0.01));

      final clampedBottomRight = computeVibeIosViewportSnapTarget(
        viewportWidth: vw,
        viewportHeight: vh,
        displayWidth: dw,
        displayHeight: dh,
        currentScale: zoomedScale,
        currentX: -2000.0, // dragged past right edge (min valid: 393 - 1536 = -1143)
        currentY: -500.0, // dragged past bottom edge (min valid: 793 - 960 = -167)
        minScale: sFit,
        maxScale: bounds.maxScale,
      );
      expect(clampedBottomRight.needsSnap, isTrue);
      expect(clampedBottomRight.shouldTriggerHaptic, isFalse);
      expect(clampedBottomRight.targetX, closeTo(vw - dw * zoomedScale, 0.01));
      expect(clampedBottomRight.targetY, closeTo(vh - dh * zoomedScale, 0.01));

      // 4. Zoomed-in with §3.5 bottom panel open: dragged too high leaving a
      // black gap above panel -> clamped to visibleBottom - H_img (zero gap).
      final zoomedPanelClamp = computeVibeIosViewportSnapTarget(
        viewportWidth: vw,
        viewportHeight: vh,
        displayWidth: dw,
        displayHeight: dh,
        currentScale: zoomedScale,
        currentX: -300.0, // valid X inside [-1143, 0]
        currentY: -700.0, // bottom = -700 + 960 = 260 < visibleBottom 369 (black gap!)
        minScale: sFit,
        maxScale: bounds.maxScale,
        bottomOcclusionHeight: 424.0,
      );
      expect(zoomedPanelClamp.needsSnap, isTrue);
      expect(zoomedPanelClamp.shouldTriggerHaptic, isFalse);
      expect(zoomedPanelClamp.targetX, closeTo(-300.0, 0.01));
      expect(
        zoomedPanelClamp.targetY + dh * zoomedScale,
        closeTo(vh - 424.0, 0.01),
      );

      // 5. Already within valid steady-state bounds -> no snap, no haptic.
      final valid = computeVibeIosViewportSnapTarget(
        viewportWidth: vw,
        viewportHeight: vh,
        displayWidth: dw,
        displayHeight: dh,
        currentScale: zoomedScale,
        currentX: -200.0,
        currentY: -100.0,
        minScale: sFit,
        maxScale: bounds.maxScale,
      );
      expect(valid.needsSnap, isFalse);
      expect(valid.shouldTriggerHaptic, isFalse);
    });
  });

  group('IOS-17: Dual-mode 380ms long-press drag & zero-stuck-key paths (G2)',
      () {
    test(
        'trackpad 380ms long-press triggers haptic + left drag, and releases cleanly across lift, cancel, 2nd finger, mode switch, viewOnly & dispose',
        () {
      final events = <String>[];
      final timers = <(Duration, VoidCallback, Timer)>[];
      final machine = VibeIosTouchGestureStateMachine(
        mode: VibeIosTouchMode.trackpad,
        scheduleTimer: (dur, cb) {
          final t = Timer(const Duration(hours: 1), () {});
          timers.add((dur, cb, t));
          return t;
        },
        callbacks: VibeIosTouchCallbacks(
          onLongPressDragHaptic: () => events.add('haptic'),
          onLeftDragStart: () => events.add('leftDown'),
          onRelativeCursorMove: (delta, _) =>
              events.add('move:${delta.dx.round()}'),
          onLeftDragEnd: () => events.add('leftUp'),
        ),
      );

      void startLongPressDrag(int pointer, int tMs) {
        timers.clear();
        machine.handlePointerDown(
          pointer: pointer,
          kind: PointerDeviceKind.touch,
          localPosition: const Offset(100, 100),
          globalPosition: const Offset(100, 100),
          timestampMs: tMs,
        );
        expect(
          timers.last.$1,
          const Duration(
            milliseconds: VibeIosTouchGestureStateMachine.kLongPressDragMs,
          ),
        );
        timers.last.$2();
        expect(machine.isDragActive, isTrue);
      }

      // Path 1: Normal move + finger lift.
      startLongPressDrag(1, 0);
      machine.handlePointerMove(
        pointer: 1,
        kind: PointerDeviceKind.touch,
        localPosition: const Offset(115, 100),
        globalPosition: const Offset(115, 100),
        timestampMs: 400,
      );
      machine.handlePointerUp(
        pointer: 1,
        kind: PointerDeviceKind.touch,
        localPosition: const Offset(115, 100),
        timestampMs: 430,
      );
      expect(machine.isDragActive, isFalse);
      expect(events, containsAllInOrder(['haptic', 'leftDown', 'leftUp']));
      expect(events.where((e) => e.startsWith('move:')), isNotEmpty);

      // Path 2: Stationary release after long-press haptic cleanly releases left button.
      events.clear();
      startLongPressDrag(2, 1000);
      machine.handlePointerUp(
        pointer: 2,
        kind: PointerDeviceKind.touch,
        localPosition: const Offset(100, 100),
        timestampMs: 1420,
      );
      expect(events, ['haptic', 'leftDown', 'leftUp']);

      // Path 3: PointerCancel releases left button.
      events.clear();
      startLongPressDrag(3, 2000);
      machine.handlePointerCancel(
        pointer: 3,
        kind: PointerDeviceKind.touch,
      );
      expect(machine.isDragActive, isFalse);
      expect(events, ['haptic', 'leftDown', 'leftUp']);

      // Path 4: Second finger down releases left button before 2-finger gesture.
      events.clear();
      startLongPressDrag(4, 3000);
      machine.handlePointerDown(
        pointer: 5,
        kind: PointerDeviceKind.touch,
        localPosition: const Offset(180, 100),
        globalPosition: const Offset(180, 100),
        timestampMs: 3450,
      );
      expect(machine.isDragActive, isFalse);
      expect(events, ['haptic', 'leftDown', 'leftUp']);
      machine.cancelAll();

      // Path 5: Mode switch releases left button.
      events.clear();
      startLongPressDrag(6, 4000);
      machine.updateMode(VibeIosTouchMode.direct);
      expect(machine.isDragActive, isFalse);
      expect(events, ['haptic', 'leftDown', 'leftUp']);
      machine.updateMode(VibeIosTouchMode.trackpad);

      // Path 6: Entering viewOnly mid-drag releases left button immediately.
      events.clear();
      startLongPressDrag(7, 5000);
      machine.isViewOnly = true;
      expect(machine.isDragActive, isFalse);
      expect(events, ['haptic', 'leftDown', 'leftUp']);
      machine.isViewOnly = false;

      // Path 7: dispose() mid-drag releases left button.
      events.clear();
      startLongPressDrag(8, 6000);
      machine.dispose();
      expect(machine.isDragActive, isFalse);
      expect(events, ['haptic', 'leftDown', 'leftUp']);

      for (final e in timers) {
        e.$3.cancel();
      }
    });

    test(
        'viewOnly blocks remote drag & 2-finger scroll lock while keeping local 2-finger viewport pinch/pan active',
        () {
      var dragStarts = 0;
      var scrollStarts = 0;
      var pinchUpdates = 0;
      var pinchEnds = 0;
      final timers = <(Duration, VoidCallback, Timer)>[];
      final machine = VibeIosTouchGestureStateMachine(
        mode: VibeIosTouchMode.trackpad,
        isViewOnly: true,
        scheduleTimer: (dur, cb) {
          final t = Timer(const Duration(hours: 1), () {});
          timers.add((dur, cb, t));
          return t;
        },
        callbacks: VibeIosTouchCallbacks(
          onLeftDragStart: () => dragStarts++,
          onTwoFingerScrollStart: () => scrollStarts++,
          onPinchZoom: (_, __, ___) => pinchUpdates++,
          onPinchEnd: () => pinchEnds++,
        ),
      );

      // 1-finger hold schedules no drag timer in viewOnly.
      machine.handlePointerDown(
        pointer: 1,
        kind: PointerDeviceKind.touch,
        localPosition: const Offset(100, 100),
        globalPosition: const Offset(100, 100),
        timestampMs: 0,
      );
      expect(timers, isEmpty);
      machine.handlePointerUp(
        pointer: 1,
        kind: PointerDeviceKind.touch,
        localPosition: const Offset(100, 100),
        timestampMs: 500,
      );
      expect(dragStarts, 0);

      // 2-finger pinch still works locally in viewOnly.
      machine.handlePointerDown(
        pointer: 2,
        kind: PointerDeviceKind.touch,
        localPosition: const Offset(100, 200),
        globalPosition: const Offset(100, 200),
        timestampMs: 1000,
      );
      machine.handlePointerDown(
        pointer: 3,
        kind: PointerDeviceKind.touch,
        localPosition: const Offset(180, 200),
        globalPosition: const Offset(180, 200),
        timestampMs: 1010,
      );
      expect(timers, isEmpty); // no 260ms scroll timer in viewOnly
      machine.handlePointerMove(
        pointer: 2,
        kind: PointerDeviceKind.touch,
        localPosition: const Offset(70, 200),
        globalPosition: const Offset(70, 200),
        timestampMs: 1030,
      );
      machine.handlePointerUp(
        pointer: 2,
        kind: PointerDeviceKind.touch,
        localPosition: const Offset(70, 200),
        timestampMs: 1060,
      );
      machine.handlePointerUp(
        pointer: 3,
        kind: PointerDeviceKind.touch,
        localPosition: const Offset(180, 200),
        timestampMs: 1070,
      );
      expect(scrollStarts, 0);
      expect(pinchUpdates, greaterThan(0));
      expect(pinchEnds, 1);

      machine.dispose();
    });
  });

  group('IOS-17: Full-directional smooth scroll engine & inverted metadata',
      () {
    test(
        'viewport boost, Mac-like velocity acceleration curve & ±240px spike clamp',
        () {
      // Viewport boost: clamp(0.65 / sqrt(max(scale, 0.08)), 1.25, 2.4)
      expect(computeVibeIosScrollViewportBoost(1.0), closeTo(1.25, 1e-6));
      expect(
        computeVibeIosScrollViewportBoost(0.1535),
        closeTo(0.65 / math.sqrt(0.1535), 1e-4),
      );
      expect(
        computeVibeIosScrollViewportBoost(0.01),
        closeTo(0.65 / math.sqrt(0.08), 1e-4),
      );
      expect(computeVibeIosScrollViewportBoost(0.01), lessThanOrEqualTo(2.4));

      // At canvasScale = 1.0 (viewportFactor = 1.0):
      // Slow (50 pt/s): gain = 1.25 + 0.55 * 0.5 = 1.525x
      final slow = computeVibeIosScrollDelta(
        const Offset(0, 0.8),
        dtUs: 16000,
        canvasScale: 1.0,
      );
      expect(slow.dy / 0.8, closeTo(1.525, 0.02));

      // Medium (325 pt/s -> midpoint of 100..550 -> Hermite smooth = 0.5 -> gain = 3.0x)
      final med = computeVibeIosScrollDelta(
        const Offset(0, 5.2),
        dtUs: 16000,
        canvasScale: 1.0,
      );
      expect(med.dy / 5.2, closeTo(3.0, 0.05));

      // Fast (1500 pt/s -> capped at 6.0x)
      final fast = computeVibeIosScrollDelta(
        const Offset(0, 24.0),
        dtUs: 16000,
        canvasScale: 1.0,
      );
      expect(fast.dy / 24.0, closeTo(6.0, 0.05));

      // Smaller mobile canvasScale produces strictly larger remote scroll delta.
      final boostedMed = computeVibeIosScrollDelta(
        const Offset(0, 5.2),
        dtUs: 16000,
        canvasScale: 0.15,
      );
      expect(boostedMed.dy, greaterThan(med.dy * 1.25));

      // Per-frame spike clamp at ±240px.
      final spike = computeVibeIosScrollDelta(
        const Offset(-500, 500),
        dtUs: 4000,
        canvasScale: 0.12,
      );
      expect(spike.dx, closeTo(-kVibeIosScrollMaxStepPx, 1e-6));
      expect(spike.dy, closeTo(kVibeIosScrollMaxStepPx, 1e-6));
    });

    test(
        'VibeIosSmoothScrollAccumulator smart dominant-axis lock, orthogonal unlock & free 2D diagonal',
        () {
      final acc = VibeIosSmoothScrollAccumulator();

      // 1. Nearly vertical swipe (< 20 deg) >= 12pt locks vertical and suppresses
      // minor horizontal wobble.
      acc.resetGesture();
      final v1 = acc.consumeMacTrackpadScroll(
        const Offset(1.5, 14.0),
        timestampUs: 100000,
      );
      expect(acc.axisLock, VibeIosScrollAxisLock.vertical);
      expect(v1, isNotNull);
      expect(v1!.x, 0);
      expect(v1.y, greaterThan(0));

      // Oscillating small X jitter stays locked vertical.
      final v2 = acc.consumeMacTrackpadScroll(
        const Offset(3.0, 12.0),
        timestampUs: 116000,
      );
      final v3 = acc.consumeMacTrackpadScroll(
        const Offset(-2.5, 12.0),
        timestampUs: 132000,
      );
      expect(acc.axisLock, VibeIosScrollAxisLock.vertical);
      expect(v2!.x, 0);
      expect(v3!.x, 0);

      // Deliberate sustained orthogonal pan >= 24pt unlocks free 2D.
      acc.consumeMacTrackpadScroll(
        const Offset(12.0, 2.0),
        timestampUs: 148000,
      );
      final unlocked = acc.consumeMacTrackpadScroll(
        const Offset(14.0, 2.0),
        timestampUs: 164000,
      );
      expect(acc.axisLock, VibeIosScrollAxisLock.free);
      expect(unlocked!.x, greaterThan(0));

      // 2. Nearly horizontal swipe (< 20 deg) locks horizontal and suppresses Y jitter.
      acc.resetGesture();
      final h1 = acc.consumeMacTrackpadScroll(
        const Offset(15.0, 1.5),
        timestampUs: 200000,
      );
      expect(acc.axisLock, VibeIosScrollAxisLock.horizontal);
      expect(h1!.y, 0);
      expect(h1.x, greaterThan(0));

      // 3. Initial diagonal swipe (45 deg) unlocks free 2D immediately.
      acc.resetGesture();
      final d1 = acc.consumeMacTrackpadScroll(
        const Offset(10.0, 10.0),
        timestampUs: 300000,
      );
      expect(acc.axisLock, VibeIosScrollAxisLock.free);
      expect(d1!.x, greaterThan(0));
      expect(d1.y, greaterThan(0));
    });

    test(
        'VibeIosSmoothScrollAccumulator 70ms anti-tail-drop window & tau=0.36s momentum lifecycle',
        () {
      expect(VibeIosSmoothScrollAccumulator.kMomentumTauSec, closeTo(0.36, 1e-6));
      final acc = VibeIosSmoothScrollAccumulator();

      // Fast vertical flick across 4 frames (t = 0, 16, 32, 48ms), followed by
      // 2 tail-drop lift-off frames (t = 56ms tiny move, t = 64ms near zero).
      acc.consumeMacTrackpadScroll(
        const Offset(0, 12),
        timestampUs: 1000000,
      );
      acc.consumeMacTrackpadScroll(
        const Offset(0, 14),
        timestampUs: 1016000,
      );
      acc.consumeMacTrackpadScroll(
        const Offset(0, 14),
        timestampUs: 1032000,
      );
      acc.consumeMacTrackpadScroll(
        const Offset(0, 14),
        timestampUs: 1048000,
      );
      final fastOnlyVelocity = acc.computeReleaseVelocity(
        releaseTimestampUs: 1050000,
      );
      // Tail-drop frames (staggered finger lift) within 70ms window:
      acc.consumeMacTrackpadScroll(
        const Offset(0, 0.5),
        timestampUs: 1056000,
      );
      acc.consumeMacTrackpadScroll(
        Offset.zero,
        timestampUs: 1064000,
      );
      final releaseVelocity = acc.computeReleaseVelocity(
        releaseTimestampUs: 1066000,
      );
      // Anti-tail-drop keeps release velocity close to peak flick speed!
      expect(releaseVelocity.dy, greaterThan(fastOnlyVelocity.dy * 0.8));

      // Pause > 70ms before lift -> all old samples expire -> zero velocity (no fling).
      final pausedVelocity = acc.computeReleaseVelocity(
        releaseTimestampUs: 1064000 + 120000,
      );
      expect(pausedVelocity, Offset.zero);

      // Momentum stepping emits momentum_begin -> momentum_continue -> momentum_end.
      acc.resetMomentum();
      var vel = releaseVelocity;
      final phases = <String>[];
      var sawEnd = false;
      for (var i = 0; i < 400; i++) {
        final step = acc.stepMacMomentum(vel, 0.008);
        if (step.phase != null) phases.add(step.phase!);
        vel = step.nextVelocity;
        if (step.finished) {
          sawEnd = step.emitMomentumEnd;
          break;
        }
      }
      expect(phases.first, 'momentum_begin');
      expect(phases, contains('momentum_continue'));
      expect(sawEnd, isTrue);

      // Canceling active momentum mid-flight signals momentum_end cleanly.
      acc.resetMomentum();
      acc.stepMacMomentum(const Offset(0, 1200), 0.008);
      expect(acc.cancelMomentum(), isTrue);
      expect(acc.cancelMomentum(), isFalse);
    });

    test(
        'buildVibeIosTrackpadScrollMessage emits explicit inverted metadata for natural & traditional scroll',
        () {
      final naturalBegan = jsonDecode(
        buildVibeIosTrackpadScrollMessage(
          x: 4,
          y: -18,
          phase: 'began',
          naturalScroll: true,
        ),
      ) as Map<String, dynamic>;
      expect(naturalBegan['type'], 'trackpad');
      expect(naturalBegan['x'], '4');
      expect(naturalBegan['y'], '-18');
      expect(naturalBegan['phase'], 'began');
      expect(naturalBegan['inverted'], 'true');

      final traditionalEnd = jsonDecode(
        buildVibeIosTrackpadScrollMessage(
          x: 0,
          y: 0,
          phase: 'momentum_end',
          naturalScroll: false,
        ),
      ) as Map<String, dynamic>;
      expect(traditionalEnd['phase'], 'momentum_end');
      expect(traditionalEnd['inverted'], 'false');

      final stepOnly = jsonDecode(
        buildVibeIosTrackpadScrollMessage(
          x: 0,
          y: 36,
          naturalScroll: false,
        ),
      ) as Map<String, dynamic>;
      expect(stepOnly.containsKey('phase'), isFalse);
      expect(stepOnly['inverted'], 'false');
    });

    test(
        'IOS-17 P1-1: same-timestamp paired 2-finger moves at 60Hz & 120Hz coalesce identically to single-frame input with zero velocity drop',
        () {
      for (final frameDtUs in [16667, 8333]) {
        final singleAcc = VibeIosSmoothScrollAccumulator();
        final pairedAcc = VibeIosSmoothScrollAccumulator();
        const canvasScale = 0.1535;
        const frames = 6;
        const frameDelta = Offset(0, 8.0);
        const halfDelta = Offset(0, 4.0);

        var singleTotalY = 0;
        var pairedTotalY = 0;
        var tsUs = 1000000;

        for (var i = 0; i < frames; i++) {
          final sOut = singleAcc.consumeMacTrackpadScroll(
            frameDelta,
            timestampUs: tsUs,
            canvasScale: canvasScale,
          );
          if (sOut != null) singleTotalY += sOut.y;

          // Simulate UIKit delivering finger 1 & finger 2 in the same UIEvent
          // frame with identical timestampUs, each contributing 1/2 centroid.
          final pOut1 = pairedAcc.consumeMacTrackpadScroll(
            halfDelta,
            timestampUs: tsUs,
            canvasScale: canvasScale,
          );
          if (pOut1 != null) pairedTotalY += pOut1.y;
          final pOut2 = pairedAcc.consumeMacTrackpadScroll(
            halfDelta,
            timestampUs: tsUs,
            canvasScale: canvasScale,
          );
          if (pOut2 != null) pairedTotalY += pOut2.y;

          tsUs += frameDtUs;
        }

        final releaseUs = tsUs;
        final singleVel =
            singleAcc.computeReleaseVelocity(releaseTimestampUs: releaseUs);
        final pairedVel =
            pairedAcc.computeReleaseVelocity(releaseTimestampUs: releaseUs);

        expect(pairedTotalY, singleTotalY, reason: 'dt=${frameDtUs}us');
        expect(pairedVel.dx, closeTo(singleVel.dx, 1e-6));
        expect(
          pairedVel.dy,
          closeTo(singleVel.dy, 1e-6),
          reason: 'dt=${frameDtUs}us must not halve release velocity',
        );
      }

      // End-to-end through VibeIosTouchGestureStateMachine emitting paired
      // same-timestamp 2-finger PointerMoveEvents after 260ms hold lock.
      final timers = <(Duration, VoidCallback, Timer)>[];
      final e2eAcc = VibeIosSmoothScrollAccumulator();
      final machine = VibeIosTouchGestureStateMachine(
        mode: VibeIosTouchMode.trackpad,
        scheduleTimer: (dur, cb) {
          final t = Timer(const Duration(hours: 1), () {});
          timers.add((dur, cb, t));
          return t;
        },
        callbacks: VibeIosTouchCallbacks(
          onTwoFingerScrollStart: e2eAcc.resetGesture,
          onTwoFingerScrollUpdate: (delta, tsUs) {
            e2eAcc.consumeMacTrackpadScroll(delta, timestampUs: tsUs);
          },
        ),
      );

      machine.handlePointerDown(
        pointer: 1,
        kind: PointerDeviceKind.touch,
        localPosition: const Offset(100, 300),
        globalPosition: const Offset(100, 300),
        timestampMs: 0,
      );
      machine.handlePointerDown(
        pointer: 2,
        kind: PointerDeviceKind.touch,
        localPosition: const Offset(180, 300),
        globalPosition: const Offset(180, 300),
        timestampMs: 0,
      );
      timers.last.$2(); // Lock 2-finger scroll after 260ms.

      var y = 300.0;
      var tsUs = 300000;
      final refSingleAcc = VibeIosSmoothScrollAccumulator();
      for (var i = 0; i < 10; i++) {
        y -= 6.0;
        tsUs += 8333; // 120Hz ProMotion frame
        refSingleAcc.consumeMacTrackpadScroll(
          const Offset(0, -6.0),
          timestampUs: tsUs,
        );
        machine.handlePointerMove(
          pointer: 1,
          kind: PointerDeviceKind.touch,
          localPosition: Offset(100, y),
          globalPosition: Offset(100, y),
          timestampMs: tsUs ~/ 1000,
          timestampUs: tsUs,
        );
        machine.handlePointerMove(
          pointer: 2,
          kind: PointerDeviceKind.touch,
          localPosition: Offset(180, y),
          globalPosition: Offset(180, y),
          timestampMs: tsUs ~/ 1000,
          timestampUs: tsUs,
        );
      }

      // Steady-state 120Hz (6pt / 8.333ms = 720 pt/s -> gain ~4.52x -> ~3256 px/s)
      // matches single-frame reference bit-for-bit with ZERO 50% velocity drop.
      final vel = e2eAcc.computeReleaseVelocity(releaseTimestampUs: tsUs);
      final refVel =
          refSingleAcc.computeReleaseVelocity(releaseTimestampUs: tsUs);
      expect(vel.dy, closeTo(refVel.dy, 1e-6));
      expect(vel.dy.abs(), greaterThan(3200.0));

      for (final t in timers) {
        t.$3.cancel();
      }
      machine.dispose();
    });

    test(
        'IOS-17 P1-2: scroll cancel/interruption routes to onTwoFingerScrollCancel (zero momentum) and momentum gate blocks viewOnly/background',
        () {
      // Pure momentum gate invariants.
      expect(
        shouldStartVibeIosScrollMomentum(
          allowMomentum: true,
          isViewOnly: false,
          lifecycleState: AppLifecycleState.resumed,
          releaseVelocity: const Offset(0, 800),
        ),
        isTrue,
      );
      expect(
        shouldStartVibeIosScrollMomentum(
          allowMomentum: false,
          isViewOnly: false,
          lifecycleState: AppLifecycleState.resumed,
          releaseVelocity: const Offset(0, 800),
        ),
        isFalse,
      );
      expect(
        shouldStartVibeIosScrollMomentum(
          allowMomentum: true,
          isViewOnly: true,
          lifecycleState: AppLifecycleState.resumed,
          releaseVelocity: const Offset(0, 800),
        ),
        isFalse,
      );
      for (final bgState in [
        AppLifecycleState.inactive,
        AppLifecycleState.paused,
        AppLifecycleState.hidden,
        AppLifecycleState.detached,
      ]) {
        expect(
          shouldStartVibeIosScrollMomentum(
            allowMomentum: true,
            isViewOnly: false,
            lifecycleState: bgState,
            releaseVelocity: const Offset(0, 800),
          ),
          isFalse,
        );
      }

      final events = <String>[];
      final timers = <(Duration, VoidCallback, Timer)>[];
      final machine = VibeIosTouchGestureStateMachine(
        mode: VibeIosTouchMode.trackpad,
        scheduleTimer: (dur, cb) {
          final t = Timer(const Duration(hours: 1), () {});
          timers.add((dur, cb, t));
          return t;
        },
        callbacks: VibeIosTouchCallbacks(
          onTwoFingerScrollStart: () => events.add('scrollStart'),
          onTwoFingerScrollEnd: () => events.add('scrollEnd'),
          onTwoFingerScrollCancel: () => events.add('scrollCancel'),
        ),
      );

      void enterLockedScroll(int p1, int p2, int tMs) {
        timers.clear();
        machine.handlePointerDown(
          pointer: p1,
          kind: PointerDeviceKind.touch,
          localPosition: const Offset(100, 200),
          globalPosition: const Offset(100, 200),
          timestampMs: tMs,
        );
        machine.handlePointerDown(
          pointer: p2,
          kind: PointerDeviceKind.touch,
          localPosition: const Offset(180, 200),
          globalPosition: const Offset(180, 200),
          timestampMs: tMs + 5,
        );
        timers.last.$2();
        expect(machine.isTwoFingerScrollActive, isTrue);
      }

      // 1. Natural finger lift -> scrollEnd (momentum allowed).
      enterLockedScroll(1, 2, 0);
      machine.handlePointerUp(
        pointer: 1,
        kind: PointerDeviceKind.touch,
        localPosition: const Offset(100, 160),
        timestampMs: 300,
      );
      machine.handlePointerUp(
        pointer: 2,
        kind: PointerDeviceKind.touch,
        localPosition: const Offset(180, 160),
        timestampMs: 310,
      );
      expect(events, ['scrollStart', 'scrollEnd']);

      // 2. Third finger interruption -> scrollCancel (NO momentum).
      events.clear();
      enterLockedScroll(3, 4, 1000);
      machine.handlePointerDown(
        pointer: 5,
        kind: PointerDeviceKind.touch,
        localPosition: const Offset(240, 200),
        globalPosition: const Offset(240, 200),
        timestampMs: 1300,
      );
      expect(machine.isTwoFingerScrollActive, isFalse);
      expect(events, ['scrollStart', 'scrollCancel']);
      machine.cancelAll();

      // 3. pointerCancel -> scrollCancel (NO momentum).
      events.clear();
      enterLockedScroll(6, 7, 2000);
      machine.handlePointerCancel(pointer: 6, kind: PointerDeviceKind.touch);
      expect(events, ['scrollStart', 'scrollCancel']);

      // 4. isViewOnly = true -> scrollCancel (NO momentum).
      events.clear();
      enterLockedScroll(8, 9, 3000);
      machine.isViewOnly = true;
      expect(events, ['scrollStart', 'scrollCancel']);
      machine.isViewOnly = false;

      // 5. Mode switch -> scrollCancel (NO momentum).
      events.clear();
      enterLockedScroll(10, 11, 4000);
      machine.updateMode(VibeIosTouchMode.direct);
      expect(events, ['scrollStart', 'scrollCancel']);

      // 6. dispose() -> scrollCancel (NO momentum).
      events.clear();
      enterLockedScroll(12, 13, 5000);
      machine.dispose();
      expect(events, ['scrollStart', 'scrollCancel']);

      for (final t in timers) {
        t.$3.cancel();
      }
    });
  });

  group('IOS-17: Widget regression & bilingual gesture cheatsheet guard', () {
    testWidgets(
      'VibeIosTouchGestureRegion releases long-press drag immediately on viewOnly flip & peripheralPassthrough',
      (tester) async {
        final events = <String>[];
        var isViewOnly = false;
        var effectiveMode = VibeIosEffectiveInputMode.trackpad;
        late StateSetter setHostState;

        await tester.pumpWidget(
          _wrapGlassApp(
            StatefulBuilder(
              builder: (context, setState) {
                setHostState = setState;
                return VibeIosTouchGestureRegion(
                  effectiveMode: effectiveMode,
                  isViewOnly: isViewOnly,
                  isCanvasZoomed: () => false,
                  callbacks: VibeIosTouchCallbacks(
                    onLongPressDragHaptic: () => events.add('haptic'),
                    onLeftDragStart: () => events.add('leftDown'),
                    onLeftDragEnd: () => events.add('leftUp'),
                  ),
                  child: const SizedBox.expand(),
                );
              },
            ),
            surfaceSize: const Size(393, 852),
          ),
        );
        await tester.pump();

        // 1. Hold 1 finger for 380ms -> enters long-press drag; flipping
        // isViewOnly mid-drag MUST immediately release left mouse button.
        final g1 = await tester.startGesture(
          const Offset(180, 300),
          pointer: 1,
          kind: PointerDeviceKind.touch,
        );
        await tester.pump(const Duration(milliseconds: 390));
        expect(events, ['haptic', 'leftDown']);

        setHostState(() => isViewOnly = true);
        await tester.pump();
        expect(events, ['haptic', 'leftDown', 'leftUp']);
        await g1.up();
        await tester.pump();
        expect(events, ['haptic', 'leftDown', 'leftUp']); // no double release

        // 2. Switching to peripheralPassthrough mid-drag MUST release left button.
        events.clear();
        setHostState(() => isViewOnly = false);
        await tester.pump();
        final g2 = await tester.startGesture(
          const Offset(180, 300),
          pointer: 2,
          kind: PointerDeviceKind.touch,
        );
        await tester.pump(const Duration(milliseconds: 390));
        expect(events, ['haptic', 'leftDown']);

        setHostState(
          () => effectiveMode = VibeIosEffectiveInputMode.peripheralPassthrough,
        );
        await tester.pump();
        expect(events, ['haptic', 'leftDown', 'leftUp']);
        await g2.up();
        await tester.pump();
      },
    );

    testWidgets(
      'IOS-17 P1-2: VibeIosTouchGestureRegion routes viewOnly, peripheralPassthrough & 3rd-finger interruptions to onTwoFingerScrollCancel',
      (tester) async {
        final events = <String>[];
        var isViewOnly = false;
        var effectiveMode = VibeIosEffectiveInputMode.trackpad;
        late StateSetter setHostState;

        await tester.pumpWidget(
          _wrapGlassApp(
            StatefulBuilder(
              builder: (context, setState) {
                setHostState = setState;
                return VibeIosTouchGestureRegion(
                  effectiveMode: effectiveMode,
                  isViewOnly: isViewOnly,
                  isCanvasZoomed: () => false,
                  callbacks: VibeIosTouchCallbacks(
                    onTwoFingerScrollStart: () => events.add('scrollStart'),
                    onTwoFingerScrollEnd: () => events.add('scrollEnd'),
                    onTwoFingerScrollCancel: () => events.add('scrollCancel'),
                  ),
                  child: const SizedBox.expand(),
                );
              },
            ),
            surfaceSize: const Size(393, 852),
          ),
        );
        await tester.pump();

        // 1. Flip viewOnly mid-scroll -> onTwoFingerScrollCancel (0 scrollEnd).
        final f1 = await tester.startGesture(
          const Offset(120, 300),
          pointer: 10,
          kind: PointerDeviceKind.touch,
        );
        final f2 = await tester.startGesture(
          const Offset(200, 300),
          pointer: 11,
          kind: PointerDeviceKind.touch,
        );
        await tester.pump(const Duration(milliseconds: 270));
        expect(events, ['scrollStart']);

        setHostState(() => isViewOnly = true);
        await tester.pump();
        expect(events, ['scrollStart', 'scrollCancel']);
        await f1.up();
        await f2.up();
        await tester.pump();
        expect(events, ['scrollStart', 'scrollCancel']);

        // 2. 3rd finger down mid-scroll -> onTwoFingerScrollCancel.
        events.clear();
        setHostState(() => isViewOnly = false);
        await tester.pump();
        final f3 = await tester.startGesture(
          const Offset(120, 300),
          pointer: 12,
          kind: PointerDeviceKind.touch,
        );
        final f4 = await tester.startGesture(
          const Offset(200, 300),
          pointer: 13,
          kind: PointerDeviceKind.touch,
        );
        await tester.pump(const Duration(milliseconds: 270));
        final f5 = await tester.startGesture(
          const Offset(260, 300),
          pointer: 14,
          kind: PointerDeviceKind.touch,
        );
        await tester.pump();
        expect(events, ['scrollStart', 'scrollCancel']);
        await f3.up();
        await f4.up();
        await f5.up();
        await tester.pump();

        // 3. peripheralPassthrough mid-scroll -> onTwoFingerScrollCancel.
        events.clear();
        final f6 = await tester.startGesture(
          const Offset(120, 300),
          pointer: 15,
          kind: PointerDeviceKind.touch,
        );
        final f7 = await tester.startGesture(
          const Offset(200, 300),
          pointer: 16,
          kind: PointerDeviceKind.touch,
        );
        await tester.pump(const Duration(milliseconds: 270));
        setHostState(
          () => effectiveMode = VibeIosEffectiveInputMode.peripheralPassthrough,
        );
        await tester.pump();
        expect(events, ['scrollStart', 'scrollCancel']);
        await f6.up();
        await f7.up();
        await tester.pump();
      },
    );

    test('VibeL10n bilingual gesture cheatsheet accurately reflects IOS-17 with zero internal jargon',
        () {
      const forbiddenTokens = <String>[
        'trackpad',
        'Hermite',
        '0.72',
        '260ms',
        '380ms',
        'Metal',
        'PRD',
      ];

      for (final locale in [VibeLocale.zhCn, VibeLocale.en]) {
        VibeL10n.setTestLocale(locale);
        final s = VibeL10n.current;
        final lines = <String>[
          s.iosActionGestureSingleFinger,
          s.iosActionGestureTwoFingerScroll,
          s.iosActionGesturePinchZoom,
          s.iosActionGestureHoldLeftDrag,
          s.iosActionGestureThreeFingerSwipe,
        ];
        for (final line in lines) {
          expect(line.trim(), isNotEmpty);
          for (final token in forbiddenTokens) {
            expect(
              line.toLowerCase().contains(token.toLowerCase()),
              isFalse,
              reason: 'Forbidden internal token "$token" leaked in "$line"',
            );
          }
        }
        if (locale == VibeLocale.zhCn) {
          expect(s.iosActionGestureSingleFinger, contains('长按'));
          expect(s.iosActionGestureTwoFingerScroll, contains('双指长按'));
          expect(s.iosActionGestureTwoFingerScroll, contains('右键'));
          expect(s.iosActionGesturePinchZoom, contains('双指捏合'));
        } else {
          expect(s.iosActionGestureSingleFinger.toLowerCase(), contains('hold'));
          expect(
            s.iosActionGestureTwoFingerScroll.toLowerCase(),
            contains('2-finger hold'),
          );
          expect(
            s.iosActionGestureTwoFingerScroll.toLowerCase(),
            contains('right-click'),
          );
          expect(
            s.iosActionGesturePinchZoom.toLowerCase(),
            contains('pinch'),
          );
        }
      }
    });
  });
}
