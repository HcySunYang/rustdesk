import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_hbb/common.dart';
import 'package:flutter_hbb/consts.dart';
import 'package:flutter_hbb/models/desktop_render_texture.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:uuid/uuid.dart';

class _FakePixelbufferBackend implements PixelbufferTextureBackend {
  int _nextKey = 1;
  final Map<int, Completer<int>> createCompleters = {};
  final Map<int, Completer<int>> ptrCompleters = {};
  final List<int> createdKeys = [];
  final List<int> closedKeys = [];
  final List<(int display, int ptr)> registeredPtrs = [];
  bool autoComplete = true;

  @override
  int nextTextureKey() => _nextKey++;

  @override
  Future<int> createTexture(int key) {
    createdKeys.add(key);
    if (autoComplete) {
      return Future.value(100 + key);
    }
    final completer = Completer<int>();
    createCompleters[key] = completer;
    return completer.future;
  }

  @override
  Future<int> getTexturePtr(int key) {
    if (autoComplete) {
      return Future.value(0x1000 + key);
    }
    final completer = Completer<int>();
    ptrCompleters[key] = completer;
    return completer.future;
  }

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

class _FakeGpuBackend implements GpuTextureBackend {
  int _nextId = 1;
  bool supported = true;
  bool autoComplete = true;
  bool returnNullOnCreate = false;
  final List<Completer<GpuTextureHandle?>> createCompleters = [];
  final List<GpuTextureHandle> createdHandles = [];
  final List<(int textureId, int outputPtr)> destroyedHandles = [];
  final List<(int display, int ptr)> registeredPtrs = [];
  int graceDelayCalls = 0;

  @override
  bool get isSupported => supported;

  @override
  Future<GpuTextureHandle?> createTexture() {
    if (returnNullOnCreate) {
      return Future<GpuTextureHandle?>.value(null);
    }
    if (autoComplete) {
      final seq = _nextId++;
      final handle = GpuTextureHandle(
        textureId: 200 + seq,
        outputPtr: 0x2000 + seq,
      );
      createdHandles.add(handle);
      return Future<GpuTextureHandle?>.value(handle);
    }
    final completer = Completer<GpuTextureHandle?>();
    createCompleters.add(completer);
    return completer.future;
  }

  @override
  Future<void> destroyTexture(int textureId, int outputPtr) async {
    destroyedHandles.add((textureId, outputPtr));
  }

  @override
  void registerGpuTexture(SessionID sessionId, int display, int ptr) {
    registeredPtrs.add((display, ptr));
  }

  @override
  Future<void> unregisterGraceDelay() async {
    graceDelayCalls++;
  }
}

void main() {
  final sessionId = UuidValue('00000000-0000-4000-8000-000000000001');

  group('resolveVibeTextureFilterQuality', () {
    test('preserves pixel-sharp none sampling at 1:1 original or physical 1x',
        () {
      expect(
        resolveVibeTextureFilterQuality(
          isViewOriginal: true,
          scale: 0.5,
          devicePixelRatio: 2.0,
          isPipMode: false,
        ),
        FilterQuality.none,
      );
      expect(
        resolveVibeTextureFilterQuality(
          isViewOriginal: false,
          scale: 0.5,
          devicePixelRatio: 2.0,
          isPipMode: false,
        ),
        FilterQuality.none,
      );
    });

    test('uses medium mipmap filtering for downscaled 5K viewports and PiP', () {
      expect(
        resolveVibeTextureFilterQuality(
          isViewOriginal: false,
          scale: 0.3,
          devicePixelRatio: 2.0,
          isPipMode: false,
        ),
        FilterQuality.medium,
      );
      expect(
        resolveVibeTextureFilterQuality(
          isViewOriginal: true,
          scale: 0.5,
          devicePixelRatio: 2.0,
          isPipMode: true,
        ),
        FilterQuality.medium,
      );
    });

    test('uses low bilinear filtering when upscaling beyond 1:1', () {
      expect(
        resolveVibeTextureFilterQuality(
          isViewOriginal: false,
          scale: 1.5,
          devicePixelRatio: 1.0,
          isPipMode: false,
        ),
        FilterQuality.low,
      );
    });
  });

  group('TextureModel lifecycle and race hardening', () {
    test(
        'destroy while createTexture is in flight never registers ptr and closes once',
        () async {
      final backend = _FakePixelbufferBackend()..autoComplete = false;
      final model = TextureModel.forTest(
        pixelbufferBackend: backend,
      );

      model.updateCurrentDisplayWithSession(
        curDisplay: 0,
        displayCount: 1,
        sessionId: sessionId,
        peerId: 'peer-1',
      );
      expect(backend.createdKeys, [1]);

      // Close session before createTexture finishes.
      final disposeFuture = model.onRemotePageDispose(true);
      expect(backend.registeredPtrs, [(0, 0)]);
      await disposeFuture;
      expect(backend.closedKeys, isEmpty);

      // Late createTexture resolves after dispose: must self-close without registering.
      backend.createCompleters[1]!.complete(101);
      await Future<void>.delayed(Duration.zero);

      expect(backend.closedKeys, [1]);
      expect(backend.registeredPtrs, [(0, 0)]);
      expect(model.getTextureId(0).value, -1);
    });

    test(
        'destroy while getTexturePtr is in flight does not double-close or register stale ptr',
        () async {
      final backend = _FakePixelbufferBackend()..autoComplete = false;
      final model = TextureModel.forTest(
        pixelbufferBackend: backend,
      );

      model.updateCurrentDisplayWithSession(
        curDisplay: 0,
        displayCount: 1,
        sessionId: sessionId,
        peerId: 'peer-1',
      );
      backend.createCompleters[1]!.complete(101);
      await Future<void>.delayed(Duration.zero);
      expect(model.getTextureId(0).value, 101);
      expect(backend.ptrCompleters.containsKey(1), isTrue);

      await model.onRemotePageDispose(true);
      expect(backend.registeredPtrs, [(0, 0)]);
      expect(backend.closedKeys, [1]);

      // Late getTexturePtr resolves after destroy already closed key 1.
      backend.ptrCompleters[1]!.complete(0x1001);
      await Future<void>.delayed(Duration.zero);

      expect(backend.closedKeys, [1]);
      expect(backend.registeredPtrs, [(0, 0)]);
    });

    test(
        'cleans up orphaned displays when monitor count shrinks and blocks creation after dispose',
        () async {
      final backend = _FakePixelbufferBackend();
      final model = TextureModel.forTest(
        pixelbufferBackend: backend,
      );

      // All-displays mode with 2 monitors creates keys 1 and 2.
      model.updateCurrentDisplayWithSession(
        curDisplay: kAllDisplayValue,
        displayCount: 2,
        sessionId: sessionId,
        peerId: 'peer-1',
      );
      await Future<void>.delayed(Duration.zero);
      expect(backend.createdKeys, [1, 2]);
      expect(backend.registeredPtrs, [(0, 0x1001), (1, 0x1002)]);

      // Second monitor unplugged while staying in kAllDisplayValue: display 1 is cleaned up.
      model.updateCurrentDisplayWithSession(
        curDisplay: kAllDisplayValue,
        displayCount: 1,
        sessionId: sessionId,
        peerId: 'peer-1',
      );
      await Future<void>.delayed(Duration.zero);
      expect(backend.registeredPtrs, contains((1, 0)));
      expect(backend.closedKeys, [2]);

      // Dispose clears remaining display 0 and rejects subsequent updateCurrentDisplay calls.
      await model.onRemotePageDispose(true);
      expect(backend.closedKeys, [2, 1]);
      model.updateCurrentDisplayWithSession(
        curDisplay: 0,
        displayCount: 1,
        sessionId: sessionId,
        peerId: 'peer-1',
      );
      expect(backend.createdKeys, [1, 2]);
    });

    test(
        'onRemotePageDispose(true) synchronously unregisters all active displays before awaiting close',
        () async {
      final backend = _FakePixelbufferBackend();
      final model = TextureModel.forTest(
        pixelbufferBackend: backend,
      );

      model.updateCurrentDisplayWithSession(
        curDisplay: kAllDisplayValue,
        displayCount: 2,
        sessionId: sessionId,
        peerId: 'peer-1',
      );
      await Future<void>.delayed(Duration.zero);
      backend.registeredPtrs.clear();

      // Calling without awaiting must already synchronously unregister both displays.
      final future = model.onRemotePageDispose(true);
      expect(backend.registeredPtrs, [(0, 0), (1, 0)]);
      await future;
      expect(backend.closedKeys, [1, 2]);
    });

    test(
        'onRemotePageDispose(false) keeps shared session ptr intact while closing old texture key',
        () async {
      final backend = _FakePixelbufferBackend();
      final model = TextureModel.forTest(
        pixelbufferBackend: backend,
      );

      model.updateCurrentDisplayWithSession(
        curDisplay: 0,
        displayCount: 1,
        sessionId: sessionId,
        peerId: 'peer-1',
      );
      await Future<void>.delayed(Duration.zero);
      backend.registeredPtrs.clear();

      await model.onRemotePageDispose(false);
      expect(backend.registeredPtrs, isEmpty);
      expect(backend.closedKeys, [1]);
    });
  });

  group('Zero-copy GPU texture lifecycle and switching', () {
    test(
        'creates and registers GPU texture and switches seamlessly between GPU and RGBA textures',
        () async {
      final pxBackend = _FakePixelbufferBackend();
      final gpuBackend = _FakeGpuBackend();
      final model = TextureModel.forTest(
        pixelbufferBackend: pxBackend,
        gpuBackend: gpuBackend,
      );

      model.updateCurrentDisplayWithSession(
        curDisplay: 0,
        displayCount: 1,
        sessionId: sessionId,
        peerId: 'peer-1',
      );
      await Future<void>.delayed(Duration.zero);

      expect(pxBackend.registeredPtrs, [(0, 0x1001)]);
      expect(gpuBackend.registeredPtrs, [(0, 0x2001)]);
      expect(model.getTextureId(0).value, 101);

      // Switch to zero-copy H.265 Metal texture.
      model.setTextureType(display: 0, gpuTexture: true);
      expect(model.getTextureId(0).value, 201);

      // Switch back to VP9 I444 RGBA texture.
      model.setTextureType(display: 0, gpuTexture: false);
      expect(model.getTextureId(0).value, 101);

      // Switch back to GPU again.
      model.setTextureType(display: 0, gpuTexture: true);
      expect(model.getTextureId(0).value, 201);
    });

    test(
        'dispose while GPU createTexture is in flight never registers stale ptr and self-destroys once',
        () async {
      final pxBackend = _FakePixelbufferBackend();
      final gpuBackend = _FakeGpuBackend()..autoComplete = false;
      final model = TextureModel.forTest(
        pixelbufferBackend: pxBackend,
        gpuBackend: gpuBackend,
      );

      model.updateCurrentDisplayWithSession(
        curDisplay: 0,
        displayCount: 1,
        sessionId: sessionId,
        peerId: 'peer-1',
      );
      expect(gpuBackend.createCompleters.length, 1);

      final disposeFuture = model.onRemotePageDispose(true);
      // Synchronously unregisters GPU pointer even before createTexture resolves.
      expect(gpuBackend.registeredPtrs, [(0, 0)]);
      await disposeFuture;
      expect(gpuBackend.destroyedHandles, isEmpty);

      // Late createTexture resolves after dispose: must self-destroy once and never register ptr.
      gpuBackend.createCompleters.single.complete(
        const GpuTextureHandle(textureId: 201, outputPtr: 0x2001),
      );
      await Future<void>.delayed(Duration.zero);

      expect(gpuBackend.destroyedHandles, [(201, 0x2001)]);
      expect(gpuBackend.registeredPtrs, [(0, 0)]);
      expect(model.getTextureId(0).value, -1);

      // Calling dispose again must never double-destroy.
      await model.onRemotePageDispose(true);
      expect(gpuBackend.destroyedHandles, [(201, 0x2001)]);
    });

    test(
        'multi-display shrink cleans up orphaned GPU texture alongside RGBA texture',
        () async {
      final pxBackend = _FakePixelbufferBackend();
      final gpuBackend = _FakeGpuBackend();
      final model = TextureModel.forTest(
        pixelbufferBackend: pxBackend,
        gpuBackend: gpuBackend,
      );

      model.updateCurrentDisplayWithSession(
        curDisplay: kAllDisplayValue,
        displayCount: 2,
        sessionId: sessionId,
        peerId: 'peer-1',
      );
      await Future<void>.delayed(Duration.zero);

      expect(pxBackend.registeredPtrs, [(0, 0x1001), (1, 0x1002)]);
      expect(gpuBackend.registeredPtrs, [(0, 0x2001), (1, 0x2002)]);

      // Monitor 1 unplugged while in all-displays mode.
      model.updateCurrentDisplayWithSession(
        curDisplay: kAllDisplayValue,
        displayCount: 1,
        sessionId: sessionId,
        peerId: 'peer-1',
      );
      await Future<void>.delayed(Duration.zero);

      expect(pxBackend.registeredPtrs, contains((1, 0)));
      expect(pxBackend.closedKeys, [2]);
      expect(gpuBackend.registeredPtrs, contains((1, 0)));
      expect(gpuBackend.destroyedHandles, [(202, 0x2002)]);

      // Disposing session cleans up remaining display 0 on both paths.
      await model.onRemotePageDispose(true);
      expect(pxBackend.closedKeys, [2, 1]);
      expect(gpuBackend.destroyedHandles, [(202, 0x2002), (201, 0x2001)]);
    });

    test(
        'onRemotePageDispose(true) synchronously unregisters GPU ptrs before awaiting destroy; dispose(false) preserves shared ptr',
        () async {
      // Case 1: closeSession = true
      final pxBackend1 = _FakePixelbufferBackend();
      final gpuBackend1 = _FakeGpuBackend();
      final model1 = TextureModel.forTest(
        pixelbufferBackend: pxBackend1,
        gpuBackend: gpuBackend1,
      );

      model1.updateCurrentDisplayWithSession(
        curDisplay: kAllDisplayValue,
        displayCount: 2,
        sessionId: sessionId,
        peerId: 'peer-1',
      );
      await Future<void>.delayed(Duration.zero);
      gpuBackend1.registeredPtrs.clear();

      final disposeFuture = model1.onRemotePageDispose(true);
      // Must already be unregistered synchronously before any await.
      expect(gpuBackend1.registeredPtrs, [(0, 0), (1, 0)]);
      await disposeFuture;
      expect(gpuBackend1.destroyedHandles, [(201, 0x2001), (202, 0x2002)]);
      expect(gpuBackend1.graceDelayCalls, 2);

      // Case 2: closeSession = false (detached window closing local texture only)
      final pxBackend2 = _FakePixelbufferBackend();
      final gpuBackend2 = _FakeGpuBackend();
      final model2 = TextureModel.forTest(
        pixelbufferBackend: pxBackend2,
        gpuBackend: gpuBackend2,
      );

      model2.updateCurrentDisplayWithSession(
        curDisplay: 0,
        displayCount: 1,
        sessionId: sessionId,
        peerId: 'peer-1',
      );
      await Future<void>.delayed(Duration.zero);
      gpuBackend2.registeredPtrs.clear();

      await model2.onRemotePageDispose(false);
      expect(gpuBackend2.registeredPtrs, isEmpty);
      expect(gpuBackend2.destroyedHandles, [(201, 0x2001)]);
      expect(gpuBackend2.graceDelayCalls, 0);
    });

    test(
        'unsupported or failing GPU createTexture falls back cleanly while RGBA remains functional',
        () async {
      // Unsupported GPU backend.
      final pxBackend1 = _FakePixelbufferBackend();
      final unsupportedGpu = _FakeGpuBackend()..supported = false;
      final model1 = TextureModel.forTest(
        pixelbufferBackend: pxBackend1,
        gpuBackend: unsupportedGpu,
      );

      model1.updateCurrentDisplayWithSession(
        curDisplay: 0,
        displayCount: 1,
        sessionId: sessionId,
        peerId: 'peer-1',
      );
      await Future<void>.delayed(Duration.zero);

      expect(model1.getTextureId(0).value, 101);
      expect(pxBackend1.registeredPtrs, [(0, 0x1001)]);
      expect(unsupportedGpu.createdHandles, isEmpty);
      expect(unsupportedGpu.registeredPtrs, isEmpty);

      await model1.onRemotePageDispose(true);
      expect(unsupportedGpu.registeredPtrs, isEmpty);
      expect(unsupportedGpu.destroyedHandles, isEmpty);

      // Supported backend whose createTexture returns null (e.g., MissingPluginException).
      final pxBackend2 = _FakePixelbufferBackend();
      final failingGpu = _FakeGpuBackend()..returnNullOnCreate = true;
      final model2 = TextureModel.forTest(
        pixelbufferBackend: pxBackend2,
        gpuBackend: failingGpu,
      );

      model2.updateCurrentDisplayWithSession(
        curDisplay: 0,
        displayCount: 1,
        sessionId: sessionId,
        peerId: 'peer-1',
      );
      await Future<void>.delayed(Duration.zero);

      expect(model2.getTextureId(0).value, 101);
      expect(pxBackend2.registeredPtrs, [(0, 0x1001)]);
      expect(failingGpu.registeredPtrs, isEmpty);

      await model2.onRemotePageDispose(true);
      expect(failingGpu.destroyedHandles, isEmpty);
    });
  });
}
