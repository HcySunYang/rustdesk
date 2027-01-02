import 'package:flutter_hbb/common/vibe_mobile_host_channel.dart';
import 'package:flutter_hbb/consts.dart';
import 'package:flutter_hbb/models/ios_render_texture.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('AND-4 Android Native GLES 3.0 Canvas Routing & Escape Switch', () {
    test('vibe-android-native-gl-canvas option defaults enabled and honors N opt-out', () {
      expect(
        isVibeAndroidNativeGlCanvasOptionEnabled(reader: (_) => ''),
        isTrue,
      );
      expect(
        isVibeAndroidNativeGlCanvasOptionEnabled(reader: (_) => 'Y'),
        isTrue,
      );
      expect(
        isVibeAndroidNativeGlCanvasOptionEnabled(reader: (_) => 'N'),
        isFalse,
      );
      expect(
        isVibeAndroidNativeGlCanvasOptionEnabled(reader: (_) => ' n '),
        isFalse,
      );
      expect(
        isVibeMobileNativeCanvasOptionEnabled(
          androidOverride: true,
          reader: (key) => key == kOptionVibeAndroidNativeGlCanvas ? 'N' : 'Y',
        ),
        isFalse,
      );
      expect(
        isVibeMobileNativeCanvasOptionEnabled(
          androidOverride: false,
          reader: (key) => key == kOptionVibeAndroidNativeGlCanvas ? 'N' : 'Y',
        ),
        isTrue,
      );
    });

    test('VibeMobileHostChannel maps canvas methods symmetrically across Android & iOS', () {
      expect(
        VibeMobileHostChannel.resolveMethodName('createNativeCanvas', android: true),
        'createNativeCanvas',
      );
      expect(
        VibeMobileHostChannel.resolveMethodName('updateNativeCanvasLayout', android: true),
        'updateNativeCanvasLayout',
      );
      expect(
        VibeMobileHostChannel.resolveMethodName('setNativeCanvasShaderOptions', android: true),
        'setNativeCanvasShaderOptions',
      );
      expect(
        VibeMobileHostChannel.resolveMethodName('destroyNativeCanvas', android: true),
        'destroyNativeCanvas',
      );

      expect(
        VibeMobileHostChannel.resolveMethodName('createNativeCanvas', android: false),
        'vibeIosCreateMetalCanvas',
      );
      expect(
        VibeMobileHostChannel.resolveMethodName('updateNativeCanvasLayout', android: false),
        'vibeIosUpdateMetalCanvasLayout',
      );
      expect(
        VibeMobileHostChannel.resolveMethodName('setNativeCanvasShaderOptions', android: false),
        'vibeIosSetMetalCanvasShaderOptions',
      );
      expect(
        VibeMobileHostChannel.resolveMethodName('destroyNativeCanvas', android: false),
        'vibeIosDestroyMetalCanvas',
      );
    });

    test('EventToUI_Texture routing never falls into desktop textureModel on Android or iOS', () {
      expect(
        shouldRouteTextureEventToMobileNativeCanvas(
          isIOSHost: false,
          isAndroidHost: true,
        ),
        isTrue,
      );
      expect(
        shouldRouteTextureEventToMobileNativeCanvas(
          isIOSHost: true,
          isAndroidHost: false,
        ),
        isTrue,
      );
      expect(
        shouldRouteTextureEventToMobileNativeCanvas(
          isIOSHost: false,
          isAndroidHost: false,
        ),
        isFalse,
      );
    });

    test('Android native GL canvas activation gate & active video frame resolution', () {
      expect(
        shouldUseVibeIosNativeMetalCanvas(
          isIOSHost: false,
          isAndroidHost: true,
          optionEnabled: true,
          gpuTextureSupported: true,
          isGpuTextureActive: true,
          hasReadyMetalHandle: true,
          isPeerInfoSet: true,
          isWaitingForFirstImage: false,
        ),
        isTrue,
      );

      // Escape switch disabled forces software RGBA ImagePaint fallback.
      expect(
        shouldUseVibeIosNativeMetalCanvas(
          isIOSHost: false,
          isAndroidHost: true,
          optionEnabled: false,
          gpuTextureSupported: true,
          isGpuTextureActive: true,
          hasReadyMetalHandle: true,
          isPeerInfoSet: true,
          isWaitingForFirstImage: false,
        ),
        isFalse,
      );

      // Soft fallback active hides underlay canvas cleanly.
      expect(
        shouldUseVibeIosNativeMetalCanvas(
          isIOSHost: false,
          isAndroidHost: true,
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

      // Active video frame stays true on Android zero-copy GL canvas when ImageModel.image == null.
      expect(
        resolveVibeHasActiveVideoFrame(
          hasSoftImage: false,
          isIOSHost: false,
          isAndroidHost: true,
          isIosGpuTextureActive: true,
          isPeerInfoSet: true,
        ),
        isTrue,
      );
      expect(
        resolveVibeHasActiveVideoFrame(
          hasSoftImage: false,
          isIOSHost: false,
          isAndroidHost: false,
          isIosGpuTextureActive: true,
          isPeerInfoSet: true,
        ),
        isFalse,
      );
    });
  });
}
