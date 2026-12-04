import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_hbb/common.dart' show isMacOS;
import 'package:flutter_hbb/common/vibe_control_center_state.dart';
import 'package:flutter_hbb/common/vibe_display_utils.dart';
import 'package:flutter_hbb/common/vibe_glass/vibe_glass_theme.dart';
import 'package:flutter_hbb/consts.dart';
import 'package:flutter_hbb/desktop/widgets/vibe_pip_overlay.dart';
import 'package:flutter_hbb/models/model.dart';
import 'package:flutter_hbb/models/state_model.dart';
import 'package:flutter_test/flutter_test.dart' hide isMacOS;
import 'package:uuid/uuid.dart';

final _testSessionId = UuidValue('00000000-0000-4000-8000-000000000012');

class _FakeFFI implements FFI {
  _FakeFFI();

  @override
  ConnType connType = ConnType.defaultConn;

  @override
  UuidValue get sessionId => _testSessionId;

  @override
  late final FfiModel ffiModel = FfiModel(WeakReference(this));

  @override
  late final CanvasModel canvasModel = CanvasModel(WeakReference(this));

  @override
  late final QualityMonitorModel qualityMonitorModel =
      QualityMonitorModel(WeakReference(this));

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakePipWindowAdapter implements VibePipWindowAdapter {
  bool fullScreen = false;
  bool enterPipResult = true;
  bool exitPipResult = true;
  bool autoCompleteFullScreenExit = true;
  Rect? windowFrame;
  Completer<bool>? enterPipCompleter;

  final List<String> calls = <String>[];
  final List<Map<String, double?>> enterArgs = <Map<String, double?>>[];
  bool pipGlobalState = false;

  @override
  Future<bool> isFullScreen() async => fullScreen;

  @override
  Future<void> setFullScreen(bool value) async {
    calls.add('setFullScreen:$value');
    if (!value && autoCompleteFullScreenExit) {
      fullScreen = false;
    } else if (value) {
      fullScreen = true;
    }
  }

  @override
  Future<bool> enterPip({
    required double width,
    required double height,
    required double aspectRatio,
    double? x,
    double? y,
  }) async {
    calls.add('enterPip');
    enterArgs.add({
      'width': width,
      'height': height,
      'aspectRatio': aspectRatio,
      'x': x,
      'y': y,
    });
    if (enterPipCompleter != null) {
      return enterPipCompleter!.future;
    }
    return enterPipResult;
  }

  @override
  Future<bool> exitPip() async {
    calls.add('exitPip');
    return exitPipResult;
  }

  @override
  Future<Rect?> getWindowFrame() async => windowFrame;

  @override
  void setPipGlobalState(bool active) {
    pipGlobalState = active;
    calls.add('setPipGlobalState:$active');
  }
}

Widget _wrapPip({
  required Widget child,
  VibeGlassTheme glass = VibeGlassTheme.dark,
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
  group('VibePipController · state machine, fullscreen transition & rollback', () {
    test('enters and exits PiP cleanly from windowed mode and remembers moved PiP frame', () async {
      final adapter = _FakePipWindowAdapter();
      final controller = VibePipController(
        adapter: adapter,
        postFullScreenSettleDelay: Duration.zero,
      );
      addTearDown(controller.dispose);

      expect(controller.isActive, isFalse);

      final entered = await controller.enter(aspectRatio: 16 / 10);
      expect(entered, isTrue);
      expect(controller.isActive, isTrue);
      expect(controller.restoreFullscreenOnExit, isFalse);
      expect(adapter.pipGlobalState, isTrue);
      expect(adapter.calls, ['enterPip', 'setPipGlobalState:true']);

      // Simulate user dragging/resizing PiP window before exiting
      adapter.windowFrame = const Rect.fromLTWH(920, 64, 480, 300);
      final exited = await controller.exit();
      expect(exited, isTrue);
      expect(controller.isActive, isFalse);
      expect(adapter.pipGlobalState, isFalse);
      expect(controller.rememberedPipFrame, const Rect.fromLTWH(920, 64, 480, 300));

      // Re-entering PiP reuses remembered position & dimensions
      final reentered = await controller.enter(aspectRatio: 16 / 10);
      expect(reentered, isTrue);
      expect(adapter.enterArgs.last['x'], 920);
      expect(adapter.enterArgs.last['y'], 64);
      expect(adapter.enterArgs.last['width'], 480);
      expect(adapter.enterArgs.last['height'], 300);
    });

    test('exits native fullscreen before entering PiP and restores fullscreen on exit', () async {
      final adapter = _FakePipWindowAdapter()
        ..fullScreen = true
        ..autoCompleteFullScreenExit = false;
      final controller = VibePipController(
        adapter: adapter,
        fullScreenExitTimeout: const Duration(milliseconds: 500),
        fullScreenPollInterval: const Duration(milliseconds: 10),
        postFullScreenSettleDelay: Duration.zero,
      );
      addTearDown(controller.dispose);

      // Start entering PiP while fullscreen; simulate delayed macOS exit notification
      final enterFuture = controller.enter(aspectRatio: 16 / 9);
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(controller.isTransitioning, isTrue);
      expect(adapter.calls, ['setFullScreen:false']);

      // Native fullscreen leave callback fires
      adapter.fullScreen = false;
      controller.notifyFullScreenChanged(false);

      expect(await enterFuture, isTrue);
      expect(controller.isActive, isTrue);
      expect(controller.restoreFullscreenOnExit, isTrue);
      expect(
        adapter.calls,
        ['setFullScreen:false', 'enterPip', 'setPipGlobalState:true'],
      );

      // Exiting PiP restores window first, then restores fullscreen
      expect(await controller.exit(), isTrue);
      expect(controller.isActive, isFalse);
      expect(controller.restoreFullscreenOnExit, isFalse);
      expect(adapter.fullScreen, isTrue);
      expect(
        adapter.calls,
        [
          'setFullScreen:false',
          'enterPip',
          'setPipGlobalState:true',
          'exitPip',
          'setPipGlobalState:false',
          'setFullScreen:true',
        ],
      );
    });

    test('blocks re-entrant transitions while a transition is already in flight', () async {
      final pending = Completer<bool>();
      final adapter = _FakePipWindowAdapter()..enterPipCompleter = pending;
      final controller = VibePipController(
        adapter: adapter,
        postFullScreenSettleDelay: Duration.zero,
      );
      addTearDown(controller.dispose);

      final first = controller.enter();
      await Future<void>.delayed(Duration.zero);
      expect(controller.isTransitioning, isTrue);

      // Re-entrant call rejected immediately without invoking native enterPip twice
      final second = await controller.toggle();
      expect(second, isFalse);
      expect(adapter.enterArgs.length, 1);

      pending.complete(true);
      expect(await first, isTrue);
      expect(controller.isActive, isTrue);
    });

    test('rolls back cleanly when native enterPip fails or fullscreen exit times out', () async {
      // Case A: enterPip returns false after leaving fullscreen -> restores fullscreen
      final adapterA = _FakePipWindowAdapter()
        ..fullScreen = true
        ..enterPipResult = false;
      final controllerA = VibePipController(
        adapter: adapterA,
        postFullScreenSettleDelay: Duration.zero,
      );
      addTearDown(controllerA.dispose);

      expect(await controllerA.enter(), isFalse);
      expect(controllerA.isActive, isFalse);
      expect(adapterA.pipGlobalState, isFalse);
      expect(adapterA.fullScreen, isTrue);
      expect(adapterA.calls, [
        'setFullScreen:false',
        'enterPip',
        'setFullScreen:true',
      ]);

      // Case B: fullscreen refuses to exit before timeout -> aborts without calling enterPip
      final adapterB = _FakePipWindowAdapter()
        ..fullScreen = true
        ..autoCompleteFullScreenExit = false;
      final controllerB = VibePipController(
        adapter: adapterB,
        fullScreenExitTimeout: const Duration(milliseconds: 40),
        fullScreenPollInterval: const Duration(milliseconds: 10),
        postFullScreenSettleDelay: Duration.zero,
      );
      addTearDown(controllerB.dispose);

      expect(await controllerB.enter(), isFalse);
      expect(controllerB.isActive, isFalse);
      expect(adapterB.calls, ['setFullScreen:false']);
    });

    test('shares window-scoped singleton across tabs so Tab B can exit PiP entered by Tab A', () async {
      final adapter = _FakePipWindowAdapter();
      final shared = VibePipController(
        adapter: adapter,
        postFullScreenSettleDelay: Duration.zero,
      );
      VibePipController.setWindowInstanceForTest(shared);
      stateGlobal.setVibePipMode(false);
      addTearDown(() {
        VibePipController.setWindowInstanceForTest(null);
        stateGlobal.setVibePipMode(false);
        shared.dispose();
      });

      final tabAController = VibePipController.windowInstance;
      final tabBController = VibePipController.windowInstance;
      expect(identical(tabAController, tabBController), isTrue);

      // Tab A enters PiP
      expect(await tabAController.enter(aspectRatio: 16 / 10), isTrue);
      expect(tabBController.isActive, isTrue);
      expect(adapter.pipGlobalState, isTrue);

      // Tab B exits PiP (must NOT no-op)
      expect(await tabBController.exit(), isTrue);
      expect(tabAController.isActive, isFalse);
      expect(tabBController.isActive, isFalse);
      expect(adapter.pipGlobalState, isFalse);
      expect(adapter.calls, [
        'enterPip',
        'setPipGlobalState:true',
        'exitPip',
        'setPipGlobalState:false',
      ]);
    });

    test('exit(restoreFullscreen: false) leaves PiP without re-entering fullscreen when a new connection arrives', () async {
      final adapter = _FakePipWindowAdapter()..fullScreen = true;
      final shared = VibePipController(
        adapter: adapter,
        postFullScreenSettleDelay: Duration.zero,
      );
      VibePipController.setWindowInstanceForTest(shared);
      addTearDown(() {
        VibePipController.setWindowInstanceForTest(null);
        shared.dispose();
      });

      // Enter PiP while previously fullscreen
      expect(await VibePipController.windowInstance.enter(), isTrue);
      expect(shared.isActive, isTrue);
      expect(shared.restoreFullscreenOnExit, isTrue);
      expect(adapter.fullScreen, isFalse);

      // New connection arrives in the same window -> exits PiP with restoreFullscreen: false
      expect(
        await VibePipController.windowInstance.exit(
          restoreFullscreen: false,
          force: true,
        ),
        isTrue,
      );
      expect(shared.isActive, isFalse);
      expect(shared.restoreFullscreenOnExit, isFalse);
      expect(adapter.pipGlobalState, isFalse);
      expect(adapter.fullScreen, isFalse);
      expect(adapter.calls, [
        'setFullScreen:false',
        'enterPip',
        'setPipGlobalState:true',
        'exitPip',
        'setPipGlobalState:false',
      ]);
    });
  });

  group('VibePipHeaderBar & VibePipCanvasOverlay · M04 rendering & interactions', () {
    testWidgets('renders 30px header with zero BackdropFilter, display stepper, privacy shield, live metrics, and restore triggers', (tester) async {
      tester.view.physicalSize = const Size(460, 288);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final fakeFfi = _FakeFFI();
      fakeFfi.qualityMonitorModel.updateQualityStatus({
        'fps': '{"0": 60}',
        'delay': '38',
        'delay_ms': 38,
      });

      final switchedDisplays = <int>[];
      var dragStarts = 0;
      var restores = 0;

      await tester.pumpWidget(
        _wrapPip(
          child: Column(
            children: [
              VibePipHeaderBar(
                peerTitle: '公司 MacBook Pro',
                displayCount: 2,
                currentDisplay: 0,
                privacyModeActive: true,
                qualityMonitorModel: fakeFfi.qualityMonitorModel,
                restoreHotkeyHint: '⌥ G',
                onSwitchDisplay: switchedDisplays.add,
                onStartWindowDrag: () => dragStarts++,
                onRestoreWindow: () => restores++,
              ),
              Expanded(
                child: Stack(
                  children: [
                    const SizedBox.expand(),
                    VibePipCanvasOverlay(
                      restoreHotkeyHint: '⌥ G',
                      onRestoreWindow: () => restores++,
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      );

      // Performance iron law: zero BackdropFilter in PiP header or overlay
      expect(find.byType(BackdropFilter), findsNothing);

      final headerBox =
          tester.renderObject<RenderBox>(find.byKey(VibePipHeaderBar.headerKey));
      expect(headerBox.size.height, kVibePipHeaderHeight);

      expect(find.text('公司 MacBook Pro'), findsOneWidget);
      expect(find.byKey(VibePipHeaderBar.privacyShieldKey), findsOneWidget);
      expect(find.text('屏1/2'), findsOneWidget);
      expect(find.text('38ms · 60fps'), findsOneWidget);

      // Step to next & previous display
      await tester.tap(find.byKey(VibePipHeaderBar.nextDisplayKey));
      await tester.tap(find.byKey(VibePipHeaderBar.prevDisplayKey));
      await tester.pump();
      expect(switchedDisplays, [1, 1]);

      // Drag header bar triggers native NSWindow drag
      await tester.drag(
        find.byKey(VibePipHeaderBar.dragRegionKey),
        const Offset(24, 12),
      );
      await tester.pump();
      expect(dragStarts, greaterThanOrEqualTo(1));

      // Click restore button
      await tester.tap(find.byKey(VibePipHeaderBar.restoreButtonKey));
      await tester.pump();
      expect(restores, 1);

      // Double-tap video canvas overlay restores window
      final overlayCenter =
          tester.getCenter(find.byKey(VibePipCanvasOverlay.overlayKey));
      await tester.tapAt(overlayCenter);
      await tester.pump(const Duration(milliseconds: 40));
      await tester.tapAt(overlayCenter);
      await tester.pumpAndSettle();
      expect(restores, 2);
    });
  });

  group('Top-inset SSOT · VibeDisplayTabBar vs VibePipHeaderBar consistency', () {
    test('keeps tabBarHeight, extraTopInset, and effectiveTopToEdge strictly aligned across normal & PiP modes', () {
      stateGlobal.setVibePipMode(false);
      stateGlobal.setFullscreen(false, procWnd: false);
      addTearDown(() {
        stateGlobal.setVibePipMode(false);
        stateGlobal.setFullscreen(false, procWnd: false);
      });

      // Normal macOS defaultConn with peer info ready -> 38px display tab bar
      expect(
        shouldShowVibeDisplayTabBar(
          isMacOSHost: true,
          connType: ConnType.defaultConn,
          isPeerInfoSet: true,
          isPipMode: false,
        ),
        isTrue,
      );
      expect(
        shouldShowVibePipHeader(
          isMacOSHost: true,
          connType: ConnType.defaultConn,
          isPipMode: false,
        ),
        isFalse,
      );
      expect(
        resolveVibeExtraTopInset(
          isMacOSHost: true,
          connType: ConnType.defaultConn,
          isPeerInfoSet: true,
          isPipMode: false,
        ),
        kVibeDisplayTabBarHeight,
      );

      // PiP mode -> hides display tab bar & DesktopTab bar, shows 30px PiP header
      expect(
        shouldShowVibeDisplayTabBar(
          isMacOSHost: true,
          connType: ConnType.defaultConn,
          isPeerInfoSet: true,
          isPipMode: true,
        ),
        isFalse,
      );
      expect(
        shouldShowVibePipHeader(
          isMacOSHost: true,
          connType: ConnType.defaultConn,
          isPipMode: true,
        ),
        isTrue,
      );
      expect(
        resolveVibeExtraTopInset(
          isMacOSHost: true,
          connType: ConnType.defaultConn,
          isPeerInfoSet: true,
          isPipMode: true,
        ),
        kVibePipHeaderHeight,
      );

      // Non-macOS or non-defaultConn (e.g. viewCamera) remain untouched (0.0)
      expect(
        resolveVibeExtraTopInset(
          isMacOSHost: false,
          connType: ConnType.defaultConn,
          isPeerInfoSet: true,
          isPipMode: true,
        ),
        0.0,
      );
      expect(
        resolveVibeExtraTopInset(
          isMacOSHost: true,
          connType: ConnType.viewCamera,
          isPeerInfoSet: true,
          isPipMode: true,
        ),
        0.0,
      );

      // Verify StateGlobal & CanvasModel integration
      final fakeFfi = _FakeFFI();
      fakeFfi.ffiModel.pi.isSet.value = true;

      stateGlobal.setVibePipMode(true);
      expect(stateGlobal.vibePipMode.value, isTrue);
      expect(stateGlobal.showTabBar.value, isFalse);
      expect(stateGlobal.tabBarHeight, 0.0);
      expect(
        fakeFfi.canvasModel.extraTopInset,
        isMacOS ? kVibePipHeaderHeight : 0.0,
      );

      stateGlobal.setVibePipMode(false);
      expect(stateGlobal.vibePipMode.value, isFalse);
      expect(stateGlobal.showTabBar.value, isTrue);
      expect(stateGlobal.tabBarHeight, kDesktopRemoteTabBarHeight);
      expect(
        fakeFfi.canvasModel.extraTopInset,
        isMacOS ? kVibeDisplayTabBarHeight : 0.0,
      );
    });

    test('skips window frame persistence whenever PiP is active, flagged, or transitioning', () {
      expect(
        VibePipController.shouldSkipWindowFramePersistence(
          isPipMode: false,
          isPipActive: false,
          isPipTransitioning: false,
        ),
        isFalse,
      );
      expect(
        VibePipController.shouldSkipWindowFramePersistence(
          isPipMode: true,
          isPipActive: false,
          isPipTransitioning: false,
        ),
        isTrue,
      );
      expect(
        VibePipController.shouldSkipWindowFramePersistence(
          isPipMode: false,
          isPipActive: true,
          isPipTransitioning: false,
        ),
        isTrue,
      );
      expect(
        VibePipController.shouldSkipWindowFramePersistence(
          isPipMode: false,
          isPipActive: false,
          isPipTransitioning: true,
        ),
        isTrue,
      );
    });
  });
}
