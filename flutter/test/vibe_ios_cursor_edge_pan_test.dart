import 'dart:async';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_hbb/common/vibe_display_utils.dart';
import 'package:flutter_hbb/common/vibe_glass/vibe_glass_theme.dart';
import 'package:flutter_hbb/common/vibe_l10n/vibe_l10n.dart';
import 'package:flutter_hbb/common/vibe_quality.dart';
import 'package:flutter_hbb/consts.dart';
import 'package:flutter_hbb/mobile/widgets/vibe_ios_action_sheet.dart';
import 'package:flutter_hbb/mobile/widgets/vibe_ios_cursor_paint.dart';
import 'package:flutter_hbb/mobile/widgets/vibe_ios_touch_controller.dart';
import 'package:flutter_hbb/models/model.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:uuid/uuid.dart';

final _testSessionId = UuidValue('00000000-0000-4000-8000-0000000000e8');

class _FakeFFI implements FFI {
  _FakeFFI();

  @override
  ConnType connType = ConnType.defaultConn;

  @override
  UuidValue get sessionId => _testSessionId;

  @override
  late final FfiModel ffiModel = FfiModel(WeakReference(this));

  @override
  late final QualityMonitorModel qualityMonitorModel =
      QualityMonitorModel(WeakReference(this));

  @override
  late final CanvasModel canvasModel = CanvasModel(WeakReference(this));

  @override
  late final CursorModel cursorModel = CursorModel(WeakReference(this));

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeCursorModel extends CursorModel {
  _FakeCursorModel(
    super.parent, {
    required this.fakeImage,
    required this.fakeX,
    required this.fakeY,
    required this.fakeHotx,
    required this.fakeHoty,
  });

  final ui.Image fakeImage;
  final double fakeX;
  final double fakeY;
  final double fakeHotx;
  final double fakeHoty;

  @override
  ui.Image? get image => fakeImage;

  @override
  double get x => fakeX;

  @override
  double get y => fakeY;

  @override
  double get hotx => fakeHotx;

  @override
  double get hoty => fakeHoty;
}

class _FakeCanvasModel extends CanvasModel {
  _FakeCanvasModel(
    super.parent, {
    required this.fakeX,
    required this.fakeY,
    required this.fakeScale,
  });

  final double fakeX;
  final double fakeY;
  final double fakeScale;

  @override
  double get x => fakeX;

  @override
  double get y => fakeY;

  @override
  double get scale => fakeScale;

  @override
  double getAdjustY() => 0.0;
}

class _FakeTimer implements Timer {
  _FakeTimer(this.onFire, {this.isPeriodic = false});

  final void Function(_FakeTimer timer) onFire;
  final bool isPeriodic;
  bool _active = true;
  int _tick = 0;

  @override
  bool get isActive => _active;

  @override
  int get tick => _tick;

  void fire() {
    if (!_active) return;
    _tick++;
    if (!isPeriodic) {
      _active = false;
    }
    onFire(this);
  }

  @override
  void cancel() {
    _active = false;
  }
}

Future<ui.Image> _createSolidTestImage(int width, int height) {
  final completer = Completer<ui.Image>();
  final pixels = Uint8List(width * height * 4);
  for (var i = 0; i < pixels.length; i += 4) {
    pixels[i] = 255;
    pixels[i + 1] = 255;
    pixels[i + 2] = 255;
    pixels[i + 3] = 255;
  }
  ui.decodeImageFromPixels(
    pixels,
    width,
    height,
    ui.PixelFormat.rgba8888,
    completer.complete,
  );
  return completer.future;
}

Widget _wrapActionSheet(
  Widget child, {
  required Size size,
}) {
  return MaterialApp(
    theme: ThemeData(
      brightness: Brightness.light,
      extensions: const [VibeGlassTheme.light],
    ),
    home: MediaQuery(
      data: MediaQueryData(size: size),
      child: Scaffold(body: child),
    ),
  );
}

VibeIosActionSheet _makeActionSheet({
  required QualityMonitorModel qualityMonitorModel,
  VibeIosTouchMode touchMode = VibeIosTouchMode.trackpad,
  VibeIosCursorSizePreset cursorSize = VibeIosCursorSizePreset.medium,
  ValueChanged<VibeIosCursorSizePreset>? onSelectCursorSize,
}) {
  return VibeIosActionSheet(
    onClose: () {},
    qualityMonitorModel: qualityMonitorModel,
    onExitRemote: () {},
    orientationLock: VibeIosOrientationLock.auto,
    onCycleOrientationLock: () {},
    remoteMuted: false,
    onToggleRemoteMuted: (_) {},
    viewOnly: false,
    onToggleViewOnly: () {},
    pipSupported: true,
    pipActive: false,
    onTapPip: () {},
    shortcutStripPinned: false,
    onToggleShortcutStripPinned: () {},
    touchMode: touchMode,
    onSelectTouchMode: (_) {},
    showMouseButtons: true,
    onToggleShowMouseButtons: (_) {},
    pointerSensitivity: 1.0,
    onPointerSensitivityChanged: (_) {},
    cursorSize: cursorSize,
    onSelectCursorSize: onSelectCursorSize,
    qualityPreset: VibeQualityPreset.balanced,
    onSelectQualityPreset: (_) {},
    maxBitrateMbps: 15,
    onBitrateChanged: (_) {},
    targetFps: VibeTargetFps.fps60,
    onSelectTargetFps: (_) {},
    isRetinaSupported: true,
    retinaCaptureMode: VibeRetinaCaptureMode.auto,
    onSelectRetinaCaptureMode: (_) {},
    clipboardSyncEnabled: true,
    onToggleClipboardSync: (_) {},
    onPasteToRemote: () {},
    naturalScroll: true,
    onToggleNaturalScroll: (_) {},
    privacyModeActive: false,
    privacyModeAvailable: true,
    onTogglePrivacyMode: (_) {},
    lockAfterDisconnect: false,
    onToggleLockAfterDisconnect: (_) {},
    onLockScreenNow: () {},
    onOpenPortForward: () {},
    onOpenFileTransfer: () {},
    onOpenTerminal: () {},
    onOpenShortcutManager: () {},
    onOpenLongPromptDrawer: () {},
    onOpenDiagnostics: () {},
    pipAutoStart: false,
    showSignalBadge: true,
    onToggleShowSignalBadge: (_) {},
    shortcutStripInKb: true,
    onToggleShortcutStripInKb: (_) {},
  );
}

void main() {
  group('IOS-18 · VibeIosCursorSizePreset & preference storage', () {
    test('parses small/medium/large and falls back safely to medium', () {
      expect(
        VibeIosCursorSizePreset.parse('small'),
        VibeIosCursorSizePreset.small,
      );
      expect(
        VibeIosCursorSizePreset.parse(' MEDIUM '),
        VibeIosCursorSizePreset.medium,
      );
      expect(
        VibeIosCursorSizePreset.parse('Large'),
        VibeIosCursorSizePreset.large,
      );
      expect(
        VibeIosCursorSizePreset.parse(''),
        VibeIosCursorSizePreset.medium,
      );
      expect(
        VibeIosCursorSizePreset.parse(null),
        VibeIosCursorSizePreset.medium,
      );
      expect(
        VibeIosCursorSizePreset.parse('xl-invalid'),
        VibeIosCursorSizePreset.medium,
      );
    });

    test('persists and loads via vibe-ios-cursor-size key', () async {
      final store = <String, String>{};
      expect(
        VibeIosRemoteV2Preferences.loadCursorSize(
          reader: (k) => store[k] ?? '',
        ),
        VibeIosCursorSizePreset.medium,
      );

      for (final preset in VibeIosCursorSizePreset.values) {
        await VibeIosRemoteV2Preferences.saveCursorSize(
          preset,
          writer: (k, v) async => store[k] = v,
        );
        expect(store[kOptionVibeIosCursorSize], preset.storageValue);
        expect(
          VibeIosRemoteV2Preferences.loadCursorSize(
            reader: (k) => store[k] ?? '',
          ),
          preset,
        );
      }
    });
  });

  group('IOS-18 · computeVibeIosCursorGeometry (zero-drift hotspot & scaling)',
      () {
    test('resolves exact minBoxPt for iPhone, iPad, and external peripheral',
        () {
      // iPhone (< 600pt)
      expect(
        resolveVibeIosCursorMinBoxPt(
          preset: VibeIosCursorSizePreset.small,
          viewportShortestSide: 393.0,
          isPeripheralPassthrough: false,
        ),
        20.0,
      );
      expect(
        resolveVibeIosCursorMinBoxPt(
          preset: VibeIosCursorSizePreset.medium,
          viewportShortestSide: 393.0,
          isPeripheralPassthrough: false,
        ),
        28.0,
      );
      expect(
        resolveVibeIosCursorMinBoxPt(
          preset: VibeIosCursorSizePreset.large,
          viewportShortestSide: 393.0,
          isPeripheralPassthrough: false,
        ),
        36.0,
      );

      // iPad (>= 600pt)
      expect(
        resolveVibeIosCursorMinBoxPt(
          preset: VibeIosCursorSizePreset.small,
          viewportShortestSide: 834.0,
          isPeripheralPassthrough: false,
        ),
        18.0,
      );
      expect(
        resolveVibeIosCursorMinBoxPt(
          preset: VibeIosCursorSizePreset.medium,
          viewportShortestSide: 834.0,
          isPeripheralPassthrough: false,
        ),
        24.0,
      );
      expect(
        resolveVibeIosCursorMinBoxPt(
          preset: VibeIosCursorSizePreset.large,
          viewportShortestSide: 834.0,
          isPeripheralPassthrough: false,
        ),
        32.0,
      );

      // External mouse/Magic Keyboard passthrough converges to 18pt across presets
      for (final preset in VibeIosCursorSizePreset.values) {
        expect(
          resolveVibeIosCursorMinBoxPt(
            preset: preset,
            viewportShortestSide: 393.0,
            isPeripheralPassthrough: true,
          ),
          18.0,
        );
        expect(
          resolveVibeIosCursorMinBoxPt(
            preset: preset,
            viewportShortestSide: 834.0,
            isPeripheralPassthrough: true,
          ),
          18.0,
        );
      }
    });

    test(
        'maintains 0.00pt hotspot drift across all cursor shapes, pixel scales, canvas scales, and presets',
        () {
      // (name, wPx, hPx, peerPixelScale, hotxRaw, hotyRaw)
      final shapes = [
        ('Arrow 2x Retina', 64.0, 64.0, 2.0, 8.0, 8.0),
        ('I-Beam 2x Retina', 64.0, 64.0, 2.0, 32.0, 32.0),
        ('Hand 2x Retina', 64.0, 64.0, 2.0, 20.0, 4.0),
        ('Resize NW-SE 2x', 64.0, 64.0, 2.0, 32.0, 32.0),
        ('Arrow 1x Non-Retina', 32.0, 32.0, 1.0, 4.0, 4.0),
        ('I-Beam 1x Asymmetric', 24.0, 36.0, 1.0, 12.0, 18.0),
      ];
      final canvasScales = [0.20, 0.35, 0.60, 1.0, 1.75, 2.5];

      for (final shape in shapes) {
        final (name, wPx, hPx, peerScale, hotxRaw, hotyRaw) = shape;
        for (final canvasScale in canvasScales) {
          for (final preset in VibeIosCursorSizePreset.values) {
            for (final passthrough in [false, true]) {
              const cursorX = 642.5;
              const cursorY = 389.25;
              const canvasX = -124.75;
              const canvasY = 48.5;
              const adjustY = 12.0;

              final geom = computeVibeIosCursorGeometry(
                imageWidthPx: wPx,
                imageHeightPx: hPx,
                peerPixelScale: peerScale,
                hotxRaw: hotxRaw,
                hotyRaw: hotyRaw,
                cursorX: cursorX,
                cursorY: cursorY,
                canvasX: canvasX,
                canvasY: canvasY,
                canvasScale: canvasScale,
                adjustY: adjustY,
                preset: preset,
                viewportShortestSide: 393.0,
                isPeripheralPassthrough: passthrough,
              );
              expect(geom, isNotNull, reason: '$name @ $canvasScale');

              final expectedAnchorX = cursorX * canvasScale + canvasX;
              final expectedAnchorY =
                  cursorY * canvasScale + canvasY + adjustY;

              // Where does pixel (hotxRaw, hotyRaw) inside srcRect land in dstRect?
              final u = hotxRaw / wPx;
              final v = hotyRaw / hPx;
              final renderedHotspotX =
                  geom!.dstRect.left + u * geom.dstRect.width;
              final renderedHotspotY =
                  geom.dstRect.top + v * geom.dstRect.height;

              expect(
                (renderedHotspotX - expectedAnchorX).abs(),
                lessThan(1e-9),
                reason:
                    'Hotspot X drift detected for $name scale=$canvasScale preset=$preset',
              );
              expect(
                (renderedHotspotY - expectedAnchorY).abs(),
                lessThan(1e-9),
                reason:
                    'Hotspot Y drift detected for $name scale=$canvasScale preset=$preset',
              );
            }
          }
        }
      }
    });

    test(
        'enlarges standard 32pt macOS cursor to 28pt on iPhone portrait fit scale and caps oversized custom cursors safely',
        () {
      // 32x32 logical cursor (64x64 @2x Retina) at iPhone portrait fit scale 0.25
      final std = computeVibeIosCursorGeometry(
        imageWidthPx: 64.0,
        imageHeightPx: 64.0,
        peerPixelScale: 2.0,
        hotxRaw: 8.0,
        hotyRaw: 8.0,
        cursorX: 100.0,
        cursorY: 100.0,
        canvasX: 0.0,
        canvasY: 200.0,
        canvasScale: 0.25,
        preset: VibeIosCursorSizePreset.medium,
        viewportShortestSide: 393.0,
        isPeripheralPassthrough: false,
      )!;
      expect(std.dstRect.width, closeTo(28.0, 1e-6));
      expect(std.dstRect.height, closeTo(28.0, 1e-6));

      // Oversized 256x256 custom cursor must never throw and must cap cleanly
      final giant = computeVibeIosCursorGeometry(
        imageWidthPx: 256.0,
        imageHeightPx: 256.0,
        peerPixelScale: 1.0,
        hotxRaw: 128.0,
        hotyRaw: 128.0,
        cursorX: 500.0,
        cursorY: 300.0,
        canvasX: 0.0,
        canvasY: 0.0,
        canvasScale: 0.5,
        preset: VibeIosCursorSizePreset.medium,
        viewportShortestSide: 393.0,
        isPeripheralPassthrough: false,
      )!;
      expect(giant.dstRect.width, closeTo(52.0, 1e-6));
      expect(
        giant.dstRect.left + 0.5 * giant.dstRect.width,
        closeTo(500.0 * 0.5, 1e-9),
      );

      // Tiny 8x8 cursor stays valid and bounded
      final tiny = computeVibeIosCursorGeometry(
        imageWidthPx: 8.0,
        imageHeightPx: 8.0,
        peerPixelScale: 1.0,
        hotxRaw: 4.0,
        hotyRaw: 4.0,
        cursorX: 10.0,
        cursorY: 20.0,
        canvasX: 0.0,
        canvasY: 0.0,
        canvasScale: 0.3,
        preset: VibeIosCursorSizePreset.medium,
        viewportShortestSide: 393.0,
        isPeripheralPassthrough: false,
      );
      expect(tiny, isNotNull);
      expect(tiny!.dstRect.width, closeTo(14.0, 1e-6));

      // Degenerate inputs return null safely
      expect(
        computeVibeIosCursorGeometry(
          imageWidthPx: 0.0,
          imageHeightPx: 64.0,
          peerPixelScale: 2.0,
          hotxRaw: 0.0,
          hotyRaw: 0.0,
          cursorX: 0.0,
          cursorY: 0.0,
          canvasX: 0.0,
          canvasY: 0.0,
          canvasScale: 1.0,
          preset: VibeIosCursorSizePreset.medium,
          viewportShortestSide: 393.0,
          isPeripheralPassthrough: false,
        ),
        isNull,
      );
    });
  });

  group('IOS-18 · VibeIosCursorPaint widget & ActionSheet 3-preset UI', () {
    testWidgets(
        'VibeIosCursorPaint renders VibeIosCursorPainter with exact preset & peripheral switching',
        (tester) async {
      final image = await tester.runAsync(() => _createSolidTestImage(64, 64));
      expect(image, isNotNull);
      addTearDown(() => image!.dispose());

      final ffi = _FakeFFI();
      ffi.ffiModel.pi.platformAdditions[kPlatformAdditionsCursorPixelScale] = 2.0;
      ffi.ffiModel.permissions['keyboard'] = true;

      final cursorModel = _FakeCursorModel(
        WeakReference(ffi),
        fakeImage: image!,
        fakeX: 200.0,
        fakeY: 100.0,
        fakeHotx: 32.0,
        fakeHoty: 32.0,
      );
      final canvasModel = _FakeCanvasModel(
        WeakReference(ffi),
        fakeX: 10.0,
        fakeY: 50.0,
        fakeScale: 0.25,
      );

      Widget buildCursor({
        required VibeIosCursorSizePreset preset,
        required bool passthrough,
      }) {
        return MediaQuery(
          data: const MediaQueryData(size: Size(393, 852)),
          child: Directionality(
            textDirection: TextDirection.ltr,
            child: MultiProvider(
              providers: [
                ChangeNotifierProvider<CursorModel>.value(value: cursorModel),
                ChangeNotifierProvider<CanvasModel>.value(value: canvasModel),
                ChangeNotifierProvider<FfiModel>.value(value: ffi.ffiModel),
              ],
              child: VibeIosCursorPaint(
                id: 'peer-ios18',
                sizePreset: preset,
                isPeripheralPassthrough: passthrough,
              ),
            ),
          ),
        );
      }

      await tester.pumpWidget(
        buildCursor(preset: VibeIosCursorSizePreset.medium, passthrough: false),
      );
      expect(find.byType(BackdropFilter), findsNothing);
      var customPaint = tester.widget<CustomPaint>(
        find.byKey(VibeIosCursorPaint.customPaintKey),
      );
      var painter = customPaint.painter! as VibeIosCursorPainter;
      expect(painter.geometry.dstRect.width, closeTo(28.0, 1e-6));
      // Hotspot center (32/64 = 0.5) lands at exact anchor (200*0.25+10=60, 100*0.25+50=75)
      expect(painter.geometry.dstRect.center.dx, closeTo(60.0, 1e-9));
      expect(painter.geometry.dstRect.center.dy, closeTo(75.0, 1e-9));

      // Switch to Large preset
      await tester.pumpWidget(
        buildCursor(preset: VibeIosCursorSizePreset.large, passthrough: false),
      );
      customPaint = tester.widget<CustomPaint>(
        find.byKey(VibeIosCursorPaint.customPaintKey),
      );
      painter = customPaint.painter! as VibeIosCursorPainter;
      expect(painter.geometry.dstRect.width, closeTo(36.0, 1e-6));
      expect(painter.geometry.dstRect.center.dx, closeTo(60.0, 1e-9));

      // External peripheral passthrough auto-converges to 18pt
      await tester.pumpWidget(
        buildCursor(preset: VibeIosCursorSizePreset.large, passthrough: true),
      );
      customPaint = tester.widget<CustomPaint>(
        find.byKey(VibeIosCursorPaint.customPaintKey),
      );
      painter = customPaint.painter! as VibeIosCursorPainter;
      expect(painter.geometry.dstRect.width, closeTo(18.0, 1e-6));
      expect(painter.geometry.dstRect.center.dx, closeTo(60.0, 1e-9));
    });

    testWidgets(
        'VibeIosActionSheet renders bilingual 3-preset Pointer Size segments with >=44pt targets and fires selection callbacks',
        (tester) async {
      tester.view.physicalSize = const Size(393, 852);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
        VibeL10n.setTestLocale(null);
      });

      final ffi = _FakeFFI();
      final selected = <VibeIosCursorSizePreset>[];
      var currentPreset = VibeIosCursorSizePreset.medium;

      // Chinese copy check
      VibeL10n.setTestLocale(VibeLocale.zhCn);
      await tester.pumpWidget(
        _wrapActionSheet(
          StatefulBuilder(
            builder: (ctx, setLocalState) => _makeActionSheet(
              qualityMonitorModel: ffi.qualityMonitorModel,
              cursorSize: currentPreset,
              onSelectCursorSize: (p) {
                selected.add(p);
                setLocalState(() => currentPreset = p);
              },
            ),
          ),
          size: const Size(393, 852),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('指针大小'), findsOneWidget);
      expect(find.text('小'), findsOneWidget);
      expect(find.text('标准'), findsOneWidget);
      expect(find.text('大'), findsOneWidget);
      expect(find.byType(BackdropFilter), findsNothing);

      for (final key in [
        VibeIosActionSheet.cursorSizeSmallKey,
        VibeIosActionSheet.cursorSizeMediumKey,
        VibeIosActionSheet.cursorSizeLargeKey,
      ]) {
        final box = tester.getSize(find.byKey(key));
        expect(box.width, greaterThanOrEqualTo(44.0));
        expect(box.height, greaterThanOrEqualTo(44.0));
      }

      await tester.ensureVisible(
        find.byKey(VibeIosActionSheet.cursorSizeLargeKey),
      );
      await tester.tap(find.byKey(VibeIosActionSheet.cursorSizeLargeKey));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(VibeIosActionSheet.cursorSizeSmallKey));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(VibeIosActionSheet.cursorSizeMediumKey));
      await tester.pumpAndSettle();

      expect(selected, [
        VibeIosCursorSizePreset.large,
        VibeIosCursorSizePreset.small,
        VibeIosCursorSizePreset.medium,
      ]);

      // English copy check
      VibeL10n.setTestLocale(VibeLocale.en);
      await tester.pumpWidget(
        _wrapActionSheet(
          _makeActionSheet(
            qualityMonitorModel: ffi.qualityMonitorModel,
            cursorSize: VibeIosCursorSizePreset.small,
          ),
          size: const Size(393, 852),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Pointer Size'), findsOneWidget);
      expect(find.text('Small'), findsOneWidget);
      expect(find.text('Standard'), findsOneWidget);
      expect(find.text('Large'), findsOneWidget);

      // Direct mode hides pointer controls card cleanly
      await tester.pumpWidget(
        _wrapActionSheet(
          _makeActionSheet(
            qualityMonitorModel: ffi.qualityMonitorModel,
            touchMode: VibeIosTouchMode.direct,
          ),
          size: const Size(393, 852),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byKey(VibeIosActionSheet.cursorSizeSmallKey), findsNothing);
    });
  });

  group(
      'IOS-18 · computeVibeIosEdgePushPan (free zone, 4-side edge push, boundary handoff, recall, locked, bottom bar)',
      () {
    test(
        'keeps background 100% stationary in interior 80%+ free zone (no midline lock or reverse slip)',
        () {
      // Viewport 393x800, bottom inset 88 -> V.bottom = 712, marginX=28, marginY=28
      // Zoomed canvas 1920x1080 @ scale=1.0, panned to (-500, -200) -> plenty of headroom on all 4 sides
      final res = computeVibeIosEdgePushPan(
        deltaScreen: const Offset(120.0, 150.0),
        cursorRemoteX: 600.0, // screenX = 100 (free zone [28, 365])
        cursorRemoteY: 350.0, // screenY = 150 (free zone [28, 684])
        displayOriginX: 0.0,
        displayOriginY: 0.0,
        displayWidth: 1920.0,
        displayHeight: 1080.0,
        canvasX: -500.0,
        canvasY: -200.0,
        canvasScale: 1.0,
        viewportWidth: 393.0,
        viewportHeight: 800.0,
        activeBottomInset: 88.0,
      );

      // Crosses midline (196.5, 356) cleanly without panning the canvas!
      expect(res.panDelta, Offset.zero);
      expect(res.recalled, isFalse);
      expect(res.nextCursorScreen.dx, closeTo(220.0, 1e-6));
      expect(res.nextCursorScreen.dy, closeTo(300.0, 1e-6));
      expect(res.nextRemote.dx, closeTo(720.0, 1e-6));
      expect(res.nextRemote.dy, closeTo(500.0, 1e-6));
    });

    test(
        'edge-pushes 1:1 on all 4 sides, stops immediately on reverse, and avoids jump when already inside edge strip',
        () {
      // 1) Push RIGHT from free zone across right trigger line (393 - 28 = 365)
      final rightPush = computeVibeIosEdgePushPan(
        deltaScreen: const Offset(40.0, 0.0),
        cursorRemoteX: 845.0, // screenX = 345
        cursorRemoteY: 400.0, // screenY = 200
        displayOriginX: 0.0,
        displayOriginY: 0.0,
        displayWidth: 1920.0,
        displayHeight: 1080.0,
        canvasX: -500.0, // right edge at 1420 -> remainingRight = 1027
        canvasY: -200.0,
        canvasScale: 1.0,
        viewportWidth: 393.0,
        viewportHeight: 800.0,
        activeBottomInset: 88.0,
      );
      // 20pt moves cursor 345->365, remaining 20pt pans canvas left (-20)
      expect(rightPush.panDelta.dx, closeTo(-20.0, 1e-6));
      expect(rightPush.panDelta.dy, 0.0);
      expect(rightPush.nextCursorScreen.dx, closeTo(365.0, 1e-6));
      expect(rightPush.nextRemote.dx, closeTo(885.0, 1e-6));

      // Already inside right strip (screenX = 380): pushing +15 follows 1:1 without jumping back to 365
      final rightInside = computeVibeIosEdgePushPan(
        deltaScreen: const Offset(15.0, 0.0),
        cursorRemoteX: 880.0, // screenX = 380
        cursorRemoteY: 400.0,
        displayOriginX: 0.0,
        displayOriginY: 0.0,
        displayWidth: 1920.0,
        displayHeight: 1080.0,
        canvasX: -500.0,
        canvasY: -200.0,
        canvasScale: 1.0,
        viewportWidth: 393.0,
        viewportHeight: 800.0,
        activeBottomInset: 88.0,
      );
      expect(rightInside.panDelta.dx, closeTo(-15.0, 1e-6));
      expect(rightInside.nextCursorScreen.dx, closeTo(380.0, 1e-6));

      // Reverse move from right edge immediately re-enters free zone with 0 pan
      final reverseLeft = computeVibeIosEdgePushPan(
        deltaScreen: const Offset(-25.0, 0.0),
        cursorRemoteX: 880.0, // screenX = 380
        cursorRemoteY: 400.0,
        displayOriginX: 0.0,
        displayOriginY: 0.0,
        displayWidth: 1920.0,
        displayHeight: 1080.0,
        canvasX: -500.0,
        canvasY: -200.0,
        canvasScale: 1.0,
        viewportWidth: 393.0,
        viewportHeight: 800.0,
        activeBottomInset: 88.0,
      );
      expect(reverseLeft.panDelta, Offset.zero);
      expect(reverseLeft.nextCursorScreen.dx, closeTo(355.0, 1e-6));

      // 2) Push LEFT across left trigger line (28)
      final leftPush = computeVibeIosEdgePushPan(
        deltaScreen: const Offset(-50.0, 0.0),
        cursorRemoteX: 548.0, // screenX = 48
        cursorRemoteY: 400.0,
        displayOriginX: 0.0,
        displayOriginY: 0.0,
        displayWidth: 1920.0,
        displayHeight: 1080.0,
        canvasX: -500.0, // remainingLeft = 500
        canvasY: -200.0,
        canvasScale: 1.0,
        viewportWidth: 393.0,
        viewportHeight: 800.0,
        activeBottomInset: 88.0,
      );
      // 20pt moves 48->28, 30pt pans canvas right (+30)
      expect(leftPush.panDelta.dx, closeTo(30.0, 1e-6));
      expect(leftPush.nextCursorScreen.dx, closeTo(28.0, 1e-6));

      // 3) Push BOTTOM across unobstructed V.bottom - marginY (712 - 28 = 684)
      final bottomPush = computeVibeIosEdgePushPan(
        deltaScreen: const Offset(0.0, 45.0),
        cursorRemoteX: 650.0,
        cursorRemoteY: 874.0, // screenY = 674
        displayOriginX: 0.0,
        displayOriginY: 0.0,
        displayWidth: 1920.0,
        displayHeight: 1080.0,
        canvasX: -500.0,
        canvasY: -200.0, // bottom = 880 > V.bottom 712 -> remBottom = 168
        canvasScale: 1.0,
        viewportWidth: 393.0,
        viewportHeight: 800.0,
        activeBottomInset: 88.0,
      );
      // 10pt moves 674->684, 35pt pans canvas up (-35) revealing Mac Dock above bar
      expect(bottomPush.panDelta.dy, closeTo(-35.0, 1e-6));
      expect(bottomPush.nextCursorScreen.dy, closeTo(684.0, 1e-6));

      // 4) Push TOP across top trigger line (28)
      final topPush = computeVibeIosEdgePushPan(
        deltaScreen: const Offset(0.0, -40.0),
        cursorRemoteX: 650.0,
        cursorRemoteY: 238.0, // screenY = 38
        displayOriginX: 0.0,
        displayOriginY: 0.0,
        displayWidth: 1920.0,
        displayHeight: 1080.0,
        canvasX: -500.0,
        canvasY: -200.0, // remainingTop = 200
        canvasScale: 1.0,
        viewportWidth: 393.0,
        viewportHeight: 800.0,
        activeBottomInset: 88.0,
      );
      expect(topPush.panDelta.dy, closeTo(30.0, 1e-6));
      expect(topPush.nextCursorScreen.dy, closeTo(28.0, 1e-6));
    });

    test(
        'hands off seamlessly at real Mac desktop boundaries and supports diagonal edge-push',
        () {
      // Only 10pt remaining on top and 12pt remaining on left; diagonal swipe (-40, -35)
      // consumes all headroom and carries cursor smoothly into Apple menu corner (0, 0).
      final diag = computeVibeIosEdgePushPan(
        deltaScreen: const Offset(-40.0, -35.0),
        cursorRemoteX: 40.0, // screenX = 40 - 12 = 28
        cursorRemoteY: 38.0, // screenY = 38 - 10 = 28
        displayOriginX: 0.0,
        displayOriginY: 0.0,
        displayWidth: 1920.0,
        displayHeight: 1080.0,
        canvasX: -12.0, // remainingLeft = 12
        canvasY: -10.0, // remainingTop = 10
        canvasScale: 1.0,
        viewportWidth: 393.0,
        viewportHeight: 800.0,
        activeBottomInset: 88.0,
      );
      expect(diag.panDelta.dx, closeTo(12.0, 1e-6));
      expect(diag.panDelta.dy, closeTo(10.0, 1e-6));
      // Residual (-28, -25) carries cursor from (28, 28) -> (0, 3) smoothly with zero stall
      expect(diag.nextCursorScreen.dx, closeTo(0.0, 1e-6));
      expect(diag.nextCursorScreen.dy, closeTo(3.0, 1e-6));
      expect(diag.nextRemote.dx, closeTo(0.0, 1e-6));
      expect(diag.nextRemote.dy, closeTo(3.0, 1e-6));

      // Bottom-right corner handoff directly above bottom bar (V.bottom = 712)
      final brExact = computeVibeIosEdgePushPan(
        deltaScreen: const Offset(50.0, 50.0),
        cursorRemoteX: 1882.0, // screenX = 1882 - 1517 = 365
        cursorRemoteY: 1042.0, // screenY = 1042 - 358 = 684
        displayOriginX: 0.0,
        displayOriginY: 0.0,
        displayWidth: 1920.0,
        displayHeight: 1080.0,
        canvasX: -1517.0, // right = 403 -> remRight = 10
        canvasY: -358.0, // bottom = 722 -> remBottom = 10
        canvasScale: 1.0,
        viewportWidth: 393.0,
        viewportHeight: 800.0,
        activeBottomInset: 88.0,
      );
      expect(brExact.panDelta.dx, closeTo(-10.0, 1e-6));
      expect(brExact.panDelta.dy, closeTo(-10.0, 1e-6));
      // Canvas lands at (-1527, -368), desktop right/bottom aligns exactly with (393, 712)
      expect(brExact.nextCursorScreen.dx, closeTo(393.0, 1e-6));
      expect(brExact.nextCursorScreen.dy, closeTo(712.0, 1e-6));
      expect(brExact.nextRemote.dx, closeTo(1920.0, 1e-6));
      expect(brExact.nextRemote.dy, closeTo(1080.0, 1e-6));
      expect(brExact.effectiveViewport.bottom, closeTo(712.0, 1e-6));
    });

    test(
        'recalls off-screen cursor when not dragging (including hidden under bottom bar) and skips recall during drag',
        () {
      // Cursor left off-screen to the left (-400) and hidden under bottom bar (760 > V.bottom 712)
      final recalled = computeVibeIosEdgePushPan(
        deltaScreen: const Offset(10.0, -10.0),
        cursorRemoteX: 100.0, // screenX = 100 - 500 = -400 (off-screen left)
        cursorRemoteY: 960.0, // screenY = 960 - 200 = 760 (under bottom bar)
        displayOriginX: 0.0,
        displayOriginY: 0.0,
        displayWidth: 1920.0,
        displayHeight: 1080.0,
        canvasX: -500.0,
        canvasY: -200.0,
        canvasScale: 1.0,
        viewportWidth: 393.0,
        viewportHeight: 800.0,
        activeBottomInset: 88.0,
        isDragActive: false,
      );
      expect(recalled.recalled, isTrue);
      // Recalled to (28, 684), then +10 right / -10 up -> (38, 674) inside free zone, 0 pan!
      expect(recalled.panDelta, Offset.zero);
      expect(recalled.nextCursorScreen.dx, closeTo(38.0, 1e-6));
      expect(recalled.nextCursorScreen.dy, closeTo(674.0, 1e-6));

      // During active drag: NO off-screen recall teleportation
      final dragging = computeVibeIosEdgePushPan(
        deltaScreen: const Offset(10.0, 0.0),
        cursorRemoteX: 100.0, // screenX = -400
        cursorRemoteY: 400.0,
        displayOriginX: 0.0,
        displayOriginY: 0.0,
        displayWidth: 1920.0,
        displayHeight: 1080.0,
        canvasX: -500.0,
        canvasY: -200.0,
        canvasScale: 1.0,
        viewportWidth: 393.0,
        viewportHeight: 800.0,
        activeBottomInset: 88.0,
        isDragActive: true,
      );
      expect(dragging.recalled, isFalse);
      expect(dragging.nextRemote.dx, closeTo(110.0, 1e-6));
    });

    test('canvasLocked suppresses all edge-push panning across all 4 edges',
        () {
      final locked = computeVibeIosEdgePushPan(
        deltaScreen: const Offset(80.0, 80.0),
        cursorRemoteX: 880.0, // screenX = 380 (inside right edge strip)
        cursorRemoteY: 890.0, // screenY = 690 (inside bottom edge strip)
        displayOriginX: 0.0,
        displayOriginY: 0.0,
        displayWidth: 1920.0,
        displayHeight: 1080.0,
        canvasX: -500.0,
        canvasY: -200.0,
        canvasScale: 1.0,
        viewportWidth: 393.0,
        viewportHeight: 800.0,
        activeBottomInset: 88.0,
        canvasLocked: true,
      );
      expect(locked.panDelta, Offset.zero);
    });
  });

  group(
      'IOS-18 · Unified bottom inset & viewport snap coordination (Dock avoidance)',
      () {
    test('computeVibeIosEffectiveBottomInset handles all chrome states', () {
      // Bottom panel (keyboard / portrait sheet) takes precedence
      expect(
        computeVibeIosEffectiveBottomInset(
          viewportHeight: 800.0,
          bottomPanelOcclusionHeight: 340.0,
          reservedBottomBarHeight: 88.0,
          isLandscapeBarCollapsed: false,
          showPinnedShortcutStrip: true,
          pinnedShortcutStripHeight: 44.0,
        ),
        340.0,
      );
      // Portrait bar only
      expect(
        computeVibeIosEffectiveBottomInset(
          viewportHeight: 800.0,
          bottomPanelOcclusionHeight: 0.0,
          reservedBottomBarHeight: 88.0,
          isLandscapeBarCollapsed: false,
          showPinnedShortcutStrip: false,
          pinnedShortcutStripHeight: 44.0,
        ),
        88.0,
      );
      // Portrait bar + pinned shortcut strip
      expect(
        computeVibeIosEffectiveBottomInset(
          viewportHeight: 800.0,
          bottomPanelOcclusionHeight: 0.0,
          reservedBottomBarHeight: 88.0,
          isLandscapeBarCollapsed: false,
          showPinnedShortcutStrip: true,
          pinnedShortcutStripHeight: 44.0,
        ),
        132.0,
      );
      // Landscape collapsed bar with no pinned strip -> 0.0 full screen
      expect(
        computeVibeIosEffectiveBottomInset(
          viewportHeight: 393.0,
          bottomPanelOcclusionHeight: 0.0,
          reservedBottomBarHeight: 33.0,
          isLandscapeBarCollapsed: true,
          showPinnedShortcutStrip: false,
          pinnedShortcutStripHeight: 44.0,
        ),
        0.0,
      );
    });

    test(
        'computeVibeIosViewportSnapTarget extends minCanvasY to V.bottom - targetH when zoomed with bottom bar',
        () {
      // Viewport 393x800, bottom bar 88pt -> V.bottom = 712
      // Display 1920x1080 @ scale=1.0 -> targetH = 1080 > 712 -> minCanvasY = 712 - 1080 = -368
      final dockRevealed = computeVibeIosViewportSnapTarget(
        viewportWidth: 393.0,
        viewportHeight: 800.0,
        displayWidth: 1920.0,
        displayHeight: 1080.0,
        currentScale: 1.0,
        currentX: -500.0,
        currentY: -368.0, // Mac bottom sits flush at y=712 right above bottom bar
        minScale: 393.0 / 1920.0,
        maxScale: 2.0,
        persistentBottomInset: 88.0,
      );
      expect(dockRevealed.needsSnap, isFalse);
      expect(dockRevealed.targetY, closeTo(-368.0, 1e-6));

      // Over-panned past -368 snaps cleanly back to -368 (never leaving black gap above bar)
      final overPanned = computeVibeIosViewportSnapTarget(
        viewportWidth: 393.0,
        viewportHeight: 800.0,
        displayWidth: 1920.0,
        displayHeight: 1080.0,
        currentScale: 1.0,
        currentX: -500.0,
        currentY: -450.0,
        minScale: 393.0 / 1920.0,
        maxScale: 2.0,
        persistentBottomInset: 88.0,
      );
      expect(overPanned.needsSnap, isTrue);
      expect(overPanned.targetY, closeTo(-368.0, 1e-6));
    });
  });

  group(
      'IOS-18 · Drag Edge-Crawl (120ms dwell, quadratic ramp, 0ms stop, non-drag hover blocked)',
      () {
    test(
        'never crawls on non-drag hover, locked canvas, or exhausted headroom, and matches exact quadratic speed curve',
        () {
      // Non-drag hover at right edge -> strictly Offset.zero
      expect(
        computeVibeIosEdgeCrawlVelocity(
          isDragActive: false,
          canvasLocked: false,
          cursorScreen: const Offset(393.0, 300.0),
          viewportWidth: 393.0,
          viewportHeight: 800.0,
          activeBottomInset: 88.0,
          canvasX: -500.0,
          canvasY: -200.0,
          scaledWidth: 1920.0,
          scaledHeight: 1080.0,
        ),
        Offset.zero,
      );

      // Locked canvas during drag -> Offset.zero
      expect(
        computeVibeIosEdgeCrawlVelocity(
          isDragActive: true,
          canvasLocked: true,
          cursorScreen: const Offset(393.0, 300.0),
          viewportWidth: 393.0,
          viewportHeight: 800.0,
          activeBottomInset: 88.0,
          canvasX: -500.0,
          canvasY: -200.0,
          scaledWidth: 1920.0,
          scaledHeight: 1080.0,
        ),
        Offset.zero,
      );

      // Headroom <= 0.5pt -> Offset.zero
      expect(
        computeVibeIosEdgeCrawlVelocity(
          isDragActive: true,
          canvasLocked: false,
          cursorScreen: const Offset(393.0, 300.0),
          viewportWidth: 393.0,
          viewportHeight: 800.0,
          activeBottomInset: 88.0,
          canvasX: 393.0 - 1920.0 + 0.4, // remRight = 0.4 <= 0.5
          canvasY: -200.0,
          scaledWidth: 1920.0,
          scaledHeight: 1080.0,
        ),
        Offset.zero,
      );

      // Quadratic speed checks on right edge (marginX = 28, trigger at 365):
      // depth = 0.0 -> 140 pt/s
      final v0 = computeVibeIosEdgeCrawlVelocity(
        isDragActive: true,
        canvasLocked: false,
        cursorScreen: const Offset(365.0, 300.0),
        viewportWidth: 393.0,
        viewportHeight: 800.0,
        activeBottomInset: 88.0,
        canvasX: -500.0,
        canvasY: -200.0,
        scaledWidth: 1920.0,
        scaledHeight: 1080.0,
      );
      expect(v0.dx, closeTo(140.0, 1e-6));
      expect(v0.dy, 0.0);

      // depth = 0.5 -> 140 + 280 * 0.25 = 210 pt/s
      final vHalf = computeVibeIosEdgeCrawlVelocity(
        isDragActive: true,
        canvasLocked: false,
        cursorScreen: const Offset(379.0, 300.0),
        viewportWidth: 393.0,
        viewportHeight: 800.0,
        activeBottomInset: 88.0,
        canvasX: -500.0,
        canvasY: -200.0,
        scaledWidth: 1920.0,
        scaledHeight: 1080.0,
      );
      expect(vHalf.dx, closeTo(210.0, 1e-6));

      // depth = 1.0 (bottom-left diagonal corner at x=0, y=V.bottom=712) -> (-420, +420)
      final vCorner = computeVibeIosEdgeCrawlVelocity(
        isDragActive: true,
        canvasLocked: false,
        cursorScreen: const Offset(0.0, 712.0),
        viewportWidth: 393.0,
        viewportHeight: 800.0,
        activeBottomInset: 88.0,
        canvasX: -500.0,
        canvasY: -200.0,
        scaledWidth: 1920.0,
        scaledHeight: 1080.0,
      );
      expect(vCorner.dx, closeTo(-420.0, 1e-6));
      expect(vCorner.dy, closeTo(420.0, 1e-6));
    });

    test(
        'VibeIosEdgeCrawlController enforces 120ms dwell debounce, ticks smoothly, and stops in 0ms across lifecycle events',
        () {
      var nowMs = 1000;
      var velocity = const Offset(420.0, 0.0);
      final steps = <Offset>[];
      _FakeTimer? dwellTimer;
      _FakeTimer? periodicTimer;
      Duration? recordedDwellDuration;

      final controller = VibeIosEdgeCrawlController(
        queryCrawlVelocity: () => velocity,
        onCrawlStep: steps.add,
        nowMs: () => nowMs,
        scheduleOneShot: (d, cb) {
          recordedDwellDuration = d;
          dwellTimer = _FakeTimer((_) => cb());
          return dwellTimer!;
        },
        schedulePeriodic: (d, cb) {
          periodicTimer = _FakeTimer((t) => cb(t), isPeriodic: true);
          return periodicTimer!;
        },
      );

      // 1) Enter edge strip -> starts 120ms dwell, zero steps emitted yet
      controller.update();
      expect(recordedDwellDuration, const Duration(milliseconds: 120));
      expect(controller.phase, VibeIosEdgeCrawlPhase.dwelling);
      expect(steps, isEmpty);

      // Leaving edge strip before 120ms cancels dwell immediately
      velocity = Offset.zero;
      controller.update();
      expect(controller.phase, VibeIosEdgeCrawlPhase.idle);
      expect(dwellTimer!.isActive, isFalse);
      dwellTimer!.fire(); // stale timer firing is a no-op
      expect(steps, isEmpty);

      // 2) Re-enter edge strip and dwell full 120ms -> starts crawling
      velocity = const Offset(420.0, 0.0);
      controller.update();
      expect(controller.phase, VibeIosEdgeCrawlPhase.dwelling);
      nowMs = 1120;
      dwellTimer!.fire();
      expect(controller.phase, VibeIosEdgeCrawlPhase.crawling);
      expect(periodicTimer!.isActive, isTrue);

      // Tick after 16ms -> step = 420 * 0.016 = 6.72pt
      nowMs = 1136;
      periodicTimer!.fire();
      expect(steps.length, 1);
      expect(steps.first.dx, closeTo(420.0 * 0.016, 1e-6));

      // Boundary reached immediately during step -> controller stops on same tick
      nowMs = 1152;
      final prevTickTimer = periodicTimer!;
      final boundaryController = VibeIosEdgeCrawlController(
        queryCrawlVelocity: () => velocity,
        onCrawlStep: (delta) {
          steps.add(delta);
          // Simulate hitting physical desktop edge during this step
          velocity = Offset.zero;
        },
        nowMs: () => nowMs,
        scheduleOneShot: (d, cb) {
          dwellTimer = _FakeTimer((_) => cb());
          return dwellTimer!;
        },
        schedulePeriodic: (d, cb) {
          periodicTimer = _FakeTimer((t) => cb(t), isPeriodic: true);
          return periodicTimer!;
        },
      );
      velocity = const Offset(210.0, 0.0);
      boundaryController.update();
      nowMs = 1272;
      dwellTimer!.fire();
      nowMs = 1288;
      periodicTimer!.fire();
      expect(boundaryController.phase, VibeIosEdgeCrawlPhase.idle);
      expect(periodicTimer!.isActive, isFalse);

      // 3) Explicit stop() and dispose() cancel immediately in 0ms
      controller.stop();
      expect(controller.phase, VibeIosEdgeCrawlPhase.idle);
      expect(prevTickTimer.isActive, isFalse);

      controller.dispose();
      velocity = const Offset(420.0, 0.0);
      controller.update();
      expect(controller.phase, VibeIosEdgeCrawlPhase.idle);
    });

    test(
        'VibeIosTouchGestureStateMachine emits onTouchSequenceEnd on lift, 2-finger upgrade, and cancelAll',
        () {
      var endCount = 0;
      final machine = VibeIosTouchGestureStateMachine(
        mode: VibeIosTouchMode.trackpad,
        callbacks: VibeIosTouchCallbacks(
          onTouchSequenceEnd: () => endCount++,
        ),
      );

      // Single finger down -> move -> up
      machine.handlePointerDown(
        pointer: 1,
        kind: PointerDeviceKind.touch,
        localPosition: const Offset(100, 100),
        globalPosition: const Offset(100, 100),
        timestampMs: 0,
      );
      machine.handlePointerMove(
        pointer: 1,
        kind: PointerDeviceKind.touch,
        localPosition: const Offset(130, 100),
        globalPosition: const Offset(130, 100),
        timestampMs: 16,
      );
      machine.handlePointerUp(
        pointer: 1,
        kind: PointerDeviceKind.touch,
        localPosition: const Offset(130, 100),
        timestampMs: 32,
      );
      expect(endCount, 1);

      // 1-finger interrupted by 2nd finger
      machine.handlePointerDown(
        pointer: 2,
        kind: PointerDeviceKind.touch,
        localPosition: const Offset(100, 100),
        globalPosition: const Offset(100, 100),
        timestampMs: 100,
      );
      machine.handlePointerDown(
        pointer: 3,
        kind: PointerDeviceKind.touch,
        localPosition: const Offset(200, 100),
        globalPosition: const Offset(200, 100),
        timestampMs: 110,
      );
      expect(endCount, 2);

      // cancelAll
      machine.cancelAll();
      expect(endCount, 3);
      machine.dispose();
    });

    test(
        'P1-1 regression: Trackpad drag edge-crawl survives IEEE-754 round-trip and macOS integer CursorPosition echo for 60 consecutive ticks across all 4 edges and non-dyadic scales',
        () {
      // Interior free zone well away from tolerance band still strictly returns Offset.zero
      expect(
        computeVibeIosEdgeCrawlVelocity(
          isDragActive: true,
          canvasLocked: false,
          cursorScreen: const Offset(350.0, 300.0),
          viewportWidth: 393.0,
          viewportHeight: 800.0,
          activeBottomInset: 88.0,
          canvasX: -333.33,
          canvasY: -217.77,
          scaledWidth: 1920.0,
          scaledHeight: 1080.0,
          canvasScale: 1.0,
        ),
        Offset.zero,
      );

      const viewportW = 393.0;
      const viewportH = 800.0;
      const bottomInset = 88.0;
      const displayW = 5120.0;
      const displayH = 3600.0;
      final scales = [0.35, 0.7, 1.15, 2.3];
      final edges = [
        ('right', const Offset(120.0, 0.0)),
        ('left', const Offset(-120.0, 0.0)),
        ('bottom', const Offset(0.0, 120.0)),
        ('top', const Offset(0.0, -120.0)),
      ];

      for (final scale in scales) {
        final scaledW = displayW * scale;
        final scaledH = displayH * scale;
        for (final edge in edges) {
          final (edgeName, pushDelta) = edge;
          // Ensure >= 200pt off-screen headroom remains on all 4 sides after
          // the initial push into the edge strip, with fractional offsets.
          var canvasX = -533.33;
          var canvasY = -317.77;
          // Start cursor in the middle of the visible viewport
          var remoteX = (200.0 - canvasX) / scale;
          var remoteY = (350.0 - canvasY) / scale;

          // Step 1: Initial trackpad drag pushes cursor into the edge strip
          // (exact trigger line where edge-push absorbs remaining excess into pan)
          void applyTrackpadStep(Offset delta, {bool simulateMacIntEcho = false}) {
            final res = computeVibeIosEdgePushPan(
              deltaScreen: delta,
              cursorRemoteX: remoteX,
              cursorRemoteY: remoteY,
              displayOriginX: 0.0,
              displayOriginY: 0.0,
              displayWidth: displayW,
              displayHeight: displayH,
              canvasX: canvasX,
              canvasY: canvasY,
              canvasScale: scale,
              viewportWidth: viewportW,
              viewportHeight: viewportH,
              activeBottomInset: bottomInset,
              isDragActive: true,
            );
            canvasX += res.panDelta.dx;
            canvasY += res.panDelta.dy;
            // Round-trip screen -> remote (matching moveLocal) and optionally
            // apply macOS integer CursorPosition echo quantization.
            remoteX = (res.nextCursorScreen.dx - canvasX) / scale;
            remoteY = (res.nextCursorScreen.dy - canvasY) / scale;
            if (simulateMacIntEcho) {
              remoteX = remoteX.roundToDouble();
              remoteY = remoteY.roundToDouble();
            }
          }

          // Push into the edge strip (enough to cross free zone + trigger pan)
          // while leaving >160pt headroom for 60 crawl ticks.
          for (var i = 0; i < 3; i++) {
            applyTrackpadStep(pushDelta, simulateMacIntEcho: true);
          }

          final startRemoteX = remoteX;
          final startRemoteY = remoteY;
          final startCanvasX = canvasX;
          final startCanvasY = canvasY;

          var nowMs = 5000;
          _FakeTimer? dwellTimer;
          _FakeTimer? periodicTimer;
          var ticksRun = 0;

          final controller = VibeIosEdgeCrawlController(
            queryCrawlVelocity: () => computeVibeIosEdgeCrawlVelocity(
              isDragActive: true,
              canvasLocked: false,
              cursorScreen: Offset(
                remoteX * scale + canvasX,
                remoteY * scale + canvasY,
              ),
              viewportWidth: viewportW,
              viewportHeight: viewportH,
              activeBottomInset: bottomInset,
              canvasX: canvasX,
              canvasY: canvasY,
              scaledWidth: scaledW,
              scaledHeight: scaledH,
              canvasScale: scale,
            ),
            onCrawlStep: (delta) {
              ticksRun++;
              // Alternate pure IEEE-754 round-trip and simulated macOS int echo
              applyTrackpadStep(delta, simulateMacIntEcho: ticksRun.isEven);
            },
            nowMs: () => nowMs,
            scheduleOneShot: (_, cb) {
              dwellTimer = _FakeTimer((_) => cb());
              return dwellTimer!;
            },
            schedulePeriodic: (_, cb) {
              periodicTimer = _FakeTimer((t) => cb(t), isPeriodic: true);
              return periodicTimer!;
            },
          );

          controller.update();
          expect(
            controller.phase,
            VibeIosEdgeCrawlPhase.dwelling,
            reason: 'Failed to enter dwell on $edgeName @ scale=$scale',
          );

          nowMs += 120;
          dwellTimer!.fire();
          expect(
            controller.phase,
            VibeIosEdgeCrawlPhase.crawling,
            reason: 'Failed to start crawl on $edgeName @ scale=$scale',
          );

          for (var tick = 0; tick < 60; tick++) {
            nowMs += 16;
            periodicTimer!.fire();
            if (!controller.isCrawling) break;
          }

          expect(
            ticksRun,
            60,
            reason:
                'Crawl aborted early at tick $ticksRun on $edgeName @ scale=$scale',
          );
          expect(controller.isCrawling, isTrue);

          if (edgeName == 'right') {
            expect(canvasX, lessThan(startCanvasX - 100.0));
            expect(remoteX, greaterThan(startRemoteX + 100.0 / scale - 2.0));
          } else if (edgeName == 'left') {
            expect(canvasX, greaterThan(startCanvasX + 100.0));
            expect(remoteX, lessThan(startRemoteX - 100.0 / scale + 2.0));
          } else if (edgeName == 'bottom') {
            expect(canvasY, lessThan(startCanvasY - 100.0));
            expect(remoteY, greaterThan(startRemoteY + 100.0 / scale - 2.0));
          } else {
            expect(canvasY, greaterThan(startCanvasY + 100.0));
            expect(remoteY, lessThan(startRemoteY - 100.0 / scale + 2.0));
          }

          controller.dispose();
        }
      }
    });

    test(
        'P1-2 regression: Direct-mode drag edge-crawl with bezel out-of-bounds and bottom-bar overlap continuously advances clamped remote cursor to desktop edges',
        () {
      const viewportW = 393.0;
      const viewportH = 800.0;
      const bottomInset = 88.0; // V.bottom = 712.0
      const displayW = 1920.0;
      const displayH = 1080.0;
      const scale = 1.0;

      // Test all 4 bezel / bottom-bar out-of-bounds finger positions
      final cases = [
        ('right-bezel', const Offset(415.0, 300.0), -1400.0, -200.0, 1920.0, null),
        ('left-bezel', const Offset(-18.0, 300.0), -120.0, -200.0, 0.0, null),
        ('top-bezel', const Offset(200.0, -14.0), -500.0, -120.0, null, 0.0),
        ('bottom-bar', const Offset(200.0, 765.0), -500.0, -250.0, null, 1080.0),
      ];

      for (final c in cases) {
        final (name, bezelPos, initX, initY, expectedRemoteX, expectedRemoteY) =
            c;
        var canvasX = initX;
        var canvasY = initY;
        final vBottom = viewportH - bottomInset;

        final initialTarget = resolveVibeIosDirectDragTarget(
          localPos: bezelPos,
          displayOriginX: 0.0,
          displayOriginY: 0.0,
          displayWidth: displayW,
          displayHeight: displayH,
          canvasX: canvasX,
          canvasY: canvasY,
          canvasScale: scale,
          viewportWidth: viewportW,
          viewportHeight: viewportH,
          activeBottomInset: bottomInset,
        );
        expect(initialTarget, isNotNull, reason: name);

        final remoteHistory = <Offset>[initialTarget!.remote];
        var nowMs = 1000;
        _FakeTimer? dwellTimer;
        _FakeTimer? periodicTimer;

        final controller = VibeIosEdgeCrawlController(
          queryCrawlVelocity: () => computeVibeIosEdgeCrawlVelocity(
            isDragActive: true,
            canvasLocked: false,
            cursorScreen: bezelPos,
            viewportWidth: viewportW,
            viewportHeight: viewportH,
            activeBottomInset: bottomInset,
            canvasX: canvasX,
            canvasY: canvasY,
            scaledWidth: displayW * scale,
            scaledHeight: displayH * scale,
            canvasScale: scale,
          ),
          onCrawlStep: (delta) {
            final remLeft = canvasX < 0.0 ? -canvasX : 0.0;
            final remRight =
                (canvasX + displayW) > viewportW ? (canvasX + displayW) - viewportW : 0.0;
            final remTop = canvasY < 0.0 ? -canvasY : 0.0;
            final remBottom =
                (canvasY + displayH) > vBottom ? (canvasY + displayH) - vBottom : 0.0;

            final panX = delta.dx > 0.0
                ? -(delta.dx < remRight ? delta.dx : remRight)
                : (delta.dx < 0.0 ? (-delta.dx < remLeft ? -delta.dx : remLeft) : 0.0);
            final panY = delta.dy > 0.0
                ? -(delta.dy < remBottom ? delta.dy : remBottom)
                : (delta.dy < 0.0 ? (-delta.dy < remTop ? -delta.dy : remTop) : 0.0);
            canvasX += panX;
            canvasY += panY;

            final target = resolveVibeIosDirectDragTarget(
              localPos: bezelPos,
              displayOriginX: 0.0,
              displayOriginY: 0.0,
              displayWidth: displayW,
              displayHeight: displayH,
              canvasX: canvasX,
              canvasY: canvasY,
              canvasScale: scale,
              viewportWidth: viewportW,
              viewportHeight: viewportH,
              activeBottomInset: bottomInset,
            );
            expect(target, isNotNull, reason: name);
            remoteHistory.add(target!.remote);
          },
          nowMs: () => nowMs,
          scheduleOneShot: (_, cb) {
            dwellTimer = _FakeTimer((_) => cb());
            return dwellTimer!;
          },
          schedulePeriodic: (_, cb) {
            periodicTimer = _FakeTimer((t) => cb(t), isPeriodic: true);
            return periodicTimer!;
          },
        );

        controller.update();
        expect(controller.phase, VibeIosEdgeCrawlPhase.dwelling, reason: name);
        nowMs += 120;
        dwellTimer!.fire();
        expect(controller.phase, VibeIosEdgeCrawlPhase.crawling, reason: name);

        // Crawl until physical desktop boundary stops controller automatically
        for (var tick = 0; tick < 60 && controller.isCrawling; tick++) {
          nowMs += 16;
          periodicTimer!.fire();
        }

        expect(controller.phase, VibeIosEdgeCrawlPhase.idle, reason: name);
        expect(remoteHistory.length, greaterThan(10), reason: name);

        if (expectedRemoteX != null) {
          expect(
            remoteHistory.last.dx,
            closeTo(expectedRemoteX, 0.5),
            reason: '$name failed to advance remoteX to $expectedRemoteX',
          );
          if (expectedRemoteX > remoteHistory.first.dx) {
            expect(remoteHistory.last.dx, greaterThan(remoteHistory.first.dx + 100.0));
          } else {
            expect(remoteHistory.last.dx, lessThan(remoteHistory.first.dx - 100.0));
          }
        }
        if (expectedRemoteY != null) {
          expect(
            remoteHistory.last.dy,
            closeTo(expectedRemoteY, 0.5),
            reason: '$name failed to advance remoteY to $expectedRemoteY',
          );
          if (expectedRemoteY > remoteHistory.first.dy) {
            expect(remoteHistory.last.dy, greaterThan(remoteHistory.first.dy + 100.0));
          } else {
            expect(remoteHistory.last.dy, lessThan(remoteHistory.first.dy - 100.0));
          }
        }

        controller.dispose();
      }
    });
  });
}
