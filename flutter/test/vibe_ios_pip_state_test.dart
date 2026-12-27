import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_hbb/common/vibe_display_utils.dart';
import 'package:flutter_hbb/common/vibe_glass/vibe_glass_theme.dart';
import 'package:flutter_hbb/common/vibe_l10n/vibe_l10n.dart';
import 'package:flutter_hbb/common/vibe_quality.dart';
import 'package:flutter_hbb/mobile/pages/vibe_ios_remote_page.dart';
import 'package:flutter_hbb/mobile/widgets/vibe_ios_control_center_sheet.dart';
import 'package:flutter_hbb/mobile/widgets/vibe_ios_top_bar.dart';
import 'package:flutter_hbb/models/model.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:uuid/uuid.dart';

final _testSessionId = UuidValue('00000000-0000-4000-8000-000000000088');

class _FakePipHostBackend implements VibeIosPipHostBackend {
  bool supported = true;
  bool storedAutoStart = false;
  ({bool ok, String? reason}) startResult = (ok: true, reason: null);
  bool setAutoStartResult = true;

  int startCalls = 0;
  int? lastStartHandleId;
  bool? lastStartAutoStart;

  int stopCalls = 0;
  int teardownCalls = 0;

  int setAutoStartCalls = 0;
  bool? lastAutoStartEnabled;
  int? lastAutoStartHandleId;
  bool? lastAutoStartSessionActive;

  int feedSoftFrameCalls = 0;
  Uint8List? lastFeedBytes;
  int? lastFeedWidth;
  int? lastFeedHeight;
  int? lastFeedStride;
  Completer<bool>? pendingFeedCompleter;

  @override
  Future<bool> isPipSupported() async => supported;

  @override
  Future<({bool ok, String? reason})> startPip({
    int? handleId,
    bool? autoStart,
  }) async {
    startCalls++;
    lastStartHandleId = handleId;
    lastStartAutoStart = autoStart;
    return startResult;
  }

  @override
  Future<bool> stopPip({bool teardown = false}) async {
    stopCalls++;
    if (teardown) teardownCalls++;
    return true;
  }

  @override
  Future<bool> setPipAutoStart({
    required bool enabled,
    int? handleId,
    bool? sessionActive,
  }) async {
    setAutoStartCalls++;
    lastAutoStartEnabled = enabled;
    lastAutoStartHandleId = handleId;
    lastAutoStartSessionActive = sessionActive;
    if (setAutoStartResult) {
      storedAutoStart = enabled;
    }
    return setAutoStartResult;
  }

  @override
  Future<bool> getPipAutoStart() async => storedAutoStart;

  @override
  Future<bool> feedPipSoftFrame({
    required Uint8List bytes,
    required int width,
    required int height,
    int? stride,
  }) {
    feedSoftFrameCalls++;
    lastFeedBytes = bytes;
    lastFeedWidth = width;
    lastFeedHeight = height;
    lastFeedStride = stride;
    if (pendingFeedCompleter != null) {
      return pendingFeedCompleter!.future;
    }
    return Future<bool>.value(true);
  }
}

class _FakeUiFFI implements FFI {
  _FakeUiFFI();

  final VibeIosBackgroundRenderGate _gate = VibeIosBackgroundRenderGate();

  @override
  ConnType connType = ConnType.defaultConn;

  @override
  String id = 'peer_ios_pip_test';

  @override
  bool closed = false;

  @override
  UuidValue get sessionId => _testSessionId;

  @override
  bool get iosBackgroundRenderPaused => _gate.paused;

  @override
  late final FfiModel ffiModel = FfiModel(WeakReference(this));

  @override
  late final CursorModel cursorModel = CursorModel(WeakReference(this));

  @override
  late final QualityMonitorModel qualityMonitorModel =
      QualityMonitorModel(WeakReference(this));

  @override
  void setIosBackgroundRenderPaused(bool paused) {
    _gate.setPaused(
      paused,
      sessionClosed: closed,
      onReplayCursor: (deferred) => ffiModel.handleCursorData(
        deferred.id,
        deferred.hotx,
        deferred.hoty,
        deferred.width,
        deferred.height,
        deferred.colors,
      ),
    );
  }

  @override
  bool deferIosCursorIfBackgroundPaused({
    required String id,
    required int hotx,
    required int hoty,
    required int width,
    required int height,
    required Uint8List colors,
  }) {
    return _gate.deferCursorIfPaused(
      id: id,
      hotx: hotx,
      hoty: hoty,
      width: width,
      height: height,
      colors: colors,
    );
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

Widget _wrapApp(
  Widget child, {
  Brightness brightness = Brightness.light,
}) {
  final glass =
      brightness == Brightness.dark ? VibeGlassTheme.dark : VibeGlassTheme.light;
  return MaterialApp(
    theme: ThemeData(
      brightness: brightness,
      extensions: [glass],
    ),
    home: Scaffold(body: child),
  );
}

Future<void> _setViewport(WidgetTester tester, Size size) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(() {
    tester.view.resetPhysicalSize();
    tester.view.resetDevicePixelRatio();
  });
}

void main() {
  setUp(() {
    VibeL10n.setTestLocale(VibeLocale.zhCn);
  });

  tearDown(() {
    VibeL10n.setTestLocale(null);
  });

  group('VibeIosPipStateController', () {
    test('initializes supported & pre-warms auto-start when session active',
        () async {
      final backend = _FakePipHostBackend()
        ..supported = true
        ..storedAutoStart = true;
      final ctrl = VibeIosPipStateController(backend: backend);

      final snap = await ctrl.initialize(handleId: 42, sessionActive: true);
      expect(snap.supported, isTrue);
      expect(snap.status, VibeIosPipStatus.inactive);
      expect(snap.autoStart, isTrue);
      expect(snap.shouldFeedSoftFrames, isTrue);
      expect(backend.setAutoStartCalls, 1);
      expect(backend.lastAutoStartHandleId, 42);
      expect(backend.lastAutoStartSessionActive, isTrue);

      ctrl.dispose();
    });

    test('initializes unsupported device gracefully and blocks auto-start',
        () async {
      final backend = _FakePipHostBackend()
        ..supported = false
        ..storedAutoStart = true;
      final ctrl = VibeIosPipStateController(backend: backend);

      final snap = await ctrl.initialize(handleId: 7, sessionActive: true);
      expect(snap.supported, isFalse);
      expect(snap.status, VibeIosPipStatus.unsupported);
      expect(snap.autoStart, isFalse);
      expect(snap.shouldFeedSoftFrames, isFalse);

      final autoOk = await ctrl.setAutoStart(true, handleId: 7);
      expect(autoOk, isFalse);
      final startRes = await ctrl.startPip(handleId: 7);
      expect(startRes.ok, isFalse);
      expect(startRes.reason, 'unsupported');
      expect(backend.startCalls, 0);

      ctrl.dispose();
    });

    test('transitions through start -> active -> restored -> stopped -> failed',
        () async {
      final backend = _FakePipHostBackend();
      final ctrl = VibeIosPipStateController(backend: backend);
      await ctrl.initialize(handleId: 101, sessionActive: true);

      final res = await ctrl.startPip(handleId: 101);
      expect(res.ok, isTrue);
      expect(ctrl.snapshot.status, VibeIosPipStatus.starting);
      expect(backend.lastStartHandleId, 101);

      expect(
        ctrl.handleNativeEvent({'type': 'pipStateChanged', 'state': 'active'}),
        'active',
      );
      expect(ctrl.snapshot.isActive, isTrue);

      expect(
        ctrl.handleNativeEvent(
          {'type': 'pipStateChanged', 'state': 'restored'},
        ),
        'restored',
      );
      expect(ctrl.snapshot.status, VibeIosPipStatus.inactive);

      expect(
        ctrl.handleNativeEvent({'type': 'pipStateChanged', 'state': 'stopped'}),
        'stopped',
      );
      expect(ctrl.snapshot.status, VibeIosPipStatus.inactive);

      expect(
        ctrl.handleNativeEvent({
          'type': 'pipStateChanged',
          'state': 'failed',
          'reason': 'not_ready',
        }),
        'failed',
      );
      expect(ctrl.snapshot.status, VibeIosPipStatus.failed);
      expect(ctrl.snapshot.lastFailureReason, 'not_ready');

      expect(
        ctrl.handleNativeEvent({
          'type': 'pipStateChanged',
          'state': 'failed',
          'reason': 'unsupported',
        }),
        'failed',
      );
      expect(ctrl.snapshot.supported, isFalse);
      expect(ctrl.snapshot.status, VibeIosPipStatus.unsupported);

      expect(
        ctrl.handleNativeEvent({'type': 'otherEvent', 'state': 'active'}),
        isNull,
      );

      ctrl.dispose();
    });

    test('setAutoStart and syncSessionActiveHandle propagate handleId updates',
        () async {
      final backend = _FakePipHostBackend();
      final ctrl = VibeIosPipStateController(backend: backend);
      await ctrl.initialize(handleId: 0, sessionActive: false);

      expect(
        await ctrl.setAutoStart(true, handleId: 0, sessionActive: true),
        isTrue,
      );
      expect(ctrl.snapshot.autoStart, isTrue);
      expect(backend.setAutoStartCalls, 1);

      await ctrl.syncSessionActiveHandle(999, sessionActive: true);
      expect(backend.setAutoStartCalls, 2);
      expect(backend.lastAutoStartHandleId, 999);
      expect(backend.lastAutoStartSessionActive, isTrue);

      // Same handle & sessionActive does not emit redundant MethodChannel call.
      await ctrl.syncSessionActiveHandle(999, sessionActive: true);
      expect(backend.setAutoStartCalls, 2);

      expect(await ctrl.setAutoStart(false), isTrue);
      expect(ctrl.snapshot.autoStart, isFalse);

      ctrl.dispose();
    });

    test('onSoftRgbaFrame enforces gate, bounds, single-flight, and ~15fps throttle',
        () async {
      var now = DateTime(2026, 12, 27, 21, 0, 0);
      final backend = _FakePipHostBackend();
      final ctrl = VibeIosPipStateController(
        backend: backend,
        nowProvider: () => now,
        softFrameMinInterval: const Duration(milliseconds: 66),
      );
      await ctrl.initialize(handleId: 10, sessionActive: true);

      final validFrame = Uint8List.fromList(List<int>.filled(4 * 2 * 4, 0x7A));

      // Inactive + autoStart=false -> blocked.
      expect(ctrl.onSoftRgbaFrame(0, validFrame, 4, 2), isFalse);
      expect(backend.feedSoftFrameCalls, 0);

      // Activate PiP.
      ctrl.handleNativeEvent({'type': 'pipStateChanged', 'state': 'active'});

      // Invalid dimensions / undersized buffer -> rejected.
      expect(ctrl.onSoftRgbaFrame(0, validFrame, 0, 2), isFalse);
      expect(ctrl.onSoftRgbaFrame(0, validFrame, 4, 0), isFalse);
      expect(ctrl.onSoftRgbaFrame(0, validFrame, 8193, 1), isFalse);
      expect(ctrl.onSoftRgbaFrame(0, Uint8List(8), 4, 2), isFalse);
      expect(backend.feedSoftFrameCalls, 0);

      // First valid frame accepted with single-flight completer pending.
      final completer = Completer<bool>();
      backend.pendingFeedCompleter = completer;
      expect(ctrl.onSoftRgbaFrame(0, validFrame, 4, 2), isTrue);
      expect(backend.feedSoftFrameCalls, 1);
      expect(backend.lastFeedWidth, 4);
      expect(backend.lastFeedHeight, 2);
      expect(backend.lastFeedStride, 16);

      // Mutating caller buffer after dispatch must not corrupt copied bytes.
      validFrame[0] = 0x11;
      expect(backend.lastFeedBytes![0], 0x7A);

      // In-flight gate blocks even if time advanced beyond 66ms.
      now = now.add(const Duration(milliseconds: 100));
      expect(ctrl.onSoftRgbaFrame(0, validFrame, 4, 2), isFalse);
      expect(backend.feedSoftFrameCalls, 1);

      // Complete first call; reset clock to 30ms after first send -> throttled.
      completer.complete(true);
      await Future<void>.delayed(Duration.zero);
      backend.pendingFeedCompleter = null;
      now = DateTime(2026, 12, 27, 21, 0, 0).add(
        const Duration(milliseconds: 30),
      );
      expect(ctrl.onSoftRgbaFrame(0, validFrame, 4, 2), isFalse);
      expect(backend.feedSoftFrameCalls, 1);

      // Advance >= 66ms -> accepted.
      now = now.add(const Duration(milliseconds: 40));
      expect(ctrl.onSoftRgbaFrame(0, validFrame, 4, 2), isTrue);
      expect(backend.feedSoftFrameCalls, 2);

      ctrl.dispose();
    });

    test('stopPip(teardown: true) and dispose are idempotent', () async {
      final backend = _FakePipHostBackend();
      final ctrl = VibeIosPipStateController(backend: backend);
      await ctrl.initialize(handleId: 5, sessionActive: true);
      await ctrl.startPip(handleId: 5);

      expect(await ctrl.stopPip(teardown: true), isTrue);
      expect(backend.teardownCalls, 1);
      expect(ctrl.snapshot.status, VibeIosPipStatus.inactive);

      // Second teardown & dispose must not send duplicate native teardown.
      expect(await ctrl.stopPip(teardown: true), isTrue);
      ctrl.dispose();
      expect(backend.teardownCalls, 1);
    });
  });

  group('iOS background rendering pause & deferred cursor replay', () {
    test('shouldPauseVibeIosFlutterRendering pauses only on iOS paused/hidden',
        () {
      expect(
        shouldPauseVibeIosFlutterRendering(
          isIOSHost: true,
          lifecycleState: AppLifecycleState.paused,
          isPipActive: false,
        ),
        isTrue,
      );
      expect(
        shouldPauseVibeIosFlutterRendering(
          isIOSHost: true,
          lifecycleState: AppLifecycleState.hidden,
          isPipActive: true,
        ),
        isTrue,
      );
      expect(
        shouldPauseVibeIosFlutterRendering(
          isIOSHost: true,
          lifecycleState: AppLifecycleState.resumed,
          isPipActive: true,
        ),
        isFalse,
      );
      expect(
        shouldPauseVibeIosFlutterRendering(
          isIOSHost: true,
          lifecycleState: AppLifecycleState.inactive,
          isPipActive: false,
        ),
        isFalse,
      );
      expect(
        shouldPauseVibeIosFlutterRendering(
          isIOSHost: false,
          lifecycleState: AppLifecycleState.paused,
          isPipActive: true,
        ),
        isFalse,
      );
    });

    test('VibeIosBackgroundRenderGate defers cursor decoding while paused and replays latest on resume',
        () async {
      final gate = VibeIosBackgroundRenderGate();
      final replayed = <VibeIosDeferredCursorData>[];
      final cursorColors1 = Uint8List.fromList([255, 0, 0, 255]);
      final cursorColors2 = Uint8List.fromList([0, 255, 0, 255]);

      expect(gate.paused, isFalse);
      expect(
        gate.deferCursorIfPaused(
          id: 'c0',
          hotx: 0,
          hoty: 0,
          width: 1,
          height: 1,
          colors: cursorColors1,
        ),
        isFalse,
      );

      gate.setPaused(
        true,
        sessionClosed: false,
        onReplayCursor: (c) async => replayed.add(c),
      );
      expect(gate.paused, isTrue);

      expect(
        gate.deferCursorIfPaused(
          id: 'c1',
          hotx: 1,
          hoty: 1,
          width: 1,
          height: 1,
          colors: cursorColors1,
        ),
        isTrue,
      );
      expect(
        gate.deferCursorIfPaused(
          id: 'c2',
          hotx: 2,
          hoty: 3,
          width: 1,
          height: 1,
          colors: cursorColors2,
        ),
        isTrue,
      );
      expect(replayed, isEmpty);

      // Resume foreground replays ONLY the latest deferred cursor ('c2').
      gate.setPaused(
        false,
        sessionClosed: false,
        onReplayCursor: (c) async => replayed.add(c),
      );
      await Future<void>.delayed(Duration.zero);
      expect(gate.paused, isFalse);
      expect(gate.deferredCursor, isNull);
      expect(replayed.length, 1);
      expect(replayed.single.id, 'c2');
      expect(replayed.single.hotx, 2);
      expect(replayed.single.hoty, 3);

      // Closed session never replays deferred cursor; reset clears state.
      gate.setPaused(
        true,
        sessionClosed: false,
        onReplayCursor: (c) async => replayed.add(c),
      );
      gate.deferCursorIfPaused(
        id: 'c3',
        hotx: 0,
        hoty: 0,
        width: 1,
        height: 1,
        colors: cursorColors1,
      );
      gate.setPaused(
        false,
        sessionClosed: true,
        onReplayCursor: (c) async => replayed.add(c),
      );
      await Future<void>.delayed(Duration.zero);
      expect(replayed.length, 1);

      gate.setPaused(
        true,
        sessionClosed: false,
        onReplayCursor: (c) async => replayed.add(c),
      );
      gate.reset();
      expect(gate.paused, isFalse);
      expect(gate.deferredCursor, isNull);
    });

    test('CursorModel.updateCursorData defers decode during iOS background pause (P1-1 cursor_id/restorePixels bypass)',
        () async {
      TestWidgetsFlutterBinding.ensureInitialized();
      final ffi = _FakeUiFFI();
      final rgba = Uint8List.fromList([255, 0, 0, 255]);

      ffi.setIosBackgroundRenderPaused(true);
      expect(ffi.iosBackgroundRenderPaused, isTrue);

      // Simulate `cursor_id` -> `restorePixels` -> `updateCursorData` while
      // iOS is backgrounded in PiP: must defer instead of calling
      // `ui.decodeImageFromPixels`, leaving `cursorModel.image` untouched.
      await ffi.cursorModel.updateCursorData(
        'restored_cursor_x',
        3,
        4,
        1,
        1,
        rgba,
        isIOSOverride: true,
      );
      expect(ffi.cursorModel.image, isNull);
      expect(ffi.ffiModel.cachedPeerData.lastCursorId, isEmpty);

      // Resuming foreground clears the background pause and replays the
      // deferred cursor via `ffiModel.handleCursorData` -> `updateCursorData`.
      ffi.setIosBackgroundRenderPaused(false);
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(ffi.iosBackgroundRenderPaused, isFalse);
      expect(
        ffi.ffiModel.cachedPeerData.lastCursorId['id'],
        'restored_cursor_x',
      );
      expect(ffi.cursorModel.image, isNotNull);
      ffi.cursorModel.disposeImages();
    });
  });

  group('VibeIosTopBar & VibeIosControlCenterSheet PiP UI', () {
    testWidgets('VibeIosTopBar highlights PiP icon & tooltip when active with >=44pt hit area',
        (tester) async {
      await _setViewport(tester, const Size(844, 390));
      final fakeFfi = _FakeUiFFI();
      final display = fakeFfi.ffiModel.evtToDisplay({
        'x': 0.0,
        'y': 0.0,
        'width': 1920,
        'height': 1080,
        'name': 'Main',
        'scale': 2.0,
      });

      Widget buildBar({required bool pipActive}) {
        return _wrapApp(
          VibeIosTopBar(
            displays: [display],
            currentDisplay: 0,
            qualityMonitorModel: fakeFfi.qualityMonitorModel,
            collapsed: false,
            pipActive: pipActive,
            onBack: () {},
            onSelectDisplay: (_) {},
            onTapHud: () {},
            onTapPip: () {},
            onTapControlCenter: () {},
            onToggleCollapsed: () {},
          ),
        );
      }

      await tester.pumpWidget(buildBar(pipActive: false));
      final pipFinder = find.byKey(VibeIosTopBar.pipButtonKey);
      expect(pipFinder, findsOneWidget);
      final pipSize = tester.getSize(pipFinder);
      expect(pipSize.width, greaterThanOrEqualTo(44));
      expect(pipSize.height, greaterThanOrEqualTo(44));

      final inactiveIcon = tester.widget<Icon>(
        find.descendant(of: pipFinder, matching: find.byType(Icon)),
      );
      expect(inactiveIcon.color, VibeGlassTheme.light.textSecondary);
      expect(
        find.byTooltip(VibeL10n.current.iosRemotePipTooltip),
        findsOneWidget,
      );

      await tester.pumpWidget(buildBar(pipActive: true));
      final activeIcon = tester.widget<Icon>(
        find.descendant(of: pipFinder, matching: find.byType(Icon)),
      );
      expect(activeIcon.color, VibeGlassTheme.light.brandOrbitStart);
      expect(
        find.byTooltip(VibeL10n.current.iosRemotePipActiveTooltip),
        findsOneWidget,
      );
    });

    testWidgets(
        'VibeIosControlCenterSheet renders PiP status badges & auto-start switch cleanly across Light/Dark & zh/en',
        (tester) async {
      final fakeFfi = _FakeUiFFI();

      Widget buildSheet({
        required Brightness brightness,
        required bool pipSupported,
        required bool pipActive,
        required bool pipAutoStart,
        required ValueChanged<bool> onToggleAutoStart,
        required VoidCallback onTapPip,
      }) {
        return _wrapApp(
          VibeIosControlCenterSheet(
            onClose: () {},
            qualityMonitorModel: fakeFfi.qualityMonitorModel,
            touchMode: VibeIosTouchMode.trackpad,
            onSelectTouchMode: (_) {},
            autoHiDpiEnabled: true,
            onToggleAutoHiDpi: (_) {},
            currentResolutionLabel: '1440×900',
            quickResolutions: [Resolution(1440, 900)],
            onSelectResolution: (_) {},
            onTapPip: onTapPip,
            pipSupported: pipSupported,
            pipActive: pipActive,
            pipAutoStart: pipAutoStart,
            onTogglePipAutoStart: onToggleAutoStart,
            orientationLock: VibeIosOrientationLock.auto,
            onSelectOrientationLock: (_) {},
            topBarVisible: true,
            onToggleTopBarVisible: (_) {},
            qualityPreset: VibeQualityPreset.balanced,
            onSelectQualityPreset: (_) {},
            maxBitrateMbps: 12,
            onBitrateChanged: (_) {},
            targetFps: VibeTargetFps.fps60,
            onSelectTargetFps: (_) {},
            isRetinaSupported: true,
            retinaCaptureMode: VibeRetinaCaptureMode.auto,
            onSelectRetinaCaptureMode: (_) {},
            hudVisible: true,
            onToggleHudVisible: (_) {},
            nativeMetalEnabled: true,
            onToggleNativeMetal: (_) {},
            metalScalingFilter: 'bicubic',
            onSelectMetalScalingFilter: (_) {},
            metalCasPercent: 0,
            onMetalCasPercentChanged: (_) {},
            clipboardSyncEnabled: true,
            onToggleClipboardSync: (_) {},
            onPasteToRemote: () {},
            onOpenSoftKeyboard: () {},
            privacyModeActive: false,
            privacyModeAvailable: true,
            onTogglePrivacyMode: (_) {},
            remoteMuted: false,
            onToggleRemoteMuted: (_) {},
            onLockScreenNow: () {},
            lockAfterDisconnect: false,
            onToggleLockAfterDisconnect: (_) {},
            onOpenPortForward: () {},
            onOpenFileTransfer: () {},
            onOpenTerminal: () {},
            onOpenDiagnostics: () {},
          ),
          brightness: brightness,
        );
      }

      // 1. iPhone Light zh_CN, active PiP + auto-start toggle works
      await _setViewport(tester, const Size(390, 844));
      VibeL10n.setTestLocale(VibeLocale.zhCn);
      var tappedPip = false;
      bool? toggledAutoStart;
      await tester.pumpWidget(
        buildSheet(
          brightness: Brightness.light,
          pipSupported: true,
          pipActive: true,
          pipAutoStart: false,
          onTapPip: () => tappedPip = true,
          onToggleAutoStart: (v) => toggledAutoStart = v,
        ),
      );
      expect(tester.takeException(), isNull);

      final pipEntry = find.byKey(VibeIosControlCenterSheet.pipEntryKey);
      await tester.ensureVisible(pipEntry);
      expect(
        find.byKey(VibeIosControlCenterSheet.pipStatusBadgeKey),
        findsOneWidget,
      );
      expect(find.text(VibeL10n.current.iosCcPipActiveBadge), findsOneWidget);
      await tester.tap(pipEntry);
      expect(tappedPip, isTrue);

      final autoSwitch =
          find.byKey(VibeIosControlCenterSheet.pipAutoStartSwitchKey);
      await tester.ensureVisible(autoSwitch);
      await tester.tap(autoSwitch);
      expect(toggledAutoStart, isTrue);

      // 2. iPad Dark en, unsupported PiP badge + disabled auto-start switch
      await _setViewport(tester, const Size(1024, 768));
      VibeL10n.setTestLocale(VibeLocale.en);
      bool? unsupportedToggle;
      await tester.pumpWidget(
        buildSheet(
          brightness: Brightness.dark,
          pipSupported: false,
          pipActive: false,
          pipAutoStart: true,
          onTapPip: () {},
          onToggleAutoStart: (v) => unsupportedToggle = v,
        ),
      );
      expect(tester.takeException(), isNull);

      final badgeFinder =
          find.byKey(VibeIosControlCenterSheet.pipStatusBadgeKey);
      await tester.ensureVisible(badgeFinder);
      expect(
        find.text(VibeL10n.current.iosCcPipUnsupportedBadge),
        findsOneWidget,
      );
      final switchWidget = tester.widget<Switch>(
        find.byKey(VibeIosControlCenterSheet.pipAutoStartSwitchKey),
      );
      expect(switchWidget.onChanged, isNull);
      expect(switchWidget.value, isFalse);
      expect(unsupportedToggle, isNull);
    });
  });
}
