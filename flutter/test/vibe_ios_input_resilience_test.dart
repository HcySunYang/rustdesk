import 'dart:io';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_hbb/common.dart';
import 'package:flutter_hbb/common/vibe_glass/vibe_glass_theme.dart';
import 'package:flutter_hbb/common/vibe_l10n/vibe_l10n.dart';
import 'package:flutter_hbb/mobile/pages/vibe_ios_remote_page.dart';
import 'package:flutter_hbb/mobile/widgets/vibe_ios_floating_mouse_overlay.dart';
import 'package:flutter_hbb/mobile/widgets/vibe_ios_touch_controller.dart';
import 'package:flutter_hbb/models/model.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:uuid/uuid.dart';

class _FakeCanvasModel extends Fake implements CanvasModel {
  @override
  void resetOffset() {}
}

class _FakeFFI extends Fake implements FFI {
  _FakeFFI() {
    canvasModel = _FakeCanvasModel();
    cursorModel = CursorModel(WeakReference(this));
  }

  @override
  final SessionID sessionId = const Uuid().v4obj();

  @override
  late final CanvasModel canvasModel;

  @override
  late final CursorModel cursorModel;
}

Widget _wrapViewportApp(
  Widget child, {
  Size size = const Size(393, 852),
}) {
  return MaterialApp(
    theme: ThemeData(
      brightness: Brightness.dark,
      extensions: const [VibeGlassTheme.dark],
    ),
    home: MediaQuery(
      data: MediaQueryData(size: size),
      child: Scaffold(body: child),
    ),
  );
}

Future<void> _setViewport(WidgetTester tester, Size size) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(() {
    tester.view.resetPhysicalSize();
    tester.view.resetDevicePixelRatio();
  });
}

File _resolveRemotePageFile() {
  final direct = File('lib/mobile/pages/vibe_ios_remote_page.dart');
  if (direct.existsSync()) return direct;
  final nested = File('flutter/lib/mobile/pages/vibe_ios_remote_page.dart');
  if (nested.existsSync()) return nested;
  throw StateError('Unable to locate vibe_ios_remote_page.dart');
}

void main() {
  tearDown(() {
    VibeL10n.setTestLocale(null);
  });

  group('IR-2: VibeIosTouchGestureRegion external reset signal', () {
    testWidgets(
      'resetListenable synchronously cancels stale multi-touch pointers & pending timers without frame pump',
      (tester) async {
        await _setViewport(tester, const Size(393, 852));

        final resetSignal = ValueNotifier<int>(0);
        addTearDown(resetSignal.dispose);

        final events = <String>[];
        await tester.pumpWidget(
          _wrapViewportApp(
            VibeIosTouchGestureRegion(
              effectiveMode: VibeIosEffectiveInputMode.trackpad,
              isViewOnly: false,
              isCanvasZoomed: () => false,
              resetListenable: resetSignal,
              callbacks: VibeIosTouchCallbacks(
                onLeftClick: () => events.add('leftClick'),
                onLeftDragStart: () => events.add('leftDragStart'),
                onLeftDragEnd: () => events.add('leftDragEnd'),
                onTwoFingerScrollStart: () => events.add('scrollStart'),
                onTwoFingerScrollCancel: () => events.add('scrollCancel'),
                onTwoFingerScrollEnd: () => events.add('scrollEnd'),
              ),
              child: const SizedBox.expand(),
            ),
          ),
        );
        await tester.pump();

        // Start 2 fingers (arms 260ms two-finger scroll timer) and simulate OS
        // dropping PointerCancelEvent when app backgrounds / switches display.
        final stale1 = await tester.startGesture(
          const Offset(120, 300),
          pointer: 10,
          kind: PointerDeviceKind.touch,
        );
        final stale2 = await tester.startGesture(
          const Offset(220, 300),
          pointer: 11,
          kind: PointerDeviceKind.touch,
        );
        await tester.pump(const Duration(milliseconds: 100));

        // Synchronously fire external reset signal WITHOUT pumping a frame first.
        resetSignal.value++;

        // Advancing past both 260ms and 380ms timers must NOT fire scroll or drag.
        await tester.pump(const Duration(milliseconds: 400));
        expect(events, isEmpty);

        // Fresh single-finger tap must work cleanly (stale pointers were cleared).
        final fresh = await tester.startGesture(
          const Offset(180, 320),
          pointer: 20,
          kind: PointerDeviceKind.touch,
        );
        await fresh.up(timeStamp: const Duration(milliseconds: 40));
        await tester.pump();
        expect(events, ['leftClick']);

        // Late up/cancel on stale pointers must be ignored safely.
        await stale1.up(timeStamp: const Duration(milliseconds: 100));
        await stale2.up(timeStamp: const Duration(milliseconds: 110));
        await tester.pump();
        expect(events, ['leftClick']);
      },
    );

    testWidgets(
      'resetListenable and resetRevision release active long-press drag and two-finger scroll once',
      (tester) async {
        await _setViewport(tester, const Size(393, 852));

        final resetSignal = ValueNotifier<int>(0);
        addTearDown(resetSignal.dispose);

        final events = <String>[];
        var resetRevision = 0;
        late StateSetter setHostState;

        await tester.pumpWidget(
          _wrapViewportApp(
            StatefulBuilder(
              builder: (context, setState) {
                setHostState = setState;
                return VibeIosTouchGestureRegion(
                  effectiveMode: VibeIosEffectiveInputMode.trackpad,
                  isViewOnly: false,
                  isCanvasZoomed: () => false,
                  resetRevision: resetRevision,
                  resetListenable: resetSignal,
                  callbacks: VibeIosTouchCallbacks(
                    onLeftDragStart: () => events.add('leftDragStart'),
                    onLeftDragEnd: () => events.add('leftDragEnd'),
                    onTwoFingerScrollStart: () => events.add('scrollStart'),
                    onTwoFingerScrollEnd: () => events.add('scrollEnd'),
                    onTwoFingerScrollCancel: () => events.add('scrollCancel'),
                  ),
                  child: const SizedBox.expand(),
                );
              },
            ),
          ),
        );
        await tester.pump();

        // 1. Long-press drag -> resetListenable releases left drag synchronously once.
        final dragPointer = await tester.startGesture(
          const Offset(180, 300),
          pointer: 31,
          kind: PointerDeviceKind.touch,
        );
        await tester.pump(const Duration(milliseconds: 390));
        expect(events, ['leftDragStart']);

        resetSignal.value++;
        expect(events, ['leftDragStart', 'leftDragEnd']);

        // Second reset and late pointer up must NOT emit duplicate leftDragEnd.
        resetSignal.value++;
        await dragPointer.up();
        await tester.pump();
        expect(events, ['leftDragStart', 'leftDragEnd']);

        // 2. Two-finger scroll -> resetRevision emits scrollCancel (not scrollEnd) once.
        events.clear();
        final s1 = await tester.startGesture(
          const Offset(120, 300),
          pointer: 32,
          kind: PointerDeviceKind.touch,
        );
        final s2 = await tester.startGesture(
          const Offset(210, 300),
          pointer: 33,
          kind: PointerDeviceKind.touch,
        );
        await tester.pump(const Duration(milliseconds: 270));
        expect(events, ['scrollStart']);

        setHostState(() => resetRevision++);
        await tester.pump();
        expect(events, ['scrollStart', 'scrollCancel']);

        await s1.up();
        await s2.up();
        await tester.pump();
        expect(events, ['scrollStart', 'scrollCancel']);
      },
    );
  });

  group('IR-2: VibeIosFloatingMouseOverlay external reset signal', () {
    testWidgets(
      'resetListenable releases held Left/Right/Middle & active scroll rail while visible stays true and unlocks future presses',
      (tester) async {
        VibeL10n.setTestLocale(VibeLocale.zhCn);
        await _setViewport(tester, const Size(393, 852));

        final resetSignal = ValueNotifier<int>(0);
        addTearDown(resetSignal.dispose);

        var leftDown = 0;
        var leftUp = 0;
        var rightDown = 0;
        var rightUp = 0;
        var middleDown = 0;
        var middleUp = 0;
        var scrollStarts = 0;
        var scrollEnds = 0;
        var scrollCancels = 0;

        await tester.pumpWidget(
          _wrapViewportApp(
            VibeIosFloatingMouseOverlay(
              visible: true,
              reservedBottomHeight: 54,
              resetListenable: resetSignal,
              onLeftDown: () => leftDown++,
              onLeftUp: () => leftUp++,
              onRightDown: () => rightDown++,
              onRightUp: () => rightUp++,
              onMiddleDown: () => middleDown++,
              onMiddleUp: () => middleUp++,
              onScrollStart: () => scrollStarts++,
              onScrollUpdate: (_, __) {},
              onScrollEnd: () => scrollEnds++,
              onScrollCancel: () => scrollCancels++,
              onScrollStep: (_) {},
            ),
          ),
        );
        await tester.pump();

        final leftCenter = tester.getCenter(
          find.byKey(VibeIosFloatingMouseOverlay.leftButtonKey),
        );
        final rightCenter = tester.getCenter(
          find.byKey(VibeIosFloatingMouseOverlay.rightButtonKey),
        );
        final middleCenter = tester.getCenter(
          find.byKey(VibeIosFloatingMouseOverlay.middleButtonKey),
        );
        final railCenter = tester.getCenter(
          find.byKey(VibeIosFloatingMouseOverlay.scrollRailKey),
        );

        // Hold Left + Right + Middle + actively drag Scroll rail.
        final pLeft = await tester.startGesture(
          leftCenter,
          pointer: 101,
          kind: PointerDeviceKind.touch,
        );
        final pRight = await tester.startGesture(
          rightCenter,
          pointer: 102,
          kind: PointerDeviceKind.touch,
        );
        final pMiddle = await tester.startGesture(
          middleCenter,
          pointer: 103,
          kind: PointerDeviceKind.touch,
        );
        final pScroll = await tester.startGesture(
          railCenter,
          pointer: 104,
          kind: PointerDeviceKind.touch,
        );
        await pScroll.moveBy(
          const Offset(0, 16),
          timeStamp: const Duration(milliseconds: 16),
        );
        await tester.pump();

        expect(leftDown, 1);
        expect(rightDown, 1);
        expect(middleDown, 1);
        expect(scrollStarts, 1);
        expect(leftUp, 0);
        expect(rightUp, 0);
        expect(middleUp, 0);
        expect(scrollCancels, 0);

        // Simulate app background / reconnect: visible remains TRUE, resetSignal fires.
        resetSignal.value++;

        // Synchronous release MUST happen immediately before any frame pump.
        expect(leftUp, 1);
        expect(rightUp, 1);
        expect(middleUp, 1);
        expect(scrollCancels, 1);
        expect(scrollEnds, 0);

        await tester.pump();

        // Repeated reset (e.g. inactive -> paused) is strictly idempotent.
        resetSignal.value++;
        expect(leftUp, 1);
        expect(rightUp, 1);
        expect(middleUp, 1);
        expect(scrollCancels, 1);

        // Even WITHOUT PointerCancel/PointerUp on pointers 101..104, new pointers
        // after returning to foreground must NOT be locked out by stale pointerIds.
        final pLeft2 = await tester.startGesture(
          leftCenter,
          pointer: 201,
          kind: PointerDeviceKind.touch,
        );
        final pRight2 = await tester.startGesture(
          rightCenter,
          pointer: 202,
          kind: PointerDeviceKind.touch,
        );
        final pMiddle2 = await tester.startGesture(
          middleCenter,
          pointer: 203,
          kind: PointerDeviceKind.touch,
        );
        final pScroll2 = await tester.startGesture(
          railCenter,
          pointer: 204,
          kind: PointerDeviceKind.touch,
        );
        await pScroll2.moveBy(
          const Offset(0, -14),
          timeStamp: const Duration(milliseconds: 32),
        );
        await tester.pump();

        expect(leftDown, 2);
        expect(rightDown, 2);
        expect(middleDown, 2);
        expect(scrollStarts, 2);

        // Late cancel/up on old pointers must NOT disturb new held controls.
        await pLeft.cancel();
        await pRight.cancel();
        await pMiddle.cancel();
        await pScroll.cancel();
        await tester.pump();
        expect(leftUp, 1);
        expect(rightUp, 1);
        expect(middleUp, 1);
        expect(scrollCancels, 1);

        // Normal lift of new pointers completes cleanly.
        await pLeft2.up();
        await pRight2.up();
        await pMiddle2.up();
        await pScroll2.up();
        await tester.pump();
        expect(leftUp, 2);
        expect(rightUp, 2);
        expect(middleUp, 2);
        expect(scrollEnds, 1);
        expect(scrollCancels, 1);
      },
    );

    testWidgets(
      'resetListenable clears pre-drag scroll pointerId without spurious scrollCancel',
      (tester) async {
        await _setViewport(tester, const Size(393, 852));

        final resetSignal = ValueNotifier<int>(0);
        addTearDown(resetSignal.dispose);

        var scrollStarts = 0;
        var scrollCancels = 0;
        var scrollEnds = 0;

        await tester.pumpWidget(
          _wrapViewportApp(
            VibeIosFloatingMouseOverlay(
              visible: true,
              reservedBottomHeight: 54,
              resetListenable: resetSignal,
              onLeftDown: () {},
              onLeftUp: () {},
              onRightDown: () {},
              onRightUp: () {},
              onMiddleDown: () {},
              onMiddleUp: () {},
              onScrollStart: () => scrollStarts++,
              onScrollUpdate: (_, __) {},
              onScrollEnd: () => scrollEnds++,
              onScrollCancel: () => scrollCancels++,
              onScrollStep: (_) {},
            ),
          ),
        );
        await tester.pump();

        final railCenter = tester.getCenter(
          find.byKey(VibeIosFloatingMouseOverlay.scrollRailKey),
        );

        // Touch down on scroll rail without exceeding 4pt drag slop.
        await tester.startGesture(
          railCenter,
          pointer: 301,
          kind: PointerDeviceKind.touch,
        );
        await tester.pump();
        expect(scrollStarts, 0);

        // Background reset clears _scrollPointerId without emitting scrollCancel.
        resetSignal.value++;
        await tester.pump();
        expect(scrollCancels, 0);
        expect(scrollEnds, 0);

        // New pointer can immediately drag scroll rail without being locked out.
        final p2 = await tester.startGesture(
          railCenter,
          pointer: 302,
          kind: PointerDeviceKind.touch,
        );
        await p2.moveBy(
          const Offset(0, 12),
          timeStamp: const Duration(milliseconds: 16),
        );
        await p2.up();
        await tester.pump();
        expect(scrollStarts, 1);
        expect(scrollEnds, 1);
      },
    );

    testWidgets(
      'resetRevision increment and swapped resetListenable release held controls without leaks',
      (tester) async {
        await _setViewport(tester, const Size(393, 852));

        final signalA = ValueNotifier<int>(0);
        final signalB = ValueNotifier<int>(0);
        addTearDown(signalA.dispose);
        addTearDown(signalB.dispose);

        var activeSignal = signalA;
        var resetRevision = 0;
        var leftDown = 0;
        var leftUp = 0;
        late StateSetter setHostState;

        await tester.pumpWidget(
          _wrapViewportApp(
            StatefulBuilder(
              builder: (context, setState) {
                setHostState = setState;
                return VibeIosFloatingMouseOverlay(
                  visible: true,
                  reservedBottomHeight: 54,
                  resetRevision: resetRevision,
                  resetListenable: activeSignal,
                  onLeftDown: () => leftDown++,
                  onLeftUp: () => leftUp++,
                  onRightDown: () {},
                  onRightUp: () {},
                  onMiddleDown: () {},
                  onMiddleUp: () {},
                  onScrollStart: () {},
                  onScrollUpdate: (_, __) {},
                  onScrollEnd: () {},
                  onScrollStep: (_) {},
                );
              },
            ),
          ),
        );
        await tester.pump();

        final leftCenter = tester.getCenter(
          find.byKey(VibeIosFloatingMouseOverlay.leftButtonKey),
        );

        // 1. resetRevision releases held Left button and unlocks future presses.
        await tester.startGesture(
          leftCenter,
          pointer: 350,
          kind: PointerDeviceKind.touch,
        );
        await tester.pump();
        expect(leftDown, 1);
        expect(leftUp, 0);

        setHostState(() => resetRevision++);
        await tester.pump();
        expect(leftUp, 1);

        // 2. Swapping resetListenable detaches signalA and attaches signalB.
        setHostState(() => activeSignal = signalB);
        await tester.pump();

        await tester.startGesture(
          leftCenter,
          pointer: 351,
          kind: PointerDeviceKind.touch,
        );
        await tester.pump();
        expect(leftDown, 2);

        signalA.value++;
        expect(leftUp, 1, reason: 'Detached signalA must no longer trigger reset');

        signalB.value++;
        expect(leftUp, 2, reason: 'Attached signalB must release held Left button');
      },
    );
  });

  group(
    'IR-2: Lifecycle / reconnect coordination & floating Left dedup invariant',
    () {
      test('shouldResetVibeIosInputForLifecycle covers all non-resumed states',
          () {
        expect(
          shouldResetVibeIosInputForLifecycle(AppLifecycleState.inactive),
          isTrue,
        );
        expect(
          shouldResetVibeIosInputForLifecycle(AppLifecycleState.paused),
          isTrue,
        );
        expect(
          shouldResetVibeIosInputForLifecycle(AppLifecycleState.hidden),
          isTrue,
        );
        expect(
          shouldResetVibeIosInputForLifecycle(AppLifecycleState.detached),
          isTrue,
        );
        expect(
          shouldResetVibeIosInputForLifecycle(AppLifecycleState.resumed),
          isFalse,
        );
      });

      testWidgets(
        'floating Left hold + lifecycle/reconnect reset emits EXACTLY one MouseUp (never duplicated with _releaseActiveTouchDrags)',
        (tester) async {
          await _setViewport(tester, const Size(393, 852));

          final coordinator = VibeIosRemoteInputResetCoordinator();
          addTearDown(coordinator.dispose);

          final sentEvents = <String>[];
          var overlayVisible = true;
          late StateSetter setHostState;

          void releaseActiveTouchDrags({required bool sendUp}) {
            coordinator.releaseResidualLeftButtons(
              sendUp: sendUp,
              sendLeftUp: () => sentEvents.add('leftUp'),
            );
          }

          await tester.pumpWidget(
            _wrapViewportApp(
              StatefulBuilder(
                builder: (context, setState) {
                  setHostState = setState;
                  return Stack(
                    fit: StackFit.expand,
                    children: [
                      VibeIosTouchGestureRegion(
                        effectiveMode: VibeIosEffectiveInputMode.trackpad,
                        isViewOnly: false,
                        isCanvasZoomed: () => false,
                        resetListenable: coordinator.touchResetSignal,
                        callbacks: VibeIosTouchCallbacks(
                          onLeftDragStart: () =>
                              coordinator.handleTouchLeftDragStart(
                            () => sentEvents.add('leftDown'),
                          ),
                          onLeftDragEnd: () =>
                              coordinator.handleTouchLeftDragEnd(
                            sendLeftUp: () => sentEvents.add('leftUp'),
                          ),
                        ),
                        child: const SizedBox.expand(),
                      ),
                      VibeIosFloatingMouseOverlay(
                        visible: overlayVisible,
                        reservedBottomHeight: 54,
                        resetListenable: coordinator.floatingMouseResetSignal,
                        onLeftDown: () => coordinator.handleFloatingLeftDown(
                          () => sentEvents.add('leftDown'),
                        ),
                        onLeftUp: () => coordinator.handleFloatingLeftUp(
                          sendLeftUp: () => sentEvents.add('leftUp'),
                        ),
                        onRightDown: () => sentEvents.add('rightDown'),
                        onRightUp: () => sentEvents.add('rightUp'),
                        onMiddleDown: () => sentEvents.add('middleDown'),
                        onMiddleUp: () => sentEvents.add('middleUp'),
                        onScrollStart: () => sentEvents.add('scrollStart'),
                        onScrollUpdate: (_, __) {},
                        onScrollEnd: () => sentEvents.add('scrollEnd'),
                        onScrollCancel: () => sentEvents.add('scrollCancel'),
                        onScrollStep: (_) {},
                      ),
                    ],
                  );
                },
              ),
            ),
          );
          await tester.pump();

          final leftCenter = tester.getCenter(
            find.byKey(VibeIosFloatingMouseOverlay.leftButtonKey),
          );
          final rightCenter = tester.getCenter(
            find.byKey(VibeIosFloatingMouseOverlay.rightButtonKey),
          );

          // Hold floating Left + Right while moving cursor on canvas with another finger.
          final pLeft = await tester.startGesture(
            leftCenter,
            pointer: 401,
            kind: PointerDeviceKind.touch,
          );
          final pRight = await tester.startGesture(
            rightCenter,
            pointer: 402,
            kind: PointerDeviceKind.touch,
          );
          final pCanvas = await tester.startGesture(
            const Offset(180, 260),
            pointer: 403,
            kind: PointerDeviceKind.touch,
          );
          await pCanvas.moveBy(
            const Offset(24, 10),
            timeStamp: const Duration(milliseconds: 16),
          );
          await tester.pump();

          expect(coordinator.isFloatingLeftButtonDown, isTrue);
          expect(sentEvents, ['leftDown', 'rightDown']);

          // Simulate inactive -> paused lifecycle sequence or reconnect activation.
          for (final _ in const [
            AppLifecycleState.inactive,
            AppLifecycleState.paused,
          ]) {
            coordinator.resetForLifecycleOrReconnect(
              sendUp: true,
              endResidualScroll: (_) {},
              releaseResidualDrags: (sendUp) =>
                  releaseActiveTouchDrags(sendUp: sendUp),
            );
          }

          expect(coordinator.isFloatingLeftButtonDown, isFalse);
          expect(
            sentEvents.where((e) => e == 'leftUp').length,
            1,
            reason:
                'Floating Left button must emit exactly ONE MouseUp across overlay reset and _releaseActiveTouchDrags',
          );
          expect(
            sentEvents.where((e) => e == 'rightUp').length,
            1,
          );

          // Hiding overlay or late cancels afterwards must still keep leftUp == 1.
          setHostState(() => overlayVisible = false);
          await tester.pump();
          await pLeft.cancel();
          await pRight.cancel();
          await pCanvas.cancel();
          await tester.pump();
          expect(sentEvents.where((e) => e == 'leftUp').length, 1);
          expect(sentEvents.where((e) => e == 'rightUp').length, 1);

          // Reverse-order guard: even if residual drag release runs BEFORE overlay
          // visibility flip/dispose, handleFloatingLeftUp still prevents a 2nd up.
          sentEvents.clear();
          setHostState(() => overlayVisible = true);
          await tester.pump();
          await tester.startGesture(
            leftCenter,
            pointer: 404,
            kind: PointerDeviceKind.touch,
          );
          await tester.pump();
          expect(sentEvents, ['leftDown']);

          releaseActiveTouchDrags(sendUp: true);
          expect(sentEvents, ['leftDown', 'leftUp']);

          setHostState(() => overlayVisible = false);
          await tester.pump();
          expect(
            sentEvents,
            ['leftDown', 'leftUp'],
            reason:
                'Overlay hide after residual release must not emit a duplicate MouseUp',
          );
        },
      );

      test(
        'VibeIosRemotePage wires external reset signals to lifecycle, reconnect, and display switch',
        () {
          final source = _resolveRemotePageFile().readAsStringSync();
          expect(
            source,
            contains('resetListenable: _inputResetCoordinator.touchResetSignal'),
          );
          expect(
            source,
            contains(
              'resetListenable: _inputResetCoordinator.floatingMouseResetSignal',
            ),
          );
          expect(
            source,
            contains('_inputResetCoordinator.resetTouchGestureRegion()'),
          );
          expect(
            source,
            contains('shouldResetVibeIosInputForLifecycle(state)'),
          );
          expect(
            source,
            contains('_resetRemoteInputForLifecycleOrReconnect(sendUp: true)'),
          );
        },
      );
    },
  );

  group('IR-2: CursorModel.clear() full coordinate & display origin reset', () {
    test('clear() resets _x, _y, _displayOriginX, and _displayOriginY',
        () async {
      final ffi = _FakeFFI();
      final cursor = ffi.cursorModel;

      cursor.updateDisplayOrigin(1920, 1080, updateCursorPos: false);
      await cursor.updateCursorPosition(
        {'x': '2500', 'y': '1400'},
        'peer-ir2',
      );

      expect(cursor.offset, const Offset(2500, 1400));
      expect(cursor.x, 580);
      expect(cursor.y, 320);

      cursor.clear();

      expect(
        cursor.offset,
        const Offset(-10000, -10000),
        reason: 'CursorModel.clear() must reset both _x and _y to -10000',
      );
      expect(
        cursor.x,
        -10000,
        reason: 'CursorModel.clear() must reset _displayOriginX to 0',
      );
      expect(
        cursor.y,
        -10000,
        reason: 'CursorModel.clear() must reset _displayOriginY to 0',
      );
    });
  });
}
