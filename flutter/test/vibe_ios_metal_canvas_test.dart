import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_hbb/common.dart';
import 'package:flutter_hbb/models/input_model.dart';
import 'package:flutter_hbb/models/ios_render_texture.dart';
import 'package:flutter_hbb/models/model.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:uuid/uuid.dart';

class _FakeInputModel extends Fake implements InputModel {
  final List<(double x, double y)> movedPositions = [];

  @override
  Future<void> moveMouse(double x, double y) async {
    movedPositions.add((x, y));
  }
}

class _FakeMobileZeroCopyFfi extends Fake implements FFI {
  _FakeMobileZeroCopyFfi(this.sessionId) {
    ffiModel = FfiModel(WeakReference(this));
    imageModel = ImageModel(WeakReference(this));
    canvasModel = CanvasModel(WeakReference(this));
    cursorModel = CursorModel(WeakReference(this));
    iosRenderTexture = IosRenderTextureController(
      backend: _FakeIosMetalBackend(),
      optionReader: () => true,
      localOptionReader: (_) => '',
    );
  }

  @override
  final SessionID sessionId;

  @override
  ConnType get connType => ConnType.defaultConn;

  @override
  late final FfiModel ffiModel;

  @override
  late final ImageModel imageModel;

  @override
  late final CanvasModel canvasModel;

  @override
  late final CursorModel cursorModel;

  @override
  late final IosRenderTextureController iosRenderTexture;

  final _FakeInputModel fakeInputModel = _FakeInputModel();

  @override
  InputModel get inputModel => fakeInputModel;

  @override
  bool get hasActiveVideoFrame => resolveVibeHasActiveVideoFrame(
        hasSoftImage: imageModel.image != null,
        isIOSHost: true,
        isIosGpuTextureActive: iosRenderTexture.isGpuTextureActive.value,
        isPeerInfoSet: ffiModel.pi.isSet.value,
      );
}

class _FakeIosMetalBackend implements IosMetalCanvasBackend {
  int _nextPtr = 0x4000000000000001;
  bool supported = true;
  bool autoComplete = true;
  bool returnNullOnCreate = false;
  bool updateLayoutResult = true;

  final List<Completer<int?>> createCompleters = [];
  final List<int> createdPtrs = [];
  final List<int> destroyedPtrs = [];
  final List<(int ptr, VibeIosMetalCanvasLayoutParams layout)> layoutCalls = [];
  final List<(int ptr, String? filter, double? casStrength)> shaderCalls = [];
  final List<(int display, int ptr)> registeredPtrs = [];

  @override
  bool get isSupported => supported;

  @override
  Future<int?> createCanvas() {
    if (returnNullOnCreate) {
      return Future<int?>.value(null);
    }
    if (autoComplete) {
      final ptr = _nextPtr++;
      createdPtrs.add(ptr);
      return Future<int?>.value(ptr);
    }
    final completer = Completer<int?>();
    createCompleters.add(completer);
    return completer.future;
  }

  @override
  Future<bool> updateLayout(
    int outputPtr,
    VibeIosMetalCanvasLayoutParams layout,
  ) async {
    layoutCalls.add((outputPtr, layout));
    return updateLayoutResult;
  }

  @override
  Future<bool> setShaderOptions(
    int outputPtr, {
    String? filter,
    double? casStrength,
  }) async {
    shaderCalls.add((outputPtr, filter, casStrength));
    return true;
  }

  @override
  Future<bool> destroyCanvas(int outputPtr) async {
    destroyedPtrs.add(outputPtr);
    return true;
  }

  @override
  void registerGpuTexture(SessionID sessionId, int display, int ptr) {
    registeredPtrs.add((display, ptr));
  }
}

void main() {
  final sessionId = UuidValue('00000000-0000-4000-8000-000000000042');

  group('iOS Metal Canvas option parsers', () {
    test('isVibeIosNativeMetalCanvasOptionEnabled defaults true unless N', () {
      expect(
        isVibeIosNativeMetalCanvasOptionEnabled(reader: (_) => ''),
        isTrue,
      );
      expect(
        isVibeIosNativeMetalCanvasOptionEnabled(reader: (_) => 'Y'),
        isTrue,
      );
      expect(
        isVibeIosNativeMetalCanvasOptionEnabled(reader: (_) => '  n  '),
        isFalse,
      );
      expect(
        isVibeIosNativeMetalCanvasOptionEnabled(reader: (_) => 'N'),
        isFalse,
      );
      expect(
        isVibeIosNativeMetalCanvasOptionEnabled(
            reader: (_) => throw StateError('unavailable')),
        isTrue,
      );
    });

    test('parseVibeIosMetalCasStrength clamps percentage into [0.0, 0.5]', () {
      expect(parseVibeIosMetalCasStrength(''), 0.0);
      expect(parseVibeIosMetalCasStrength('invalid'), 0.0);
      expect(parseVibeIosMetalCasStrength('-10'), 0.0);
      expect(parseVibeIosMetalCasStrength('0'), 0.0);
      expect(parseVibeIosMetalCasStrength('25'), closeTo(0.25, 1e-6));
      expect(parseVibeIosMetalCasStrength('50'), closeTo(0.5, 1e-6));
      expect(parseVibeIosMetalCasStrength('999'), closeTo(0.5, 1e-6));
      expect(parseVibeIosMetalCasStrength('NaN'), 0.0);
      expect(parseVibeIosMetalCasStrength('Infinity'), 0.0);
    });

    test('parseVibeIosMetalScalingFilter defaults bicubic and accepts bilinear',
        () {
      expect(parseVibeIosMetalScalingFilter(''), 'bicubic');
      expect(parseVibeIosMetalScalingFilter('BICUBIC'), 'bicubic');
      expect(parseVibeIosMetalScalingFilter(' bilinear '), 'bilinear');
      expect(parseVibeIosMetalScalingFilter('unknown'), 'bicubic');
    });
  });

  group('shouldUseVibeIosNativeMetalCanvas activation gate', () {
    test('returns true only when all positive invariants hold', () {
      expect(
        shouldUseVibeIosNativeMetalCanvas(
          isIOSHost: true,
          optionEnabled: true,
          gpuTextureSupported: true,
          isGpuTextureActive: true,
          hasReadyMetalHandle: true,
          isPeerInfoSet: true,
          isWaitingForFirstImage: false,
          isDisconnectOverlayActive: false,
          isSoftFallbackActive: false,
        ),
        isTrue,
      );
    });

    test('returns false whenever any invariant fails', () {
      expect(
        shouldUseVibeIosNativeMetalCanvas(
          isIOSHost: false,
          optionEnabled: true,
          gpuTextureSupported: true,
          isGpuTextureActive: true,
          hasReadyMetalHandle: true,
          isPeerInfoSet: true,
          isWaitingForFirstImage: false,
        ),
        isFalse,
      );
      expect(
        shouldUseVibeIosNativeMetalCanvas(
          isIOSHost: true,
          optionEnabled: false,
          gpuTextureSupported: true,
          isGpuTextureActive: true,
          hasReadyMetalHandle: true,
          isPeerInfoSet: true,
          isWaitingForFirstImage: false,
        ),
        isFalse,
      );
      expect(
        shouldUseVibeIosNativeMetalCanvas(
          isIOSHost: true,
          optionEnabled: true,
          gpuTextureSupported: false,
          isGpuTextureActive: true,
          hasReadyMetalHandle: true,
          isPeerInfoSet: true,
          isWaitingForFirstImage: false,
        ),
        isFalse,
      );
      expect(
        shouldUseVibeIosNativeMetalCanvas(
          isIOSHost: true,
          optionEnabled: true,
          gpuTextureSupported: true,
          isGpuTextureActive: false,
          hasReadyMetalHandle: true,
          isPeerInfoSet: true,
          isWaitingForFirstImage: false,
        ),
        isFalse,
      );
      expect(
        shouldUseVibeIosNativeMetalCanvas(
          isIOSHost: true,
          optionEnabled: true,
          gpuTextureSupported: true,
          isGpuTextureActive: true,
          hasReadyMetalHandle: false,
          isPeerInfoSet: true,
          isWaitingForFirstImage: false,
        ),
        isFalse,
      );
      expect(
        shouldUseVibeIosNativeMetalCanvas(
          isIOSHost: true,
          optionEnabled: true,
          gpuTextureSupported: true,
          isGpuTextureActive: true,
          hasReadyMetalHandle: true,
          isPeerInfoSet: false,
          isWaitingForFirstImage: false,
        ),
        isFalse,
      );
      expect(
        shouldUseVibeIosNativeMetalCanvas(
          isIOSHost: true,
          optionEnabled: true,
          gpuTextureSupported: true,
          isGpuTextureActive: true,
          hasReadyMetalHandle: true,
          isPeerInfoSet: true,
          isWaitingForFirstImage: true,
        ),
        isFalse,
      );
      expect(
        shouldUseVibeIosNativeMetalCanvas(
          isIOSHost: true,
          optionEnabled: true,
          gpuTextureSupported: true,
          isGpuTextureActive: true,
          hasReadyMetalHandle: true,
          isPeerInfoSet: true,
          isWaitingForFirstImage: false,
          isDisconnectOverlayActive: true,
        ),
        isFalse,
      );
      expect(
        shouldUseVibeIosNativeMetalCanvas(
          isIOSHost: true,
          optionEnabled: true,
          gpuTextureSupported: true,
          isGpuTextureActive: true,
          hasReadyMetalHandle: true,
          isPeerInfoSet: true,
          isWaitingForFirstImage: false,
          isSoftFallbackActive: true,
        ),
        isFalse,
      );
    });
  });

  group('computeVibeIosMetalCanvasLayout', () {
    test('computes portrait notch SafeArea offset and adjustY accurately', () {
      final layout = computeVibeIosMetalCanvasLayout(
        visible: true,
        viewportX: 0.0,
        viewportY: 59.0,
        viewportWidth: 393.0,
        viewportHeight: 759.0,
        displayWidth: 1920.0,
        displayHeight: 1080.0,
        canvasX: 0.0,
        canvasY: 268.0,
        renderScale: 393.0 / 1920.0,
        adjustY: 42.0,
        devicePixelRatio: 3.0,
      );

      expect(layout.visible, isTrue);
      expect(layout.x, 0.0);
      expect(layout.y, 59.0);
      expect(layout.width, 393.0);
      expect(layout.height, 759.0);
      expect(layout.contentOffsetX, 0.0);
      expect(layout.contentOffsetY, 310.0);
      expect(layout.contentWidth, closeTo(393.0, 1e-4));
      expect(layout.contentHeight, closeTo(221.0625, 1e-4));
      expect(layout.physicalScale, closeTo((393.0 / 1920.0) * 3.0, 1e-4));

      final args = layout.toMethodArguments(12345);
      expect(args['outputPtr'], 12345);
      expect(args['visible'], isTrue);
      expect(args['y'], 59.0);
      expect(args['contentOffsetY'], 310.0);
    });

    test('computes landscape zoom/pan and 1:1 physical pixel band', () {
      final layout = computeVibeIosMetalCanvasLayout(
        visible: true,
        viewportX: 59.0,
        viewportY: 0.0,
        viewportWidth: 734.0,
        viewportHeight: 393.0,
        displayWidth: 2560.0,
        displayHeight: 1440.0,
        canvasX: -120.5,
        canvasY: -45.25,
        renderScale: 1.0 / 3.0,
        adjustY: 0.0,
        devicePixelRatio: 3.0,
      );

      expect(layout.visible, isTrue);
      expect(layout.x, 59.0);
      expect(layout.contentOffsetX, -120.5);
      expect(layout.contentOffsetY, -45.25);
      expect(layout.physicalScale, closeTo(1.0, 1e-6));
    });

    test('guards against hidden, zero, negative, NaN, and Infinity inputs', () {
      expect(
        computeVibeIosMetalCanvasLayout(
          visible: false,
          viewportX: 0,
          viewportY: 0,
          viewportWidth: 400,
          viewportHeight: 800,
          displayWidth: 1920,
          displayHeight: 1080,
          canvasX: 0,
          canvasY: 0,
          renderScale: 0.5,
          devicePixelRatio: 3.0,
        ).visible,
        isFalse,
      );
      expect(
        computeVibeIosMetalCanvasLayout(
          visible: true,
          viewportX: double.nan,
          viewportY: 0,
          viewportWidth: 400,
          viewportHeight: 800,
          displayWidth: 1920,
          displayHeight: 1080,
          canvasX: 0,
          canvasY: 0,
          renderScale: 0.5,
          devicePixelRatio: 3.0,
        ).visible,
        isFalse,
      );
      expect(
        computeVibeIosMetalCanvasLayout(
          visible: true,
          viewportX: 0,
          viewportY: 0,
          viewportWidth: 0,
          viewportHeight: 800,
          displayWidth: 1920,
          displayHeight: 1080,
          canvasX: 0,
          canvasY: 0,
          renderScale: 0.5,
          devicePixelRatio: 3.0,
        ).visible,
        isFalse,
      );
      expect(
        computeVibeIosMetalCanvasLayout(
          visible: true,
          viewportX: 0,
          viewportY: 0,
          viewportWidth: 400,
          viewportHeight: 800,
          displayWidth: 1920,
          displayHeight: 1080,
          canvasX: 0,
          canvasY: double.infinity,
          renderScale: 0.5,
          devicePixelRatio: 3.0,
        ).visible,
        isFalse,
      );
      expect(
        computeVibeIosMetalCanvasLayout(
          visible: true,
          viewportX: 0,
          viewportY: 0,
          viewportWidth: 400,
          viewportHeight: 800,
          displayWidth: 1920,
          displayHeight: 1080,
          canvasX: 0,
          canvasY: 0,
          renderScale: 0.0,
          devicePixelRatio: 3.0,
        ).visible,
        isFalse,
      );
    });

    test('approximatelyEquals deduplicates sub-epsilon jitter', () {
      const a = VibeIosMetalCanvasLayoutParams(
        visible: true,
        x: 0,
        y: 59,
        width: 393,
        height: 759,
        viewportWidth: 393,
        viewportHeight: 759,
        contentOffsetX: 10.0,
        contentOffsetY: 20.0,
        contentWidth: 393.0,
        contentHeight: 221.0,
        physicalScale: 0.614,
      );
      const b = VibeIosMetalCanvasLayoutParams(
        visible: true,
        x: 0,
        y: 59.01,
        width: 393,
        height: 759,
        viewportWidth: 393,
        viewportHeight: 759,
        contentOffsetX: 10.02,
        contentOffsetY: 20.0,
        contentWidth: 393.0,
        contentHeight: 221.0,
        physicalScale: 0.6141,
      );
      const c = VibeIosMetalCanvasLayoutParams(
        visible: true,
        x: 0,
        y: 59,
        width: 393,
        height: 759,
        viewportWidth: 393,
        viewportHeight: 759,
        contentOffsetX: 11.0,
        contentOffsetY: 20.0,
        contentWidth: 393.0,
        contentHeight: 221.0,
        physicalScale: 0.614,
      );
      expect(a.approximatelyEquals(b), isTrue);
      expect(a.approximatelyEquals(c), isFalse);
      expect(
        VibeIosMetalCanvasLayoutParams.hidden
            .approximatelyEquals(VibeIosMetalCanvasLayoutParams.hidden),
        isTrue,
      );
      expect(
        a.approximatelyEquals(VibeIosMetalCanvasLayoutParams.hidden),
        isFalse,
      );
    });
  });

  group('IosRenderTextureController lifecycle', () {
    test('async create completing after dispose destroys handle without registering',
        () async {
      final backend = _FakeIosMetalBackend()..autoComplete = false;
      final controller = IosRenderTextureController(
        backend: backend,
        optionReader: () => true,
        localOptionReader: (_) => '',
      );

      controller.attachSession(
        sessionId: sessionId,
        peerId: 'mac-host-1',
        display: 0,
      );
      expect(backend.createCompleters.length, 1);

      await controller.dispose();
      expect(backend.registeredPtrs, isEmpty);
      expect(backend.destroyedPtrs, isEmpty);

      // Late async create resolves after dispose: must self-destroy & never register.
      backend.createCompleters.first.complete(0x4000000000000099);
      await Future<void>.delayed(Duration.zero);

      expect(backend.registeredPtrs, isEmpty);
      expect(backend.destroyedPtrs, [0x4000000000000099]);
      expect(controller.activeOutputPtr.value, 0);
    });

    test('H.265 zero-copy <-> VP9 software fallback hot-swap hides and restores cleanly',
        () async {
      final backend = _FakeIosMetalBackend();
      final controller = IosRenderTextureController(
        backend: backend,
        optionReader: () => true,
        localOptionReader: (_) => '',
      );

      controller.attachSession(
        sessionId: sessionId,
        peerId: 'mac-host-1',
        display: 0,
      );
      await Future<void>.delayed(Duration.zero);
      final handle = controller.activeOutputPtr.value;
      expect(handle, isNot(0));
      expect(backend.registeredPtrs, [(0, handle)]);

      // H.265 GPU texture event activates zero-copy Metal canvas.
      controller.onGpuTextureEvent(0, true);
      expect(controller.isGpuTextureActive.value, isTrue);
      expect(controller.isSoftFallbackActive.value, isFalse);

      // Send a visible layout.
      final visibleLayout = computeVibeIosMetalCanvasLayout(
        visible: true,
        viewportX: 0,
        viewportY: 44,
        viewportWidth: 390,
        viewportHeight: 800,
        displayWidth: 1920,
        displayHeight: 1080,
        canvasX: 0,
        canvasY: 200,
        renderScale: 0.2,
        devicePixelRatio: 3.0,
      );
      expect(await controller.syncLayout(visibleLayout), isTrue);
      final callsAfterVisible = backend.layoutCalls.length;

      // VP9 I444 software frame arrives -> immediately disables GPU flag and hides underlay.
      controller.onSoftRgbaEvent(0);
      await Future<void>.delayed(Duration.zero);
      expect(controller.isGpuTextureActive.value, isFalse);
      expect(controller.isSoftFallbackActive.value, isTrue);
      expect(backend.layoutCalls.length, callsAfterVisible + 1);
      expect(backend.layoutCalls.last.$2.visible, isFalse);

      // Repeated software frames are deduplicated (no MethodChannel spam).
      controller.onSoftRgbaEvent(0);
      controller.onSoftRgbaEvent(0);
      await Future<void>.delayed(Duration.zero);
      expect(backend.layoutCalls.length, callsAfterVisible + 1);

      // Switching back to H.265 re-activates zero-copy Metal canvas.
      controller.onGpuTextureEvent(0, true);
      expect(controller.isGpuTextureActive.value, isTrue);
      expect(controller.isSoftFallbackActive.value, isFalse);
    });

    test('escape switch Y -> N -> Y tears down and re-creates handle cleanly',
        () async {
      var optionEnabled = true;
      final backend = _FakeIosMetalBackend();
      final controller = IosRenderTextureController(
        backend: backend,
        optionReader: () => optionEnabled,
        localOptionReader: (_) => '',
      );

      controller.attachSession(
        sessionId: sessionId,
        peerId: 'mac-host-1',
        display: 0,
      );
      await Future<void>.delayed(Duration.zero);
      final firstHandle = controller.activeOutputPtr.value;
      expect(firstHandle, isNot(0));
      controller.onGpuTextureEvent(0, true);
      expect(controller.isGpuTextureActive.value, isTrue);

      // Flip escape switch to "N": immediately unregisters 0 and destroys handle.
      optionEnabled = false;
      controller.refreshOption();
      await Future<void>.delayed(Duration.zero);

      expect(controller.optionEnabled.value, isFalse);
      expect(controller.isGpuTextureActive.value, isFalse);
      expect(controller.activeOutputPtr.value, 0);
      expect(backend.registeredPtrs, [(0, firstHandle), (0, 0)]);
      expect(backend.destroyedPtrs, [firstHandle]);

      // Flip escape switch back to "Y": re-creates and re-registers a fresh handle.
      optionEnabled = true;
      controller.refreshOption();
      await Future<void>.delayed(Duration.zero);

      final secondHandle = controller.activeOutputPtr.value;
      expect(secondHandle, isNot(0));
      expect(secondHandle, isNot(firstHandle));
      expect(
        backend.registeredPtrs,
        [(0, firstHandle), (0, 0), (0, secondHandle)],
      );
    });

    test('display switch tears down old display handle and registers new display',
        () async {
      final backend = _FakeIosMetalBackend();
      final controller = IosRenderTextureController(
        backend: backend,
        optionReader: () => true,
        localOptionReader: (_) => '',
      );

      controller.attachSession(
        sessionId: sessionId,
        peerId: 'mac-host-1',
        display: 0,
      );
      await Future<void>.delayed(Duration.zero);
      final handle0 = controller.activeOutputPtr.value;
      expect(handle0, isNot(0));

      // Switch to display 1.
      controller.updateCurrentDisplay(1);
      await Future<void>.delayed(Duration.zero);
      final handle1 = controller.activeOutputPtr.value;

      expect(handle1, isNot(0));
      expect(handle1, isNot(handle0));
      expect(controller.activeDisplay.value, 1);
      expect(backend.destroyedPtrs, [handle0]);
      expect(backend.registeredPtrs, [(0, handle0), (0, 0), (1, handle1)]);

      // Duplicate updateCurrentDisplay(1) is a no-op.
      controller.updateCurrentDisplay(1);
      await Future<void>.delayed(Duration.zero);
      expect(controller.activeOutputPtr.value, handle1);
      expect(backend.createdPtrs.length, 2);

      // Re-attaching after dispose works cleanly (mobile gFFI session reuse).
      await controller.dispose();
      expect(backend.destroyedPtrs, [handle0, handle1]);
      expect(controller.activeOutputPtr.value, 0);

      controller.attachSession(
        sessionId: sessionId,
        peerId: 'mac-host-2',
        display: 0,
      );
      await Future<void>.delayed(Duration.zero);
      final handle2 = controller.activeOutputPtr.value;
      expect(handle2, isNot(0));
      expect(backend.registeredPtrs.last, (0, handle2));
    });

    test('syncLayout deduplicates identical layouts and hideAll hides once',
        () async {
      final backend = _FakeIosMetalBackend();
      final controller = IosRenderTextureController(
        backend: backend,
        optionReader: () => true,
        localOptionReader: (k) => k == kOptionVibeIosMetalCasStrength
            ? '20'
            : (k == kOptionVibeIosMetalScalingFilter ? 'bilinear' : ''),
      );

      controller.attachSession(
        sessionId: sessionId,
        peerId: 'mac-host-1',
        display: 0,
      );
      await Future<void>.delayed(Duration.zero);
      final handle = controller.activeOutputPtr.value;
      expect(handle, isNot(0));
      // Verify initial shader options synced from local config.
      expect(backend.shaderCalls.length, 1);
      expect(backend.shaderCalls.first.$2, 'bilinear');
      expect(backend.shaderCalls.first.$3, closeTo(0.2, 1e-6));

      final initialLayoutCalls = backend.layoutCalls.length;
      // Already hidden initially -> hideAll() is a no-op.
      await controller.hideAll();
      expect(backend.layoutCalls.length, initialLayoutCalls);

      final layout = computeVibeIosMetalCanvasLayout(
        visible: true,
        viewportX: 0,
        viewportY: 47,
        viewportWidth: 390,
        viewportHeight: 797,
        displayWidth: 2560,
        displayHeight: 1440,
        canvasX: 0,
        canvasY: 180,
        renderScale: 0.15,
        devicePixelRatio: 3.0,
      );

      expect(await controller.syncLayout(layout), isTrue);
      expect(backend.layoutCalls.length, initialLayoutCalls + 1);

      // Identical layout is deduplicated.
      expect(await controller.syncLayout(layout), isTrue);
      expect(backend.layoutCalls.length, initialLayoutCalls + 1);

      // hideAll sends hidden layout once, then deduplicates.
      await controller.hideAll();
      expect(backend.layoutCalls.length, initialLayoutCalls + 2);
      expect(backend.layoutCalls.last.$2.visible, isFalse);

      await controller.hideAll();
      expect(backend.layoutCalls.length, initialLayoutCalls + 2);
    });
  });

  group('Zero-copy active frame mobile zoom & cursor pan (P1-1)', () {
    test('resolveVibeHasActiveVideoFrame handles soft image and iOS Metal states',
        () {
      expect(
        resolveVibeHasActiveVideoFrame(
          hasSoftImage: true,
          isIOSHost: false,
          isIosGpuTextureActive: false,
          isPeerInfoSet: false,
        ),
        isTrue,
      );
      expect(
        resolveVibeHasActiveVideoFrame(
          hasSoftImage: false,
          isIOSHost: true,
          isIosGpuTextureActive: true,
          isPeerInfoSet: true,
        ),
        isTrue,
      );
      expect(
        resolveVibeHasActiveVideoFrame(
          hasSoftImage: false,
          isIOSHost: true,
          isIosGpuTextureActive: false,
          isPeerInfoSet: true,
        ),
        isFalse,
      );
      expect(
        resolveVibeHasActiveVideoFrame(
          hasSoftImage: false,
          isIOSHost: true,
          isIosGpuTextureActive: true,
          isPeerInfoSet: false,
        ),
        isFalse,
      );
      expect(
        resolveVibeHasActiveVideoFrame(
          hasSoftImage: false,
          isIOSHost: false,
          isIosGpuTextureActive: true,
          isPeerInfoSet: true,
        ),
        isFalse,
      );
    });

    test(
        'IOS-17: resolveVibeMobileScaleBounds enforces s_fit floor, 0.72x overshoot & safe fallback',
        () {
      // 2560x1600 Mac display viewed on iPhone landscape 852x393 viewport.
      final landscape = resolveVibeMobileScaleBounds(
        viewportWidth: 852,
        viewportHeight: 393,
        frameWidth: 2560,
        frameHeight: 1600,
      );
      const expectedLandscapeFit = 393 / 1600;
      expect(landscape.minScale, closeTo(expectedLandscapeFit, 1e-6));
      expect(
        landscape.minOvershootScale,
        closeTo(expectedLandscapeFit * kVibeIosPinchOvershootFactor, 1e-6),
      );
      expect(landscape.maxScale, closeTo(1.5, 1e-6));

      // Portrait 393x793 viewing 2560x1600 Mac -> width-bound s_fit = 393/2560.
      final portrait = resolveVibeMobileScaleBounds(
        viewportWidth: 393,
        viewportHeight: 793,
        frameWidth: 2560,
        frameHeight: 1600,
      );
      const expectedPortraitFit = 393 / 2560;
      expect(portrait.minScale, closeTo(expectedPortraitFit, 1e-6));
      expect(
        portrait.minOvershootScale,
        closeTo(expectedPortraitFit * 0.72, 1e-6),
      );
      expect(portrait.maxScale, closeTo(1.5, 1e-6));

      // Non-positive or non-finite inputs fall back to 1.5 safely.
      final fallback = resolveVibeMobileScaleBounds(
        viewportWidth: 852,
        viewportHeight: 393,
        frameWidth: 0,
        frameHeight: 1600,
      );
      expect(fallback.minScale, 1.5);
      expect(fallback.minOvershootScale, 1.5);
      expect(fallback.maxScale, 1.5);

      final nanFallback = resolveVibeMobileScaleBounds(
        viewportWidth: double.nan,
        viewportHeight: 393,
        frameWidth: 2560,
        frameHeight: 1600,
      );
      expect(nanFallback.minScale, 1.5);
      expect(nanFallback.minOvershootScale, 1.5);
      expect(nanFallback.maxScale, 1.5);
    });

    testWidgets(
        'ImageModel min/maxScale, CanvasModel.updateScale and CursorModel.updatePan work when image == null in iOS zero-copy mode',
        (tester) async {
      tester.view.physicalSize = const Size(852, 393);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final ffi = _FakeMobileZeroCopyFfi(sessionId);
      final display = Display()
        ..x = 0
        ..y = 0
        ..width = 2560
        ..height = 1600
        ..name = 'MacBook';
      ffi.ffiModel.pi.displays.value = [display];
      ffi.ffiModel.pi.currentDisplay = 0;
      ffi.ffiModel.pi.isSet.value = true;
      ffi.ffiModel.setRectForTest(const Rect.fromLTWH(0, 0, 2560, 1600));
      ffi.canvasModel.updateSize();
      ffi.cursorModel.updateDisplayOrigin(0, 0);
      ffi.fakeInputModel.movedPositions.clear();
      ffi.canvasModel.update(0, 0, 0.5);

      expect(ffi.imageModel.image, isNull);

      // Before GPU texture is active: guards must stay closed (no-op).
      final initialCursorX = ffi.cursorModel.x;
      final initialCursorY = ffi.cursorModel.y;
      expect(ffi.hasActiveVideoFrame, isFalse);
      expect(ffi.imageModel.minScale, 1.5);
      expect(ffi.imageModel.maxScale, 1.5);
      ffi.canvasModel.updateScale(1.4, const Offset(200, 150));
      expect(ffi.canvasModel.scale, 0.5);
      await ffi.cursorModel
          .updatePan(const Offset(24, 16), const Offset(200, 150), false);
      expect(ffi.cursorModel.x, initialCursorX);
      expect(ffi.cursorModel.y, initialCursorY);
      expect(ffi.fakeInputModel.movedPositions, isEmpty);

      // Activate iOS zero-copy Metal canvas (imageModel.image stays null!).
      ffi.iosRenderTexture.isGpuTextureActive.value = true;
      expect(ffi.hasActiveVideoFrame, isTrue);

      // minScale/maxScale fall back to display dimensions (not locked at 1.5).
      final canvasSize = ffi.canvasModel.getSize();
      final expectedBounds = resolveVibeMobileScaleBounds(
        viewportWidth: canvasSize.width,
        viewportHeight: canvasSize.height,
        frameWidth: 2560,
        frameHeight: 1600,
      );
      expect(ffi.imageModel.minScale, closeTo(expectedBounds.minScale, 1e-6));
      expect(
        ffi.imageModel.minOvershootScale,
        closeTo(expectedBounds.minOvershootScale, 1e-6),
      );
      expect(ffi.imageModel.minScale, lessThan(1.0));
      expect(ffi.imageModel.maxScale, closeTo(expectedBounds.maxScale, 1e-6));

      // Pinch-zoom updates scale and focal offset cleanly.
      ffi.canvasModel.updateScale(1.4, const Offset(200, 150));
      expect(ffi.canvasModel.scale, closeTo(0.7, 1e-6));
      expect(ffi.canvasModel.x, closeTo(-80.0, 1e-6));
      expect(ffi.canvasModel.y, closeTo(-60.0, 1e-6));

      // IOS-17: updateMobilePinch allows rubber-band overshoot down to
      // minOvershootScale (0.72 * s_fit) with panDelta and clamps safely.
      final overshootTarget = expectedBounds.minScale * 0.85;
      ffi.canvasModel.updateMobilePinch(
        targetScale: overshootTarget,
        focalPoint: const Offset(200, 150),
        panDelta: const Offset(10, -5),
      );
      expect(ffi.canvasModel.scale, closeTo(overshootTarget, 1e-6));
      ffi.canvasModel.updateMobilePinch(
        targetScale: expectedBounds.minOvershootScale * 0.5,
        focalPoint: const Offset(200, 150),
      );
      expect(
        ffi.canvasModel.scale,
        closeTo(expectedBounds.minOvershootScale, 1e-6),
      );
      // Restore scale to 0.7 for subsequent cursor pan check.
      ffi.canvasModel.update(0, 0, 0.7);

      // Mouse-mode pan moves remote cursor coordinates and dispatches moveMouse.
      await ffi.cursorModel
          .updatePan(const Offset(35, 21), const Offset(200, 150), false);
      expect(ffi.cursorModel.x, closeTo(initialCursorX + 50.0, 1e-4));
      expect(ffi.cursorModel.y, closeTo(initialCursorY + 30.0, 1e-4));
      expect(ffi.fakeInputModel.movedPositions.length, 1);
    });

    test(
      'IOS-15 P1-2: normalizeLegacyVibeIosMetalOptions restores legacy disabled Metal, scaling & CAS overrides idempotently',
      () async {
        final store = <String, String>{
          kOptionVibeIosNativeMetalCanvas: 'N',
          kOptionVibeIosMetalScalingFilter: 'bilinear',
          kOptionVibeIosMetalCasStrength: '25',
        };
        final writes = <(String, String)>[];

        expect(
          isVibeIosNativeMetalCanvasOptionEnabled(
            reader: (k) => store[k] ?? '',
          ),
          isFalse,
        );

        await normalizeLegacyVibeIosMetalOptions(
          reader: (k) => store[k] ?? '',
          writer: (k, v) async {
            writes.add((k, v));
            store[k] = v;
          },
        );

        expect(store[kOptionVibeIosNativeMetalCanvas], 'Y');
        expect(store[kOptionVibeIosMetalScalingFilter], 'bicubic');
        expect(store[kOptionVibeIosMetalCasStrength], '0');
        expect(writes.length, 3);
        expect(
          isVibeIosNativeMetalCanvasOptionEnabled(
            reader: (k) => store[k] ?? '',
          ),
          isTrue,
        );

        // Second run on already-normalized defaults performs zero writes.
        writes.clear();
        await normalizeLegacyVibeIosMetalOptions(
          reader: (k) => store[k] ?? '',
          writer: (k, v) async {
            writes.add((k, v));
            store[k] = v;
          },
        );
        expect(writes, isEmpty);

        // Fresh install (empty options) also performs zero writes.
        final freshStore = <String, String>{};
        await normalizeLegacyVibeIosMetalOptions(
          reader: (k) => freshStore[k] ?? '',
          writer: (k, v) async {
            writes.add((k, v));
            freshStore[k] = v;
          },
        );
        expect(writes, isEmpty);

        // Startup hook guard: runMobileApp normalizes legacy Metal options on iOS.
        final root = Directory('lib').existsSync()
            ? Directory('lib')
            : Directory('flutter/lib');
        final mainDart = File('${root.path}/main.dart').readAsStringSync();
        expect(mainDart, contains('await normalizeLegacyVibeIosMetalOptions();'));
        expect(mainDart, contains('gFFI.iosRenderTexture.refreshOption();'));
      },
    );
  });
}
