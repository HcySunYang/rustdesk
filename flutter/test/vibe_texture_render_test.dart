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
}
