import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_hbb/consts.dart';
import 'package:get/get.dart';

import '../common.dart';
import '../common/vibe_mobile_host_channel.dart';
import './platform_model.dart';

/// Local option keys controlling the mobile native underlay canvas pipeline
/// (iOS `CAMetalLayer` / Android GLES 3.0 `SurfaceView`).
const String kOptionVibeIosNativeMetalCanvas = 'vibe-ios-native-metal-canvas';
const String kOptionVibeIosMetalCasStrength = 'vibe-metal-cas-strength';
const String kOptionVibeIosMetalScalingFilter = 'vibe-metal-scaling-filter';

/// Reads `vibe-ios-native-metal-canvas` from local options. Defaults to `true`
/// unless explicitly set to `"N"` (case-insensitive).
bool isVibeIosNativeMetalCanvasOptionEnabled({
  String Function(String key)? reader,
}) {
  try {
    final raw = reader != null
        ? reader(kOptionVibeIosNativeMetalCanvas)
        : bind.mainGetLocalOption(key: kOptionVibeIosNativeMetalCanvas);
    return raw.trim().toUpperCase() != 'N';
  } catch (_) {
    return true;
  }
}

/// Reads `vibe-android-native-gl-canvas` from local options. Defaults to `true`
/// unless explicitly set to `"N"` (case-insensitive).
bool isVibeAndroidNativeGlCanvasOptionEnabled({
  String Function(String key)? reader,
}) {
  try {
    final raw = reader != null
        ? reader(kOptionVibeAndroidNativeGlCanvas)
        : bind.mainGetLocalOption(key: kOptionVibeAndroidNativeGlCanvas);
    return raw.trim().toUpperCase() != 'N';
  } catch (_) {
    return true;
  }
}

/// Resolves the active mobile native underlay canvas option for the current platform.
bool isVibeMobileNativeCanvasOptionEnabled({
  bool? androidOverride,
  String Function(String key)? reader,
}) {
  final useAndroid = androidOverride ?? isAndroid;
  return useAndroid
      ? isVibeAndroidNativeGlCanvasOptionEnabled(reader: reader)
      : isVibeIosNativeMetalCanvasOptionEnabled(reader: reader);
}

/// Parses `vibe-metal-cas-strength` (`"0".."50"`) into `[0.0, 0.5]`.
double parseVibeIosMetalCasStrength(String raw) {
  final parsed = double.tryParse(raw.trim());
  if (parsed == null || !parsed.isFinite) {
    return 0.0;
  }
  final clampedPct = parsed.clamp(0.0, 50.0);
  return clampedPct / 100.0;
}

/// Parses `vibe-metal-scaling-filter` (`"bicubic"` | `"bilinear"`).
String parseVibeIosMetalScalingFilter(String raw) {
  final normalized = raw.trim().toLowerCase();
  return normalized == 'bilinear' ? 'bilinear' : 'bicubic';
}

/// Normalizes legacy iOS native Metal local options on app startup after
/// removing the developer Metal / scaling / CAS UI controls from production
/// iOS builds (IOS-15).
///
/// Restores users upgrading from older TestFlight builds who had persisted
/// `vibe-ios-native-metal-canvas = "N"` (or non-default scaling / CAS overrides
/// with no remaining UI to reset them) back to the production zero-copy Metal
/// defaults so Rust `LocalConfig` and Flutter `IosRenderTextureController`
/// remain aligned with the UI's always-on Metal assumption.
Future<void> normalizeLegacyVibeIosMetalOptions({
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

  final rawMetal = readOption(kOptionVibeIosNativeMetalCanvas).toUpperCase();
  if (rawMetal == 'N') {
    await writeOption(kOptionVibeIosNativeMetalCanvas, 'Y');
  }

  final rawFilter = readOption(kOptionVibeIosMetalScalingFilter).toLowerCase();
  if (rawFilter.isNotEmpty && rawFilter != 'bicubic') {
    await writeOption(kOptionVibeIosMetalScalingFilter, 'bicubic');
  }

  final rawCas = readOption(kOptionVibeIosMetalCasStrength);
  if (rawCas.isNotEmpty && parseVibeIosMetalCasStrength(rawCas) != 0.0) {
    await writeOption(kOptionVibeIosMetalCasStrength, '0');
  }
}

/// Pure activation gate for the mobile native underlay canvas
/// (iOS `CAMetalLayer` or Android GLES 3.0 `SurfaceView`).
bool shouldUseVibeIosNativeMetalCanvas({
  required bool isIOSHost,
  bool isAndroidHost = false,
  required bool optionEnabled,
  required bool gpuTextureSupported,
  required bool isGpuTextureActive,
  required bool hasReadyMetalHandle,
  required bool isPeerInfoSet,
  required bool isWaitingForFirstImage,
  bool isDisconnectOverlayActive = false,
  bool isSoftFallbackActive = false,
}) {
  if (!isIOSHost && !isAndroidHost) {
    return false;
  }
  if (!optionEnabled || !gpuTextureSupported) {
    return false;
  }
  if (!isGpuTextureActive || !hasReadyMetalHandle) {
    return false;
  }
  if (!isPeerInfoSet ||
      isWaitingForFirstImage ||
      isDisconnectOverlayActive ||
      isSoftFallbackActive) {
    return false;
  }
  return true;
}

/// Pure gate indicating whether the remote session currently has a live video
/// frame (either software RGBA `ImageModel.image` or an active mobile zero-copy
/// native underlay texture frame) so mobile pinch-zoom, mouse-mode cursor pan,
/// and canvas config persistence remain functional when `imageModel.image == null`.
bool resolveVibeHasActiveVideoFrame({
  required bool hasSoftImage,
  required bool isIOSHost,
  bool isAndroidHost = false,
  required bool isIosGpuTextureActive,
  required bool isPeerInfoSet,
}) {
  return hasSoftImage ||
      ((isIOSHost || isAndroidHost) && isIosGpuTextureActive && isPeerInfoSet);
}

/// Pure routing decision for `EventToUI_Texture` so mobile platforms (iOS & Android)
/// ALWAYS route to `iosRenderTexture` and NEVER fall through to desktop `textureModel`.
bool shouldRouteTextureEventToMobileNativeCanvas({
  required bool isIOSHost,
  required bool isAndroidHost,
}) {
  return isIOSHost || isAndroidHost;
}

/// Lower overshoot multiplier allowed during active pinch-zoom rubber-banding
/// below the steady-state fit scale `s_fit` (`docs/viberemote/ios/remote-ux-v2-spec.md` §3.6).
const double kVibeIosPinchOvershootFactor = 0.72;

/// Computes mobile pinch-zoom bounds from viewport and active frame dimensions
/// (`docs/viberemote/ios/remote-ux-v2-spec.md` §3.6):
/// - `minScale`: steady-state fit scale `s_fit = min(W_v / W_d, H_v / H_d)`
/// - `minOvershootScale`: rubber-band overshoot floor `0.72 * s_fit`
/// - `maxScale`: `max(1.5, max(W_v / W_d, H_v / H_d))`
///
/// Supports iOS zero-copy mode where `ImageModel.image == null` and dimensions
/// come from `CanvasModel.getDisplayWidth()` / `getDisplayHeight()`.
({double minScale, double minOvershootScale, double maxScale})
    resolveVibeMobileScaleBounds({
  required double viewportWidth,
  required double viewportHeight,
  required double frameWidth,
  required double frameHeight,
}) {
  if (!viewportWidth.isFinite ||
      !viewportHeight.isFinite ||
      !frameWidth.isFinite ||
      !frameHeight.isFinite ||
      viewportWidth <= 0.0 ||
      viewportHeight <= 0.0 ||
      frameWidth <= 0.0 ||
      frameHeight <= 0.0) {
    return (minScale: 1.5, minOvershootScale: 1.5, maxScale: 1.5);
  }
  final xscale = viewportWidth / frameWidth;
  final yscale = viewportHeight / frameHeight;
  final fitScale = math.min(xscale, yscale);
  return (
    minScale: fitScale,
    minOvershootScale: fitScale * kVibeIosPinchOvershootFactor,
    maxScale: math.max(1.5, math.max(xscale, yscale)),
  );
}

/// Immutable layout payload sent to `vibeIosUpdateMetalCanvasLayout`.
class VibeIosMetalCanvasLayoutParams {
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

  const VibeIosMetalCanvasLayoutParams({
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

  static const VibeIosMetalCanvasLayoutParams hidden =
      VibeIosMetalCanvasLayoutParams(visible: false);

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
    VibeIosMetalCanvasLayoutParams other, {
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
/// iOS `CAMetalLayer` underlay matching mobile `ImagePaint` geometry.
VibeIosMetalCanvasLayoutParams computeVibeIosMetalCanvasLayout({
  required bool visible,
  required double viewportX,
  required double viewportY,
  required double viewportWidth,
  required double viewportHeight,
  required double displayWidth,
  required double displayHeight,
  required double canvasX,
  required double canvasY,
  required double renderScale,
  double adjustY = 0.0,
  required double devicePixelRatio,
}) {
  if (!visible ||
      !viewportX.isFinite ||
      !viewportY.isFinite ||
      !viewportWidth.isFinite ||
      !viewportHeight.isFinite ||
      !displayWidth.isFinite ||
      !displayHeight.isFinite ||
      !canvasX.isFinite ||
      !canvasY.isFinite ||
      !renderScale.isFinite ||
      !adjustY.isFinite ||
      viewportWidth < 1.0 ||
      viewportHeight < 1.0 ||
      displayWidth < 1.0 ||
      displayHeight < 1.0 ||
      renderScale <= 0.0) {
    return VibeIosMetalCanvasLayoutParams.hidden;
  }

  final contentWidth = displayWidth * renderScale;
  final contentHeight = displayHeight * renderScale;
  if (!contentWidth.isFinite ||
      !contentHeight.isFinite ||
      contentWidth < 1.0 ||
      contentHeight < 1.0) {
    return VibeIosMetalCanvasLayoutParams.hidden;
  }

  final effectiveDpr =
      (devicePixelRatio.isFinite && devicePixelRatio > 0.0)
          ? devicePixelRatio
          : 1.0;
  final physicalScale = (renderScale * effectiveDpr).clamp(0.05, 16.0);

  return VibeIosMetalCanvasLayoutParams(
    visible: true,
    x: viewportX < 0.0 ? 0.0 : viewportX,
    y: viewportY < 0.0 ? 0.0 : viewportY,
    width: viewportWidth,
    height: viewportHeight,
    viewportWidth: viewportWidth,
    viewportHeight: viewportHeight,
    contentOffsetX: canvasX,
    contentOffsetY: canvasY + adjustY,
    contentWidth: contentWidth,
    contentHeight: contentHeight,
    physicalScale: physicalScale,
  );
}

/// Platform backend abstraction for the iOS native `CAMetalLayer` canvas,
/// injectable for headless unit tests.
@visibleForTesting
abstract class IosMetalCanvasBackend {
  bool get isSupported;
  Future<int?> createCanvas();
  Future<bool> updateLayout(
    int outputPtr,
    VibeIosMetalCanvasLayoutParams layout,
  );
  Future<bool> setShaderOptions(
    int outputPtr, {
    String? filter,
    double? casStrength,
  });
  Future<bool> destroyCanvas(int outputPtr);
  void registerGpuTexture(SessionID sessionId, int display, int ptr);
}

class _DefaultIosMetalCanvasBackend implements IosMetalCanvasBackend {
  MethodChannel get _hostChannel => VibeMobileHostChannel.hostChannel;

  String _method(String capability) =>
      VibeMobileHostChannel.resolveMethodName(capability, android: isAndroid);

  @override
  bool get isSupported {
    try {
      return bind.mainHasGpuTextureRender();
    } catch (_) {
      return false;
    }
  }

  @override
  Future<int?> createCanvas() async {
    try {
      final res =
          await _hostChannel.invokeMethod<dynamic>(_method('createNativeCanvas'));
      if (res is Map) {
        final rawOutputPtr = res['outputPtr'];
        if (rawOutputPtr is int && rawOutputPtr != 0) {
          return rawOutputPtr;
        }
      }
      return null;
    } on MissingPluginException {
      return null;
    } on PlatformException catch (err) {
      debugPrint('Failed to create mobile native canvas: $err');
      return null;
    }
  }

  @override
  Future<bool> updateLayout(
    int outputPtr,
    VibeIosMetalCanvasLayoutParams layout,
  ) async {
    if (outputPtr == 0) {
      return false;
    }
    try {
      final ok = await _hostChannel.invokeMethod<dynamic>(
        _method('updateNativeCanvasLayout'),
        layout.toMethodArguments(outputPtr),
      );
      return ok == true;
    } on MissingPluginException {
      return false;
    } on PlatformException catch (err) {
      debugPrint('Failed to update mobile native canvas layout: $err');
      return false;
    }
  }

  @override
  Future<bool> setShaderOptions(
    int outputPtr, {
    String? filter,
    double? casStrength,
  }) async {
    if (outputPtr == 0) {
      return false;
    }
    final args = <String, dynamic>{'outputPtr': outputPtr};
    if (filter != null) {
      args['filter'] = parseVibeIosMetalScalingFilter(filter);
    }
    if (casStrength != null && casStrength.isFinite) {
      args['casStrength'] = casStrength.clamp(0.0, 0.5);
    }
    try {
      final ok = await _hostChannel.invokeMethod<dynamic>(
        _method('setNativeCanvasShaderOptions'),
        args,
      );
      return ok == true;
    } on MissingPluginException {
      return false;
    } on PlatformException catch (err) {
      debugPrint('Failed to set mobile native canvas shader options: $err');
      return false;
    }
  }

  @override
  Future<bool> destroyCanvas(int outputPtr) async {
    if (outputPtr == 0) {
      return false;
    }
    try {
      final ok = await _hostChannel.invokeMethod<dynamic>(
        _method('destroyNativeCanvas'),
        <String, int>{'outputPtr': outputPtr},
      );
      return ok == true;
    } on MissingPluginException {
      return false;
    } on PlatformException catch (err) {
      debugPrint('Failed to destroy mobile native canvas: $err');
      return false;
    }
  }

  @override
  void registerGpuTexture(SessionID sessionId, int display, int ptr) {
    platformFFI.registerGpuTexture(sessionId, display, ptr);
  }
}

/// Manages the single active iOS native `CAMetalLayer` zero-copy handle across
/// session lifecycle, display switches, H.265/VP9 codec hot-swaps, and the
/// `vibe-ios-native-metal-canvas` escape switch.
class IosRenderTextureController {
  final IosMetalCanvasBackend _backend;
  final bool Function()? _optionReader;
  final String Function(String key)? _localOptionReader;

  final RxBool optionEnabled = true.obs;
  final RxBool isGpuTextureActive = false.obs;
  final RxBool isSoftFallbackActive = false.obs;
  final RxInt activeOutputPtr = 0.obs;
  final RxInt activeDisplay = (-1).obs;

  SessionID? _sessionId;
  int _targetDisplay = 0;
  int _generation = 0;
  int? _creatingForDisplay;
  bool _attached = false;
  bool _disposed = false;
  int _liveOutputPtr = 0;
  int _liveDisplay = -1;
  VibeIosMetalCanvasLayoutParams? _lastSentLayout;
  int _lastSentLayoutPtr = 0;

  IosRenderTextureController({
    IosMetalCanvasBackend? backend,
    bool Function()? optionReader,
    String Function(String key)? localOptionReader,
  })  : _backend = backend ?? _DefaultIosMetalCanvasBackend(),
        _optionReader = optionReader,
        _localOptionReader = localOptionReader {
    optionEnabled.value = _readOptionEnabled();
  }

  bool get isGpuTextureSupported => _backend.isSupported;

  bool get hasReadyMetalHandle => activeOutputPtr.value != 0;

  bool _readOptionEnabled() {
    if (_optionReader != null) {
      return _optionReader!();
    }
    return isVibeMobileNativeCanvasOptionEnabled(reader: _localOptionReader);
  }

  String _readLocalOption(String key) {
    try {
      return _localOptionReader != null
          ? _localOptionReader!(key)
          : bind.mainGetLocalOption(key: key);
    } catch (_) {
      return '';
    }
  }

  /// Attaches a new iOS remote desktop session. Safe to call repeatedly across
  /// mobile `gFFI` session reuse after [dispose].
  void attachSession({
    required SessionID sessionId,
    required String peerId,
    int display = 0,
  }) {
    final prevPtr = _liveOutputPtr;
    final prevDisplay = _liveDisplay;
    final prevSession = _sessionId;
    _generation++;
    _creatingForDisplay = null;
    _liveOutputPtr = 0;
    _liveDisplay = -1;
    _lastSentLayout = null;
    _lastSentLayoutPtr = 0;
    activeOutputPtr.value = 0;

    if (prevPtr != 0) {
      if (prevSession != null && prevDisplay >= 0) {
        _backend.registerGpuTexture(prevSession, prevDisplay, 0);
      }
      unawaited(_destroyHandleSafe(prevPtr));
    }

    _disposed = false;
    _attached = true;
    _sessionId = sessionId;
    _targetDisplay = display >= 0 ? display : 0;
    activeDisplay.value = _targetDisplay;
    isGpuTextureActive.value = false;
    isSoftFallbackActive.value = false;

    final enabled = _readOptionEnabled();
    optionEnabled.value = enabled;
    if (enabled && _backend.isSupported) {
      _startCreateForDisplay(_targetDisplay);
    }
  }

  /// Switches the active display handle on iOS when the user or remote host
  /// changes the focused monitor.
  void updateCurrentDisplay(int display) {
    if (_disposed || !_attached) {
      return;
    }
    if (display < 0 || display == kAllDisplayValue) {
      return;
    }
    if (display == _targetDisplay &&
        (_liveOutputPtr != 0 || _creatingForDisplay == display)) {
      return;
    }
    _targetDisplay = display;
    activeDisplay.value = display;
    isGpuTextureActive.value = false;
    isSoftFallbackActive.value = false;
    unawaited(_teardownActiveHandle());
    if (optionEnabled.value && _backend.isSupported) {
      _startCreateForDisplay(display);
    }
  }

  /// Handles `EventToUI_Texture` emitted by Rust Core on iOS.
  void onGpuTextureEvent(int display, bool isGpu) {
    if (_disposed || !_attached) {
      return;
    }
    if (isGpu) {
      if (!optionEnabled.value) {
        if (isGpuTextureActive.value) {
          isGpuTextureActive.value = false;
        }
        return;
      }
      if (isSoftFallbackActive.value) {
        isSoftFallbackActive.value = false;
      }
      if (!isGpuTextureActive.value) {
        isGpuTextureActive.value = true;
      }
    } else {
      if (isGpuTextureActive.value) {
        isGpuTextureActive.value = false;
      }
      unawaited(hideAll());
    }
  }

  /// Handles `EventToUI_Rgba` emitted by Rust Core on iOS (VP9 I444 / VP8 / AV1
  /// / software fallback), immediately hiding the Metal underlay so Flutter's
  /// `ImagePaint` renders software frames without occlusion.
  void onSoftRgbaEvent(int display) {
    if (_disposed || !_attached) {
      return;
    }
    if (!isSoftFallbackActive.value) {
      isSoftFallbackActive.value = true;
    }
    if (isGpuTextureActive.value) {
      isGpuTextureActive.value = false;
    }
    unawaited(hideAll());
  }

  /// Re-reads `vibe-ios-native-metal-canvas` and hot-swaps between zero-copy
  /// Metal underlay and `ImagePaint` fallback immediately.
  void refreshOption() {
    final enabled = _readOptionEnabled();
    if (optionEnabled.value == enabled) {
      return;
    }
    optionEnabled.value = enabled;
    if (_disposed || !_attached) {
      return;
    }
    if (!enabled) {
      isGpuTextureActive.value = false;
      unawaited(_teardownActiveHandle());
    } else {
      isSoftFallbackActive.value = false;
      if (_backend.isSupported &&
          _liveOutputPtr == 0 &&
          _creatingForDisplay == null) {
        _startCreateForDisplay(_targetDisplay);
      }
    }
  }

  Future<void> syncShaderOptionsFromLocalConfig({
    String Function(String key)? reader,
  }) async {
    if (_disposed || _liveOutputPtr == 0) {
      return;
    }
    String readKey(String key) {
      if (reader != null) {
        try {
          return reader(key);
        } catch (_) {
          return '';
        }
      }
      return _readLocalOption(key);
    }

    final filter = parseVibeIosMetalScalingFilter(
      readKey(kOptionVibeIosMetalScalingFilter),
    );
    final casStrength = parseVibeIosMetalCasStrength(
      readKey(kOptionVibeIosMetalCasStrength),
    );
    await setShaderOptions(filter: filter, casStrength: casStrength);
  }

  Future<bool> setShaderOptions({
    String? filter,
    double? casStrength,
  }) async {
    if (_disposed || _liveOutputPtr == 0) {
      return false;
    }
    final normalizedFilter =
        filter != null ? parseVibeIosMetalScalingFilter(filter) : null;
    final normalizedCas = (casStrength != null && casStrength.isFinite)
        ? casStrength.clamp(0.0, 0.5)
        : null;
    return _backend.setShaderOptions(
      _liveOutputPtr,
      filter: normalizedFilter,
      casStrength: normalizedCas,
    );
  }

  Future<bool> syncLayout(VibeIosMetalCanvasLayoutParams layout) async {
    if (_disposed || _liveOutputPtr == 0) {
      return false;
    }
    final ptr = _liveOutputPtr;
    if (_lastSentLayoutPtr == ptr &&
        _lastSentLayout != null &&
        _lastSentLayout!.approximatelyEquals(layout)) {
      return true;
    }
    _lastSentLayout = layout;
    _lastSentLayoutPtr = ptr;
    final ok = await _backend.updateLayout(ptr, layout);
    if (!ok && _lastSentLayoutPtr == ptr) {
      _lastSentLayout = null;
    }
    return ok;
  }

  Future<void> hideAll() async {
    final ptr = _liveOutputPtr;
    if (ptr == 0) {
      return;
    }
    if (_lastSentLayoutPtr == ptr &&
        _lastSentLayout != null &&
        !_lastSentLayout!.visible) {
      return;
    }
    await syncLayout(VibeIosMetalCanvasLayoutParams.hidden);
  }

  Future<void> dispose() async {
    _disposed = true;
    _attached = false;
    isGpuTextureActive.value = false;
    isSoftFallbackActive.value = false;
    await _teardownActiveHandle();
    _sessionId = null;
  }

  void _startCreateForDisplay(int display) {
    final sessionId = _sessionId;
    if (sessionId == null) {
      return;
    }
    final gen = ++_generation;
    _creatingForDisplay = display;

    _backend.createCanvas().then((outputPtr) async {
      if (_creatingForDisplay == display && gen == _generation) {
        _creatingForDisplay = null;
      }
      if (outputPtr == null || outputPtr == 0) {
        return;
      }
      if (_disposed || !_attached || gen != _generation || !optionEnabled.value) {
        await _backend.destroyCanvas(outputPtr);
        return;
      }

      // Clear native `awaitingInitialLayout` transparency until RemotePage
      // confirms all invariants and sends visible geometry.
      await _backend.updateLayout(
        outputPtr,
        VibeIosMetalCanvasLayoutParams.hidden,
      );
      if (_disposed || !_attached || gen != _generation || !optionEnabled.value) {
        await _backend.destroyCanvas(outputPtr);
        return;
      }

      final filter = parseVibeIosMetalScalingFilter(
        _readLocalOption(kOptionVibeIosMetalScalingFilter),
      );
      final casStrength = parseVibeIosMetalCasStrength(
        _readLocalOption(kOptionVibeIosMetalCasStrength),
      );
      if (filter != 'bicubic' || casStrength > 0.0001) {
        await _backend.setShaderOptions(
          outputPtr,
          filter: filter,
          casStrength: casStrength,
        );
        if (_disposed ||
            !_attached ||
            gen != _generation ||
            !optionEnabled.value) {
          await _backend.destroyCanvas(outputPtr);
          return;
        }
      }

      _liveOutputPtr = outputPtr;
      _liveDisplay = display;
      _lastSentLayout = VibeIosMetalCanvasLayoutParams.hidden;
      _lastSentLayoutPtr = outputPtr;
      activeDisplay.value = display;
      activeOutputPtr.value = outputPtr;
      _backend.registerGpuTexture(sessionId, display, outputPtr);
    }, onError: (Object err) {
      if (_creatingForDisplay == display && gen == _generation) {
        _creatingForDisplay = null;
      }
      debugPrint('Failed to initialize iOS native Metal canvas: $err');
    });
  }

  Future<void> _teardownActiveHandle() async {
    _generation++;
    _creatingForDisplay = null;
    final ptr = _liveOutputPtr;
    final display = _liveDisplay;
    final sessionId = _sessionId;
    _liveOutputPtr = 0;
    _liveDisplay = -1;
    _lastSentLayout = null;
    _lastSentLayoutPtr = 0;
    activeOutputPtr.value = 0;
    if (ptr == 0) {
      return;
    }
    if (sessionId != null && display >= 0) {
      _backend.registerGpuTexture(sessionId, display, 0);
    }
    await _destroyHandleSafe(ptr);
  }

  Future<void> _destroyHandleSafe(int ptr) async {
    await _backend.updateLayout(ptr, VibeIosMetalCanvasLayoutParams.hidden);
    await _backend.destroyCanvas(ptr);
  }
}
