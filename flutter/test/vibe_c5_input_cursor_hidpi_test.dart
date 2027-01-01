import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_hbb/common.dart' show SessionID;
import 'package:flutter_hbb/common/shared_state.dart';
import 'package:flutter_hbb/common/vibe_control_center_state.dart';
import 'package:flutter_hbb/common/vibe_display_utils.dart';
import 'package:flutter_hbb/common/vibe_glass/vibe_glass_theme.dart';
import 'package:flutter_hbb/common/vibe_glass/vibe_glass_widgets.dart';
import 'package:flutter_hbb/common/vibe_l10n/vibe_l10n.dart';
import 'package:flutter_hbb/consts.dart';
import 'package:flutter_hbb/desktop/pages/remote_page.dart';
import 'package:flutter_hbb/mobile/pages/remote_page.dart' as mobile_remote;
import 'package:flutter_hbb/mobile/widgets/floating_mouse.dart'
    as mobile_floating;
import 'package:flutter_hbb/desktop/pages/vibe_home_workbench.dart';
import 'package:flutter_hbb/desktop/widgets/vibe_control_center.dart';
import 'package:flutter_hbb/desktop/widgets/vibe_local_settings_panel.dart';
import 'package:flutter_hbb/generated_bridge.dart' show RustdeskImpl;
import 'package:flutter_hbb/models/input_model.dart';
import 'package:flutter_hbb/models/model.dart';
import 'package:flutter_hbb/models/platform_model.dart';
import 'package:flutter_hbb/models/state_model.dart' show SvcStatus;
import 'package:flutter_hbb/native/custom_cursor.dart';
import 'package:flutter_hbb/utils/image.dart' show ImagePainter;
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:image/image.dart' as img;
import 'package:provider/provider.dart';
import 'package:uuid/uuid.dart';

final _c5SessionId = UuidValue('00000000-0000-4000-8000-0000000000c5');

class _C5Binding extends Fake implements RustdeskImpl {
  final sentMouse = <String>[];
  final sentPointer = <String>[];
  final Map<String, String> localFlutterOptions = {};
  int reloadShortcutsCalls = 0;

  @override
  Future<void> sessionSendMouse({
    required SessionID sessionId,
    required String msg,
    dynamic hint,
  }) async {
    sentMouse.add(msg);
  }

  @override
  Future<void> sessionSendPointer({
    required SessionID sessionId,
    required String msg,
    dynamic hint,
  }) async {
    sentPointer.add(msg);
  }

  @override
  String getLocalFlutterOption({required String k, dynamic hint}) =>
      localFlutterOptions[k] ?? '';

  @override
  Future<void> setLocalFlutterOption({
    required String k,
    required String v,
    dynamic hint,
  }) async {
    localFlutterOptions[k] = v;
  }

  @override
  void mainReloadKeyboardShortcuts({dynamic hint}) {
    reloadShortcutsCalls++;
  }

  @override
  bool sessionGetToggleOptionSync({
    required SessionID sessionId,
    required String arg,
    dynamic hint,
  }) =>
      false;

  @override
  Future<String?> sessionGetViewStyle({
    required SessionID sessionId,
    dynamic hint,
  }) async =>
      kRemoteViewStyleAdaptive;

  @override
  bool mainIsCanInputMonitoring({required bool prompt, dynamic hint}) => true;

  @override
  bool mainHasFileClipboard({dynamic hint}) => false;

  @override
  Future<void> sessionEnterOrLeave({
    required SessionID sessionId,
    required bool enter,
    dynamic hint,
  }) async {}

  @override
  Future<void> setCurSessionId({
    required SessionID sessionId,
    dynamic hint,
  }) async {}

  @override
  String mainGetInputSource({dynamic hint}) => kVibeInputSourceGrab;

  @override
  Future<void> sessionInputKey({
    required SessionID sessionId,
    required String name,
    required bool down,
    required bool press,
    required bool alt,
    required bool ctrl,
    required bool shift,
    required bool command,
    dynamic hint,
  }) async {}

  @override
  String mainGetMainDisplay({dynamic hint}) => '';

  @override
  String mainGetLocalOption({required String key, dynamic hint}) => '';

  @override
  Future<String> mainGetOption({required String key, dynamic hint}) async => '';

  @override
  Future<String?> sessionGetOption({
    required SessionID sessionId,
    required String arg,
    dynamic hint,
  }) async =>
      '';

  @override
  Future<String?> sessionGetImageQuality({
    required SessionID sessionId,
    dynamic hint,
  }) async =>
      'balanced';
}

class _FakeFFI implements FFI {
  _FakeFFI({CanvasModel? canvasModel}) : _canvasModel = canvasModel;

  final CanvasModel? _canvasModel;

  @override
  String id = 'c5-peer-01';

  @override
  ConnType connType = ConnType.defaultConn;

  @override
  bool closed = false;

  @override
  UuidValue get sessionId => _c5SessionId;

  @override
  late final FfiModel ffiModel = FfiModel(WeakReference(this));

  @override
  late final QualityMonitorModel qualityMonitorModel =
      QualityMonitorModel(WeakReference(this));

  @override
  late final InputModel inputModel = InputModel(WeakReference(this));

  @override
  CanvasModel get canvasModel => _canvasModel!;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _TestCanvas extends ChangeNotifier implements CanvasModel {
  _TestCanvas(String style)
      : viewStyle = ViewStyle(
          style: style,
          width: 1440,
          height: 900,
          displayWidth: 2560,
          displayHeight: 1440,
        );

  @override
  final ViewStyle viewStyle;

  @override
  double devicePixelRatio = 2.0;

  @override
  double scale = 1.0;

  @override
  final imageOverflow = false.obs;

  @override
  bool get cursorEmbedded => false;

  @override
  Size get size => const Size(1440, 900);

  @override
  double get x => 0;

  @override
  double get y => 0;

  @override
  double getAdjustY() => 0;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _TestImage extends ChangeNotifier implements ImageModel {
  @override
  bool get useTextureRender => false;

  @override
  ui.Image? get image => null;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _TestCursor extends CursorModel {
  _TestCursor(
    this.cache,
    FFI ffi, {
    ui.Image? testImage,
    double testHotx = 0,
    double testHoty = 0,
    double testX = 0,
    double testY = 0,
  })  : _testImage = testImage,
        _testHotx = testHotx,
        _testHoty = testHoty,
        _testX = testX,
        _testY = testY,
        super(WeakReference(ffi));

  @override
  final CursorData cache;
  final ui.Image? _testImage;
  final double _testHotx;
  final double _testHoty;
  final double _testX;
  final double _testY;

  @override
  ui.Image? get image => _testImage ?? super.image;
  @override
  double get hotx => _testImage != null ? _testHotx : super.hotx;
  @override
  double get hoty => _testImage != null ? _testHoty : super.hoty;
  @override
  double get x => _testImage != null ? _testX : super.x;
  @override
  double get y => _testImage != null ? _testY : super.y;

  void notifyForTest() => notifyListeners();
}

class _CountingChild extends StatelessWidget {
  const _CountingChild({required this.onBuild});

  final VoidCallback onBuild;

  @override
  Widget build(BuildContext context) {
    onBuild();
    return const SizedBox(width: 200, height: 160);
  }
}

Display _makeDisplay({
  required int width,
  required int height,
  int? scaledWidth,
}) {
  final fakeFfi = _FakeFFI();
  return fakeFfi.ffiModel.evtToDisplay({
    'x': 0,
    'y': 0,
    'width': width,
    'height': height,
    if (scaledWidth != null) 'scaled_width': scaledWidth,
  });
}

Uint8List _makeSolidPng(int width, int height) {
  final image = img.Image(width: width, height: height, numChannels: 4);
  for (final p in image) {
    p.setRgba(12, 34, 56, 255);
  }
  return Uint8List.fromList(img.encodePng(image));
}

CursorData _makeCursorData(
  int width,
  int height, {
  Offset hotspot = const Offset(10, 14),
}) {
  final image = img.Image(width: width, height: height, numChannels: 4);
  for (final p in image) {
    p.setRgba(20, 40, 60, 255);
  }
  return CursorData(
    peerId: 'c5',
    id: 'c5_${width}x$height',
    image: image,
    scale: 1.0,
    data: Uint8List.fromList(img.encodePng(image)),
    hotxOrigin: hotspot.dx,
    hotyOrigin: hotspot.dy,
    width: width,
    height: height,
  );
}

int _computeIeeeCrc32(List<int> bytes) {
  var crc = 0xFFFFFFFF;
  for (final b in bytes) {
    crc ^= b;
    for (var i = 0; i < 8; i++) {
      crc = (crc & 1) != 0 ? (0xEDB88320 ^ (crc >>> 1)) : (crc >>> 1);
    }
  }
  return (crc ^ 0xFFFFFFFF) & 0xFFFFFFFF;
}

({int xPpu, int yPpu, int unit, int storedCrc, int computedCrc, int count})
    _parsePhysChunks(Uint8List png) {
  final view = ByteData.sublistView(png);
  var offset = 8;
  var count = 0;
  var xPpu = 0;
  var yPpu = 0;
  var unit = 0;
  var storedCrc = 0;
  var computedCrc = 0;
  while (offset + 12 <= png.length) {
    final len = view.getUint32(offset, Endian.big);
    final type = String.fromCharCodes(png.sublist(offset + 4, offset + 8));
    if (type == 'pHYs') {
      count++;
      xPpu = view.getUint32(offset + 8, Endian.big);
      yPpu = view.getUint32(offset + 12, Endian.big);
      unit = png[offset + 16];
      storedCrc = view.getUint32(offset + 17, Endian.big);
      computedCrc = _computeIeeeCrc32(png.sublist(offset + 4, offset + 17));
    }
    offset += 12 + len;
  }
  return (
    xPpu: xPpu,
    yPpu: yPpu,
    unit: unit,
    storedCrc: storedCrc,
    computedCrc: computedCrc,
    count: count,
  );
}

Widget _wrapApp({
  required Widget child,
  VibeLocale locale = VibeLocale.zhCn,
  VibeGlassTheme glass = VibeGlassTheme.light,
}) {
  return VibeL10nScope(
    locale: locale,
    child: MaterialApp(
      theme: ThemeData(
        brightness: glass.brightness,
        extensions: [glass],
      ),
      home: Scaffold(body: child),
    ),
  );
}

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();

  group('C5-1 · Smooth macOS Trackpad Scroll, Momentum, Magic Mouse & Pinch', () {
    test('sub-pixel trackpad scroll accumulates and emits began/changed/ended',
        () {
      final mockBind = _C5Binding();
      platformFFI.setBindingForTesting(mockBind);

      final fakeFfi = _FakeFFI();
      fakeFfi.ffiModel.pi.platform = kPeerPlatformMacOS;
      final input = InputModel(WeakReference(fakeFfi));

      input.onPointerPanZoomStart(
        const PointerPanZoomStartEvent(timeStamp: Duration(milliseconds: 100)),
      );
      // Sub-pixel deltas: 0.4 + 0.4 = 0.8 (nothing sent yet), +0.4 = 1.2 (send 1, rem 0.2)
      input.onPointerPanZoomUpdate(
        const PointerPanZoomUpdateEvent(
          timeStamp: Duration(milliseconds: 116),
          panDelta: Offset(0, 0.4),
          scale: 1.0,
        ),
      );
      input.onPointerPanZoomUpdate(
        const PointerPanZoomUpdateEvent(
          timeStamp: Duration(milliseconds: 132),
          panDelta: Offset(0, 0.4),
          scale: 1.0,
        ),
      );
      expect(mockBind.sentMouse, isEmpty);

      input.onPointerPanZoomUpdate(
        const PointerPanZoomUpdateEvent(
          timeStamp: Duration(milliseconds: 148),
          panDelta: Offset(0, 0.4),
          scale: 1.0,
        ),
      );
      expect(mockBind.sentMouse, hasLength(1));
      expect(jsonDecode(mockBind.sentMouse.last), {
        'type': 'trackpad',
        'x': '0',
        'y': '1',
        'phase': 'began',
      });

      // Next delta: 0.2 + 1.9 = 2.1 -> sends 2 with phase=changed
      input.onPointerPanZoomUpdate(
        const PointerPanZoomUpdateEvent(
          timeStamp: Duration(milliseconds: 164),
          panDelta: Offset(0, 1.9),
          scale: 1.0,
        ),
      );
      expect(mockBind.sentMouse, hasLength(2));
      expect(jsonDecode(mockBind.sentMouse.last), {
        'type': 'trackpad',
        'x': '0',
        'y': '2',
        'phase': 'changed',
      });

      // Pause gently before ending so velocity drops below momentum threshold
      input.onPointerPanZoomUpdate(
        const PointerPanZoomUpdateEvent(
          timeStamp: Duration(milliseconds: 240),
          panDelta: Offset.zero,
          scale: 1.0,
        ),
      );
      input.onPointerPanZoomUpdate(
        const PointerPanZoomUpdateEvent(
          timeStamp: Duration(milliseconds: 320),
          panDelta: Offset.zero,
          scale: 1.0,
        ),
      );
      input.onPointerPanZoomEnd(
        const PointerPanZoomEndEvent(timeStamp: Duration(milliseconds: 340)),
      );

      expect(jsonDecode(mockBind.sentMouse.last), {
        'type': 'trackpad',
        'x': '0',
        'y': '0',
        'phase': 'ended',
      });
      // Scroll gesture without pinch must NOT emit spurious scale=0 pointer event on macOS.
      expect(mockBind.sentPointer, isEmpty);
      expect(input.isFlingActive, isFalse);
    });

    test(
        'VibeTrackpadAccumulator momentum follows exponential decay and emits momentum_begin/continue/end',
        () {
      final acc = VibeTrackpadAccumulator();
      var velocity = const Offset(0, 420);
      final phases = <String>[];
      var totalY = 0;

      for (var step = 0; step < 300; step++) {
        final res = acc.stepMacMomentum(velocity, 0.008);
        if (res.phase != null) {
          phases.add(res.phase!);
          totalY += res.y;
        }
        velocity = res.nextVelocity;
        if (res.finished) {
          if (res.emitMomentumEnd) {
            phases.add('momentum_end');
          }
          break;
        }
      }

      expect(phases.first, 'momentum_begin');
      expect(phases.last, 'momentum_end');
      expect(phases.where((p) => p == 'momentum_continue'), isNotEmpty);
      expect(totalY, greaterThan(100));
    });

    test(
        'live macOS momentum emits momentum_begin/continue and interrupting via waitLastFlingDone emits momentum_end without blocking',
        () async {
      final mockBind = _C5Binding();
      platformFFI.setBindingForTesting(mockBind);

      final fakeFfi = _FakeFFI();
      fakeFfi.ffiModel.pi.platform = kPeerPlatformMacOS;
      final input = InputModel(WeakReference(fakeFfi));

      input.onPointerPanZoomStart(
        const PointerPanZoomStartEvent(timeStamp: Duration(milliseconds: 10)),
      );
      input.onPointerPanZoomUpdate(
        const PointerPanZoomUpdateEvent(
          timeStamp: Duration(milliseconds: 26),
          panDelta: Offset(0, 24),
          scale: 1.0,
        ),
      );
      input.onPointerPanZoomUpdate(
        const PointerPanZoomUpdateEvent(
          timeStamp: Duration(milliseconds: 42),
          panDelta: Offset(0, 28),
          scale: 1.0,
        ),
      );
      input.onPointerPanZoomEnd(
        const PointerPanZoomEndEvent(timeStamp: Duration(milliseconds: 50)),
      );
      expect(input.isFlingActive, isTrue);

      // Let 120Hz timer fire a few momentum ticks
      await Future<void>.delayed(const Duration(milliseconds: 45));

      final phasesBeforeStop = mockBind.sentMouse
          .map((m) => (jsonDecode(m) as Map<String, dynamic>)['phase'])
          .toList();
      expect(phasesBeforeStop, contains('began'));
      expect(phasesBeforeStop, contains('changed'));
      expect(phasesBeforeStop, contains('ended'));
      expect(phasesBeforeStop, contains('momentum_begin'));

      final sw = Stopwatch()..start();
      input.waitLastFlingDone();
      sw.stop();
      expect(sw.elapsedMilliseconds, lessThan(20));
      expect(input.isFlingActive, isFalse);

      final lastMsg = jsonDecode(mockBind.sentMouse.last) as Map<String, dynamic>;
      expect(lastMsg, {
        'type': 'trackpad',
        'x': '0',
        'y': '0',
        'phase': 'momentum_end',
      });

      final countAfterCancel = mockBind.sentMouse.length;
      await Future<void>.delayed(const Duration(milliseconds: 30));
      expect(mockBind.sentMouse.length, countAfterCancel);
    });

    test('Magic Mouse / smooth wheel forwards continuous pixel deltas on Mac->Mac with preserved sign',
        () {
      final mockBind = _C5Binding();
      platformFFI.setBindingForTesting(mockBind);

      final fakeFfi = _FakeFFI();
      fakeFfi.ffiModel.pi.platform = kPeerPlatformMacOS;
      final input = InputModel(WeakReference(fakeFfi));

      // On macOS host, PointerScrollEvent forwards continuous pixel trackpad JSON without phase.
      input.onPointerSignalImage(
        const PointerScrollEvent(scrollDelta: Offset(0.4, 0.6)),
      );
      input.onPointerSignalImage(
        const PointerScrollEvent(scrollDelta: Offset(0.8, 0.7)),
      );
      // Accumulated: dx = -1.2 -> -1 (rem -0.2), dy = -1.3 -> -1 (rem -0.3)
      if (Platform.isMacOS) {
        expect(mockBind.sentMouse, hasLength(1));
        final decoded =
            jsonDecode(mockBind.sentMouse.single) as Map<String, dynamic>;
        expect(decoded['type'], 'trackpad');
        expect(decoded['x'], '-1');
        expect(decoded['y'], '-1');
        expect(decoded.containsKey('phase'), isFalse);
      }

      // Also verify pure helper directly (platform-independent)
      final acc = VibeTrackpadAccumulator();
      expect(acc.consumeMacWheelScroll(0.0, 0.4), isNull);
      expect(acc.consumeMacWheelScroll(0.0, 0.7), (x: 0, y: -1));
      expect(acc.consumeMacWheelScroll(-2.5, 0.0), (x: 2, y: 0));
    });

    test('pinch preserves sub-integer scale deltas instead of dropping slow pinches',
        () {
      final mockBind = _C5Binding();
      platformFFI.setBindingForTesting(mockBind);

      final fakeFfi = _FakeFFI();
      fakeFfi.ffiModel.pi.platform = kPeerPlatformMacOS;
      final input = InputModel(WeakReference(fakeFfi));

      input.onPointerPanZoomStart(const PointerPanZoomStartEvent());
      // Slow pinch steps < 0.001 each that previously truncated to 0 forever
      input.onPointerPanZoomUpdate(
        const PointerPanZoomUpdateEvent(scale: 1.0004),
      );
      input.onPointerPanZoomUpdate(
        const PointerPanZoomUpdateEvent(scale: 1.0008),
      );
      expect(mockBind.sentPointer, isEmpty);

      input.onPointerPanZoomUpdate(
        const PointerPanZoomUpdateEvent(scale: 1.0012),
      );
      expect(mockBind.sentPointer, hasLength(1));
      final sent = jsonDecode(mockBind.sentPointer.single) as Map<String, dynamic>;
      expect((sent['v'] as Map<String, dynamic>)['t'], 'scale');
      expect((sent['v'] as Map<String, dynamic>)['v'], 1);

      input.onPointerPanZoomEnd(const PointerPanZoomEndEvent());
      // Because pinch was active, scale=0 IS sent on end.
      expect(mockBind.sentPointer, hasLength(2));
      final endSent =
          jsonDecode(mockBind.sentPointer.last) as Map<String, dynamic>;
      expect((endSent['v'] as Map<String, dynamic>)['t'], 'scale');
      expect((endSent['v'] as Map<String, dynamic>)['v'], 0);
    });

    test(
        'enterOrLeave(false) during active pinch emits scale=0 and resets gesture; enterOrLeave(true) cancels 120Hz momentum cleanly',
        () async {
      final mockBind = _C5Binding();
      platformFFI.setBindingForTesting(mockBind);

      final fakeFfi = _FakeFFI();
      fakeFfi.ffiModel.pi.platform = kPeerPlatformMacOS;
      final input = InputModel(WeakReference(fakeFfi));

      // P1-1: Interrupted pinch must emit scale=0 on enterOrLeave(false) and reset state.
      input.onPointerPanZoomStart(const PointerPanZoomStartEvent());
      input.onPointerPanZoomUpdate(
        const PointerPanZoomUpdateEvent(scale: 1.05),
      );
      expect(mockBind.sentPointer, hasLength(1));

      input.enterOrLeave(false);
      expect(mockBind.sentPointer, hasLength(2));
      final leaveScale =
          jsonDecode(mockBind.sentPointer.last) as Map<String, dynamic>;
      expect((leaveScale['v'] as Map<String, dynamic>)['t'], 'scale');
      expect((leaveScale['v'] as Map<String, dynamic>)['v'], 0);

      // A second enterOrLeave(false) must not emit duplicate scale=0.
      input.enterOrLeave(false);
      expect(mockBind.sentPointer, hasLength(2));

      // P1-2: enterOrLeave(true) must cancel active 120Hz momentum, emit momentum_end,
      // clear isFlingActive, and emit zero trailing mouse packets.
      input.onPointerPanZoomStart(
        const PointerPanZoomStartEvent(timeStamp: Duration(milliseconds: 10)),
      );
      input.onPointerPanZoomUpdate(
        const PointerPanZoomUpdateEvent(
          timeStamp: Duration(milliseconds: 26),
          panDelta: Offset(0, 26),
          scale: 1.0,
        ),
      );
      input.onPointerPanZoomUpdate(
        const PointerPanZoomUpdateEvent(
          timeStamp: Duration(milliseconds: 42),
          panDelta: Offset(0, 28),
          scale: 1.0,
        ),
      );
      input.onPointerPanZoomEnd(
        const PointerPanZoomEndEvent(timeStamp: Duration(milliseconds: 50)),
      );
      expect(input.isFlingActive, isTrue);

      await Future<void>.delayed(const Duration(milliseconds: 25));
      input.enterOrLeave(true);
      expect(input.isFlingActive, isFalse);

      final lastMsg =
          jsonDecode(mockBind.sentMouse.last) as Map<String, dynamic>;
      expect(lastMsg, {
        'type': 'trackpad',
        'x': '0',
        'y': '0',
        'phase': 'momentum_end',
      });

      final countAfterReenter = mockBind.sentMouse.length;
      await Future<void>.delayed(const Duration(milliseconds: 30));
      expect(mockBind.sentMouse.length, countAfterReenter);
    });
  });

  group('C5-2 · Retina 2x PNG pHYs Injection & Cursor Scaling', () {
    const channel = MethodChannel('flutter_custom_cursor');
    final registrations = <Map<dynamic, dynamic>>[];

    setUp(() {
      registrations.clear();
      binding.defaultBinaryMessenger.setMockMethodCallHandler(channel,
          (call) async {
        if (!call.method.startsWith('createCustomCursor')) return null;
        final args = call.arguments as Map<dynamic, dynamic>;
        registrations.add(args);
        return args['name'];
      });
    });

    tearDown(() {
      binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, null);
    });

    test(
        'injectPngPhysChunk leaves 1x PNG untouched and injects valid 5669 px/m CRC-32 pHYs for 2x',
        () {
      final srcPng = _makeSolidPng(48, 48);

      // 1x untouched
      final untouched = injectPngPhysChunk(srcPng, 1.0);
      expect(identical(untouched, srcPng), isTrue);

      // 2x Retina -> 5669 px/m (144 DPI)
      final retinaPng = injectPngPhysChunk(srcPng, 2.0);
      expect(retinaPng.length, greaterThan(srcPng.length));

      final phys = _parsePhysChunks(retinaPng);
      expect(phys.count, 1);
      expect(phys.xPpu, 5669);
      expect(phys.yPpu, 5669);
      expect(phys.unit, 1);
      expect(phys.storedCrc, phys.computedCrc);

      // Must remain cleanly decodable by package:image
      final decoded = img.decodePng(retinaPng);
      expect(decoded, isNotNull);
      expect((decoded!.width, decoded.height), (48, 48));

      // Re-injecting replaces existing pHYs instead of duplicating it
      final replaced = injectPngPhysChunk(retinaPng, 3.0);
      final phys3 = _parsePhysChunks(replaced);
      expect(phys3.count, 1);
      expect(phys3.xPpu, (72.0 * 3.0 / 0.0254).round());
      expect(phys3.storedCrc, phys3.computedCrc);
    });

    test('PeerInfo.cursorPixelScale validates bounds and defaults to 1.0', () {
      final pi = PeerInfo();
      expect(pi.cursorPixelScale, 1.0);

      pi.platformAdditions = {kPlatformAdditionsCursorPixelScale: 2.0};
      expect(pi.cursorPixelScale, 2.0);

      pi.platformAdditions = {kPlatformAdditionsCursorPixelScale: 0.5};
      expect(pi.cursorPixelScale, 1.0);

      pi.platformAdditions = {kPlatformAdditionsCursorPixelScale: 8.0};
      expect(pi.cursorPixelScale, 1.0);

      pi.platformAdditions = {kPlatformAdditionsCursorPixelScale: 'bad'};
      expect(pi.cursorPixelScale, 1.0);
    });

    test(
        'resolveDesktopCursorRasterAndBacking preserves 1x hosts and avoids downscale on 2x macOS Retina',
        () {
      // New 2x host on 2x Retina Mac: 48x48 stays 48x48 (rasterScale=1.0) with backingScale=2.0
      final retina2x = resolveDesktopCursorRasterAndBacking(
        logicalScale: 1.0,
        cursorPixelScale: 2.0,
        devicePixelRatio: 2.0,
        isMacOSController: true,
      );
      expect(retina2x.rasterScale, 1.0);
      expect(retina2x.backingScale, 2.0);

      // New 2x host on 1x external monitor: downscales 48x48 -> 24x24 (rasterScale=0.5, backingScale=1.0)
      final external1x = resolveDesktopCursorRasterAndBacking(
        logicalScale: 1.0,
        cursorPixelScale: 2.0,
        devicePixelRatio: 1.0,
        isMacOSController: true,
      );
      expect(external1x.rasterScale, 0.5);
      expect(external1x.backingScale, 1.0);

      // Legacy 1x host: completely unchanged
      final legacy = resolveDesktopCursorRasterAndBacking(
        logicalScale: 0.75,
        cursorPixelScale: 1.0,
        devicePixelRatio: 2.0,
        isMacOSController: true,
      );
      expect(legacy.rasterScale, 0.75);
      expect(legacy.backingScale, 1.0);
    });

    test(
        'buildCursorOfCache injects 2x pHYs, halves logical hotspot, and isolates cache keys on macOS',
        () async {
      final canvas = _TestCanvas(kRemoteViewStyleOriginal);
      final fakeFfi = _FakeFFI(canvasModel: canvas);
      final cursor = _TestCursor(
        _makeCursorData(48, 48, hotspot: const Offset(10, 14)),
        fakeFfi,
      );
      addTearDown(cursor.dispose);
      addTearDown(canvas.dispose);

      buildCursorOfCache(cursor, 1.0, cursor.cache, backingScale: 2.0);
      await Future<void>.delayed(Duration.zero);

      if (Platform.isMacOS) {
        expect(registrations, hasLength(1));
        final args = registrations.single;
        expect(args['name'], contains('_bs200'));
        expect(args['hotX'], 5.0);
        expect(args['hotY'], 7.0);
        final phys = _parsePhysChunks(args['buffer'] as Uint8List);
        expect(phys.count, 1);
        expect(phys.xPpu, 5669);
        expect(phys.storedCrc, phys.computedCrc);

        // Registering same raster at 1x backingScale uses a distinct native key
        buildCursorOfCache(cursor, 1.0, cursor.cache, backingScale: 1.0);
        await Future<void>.delayed(Duration.zero);
        expect(registrations, hasLength(2));
        expect(registrations.last['name'], isNot(contains('_bs200')));
        expect(registrations.last['hotX'], 10.0);
        expect(registrations.last['hotY'], 14.0);
      }
    });
  });

  group('C5-3 · S2 1x Original Canvas Scale, Cursor Scale & CursorModel Rebuild Isolation',
      () {
    test('resolveOriginalCanvasScale fixes S2 1x on Retina while preserving all other cases',
        () {
      // Retina 2x capture on Retina Mac (dpr=2): 0.5
      expect(
        resolveOriginalCanvasScale(
          devicePixelRatio: 2.0,
          peerPlatform: kPeerPlatformMacOS,
          activeDisplayScale: 2.0,
          isAllDisplay: false,
        ),
        0.5,
      );
      // S2 1x logical capture on Retina Mac (dpr=2): 1.0 (fixes 1/4 area bug!)
      expect(
        resolveOriginalCanvasScale(
          devicePixelRatio: 2.0,
          peerPlatform: kPeerPlatformMacOS,
          activeDisplayScale: 1.0,
          isAllDisplay: false,
        ),
        1.0,
      );
      // Retina 2x capture on 1x external monitor (dpr=1): 1.0
      expect(
        resolveOriginalCanvasScale(
          devicePixelRatio: 1.0,
          peerPlatform: kPeerPlatformMacOS,
          activeDisplayScale: 2.0,
          isAllDisplay: false,
        ),
        1.0,
      );
      // 1x capture on 1x monitor: 1.0
      expect(
        resolveOriginalCanvasScale(
          devicePixelRatio: 1.0,
          peerPlatform: kPeerPlatformMacOS,
          activeDisplayScale: 1.0,
          isAllDisplay: false,
        ),
        1.0,
      );
      // Non-macOS & All-Displays remain 1 / dpr
      expect(
        resolveOriginalCanvasScale(
          devicePixelRatio: 2.0,
          peerPlatform: kPeerPlatformWindows,
          activeDisplayScale: 1.0,
          isAllDisplay: false,
        ),
        0.5,
      );
      expect(
        resolveOriginalCanvasScale(
          devicePixelRatio: 2.0,
          peerPlatform: kPeerPlatformMacOS,
          activeDisplayScale: 1.0,
          isAllDisplay: true,
        ),
        0.5,
      );
    });

    testWidgets(
        'S2 1x Original mode registers full 1.0x cursor and CursorModel updates do NOT rebuild video subtree',
        (tester) async {
      const channel = MethodChannel('flutter_custom_cursor');
      final registrations = <Map<dynamic, dynamic>>[];
      binding.defaultBinaryMessenger.setMockMethodCallHandler(channel,
          (call) async {
        if (!call.method.startsWith('createCustomCursor')) return null;
        final args = call.arguments as Map<dynamic, dynamic>;
        registrations.add(args);
        return args['name'];
      });
      addTearDown(() => binding.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, null));

      final canvas = _TestCanvas(kRemoteViewStyleOriginal)
        ..devicePixelRatio = 2.0
        ..scale = 1.0; // S2 1x Original scale from resolveOriginalCanvasScale
      final fakeFfi = _FakeFFI(canvasModel: canvas);
      fakeFfi.ffiModel.pi.platform = kPeerPlatformMacOS;
      // S2 1x capture display (scale == 1.0)
      final s2Display = _makeDisplay(width: 2560, height: 1440);
      expect(s2Display.scale, 1.0);
      fakeFfi.ffiModel.pi.displays.add(s2Display);
      fakeFfi.ffiModel.pi.currentDisplay = 0;

      final cursor = _TestCursor(_makeCursorData(32, 32), fakeFfi);
      final imageModel = _TestImage();
      addTearDown(cursor.dispose);
      addTearDown(canvas.dispose);
      addTearDown(imageModel.dispose);

      var listenerChildBuilds = 0;
      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: MediaQuery(
            data: const MediaQueryData(devicePixelRatio: 2.0),
            child: MultiProvider(
              providers: [
                ChangeNotifierProvider<ImageModel>.value(value: imageModel),
                ChangeNotifierProvider<CanvasModel>.value(value: canvas),
                ChangeNotifierProvider<CursorModel>.value(value: cursor),
              ],
              child: ImagePaint(
                ffi: fakeFfi,
                id: 'c5-s2',
                zoomCursor: false.obs,
                cursorOverImage: true.obs,
                keyboardEnabled: true.obs,
                remoteCursorMoved: false.obs,
                listenerBuilder: (child) => Stack(
                  children: [
                    child,
                    _CountingChild(onBuild: () => listenerChildBuilds++),
                  ],
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pump();

      // Verify full 1.0x cursor (32x32, NOT 16x16 half-size!)
      expect(registrations, isNotEmpty);
      expect(
        (registrations.last['width'], registrations.last['height']),
        (32, 32),
      );
      expect(listenerChildBuilds, 1);

      // Simulate 60 Hz CursorModel.notifyListeners() updates
      for (var i = 0; i < 10; i++) {
        cursor.notifyForTest();
        await tester.pump();
      }

      // Video subtree / listener child must NOT have rebuilt on CursorModel updates!
      expect(listenerChildBuilds, 1);

      await tester.pumpWidget(const SizedBox.shrink());
    });

    testWidgets(
        'mobile CursorPaint (remote_page & floating_mouse) scales 2x Retina host cursor and hotspot accurately',
        (tester) async {
      // Create a real 64x64 ui.Image representing a 32x32 logical cursor at 2x Retina
      // with hotspot at (32, 32) physical == (16, 16) logical.
      final recorder = ui.PictureRecorder();
      Canvas(recorder).drawRect(
        const Rect.fromLTWH(0, 0, 64, 64),
        Paint()..color = const Color(0xFFFFFFFF),
      );
      final picture = recorder.endRecording();
      final cursorImg = await picture.toImage(64, 64);
      addTearDown(cursorImg.dispose);

      final canvas = _TestCanvas(kRemoteViewStyleAdaptive)
        ..scale = 1.0;
      final fakeFfi = _FakeFFI(canvasModel: canvas);
      fakeFfi.ffiModel.pi.platform = kPeerPlatformMacOS;
      fakeFfi.ffiModel.pi.platformAdditions[kPlatformAdditionsCursorPixelScale] =
          2.0;

      final cursor = _TestCursor(
        _makeCursorData(64, 64, hotspot: const Offset(32, 32)),
        fakeFfi,
        testImage: cursorImg,
        testHotx: 32.0,
        testHoty: 32.0,
        testX: 100.0,
        testY: 200.0,
      );
      addTearDown(cursor.dispose);
      addTearDown(canvas.dispose);

      // 1) mobile/pages/remote_page.dart CursorPaint
      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: MultiProvider(
            providers: [
              ChangeNotifierProvider<FfiModel>.value(value: fakeFfi.ffiModel),
              ChangeNotifierProvider<CanvasModel>.value(value: canvas),
              ChangeNotifierProvider<CursorModel>.value(value: cursor),
            ],
            child: mobile_remote.CursorPaint('c5-mobile-cursor'),
          ),
        ),
      );
      final mobilePainter = tester
          .widget<CustomPaint>(find.byType(CustomPaint))
          .painter as ImagePainter;
      // scale = s2 / pixelScale = 1.0 / 2.0 = 0.5 -> drawn size = 64 * 0.5 = 32 logical px
      expect(mobilePainter.scale, closeTo(0.5, 1e-6));
      // Drawn top-left on screen = painter.x * painter.scale = (100 - 16) * 2.0 * 0.5 = 84.0
      // So hotspot lands at 84.0 + 16.0 = 100.0 (exact m.x, 0 offset!)
      expect(mobilePainter.x * mobilePainter.scale, closeTo(84.0, 1e-6));
      expect(mobilePainter.y * mobilePainter.scale, closeTo(184.0, 1e-6));

      // 2) mobile/widgets/floating_mouse.dart CursorPaint
      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: ChangeNotifierProvider<CursorModel>.value(
            value: cursor,
            child: mobile_floating.CursorPaint(scale: 1.5),
          ),
        ),
      );
      final floatingPainter = tester
          .widget<CustomPaint>(find.byType(CustomPaint))
          .painter as ImagePainter;
      // scale = 1.5 / 2.0 = 0.75 -> drawn size = 64 * 0.75 = 48 (32 * 1.5),
      // hotspot offset = -32 * 0.75 = -24 (-16 * 1.5) -> exact 0 offset!
      expect(floatingPainter.scale, closeTo(0.75, 1e-6));
      expect(floatingPainter.x * floatingPainter.scale, closeTo(-24.0, 1e-6));
      expect(floatingPainter.y * floatingPainter.scale, closeTo(-24.0, 1e-6));

      await tester.pumpWidget(const SizedBox.shrink());
    });
  });

  group('C5-4 · VibeAutoHiDpiMatcher & Option Persistence', () {
    test(
        'VibeAutoHiDpiMatcher waits for resolutions, fires once, skips matched/disabled, and resets cleanly',
        () {
      final matcher = VibeAutoHiDpiMatcher();
      final displayLoDpi = _makeDisplay(width: 1920, height: 1080);
      final resolutions = [
        Resolution(1440, 900),
        Resolution(1920, 1080),
        Resolution(2560, 1440),
      ];
      final local = Resolution(1440, 900);

      // Disabled -> returns null without consuming attempted
      expect(
        matcher.takeResolutionToApply(
          enabled: false,
          isMacOSHost: true,
          canChangeResolution: true,
          currentDisplay: 0,
          displays: [displayLoDpi],
          resolutions: resolutions,
          localLogical: local,
        ),
        isNull,
      );
      expect(matcher.attempted, isFalse);

      // Empty resolutions (still loading) -> returns null without consuming attempted
      expect(
        matcher.takeResolutionToApply(
          enabled: true,
          isMacOSHost: true,
          canChangeResolution: true,
          currentDisplay: 0,
          displays: [displayLoDpi],
          resolutions: const [],
          localLogical: local,
        ),
        isNull,
      );
      expect(matcher.attempted, isFalse);

      // Ready -> fires ONCE with best-fit 1440x900
      final first = matcher.takeResolutionToApply(
        enabled: true,
        isMacOSHost: true,
        canChangeResolution: true,
        currentDisplay: 0,
        displays: [displayLoDpi],
        resolutions: resolutions,
        localLogical: local,
      );
      expect(first, isNotNull);
      expect((first!.width, first.height), (1440, 900));
      expect(matcher.attempted, isTrue);

      // Subsequent updates -> never re-fires
      final second = matcher.takeResolutionToApply(
        enabled: true,
        isMacOSHost: true,
        canChangeResolution: true,
        currentDisplay: 0,
        displays: [displayLoDpi],
        resolutions: resolutions,
        localLogical: local,
      );
      expect(second, isNull);

      // Reset -> skips when already matched (S2 1x capture with physical HiDPI flag)
      matcher.reset();
      expect(matcher.attempted, isFalse);

      // P2-1: syncPeerInfoEpoch re-arms on new live connection epoch (same-tab reconnect)
      // while staying idempotent within the same connection epoch.
      final epochMatcher = VibeAutoHiDpiMatcher();
      epochMatcher.syncPeerInfoEpoch(1);
      final firstConnect = epochMatcher.takeResolutionToApply(
        enabled: true,
        isMacOSHost: true,
        canChangeResolution: true,
        currentDisplay: 0,
        displays: [displayLoDpi],
        resolutions: resolutions,
        localLogical: local,
      );
      expect(firstConnect, isNotNull);
      expect(epochMatcher.attempted, isTrue);

      // Mid-session notification with same epoch must NOT re-arm.
      epochMatcher.syncPeerInfoEpoch(1);
      expect(epochMatcher.attempted, isTrue);

      // Cached peerInfo (epoch == 0) must NOT re-arm.
      epochMatcher.syncPeerInfoEpoch(0);
      expect(epochMatcher.attempted, isTrue);

      // Same-tab reconnect delivers new non-cached handlePeerInfo -> epoch 2 re-arms ONCE.
      epochMatcher.syncPeerInfoEpoch(2);
      expect(epochMatcher.attempted, isFalse);
      final afterReconnect = epochMatcher.takeResolutionToApply(
        enabled: true,
        isMacOSHost: true,
        canChangeResolution: true,
        currentDisplay: 0,
        displays: [displayLoDpi],
        resolutions: resolutions,
        localLogical: local,
      );
      expect(afterReconnect, isNotNull);
      expect((afterReconnect!.width, afterReconnect.height), (1440, 900));
      expect(epochMatcher.attempted, isTrue);

      final s2MatchedDisplay = _makeDisplay(width: 1440, height: 900);
      final skipped = matcher.takeResolutionToApply(
        enabled: true,
        isMacOSHost: true,
        canChangeResolution: true,
        currentDisplay: 0,
        displays: [s2MatchedDisplay],
        resolutions: resolutions,
        localLogical: local,
        platformAdditions: {
          kPlatformAdditionsDisplayHiDpiFlags: [true],
        },
      );
      expect(skipped, isNull);
      expect(matcher.attempted, isTrue);
    });

    test('VibeCapsLockPassthrough and VibeAutoMatchHiDpi parse/load/save cleanly',
        () async {
      final mockBind = _C5Binding();
      platformFFI.setBindingForTesting(mockBind);

      // Defaults: CapsLock passthrough ON, Auto-Match HiDPI OFF
      expect(VibeCapsLockPassthrough.load(), isTrue);
      expect(VibeAutoMatchHiDpi.load(), isFalse);

      await VibeCapsLockPassthrough.save(false);
      expect(mockBind.localFlutterOptions[kOptionVibeCapsLockPassthrough], 'N');
      expect(mockBind.reloadShortcutsCalls, 1);
      expect(VibeCapsLockPassthrough.load(), isFalse);

      await VibeCapsLockPassthrough.save(true);
      expect(mockBind.localFlutterOptions[kOptionVibeCapsLockPassthrough], 'Y');
      expect(mockBind.reloadShortcutsCalls, 2);
      expect(VibeCapsLockPassthrough.load(), isTrue);

      await VibeAutoMatchHiDpi.save(true);
      expect(mockBind.localFlutterOptions[kOptionVibeAutoMatchHiDpi], 'Y');
      expect(VibeAutoMatchHiDpi.load(), isTrue);

      await VibeAutoMatchHiDpi.save(false);
      expect(mockBind.localFlutterOptions[kOptionVibeAutoMatchHiDpi], 'N');
      expect(VibeAutoMatchHiDpi.load(), isFalse);
    });
  });

  group('C5-5 · Folded Orb Rebuild Isolation & Bilingual Control Center / Settings Switches',
      () {
    testWidgets(
        'collapsed VibeFloatingControlCenter does NOT rebuild on 1Hz qualityMonitorModel notifications, expanded DOES update HUD toggle',
        (tester) async {
      tester.view.physicalSize = const Size(1280, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final mockBind = _C5Binding();
      platformFFI.setBindingForTesting(mockBind);

      final fakeFfi = _FakeFFI();
      initSharedStates(fakeFfi.id);
      addTearDown(() => removeSharedStates(fakeFfi.id));
      fakeFfi.ffiModel.pi.platform = kPeerPlatformMacOS;
      fakeFfi.ffiModel.pi.displays.add(_makeDisplay(width: 2560, height: 1440));
      fakeFfi.ffiModel.pi.currentDisplay = 0;

      // Track whether VibeFloatingControlCenter mounts a ListenableBuilder on qualityMonitorModel.
      var expanded = false;
      late StateSetter outerSetState;

      await tester.pumpWidget(
        _wrapApp(
          child: ChangeNotifierProvider<FfiModel>.value(
            value: fakeFfi.ffiModel,
            child: StatefulBuilder(
              builder: (context, setState) {
                outerSetState = setState;
                return Stack(
                  children: [
                    VibeFloatingControlCenter(
                      id: fakeFfi.id,
                      ffi: fakeFfi,
                      orbState: const VibeOrbState(),
                      hotkeyConfig: VibeHotkeyConfig.defaults,
                      expanded: expanded,
                      onExpandedChanged: (v) => setState(() => expanded = v),
                      onOrbStateChanged: (_) {},
                      onTogglePip: () {},
                      onHotkeyConfigChanged: (_) {},
                      onHotkeyRecordingChanged: (_) {},
                    ),
                  ],
                );
              },
            ),
          ),
        ),
      );
      await tester.pump();

      // Collapsed: zero floating orb occlusion and zero qualityMonitorModel listeners!
      expect(find.byKey(VibeControlCenterView.orbKey), findsNothing);
      expect(find.byKey(VibeControlCenterView.panelKey), findsNothing);
      // ignore: invalid_use_of_protected_member
      expect(fakeFfi.qualityMonitorModel.hasListeners, isFalse);

      // Firing 1Hz notifications while collapsed does nothing
      fakeFfi.qualityMonitorModel.setShow(true);
      await tester.pump();
      // ignore: invalid_use_of_protected_member
      expect(fakeFfi.qualityMonitorModel.hasListeners, isFalse);

      // Expand panel -> ListenableBuilder attaches and Dev Tools cascading submenu reflects live HUD state
      outerSetState(() => expanded = true);
      await tester.pumpAndSettle();
      expect(find.byKey(VibeControlCenterView.panelKey), findsOneWidget);
      // ignore: invalid_use_of_protected_member
      expect(fakeFfi.qualityMonitorModel.hasListeners, isTrue);

      await tester.tap(
        find.byKey(
          VibeControlCenterView.submenuTriggerKey(
            VibeControlCenterSubmenu.devTools,
          ),
        ),
      );
      await tester.pumpAndSettle();

      final hudSwitchOn = tester.widget<VibeGlassSwitch>(
        find.byKey(VibeControlCenterView.hudSwitchKey),
      );
      expect(hudSwitchOn.value, isTrue);

      fakeFfi.qualityMonitorModel.setShow(false);
      await tester.pump();

      final hudSwitchOff = tester.widget<VibeGlassSwitch>(
        find.byKey(VibeControlCenterView.hudSwitchKey),
      );
      expect(hudSwitchOff.value, isFalse);

      // Collapse again -> listener is detached!
      outerSetState(() => expanded = false);
      await tester.pumpAndSettle();
      // ignore: invalid_use_of_protected_member
      expect(fakeFfi.qualityMonitorModel.hasListeners, isFalse);

      await tester.pumpWidget(const SizedBox.shrink());
    });

    for (final locale in [VibeLocale.zhCn, VibeLocale.en]) {
      testWidgets(
          'VibeControlCenterView & VibeLocalSettingsView render and toggle auto-HiDPI & CapsLock switches (${locale.name})',
          (tester) async {
        tester.view.physicalSize = const Size(1280, 900);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        var autoHiDpi = false;
        var capsLock = true;
        final VibeStrings expectedStrings = locale == VibeLocale.zhCn
            ? const VibeStringsZhCn()
            : const VibeStringsEn();

        await tester.pumpWidget(
          _wrapApp(
            locale: locale,
            child: StatefulBuilder(
              builder: (context, setState) => Stack(
                children: [
                  VibeControlCenterView(
                    orbState: const VibeOrbState(),
                    hotkeyConfig: VibeHotkeyConfig.defaults,
                    expanded: true,
                    isFullscreen: false,
                    isOriginalViewStyle: false,
                    activeDisplay: _makeDisplay(width: 2560, height: 1440),
                    autoMatchHiDpiEnabled: autoHiDpi,
                    onToggleAutoMatchHiDpi: (v) =>
                        setState(() => autoHiDpi = v),
                    passThroughEnabled: true,
                    capsLockPassthroughEnabled: capsLock,
                    onToggleCapsLockPassthrough: (v) =>
                        setState(() => capsLock = v),
                    privacyModeEnabled: false,
                    muteEnabled: false,
                    lockAfterSessionEndEnabled: false,
                    hudEnabled: false,
                    qualityPanelBuilder: (_) => const SizedBox(height: 24),
                    onExpandedChanged: (_) {},
                    onOrbStateChanged: (_) {},
                    onToggleFullscreen: () {},
                    onToggleViewStyle: () {},
                    onEnterPip: () {},
                    onTogglePassThrough: (_) {},
                    onOpenHotkeyEditor: () {},
                    onTogglePrivacyMode: (_) {},
                    onToggleMute: (_) {},
                    onToggleLockAfterSessionEnd: (_) {},
                    onOpenPortForward: () {},
                    onOpenFileTransfer: () {},
                    onOpenTerminal: () {},
                    onToggleHud: (_) {},
                  ),
                ],
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text(expectedStrings.ccAutoHiDpiTitle), findsOneWidget);

        final autoSwitch = find.byKey(VibeControlCenterView.autoMatchHiDpiSwitchKey);
        await tester.ensureVisible(autoSwitch);
        await tester.tap(autoSwitch);
        await tester.pumpAndSettle();
        expect(autoHiDpi, isTrue);

        // Switch cascading submenu to Keyboard & Clipboard
        await tester.tap(
          find.byKey(
            VibeControlCenterView.submenuTriggerKey(
              VibeControlCenterSubmenu.keyboard,
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(
          find.text(expectedStrings.ccCapsLockPassthroughTitle),
          findsOneWidget,
        );

        final capsSwitch = find.byKey(VibeControlCenterView.capsLockSwitchKey);
        await tester.ensureVisible(capsSwitch);
        await tester.tap(capsSwitch);
        await tester.pumpAndSettle();
        expect(capsLock, isFalse);

        // Now verify VibeLocalSettingsView renders both switches across General & Shortcuts tabs
        var settingsAutoHiDpi = false;
        var settingsCapsLock = true;
        await tester.pumpWidget(
          _wrapApp(
            locale: locale,
            child: StatefulBuilder(
              builder: (context, setState) => VibeLocalSettingsView(
                snapshot: VibeLocalSettingsSnapshot(
                  allowIncoming: true,
                  privacyAutoMute: true,
                  defaultPrivacyMode: false,
                  defaultLockAfterSessionEnd: false,
                  keepAwakeWhenIdle: false,
                  autoMatchHiDpi: settingsAutoHiDpi,
                  capsLockPassthrough: settingsCapsLock,
                  gatewayHost: 'vr.example.com',
                  wssEnabled: true,
                  svcStatus: SvcStatus.ready,
                ),
                permissions: const VibePermissionSnapshot(
                  screenRecording: true,
                  accessibility: true,
                  inputMonitoring: true,
                ),
                hotkeyConfig: VibeHotkeyConfig.defaults,
                onToggleAllowIncoming: (_) {},
                onTogglePrivacyAutoMute: (_) {},
                onToggleDefaultPrivacyMode: (_) {},
                onToggleDefaultLockAfterEnd: (_) {},
                onToggleKeepAwakeWhenIdle: (_) {},
                onToggleAutoMatchHiDpi: (v) =>
                    setState(() => settingsAutoHiDpi = v),
                onToggleCapsLockPassthrough: (v) =>
                    setState(() => settingsCapsLock = v),
                onOpenHotkeyEditor: () {},
                onRequestPermission: (_) {},
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(
          find.text(expectedStrings.settingsAutoHiDpiTitle),
          findsOneWidget,
        );

        final sAuto = find.byKey(VibeLocalSettingsView.autoMatchHiDpiSwitchKey);
        await tester.ensureVisible(sAuto);
        await tester.tap(sAuto);
        await tester.pumpAndSettle();
        expect(settingsAutoHiDpi, isTrue);

        await tester.tap(
          find.byKey(
            VibeLocalSettingsView.tabKey(VibeLocalSettingsTab.shortcuts),
          ),
        );
        await tester.pumpAndSettle();
        expect(
          find.text(expectedStrings.settingsCapsLockPassthroughTitle),
          findsOneWidget,
        );

        final sCaps =
            find.byKey(VibeLocalSettingsView.capsLockPassthroughSwitchKey);
        await tester.ensureVisible(sCaps);
        await tester.tap(sCaps);
        await tester.pumpAndSettle();
        expect(settingsCapsLock, isFalse);
      });
    }
  });
}
