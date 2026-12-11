import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_gpu_texture_renderer/flutter_gpu_texture_renderer.dart';
import 'package:flutter_hbb/common/shared_state.dart';
import 'package:flutter_hbb/consts.dart';
import 'package:flutter_hbb/models/model.dart';
import 'package:get/get.dart';

import '../../common.dart';
import './platform_model.dart';

import 'package:texture_rgba_renderer/texture_rgba_renderer.dart'
    if (dart.library.html) 'package:flutter_hbb/web/texture_rgba_renderer.dart';

/// Selects texture sampling quality on macOS so 1:1 physical pixels stay crisp
/// while downscaled 5K viewports and PiP windows use mipmap filtering instead of
/// shimmering bilinear sampling.
FilterQuality resolveVibeTextureFilterQuality({
  required bool isViewOriginal,
  required double scale,
  required double devicePixelRatio,
  required bool isPipMode,
}) {
  if (isPipMode) {
    return FilterQuality.medium;
  }
  if (isViewOriginal) {
    return FilterQuality.none;
  }
  final effectiveDpr = devicePixelRatio > 0 ? devicePixelRatio : 1.0;
  final physicalScale = scale * effectiveDpr;
  if ((physicalScale - 1.0).abs() <= 0.001) {
    return FilterQuality.none;
  }
  if (physicalScale < 0.999) {
    return FilterQuality.medium;
  }
  return FilterQuality.low;
}

@visibleForTesting
abstract class PixelbufferTextureBackend {
  int nextTextureKey();
  Future<int> createTexture(int key);
  Future<int> getTexturePtr(int key);
  Future<void> closeTexture(int key);
  void registerPixelbufferTexture(SessionID sessionId, int display, int ptr);
  Future<void> unregisterGraceDelay();
}

class _DefaultPixelbufferTextureBackend implements PixelbufferTextureBackend {
  final TextureRgbaRenderer _renderer = TextureRgbaRenderer();

  @override
  int nextTextureKey() => bind.getNextTextureKey();

  @override
  Future<int> createTexture(int key) => _renderer.createTexture(key);

  @override
  Future<int> getTexturePtr(int key) => _renderer.getTexturePtr(key);

  @override
  Future<void> closeTexture(int key) async {
    await _renderer.closeTexture(key);
  }

  @override
  void registerPixelbufferTexture(SessionID sessionId, int display, int ptr) {
    platformFFI.registerPixelbufferTexture(sessionId, display, ptr);
  }

  @override
  Future<void> unregisterGraceDelay() =>
      Future.delayed(const Duration(milliseconds: 100));
}

class _PixelbufferTexture {
  final PixelbufferTextureBackend _backend;
  int _textureKey = -1;
  int _display = 0;
  SessionID? _sessionId;
  bool _created = false;
  bool _destroying = false;
  bool _disposed = false;
  bool _unregistered = false;
  int? _id;

  _PixelbufferTexture([PixelbufferTextureBackend? backend])
      : _backend = backend ?? _DefaultPixelbufferTextureBackend();

  int get display => _display;

  void create(
    int d,
    SessionID sessionId,
    String peerId,
    void Function(int display, int id) onTextureId,
  ) {
    _display = d;
    final key = _backend.nextTextureKey();
    _textureKey = key;
    _sessionId = sessionId;

    _backend.createTexture(key).then((id) async {
      _id = id;
      if (id == -1) {
        if (_textureKey == key) {
          _textureKey = -1;
        }
        return;
      }
      _created = true;
      if (_disposed) {
        if (_textureKey == key) {
          _textureKey = -1;
          await _backend.closeTexture(key);
        }
        return;
      }
      onTextureId(d, id);
      final ptr = await _backend.getTexturePtr(key);
      if (_disposed) {
        if (_textureKey == key) {
          _textureKey = -1;
          await _backend.closeTexture(key);
        }
        return;
      }
      _backend.registerPixelbufferTexture(sessionId, d, ptr);
      debugPrint(
          "create pixelbuffer texture: peerId: $peerId display:$_display, textureId:$id, texturePtr:$ptr");
    }, onError: (err) {
      debugPrint("Failed to create pixelbuffer texture:$err");
    });
  }

  void beginDestroy(bool unregisterTexture) {
    _disposed = true;
    if (unregisterTexture && !_unregistered && _sessionId != null) {
      _unregistered = true;
      _backend.registerPixelbufferTexture(_sessionId!, _display, 0);
    }
  }

  Future<void> destroy(bool unregisterTexture, {String peerId = ''}) async {
    beginDestroy(unregisterTexture);
    if (!_destroying && _created && _textureKey != -1 && _sessionId != null) {
      _destroying = true;
      final key = _textureKey;
      _textureKey = -1;
      if (unregisterTexture) {
        // sleep for a while to avoid the texture is used after it's unregistered.
        await _backend.unregisterGraceDelay();
      }
      await _backend.closeTexture(key);
      _destroying = false;
      debugPrint(
          "destroy pixelbuffer texture: peerId: $peerId display:$_display, textureId:$_id");
    }
  }
}

class GpuTextureHandle {
  final int textureId;
  final int outputPtr;
  const GpuTextureHandle({required this.textureId, required this.outputPtr});
}

@visibleForTesting
abstract class GpuTextureBackend {
  bool get isSupported;
  Future<GpuTextureHandle?> createTexture();
  Future<void> destroyTexture(int textureId, int outputPtr);
  void registerGpuTexture(SessionID sessionId, int display, int ptr);
  Future<void> unregisterGraceDelay();
}

class _MacZeroCopyGpuTextureBackend implements GpuTextureBackend {
  static const MethodChannel _hostChannel = MethodChannel('viberemote/host');

  @override
  bool get isSupported => bind.mainHasGpuTextureRender();

  @override
  Future<GpuTextureHandle?> createTexture() async {
    try {
      final res =
          await _hostChannel.invokeMethod<dynamic>('vibeCreateZeroCopyTexture');
      if (res is! Map) {
        return null;
      }
      final rawTextureId = res['textureId'];
      final rawOutputPtr = res['outputPtr'];
      if (rawTextureId is! int || rawOutputPtr is! int) {
        return null;
      }
      if (rawTextureId < 0 || rawOutputPtr == 0) {
        return null;
      }
      return GpuTextureHandle(
        textureId: rawTextureId,
        outputPtr: rawOutputPtr,
      );
    } on MissingPluginException {
      return null;
    } on PlatformException catch (err) {
      debugPrint('Failed to create macOS zero-copy gpu texture: $err');
      return null;
    }
  }

  @override
  Future<void> destroyTexture(int textureId, int outputPtr) async {
    try {
      await _hostChannel.invokeMethod<dynamic>(
        'vibeDestroyZeroCopyTexture',
        <String, int>{
          'textureId': textureId,
          'outputPtr': outputPtr,
        },
      );
    } on MissingPluginException {
      // Host window may already be torn down.
    } on PlatformException catch (err) {
      debugPrint('Failed to destroy macOS zero-copy gpu texture: $err');
    }
  }

  @override
  void registerGpuTexture(SessionID sessionId, int display, int ptr) {
    platformFFI.registerGpuTexture(sessionId, display, ptr);
  }

  @override
  Future<void> unregisterGraceDelay() => Future<void>.value();
}

class _DefaultGpuTextureBackend implements GpuTextureBackend {
  final FlutterGpuTextureRenderer _renderer = FlutterGpuTextureRenderer();

  @override
  bool get isSupported => bind.mainHasGpuTextureRender();

  @override
  Future<GpuTextureHandle?> createTexture() async {
    final id = await _renderer.registerTexture();
    if (id == null) {
      return null;
    }
    final output = await _renderer.output(id);
    if (output == null) {
      await _renderer.unregisterTexture(id);
      return null;
    }
    return GpuTextureHandle(textureId: id, outputPtr: output);
  }

  @override
  Future<void> destroyTexture(int textureId, int outputPtr) async {
    await _renderer.unregisterTexture(textureId);
  }

  @override
  void registerGpuTexture(SessionID sessionId, int display, int ptr) {
    platformFFI.registerGpuTexture(sessionId, display, ptr);
  }

  @override
  Future<void> unregisterGraceDelay() =>
      Future.delayed(const Duration(milliseconds: 100));
}

class _GpuTexture {
  final GpuTextureBackend _backend;
  int _textureId = -1;
  int _outputPtr = 0;
  SessionID? _sessionId;
  bool _destroying = false;
  bool _disposed = false;
  bool _unregistered = false;
  int _display = 0;

  _GpuTexture([GpuTextureBackend? backend])
      : _backend = backend ??
            (isMacOS
                ? _MacZeroCopyGpuTextureBackend()
                : _DefaultGpuTextureBackend());

  int get display => _display;

  void create(
    int d,
    SessionID sessionId,
    String peerId,
    void Function(int display, int id) onTextureId,
  ) {
    if (!_backend.isSupported) {
      return;
    }
    _sessionId = sessionId;
    _display = d;

    _backend.createTexture().then((handle) async {
      if (handle == null) {
        return;
      }
      if (_disposed) {
        await _backend.destroyTexture(handle.textureId, handle.outputPtr);
        return;
      }
      _textureId = handle.textureId;
      _outputPtr = handle.outputPtr;
      onTextureId(d, handle.textureId);
      _backend.registerGpuTexture(sessionId, d, handle.outputPtr);
      debugPrint(
          "create gpu texture: peerId: $peerId display:$_display, textureId:${handle.textureId}, output:${handle.outputPtr}");
    }, onError: (err) {
      debugPrint("Failed to register gpu texture:$err");
    });
  }

  void beginDestroy(bool unregisterTexture) {
    _disposed = true;
    if (unregisterTexture && !_unregistered && _sessionId != null) {
      _unregistered = true;
      _backend.registerGpuTexture(_sessionId!, _display, 0);
    }
  }

  Future<void> destroy(bool unregisterTexture, {String peerId = ''}) async {
    beginDestroy(unregisterTexture);
    // must stop texture render, render unregistered texture cause crash
    if (!_destroying && _sessionId != null && _textureId != -1) {
      _destroying = true;
      final textureId = _textureId;
      final outputPtr = _outputPtr;
      _textureId = -1;
      _outputPtr = 0;
      if (unregisterTexture) {
        // sleep for a while to avoid the texture is used after it's unregistered.
        await _backend.unregisterGraceDelay();
      }
      await _backend.destroyTexture(textureId, outputPtr);
      _destroying = false;
      debugPrint(
          "destroy gpu texture: peerId: $peerId display:$_display, textureId:$textureId, output:$outputPtr");
    }
  }
}

class _Control {
  RxInt textureID = (-1).obs;

  int _rgbaTextureId = -1;
  int get rgbaTextureId => _rgbaTextureId;
  int _gpuTextureId = -1;
  int get gpuTextureId => _gpuTextureId;
  bool _isGpuTexture = false;
  bool get isGpuTexture => _isGpuTexture;

  setTextureType({bool gpuTexture = false}) {
    _isGpuTexture = gpuTexture;
    textureID.value = _isGpuTexture ? gpuTextureId : rgbaTextureId;
  }

  setRgbaTextureId(int id) {
    _rgbaTextureId = id;
    textureID.value = _isGpuTexture ? gpuTextureId : rgbaTextureId;
  }

  setGpuTextureId(int id) {
    _gpuTextureId = id;
    textureID.value = _isGpuTexture ? gpuTextureId : rgbaTextureId;
  }
}

class TextureModel {
  final WeakReference<FFI>? parent;
  final Map<int, _Control> _control = {};
  final Map<int, _PixelbufferTexture> _pixelbufferRenderTextures = {};
  final Map<int, _GpuTexture> _gpuRenderTextures = {};
  final PixelbufferTextureBackend? _pixelbufferBackend;
  final GpuTextureBackend? _gpuBackend;
  final bool _enableGpuTexture;
  bool _disposed = false;

  TextureModel(WeakReference<FFI> this.parent)
      : _pixelbufferBackend = null,
        _gpuBackend = null,
        _enableGpuTexture = true;

  @visibleForTesting
  TextureModel.forTest({
    required PixelbufferTextureBackend pixelbufferBackend,
    GpuTextureBackend? gpuBackend,
    this.parent,
    bool? enableGpuTexture,
  })  : _pixelbufferBackend = pixelbufferBackend,
        _gpuBackend = gpuBackend,
        _enableGpuTexture = enableGpuTexture ?? (gpuBackend != null);

  setTextureType({required int display, required bool gpuTexture}) {
    debugPrint("setTextureType: display=$display, isGpuTexture=$gpuTexture");
    ensureControl(display);
    _control[display]?.setTextureType(gpuTexture: gpuTexture);
    // For versions that do not support multiple displays, the display parameter is always 0, need set type of current display
    final ffi = parent?.target;
    if (ffi == null) return;
    if (!ffi.ffiModel.pi.isSupportMultiDisplay) {
      final currentDisplay = CurrentDisplayState.find(ffi.id).value;
      if (currentDisplay != display) {
        debugPrint(
            "setTextureType: currentDisplay=$currentDisplay, isGpuTexture=$gpuTexture");
        ensureControl(currentDisplay);
        _control[currentDisplay]?.setTextureType(gpuTexture: gpuTexture);
      }
    }
  }

  setRgbaTextureId({required int display, required int id}) {
    if (_disposed) return;
    ensureControl(display);
    _control[display]?.setRgbaTextureId(id);
  }

  setGpuTextureId({required int display, required int id}) {
    if (_disposed) return;
    ensureControl(display);
    _control[display]?.setGpuTextureId(id);
  }

  RxInt getTextureId(int display) {
    ensureControl(display);
    return _control[display]!.textureID;
  }

  updateCurrentDisplay(int curDisplay) {
    if (isWeb || _disposed) return;
    final ffi = parent?.target;
    if (ffi == null) return;
    final displayCount = curDisplay == kAllDisplayValue
        ? ffi.ffiModel.pi.getCurDisplays().length
        : ffi.ffiModel.pi.displays.length;
    updateCurrentDisplayWithSession(
      curDisplay: curDisplay,
      displayCount: displayCount,
      sessionId: ffi.sessionId,
      peerId: ffi.id,
      ffi: ffi,
    );
  }

  @visibleForTesting
  void updateCurrentDisplayWithSession({
    required int curDisplay,
    required int displayCount,
    required SessionID sessionId,
    required String peerId,
    FFI? ffi,
  }) {
    if (isWeb || _disposed) return;
    if (curDisplay < 0 && curDisplay != kAllDisplayValue) return;

    void tryCreateTexture(int idx) {
      if (!_pixelbufferRenderTextures.containsKey(idx)) {
        final renderTexture = _PixelbufferTexture(_pixelbufferBackend);
        _pixelbufferRenderTextures[idx] = renderTexture;
        renderTexture.create(
          idx,
          sessionId,
          peerId,
          (display, id) => setRgbaTextureId(display: display, id: id),
        );
      }
      if (_enableGpuTexture && !_gpuRenderTextures.containsKey(idx)) {
        final renderTexture = _GpuTexture(_gpuBackend);
        _gpuRenderTextures[idx] = renderTexture;
        renderTexture.create(
          idx,
          sessionId,
          peerId,
          (display, id) => setGpuTextureId(display: display, id: id),
        );
      }
    }

    void tryRemoveTexture(int idx) {
      _control.remove(idx);
      final pixelbuffer = _pixelbufferRenderTextures.remove(idx);
      if (pixelbuffer != null) {
        pixelbuffer.destroy(true, peerId: peerId);
      }
      final gpu = _gpuRenderTextures.remove(idx);
      if (gpu != null) {
        gpu.destroy(true, peerId: peerId);
      }
    }

    final existingKeys = <int>{
      ..._pixelbufferRenderTextures.keys,
      ..._gpuRenderTextures.keys,
    };

    if (curDisplay == kAllDisplayValue) {
      for (var i = 0; i < displayCount; i++) {
        tryCreateTexture(i);
      }
      for (final idx in existingKeys) {
        if (idx >= displayCount) {
          tryRemoveTexture(idx);
        }
      }
    } else {
      tryCreateTexture(curDisplay);
      for (final idx in existingKeys) {
        if (idx != curDisplay) {
          tryRemoveTexture(idx);
        }
      }
    }
  }

  Future<void> _disposeAllTextures(bool closeSession) async {
    _disposed = true;
    final peerId = parent?.target?.id ?? '';
    final pixelbufferTextures = _pixelbufferRenderTextures.values.toList();
    final gpuTextures = _gpuRenderTextures.values.toList();
    _pixelbufferRenderTextures.clear();
    _gpuRenderTextures.clear();
    _control.clear();

    // Synchronously unregister all active native pointers before sessionClose.
    for (final texture in pixelbufferTextures) {
      texture.beginDestroy(closeSession);
    }
    for (final texture in gpuTextures) {
      texture.beginDestroy(closeSession);
    }
    for (final texture in pixelbufferTextures) {
      await texture.destroy(closeSession, peerId: peerId);
    }
    for (final texture in gpuTextures) {
      await texture.destroy(closeSession, peerId: peerId);
    }
  }

  onRemotePageDispose(bool closeSession) async {
    await _disposeAllTextures(closeSession);
  }

  onViewCameraPageDispose(bool closeSession) async {
    await _disposeAllTextures(closeSession);
  }

  ensureControl(int display) {
    var ctl = _control[display];
    if (ctl == null) {
      ctl = _Control();
      _control[display] = ctl;
    }
  }
}
