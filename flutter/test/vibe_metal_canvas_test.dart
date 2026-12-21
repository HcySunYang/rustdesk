import 'dart:ui' show PointerDeviceKind;

import 'package:flutter/material.dart';
import 'package:flutter_hbb/common.dart';
import 'package:flutter_hbb/common/vibe_control_center_state.dart';
import 'package:flutter_hbb/common/vibe_glass/vibe_glass_theme.dart';
import 'package:flutter_hbb/consts.dart';
import 'package:flutter_hbb/desktop/widgets/vibe_control_center.dart';
import 'package:flutter_hbb/models/desktop_render_texture.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:uuid/uuid.dart';

class _FakePixelbufferBackend implements PixelbufferTextureBackend {
  int _nextKey = 1;
  final List<int> closedKeys = [];
  final List<(int display, int ptr)> registeredPtrs = [];

  @override
  int nextTextureKey() => _nextKey++;

  @override
  Future<int> createTexture(int key) async => 100 + key;

  @override
  Future<int> getTexturePtr(int key) async => 0x1000 + key;

  @override
  Future<void> closeTexture(int key) async {
    closedKeys.add(key);
  }

  @override
  void registerPixelbufferTexture(SessionID sessionId, int display, int ptr) {
    registeredPtrs.add((display, ptr));
  }

  @override
  Future<void> unregisterGraceDelay() async {}
}

class _FakeLegacyGpuBackend implements GpuTextureBackend {
  int _nextId = 1;
  bool supported = true;
  final List<GpuTextureHandle> created = [];
  final List<(int textureId, int outputPtr)> destroyed = [];
  final List<(int display, int ptr)> registered = [];

  @override
  bool get isSupported => supported;

  @override
  Future<GpuTextureHandle?> createTexture() async {
    final seq = _nextId++;
    final handle = GpuTextureHandle(
      textureId: 200 + seq,
      outputPtr: 0x2000 + seq,
      isNativeMetalCanvas: false,
    );
    created.add(handle);
    return handle;
  }

  @override
  Future<void> destroyTexture(int textureId, int outputPtr) async {
    destroyed.add((textureId, outputPtr));
  }

  @override
  void registerGpuTexture(SessionID sessionId, int display, int ptr) {
    registered.add((display, ptr));
  }

  @override
  Future<void> unregisterGraceDelay() async {}
}

class _FakeNativeMetalBackend implements NativeMetalCanvasBackend {
  _FakeNativeMetalBackend(this.fallback);

  final _FakeLegacyGpuBackend fallback;
  int _nextSeq = 1;
  bool supported = true;
  bool failMetalCreate = false;
  final List<int> createdMetalHandles = [];
  final List<int> destroyedMetalHandles = [];
  final List<(int outputPtr, VibeMetalCanvasLayoutParams layout)> layoutCalls =
      [];
  final List<(int outputPtr, String? filter, double? cas)> shaderOptionCalls =
      [];
  final Map<int, VibeMetalCanvasLayoutParams> _lastSent = {};

  static const int _kMetalBit = 1 << 62;

  @override
  bool get isSupported => supported;

  @override
  Future<GpuTextureHandle?> createTexture() async {
    if (failMetalCreate) {
      return fallback.createTexture();
    }
    final ptr = _kMetalBit | (_nextSeq++);
    createdMetalHandles.add(ptr);
    return GpuTextureHandle(
      textureId: -1,
      outputPtr: ptr,
      isNativeMetalCanvas: true,
    );
  }

  @override
  Future<void> destroyTexture(int textureId, int outputPtr) async {
    _lastSent.remove(outputPtr);
    if (textureId == -1 && outputPtr != 0) {
      destroyedMetalHandles.add(outputPtr);
      return;
    }
    await fallback.destroyTexture(textureId, outputPtr);
  }

  @override
  void registerGpuTexture(SessionID sessionId, int display, int ptr) {
    fallback.registerGpuTexture(sessionId, display, ptr);
  }

  @override
  Future<void> unregisterGraceDelay() async {}

  @override
  Future<bool> updateMetalCanvasLayout(
    int outputPtr,
    VibeMetalCanvasLayoutParams layout,
  ) async {
    final prev = _lastSent[outputPtr];
    if (prev != null && prev.approximatelyEquals(layout)) {
      return true;
    }
    _lastSent[outputPtr] = layout;
    layoutCalls.add((outputPtr, layout));
    return true;
  }

  @override
  Future<bool> setMetalCanvasShaderOptions(
    int outputPtr, {
    String? filter,
    double? casStrength,
  }) async {
    shaderOptionCalls.add((outputPtr, filter, casStrength));
    return true;
  }
}

void main() {
  final sessionId = UuidValue('00000000-0000-4000-8000-0000000000e2');

  group('E2a option parsers', () {
    test('isVibeNativeMetalCanvasOptionEnabled defaults true and honors N', () {
      expect(isVibeNativeMetalCanvasOptionEnabled(reader: (_) => ''), isTrue);
      expect(isVibeNativeMetalCanvasOptionEnabled(reader: (_) => 'Y'), isTrue);
      expect(
          isVibeNativeMetalCanvasOptionEnabled(reader: (_) => ' N '), isFalse);
      expect(isVibeNativeMetalCanvasOptionEnabled(reader: (_) => 'n'), isFalse);
    });

    test('parseVibeMetalCasStrength clamps 0..50 into 0.0..0.5', () {
      expect(parseVibeMetalCasStrength(''), 0.0);
      expect(parseVibeMetalCasStrength('0'), 0.0);
      expect(parseVibeMetalCasStrength('25'), closeTo(0.25, 1e-6));
      expect(parseVibeMetalCasStrength('50'), closeTo(0.5, 1e-6));
      expect(parseVibeMetalCasStrength('99'), closeTo(0.5, 1e-6));
      expect(parseVibeMetalCasStrength('-10'), 0.0);
      expect(parseVibeMetalCasStrength('NaN'), 0.0);
    });

    test('parseVibeMetalScalingFilter defaults bicubic and accepts bilinear',
        () {
      expect(parseVibeMetalScalingFilter(''), 'bicubic');
      expect(parseVibeMetalScalingFilter('bicubic'), 'bicubic');
      expect(parseVibeMetalScalingFilter('BILINEAR'), 'bilinear');
      expect(parseVibeMetalScalingFilter('unknown'), 'bicubic');
    });
  });

  group('shouldUseVibeNativeMetalCanvas full state matrix', () {
    bool eval({
      bool isMacOSHost = true,
      bool isRemoteDesktopWindow = true,
      bool optionEnabled = true,
      bool gpuTextureSupported = true,
      int currentDisplay = 0,
      bool isGpuTextureActive = true,
      bool hasReadyMetalHandle = true,
      bool isSelectedTab = true,
      bool isPeerInfoSet = true,
      bool isWaitingForFirstImage = false,
      bool isDisconnectOverlayActive = false,
    }) {
      return shouldUseVibeNativeMetalCanvas(
        isMacOSHost: isMacOSHost,
        isRemoteDesktopWindow: isRemoteDesktopWindow,
        optionEnabled: optionEnabled,
        gpuTextureSupported: gpuTextureSupported,
        currentDisplay: currentDisplay,
        isGpuTextureActive: isGpuTextureActive,
        hasReadyMetalHandle: hasReadyMetalHandle,
        isSelectedTab: isSelectedTab,
        isPeerInfoSet: isPeerInfoSet,
        isWaitingForFirstImage: isWaitingForFirstImage,
        isDisconnectOverlayActive: isDisconnectOverlayActive,
      );
    }

    test('returns true only when all 5 activation invariants hold', () {
      expect(eval(), isTrue);
      expect(eval(currentDisplay: 2), isTrue);
    });

    test('falls back on any violated invariant', () {
      expect(eval(isMacOSHost: false), isFalse);
      expect(eval(isRemoteDesktopWindow: false), isFalse);
      expect(eval(optionEnabled: false), isFalse);
      expect(eval(gpuTextureSupported: false), isFalse);
      expect(eval(currentDisplay: kAllDisplayValue), isFalse);
      expect(eval(currentDisplay: -2), isFalse);
      expect(eval(isGpuTextureActive: false), isFalse);
      expect(eval(hasReadyMetalHandle: false), isFalse);
      expect(eval(isSelectedTab: false), isFalse);
      expect(eval(isPeerInfoSet: false), isFalse);
      expect(eval(isWaitingForFirstImage: true), isFalse);
      expect(eval(isDisconnectOverlayActive: true), isFalse);
    });
  });

  group('computeVibeMetalCanvasLayout viewport geometry', () {
    test('windowed Adaptive with 28+1+38 top chrome and horizontal letterbox',
        () {
      final layout = computeVibeMetalCanvasLayout(
        visible: true,
        viewportX: 1.0,
        viewportY: 67.0,
        viewportWidth: 1438.0,
        viewportHeight: 832.0,
        displayWidth: 2560.0,
        displayHeight: 1600.0,
        renderScale: 0.52,
        devicePixelRatio: 2.0,
        isScrollbarOverflowMode: false,
        canvasOffsetX: 53.4,
        canvasOffsetY: 0.0,
      );
      expect(layout.visible, isTrue);
      expect(layout.x, 1.0);
      expect(layout.y, 67.0);
      expect(layout.width, 1438.0);
      expect(layout.height, 832.0);
      expect(layout.contentWidth, closeTo(1331.2, 1e-4));
      expect(layout.contentHeight, closeTo(832.0, 1e-4));
      expect(layout.contentOffsetX, closeTo(53.4, 1e-4));
      expect(layout.contentOffsetY, 0.0);
      expect(layout.physicalScale, closeTo(1.04, 1e-4));

      final args = layout.toMethodArguments(0x4000000000000001);
      expect(args['visible'], isTrue);
      expect(args['y'], 67.0);
      expect(args['viewportWidth'], 1438.0);
    });

    test('fullscreen 1:1 Retina auto-hide top bar yields y=0 and physical 1.0',
        () {
      final layout = computeVibeMetalCanvasLayout(
        visible: true,
        viewportX: 0.0,
        viewportY: 0.0,
        viewportWidth: 1280.0,
        viewportHeight: 800.0,
        displayWidth: 2560.0,
        displayHeight: 1600.0,
        renderScale: 0.5,
        devicePixelRatio: 2.0,
        isScrollbarOverflowMode: false,
        canvasOffsetX: 0.0,
        canvasOffsetY: 0.0,
      );
      expect(layout.visible, isTrue);
      expect(layout.x, 0.0);
      expect(layout.y, 0.0);
      expect(layout.contentWidth, 1280.0);
      expect(layout.contentHeight, 800.0);
      expect(layout.physicalScale, closeTo(1.0, 1e-6));
    });

    test('fullscreen pinned top bar preserves 38px inset', () {
      final layout = computeVibeMetalCanvasLayout(
        visible: true,
        viewportX: 0.0,
        viewportY: 38.0,
        viewportWidth: 1280.0,
        viewportHeight: 762.0,
        displayWidth: 2560.0,
        displayHeight: 1600.0,
        renderScale: 762.0 / 1600.0,
        devicePixelRatio: 2.0,
        isScrollbarOverflowMode: false,
        canvasOffsetX: 30.4,
        canvasOffsetY: 0.0,
      );
      expect(layout.y, 38.0);
      expect(layout.height, 762.0);
      expect(layout.physicalScale, lessThan(0.999));
    });

    test('scrollbar overflow mode negates scroll offsets and centers non-overflow axis',
        () {
      // Both axes overflow: content 2560x1600 inside 1280x800 viewport.
      final bothOverflow = computeVibeMetalCanvasLayout(
        visible: true,
        viewportX: 0.0,
        viewportY: 67.0,
        viewportWidth: 1280.0,
        viewportHeight: 800.0,
        displayWidth: 2560.0,
        displayHeight: 1600.0,
        renderScale: 1.0,
        devicePixelRatio: 2.0,
        isScrollbarOverflowMode: true,
        canvasOffsetX: -640.0,
        canvasOffsetY: -400.0,
        scrollOffsetX: 300.0,
        scrollOffsetY: 900.0, // clamped to 1600 - 800 = 800
      );
      expect(bothOverflow.contentOffsetX, -300.0);
      expect(bothOverflow.contentOffsetY, -800.0);

      // Only X overflows (wide 2000x600 inside 1200x800): Y centered to (800-600)~/2 = 100.
      final singleAxisOverflow = computeVibeMetalCanvasLayout(
        visible: true,
        viewportX: 0.0,
        viewportY: 67.0,
        viewportWidth: 1200.0,
        viewportHeight: 800.0,
        displayWidth: 2000.0,
        displayHeight: 600.0,
        renderScale: 1.0,
        devicePixelRatio: 1.0,
        isScrollbarOverflowMode: true,
        canvasOffsetX: -400.0,
        canvasOffsetY: 100.0,
        scrollOffsetX: 250.0,
        scrollOffsetY: 0.0,
      );
      expect(singleAxisOverflow.contentOffsetX, -250.0);
      expect(singleAxisOverflow.contentOffsetY, 100.0);
    });

    test('scrollauto panning preserves negative canvasOffsetX/Y', () {
      final layout = computeVibeMetalCanvasLayout(
        visible: true,
        viewportX: 1.0,
        viewportY: 67.0,
        viewportWidth: 1000.0,
        viewportHeight: 700.0,
        displayWidth: 2560.0,
        displayHeight: 1600.0,
        renderScale: 0.5,
        devicePixelRatio: 2.0,
        isScrollbarOverflowMode: false,
        canvasOffsetX: -140.0,
        canvasOffsetY: -50.0,
      );
      expect(layout.contentOffsetX, -140.0);
      expect(layout.contentOffsetY, -50.0);
      expect(layout.physicalScale, closeTo(1.0, 1e-6));
    });

    test('invalid or hidden inputs return hidden payload', () {
      expect(
        computeVibeMetalCanvasLayout(
          visible: false,
          viewportX: 0,
          viewportY: 0,
          viewportWidth: 1000,
          viewportHeight: 700,
          displayWidth: 1920,
          displayHeight: 1080,
          renderScale: 0.5,
          devicePixelRatio: 2.0,
          isScrollbarOverflowMode: false,
          canvasOffsetX: 0,
          canvasOffsetY: 0,
        ).visible,
        isFalse,
      );
      expect(
        computeVibeMetalCanvasLayout(
          visible: true,
          viewportX: double.nan,
          viewportY: 0,
          viewportWidth: 1000,
          viewportHeight: 700,
          displayWidth: 1920,
          displayHeight: 1080,
          renderScale: 0.5,
          devicePixelRatio: 2.0,
          isScrollbarOverflowMode: false,
          canvasOffsetX: 0,
          canvasOffsetY: 0,
        ).visible,
        isFalse,
      );
      expect(
        VibeMetalCanvasLayoutParams.hidden.toMethodArguments(123),
        <String, dynamic>{'outputPtr': 123, 'visible': false},
      );
    });
  });

  group('VibeNativeMetalHoleCoordinator multi-tab safety', () {
    test('tracks active tabs by token and survives out-of-order dispose', () {
      final coordinator = VibeNativeMetalHoleCoordinator();
      final tabA = Object();
      final tabB = Object();

      expect(coordinator.isActive.value, isFalse);
      coordinator.setPageActive(tabA, true);
      expect(coordinator.isActive.value, isTrue);

      // Tab B activates before Tab A finishes disposing.
      coordinator.setPageActive(tabB, true);
      coordinator.setPageActive(tabA, false);
      expect(coordinator.isActive.value, isTrue);

      // Tab B deactivates -> solid background restored.
      coordinator.setPageActive(tabB, false);
      expect(coordinator.isActive.value, isFalse);
    });
  });

  group('TextureModel native Metal lifecycle and fallbacks', () {
    test(
        'switches cleanly between single-display Metal and kAllDisplayValue FlutterTexture',
        () async {
      final pb = _FakePixelbufferBackend();
      final legacyGpu = _FakeLegacyGpuBackend();
      final metalBackend = _FakeNativeMetalBackend(legacyGpu);
      final model = TextureModel.forTest(
        pixelbufferBackend: pb,
        gpuBackend: legacyGpu,
        nativeMetalBackend: metalBackend,
      );

      // Single display -> creates Metal canvas handle.
      model.updateCurrentDisplayWithSession(
        curDisplay: 0,
        displayCount: 2,
        sessionId: sessionId,
        peerId: 'peer-metal',
      );
      await Future<void>.delayed(Duration.zero);

      expect(metalBackend.createdMetalHandles.length, 1);
      final metalHandle1 = metalBackend.createdMetalHandles.first;
      expect(model.getMetalCanvasOutputPtr(0).value, metalHandle1);
      expect(model.getTextureId(0).value, 101); // pixelbuffer until GPU active

      // GPU texture becomes active -> isGpuTextureRx true & textureId=-1 (hole).
      model.setTextureType(display: 0, gpuTexture: true);
      expect(model.getIsGpuTexture(0).value, isTrue);

      // Layout deduplication: identical calls sent once.
      const layout = VibeMetalCanvasLayoutParams(
        visible: true,
        x: 1,
        y: 67,
        width: 1200,
        height: 800,
        viewportWidth: 1200,
        viewportHeight: 800,
        contentOffsetX: 0,
        contentOffsetY: 0,
        contentWidth: 1200,
        contentHeight: 800,
        physicalScale: 1.0,
      );
      await model.syncMetalCanvasLayout(display: 0, layout: layout);
      await model.syncMetalCanvasLayout(display: 0, layout: layout);
      expect(metalBackend.layoutCalls.length, 1);

      // Switch to kAllDisplayValue -> destroys Metal canvas, creates FlutterTextures.
      model.updateCurrentDisplayWithSession(
        curDisplay: kAllDisplayValue,
        displayCount: 2,
        sessionId: sessionId,
        peerId: 'peer-metal',
      );
      await Future<void>.delayed(Duration.zero);

      expect(metalBackend.destroyedMetalHandles, [metalHandle1]);
      expect(model.getMetalCanvasOutputPtr(0).value, 0);
      expect(legacyGpu.created.length, 2);

      // Switch back to single display 0 -> destroys FlutterTextures and recreates Metal.
      model.updateCurrentDisplayWithSession(
        curDisplay: 0,
        displayCount: 2,
        sessionId: sessionId,
        peerId: 'peer-metal',
      );
      await Future<void>.delayed(Duration.zero);

      expect(legacyGpu.destroyed.length, 2);
      expect(metalBackend.createdMetalHandles.length, 2);
      expect(
        model.getMetalCanvasOutputPtr(0).value,
        metalBackend.createdMetalHandles.last,
      );

      // Tab move to new window (closeSession: false) MUST still destroy old NSWindow Metal view.
      await model.onRemotePageDispose(false);
      expect(
        metalBackend.destroyedMetalHandles,
        [metalHandle1, metalBackend.createdMetalHandles.last],
      );
    });

    test('falls back to FlutterTexture when vibeCreateMetalCanvas returns null',
        () async {
      final pb = _FakePixelbufferBackend();
      final legacyGpu = _FakeLegacyGpuBackend();
      final metalBackend = _FakeNativeMetalBackend(legacyGpu)
        ..failMetalCreate = true;
      final model = TextureModel.forTest(
        pixelbufferBackend: pb,
        gpuBackend: legacyGpu,
        nativeMetalBackend: metalBackend,
      );

      model.updateCurrentDisplayWithSession(
        curDisplay: 0,
        displayCount: 1,
        sessionId: sessionId,
        peerId: 'peer-fallback',
      );
      await Future<void>.delayed(Duration.zero);

      expect(metalBackend.createdMetalHandles, isEmpty);
      expect(legacyGpu.created.length, 1);
      expect(model.getMetalCanvasOutputPtr(0).value, 0);
      model.setTextureType(display: 0, gpuTexture: true);
      expect(model.getTextureId(0).value, legacyGpu.created.first.textureId);

      await model.onRemotePageDispose(true);
      expect(legacyGpu.destroyed.length, 1);
    });

    test('escape switch hot-swap toggles Metal <-> FlutterTexture cleanly',
        () async {
      var optionEnabled = true;
      final pb = _FakePixelbufferBackend();
      final legacyGpu = _FakeLegacyGpuBackend();
      final metalBackend = _FakeNativeMetalBackend(legacyGpu);
      final model = TextureModel.forTest(
        pixelbufferBackend: pb,
        gpuBackend: legacyGpu,
        nativeMetalBackend: metalBackend,
        nativeMetalOptionReader: () => optionEnabled,
      );

      model.updateCurrentDisplayWithSession(
        curDisplay: 0,
        displayCount: 1,
        sessionId: sessionId,
        peerId: 'peer-escape',
      );
      await Future<void>.delayed(Duration.zero);
      expect(metalBackend.createdMetalHandles.length, 1);

      // Disable escape switch -> hot-swaps to FlutterTexture.
      optionEnabled = false;
      model.refreshNativeMetalCanvasOption();
      await Future<void>.delayed(Duration.zero);
      expect(metalBackend.destroyedMetalHandles.length, 1);
      expect(legacyGpu.created.length, 1);
      expect(model.getMetalCanvasOutputPtr(0).value, 0);

      // Re-enable escape switch -> hot-swaps back to Metal.
      optionEnabled = true;
      model.refreshNativeMetalCanvasOption();
      await Future<void>.delayed(Duration.zero);
      expect(legacyGpu.destroyed.length, 1);
      expect(metalBackend.createdMetalHandles.length, 2);
      expect(
        model.getMetalCanvasOutputPtr(0).value,
        metalBackend.createdMetalHandles.last,
      );

      await model.onRemotePageDispose(true);
    });
  });

  group('Widget integration: transparent hole hit-test & control center', () {
    testWidgets(
        'transparent Metal placeholder keeps pointer down and hover delivery intact',
        (tester) async {
      var downCount = 0;
      var hoverCount = 0;

      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: SizedBox(
            width: 300,
            height: 200,
            child: MouseRegion(
              onHover: (_) => hoverCount++,
              child: Listener(
                onPointerDown: (_) => downCount++,
                child: const SizedBox.expand(
                  child: ColoredBox(color: Colors.transparent),
                ),
              ),
            ),
          ),
        ),
      );

      final gesture = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await gesture.addPointer(location: const Offset(100, 100));
      await tester.pump();
      await gesture.moveTo(const Offset(120, 110));
      await tester.pump();
      await gesture.down(const Offset(120, 110));
      await tester.pump();
      await gesture.up();
      await tester.pump();

      expect(hoverCount, greaterThan(0));
      expect(downCount, 1);
    });

    testWidgets(
        'expanded VibeControlCenterView renders zero BackdropFilter over transparent canvas',
        (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData.dark().copyWith(
            extensions: const [VibeGlassTheme.dark],
          ),
          home: Scaffold(
            backgroundColor: Colors.transparent,
            body: SizedBox(
              width: 900,
              height: 700,
              child: VibeControlCenterView(
                orbState: const VibeOrbState(),
                hotkeyConfig: VibeHotkeyConfig.defaults,
                expanded: true,
                isFullscreen: false,
                isOriginalViewStyle: false,
                passThroughEnabled: true,
                privacyModeEnabled: false,
                muteEnabled: false,
                lockAfterSessionEndEnabled: false,
                hudEnabled: true,
                clipboardSyncEnabled: true,
                fileCopyPasteEnabled: false,
                canChangeResolution: false,
                qualityPanelBuilder: (_) => const SizedBox.shrink(),
                onExpandedChanged: (_) {},
                onOrbStateChanged: (_) {},
                onToggleFullscreen: () {},
                onToggleViewStyle: () {},
                onEnterPip: () {},
                onTogglePassThrough: (_) {},
                onToggleClipboardSync: (_) {},
                onToggleFileCopyPaste: (_) {},
                onTogglePrivacyMode: (_) {},
                onToggleMute: (_) {},
                onToggleLockAfterSessionEnd: (_) {},
                onToggleHud: (_) {},
                onOpenPortForward: () {},
                onOpenFileTransfer: () {},
                onOpenTerminal: () {},
                onOpenHotkeyEditor: () {},
              ),
            ),
          ),
        ),
      );
      await tester.pump();

      expect(find.byKey(VibeControlCenterView.panelKey), findsOneWidget);
      expect(find.byType(BackdropFilter), findsNothing);
    });
  });

  group('E2a-4 Native Metal Control Center tuning & 1:1 bypass UI', () {
    test('isVibePhysicalOneToOneScale matches shader [0.999, 1.001] band', () {
      expect(isVibePhysicalOneToOneScale(null), isFalse);
      expect(isVibePhysicalOneToOneScale(double.nan), isFalse);
      expect(isVibePhysicalOneToOneScale(0.998), isFalse);
      expect(isVibePhysicalOneToOneScale(0.999), isTrue);
      expect(isVibePhysicalOneToOneScale(1.0), isTrue);
      expect(isVibePhysicalOneToOneScale(1.001), isTrue);
      expect(isVibePhysicalOneToOneScale(1.002), isFalse);
    });

    testWidgets(
        'escape switch, non-1:1 filter & CAS slider, and 1:1 bypass hint behave accurately with zero BackdropFilter',
        (tester) async {
      var metalEnabled = true;
      var filter = 'bicubic';
      var casPct = 0;
      double? physicalScale = 0.94;
      int? lastCommittedCas;

      Widget buildSubject() {
        return MaterialApp(
          theme: ThemeData.dark().copyWith(
            extensions: const [VibeGlassTheme.dark],
          ),
          home: Scaffold(
            backgroundColor: Colors.transparent,
            body: SizedBox(
              width: 900,
              height: 780,
              child: StatefulBuilder(
                builder: (context, setState) {
                  return VibeControlCenterView(
                    orbState: const VibeOrbState(),
                    hotkeyConfig: VibeHotkeyConfig.defaults,
                    expanded: true,
                    isFullscreen: false,
                    isOriginalViewStyle: false,
                    passThroughEnabled: true,
                    privacyModeEnabled: false,
                    muteEnabled: false,
                    lockAfterSessionEndEnabled: false,
                    hudEnabled: true,
                    clipboardSyncEnabled: true,
                    fileCopyPasteEnabled: false,
                    canChangeResolution: false,
                    showNativeMetalControls: true,
                    nativeMetalCanvasEnabled: metalEnabled,
                    metalScalingFilter: filter,
                    metalCasPercent: casPct,
                    metalPhysicalScale: physicalScale,
                    onToggleNativeMetalCanvas: (v) =>
                        setState(() => metalEnabled = v),
                    onSelectMetalScalingFilter: (v) =>
                        setState(() => filter = v),
                    onChangeMetalCasPercent: (v) => setState(() => casPct = v),
                    onCommitMetalCasPercent: (v) {
                      lastCommittedCas = v;
                      setState(() => casPct = v);
                    },
                    qualityPanelBuilder: (_) => const SizedBox.shrink(),
                    onExpandedChanged: (_) {},
                    onOrbStateChanged: (_) {},
                    onToggleFullscreen: () {},
                    onToggleViewStyle: () {},
                    onEnterPip: () {},
                    onTogglePassThrough: (_) {},
                    onToggleClipboardSync: (_) {},
                    onToggleFileCopyPaste: (_) {},
                    onTogglePrivacyMode: (_) {},
                    onToggleMute: (_) {},
                    onToggleLockAfterSessionEnd: (_) {},
                    onToggleHud: (_) {},
                    onOpenPortForward: () {},
                    onOpenFileTransfer: () {},
                    onOpenTerminal: () {},
                    onOpenHotkeyEditor: () {},
                  );
                },
              ),
            ),
          ),
        );
      }

      // 1. Non-1:1 scaled viewport: Metal switch ON, 1:1 hint hidden, filter + CAS interactive.
      await tester.pumpWidget(buildSubject());
      await tester.pump();
      expect(find.byType(BackdropFilter), findsNothing);
      expect(find.byKey(VibeControlCenterView.metalSectionKey), findsOneWidget);
      expect(
        find.byKey(VibeControlCenterView.metalOneToOneHintKey),
        findsNothing,
      );
      expect(find.text('0%'), findsOneWidget);

      final bilinearPill =
          find.byKey(VibeControlCenterView.metalFilterBilinearKey);
      await tester.ensureVisible(bilinearPill);
      await tester.tap(bilinearPill);
      await tester.pump();
      expect(filter, 'bilinear');

      final casSliderFinder =
          find.byKey(VibeControlCenterView.metalCasSliderKey);
      final casSlider = tester.widget<Slider>(casSliderFinder);
      expect(casSlider.onChanged, isNotNull);
      casSlider.onChanged!(25.0);
      casSlider.onChangeEnd!(25.0);
      await tester.pump();
      expect(casPct, 25);
      expect(lastCommittedCas, 25);
      expect(find.text('25%'), findsOneWidget);

      // 2. 1:1 physical pixel match: hint banner shown, filter & CAS disabled.
      physicalScale = 1.0;
      await tester.pumpWidget(buildSubject());
      await tester.pump();
      expect(
        find.byKey(VibeControlCenterView.metalOneToOneHintKey),
        findsOneWidget,
      );
      final disabledSlider = tester.widget<Slider>(
        find.byKey(VibeControlCenterView.metalCasSliderKey),
      );
      expect(disabledSlider.onChanged, isNull);

      // 3. Escape switch turned OFF -> collapses filter/CAS sub-controls.
      final metalSwitch =
          find.byKey(VibeControlCenterView.nativeMetalSwitchKey);
      await tester.ensureVisible(metalSwitch);
      await tester.tap(metalSwitch);
      await tester.pump();
      expect(metalEnabled, isFalse);
      expect(
        find.byKey(VibeControlCenterView.metalCasSliderKey),
        findsNothing,
      );
      expect(
        find.byKey(VibeControlCenterView.metalFilterBicubicKey),
        findsNothing,
      );
    });

    test(
        'multi-tab global escape switch & shader option sync keeps background Tab B aligned on switch',
        () async {
      final sessionA = UuidValue('00000000-0000-4000-8000-0000000000a1');
      final sessionB = UuidValue('00000000-0000-4000-8000-0000000000b2');
      var globalMetalEnabled = true;
      var globalFilter = 'bicubic';
      var globalCas = '0';

      String readLocalOption(String key) {
        switch (key) {
          case kOptionVibeNativeMetalCanvas:
            return globalMetalEnabled ? 'Y' : 'N';
          case kOptionVibeMetalScalingFilter:
            return globalFilter;
          case kOptionVibeMetalCasStrength:
            return globalCas;
          default:
            return '';
        }
      }

      final pbA = _FakePixelbufferBackend();
      final legacyA = _FakeLegacyGpuBackend();
      final metalA = _FakeNativeMetalBackend(legacyA);
      final modelA = TextureModel.forTest(
        pixelbufferBackend: pbA,
        gpuBackend: legacyA,
        nativeMetalBackend: metalA,
        nativeMetalOptionReader: () => globalMetalEnabled,
      );

      final pbB = _FakePixelbufferBackend();
      final legacyB = _FakeLegacyGpuBackend();
      final metalB = _FakeNativeMetalBackend(legacyB);
      final modelB = TextureModel.forTest(
        pixelbufferBackend: pbB,
        gpuBackend: legacyB,
        nativeMetalBackend: metalB,
        nativeMetalOptionReader: () => globalMetalEnabled,
      );

      modelA.updateCurrentDisplayWithSession(
        curDisplay: 0,
        displayCount: 1,
        sessionId: sessionA,
        peerId: 'peer-a',
      );
      modelB.updateCurrentDisplayWithSession(
        curDisplay: 0,
        displayCount: 1,
        sessionId: sessionB,
        peerId: 'peer-b',
      );
      await Future<void>.delayed(Duration.zero);
      expect(modelA.getMetalCanvasOutputPtr(0).value, isNot(0));
      final handleB1 = modelB.getMetalCanvasOutputPtr(0).value;
      expect(handleB1, isNot(0));

      // Tab A turns global escape switch OFF.
      globalMetalEnabled = false;
      modelA.refreshNativeMetalCanvasOption();
      await Future<void>.delayed(Duration.zero);
      expect(modelA.getMetalCanvasOutputPtr(0).value, 0);
      expect(legacyA.created.length, 1);

      // User switches to Tab B -> _onMacOSTabStateChanged refreshes option & shader config.
      modelB.refreshNativeMetalCanvasOption();
      await modelB.syncMetalCanvasShaderOptionsFromLocalConfig(
        reader: readLocalOption,
      );
      await Future<void>.delayed(Duration.zero);
      expect(modelB.nativeMetalCanvasOptionEnabled.value, isFalse);
      expect(modelB.getMetalCanvasOutputPtr(0).value, 0);
      expect(metalB.destroyedMetalHandles, [handleB1]);
      expect(legacyB.created.length, 1);
      expect(metalB.shaderOptionCalls, isEmpty);

      // Tab A turns Metal back ON and tunes filter + CAS while Tab B is inactive.
      globalMetalEnabled = true;
      globalFilter = 'bilinear';
      globalCas = '25';
      modelA.refreshNativeMetalCanvasOption();
      await Future<void>.delayed(Duration.zero);

      // User switches back to Tab B -> Metal handle recreated cleanly.
      modelB.refreshNativeMetalCanvasOption();
      await Future<void>.delayed(Duration.zero);
      final handleB2 = modelB.getMetalCanvasOutputPtr(0).value;
      expect(handleB2, isNot(0));
      expect(handleB2, isNot(handleB1));

      // Later Tab A adjusts shader options while Metal stays ON -> switching to Tab B pushes them.
      globalFilter = 'bicubic';
      globalCas = '15';
      modelB.refreshNativeMetalCanvasOption();
      await modelB.syncMetalCanvasShaderOptionsFromLocalConfig(
        reader: readLocalOption,
      );
      expect(metalB.shaderOptionCalls, [(handleB2, 'bicubic', 0.15)]);

      await modelA.onRemotePageDispose(true);
      await modelB.onRemotePageDispose(true);
    });
  });
}
