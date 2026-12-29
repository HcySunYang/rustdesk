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

/// Local option keys (mirrored in `libs/base/src/config/keys.rs`) controlling
/// the macOS native `CAMetalLayer` canvas pipeline (Phase 1K E2a).
const String kOptionVibeNativeMetalCanvas = 'vibe-native-metal-canvas';
const String kOptionVibeMetalCasStrength = 'vibe-metal-cas-strength';
const String kOptionVibeMetalScalingFilter = 'vibe-metal-scaling-filter';

/// Reads `vibe-native-metal-canvas` from local options. Defaults to `true`
/// unless explicitly set to `"N"` (case-insensitive).
bool isVibeNativeMetalCanvasOptionEnabled({
  String Function(String key)? reader,
}) {
  try {
    final raw = reader != null
        ? reader(kOptionVibeNativeMetalCanvas)
        : bind.mainGetLocalOption(key: kOptionVibeNativeMetalCanvas);
    return raw.trim().toUpperCase() != 'N';
  } catch (_) {
    return true;
  }
}

/// Parses `vibe-metal-cas-strength` (`"0".."50"`) into `[0.0, 0.5]`.
double parseVibeMetalCasStrength(String raw) {
  final parsed = double.tryParse(raw.trim());
  if (parsed == null || !parsed.isFinite) {
    return 0.0;
  }
  final clampedPct = parsed.clamp(0.0, 50.0);
  return clampedPct / 100.0;
}

/// Parses `vibe-metal-scaling-filter` (`"bicubic"` | `"bilinear"`).
String parseVibeMetalScalingFilter(String raw) {
  final normalized = raw.trim().toLowerCase();
  return normalized == 'bilinear' ? 'bilinear' : 'bicubic';
}

/// Normalizes legacy macOS native Metal local options on app startup after
/// removing the developer Metal / scaling / CAS UI controls from production
/// macOS builds (MAC-1).
///
/// Restores users upgrading from older test builds who had persisted
/// `vibe-native-metal-canvas = "N"` (or non-default scaling / CAS overrides
/// with no remaining UI to reset them) back to the production zero-copy Metal
/// defaults (`Y` / `bicubic` / `0`). Performs zero writes on clean installs or
/// already-default configurations.
Future<void> normalizeLegacyVibeMacOsMetalOptions({
  String Function(String key)? reader,
  Future<void> Function(String key, String value)? writer,
}) async {
  String readOption(String key) {
    try {
      return (reader != null
              ? reader(key)
              : bind.mainGetLocalOption(key: key))
          .trim();
    } catch (_) {
      return '';
    }
  }

  Future<void> writeOption(String key, String value) async {
    try {
      if (writer != null) {
        await writer(key, value);
      } else {
        await bind.mainSetLocalOption(key: key, value: value);
      }
    } catch (_) {
      // Best-effort: never block startup if local storage is unavailable.
    }
  }

  final rawMetal = readOption(kOptionVibeNativeMetalCanvas).toUpperCase();
  if (rawMetal == 'N') {
    await writeOption(kOptionVibeNativeMetalCanvas, 'Y');
  }

  final rawFilter = readOption(kOptionVibeMetalScalingFilter).toLowerCase();
  if (rawFilter.isNotEmpty && rawFilter != 'bicubic') {
    await writeOption(kOptionVibeMetalScalingFilter, 'bicubic');
  }

  final rawCas = readOption(kOptionVibeMetalCasStrength);
  if (rawCas.isNotEmpty && parseVibeMetalCasStrength(rawCas) != 0.0) {
    await writeOption(kOptionVibeMetalCasStrength, '0');
  }
}

/// Returns `true` when [physicalScale] sits inside the Metal shader's 1:1
/// physical pixel bypass band (`[0.999, 1.001]`), where scaling filters and
/// CAS sharpening are automatically skipped for bit-exact text output.
bool isVibePhysicalOneToOneScale(double? physicalScale) {
  if (physicalScale == null || !physicalScale.isFinite) {
    return false;
  }
  return physicalScale >= 0.999 && physicalScale <= 1.001;
}

/// Pure activation gate for the macOS native `CAMetalLayer` canvas (E2a §2.1).
///
/// Active **only** when all 5 invariants hold simultaneously:
/// 1. macOS desktop remote control window (`ConnType.defaultConn`);
/// 2. `vibe-native-metal-canvas != "N"` and GPU zero-copy texture supported;
/// 3. Single-display mode (`currentDisplay >= 0 && currentDisplay != kAllDisplayValue`);
/// 4. Hardware zero-copy texture mode active with a ready Metal Canvas handle;
/// 5. Current `RemotePage` is the active tab of its window and not in loading,
///    waiting-for-first-image, or disconnect/reconnect overlay state.
bool shouldUseVibeNativeMetalCanvas({
  required bool isMacOSHost,
  required bool isRemoteDesktopWindow,
  required bool optionEnabled,
  required bool gpuTextureSupported,
  required int currentDisplay,
  required bool isGpuTextureActive,
  required bool hasReadyMetalHandle,
  required bool isSelectedTab,
  required bool isPeerInfoSet,
  required bool isWaitingForFirstImage,
  bool isDisconnectOverlayActive = false,
}) {
  if (!isMacOSHost || !isRemoteDesktopWindow) {
    return false;
  }
  if (!optionEnabled || !gpuTextureSupported) {
    return false;
  }
  if (currentDisplay < 0 || currentDisplay == kAllDisplayValue) {
    return false;
  }
  if (!isGpuTextureActive || !hasReadyMetalHandle) {
    return false;
  }
  if (!isSelectedTab ||
      !isPeerInfoSet ||
      isWaitingForFirstImage ||
      isDisconnectOverlayActive) {
    return false;
  }
  return true;
}

/// Immutable layout payload sent to `vibeUpdateMetalCanvasLayout`.
class VibeMetalCanvasLayoutParams {
  final bool visible;
  final double x;
  final double y;
  final double width;
  final double height;
  final double viewportWidth;
  final double viewportHeight;
  final double contentOffsetX;
  final double contentOffsetY;
  final double contentWidth;
  final double contentHeight;
  final double physicalScale;

  const VibeMetalCanvasLayoutParams({
    required this.visible,
    this.x = 0.0,
    this.y = 0.0,
    this.width = 0.0,
    this.height = 0.0,
    this.viewportWidth = 0.0,
    this.viewportHeight = 0.0,
    this.contentOffsetX = 0.0,
    this.contentOffsetY = 0.0,
    this.contentWidth = 0.0,
    this.contentHeight = 0.0,
    this.physicalScale = 1.0,
  });

  static const VibeMetalCanvasLayoutParams hidden =
      VibeMetalCanvasLayoutParams(visible: false);

  Map<String, dynamic> toMethodArguments(int outputPtr) {
    if (!visible) {
      return <String, dynamic>{
        'outputPtr': outputPtr,
        'visible': false,
      };
    }
    return <String, dynamic>{
      'outputPtr': outputPtr,
      'visible': true,
      'x': x,
      'y': y,
      'width': width,
      'height': height,
      'viewportWidth': viewportWidth,
      'viewportHeight': viewportHeight,
      'contentOffsetX': contentOffsetX,
      'contentOffsetY': contentOffsetY,
      'contentWidth': contentWidth,
      'contentHeight': contentHeight,
      'physicalScale': physicalScale,
    };
  }

  bool approximatelyEquals(
    VibeMetalCanvasLayoutParams other, {
    double epsilon = 0.05,
  }) {
    if (visible != other.visible) {
      return false;
    }
    if (!visible) {
      return true;
    }
    return (x - other.x).abs() <= epsilon &&
        (y - other.y).abs() <= epsilon &&
        (width - other.width).abs() <= epsilon &&
        (height - other.height).abs() <= epsilon &&
        (viewportWidth - other.viewportWidth).abs() <= epsilon &&
        (viewportHeight - other.viewportHeight).abs() <= epsilon &&
        (contentOffsetX - other.contentOffsetX).abs() <= epsilon &&
        (contentOffsetY - other.contentOffsetY).abs() <= epsilon &&
        (contentWidth - other.contentWidth).abs() <= epsilon &&
        (contentHeight - other.contentHeight).abs() <= epsilon &&
        (physicalScale - other.physicalScale).abs() <= 0.0005;
  }
}

/// Computes exact logical viewport & content rect coordinates for the native
/// macOS `CAMetalLayer` underlay across Adaptive, Original/1:1, Custom zoom,
/// Scrollbar overflow, ScrollAuto panning, Fullscreen, and PiP modes.
VibeMetalCanvasLayoutParams computeVibeMetalCanvasLayout({
  required bool visible,
  required double viewportX,
  required double viewportY,
  required double viewportWidth,
  required double viewportHeight,
  required double displayWidth,
  required double displayHeight,
  required double renderScale,
  required double devicePixelRatio,
  required bool isScrollbarOverflowMode,
  required double canvasOffsetX,
  required double canvasOffsetY,
  double scrollOffsetX = 0.0,
  double scrollOffsetY = 0.0,
}) {
  if (!visible ||
      !viewportX.isFinite ||
      !viewportY.isFinite ||
      !viewportWidth.isFinite ||
      !viewportHeight.isFinite ||
      !displayWidth.isFinite ||
      !displayHeight.isFinite ||
      !renderScale.isFinite ||
      viewportWidth < 1.0 ||
      viewportHeight < 1.0 ||
      displayWidth < 1.0 ||
      displayHeight < 1.0 ||
      renderScale <= 0.0) {
    return VibeMetalCanvasLayoutParams.hidden;
  }

  final contentWidth = displayWidth * renderScale;
  final contentHeight = displayHeight * renderScale;
  if (!contentWidth.isFinite ||
      !contentHeight.isFinite ||
      contentWidth < 1.0 ||
      contentHeight < 1.0) {
    return VibeMetalCanvasLayoutParams.hidden;
  }

  final effectiveDpr =
      (devicePixelRatio.isFinite && devicePixelRatio > 0.0)
          ? devicePixelRatio
          : 1.0;
  final physicalScale = (renderScale * effectiveDpr).clamp(0.05, 16.0);

  final double contentOffsetX;
  final double contentOffsetY;
  if (isScrollbarOverflowMode) {
    if (viewportWidth < contentWidth) {
      final maxScrollX = contentWidth - viewportWidth;
      final clampedScrollX = scrollOffsetX.isFinite
          ? scrollOffsetX.clamp(0.0, maxScrollX)
          : 0.0;
      contentOffsetX = -clampedScrollX;
    } else {
      contentOffsetX = ((viewportWidth - contentWidth) ~/ 2).toDouble();
    }
    if (viewportHeight < contentHeight) {
      final maxScrollY = contentHeight - viewportHeight;
      final clampedScrollY = scrollOffsetY.isFinite
          ? scrollOffsetY.clamp(0.0, maxScrollY)
          : 0.0;
      contentOffsetY = -clampedScrollY;
    } else {
      contentOffsetY = ((viewportHeight - contentHeight) ~/ 2).toDouble();
    }
  } else {
    contentOffsetX = canvasOffsetX.isFinite ? canvasOffsetX : 0.0;
    contentOffsetY = canvasOffsetY.isFinite ? canvasOffsetY : 0.0;
  }

  return VibeMetalCanvasLayoutParams(
    visible: true,
    x: viewportX < 0.0 ? 0.0 : viewportX,
    y: viewportY < 0.0 ? 0.0 : viewportY,
    width: viewportWidth,
    height: viewportHeight,
    viewportWidth: viewportWidth,
    viewportHeight: viewportHeight,
    contentOffsetX: contentOffsetX,
    contentOffsetY: contentOffsetY,
    contentWidth: contentWidth,
    contentHeight: contentHeight,
    physicalScale: physicalScale,
  );
}

/// Per-window (isolate-scoped) coordinator tracking whether any active
/// `RemotePage` tab in the current macOS remote subwindow currently punches a
/// transparent hole for its native `CAMetalLayer` underlay.
class VibeNativeMetalHoleCoordinator {
  final Set<Object> _activePages = <Object>{};
  final RxBool isActive = false.obs;

  void setPageActive(Object pageToken, bool active) {
    final changed =
        active ? _activePages.add(pageToken) : _activePages.remove(pageToken);
    if (changed) {
      final next = _activePages.isNotEmpty;
      if (isActive.value != next) {
        isActive.value = next;
      }
    }
  }

  void clear() {
    if (_activePages.isEmpty && !isActive.value) {
      return;
    }
    _activePages.clear();
    isActive.value = false;
  }
}

/// Global isolate-scoped coordinator for the current macOS remote window.
final VibeNativeMetalHoleCoordinator vibeNativeMetalHoleCoordinator =
    VibeNativeMetalHoleCoordinator();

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
  final bool isNativeMetalCanvas;
  const GpuTextureHandle({
    required this.textureId,
    required this.outputPtr,
    this.isNativeMetalCanvas = false,
  });
}

@visibleForTesting
abstract class GpuTextureBackend {
  bool get isSupported;
  Future<GpuTextureHandle?> createTexture();
  Future<void> destroyTexture(int textureId, int outputPtr);
  void registerGpuTexture(SessionID sessionId, int display, int ptr);
  Future<void> unregisterGraceDelay();
}

@visibleForTesting
abstract class NativeMetalCanvasBackend implements GpuTextureBackend {
  Future<bool> updateMetalCanvasLayout(
    int outputPtr,
    VibeMetalCanvasLayoutParams layout,
  );
  Future<bool> setMetalCanvasShaderOptions(
    int outputPtr, {
    String? filter,
    double? casStrength,
  });
}

class _MacNativeMetalCanvasBackend implements NativeMetalCanvasBackend {
  static const MethodChannel _hostChannel = MethodChannel('viberemote/host');
  final GpuTextureBackend _fallbackBackend;
  final Map<int, VibeMetalCanvasLayoutParams> _lastSentLayouts = {};

  _MacNativeMetalCanvasBackend([GpuTextureBackend? fallbackBackend])
      : _fallbackBackend = fallbackBackend ?? _MacZeroCopyGpuTextureBackend();

  @override
  bool get isSupported => _fallbackBackend.isSupported;

  @override
  Future<GpuTextureHandle?> createTexture() async {
    try {
      final res =
          await _hostChannel.invokeMethod<dynamic>('vibeCreateMetalCanvas');
      if (res is Map) {
        final rawOutputPtr = res['outputPtr'];
        if (rawOutputPtr is int && rawOutputPtr != 0) {
          // Clear initial `awaitingInitialLayout` transparency until RemotePage
          // confirms all 5 activation invariants and sends visible geometry.
          await updateMetalCanvasLayout(
            rawOutputPtr,
            VibeMetalCanvasLayoutParams.hidden,
          );
          final filter = parseVibeMetalScalingFilter(
            _safeLocalOption(kOptionVibeMetalScalingFilter),
          );
          final casStrength = parseVibeMetalCasStrength(
            _safeLocalOption(kOptionVibeMetalCasStrength),
          );
          if (filter != 'bicubic' || casStrength > 0.0001) {
            await setMetalCanvasShaderOptions(
              rawOutputPtr,
              filter: filter,
              casStrength: casStrength,
            );
          }
          return GpuTextureHandle(
            textureId: -1,
            outputPtr: rawOutputPtr,
            isNativeMetalCanvas: true,
          );
        }
      }
    } on MissingPluginException {
      // Fall back to FlutterTexture zero-copy backend below.
    } on PlatformException catch (err) {
      debugPrint(
          'Failed to create macOS native Metal canvas, falling back to FlutterTexture: $err');
    }
    return _fallbackBackend.createTexture();
  }

  static String _safeLocalOption(String key) {
    try {
      return bind.mainGetLocalOption(key: key);
    } catch (_) {
      return '';
    }
  }

  @override
  Future<void> destroyTexture(int textureId, int outputPtr) async {
    _lastSentLayouts.remove(outputPtr);
    if (textureId == -1 && outputPtr != 0) {
      try {
        await _hostChannel.invokeMethod<dynamic>(
          'vibeDestroyMetalCanvas',
          <String, int>{'outputPtr': outputPtr},
        );
      } on MissingPluginException {
        // Host window may already be torn down.
      } on PlatformException catch (err) {
        debugPrint('Failed to destroy macOS native Metal canvas: $err');
      }
      return;
    }
    await _fallbackBackend.destroyTexture(textureId, outputPtr);
  }

  @override
  void registerGpuTexture(SessionID sessionId, int display, int ptr) {
    _fallbackBackend.registerGpuTexture(sessionId, display, ptr);
  }

  @override
  Future<void> unregisterGraceDelay() => Future<void>.value();

  @override
  Future<bool> updateMetalCanvasLayout(
    int outputPtr,
    VibeMetalCanvasLayoutParams layout,
  ) async {
    if (outputPtr == 0) {
      return false;
    }
    final previous = _lastSentLayouts[outputPtr];
    if (previous != null && previous.approximatelyEquals(layout)) {
      return true;
    }
    _lastSentLayouts[outputPtr] = layout;
    try {
      final ok = await _hostChannel.invokeMethod<dynamic>(
        'vibeUpdateMetalCanvasLayout',
        layout.toMethodArguments(outputPtr),
      );
      if (ok != true) {
        _lastSentLayouts.remove(outputPtr);
        return false;
      }
      return true;
    } on MissingPluginException {
      _lastSentLayouts.remove(outputPtr);
      return false;
    } on PlatformException catch (err) {
      _lastSentLayouts.remove(outputPtr);
      debugPrint('Failed to update macOS native Metal canvas layout: $err');
      return false;
    }
  }

  @override
  Future<bool> setMetalCanvasShaderOptions(
    int outputPtr, {
    String? filter,
    double? casStrength,
  }) async {
    if (outputPtr == 0) {
      return false;
    }
    final args = <String, dynamic>{'outputPtr': outputPtr};
    if (filter != null) {
      args['filter'] = parseVibeMetalScalingFilter(filter);
    }
    if (casStrength != null && casStrength.isFinite) {
      args['casStrength'] = casStrength.clamp(0.0, 0.5);
    }
    try {
      final ok = await _hostChannel.invokeMethod<dynamic>(
        'vibeSetMetalCanvasShaderOptions',
        args,
      );
      return ok == true;
    } on MissingPluginException {
      return false;
    } on PlatformException catch (err) {
      debugPrint('Failed to set macOS native Metal shader options: $err');
      return false;
    }
  }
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
  final bool preferNativeMetalCanvas;
  int _textureId = -1;
  int _outputPtr = 0;
  bool _isNativeMetalCanvas = false;
  SessionID? _sessionId;
  bool _destroying = false;
  bool _disposed = false;
  bool _unregistered = false;
  int _display = 0;

  _GpuTexture([
    GpuTextureBackend? backend,
    this.preferNativeMetalCanvas = false,
  ]) : _backend = backend ??
            (isMacOS
                ? _MacZeroCopyGpuTextureBackend()
                : _DefaultGpuTextureBackend());

  int get display => _display;
  int get outputPtr => _outputPtr;
  bool get isNativeMetalCanvas => _isNativeMetalCanvas;
  GpuTextureBackend get backend => _backend;

  void create(
    int d,
    SessionID sessionId,
    String peerId,
    void Function(int display, GpuTextureHandle handle) onHandleReady,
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
      _isNativeMetalCanvas = handle.isNativeMetalCanvas;
      onHandleReady(d, handle);
      _backend.registerGpuTexture(sessionId, d, handle.outputPtr);
      debugPrint(
          "create gpu texture: peerId: $peerId display:$_display, textureId:${handle.textureId}, output:${handle.outputPtr}, nativeMetal:${handle.isNativeMetalCanvas}");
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
    if (!_destroying &&
        _sessionId != null &&
        (_textureId != -1 || _outputPtr != 0)) {
      _destroying = true;
      final textureId = _textureId;
      final outputPtr = _outputPtr;
      _textureId = -1;
      _outputPtr = 0;
      _isNativeMetalCanvas = false;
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
  RxBool isGpuTextureRx = false.obs;
  RxInt metalCanvasOutputPtr = 0.obs;

  int _rgbaTextureId = -1;
  int get rgbaTextureId => _rgbaTextureId;
  int _gpuTextureId = -1;
  int get gpuTextureId => _gpuTextureId;
  bool _isGpuTexture = false;
  bool get isGpuTexture => _isGpuTexture;

  setTextureType({bool gpuTexture = false}) {
    _isGpuTexture = gpuTexture;
    isGpuTextureRx.value = gpuTexture;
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

  setMetalCanvasOutputPtr(int ptr) {
    metalCanvasOutputPtr.value = ptr;
  }
}

class TextureModel {
  final WeakReference<FFI>? parent;
  final Map<int, _Control> _control = {};
  final Map<int, _PixelbufferTexture> _pixelbufferRenderTextures = {};
  final Map<int, _GpuTexture> _gpuRenderTextures = {};
  final PixelbufferTextureBackend? _pixelbufferBackend;
  final GpuTextureBackend? _gpuBackend;
  final NativeMetalCanvasBackend? _nativeMetalBackend;
  final NativeMetalCanvasBackend? _ownedMacMetalBackend;
  final bool _enableGpuTexture;
  final bool _allowNativeMetal;
  final bool Function()? _nativeMetalOptionReader;
  final RxBool nativeMetalCanvasOptionEnabled = true.obs;
  int? _lastCurDisplay;
  int _lastDisplayCount = 0;
  SessionID? _lastSessionId;
  String _lastPeerId = '';
  bool _disposed = false;

  TextureModel(WeakReference<FFI> this.parent)
      : _pixelbufferBackend = null,
        _gpuBackend = null,
        _nativeMetalBackend = null,
        _ownedMacMetalBackend = isMacOS ? _MacNativeMetalCanvasBackend() : null,
        _enableGpuTexture = true,
        _allowNativeMetal = isMacOS,
        _nativeMetalOptionReader = null {
    nativeMetalCanvasOptionEnabled.value =
        isMacOS && isVibeNativeMetalCanvasOptionEnabled();
  }

  @visibleForTesting
  TextureModel.forTest({
    required PixelbufferTextureBackend pixelbufferBackend,
    GpuTextureBackend? gpuBackend,
    NativeMetalCanvasBackend? nativeMetalBackend,
    bool Function()? nativeMetalOptionReader,
    this.parent,
    bool? enableGpuTexture,
  })  : _pixelbufferBackend = pixelbufferBackend,
        _gpuBackend = gpuBackend,
        _nativeMetalBackend = nativeMetalBackend,
        _ownedMacMetalBackend = null,
        _enableGpuTexture =
            enableGpuTexture ?? (gpuBackend != null || nativeMetalBackend != null),
        _allowNativeMetal = nativeMetalBackend != null,
        _nativeMetalOptionReader = nativeMetalOptionReader {
    nativeMetalCanvasOptionEnabled.value = nativeMetalBackend != null &&
        (nativeMetalOptionReader?.call() ?? true);
  }

  NativeMetalCanvasBackend? get _resolvedNativeMetalBackend =>
      _nativeMetalBackend ?? _ownedMacMetalBackend;

  bool get isGpuTextureSupported {
    final metal = _resolvedNativeMetalBackend;
    if (metal != null) {
      return metal.isSupported;
    }
    if (_gpuBackend != null) {
      return _gpuBackend!.isSupported;
    }
    try {
      return bind.mainHasGpuTextureRender();
    } catch (_) {
      return false;
    }
  }

  bool _shouldUseNativeMetalBackend({
    required int curDisplay,
    FFI? ffi,
  }) {
    if (!_allowNativeMetal || _resolvedNativeMetalBackend == null) {
      return false;
    }
    if (curDisplay < 0 || curDisplay == kAllDisplayValue) {
      return false;
    }
    if (!nativeMetalCanvasOptionEnabled.value) {
      return false;
    }
    final resolvedFfi = ffi ?? parent?.target;
    if (resolvedFfi != null && resolvedFfi.connType != ConnType.defaultConn) {
      return false;
    }
    return true;
  }

  /// Refreshes `vibe-native-metal-canvas` local option and hot-swaps active
  /// GPU texture backends cleanly when the escape switch is toggled at runtime.
  void refreshNativeMetalCanvasOption() {
    if (_disposed || !_allowNativeMetal) {
      return;
    }
    final next = _nativeMetalOptionReader != null
        ? _nativeMetalOptionReader!()
        : isVibeNativeMetalCanvasOptionEnabled();
    if (nativeMetalCanvasOptionEnabled.value == next) {
      return;
    }
    nativeMetalCanvasOptionEnabled.value = next;
    final curDisplay = _lastCurDisplay;
    final sessionId = _lastSessionId;
    if (curDisplay != null && sessionId != null) {
      updateCurrentDisplayWithSession(
        curDisplay: curDisplay,
        displayCount: _lastDisplayCount,
        sessionId: sessionId,
        peerId: _lastPeerId,
        ffi: parent?.target,
      );
    }
  }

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

  RxBool getIsGpuTexture(int display) {
    ensureControl(display);
    return _control[display]!.isGpuTextureRx;
  }

  RxInt getMetalCanvasOutputPtr(int display) {
    ensureControl(display);
    return _control[display]!.metalCanvasOutputPtr;
  }

  Future<bool> syncMetalCanvasLayout({
    required int display,
    required VibeMetalCanvasLayoutParams layout,
  }) async {
    if (_disposed) {
      return false;
    }
    final gpu = _gpuRenderTextures[display];
    if (gpu == null || !gpu.isNativeMetalCanvas || gpu.outputPtr == 0) {
      return false;
    }
    final backend = gpu.backend;
    if (backend is NativeMetalCanvasBackend) {
      return backend.updateMetalCanvasLayout(gpu.outputPtr, layout);
    }
    return false;
  }

  Future<void> hideAllMetalCanvases() async {
    for (final gpu in _gpuRenderTextures.values) {
      if (gpu.isNativeMetalCanvas && gpu.outputPtr != 0) {
        final backend = gpu.backend;
        if (backend is NativeMetalCanvasBackend) {
          await backend.updateMetalCanvasLayout(
            gpu.outputPtr,
            VibeMetalCanvasLayoutParams.hidden,
          );
        }
      }
    }
  }

  Future<bool> setMetalCanvasShaderOptions({
    required int display,
    String? filter,
    double? casStrength,
  }) async {
    if (_disposed) {
      return false;
    }
    final gpu = _gpuRenderTextures[display];
    if (gpu == null || !gpu.isNativeMetalCanvas || gpu.outputPtr == 0) {
      return false;
    }
    final backend = gpu.backend;
    if (backend is NativeMetalCanvasBackend) {
      return backend.setMetalCanvasShaderOptions(
        gpu.outputPtr,
        filter: filter,
        casStrength: casStrength,
      );
    }
    return false;
  }

  /// Re-reads persisted `vibe-metal-scaling-filter` and
  /// `vibe-metal-cas-strength` local options and syncs them to any active
  /// native Metal Canvas handles (e.g. after switching tabs or focusing
  /// another remote window where global Metal options were changed).
  Future<void> syncMetalCanvasShaderOptionsFromLocalConfig({
    String Function(String key)? reader,
  }) async {
    if (_disposed ||
        !_allowNativeMetal ||
        !nativeMetalCanvasOptionEnabled.value) {
      return;
    }
    String safeRead(String key) {
      try {
        return reader != null ? reader(key) : bind.mainGetLocalOption(key: key);
      } catch (_) {
        return '';
      }
    }

    final filter = parseVibeMetalScalingFilter(
      safeRead(kOptionVibeMetalScalingFilter),
    );
    final casStrength = parseVibeMetalCasStrength(
      safeRead(kOptionVibeMetalCasStrength),
    );
    for (final gpu in _gpuRenderTextures.values) {
      if (gpu.isNativeMetalCanvas && gpu.outputPtr != 0) {
        final backend = gpu.backend;
        if (backend is NativeMetalCanvasBackend) {
          await backend.setMetalCanvasShaderOptions(
            gpu.outputPtr,
            filter: filter,
            casStrength: casStrength,
          );
        }
      }
    }
  }

  void _onGpuHandleReady(int display, GpuTextureHandle handle) {
    if (_disposed) return;
    ensureControl(display);
    if (handle.isNativeMetalCanvas) {
      _control[display]?.setGpuTextureId(-1);
      _control[display]?.setMetalCanvasOutputPtr(handle.outputPtr);
    } else {
      _control[display]?.setMetalCanvasOutputPtr(0);
      _control[display]?.setGpuTextureId(handle.textureId);
    }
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
    _lastCurDisplay = curDisplay;
    _lastDisplayCount = displayCount;
    _lastSessionId = sessionId;
    _lastPeerId = peerId;

    final wantNativeMetal = _shouldUseNativeMetalBackend(
      curDisplay: curDisplay,
      ffi: ffi,
    );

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
      if (_enableGpuTexture) {
        final existingGpu = _gpuRenderTextures[idx];
        if (existingGpu != null &&
            existingGpu.preferNativeMetalCanvas != wantNativeMetal) {
          _gpuRenderTextures.remove(idx);
          _control[idx]?.setMetalCanvasOutputPtr(0);
          _control[idx]?.setGpuTextureId(-1);
          existingGpu.destroy(true, peerId: peerId);
        }
        if (!_gpuRenderTextures.containsKey(idx)) {
          final backend = wantNativeMetal
              ? _resolvedNativeMetalBackend
              : _gpuBackend;
          final renderTexture = _GpuTexture(backend, wantNativeMetal);
          _gpuRenderTextures[idx] = renderTexture;
          renderTexture.create(
            idx,
            sessionId,
            peerId,
            _onGpuHandleReady,
          );
        }
      }
    }

    void tryRemoveTexture(int idx) {
      final removedControl = _control.remove(idx);
      removedControl?.setMetalCanvasOutputPtr(0);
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
    for (final ctl in _control.values) {
      ctl.setMetalCanvasOutputPtr(0);
    }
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
