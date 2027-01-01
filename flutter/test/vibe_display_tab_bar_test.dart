import 'dart:ui' show PointerDeviceKind;

import 'package:flutter/material.dart';
import 'package:flutter_hbb/common.dart' show isMacOS;
import 'package:flutter_hbb/common/vibe_display_utils.dart';
import 'package:flutter_hbb/common/vibe_glass/vibe_glass_theme.dart';
import 'package:flutter_hbb/common/vibe_l10n/vibe_l10n.dart';
import 'package:flutter_hbb/consts.dart';
import 'package:flutter_hbb/desktop/widgets/vibe_display_tab_bar.dart';
import 'package:flutter_hbb/desktop/widgets/vibe_network_hud.dart';
import 'package:flutter_hbb/models/desktop_render_texture.dart';
import 'package:flutter_hbb/models/model.dart';
import 'package:flutter_hbb/models/state_model.dart';
import 'package:flutter_test/flutter_test.dart' hide isMacOS;
import 'package:uuid/uuid.dart';

final _testSessionId = UuidValue('00000000-0000-4000-8000-000000000010');

class _FakeFFI implements FFI {
  _FakeFFI({this.connType = ConnType.defaultConn});

  @override
  ConnType connType;

  @override
  UuidValue get sessionId => _testSessionId;

  @override
  late final FfiModel ffiModel = FfiModel(WeakReference(this));

  @override
  late final CanvasModel canvasModel = CanvasModel(WeakReference(this));

  @override
  late final QualityMonitorModel qualityMonitorModel =
      QualityMonitorModel(WeakReference(this));

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

Display _makeDisplay({
  double x = 0,
  double y = 0,
  required int width,
  required int height,
  int? scaledWidth,
  int originalWidth = kInvalidResolutionValue,
  int originalHeight = kInvalidResolutionValue,
}) {
  final fakeFfi = _FakeFFI();
  return fakeFfi.ffiModel.evtToDisplay({
    'x': x,
    'y': y,
    'width': width,
    'height': height,
    if (scaledWidth != null) 'scaled_width': scaledWidth,
    'original_width': originalWidth,
    'original_height': originalHeight,
  });
}

Widget _wrapWithTheme({
  required Widget child,
  required VibeGlassTheme glass,
}) {
  return MaterialApp(
    theme: ThemeData(
      brightness: glass.brightness,
      extensions: [glass],
    ),
    home: Scaffold(
      body: Column(
        children: [
          child,
          const Expanded(child: SizedBox.expand()),
        ],
      ),
    ),
  );
}

void main() {
  group('vibe_display_utils · display labels & primary detection', () {
    test('detects primary display at origin (0, 0) or falls back to index 0', () {
      expect(resolvePrimaryDisplayIndex(const []), -1);

      final leftSecondary = _makeDisplay(x: -1920, y: 0, width: 1920, height: 1080);
      final primary = _makeDisplay(x: 0, y: 0, width: 2880, height: 1800, scaledWidth: 1440);
      expect(resolvePrimaryDisplayIndex([leftSecondary, primary]), 1);

      final offsetA = _makeDisplay(x: 100, y: 0, width: 1920, height: 1080);
      final offsetB = _makeDisplay(x: 2020, y: 0, width: 1920, height: 1080);
      expect(resolvePrimaryDisplayIndex([offsetA, offsetB]), 0);
    });

    test('formats primary/secondary tab labels and logical Retina resolutions', () {
      expect(formatDisplayTabLabel(0, isPrimary: true), '屏幕 1 · 主');
      expect(formatDisplayTabLabel(1, isPrimary: false), '屏幕 2');

      final retina = _makeDisplay(
        width: 2880,
        height: 1800,
        scaledWidth: 1440,
      );
      final logical = logicalResolutionOfDisplay(retina);
      expect(logical.width, 1440);
      expect(logical.height, 900);
      expect(isDisplayHiDpi(retina), isTrue);
      expect(formatResolutionLabel(logical.width, logical.height), '1440×900');

      final nonRetina = _makeDisplay(width: 1920, height: 1080);
      expect(logicalResolutionOfDisplay(nonRetina).width, 1920);
      expect(isDisplayHiDpi(nonRetina), isFalse);
      expect(formatResolutionLabel(0, 1080), '');
    });
  });

  group('vibe_display_utils · HiDPI local parsing & best-fit matching', () {
    test('parses mainGetMainDisplay JSON with macOS DPR and scaleFactor safely', () {
      // macOS Retina physical pixels without scaleFactor -> divide by DPR 2.0
      final fromPhysical = parseMainDisplayLogicalResolution(
        '{"w":3456,"h":2234}',
        devicePixelRatio: 2.0,
        divideByDprWhenNoScaleFactor: true,
      );
      expect(fromPhysical?.width, 1728);
      expect(fromPhysical?.height, 1117);

      // Explicit scaleFactor takes precedence
      final withScale = parseMainDisplayLogicalResolution(
        '{"w":2880,"h":1800,"scaleFactor":2}',
        devicePixelRatio: 1.0,
      );
      expect(withScale?.width, 1440);
      expect(withScale?.height, 900);

      // Flutter displayPhysicalSize preferred when available
      final preferred = resolveLocalLogicalResolution(
        displayPhysicalSize: const Size(3024, 1964),
        devicePixelRatio: 2.0,
        mainDisplayJson: '{"w":5120,"h":2880}',
      );
      expect(preferred?.width, 1512);
      expect(preferred?.height, 982);

      // Malformed/empty JSON fails cleanly to null
      expect(parseMainDisplayLogicalResolution(''), isNull);
      expect(parseMainDisplayLogicalResolution('{bad'), isNull);
      expect(parseMainDisplayLogicalResolution('{"w":0,"h":900}'), isNull);
    });

    test('picks exact match, same-aspect nearest match, virtual pass-through, and handles empty list', () {
      final modes = [
        Resolution(2560, 1440),
        Resolution(1920, 1200),
        Resolution(1920, 1080),
        Resolution(1680, 1050),
        Resolution(1440, 900),
        Resolution(1280, 800),
      ];

      // Exact match
      final exact = pickBestFitResolution(Resolution(1440, 900), modes);
      expect(exact?.width, 1440);
      expect(exact?.height, 900);

      // 16:10 MBP logical 1728x1117 -> closest 16:10 candidate (1680x1050)
      final sameAspect = pickBestFitResolution(Resolution(1728, 1117), modes);
      expect(sameAspect?.width, 1680);
      expect(sameAspect?.height, 1050);

      // 16:9 2048x1152 -> closest 16:9 candidate (1920x1080)
      final aspect169 = pickBestFitResolution(Resolution(2048, 1152), modes);
      expect(aspect169?.width, 1920);
      expect(aspect169?.height, 1080);

      // Virtual display accepts exact local logical resolution
      final virtualFit = pickBestFitResolution(
        Resolution(1512, 982),
        const [],
        isVirtualDisplay: true,
      );
      expect(virtualFit?.width, 1512);
      expect(virtualFit?.height, 982);

      // Empty/null safety
      expect(pickBestFitResolution(Resolution(1440, 900), const []), isNull);
      expect(pickBestFitResolution(null, modes), isNull);
    });

    test('matches current display logical resolution and requires HiDPI by default', () {
      final retina = _makeDisplay(width: 2880, height: 1800, scaledWidth: 1440);
      expect(
        isCurrentResolutionMatched(
          currentDisplay: retina,
          targetResolution: Resolution(1440, 900),
        ),
        isTrue,
      );
      expect(
        isCurrentResolutionMatched(
          currentDisplay: retina,
          targetResolution: Resolution(1680, 1050),
        ),
        isFalse,
      );

      // Same logical dimensions in LoDPI must NOT be considered HiDPI-matched,
      // allowing one-click upgrade to HiDPI on macOS hosts.
      final lodpi = _makeDisplay(width: 1440, height: 900);
      expect(
        isCurrentResolutionMatched(
          currentDisplay: lodpi,
          targetResolution: Resolution(1440, 900),
        ),
        isFalse,
      );
      expect(
        isCurrentResolutionMatched(
          currentDisplay: lodpi,
          targetResolution: Resolution(1440, 900),
          requireHiDpi: false,
        ),
        isTrue,
      );
    });
  });

  group('vibe_display_utils & CanvasModel · top inset single source of truth', () {
    test('shouldShowVibeDisplayTabBar gates strictly on macOS + defaultConn + peerInfoSet', () {
      expect(
        shouldShowVibeDisplayTabBar(
          isMacOSHost: true,
          connType: ConnType.defaultConn,
          isPeerInfoSet: true,
        ),
        isTrue,
      );
      expect(
        shouldShowVibeDisplayTabBar(
          isMacOSHost: false,
          connType: ConnType.defaultConn,
          isPeerInfoSet: true,
        ),
        isFalse,
      );
      expect(
        shouldShowVibeDisplayTabBar(
          isMacOSHost: true,
          connType: ConnType.viewCamera,
          isPeerInfoSet: true,
        ),
        isFalse,
      );
      expect(
        shouldShowVibeDisplayTabBar(
          isMacOSHost: true,
          connType: ConnType.defaultConn,
          isPeerInfoSet: false,
        ),
        isFalse,
      );
    });

    test('CanvasModel.effectiveTopToEdge accounts for 38px bar in windowed & fullscreen and 0px when hidden', () {
      final prevFullscreen = stateGlobal.fullscreen.value;
      final prevWindowBorder = stateGlobal.windowBorderWidth.value;
      addTearDown(() {
        stateGlobal.fullscreen.value = prevFullscreen;
        stateGlobal.windowBorderWidth.value = prevWindowBorder;
      });
      stateGlobal.windowBorderWidth.value = 0.0;

      // Default session before pi.isSet -> no extra inset
      final ffiDefault = _FakeFFI(connType: ConnType.defaultConn);
      expect(ffiDefault.canvasModel.extraTopInset, 0.0);
      expect(ffiDefault.canvasModel.effectiveTopToEdge, CanvasModel.topToEdge);

      // ViewCamera session even when pi.isSet == true -> no extra inset
      final ffiCamera = _FakeFFI(connType: ConnType.viewCamera);
      ffiCamera.ffiModel.pi.isSet.value = true;
      expect(ffiCamera.canvasModel.extraTopInset, 0.0);
      expect(ffiCamera.canvasModel.effectiveTopToEdge, CanvasModel.topToEdge);

      // Active default session -> +38px on macOS, +0px on non-macOS
      ffiDefault.ffiModel.pi.isSet.value = true;
      final expectedExtra = isMacOS ? kVibeDisplayTabBarHeight : 0.0;

      stateGlobal.fullscreen.value = false;
      expect(ffiDefault.canvasModel.extraTopInset, expectedExtra);
      expect(
        ffiDefault.canvasModel.effectiveTopToEdge,
        CanvasModel.topToEdge + expectedExtra,
      );
      if (isMacOS) {
        expect(
          ffiDefault.canvasModel.effectiveTopToEdge,
          kDesktopRemoteTabBarHeight + kVibeDisplayTabBarHeight,
        );
      }

      // Fullscreen with auto-hide enabled (default) -> 0px inset for exact 1:1 physical pixels.
      stateGlobal.setVibeFullscreenAutoHideTopBar(true);
      addTearDown(() => stateGlobal.setVibeFullscreenAutoHideTopBar(true));
      stateGlobal.fullscreen.value = true;
      expect(ffiDefault.canvasModel.extraTopInset, 0.0);
      expect(ffiDefault.canvasModel.effectiveTopToEdge, CanvasModel.topToEdge);
      if (isMacOS) {
        expect(ffiDefault.canvasModel.effectiveTopToEdge, 0.0);
      }

      // Fullscreen with escape switch disabled -> keeps docked 38px bar.
      stateGlobal.setVibeFullscreenAutoHideTopBar(false);
      expect(ffiDefault.canvasModel.extraTopInset, expectedExtra);
      expect(
        ffiDefault.canvasModel.effectiveTopToEdge,
        CanvasModel.topToEdge + expectedExtra,
      );
      if (isMacOS) {
        expect(
          ffiDefault.canvasModel.effectiveTopToEdge,
          kVibeDisplayTabBarHeight,
        );
      }
    });
  });

  group('vibe_display_utils · drag detach threshold & adjacent switch-back', () {
    test('evaluates vertical downward drag detach threshold accurately', () {
      expect(shouldDetachDisplayOnDrag(const Offset(0, 36)), isTrue);
      expect(shouldDetachDisplayOnDrag(const Offset(12, 48)), isTrue);
      // Below vertical threshold
      expect(shouldDetachDisplayOnDrag(const Offset(0, 35.9)), isFalse);
      // Upward drag toward window title bar
      expect(shouldDetachDisplayOnDrag(const Offset(0, -50)), isFalse);
      // Predominantly horizontal drag (scrolling tabs)
      expect(shouldDetachDisplayOnDrag(const Offset(60, 40)), isFalse);
    });

    test('picks adjacent display only when single window detaches its active display', () {
      expect(
        pickAdjacentDisplayAfterDetach(
          detachedDisplay: 0,
          currentDisplay: 0,
          displayCount: 2,
          peerSessionCount: 1,
        ),
        1,
      );
      expect(
        pickAdjacentDisplayAfterDetach(
          detachedDisplay: 1,
          currentDisplay: 1,
          displayCount: 2,
          peerSessionCount: 1,
        ),
        0,
      );
      // Detaching non-active display: keep current window on its display
      expect(
        pickAdjacentDisplayAfterDetach(
          detachedDisplay: 1,
          currentDisplay: 0,
          displayCount: 2,
          peerSessionCount: 1,
        ),
        isNull,
      );
      // Multiple windows already open: do not disturb current window
      expect(
        pickAdjacentDisplayAfterDetach(
          detachedDisplay: 0,
          currentDisplay: 0,
          displayCount: 2,
          peerSessionCount: 2,
        ),
        isNull,
      );
      // Single display: no adjacent display
      expect(
        pickAdjacentDisplayAfterDetach(
          detachedDisplay: 0,
          currentDisplay: 0,
          displayCount: 1,
          peerSessionCount: 1,
        ),
        isNull,
      );
    });
  });

  group('VibeDisplayTabBar widget behavior & theming', () {
    testWidgets('renders single & multi displays, switches tabs, detaches via button, and fires virtual display callback', (tester) async {
      tester.view.physicalSize = const Size(1280, 720);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final switched = <int>[];
      final detached = <int>[];
      var virtualClicks = 0;

      final displays = [
        _makeDisplay(x: 0, y: 0, width: 2880, height: 1800, scaledWidth: 1440),
        _makeDisplay(x: 1440, y: 0, width: 1920, height: 1080),
      ];

      await tester.pumpWidget(
        _wrapWithTheme(
          glass: VibeGlassTheme.light,
          child: VibeDisplayTabBar(
            displays: displays,
            currentDisplay: 0,
            resolutions: [Resolution(1680, 1050), Resolution(1440, 900)],
            localLogicalResolution: Resolution(1440, 900),
            showVirtualDisplayButton: true,
            switchPrevShortcutHint: 'Cmd+Option+Shift+Left',
            switchNextShortcutHint: 'Cmd+Option+Shift+Right',
            onSwitchDisplay: switched.add,
            onDetachDisplay: detached.add,
            onVirtualDisplayPressed: () => virtualClicks++,
          ),
        ),
      );

      // Performance iron law: no BackdropFilter inside the persistent top bar
      expect(
        find.descendant(
          of: find.byKey(VibeDisplayTabBar.barKey),
          matching: find.byType(BackdropFilter),
        ),
        findsNothing,
      );

      expect(find.text('屏幕 1 · 主'), findsOneWidget);
      expect(find.text('1440×900'), findsWidgets);
      expect(find.text('屏幕 2'), findsOneWidget);
      expect(find.text('1920×1080'), findsOneWidget);
      expect(find.text('全部'), findsOneWidget);

      // Tap display 2 tab -> switch callback
      await tester.tap(find.byKey(VibeDisplayTabBar.displayTabKey(1)));
      await tester.pump();
      expect(switched, [1]);

      // Tap "全部" pill -> kAllDisplayValue
      await tester.tap(find.byKey(VibeDisplayTabBar.allDisplaysTabKey));
      await tester.pump();
      expect(switched, [1, kAllDisplayValue]);

      // Detach icon on selected display 0 tab
      expect(find.byKey(VibeDisplayTabBar.detachButtonKey(0)), findsOneWidget);
      await tester.tap(find.byKey(VibeDisplayTabBar.detachButtonKey(0)));
      await tester.pump();
      expect(detached, [0]);
      // Clicking detach should not fire switch callback
      expect(switched, [1, kAllDisplayValue]);

      // Tap "+" virtual display button
      await tester.tap(find.byKey(VibeDisplayTabBar.addVirtualDisplayKey));
      await tester.pump();
      expect(virtualClicks, 1);
    });

    testWidgets('hides detach & all-displays pill on single display and blocks switching in privacy mode', (tester) async {
      final switched = <int>[];
      final single = [_makeDisplay(width: 2880, height: 1800, scaledWidth: 1440)];

      await tester.pumpWidget(
        _wrapWithTheme(
          glass: VibeGlassTheme.dark,
          child: VibeDisplayTabBar(
            displays: single,
            currentDisplay: 0,
            canSwitchDisplay: false,
            onSwitchDisplay: switched.add,
          ),
        ),
      );

      expect(find.text('屏幕 1 · 主'), findsOneWidget);
      expect(find.byKey(VibeDisplayTabBar.allDisplaysTabKey), findsNothing);
      expect(find.byKey(VibeDisplayTabBar.detachButtonKey(0)), findsNothing);

      await tester.tap(find.byKey(VibeDisplayTabBar.displayTabKey(0)));
      await tester.pump();
      expect(switched, isEmpty);
    });

    testWidgets('vertical drag beyond threshold detaches display and shows floating preview', (tester) async {
      tester.view.physicalSize = const Size(1280, 720);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final detached = <int>[];
      final displays = [
        _makeDisplay(x: 0, y: 0, width: 2880, height: 1800, scaledWidth: 1440),
        _makeDisplay(x: 1440, y: 0, width: 1920, height: 1080),
      ];

      await tester.pumpWidget(
        _wrapWithTheme(
          glass: VibeGlassTheme.dark,
          child: VibeDisplayTabBar(
            displays: displays,
            currentDisplay: 0,
            onDetachDisplay: detached.add,
          ),
        ),
      );

      final tab2Center =
          tester.getCenter(find.byKey(VibeDisplayTabBar.displayTabKey(1)));

      // Small downward drag (< 36px) should NOT detach
      final shortGesture = await tester.startGesture(tab2Center);
      await shortGesture.moveBy(const Offset(0, 20));
      await tester.pump();
      expect(find.textContaining('向下拖出独立窗口'), findsOneWidget);
      await shortGesture.up();
      await tester.pump();
      expect(detached, isEmpty);

      // Drag past threshold (>= 36px) shows ready preview and detaches on release
      final detachGesture = await tester.startGesture(tab2Center);
      await detachGesture.moveBy(const Offset(4, 56));
      await tester.pump();
      expect(find.textContaining('松开以在独立窗口打开 · 屏幕 2'), findsOneWidget);
      await detachGesture.up();
      await tester.pump();
      expect(detached, [1]);
      expect(find.textContaining('松开以在独立窗口打开'), findsNothing);
    });

    testWidgets('cleans up root Overlay drag preview immediately if canDetach turns false mid-drag', (tester) async {
      tester.view.physicalSize = const Size(1280, 720);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final detached = <int>[];
      final displays = [
        _makeDisplay(x: 0, y: 0, width: 2880, height: 1800, scaledWidth: 1440),
        _makeDisplay(x: 1440, y: 0, width: 1920, height: 1080),
      ];

      await tester.pumpWidget(
        _wrapWithTheme(
          glass: VibeGlassTheme.dark,
          child: VibeDisplayTabBar(
            displays: displays,
            currentDisplay: 0,
            canDetachDisplay: true,
            onDetachDisplay: detached.add,
          ),
        ),
      );

      final tab2Center =
          tester.getCenter(find.byKey(VibeDisplayTabBar.displayTabKey(1)));
      final gesture = await tester.startGesture(tab2Center);
      await gesture.moveBy(const Offset(0, 52));
      await tester.pump();
      expect(find.textContaining('松开以在独立窗口打开 · 屏幕 2'), findsOneWidget);

      // Simulate privacy mode / display hot-unplug disabling detach mid-drag
      await tester.pumpWidget(
        _wrapWithTheme(
          glass: VibeGlassTheme.dark,
          child: VibeDisplayTabBar(
            displays: displays,
            currentDisplay: 0,
            canDetachDisplay: false,
            onDetachDisplay: detached.add,
          ),
        ),
      );
      await tester.pump();
      expect(find.textContaining('松开以在独立窗口打开'), findsNothing);
      expect(find.textContaining('向下拖出独立窗口'), findsNothing);

      await gesture.up();
      await tester.pump();
      expect(detached, isEmpty);
    });

    testWidgets('allows clicking 匹配本机 HiDPI when remote display is same logical size in LoDPI', (tester) async {
      tester.view.physicalSize = const Size(1280, 720);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final changes = <(int, int)>[];
      final lodpiDisplay = _makeDisplay(width: 1440, height: 900);
      final resolutions = [
        Resolution(1680, 1050),
        Resolution(1440, 900),
      ];

      await tester.pumpWidget(
        _wrapWithTheme(
          glass: VibeGlassTheme.light,
          child: VibeDisplayTabBar(
            displays: [lodpiDisplay],
            currentDisplay: 0,
            resolutions: resolutions,
            localLogicalResolution: Resolution(1440, 900),
            onChangeResolution: (w, h) => changes.add((w, h)),
          ),
        ),
      );

      expect(find.text('1x'), findsOneWidget);
      expect(find.text('HiDPI'), findsNothing);

      await tester.tap(find.byKey(VibeDisplayTabBar.hidpiCapsuleKey));
      await tester.pumpAndSettle();
      expect(find.text('匹配本机 HiDPI (1440×900)'), findsOneWidget);
      expect(find.text('已匹配本机 HiDPI (1440×900)'), findsNothing);

      await tester.tap(find.byKey(VibeDisplayTabBar.hidpiMatchLocalKey));
      await tester.pumpAndSettle();
      expect(changes, [(1440, 900)]);
    });

    testWidgets('HiDPI capsule triggers match-local, restore-original, and manual resolution selection', (tester) async {
      tester.view.physicalSize = const Size(1280, 720);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final changes = <(int, int)>[];
      final display = _makeDisplay(
        width: 2880,
        height: 1800,
        scaledWidth: 1440,
        originalWidth: 1728,
        originalHeight: 1117,
      );
      final resolutions = [
        Resolution(1728, 1117),
        Resolution(1680, 1050),
        Resolution(1440, 900),
      ];

      await tester.pumpWidget(
        _wrapWithTheme(
          glass: VibeGlassTheme.light,
          child: VibeDisplayTabBar(
            displays: [display],
            currentDisplay: 0,
            resolutions: resolutions,
            localLogicalResolution: Resolution(1680, 1050),
            isOriginalResolutionSet: true,
            isOriginalResolution: false,
            onChangeResolution: (w, h) => changes.add((w, h)),
          ),
        ),
      );

      expect(find.byKey(VibeDisplayTabBar.hidpiCapsuleKey), findsOneWidget);
      expect(find.text('HiDPI'), findsOneWidget);
      expect(find.text('1x'), findsNothing);

      // Open menu -> tapping already-active HiDPI resolution row is disabled (no-op)
      await tester.tap(find.byKey(VibeDisplayTabBar.hidpiCapsuleKey));
      await tester.pumpAndSettle();
      expect(find.byKey(VibeDisplayTabBar.hidpiMatchLocalKey), findsOneWidget);
      expect(find.byKey(VibeDisplayTabBar.hidpiRestoreOriginalKey), findsOneWidget);

      await tester.tap(find.text('1440×900').last);
      await tester.pumpAndSettle();
      expect(changes, isEmpty);

      // Click "匹配本机 HiDPI (1680×1050)"
      await tester.tap(find.byKey(VibeDisplayTabBar.hidpiMatchLocalKey));
      await tester.pumpAndSettle();
      expect(changes, [(1680, 1050)]);

      // Re-open menu -> click "恢复原始分辨率 (1728×1117)"
      await tester.tap(find.byKey(VibeDisplayTabBar.hidpiCapsuleKey));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(VibeDisplayTabBar.hidpiRestoreOriginalKey));
      await tester.pumpAndSettle();
      expect(changes, [(1680, 1050), (1728, 1117)]);
    });

    testWidgets('embeds VibeNetworkHud in rightmost slot and avoids overflow in narrow Light & Dark viewports', (tester) async {
      final fakeFfi = _FakeFFI();
      final hudModel = fakeFfi.qualityMonitorModel;
      fakeFfi.ffiModel.setConnectionType('peer-1', true, false, 'WebSocket');
      hudModel.setShow(true);
      hudModel.updateQualityStatus({
        'fps': '{"0": 60}',
        'speed_bps': '2250000',
        'delay': '38',
        'frame_delay_ms': '6',
        'rx_bytes_total': '${128 * 1024 * 1024}',
        'tx_bytes_total': '0',
        'codec_format': 'VP9',
        'chroma': '4:4:4',
      });

      final displays = [
        _makeDisplay(x: 0, y: 0, width: 3456, height: 2234, scaledWidth: 1728),
        _makeDisplay(x: 1728, y: 0, width: 2560, height: 1440),
        _makeDisplay(x: 4288, y: 0, width: 1920, height: 1080),
      ];

      for (final glass in [VibeGlassTheme.light, VibeGlassTheme.dark]) {
        for (final size in [const Size(620, 420), const Size(1440, 900)]) {
          tester.view.physicalSize = size;
          tester.view.devicePixelRatio = 1.0;

          await tester.pumpWidget(
            _wrapWithTheme(
              glass: glass,
              child: VibeDisplayTabBar(
                displays: displays,
                currentDisplay: 0,
                resolutions: [Resolution(1728, 1117), Resolution(1440, 900)],
                localLogicalResolution: Resolution(1440, 900),
                qualityMonitorModel: hudModel,
              ),
            ),
          );
          await tester.pump();

          expect(tester.takeException(), isNull);
          expect(find.byKey(VibeDisplayTabBar.hudSlotKey), findsOneWidget);
          expect(find.byKey(VibeNetworkHud.pillKey), findsOneWidget);
          expect(find.text('WSS'), findsOneWidget);
          expect(find.text('60 fps'), findsOneWidget);
        }
      }

      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    test('resolveDisplayPhysicalHiDpi prefers display_hidpi_flags and falls back to capture scale', () {
      final captured1xRetina = _makeDisplay(width: 2560, height: 1440);
      final externalLodpi = _makeDisplay(x: 2560, y: 0, width: 1920, height: 1080);
      final nativeRetina = _makeDisplay(
        width: 5120,
        height: 2880,
        scaledWidth: 2560,
      );
      final additions = {
        kPlatformAdditionsHasRetinaDisplay: true,
        kPlatformAdditionsDisplayHiDpiFlags: [true, false],
      };

      expect(
        resolveDisplayPhysicalHiDpi(
          display: captured1xRetina,
          displayIndex: 0,
          platformAdditions: additions,
        ),
        isTrue,
      );
      expect(
        resolveDisplayPhysicalHiDpi(
          display: externalLodpi,
          displayIndex: 1,
          platformAdditions: additions,
        ),
        isFalse,
      );
      // Out-of-bounds or missing platformAdditions falls back to display.scale.
      expect(
        resolveDisplayPhysicalHiDpi(
          display: nativeRetina,
          displayIndex: 2,
          platformAdditions: additions,
        ),
        isTrue,
      );
      expect(
        resolveDisplayPhysicalHiDpi(
          display: captured1xRetina,
          displayIndex: 0,
          platformAdditions: const {},
        ),
        isFalse,
      );
      expect(
        isCurrentResolutionMatched(
          currentDisplay: captured1xRetina,
          targetResolution: Resolution(2560, 1440),
          isPhysicalHiDpi: true,
        ),
        isTrue,
      );
    });

    testWidgets('treats 5K Retina in 1x logical capture as HiDPI & already matched when physicalHiDpi is true', (tester) async {
      tester.view.physicalSize = const Size(1280, 720);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final changes = <(int, int)>[];
      // 5K Retina host running S2 1x logical capture: width=2560, height=1440, scale=1.0.
      final captured1xRetina = _makeDisplay(width: 2560, height: 1440);
      final resolutions = [
        Resolution(2560, 1440),
        Resolution(1920, 1080),
      ];

      await tester.pumpWidget(
        _wrapWithTheme(
          glass: VibeGlassTheme.light,
          child: VibeDisplayTabBar(
            displays: [captured1xRetina],
            currentDisplay: 0,
            resolutions: resolutions,
            localLogicalResolution: Resolution(2560, 1440),
            activeDisplayPhysicalHiDpi: true,
            onChangeResolution: (w, h) => changes.add((w, h)),
          ),
        ),
      );

      expect(
        find.descendant(
          of: find.byKey(VibeDisplayTabBar.hidpiCapsuleKey),
          matching: find.text('2560×1440'),
        ),
        findsOneWidget,
      );
      expect(find.text('HiDPI'), findsOneWidget);
      expect(find.text('1x'), findsNothing);

      await tester.tap(find.byKey(VibeDisplayTabBar.hidpiCapsuleKey));
      await tester.pumpAndSettle();
      expect(find.text('已匹配本机 HiDPI (2560×1440)'), findsOneWidget);
      expect(find.text('匹配本机 HiDPI (2560×1440)'), findsNothing);

      // Both "已匹配本机 HiDPI" and the current 2560×1440 row are disabled (no-op).
      await tester.tap(find.byKey(VibeDisplayTabBar.hidpiMatchLocalKey));
      await tester.pumpAndSettle();
      await tester.tap(find.text('2560×1440').last);
      await tester.pumpAndSettle();
      expect(changes, isEmpty);

      // Selecting a different resolution still works normally.
      await tester.tap(find.text('1920×1080'));
      await tester.pumpAndSettle();
      expect(changes, [(1920, 1080)]);
    });

    testWidgets('hides virtual display + button by default and shows only when enabled', (tester) async {
      final displays = [_makeDisplay(width: 2880, height: 1800, scaledWidth: 1440)];

      await tester.pumpWidget(
        _wrapWithTheme(
          glass: VibeGlassTheme.light,
          child: VibeDisplayTabBar(
            displays: displays,
            currentDisplay: 0,
          ),
        ),
      );
      expect(find.byKey(VibeDisplayTabBar.addVirtualDisplayKey), findsNothing);

      await tester.pumpWidget(
        _wrapWithTheme(
          glass: VibeGlassTheme.light,
          child: VibeDisplayTabBar(
            displays: displays,
            currentDisplay: 0,
            showVirtualDisplayButton: true,
          ),
        ),
      );
      expect(find.byKey(VibeDisplayTabBar.addVirtualDisplayKey), findsOneWidget);
    });
  });

  group('E1 · macOS fullscreen auto-hide top bar for true 1:1 pixels', () {
    test('reclaims 38px top inset in fullscreen so matched Retina hits FilterQuality.none', () {
      // Windowed mode keeps docked 38px display tab bar.
      expect(
        shouldShowVibeDisplayTabBar(
          isMacOSHost: true,
          connType: ConnType.defaultConn,
          isPeerInfoSet: true,
          isFullscreen: false,
          autoHideInFullscreen: true,
        ),
        isTrue,
      );
      expect(
        resolveVibeExtraTopInset(
          isMacOSHost: true,
          connType: ConnType.defaultConn,
          isPeerInfoSet: true,
          isPipMode: false,
          isFullscreen: false,
          autoHideInFullscreen: true,
        ),
        kVibeDisplayTabBarHeight,
      );

      // Fullscreen with auto-hide enabled: 0px layout inset + hover overlay mode.
      expect(
        shouldShowVibeDisplayTabBar(
          isMacOSHost: true,
          connType: ConnType.defaultConn,
          isPeerInfoSet: true,
          isFullscreen: true,
          autoHideInFullscreen: true,
        ),
        isFalse,
      );
      expect(
        shouldUseFullscreenOverlayVibeDisplayTabBar(
          isMacOSHost: true,
          connType: ConnType.defaultConn,
          isPeerInfoSet: true,
          isFullscreen: true,
          autoHideInFullscreen: true,
        ),
        isTrue,
      );
      final fsInset = resolveVibeExtraTopInset(
        isMacOSHost: true,
        connType: ConnType.defaultConn,
        isPeerInfoSet: true,
        isPipMode: false,
        isFullscreen: true,
        autoHideInFullscreen: true,
      );
      expect(fsInset, 0.0);

      // Escape switch disabled: fullscreen stays docked at 38px and degrades 14" MBP
      // (1512x982 logical / 3024x1964 physical @ 2x) to ~0.961x FilterQuality.medium.
      final dockedFsInset = resolveVibeExtraTopInset(
        isMacOSHost: true,
        connType: ConnType.defaultConn,
        isPeerInfoSet: true,
        isPipMode: false,
        isFullscreen: true,
        autoHideInFullscreen: false,
      );
      expect(dockedFsInset, kVibeDisplayTabBarHeight);

      final dockedScale = ViewStyle(
        style: kRemoteViewStyleAdaptive,
        width: 1512,
        height: 982 - dockedFsInset,
        displayWidth: 3024,
        displayHeight: 1964,
      ).scale;
      expect(
        resolveVibeTextureFilterQuality(
          isViewOriginal: false,
          scale: dockedScale,
          devicePixelRatio: 2.0,
          isPipMode: false,
        ),
        FilterQuality.medium,
      );

      // With auto-hide enabled (0px inset), exact 1:1 physical pixel alignment hits FilterQuality.none.
      final fullScale = ViewStyle(
        style: kRemoteViewStyleAdaptive,
        width: 1512,
        height: 982 - fsInset,
        displayWidth: 3024,
        displayHeight: 1964,
      ).scale;
      expect(fullScale * 2.0, closeTo(1.0, 1e-6));
      expect(
        resolveVibeTextureFilterQuality(
          isViewOriginal: false,
          scale: fullScale,
          devicePixelRatio: 2.0,
          isPipMode: false,
        ),
        FilterQuality.none,
      );
    });

    test('reveal predicate, overlay top offset, and preference persistence behave deterministically', () async {
      expect(
        shouldRevealFullscreenVibeDisplayTabBar(
          pointerHoveringOverlay: false,
          inputEscaped: false,
          diagnosticsOpen: false,
        ),
        isFalse,
      );
      expect(
        shouldRevealFullscreenVibeDisplayTabBar(
          pointerHoveringOverlay: true,
          inputEscaped: false,
          diagnosticsOpen: false,
        ),
        isTrue,
      );
      expect(
        shouldRevealFullscreenVibeDisplayTabBar(
          pointerHoveringOverlay: false,
          inputEscaped: true,
          diagnosticsOpen: false,
        ),
        isTrue,
      );
      expect(
        shouldRevealFullscreenVibeDisplayTabBar(
          pointerHoveringOverlay: false,
          inputEscaped: false,
          diagnosticsOpen: true,
        ),
        isTrue,
      );
      expect(
        shouldRevealFullscreenVibeDisplayTabBar(
          pointerHoveringOverlay: false,
          inputEscaped: false,
          diagnosticsOpen: false,
          popupMenuOpen: true,
        ),
        isTrue,
      );

      // P1-3: Floating canvas cards/banners offset below 38px fullscreen overlay bar.
      expect(
        resolveVibeCanvasOverlayTopOffset(
          baseTop: 10,
          useFullscreenTopBarOverlay: false,
        ),
        10.0,
      );
      expect(
        resolveVibeCanvasOverlayTopOffset(
          baseTop: 10,
          useFullscreenTopBarOverlay: true,
        ),
        48.0,
      );
      expect(
        resolveVibeCanvasOverlayTopOffset(
          baseTop: 12,
          useFullscreenTopBarOverlay: true,
        ),
        50.0,
      );

      final store = <String, String>{};
      expect(
        VibeFullscreenAutoHideTopBarPreference.load(
          reader: (k) => store[k] ?? '',
        ),
        isTrue,
      );
      await VibeFullscreenAutoHideTopBarPreference.save(
        false,
        writer: (k, v) async => store[k] = v,
      );
      expect(store[kOptionVibeFullscreenAutoHideTopBar], 'N');
      expect(
        VibeFullscreenAutoHideTopBarPreference.load(
          reader: (k) => store[k] ?? '',
        ),
        isFalse,
      );
      await VibeFullscreenAutoHideTopBarPreference.save(
        true,
        writer: (k, v) async => store[k] = v,
      );
      expect(store[kOptionVibeFullscreenAutoHideTopBar], 'Y');
      expect(
        VibeFullscreenAutoHideTopBarPreference.load(
          reader: (k) => store[k] ?? '',
        ),
        isTrue,
      );
    });

    testWidgets(
      'P1-1: top-edge mouse hover reveals fullscreen bar and auto-hides after 320ms on exit (repeatable)',
      (tester) async {
        tester.view.physicalSize = const Size(1280, 720);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final displays = [
          _makeDisplay(width: 2880, height: 1800, scaledWidth: 1440),
        ];

        await tester.pumpWidget(
          MaterialApp(
            theme: ThemeData(
              brightness: Brightness.dark,
              extensions: const [VibeGlassTheme.dark],
            ),
            home: Scaffold(
              body: Stack(
                children: [
                  const SizedBox.expand(),
                  Positioned(
                    top: 0,
                    left: 0,
                    right: 0,
                    child: VibeFullscreenTopBarOverlay(
                      inputEscaped: false,
                      diagnosticsOpen: false,
                      barBuilder: (onPopupMenuOpenChanged) => VibeDisplayTabBar(
                        displays: displays,
                        currentDisplay: 0,
                        onPopupMenuOpenChanged: onPopupMenuOpenChanged,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        );

        expect(find.byKey(VibeDisplayTabBar.barKey), findsNothing);

        final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
        addTearDown(mouse.removePointer);
        await mouse.addPointer(location: const Offset(400, 300));
        await tester.pump();

        // Cycle 1: hover top edge (y=2) -> bar reveals -> move to canvas (y=120) -> hides after 320ms.
        await mouse.moveTo(const Offset(400, 2));
        await tester.pump();
        expect(find.byKey(VibeDisplayTabBar.barKey), findsOneWidget);

        await mouse.moveTo(const Offset(400, 120));
        await tester.pump();
        // Still visible during 320ms grace window
        expect(find.byKey(VibeDisplayTabBar.barKey), findsOneWidget);
        await tester.pump(const Duration(milliseconds: 350));
        expect(find.byKey(VibeDisplayTabBar.barKey), findsNothing);

        // Cycle 2: second hover reveals cleanly and hides again.
        await mouse.moveTo(const Offset(400, 3));
        await tester.pump();
        expect(find.byKey(VibeDisplayTabBar.barKey), findsOneWidget);
        await mouse.moveTo(const Offset(400, 200));
        await tester.pump(const Duration(milliseconds: 350));
        expect(find.byKey(VibeDisplayTabBar.barKey), findsNothing);
      },
    );

    testWidgets(
      'P1-2: opening HiDPI popup menu keeps fullscreen bar mounted beyond 320ms so selection succeeds',
      (tester) async {
        tester.view.physicalSize = const Size(1280, 720);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final changes = <(int, int)>[];
        final displays = [
          _makeDisplay(width: 2880, height: 1800, scaledWidth: 1440),
        ];
        final resolutions = [
          Resolution(1680, 1050),
          Resolution(1440, 900),
        ];

        await tester.pumpWidget(
          MaterialApp(
            theme: ThemeData(
              brightness: Brightness.light,
              extensions: const [VibeGlassTheme.light],
            ),
            home: Scaffold(
              body: Stack(
                children: [
                  const SizedBox.expand(),
                  Positioned(
                    top: 0,
                    left: 0,
                    right: 0,
                    child: VibeFullscreenTopBarOverlay(
                      inputEscaped: false,
                      diagnosticsOpen: false,
                      barBuilder: (onPopupMenuOpenChanged) => VibeDisplayTabBar(
                        displays: displays,
                        currentDisplay: 0,
                        resolutions: resolutions,
                        localLogicalResolution: Resolution(1680, 1050),
                        onChangeResolution: (w, h) => changes.add((w, h)),
                        onPopupMenuOpenChanged: onPopupMenuOpenChanged,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        );

        final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
        addTearDown(mouse.removePointer);
        await mouse.addPointer(location: const Offset(400, 300));
        await tester.pump();

        // Hover top edge -> reveal bar -> open HiDPI popup menu.
        await mouse.moveTo(const Offset(400, 2));
        await tester.pump();
        expect(find.byKey(VibeDisplayTabBar.hidpiCapsuleKey), findsOneWidget);

        await tester.tap(find.byKey(VibeDisplayTabBar.hidpiCapsuleKey));
        await tester.pumpAndSettle();
        expect(find.byKey(VibeDisplayTabBar.hidpiMatchLocalKey), findsOneWidget);

        // Move mouse down into popup menu area (y=120, outside 38px bar) and wait > 320ms.
        await mouse.moveTo(const Offset(400, 120));
        await tester.pump(const Duration(milliseconds: 500));

        // Bar MUST stay mounted so PopupMenuButtonState receives the selection.
        expect(find.byKey(VibeDisplayTabBar.barKey), findsOneWidget);
        await tester.tap(find.byKey(VibeDisplayTabBar.hidpiMatchLocalKey));
        await tester.pumpAndSettle();
        expect(changes, [(1680, 1050)]);

        // After menu closes and pointer is outside the bar, auto-hide finishes cleanly.
        await tester.pump(const Duration(milliseconds: 350));
        expect(find.byKey(VibeDisplayTabBar.barKey), findsNothing);
      },
    );

    testWidgets(
      'PG-3 Pure Liquid Glass V2.1 tab bar renders peer title, coral privacy shield, and top-right Control Center capsule with zero BackdropFilter',
      (tester) async {
        tester.view.physicalSize = const Size(1280, 720);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        var ccTaps = 0;
        final displays = [
          _makeDisplay(width: 2880, height: 1800, scaledWidth: 1440),
          _makeDisplay(x: 2880, width: 3840, height: 2160, scaledWidth: 1920),
        ];

        await tester.pumpWidget(
          _wrapWithTheme(
            glass: VibeGlassTheme.dark,
            child: VibeDisplayTabBar(
              displays: displays,
              currentDisplay: 0,
              peerTitle: 'HOME Mac Mini',
              privacyModeActive: true,
              controlCenterExpanded: false,
              onToggleControlCenter: () => ccTaps++,
            ),
          ),
        );

        expect(find.text('HOME Mac Mini'), findsOneWidget);
        expect(
          find.byKey(VibeDisplayTabBar.privacyShieldIndicatorKey),
          findsOneWidget,
        );
        expect(
          find.byKey(VibeDisplayTabBar.controlCenterButtonKey),
          findsOneWidget,
        );
        expect(find.byType(BackdropFilter), findsNothing);

        await tester.tap(find.byKey(VibeDisplayTabBar.controlCenterButtonKey));
        await tester.pump();
        expect(ccTaps, 1);
      },
    );

    testWidgets(
      'PG-3 R1 regression: VibeFullscreenTopBarOverlay stays revealed when controlCenterExpanded is true',
      (tester) async {
        tester.view.physicalSize = const Size(1280, 720);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        expect(
          shouldRevealFullscreenVibeDisplayTabBar(
            pointerHoveringOverlay: false,
            inputEscaped: false,
            diagnosticsOpen: false,
            controlCenterExpanded: true,
          ),
          isTrue,
        );

        final display = _makeDisplay(width: 2880, height: 1800, scaledWidth: 1440);
        await tester.pumpWidget(
          _wrapWithTheme(
            glass: VibeGlassTheme.dark,
            child: VibeFullscreenTopBarOverlay(
              inputEscaped: false,
              diagnosticsOpen: false,
              controlCenterExpanded: true,
              barBuilder: (_) => VibeDisplayTabBar(
                displays: [display],
                currentDisplay: 0,
                controlCenterExpanded: true,
                onToggleControlCenter: () {},
              ),
            ),
          ),
        );
        await tester.pump();

        expect(find.byKey(VibeDisplayTabBar.barKey), findsOneWidget);
        expect(
          find.byKey(VibeDisplayTabBar.controlCenterButtonKey),
          findsOneWidget,
        );
      },
    );

    testWidgets(
      'PG-3 R3 regression: split-screen 620px and 720px widths with all PG-3 props never overflow and preserve visible display tabs in ZH and EN',
      (tester) async {
        final fakeFfi = _FakeFFI();
        final hudModel = fakeFfi.qualityMonitorModel;
        hudModel.updateQualityStatus({
          'speed': '12.4 MB/s',
          'fps': {'0': 60},
          'delay': 18,
          'codec_format': 'VP9',
          'chroma': 'I444',
          'connection_type': 'direct',
        });
        final displays = [
          _makeDisplay(x: 0, y: 0, width: 3456, height: 2234, scaledWidth: 1728),
          _makeDisplay(x: 1728, y: 0, width: 2560, height: 1440),
          _makeDisplay(x: 4288, y: 0, width: 1920, height: 1080),
        ];

        for (final locale in [VibeLocale.zhCn, VibeLocale.en]) {
          final strings = locale == VibeLocale.zhCn ? VibeL10n.zhCn : VibeL10n.en;
          for (final width in [620.0, 720.0]) {
            tester.view.physicalSize = Size(width, 480);
            tester.view.devicePixelRatio = 1.0;

            await tester.pumpWidget(
              VibeL10nScope(
                locale: locale,
                strings: strings,
                child: _wrapWithTheme(
                  glass: VibeGlassTheme.dark,
                  child: VibeDisplayTabBar(
                    displays: displays,
                    currentDisplay: 0,
                    peerTitle: 'MacBook Pro M3 Max',
                    privacyModeActive: true,
                    resolutions: [
                      Resolution(1728, 1117),
                      Resolution(1440, 900),
                    ],
                    localLogicalResolution: Resolution(1440, 900),
                    qualityMonitorModel: hudModel,
                    sessionStartedAt:
                        DateTime.now().subtract(const Duration(minutes: 12)),
                    onToggleControlCenter: () {},
                  ),
                ),
              ),
            );
            await tester.pump();

            // Zero RenderFlex overflow errors!
            expect(tester.takeException(), isNull);
            // Mandatory Control Center button, HUD, and Display Tab 0 remain visible with positive width.
            expect(
              find.byKey(VibeDisplayTabBar.controlCenterButtonKey),
              findsOneWidget,
            );
            expect(find.byKey(VibeDisplayTabBar.hudSlotKey), findsOneWidget);
            final tab0 = find.byKey(VibeDisplayTabBar.displayTabKey(0));
            expect(tab0, findsOneWidget);
            expect(tester.getSize(tab0).width, greaterThan(40.0));
          }
        }

        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      },
    );
  });
}
