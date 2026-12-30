import 'dart:io';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_hbb/common/vibe_display_utils.dart';
import 'package:flutter_hbb/common/vibe_glass/vibe_glass_theme.dart';
import 'package:flutter_hbb/common/vibe_l10n/vibe_l10n.dart';
import 'package:flutter_hbb/common/vibe_p2p_diagnostics.dart';
import 'package:flutter_hbb/common/vibe_reconnect_state.dart';
import 'package:flutter_hbb/consts.dart';
import 'package:flutter_hbb/mobile/pages/vibe_ios_remote_page.dart';
import 'package:flutter_hbb/mobile/widgets/vibe_ios_bottom_action_bar.dart';
import 'package:flutter_hbb/mobile/widgets/vibe_ios_diagnostics_sheet.dart';
import 'package:flutter_hbb/mobile/widgets/vibe_ios_floating_mouse_overlay.dart';
import 'package:flutter_hbb/mobile/widgets/vibe_ios_reconnect_capsule.dart';
import 'package:flutter_hbb/mobile/widgets/vibe_ios_signal_badge.dart';
import 'package:flutter_hbb/mobile/widgets/vibe_ios_touch_controller.dart';
import 'package:flutter_hbb/models/model.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:uuid/uuid.dart';

final _testSessionId = UuidValue('00000000-0000-4000-8000-0000000000b2');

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
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

QualityMonitorModel _makeQualityMonitor({
  bool? direct = true,
  int? delayMs = 18,
  String streamType = 'p2p/udp',
}) {
  final fakeFfi = _FakeFFI();
  if (direct != null) {
    fakeFfi.ffiModel.setConnectionType('128490317', true, direct, streamType);
  }
  final model = fakeFfi.qualityMonitorModel;
  model.setShow(true);
  model.updateQualityStatus({
    'fps': '{"0":60}',
    'speed_bps': '2400000',
    if (delayMs != null) 'delay': '$delayMs',
    'rx_bytes_total': '2097152',
    'tx_bytes_total': '0',
  });
  return model;
}

Widget _wrapLightSystemApp(
  Widget child, {
  EdgeInsets padding = EdgeInsets.zero,
}) {
  return MaterialApp(
    theme: ThemeData(
      brightness: Brightness.light,
      extensions: const [VibeGlassTheme.light],
    ),
    home: MediaQuery(
      data: MediaQueryData(
        size: const Size(393, 852),
        padding: padding,
      ),
      child: Scaffold(body: child),
    ),
  );
}

Widget _wrapViewportApp(
  Widget child, {
  required Size size,
  EdgeInsets padding = EdgeInsets.zero,
  Brightness brightness = Brightness.light,
}) {
  final glass =
      brightness == Brightness.dark ? VibeGlassTheme.dark : VibeGlassTheme.light;
  return MaterialApp(
    theme: ThemeData(
      brightness: brightness,
      extensions: [glass],
    ),
    home: MediaQuery(
      data: MediaQueryData(size: size, padding: padding),
      child: Scaffold(body: child),
    ),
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

File _resolveRemotePageFile() {
  final direct = File('lib/mobile/pages/vibe_ios_remote_page.dart');
  if (direct.existsSync()) return direct;
  final nested = File('flutter/lib/mobile/pages/vibe_ios_remote_page.dart');
  if (nested.existsSync()) return nested;
  throw StateError('Unable to locate vibe_ios_remote_page.dart');
}

void main() {
  tearDown(() {
    VibeL10n.setTestLocale(null);
  });

  // -------------------------------------------------------------------------
  // 1. P0 Host-Faithful Display: Zero Automatic Resolution Changes
  // -------------------------------------------------------------------------
  group('P0 Host-Faithful Display (zero automatic resolution change)', () {
    test('VibeIosAutoHiDpiPreference.load always returns false even with legacy Y',
        () async {
      final storage = <String, String>{};
      expect(
        VibeIosAutoHiDpiPreference.load(reader: (k) => storage[k] ?? ''),
        isFalse,
      );

      // Legacy TestFlight build persisted 'Y' / 'true' / '1'.
      for (final legacyVal in const ['Y', 'y', 'true', '1']) {
        storage[kOptionVibeIosAutoHiDpi] = legacyVal;
        expect(
          VibeIosAutoHiDpiPreference.load(reader: (k) => storage[k] ?? ''),
          isFalse,
          reason: 'Legacy stored "$legacyVal" must never re-enable auto HiDPI',
        );
      }

      // save(true) must overwrite legacy storage with 'N'.
      await VibeIosAutoHiDpiPreference.save(
        true,
        writer: (k, v) async => storage[k] = v,
      );
      expect(storage[kOptionVibeIosAutoHiDpi], 'N');
      expect(
        VibeIosAutoHiDpiPreference.load(reader: (k) => storage[k] ?? ''),
        isFalse,
      );
    });

    test(
        'VibeIosRemotePage contains zero auto-HiDPI matcher/connect/rotate resolution mutations',
        () {
      final source = _resolveRemotePageFile().readAsStringSync();
      expect(source, isNot(contains('_tryAutoMatchMobileHiDpi')));
      expect(source, isNot(contains('_hiDpiMatcher')));
      expect(source, isNot(contains('takeResolutionToApply')));

      // Only the explicit manual _handleSelectResolution handler may invoke
      // bind.sessionChangeResolution.
      final calls = RegExp(r'sessionChangeResolution\s*\(')
          .allMatches(source)
          .toList();
      expect(
        calls.length,
        1,
        reason:
            'Only explicit manual _handleSelectResolution may call sessionChangeResolution',
      );
    });
  });

  // -------------------------------------------------------------------------
  // 2. Always-Dark Darkroom Theme Isolation
  // -------------------------------------------------------------------------
  group('Always-Dark Darkroom theme isolation', () {
    testWidgets(
        'VibeIosDarkroomShellScope forces Brightness.dark & VibeGlassTheme.dark under Light system theme',
        (tester) async {
      VibeL10n.setTestLocale(VibeLocale.zhCn);
      await _setViewport(tester, const Size(393, 852));

      Brightness? observedBrightness;
      bool? observedGlassDark;
      final quality = _makeQualityMonitor(direct: true, delayMs: 14);

      await tester.pumpWidget(
        _wrapLightSystemApp(
          VibeIosDarkroomShellScope(
            child: Builder(
              builder: (ctx) {
                observedBrightness = Theme.of(ctx).brightness;
                observedGlassDark = VibeGlassTheme.of(ctx).isDark;
                return Stack(
                  fit: StackFit.expand,
                  children: [
                    Positioned(
                      top: 12,
                      left: 12,
                      child: VibeIosSignalBadge(
                        qualityMonitorModel: quality,
                        onTap: () {},
                      ),
                    ),
                    Positioned(
                      top: 64,
                      left: 0,
                      right: 0,
                      child: VibeIosReconnectCapsule(
                        state: const VibeReconnectState(
                          active: true,
                          isConnecting: true,
                          attempt: 1,
                        ),
                        onRetryNow: () {},
                        onSwitchRelay: () {},
                        onClose: () {},
                      ),
                    ),
                    Positioned(
                      left: 0,
                      right: 0,
                      bottom: 0,
                      child: VibeIosBottomActionBar(
                        onTapSpacePrev: () {},
                        onTapSpaceNext: () {},
                        onTapMissionControl: () {},
                        onTapKeyboard: () {},
                        onTapActions: () {},
                      ),
                    ),
                  ],
                );
              },
            ),
          ),
        ),
      );
      await tester.pump();

      expect(observedBrightness, Brightness.dark);
      expect(observedGlassDark, isTrue);

      final barContainer = tester.widget<Container>(
        find.byKey(VibeIosBottomActionBar.barKey),
      );
      final barDeco = barContainer.decoration! as BoxDecoration;
      expect(barDeco.color, VibeIosBottomActionBar.kBarBackground);

      // Diagnostics sheet inside darkroom scope also inherits dark glass theme.
      await tester.pumpWidget(
        _wrapLightSystemApp(
          VibeIosDarkroomShellScope(
            child: VibeIosDiagnosticsSheet(
              snapshot: VibeP2pDiagnosticsSnapshot.empty,
              qualityMonitorModel: quality,
              currentlyDirect: true,
              onClose: () {},
            ),
          ),
        ),
      );
      await tester.pump();
      final diagCtx = tester.element(find.byType(VibeIosDiagnosticsSheet));
      expect(Theme.of(diagCtx).brightness, Brightness.dark);
      expect(VibeGlassTheme.of(diagCtx).isDark, isTrue);
    });
  });

  // -------------------------------------------------------------------------
  // 3. Top-Left 4-Bar Signal Badge
  // -------------------------------------------------------------------------
  group('VibeIosSignalBadge & resolveVibeIosSignalHealth', () {
    test('maps P2P good, Relay/medium, high latency poor, and reconnecting', () {
      final good = resolveVibeIosSignalHealth(
        direct: true,
        delayMs: 18,
        isReconnecting: false,
      );
      expect(good.activeBars, 4);
      expect(good.color, kVibeIosSignalColorGood);
      expect(good.level, VibeIosSignalHealthLevel.good);

      final initialSample = resolveVibeIosSignalHealth(
        direct: null,
        delayMs: null,
        isReconnecting: false,
      );
      expect(initialSample.activeBars, 4);
      expect(initialSample.color, kVibeIosSignalColorGood);

      final relay = resolveVibeIosSignalHealth(
        direct: false,
        delayMs: 25,
        isReconnecting: false,
      );
      expect(relay.activeBars, 3);
      expect(relay.color, kVibeIosSignalColorMedium);
      expect(relay.level, VibeIosSignalHealthLevel.medium);

      final medDelay = resolveVibeIosSignalHealth(
        direct: true,
        delayMs: 85,
        isReconnecting: false,
      );
      expect(medDelay.activeBars, 3);
      expect(medDelay.color, kVibeIosSignalColorMedium);

      final poor = resolveVibeIosSignalHealth(
        direct: true,
        delayMs: 180,
        isReconnecting: false,
      );
      expect(poor.activeBars, 2);
      expect(poor.color, kVibeIosSignalColorPoor);
      expect(poor.level, VibeIosSignalHealthLevel.poor);

      final reconnecting = resolveVibeIosSignalHealth(
        direct: true,
        delayMs: 10,
        isReconnecting: true,
      );
      expect(reconnecting.activeBars, 1);
      expect(reconnecting.color, kVibeIosSignalColorPoor);
      expect(reconnecting.level, VibeIosSignalHealthLevel.reconnecting);
    });

    testWidgets(
        'enforces >= 44x44 hit target, 28x28 visual box, reactive updates, and onTap',
        (tester) async {
      VibeL10n.setTestLocale(VibeLocale.en);
      await _setViewport(tester, const Size(393, 852));

      final quality = _makeQualityMonitor(direct: true, delayMs: 20);
      var tapped = 0;

      await tester.pumpWidget(
        _wrapViewportApp(
          Center(
            child: VibeIosSignalBadge(
              qualityMonitorModel: quality,
              onTap: () => tapped++,
            ),
          ),
          size: const Size(393, 852),
        ),
      );
      await tester.pump();

      final btnSize =
          tester.getSize(find.byKey(VibeIosSignalBadge.badgeButtonKey));
      expect(btnSize.width, greaterThanOrEqualTo(44));
      expect(btnSize.height, greaterThanOrEqualTo(44));

      final visualSize =
          tester.getSize(find.byKey(VibeIosSignalBadge.badgeVisualKey));
      expect(visualSize, const Size(28, 28));

      // All 4 bars emerald initially.
      for (var i = 0; i < 4; i++) {
        final bar = tester.widget<Container>(
          find.byKey(VibeIosSignalBadge.barKey(i)),
        );
        expect((bar.decoration! as BoxDecoration).color, kVibeIosSignalColorGood);
      }

      // Update latency to 200ms -> 2 bars red, bars 2 & 3 inactive.
      quality.updateQualityStatus({'delay': '200'});
      await tester.pump();
      final bar1 = tester.widget<Container>(
        find.byKey(VibeIosSignalBadge.barKey(1)),
      );
      final bar2 = tester.widget<Container>(
        find.byKey(VibeIosSignalBadge.barKey(2)),
      );
      expect((bar1.decoration! as BoxDecoration).color, kVibeIosSignalColorPoor);
      expect(
        (bar2.decoration! as BoxDecoration).color,
        isNot(kVibeIosSignalColorPoor),
      );

      await tester.tap(find.byKey(VibeIosSignalBadge.badgeButtonKey));
      await tester.pump();
      expect(tapped, 1);
    });
  });

  // -------------------------------------------------------------------------
  // 4. Fixed 4-Slot Darkroom Bottom Action Bar & Hotkeys
  // -------------------------------------------------------------------------
  group('VibeIosBottomActionBar & hotkey dispatch', () {
    testWidgets(
        'renders portrait 393x852 in zh-CN & en-US with >= 44x44 targets and callbacks',
        (tester) async {
      await _setViewport(tester, const Size(393, 852));

      for (final locale in const [VibeLocale.zhCn, VibeLocale.en]) {
        VibeL10n.setTestLocale(locale);
        var spacePrevTaps = 0;
        var spaceNextTaps = 0;
        var missionTaps = 0;
        var keyboardTaps = 0;
        var actionsTaps = 0;

        await tester.pumpWidget(
          _wrapViewportApp(
            Align(
              alignment: Alignment.bottomCenter,
              child: VibeIosBottomActionBar(
                actionsActive: true,
                onTapSpacePrev: () => spacePrevTaps++,
                onTapSpaceNext: () => spaceNextTaps++,
                onTapMissionControl: () => missionTaps++,
                onTapKeyboard: () => keyboardTaps++,
                onTapActions: () => actionsTaps++,
              ),
            ),
            size: const Size(393, 852),
            padding: const EdgeInsets.only(bottom: 34),
          ),
        );
        await tester.pump();
        expect(tester.takeException(), isNull);

        for (final key in const [
          VibeIosBottomActionBar.spacePrevKey,
          VibeIosBottomActionBar.spaceNextKey,
          VibeIosBottomActionBar.missionControlKey,
          VibeIosBottomActionBar.keyboardKey,
          VibeIosBottomActionBar.actionsKey,
        ]) {
          final size = tester.getSize(find.byKey(key));
          expect(size.width, greaterThanOrEqualTo(44));
          expect(size.height, greaterThanOrEqualTo(44));
        }

        // Rapid consecutive taps on Space Prev / Next must fire every single tap.
        await tester.tap(find.byKey(VibeIosBottomActionBar.spacePrevKey));
        await tester.tap(find.byKey(VibeIosBottomActionBar.spacePrevKey));
        await tester.tap(find.byKey(VibeIosBottomActionBar.spaceNextKey));
        await tester.tap(find.byKey(VibeIosBottomActionBar.spaceNextKey));
        await tester.tap(find.byKey(VibeIosBottomActionBar.spaceNextKey));
        await tester.tap(find.byKey(VibeIosBottomActionBar.missionControlKey));
        await tester.tap(find.byKey(VibeIosBottomActionBar.keyboardKey));
        await tester.tap(find.byKey(VibeIosBottomActionBar.actionsKey));
        await tester.pump();

        expect(spacePrevTaps, 2);
        expect(spaceNextTaps, 3);
        expect(missionTaps, 1);
        expect(keyboardTaps, 1);
        expect(actionsTaps, 1);

        // Press feedback highlights only the pressed half arrow in accent #4F7CFF.
        final prevCenter =
            tester.getCenter(find.byKey(VibeIosBottomActionBar.spacePrevKey));
        final pressGesture = await tester.startGesture(prevCenter);
        await tester.pump();
        final leftChevronDown = tester.widget<Icon>(
          find.descendant(
            of: find.byKey(VibeIosBottomActionBar.spaceSwitchGroupKey),
            matching: find.byIcon(Icons.chevron_left_rounded),
          ),
        );
        final rightChevronDown = tester.widget<Icon>(
          find.descendant(
            of: find.byKey(VibeIosBottomActionBar.spaceSwitchGroupKey),
            matching: find.byIcon(Icons.chevron_right_rounded),
          ),
        );
        expect(leftChevronDown.color, VibeIosBottomActionBar.kAccentActive);
        expect(rightChevronDown.color, VibeIosBottomActionBar.kTextPrimary);
        await pressGesture.up();
        await tester.pump();
        expect(spacePrevTaps, 3);

        // Actions slot icon highlights with accent #4F7CFF when active.
        final actionsIcon = tester.widget<Icon>(
          find.descendant(
            of: find.byKey(VibeIosBottomActionBar.actionsKey),
            matching: find.byType(Icon),
          ),
        );
        expect(actionsIcon.color, VibeIosBottomActionBar.kAccentActive);
      }
    });

    testWidgets(
        'renders iPhone landscape 852x393 compact row with collapse/expand handle',
        (tester) async {
      VibeL10n.setTestLocale(VibeLocale.zhCn);
      await _setViewport(tester, const Size(852, 393));

      var collapsed = false;
      var spacePrevTaps = 0;
      var spaceNextTaps = 0;
      await tester.pumpWidget(
        _wrapViewportApp(
          StatefulBuilder(
            builder: (ctx, setState) => Align(
              alignment: Alignment.bottomCenter,
              child: VibeIosBottomActionBar(
                landscapeCollapsed: collapsed,
                onToggleLandscapeCollapsed: () =>
                    setState(() => collapsed = !collapsed),
                onTapSpacePrev: () => spacePrevTaps++,
                onTapSpaceNext: () => spaceNextTaps++,
                onTapMissionControl: () {},
                onTapKeyboard: () {},
                onTapActions: () {},
              ),
            ),
          ),
          size: const Size(852, 393),
          padding: const EdgeInsets.only(left: 44, right: 44, bottom: 21),
        ),
      );
      await tester.pump();
      expect(tester.takeException(), isNull);

      for (final key in const [
        VibeIosBottomActionBar.spacePrevKey,
        VibeIosBottomActionBar.spaceNextKey,
        VibeIosBottomActionBar.missionControlKey,
        VibeIosBottomActionBar.keyboardKey,
        VibeIosBottomActionBar.actionsKey,
        VibeIosBottomActionBar.landscapeCollapseKey,
      ]) {
        final size = tester.getSize(find.byKey(key));
        expect(size.width, greaterThanOrEqualTo(44));
        expect(size.height, greaterThanOrEqualTo(44));
      }

      await tester.tap(find.byKey(VibeIosBottomActionBar.spacePrevKey));
      await tester.tap(find.byKey(VibeIosBottomActionBar.spaceNextKey));
      await tester.pump();
      expect(spacePrevTaps, 1);
      expect(spaceNextTaps, 1);

      // Collapse to bottom-right expand handle.
      await tester.tap(find.byKey(VibeIosBottomActionBar.landscapeCollapseKey));
      await tester.pump();
      expect(
        find.byKey(VibeIosBottomActionBar.landscapeExpandHandleKey),
        findsOneWidget,
      );
      final handleSize = tester.getSize(
        find.byKey(VibeIosBottomActionBar.landscapeExpandHandleKey),
      );
      expect(handleSize.width, greaterThanOrEqualTo(44));
      expect(handleSize.height, greaterThanOrEqualTo(44));

      // Expand back.
      await tester.tap(
        find.byKey(VibeIosBottomActionBar.landscapeExpandHandleKey),
      );
      await tester.pump();
      expect(
        find.byKey(VibeIosBottomActionBar.spacePrevKey),
        findsOneWidget,
      );
    });

    testWidgets('renders iPadOS 1194x834 floating island of width 420pt',
        (tester) async {
      VibeL10n.setTestLocale(VibeLocale.en);
      await _setViewport(tester, const Size(1194, 834));

      await tester.pumpWidget(
        _wrapViewportApp(
          Align(
            alignment: Alignment.bottomCenter,
            child: VibeIosBottomActionBar(
              onTapSpacePrev: () {},
              onTapSpaceNext: () {},
              onTapMissionControl: () {},
              onTapKeyboard: () {},
              onTapActions: () {},
            ),
          ),
          size: const Size(1194, 834),
          padding: const EdgeInsets.only(bottom: 20),
        ),
      );
      await tester.pump();
      expect(tester.takeException(), isNull);

      final islandSize =
          tester.getSize(find.byKey(VibeIosBottomActionBar.islandKey));
      expect(islandSize.width, VibeIosBottomActionBar.kIpadIslandWidth);
      expect(islandSize.height, VibeIosBottomActionBar.kIpadIslandHeight);

      for (final key in const [
        VibeIosBottomActionBar.spacePrevKey,
        VibeIosBottomActionBar.spaceNextKey,
        VibeIosBottomActionBar.missionControlKey,
        VibeIosBottomActionBar.keyboardKey,
        VibeIosBottomActionBar.actionsKey,
      ]) {
        final size = tester.getSize(find.byKey(key));
        expect(size.width, greaterThanOrEqualTo(44));
        expect(size.height, greaterThanOrEqualTo(44));
      }

      expect(
        VibeIosBottomActionBar.computeReservedBottomHeight(
          viewportSize: const Size(1194, 834),
          viewPadding: const EdgeInsets.only(bottom: 20),
        ),
        20 + 10 + 56,
      );
    });

    test(
        'dispatchVibeIosBottomHotkey sends Space Prev/Next, Mission Control & Show Desktop and respects viewOnly',
        () {
      final sent = <({String name, bool ctrl, bool command})>[];
      var deniedCount = 0;

      Future<void> record({
        required String name,
        required bool ctrl,
        required bool command,
      }) async {
        sent.add((name: name, ctrl: ctrl, command: command));
      }

      expect(
        dispatchVibeIosBottomHotkey(
          action: VibeIosBottomHotkeyAction.spacePrev,
          viewOnly: false,
          keyboardPermissionAllowed: true,
          sendKey: record,
          onDenied: () => deniedCount++,
        ),
        isTrue,
      );
      expect(
        dispatchVibeIosBottomHotkey(
          action: VibeIosBottomHotkeyAction.spaceNext,
          viewOnly: false,
          keyboardPermissionAllowed: true,
          sendKey: record,
          onDenied: () => deniedCount++,
        ),
        isTrue,
      );
      expect(
        dispatchVibeIosBottomHotkey(
          action: VibeIosBottomHotkeyAction.missionControl,
          viewOnly: false,
          keyboardPermissionAllowed: true,
          sendKey: record,
          onDenied: () => deniedCount++,
        ),
        isTrue,
      );
      expect(
        dispatchVibeIosBottomHotkey(
          action: VibeIosBottomHotkeyAction.showDesktop,
          viewOnly: false,
          keyboardPermissionAllowed: true,
          sendKey: record,
          onDenied: () => deniedCount++,
        ),
        isTrue,
      );
      expect(sent, [
        (name: 'VK_LEFT', ctrl: true, command: false),
        (name: 'VK_RIGHT', ctrl: true, command: false),
        (name: 'VK_UP', ctrl: true, command: false),
        (name: 'VK_F3', ctrl: false, command: true),
      ]);
      expect(deniedCount, 0);

      // Blocked when viewOnly or keyboard permission denied.
      expect(
        dispatchVibeIosBottomHotkey(
          action: VibeIosBottomHotkeyAction.spaceNext,
          viewOnly: true,
          keyboardPermissionAllowed: true,
          sendKey: record,
          onDenied: () => deniedCount++,
        ),
        isFalse,
      );
      expect(
        dispatchVibeIosBottomHotkey(
          action: VibeIosBottomHotkeyAction.spacePrev,
          viewOnly: false,
          keyboardPermissionAllowed: false,
          sendKey: record,
          onDenied: () => deniedCount++,
        ),
        isFalse,
      );
      expect(deniedCount, 2);
      expect(sent.length, 4);
    });

    test(
        'resolveVibeIosThreeFingerSpaceAction aligns with macOS naturalScroll preference',
        () {
      // Natural scroll ON (default, matches MacBook trackpad):
      // swipe left -> next Space (Ctrl+Right), swipe right -> prev Space (Ctrl+Left).
      expect(
        resolveVibeIosThreeFingerSpaceAction(
          isSwipeLeft: true,
          naturalScroll: true,
        ),
        VibeIosBottomHotkeyAction.spaceNext,
      );
      expect(
        resolveVibeIosThreeFingerSpaceAction(
          isSwipeLeft: false,
          naturalScroll: true,
        ),
        VibeIosBottomHotkeyAction.spacePrev,
      );

      // Natural scroll OFF (traditional): inverted mapping.
      expect(
        resolveVibeIosThreeFingerSpaceAction(
          isSwipeLeft: true,
          naturalScroll: false,
        ),
        VibeIosBottomHotkeyAction.spacePrev,
      );
      expect(
        resolveVibeIosThreeFingerSpaceAction(
          isSwipeLeft: false,
          naturalScroll: false,
        ),
        VibeIosBottomHotkeyAction.spaceNext,
      );
    });
  });

  // -------------------------------------------------------------------------
  // 5. Floating Mouse Buttons & Vertical Scroll Rail
  // -------------------------------------------------------------------------
  group('VibeIosFloatingMouseOverlay', () {
    test('shouldShowVibeIosFloatingMouseOverlay enforces all gating rules', () {
      expect(
        shouldShowVibeIosFloatingMouseOverlay(
          effectiveMode: VibeIosEffectiveInputMode.trackpad,
          showMouseButtons: true,
          isKeyboardOpen: false,
          isActionSheetOpen: false,
          isDiagnosticsOpen: false,
          isVirtualDisplaySheetOpen: false,
          isComboEditorOpen: false,
          isViewOnly: false,
        ),
        isTrue,
      );

      expect(
        shouldShowVibeIosFloatingMouseOverlay(
          effectiveMode: VibeIosEffectiveInputMode.direct,
          showMouseButtons: true,
          isKeyboardOpen: false,
          isActionSheetOpen: false,
          isDiagnosticsOpen: false,
          isVirtualDisplaySheetOpen: false,
          isComboEditorOpen: false,
          isViewOnly: false,
        ),
        isFalse,
      );

      expect(
        shouldShowVibeIosFloatingMouseOverlay(
          effectiveMode: VibeIosEffectiveInputMode.peripheralPassthrough,
          showMouseButtons: true,
          isKeyboardOpen: false,
          isActionSheetOpen: false,
          isDiagnosticsOpen: false,
          isVirtualDisplaySheetOpen: false,
          isComboEditorOpen: false,
          isViewOnly: false,
        ),
        isFalse,
      );

      for (final flag in const [
        'hidePref',
        'keyboard',
        'action',
        'diag',
        'virtual',
        'combo',
        'viewOnly',
      ]) {
        expect(
          shouldShowVibeIosFloatingMouseOverlay(
            effectiveMode: VibeIosEffectiveInputMode.trackpad,
            showMouseButtons: flag != 'hidePref',
            isKeyboardOpen: flag == 'keyboard',
            isActionSheetOpen: flag == 'action',
            isDiagnosticsOpen: flag == 'diag',
            isVirtualDisplaySheetOpen: flag == 'virtual',
            isComboEditorOpen: flag == 'combo',
            isViewOnly: flag == 'viewOnly',
          ),
          isFalse,
          reason: 'Gate must hide floating mouse buttons when $flag is active',
        );
      }
    });

    testWidgets(
        'multi-finger hold Left button + drag underlying touch canvas works without conflict',
        (tester) async {
      VibeL10n.setTestLocale(VibeLocale.zhCn);
      await _setViewport(tester, const Size(393, 852));

      var leftDown = 0;
      var leftUp = 0;
      final cursorMoves = <Offset>[];

      await tester.pumpWidget(
        _wrapViewportApp(
          Stack(
            fit: StackFit.expand,
            children: [
              VibeIosTouchGestureRegion(
                effectiveMode: VibeIosEffectiveInputMode.trackpad,
                isViewOnly: false,
                isCanvasZoomed: () => false,
                callbacks: VibeIosTouchCallbacks(
                  onRelativeCursorMove: (delta, _) => cursorMoves.add(delta),
                ),
                child: const ColoredBox(color: Colors.black),
              ),
              VibeIosFloatingMouseOverlay(
                visible: true,
                reservedBottomHeight: 88,
                onLeftDown: () => leftDown++,
                onLeftUp: () => leftUp++,
                onRightDown: () {},
                onRightUp: () {},
                onMiddleDown: () {},
                onMiddleUp: () {},
                onScrollStart: () {},
                onScrollUpdate: (_, __) {},
                onScrollEnd: () {},
                onScrollStep: (_) {},
              ),
            ],
          ),
          size: const Size(393, 852),
        ),
      );
      await tester.pump();

      final leftCenter =
          tester.getCenter(find.byKey(VibeIosFloatingMouseOverlay.leftButtonKey));

      // Pointer 1 presses and holds the floating Left mouse button.
      final p1 = await tester.startGesture(
        leftCenter,
        pointer: 101,
        kind: PointerDeviceKind.touch,
      );
      await tester.pump();
      expect(leftDown, 1);
      expect(leftUp, 0);

      // Pointer 2 drags on open canvas area above the buttons to move cursor.
      final p2 = await tester.startGesture(
        const Offset(120, 260),
        pointer: 202,
        kind: PointerDeviceKind.touch,
      );
      await tester.pump(const Duration(milliseconds: 16));
      await p2.moveBy(
        const Offset(18, 10),
        timeStamp: const Duration(milliseconds: 32),
      );
      await tester.pump();
      await p2.moveBy(
        const Offset(40, 22),
        timeStamp: const Duration(milliseconds: 48),
      );
      await tester.pump();

      expect(cursorMoves, isNotEmpty);
      expect(leftUp, 0);

      // Lifting canvas finger (Pointer 2) must NOT release held Left button.
      await p2.up(timeStamp: const Duration(milliseconds: 64));
      await tester.pump();
      expect(leftUp, 0);

      // Lifting Pointer 1 releases Left button cleanly once.
      await p1.up(timeStamp: const Duration(milliseconds: 80));
      await tester.pump();
      expect(leftUp, 1);
    });

    testWidgets(
        'anti-stuck-key: pointerCancel, hiding overlay, and dispose always release held mouse buttons',
        (tester) async {
      await _setViewport(tester, const Size(393, 852));

      var leftDown = 0;
      var leftUp = 0;
      var rightDown = 0;
      var rightUp = 0;
      var middleDown = 0;
      var middleUp = 0;
      var visible = true;
      late StateSetter setModalState;

      await tester.pumpWidget(
        _wrapViewportApp(
          StatefulBuilder(
            builder: (ctx, setState) {
              setModalState = setState;
              return VibeIosFloatingMouseOverlay(
                visible: visible,
                reservedBottomHeight: 54,
                onLeftDown: () => leftDown++,
                onLeftUp: () => leftUp++,
                onRightDown: () => rightDown++,
                onRightUp: () => rightUp++,
                onMiddleDown: () => middleDown++,
                onMiddleUp: () => middleUp++,
                onScrollStart: () {},
                onScrollUpdate: (_, __) {},
                onScrollEnd: () {},
                onScrollStep: (_) {},
              );
            },
          ),
          size: const Size(393, 852),
        ),
      );
      await tester.pump();

      // 1. pointerCancel on Left button releases Left.
      final leftCenter =
          tester.getCenter(find.byKey(VibeIosFloatingMouseOverlay.leftButtonKey));
      final pCancel = await tester.startGesture(
        leftCenter,
        pointer: 11,
        kind: PointerDeviceKind.touch,
      );
      await tester.pump();
      expect(leftDown, 1);
      await pCancel.cancel();
      await tester.pump();
      expect(leftUp, 1);

      // 2. Hiding overlay while Left + Right + Middle are held releases all 3.
      final rightCenter = tester.getCenter(
        find.byKey(VibeIosFloatingMouseOverlay.rightButtonKey),
      );
      final middleCenter = tester.getCenter(
        find.byKey(VibeIosFloatingMouseOverlay.middleButtonKey),
      );
      await tester.startGesture(
        leftCenter,
        pointer: 12,
        kind: PointerDeviceKind.touch,
      );
      await tester.startGesture(
        rightCenter,
        pointer: 13,
        kind: PointerDeviceKind.touch,
      );
      await tester.startGesture(
        middleCenter,
        pointer: 14,
        kind: PointerDeviceKind.touch,
      );
      await tester.pump();
      expect(leftDown, 2);
      expect(rightDown, 1);
      expect(middleDown, 1);

      setModalState(() => visible = false);
      await tester.pump();
      expect(leftUp, 2);
      expect(rightUp, 1);
      expect(middleUp, 1);

      // 3. Re-show, hold Left, then dispose widget -> Left released cleanly.
      setModalState(() => visible = true);
      await tester.pump();
      await tester.startGesture(
        leftCenter,
        pointer: 15,
        kind: PointerDeviceKind.touch,
      );
      await tester.pump();
      expect(leftDown, 3);
      expect(leftUp, 2);

      await tester.pumpWidget(const MaterialApp(home: SizedBox.shrink()));
      await tester.pump();
      expect(leftUp, 3);
    });

    testWidgets(
        'Right/Middle buttons, landscape thumb placement, and vertical scroll rail drag/steps',
        (tester) async {
      await _setViewport(tester, const Size(393, 852));

      var rightDown = 0;
      var rightUp = 0;
      var middleDown = 0;
      var middleUp = 0;
      var scrollStarts = 0;
      var scrollEnds = 0;
      var scrollCancels = 0;
      final scrollUpdates = <double>[];
      final scrollSteps = <double>[];
      var naturalScroll = true;
      var visible = true;
      late StateSetter setHostState;

      await tester.pumpWidget(
        _wrapViewportApp(
          StatefulBuilder(
            builder: (ctx, setState) {
              setHostState = setState;
              return VibeIosFloatingMouseOverlay(
                visible: visible,
                reservedBottomHeight: 54,
                naturalScroll: naturalScroll,
                onLeftDown: () {},
                onLeftUp: () {},
                onRightDown: () => rightDown++,
                onRightUp: () => rightUp++,
                onMiddleDown: () => middleDown++,
                onMiddleUp: () => middleUp++,
                onScrollStart: () => scrollStarts++,
                onScrollUpdate: (dy, _) => scrollUpdates.add(dy),
                onScrollEnd: () => scrollEnds++,
                onScrollCancel: () => scrollCancels++,
                onScrollStep: (step) => scrollSteps.add(step),
              );
            },
          ),
          size: const Size(393, 852),
        ),
      );
      await tester.pump();

      // Verify scroll rail hit width >= 44pt.
      final railSize =
          tester.getSize(find.byKey(VibeIosFloatingMouseOverlay.scrollRailKey));
      expect(railSize.width, greaterThanOrEqualTo(44));

      // Tap Right & Middle buttons.
      await tester.tap(find.byKey(VibeIosFloatingMouseOverlay.rightButtonKey));
      await tester.tap(find.byKey(VibeIosFloatingMouseOverlay.middleButtonKey));
      await tester.pump();
      expect(rightDown, 1);
      expect(rightUp, 1);
      expect(middleDown, 1);
      expect(middleUp, 1);

      // Tap top & bottom micro-scroll arrow zones.
      await tester.tap(find.byKey(VibeIosFloatingMouseOverlay.scrollUpZoneKey));
      await tester
          .tap(find.byKey(VibeIosFloatingMouseOverlay.scrollDownZoneKey));
      await tester.pump();
      expect(scrollSteps.length, 2);
      expect(scrollSteps[0], greaterThan(0));
      expect(scrollSteps[1], lessThan(0));

      // Drag scroll thumb DOWN with naturalScroll = true -> positive dy.
      final thumbCenter = tester.getCenter(
        find.byKey(VibeIosFloatingMouseOverlay.scrollThumbKey),
      );
      final g1 = await tester.startGesture(
        thumbCenter,
        pointer: 31,
        kind: PointerDeviceKind.touch,
      );
      await g1.moveBy(const Offset(0, 12));
      await g1.moveBy(const Offset(0, 14));
      await g1.up();
      await tester.pumpAndSettle();
      expect(scrollStarts, 1);
      expect(scrollEnds, 1);
      expect(scrollUpdates, isNotEmpty);
      expect(scrollUpdates.every((dy) => dy > 0), isTrue);

      // Switch to traditional scroll (naturalScroll = false) -> negative dy.
      scrollUpdates.clear();
      setHostState(() => naturalScroll = false);
      await tester.pump();
      final g2 = await tester.startGesture(
        thumbCenter,
        pointer: 32,
        kind: PointerDeviceKind.touch,
      );
      await g2.moveBy(const Offset(0, 12));
      await g2.moveBy(const Offset(0, 14));
      await g2.up();
      await tester.pumpAndSettle();
      expect(scrollStarts, 2);
      expect(scrollEnds, 2);
      expect(scrollCancels, 0);
      expect(scrollUpdates, isNotEmpty);
      expect(scrollUpdates.every((dy) => dy < 0), isTrue);

      // IOS-17 P1-2: pointerCancel & hiding overlay mid-scroll invoke
      // onScrollCancel (never onScrollEnd so momentum cannot launch).
      final gCancel = await tester.startGesture(
        thumbCenter,
        pointer: 33,
        kind: PointerDeviceKind.touch,
      );
      await gCancel.moveBy(const Offset(0, 14));
      await gCancel.cancel();
      await tester.pumpAndSettle();
      expect(scrollStarts, 3);
      expect(scrollEnds, 2);
      expect(scrollCancels, 1);

      final gHide = await tester.startGesture(
        thumbCenter,
        pointer: 34,
        kind: PointerDeviceKind.touch,
      );
      await gHide.moveBy(const Offset(0, 14));
      setHostState(() => visible = false);
      await tester.pump();
      await gHide.up();
      await tester.pumpAndSettle();
      expect(scrollStarts, 4);
      expect(scrollEnds, 2);
      expect(scrollCancels, 2);

      // In iPhone landscape (852x393), Left/Right buttons shift to left thumb zone.
      await _setViewport(tester, const Size(852, 393));
      await tester.pumpWidget(
        _wrapViewportApp(
          VibeIosFloatingMouseOverlay(
            visible: true,
            reservedBottomHeight: 44,
            onLeftDown: () {},
            onLeftUp: () {},
            onRightDown: () {},
            onRightUp: () {},
            onMiddleDown: () {},
            onMiddleUp: () {},
            onScrollStart: () {},
            onScrollUpdate: (_, __) {},
            onScrollEnd: () {},
            onScrollStep: (_) {},
          ),
          size: const Size(852, 393),
        ),
      );
      await tester.pump();
      final landscapeLeftRect =
          tester.getRect(find.byKey(VibeIosFloatingMouseOverlay.leftButtonKey));
      final landscapeRightRect = tester
          .getRect(find.byKey(VibeIosFloatingMouseOverlay.rightButtonKey));
      expect(landscapeLeftRect.width, 46);
      expect(landscapeRightRect.right, lessThan(220));
    });
  });

  // -------------------------------------------------------------------------
  // 6. Phase 2B Pure Flutter Preferences
  // -------------------------------------------------------------------------
  group('VibeIosRemoteV2Preferences', () {
    test('loads defaults and persists round-trips with clamping & validation',
        () async {
      final storage = <String, String>{};
      String reader(String k) => storage[k] ?? '';
      Future<void> writer(String k, String v) async => storage[k] = v;

      // Defaults
      expect(VibeIosRemoteV2Preferences.loadShowMouseButtons(reader: reader),
          isTrue);
      expect(VibeIosRemoteV2Preferences.loadPointerSensitivity(reader: reader),
          1.0);
      expect(
          VibeIosRemoteV2Preferences.loadNaturalScroll(reader: reader), isTrue);
      expect(VibeIosRemoteV2Preferences.loadShowSignalBadge(reader: reader),
          isTrue);
      expect(
        VibeIosRemoteV2Preferences.loadKeyboardTab(reader: reader),
        kVibeIosKeyboardTabIme,
      );

      // Boolean false representations
      await VibeIosRemoteV2Preferences.saveShowMouseButtons(
        false,
        writer: writer,
      );
      expect(storage[kOptionVibeIosShowMouseButtons], 'N');
      expect(VibeIosRemoteV2Preferences.loadShowMouseButtons(reader: reader),
          isFalse);
      storage[kOptionVibeIosShowMouseButtons] = 'FALSE';
      expect(VibeIosRemoteV2Preferences.loadShowMouseButtons(reader: reader),
          isFalse);
      storage[kOptionVibeIosShowMouseButtons] = '0';
      expect(VibeIosRemoteV2Preferences.loadShowMouseButtons(reader: reader),
          isFalse);

      // Pointer sensitivity clamp & invalid fallback
      await VibeIosRemoteV2Preferences.savePointerSensitivity(
        0.1,
        writer: writer,
      );
      expect(
        VibeIosRemoteV2Preferences.loadPointerSensitivity(reader: reader),
        0.5,
      );
      await VibeIosRemoteV2Preferences.savePointerSensitivity(
        4.5,
        writer: writer,
      );
      expect(
        VibeIosRemoteV2Preferences.loadPointerSensitivity(reader: reader),
        2.0,
      );
      await VibeIosRemoteV2Preferences.savePointerSensitivity(
        1.35,
        writer: writer,
      );
      expect(
        VibeIosRemoteV2Preferences.loadPointerSensitivity(reader: reader),
        closeTo(1.35, 1e-6),
      );
      storage[kOptionVibeIosPointerSensitivity] = 'not-a-number';
      expect(
        VibeIosRemoteV2Preferences.loadPointerSensitivity(reader: reader),
        1.0,
      );

      // Natural scroll & Signal badge
      await VibeIosRemoteV2Preferences.saveNaturalScroll(false, writer: writer);
      expect(VibeIosRemoteV2Preferences.loadNaturalScroll(reader: reader),
          isFalse);
      await VibeIosRemoteV2Preferences.saveShowSignalBadge(
        false,
        writer: writer,
      );
      expect(VibeIosRemoteV2Preferences.loadShowSignalBadge(reader: reader),
          isFalse);

      // Keyboard tab whitelist
      await VibeIosRemoteV2Preferences.saveKeyboardTab(
        'virtual',
        writer: writer,
      );
      expect(
        VibeIosRemoteV2Preferences.loadKeyboardTab(reader: reader),
        kVibeIosKeyboardTabVirtual,
      );
      await VibeIosRemoteV2Preferences.saveKeyboardTab(
        'unknown-tab',
        writer: writer,
      );
      expect(storage[kOptionVibeIosKeyboardTab], kVibeIosKeyboardTabIme);
      expect(
        VibeIosRemoteV2Preferences.loadKeyboardTab(reader: reader),
        kVibeIosKeyboardTabIme,
      );
    });
  });

  // -------------------------------------------------------------------------
  // 7. Code-Review Regressions (P1-2, P2-1)
  // -------------------------------------------------------------------------
  group('IOS-11 review regressions (P1-2, P2-1)', () {
    testWidgets(
        'P1-2: VibeIosSoftKeyboardDismissBar renders 44pt strip with >= 44x44 dismiss target',
        (tester) async {
      await _setViewport(tester, const Size(393, 852));

      for (final locale in const [VibeLocale.zhCn, VibeLocale.en]) {
        VibeL10n.setTestLocale(locale);
        var dismissed = 0;

        await tester.pumpWidget(
          _wrapViewportApp(
            VibeIosDarkroomShellScope(
              child: Align(
                alignment: Alignment.bottomCenter,
                child: VibeIosSoftKeyboardDismissBar(
                  onDismiss: () => dismissed++,
                ),
              ),
            ),
            size: const Size(393, 852),
          ),
        );
        await tester.pump();
        expect(tester.takeException(), isNull);

        final dismissFinder =
            find.byKey(VibeIosSoftKeyboardDismissBar.dismissButtonKey);
        expect(dismissFinder, findsOneWidget);
        final size = tester.getSize(dismissFinder);
        expect(size.width, greaterThanOrEqualTo(44));
        expect(size.height, greaterThanOrEqualTo(44));

        await tester.tap(dismissFinder);
        await tester.pump();
        expect(dismissed, 1);
      }
    });

    testWidgets(
        'P2-1: Face ID iPhone landscape bottom bar preserves full 44pt top-edge hit zone without clipping',
        (tester) async {
      VibeL10n.setTestLocale(VibeLocale.zhCn);
      const landscapeSize = Size(852, 393);
      const landscapePadding = EdgeInsets.only(left: 59, right: 59, bottom: 21);
      await _setViewport(tester, landscapeSize);

      expect(
        VibeIosBottomActionBar.computeReservedBottomHeight(
          viewportSize: landscapeSize,
          viewPadding: landscapePadding,
        ),
        65.0,
      );

      var missionTaps = 0;
      var collapseTaps = 0;
      await tester.pumpWidget(
        _wrapViewportApp(
          Align(
            alignment: Alignment.bottomCenter,
            child: VibeIosBottomActionBar(
              onTapSpacePrev: () {},
              onTapSpaceNext: () {},
              onTapMissionControl: () => missionTaps++,
              onTapKeyboard: () {},
              onTapActions: () {},
              onToggleLandscapeCollapsed: () => collapseTaps++,
            ),
          ),
          size: landscapeSize,
          padding: landscapePadding,
        ),
      );
      await tester.pump();

      final barRect = tester.getRect(find.byKey(VibeIosBottomActionBar.barKey));
      final missionRect = tester
          .getRect(find.byKey(VibeIosBottomActionBar.missionControlKey));
      final collapseRect = tester
          .getRect(find.byKey(VibeIosBottomActionBar.landscapeCollapseKey));

      expect(barRect.height, 65.0);
      expect(missionRect.top, greaterThanOrEqualTo(barRect.top));
      expect(collapseRect.top, greaterThanOrEqualTo(barRect.top));

      // Tap within the top 1pt edge that was previously rejected by the parent SizedBox.
      await tester.tapAt(Offset(missionRect.center.dx, missionRect.top + 0.5));
      await tester.tapAt(Offset(collapseRect.center.dx, collapseRect.top + 0.5));
      await tester.pump();
      expect(missionTaps, 1);
      expect(collapseTaps, 1);
    });
  });
}
