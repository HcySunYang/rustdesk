import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_hbb/common.dart' show SessionID;
import 'package:flutter_hbb/common/shared_state.dart';
import 'package:flutter_hbb/common/vibe_control_center_state.dart';
import 'package:flutter_hbb/common/vibe_display_utils.dart';
import 'package:flutter_hbb/common/vibe_glass/vibe_glass_theme.dart';
import 'package:flutter_hbb/common/vibe_l10n/vibe_l10n.dart';
import 'package:flutter_hbb/common/vibe_quality.dart';
import 'package:flutter_hbb/consts.dart';
import 'package:flutter_hbb/desktop/pages/vibe_home_workbench.dart';
import 'package:flutter_hbb/desktop/widgets/vibe_control_center.dart';
import 'package:flutter_hbb/desktop/widgets/vibe_display_tab_bar.dart';
import 'package:flutter_hbb/desktop/widgets/vibe_local_settings_panel.dart';
import 'package:flutter_hbb/desktop/widgets/vibe_quality_panel.dart';
import 'package:flutter_hbb/generated_bridge.dart' show RustdeskImpl;
import 'package:flutter_hbb/models/input_model.dart';
import 'package:flutter_hbb/models/model.dart';
import 'package:flutter_hbb/models/platform_model.dart';
import 'package:flutter_hbb/models/state_model.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:uuid/uuid.dart';

final _c1SessionId = UuidValue('00000000-0000-4000-8000-0000000000c1');

class _TrackpadBinding extends Fake implements RustdeskImpl {
  final sentMouse = <String>[];
  final sentPointer = <String>[];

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
  String mainGetMainDisplay({dynamic hint}) => '';

  @override
  int peerGetSessionsCount({
    required String id,
    required int connType,
    dynamic hint,
  }) =>
      1;
}

class _FakeFFI implements FFI {
  @override
  String id = 'c1-peer-01';

  @override
  ConnType connType = ConnType.defaultConn;

  @override
  bool closed = false;

  @override
  UuidValue get sessionId => _c1SessionId;

  @override
  late final FfiModel ffiModel = FfiModel(WeakReference(this));

  @override
  late final QualityMonitorModel qualityMonitorModel =
      QualityMonitorModel(WeakReference(this));

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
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

Widget _wrapApp({
  required Widget child,
  VibeGlassTheme glass = VibeGlassTheme.light,
}) {
  return MaterialApp(
    theme: ThemeData(
      brightness: glass.brightness,
      extensions: [glass],
    ),
    home: Scaffold(body: child),
  );
}

void main() {
  group('C1-ui · Control Center HiDPI consistency under S2 1x logical capture', () {
    testWidgets(
      'shows HiDPI & matched state when scale == 1.0 but display_hidpi_flags[idx] == true',
      (tester) async {
        tester.view.physicalSize = const Size(1280, 800);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        VibeL10n.setTestLocale(VibeLocale.zhCn);
        addTearDown(() => VibeL10n.setTestLocale(null));

        final fakeFfi = _FakeFFI();
        // S2 1x logical capture on a 5K Retina host: width=2560, height=1440, scale=1.0
        final s2Display = _makeDisplay(width: 2560, height: 1440);
        expect(isDisplayHiDpi(s2Display), isFalse);

        final platformAdditions = <String, dynamic>{
          kPlatformAdditionsDisplayHiDpiFlags: [true],
        };
        final physicalHiDpi = resolveDisplayPhysicalHiDpi(
          display: s2Display,
          displayIndex: 0,
          platformAdditions: platformAdditions,
        );
        expect(physicalHiDpi, isTrue);

        final changes = <(int, int)>[];

        await tester.pumpWidget(
          _wrapApp(
            child: SizedBox.expand(
              child: VibeControlCenterView(
                orbState: const VibeOrbState(),
                hotkeyConfig: VibeHotkeyConfig.defaults,
                expanded: true,
                isFullscreen: false,
                isOriginalViewStyle: false,
                activeDisplay: s2Display,
                activeDisplayPhysicalHiDpi: physicalHiDpi,
                resolutions: [Resolution(2560, 1440), Resolution(1920, 1080)],
                localLogicalResolution: Resolution(2560, 1440),
                canChangeResolution: true,
                onChangeResolution: (w, h) => changes.add((w, h)),
                passThroughEnabled: false,
                privacyModeEnabled: false,
                muteEnabled: false,
                lockAfterSessionEndEnabled: false,
                hudEnabled: false,
                idleDockDuration: const Duration(hours: 1),
                qualityPanelBuilder: (_) => VibeQualityPanel(
                  qualityMonitorModel: fakeFfi.qualityMonitorModel,
                  initialPreset: VibeQualityPreset.codeClarity,
                  initialMaxBitrateMbps: 30,
                  compact: true,
                  showHudToggle: false,
                  onSelectPreset: (_, __) {},
                  onCommitMaxBitrateMbps: (_) {},
                  onToggleHud: (_) {},
                ),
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
            ),
          ),
        );
        await tester.pumpAndSettle();

        final hidpiRow = find.byKey(VibeControlCenterView.hidpiRowKey);
        expect(hidpiRow, findsOneWidget);
        expect(
          find.descendant(of: hidpiRow, matching: find.text('HiDPI')),
          findsOneWidget,
        );
        expect(
          find.descendant(of: hidpiRow, matching: find.text('1x')),
          findsNothing,
        );
        expect(
          find.descendant(
            of: find.byKey(VibeControlCenterView.hidpiMatchButtonKey),
            matching: find.text(VibeL10n.current.ccHiDpiMatched),
          ),
          findsOneWidget,
        );

        await tester.tap(find.byKey(VibeControlCenterView.hidpiMatchButtonKey));
        await tester.pump();
        expect(changes, isEmpty);
      },
    );

    testWidgets(
      'shows 1x and enables match action when display_hidpi_flags[idx] == false',
      (tester) async {
        tester.view.physicalSize = const Size(1280, 800);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        VibeL10n.setTestLocale(VibeLocale.zhCn);
        addTearDown(() => VibeL10n.setTestLocale(null));

        final fakeFfi = _FakeFFI();
        final lodpiDisplay = _makeDisplay(width: 2560, height: 1440);
        final physicalHiDpi = resolveDisplayPhysicalHiDpi(
          display: lodpiDisplay,
          displayIndex: 0,
          platformAdditions: const {
            kPlatformAdditionsDisplayHiDpiFlags: [false],
          },
        );
        expect(physicalHiDpi, isFalse);

        final changes = <(int, int)>[];

        await tester.pumpWidget(
          _wrapApp(
            child: SizedBox.expand(
              child: VibeControlCenterView(
                orbState: const VibeOrbState(),
                hotkeyConfig: VibeHotkeyConfig.defaults,
                expanded: true,
                isFullscreen: false,
                isOriginalViewStyle: false,
                activeDisplay: lodpiDisplay,
                activeDisplayPhysicalHiDpi: physicalHiDpi,
                resolutions: [Resolution(2560, 1440), Resolution(1920, 1080)],
                localLogicalResolution: Resolution(2560, 1440),
                canChangeResolution: true,
                onChangeResolution: (w, h) => changes.add((w, h)),
                passThroughEnabled: false,
                privacyModeEnabled: false,
                muteEnabled: false,
                lockAfterSessionEndEnabled: false,
                hudEnabled: false,
                idleDockDuration: const Duration(hours: 1),
                qualityPanelBuilder: (_) => VibeQualityPanel(
                  qualityMonitorModel: fakeFfi.qualityMonitorModel,
                  initialPreset: VibeQualityPreset.codeClarity,
                  initialMaxBitrateMbps: 30,
                  compact: true,
                  showHudToggle: false,
                  onSelectPreset: (_, __) {},
                  onCommitMaxBitrateMbps: (_) {},
                  onToggleHud: (_) {},
                ),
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
            ),
          ),
        );
        await tester.pumpAndSettle();

        final hidpiRow = find.byKey(VibeControlCenterView.hidpiRowKey);
        expect(
          find.descendant(of: hidpiRow, matching: find.text('1x')),
          findsOneWidget,
        );
        expect(
          find.descendant(of: hidpiRow, matching: find.text('HiDPI')),
          findsNothing,
        );

        await tester.tap(find.byKey(VibeControlCenterView.hidpiMatchButtonKey));
        await tester.pump();
        expect(changes, [(2560, 1440)]);
      },
    );
  });

  group('C1-ui · InputModel.waitLastFlingDone() zero-blocking cleanup', () {
    test('cancels active trackpad fling immediately without sleeping', () async {
      final binding = _TrackpadBinding();
      platformFFI.setBindingForTesting(binding);

      final fakeFfi = _FakeFFI();
      fakeFfi.ffiModel.pi.platform = kPeerPlatformMacOS;
      final input = InputModel(WeakReference(fakeFfi));

      // Trigger a trackpad pan gesture large enough to kick off inertia fling.
      input.onPointerPanZoomStart(const PointerPanZoomStartEvent());
      input.onPointerPanZoomUpdate(
        const PointerPanZoomUpdateEvent(
          panDelta: Offset(0, 60),
          scale: 1.0,
        ),
      );
      input.onPointerPanZoomEnd(const PointerPanZoomEndEvent());
      expect(input.isFlingActive, isTrue);

      final mouseCountBeforeCancel = binding.sentMouse.length;

      final sw = Stopwatch()..start();
      input.waitLastFlingDone();
      sw.stop();

      // Must return immediately without the legacy 5 * 10ms blocking sleep loop.
      expect(sw.elapsedMilliseconds, lessThan(25));
      expect(input.isFlingActive, isFalse);

      // Wait longer than _flingBaseDelay (30ms) to confirm cancelled timer never fires.
      await Future<void>.delayed(const Duration(milliseconds: 60));
      expect(binding.sentMouse.length, mouseCountBeforeCancel);
    });
  });

  group('C1-ui · VibeRemoteDisplayTabBar virtual display capability gate', () {
    Future<void> pumpRemoteBar(
      WidgetTester tester,
      _FakeFFI fakeFfi, {
      required Map<String, dynamic> platformAdditions,
    }) async {
      final peerId = fakeFfi.id;
      CurrentDisplayState.init(peerId);
      PrivacyModeState.init(peerId);
      addTearDown(() {
        CurrentDisplayState.delete(peerId);
        PrivacyModeState.delete(peerId);
      });

      fakeFfi.ffiModel.pi.displays
        ..clear()
        ..add(_makeDisplay(width: 2880, height: 1800, scaledWidth: 1440));
      fakeFfi.ffiModel.pi.platformAdditions = platformAdditions;
      CurrentDisplayState.find(peerId).value = 0;

      await tester.pumpWidget(
        _wrapApp(
          child: ChangeNotifierProvider<FfiModel>.value(
            value: fakeFfi.ffiModel,
            child: VibeRemoteDisplayTabBar(
              id: peerId,
              ffi: fakeFfi,
            ),
          ),
        ),
      );
      await tester.pump();
    }

    testWidgets('hides + button when support_virtual_display is absent', (tester) async {
      platformFFI.setBindingForTesting(_TrackpadBinding());
      final fakeFfi = _FakeFFI()..id = 'c1-vdisp-absent';
      await pumpRemoteBar(tester, fakeFfi, platformAdditions: const {});
      expect(find.byKey(VibeDisplayTabBar.addVirtualDisplayKey), findsNothing);
    });

    testWidgets('hides + button when support_virtual_display is false', (tester) async {
      platformFFI.setBindingForTesting(_TrackpadBinding());
      final fakeFfi = _FakeFFI()..id = 'c1-vdisp-false';
      await pumpRemoteBar(
        tester,
        fakeFfi,
        platformAdditions: const {kPlatformAdditionsSupportVirtualDisplay: false},
      );
      expect(find.byKey(VibeDisplayTabBar.addVirtualDisplayKey), findsNothing);
    });

    testWidgets('shows + button when support_virtual_display is true', (tester) async {
      platformFFI.setBindingForTesting(_TrackpadBinding());
      final fakeFfi = _FakeFFI()..id = 'c1-vdisp-true';
      await pumpRemoteBar(
        tester,
        fakeFfi,
        platformAdditions: const {kPlatformAdditionsSupportVirtualDisplay: true},
      );
      expect(find.byKey(VibeDisplayTabBar.addVirtualDisplayKey), findsOneWidget);
    });
  });

  group('C1-ui · VibeLocalSettingsView LaunchDaemon / LaunchAgent section (zh-CN & en)', () {
    Future<void> pumpSettings(
      WidgetTester tester, {
      required VibeLocalSettingsSnapshot snapshot,
      required VibeLocale locale,
      VoidCallback? onInstallDaemon,
      VoidCallback? onUninstallDaemon,
    }) async {
      tester.view.physicalSize = const Size(1100, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      VibeL10n.setTestLocale(locale);
      addTearDown(() => VibeL10n.setTestLocale(null));

      await tester.pumpWidget(
        _wrapApp(
          child: VibeLocalSettingsView(
            snapshot: snapshot,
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
            onOpenHotkeyEditor: () {},
            onRequestPermission: (_) {},
            onInstallDaemon: onInstallDaemon,
            onUninstallDaemon: onUninstallDaemon,
          ),
        ),
      );
      await tester.pumpAndSettle();
    }

    for (final locale in [VibeLocale.zhCn, VibeLocale.en]) {
      testWidgets('renders uninstalled daemon state, FileVault note, and triggers install (${locale.configCode})', (tester) async {
        var installClicks = 0;
        await pumpSettings(
          tester,
          locale: locale,
          snapshot: const VibeLocalSettingsSnapshot(
            allowIncoming: true,
            privacyAutoMute: false,
            defaultPrivacyMode: false,
            defaultLockAfterSessionEnd: false,
            keepAwakeWhenIdle: false,
            gatewayHost: 'vr.example.test:9443',
            wssEnabled: true,
            svcStatus: SvcStatus.ready,
            isAppInstalled: true,
            daemonInstalled: false,
          ),
          onInstallDaemon: () => installClicks++,
        );

        final l10n = VibeL10n.stringsFor(locale);
        expect(find.byKey(VibeLocalSettingsView.daemonCardKey), findsOneWidget);
        expect(find.text(l10n.settingsDaemonTitle), findsOneWidget);
        expect(find.text(l10n.settingsDaemonNotInstalledBadge), findsOneWidget);
        expect(find.text(l10n.settingsDaemonCoverageDesc), findsOneWidget);
        expect(
          find.byKey(VibeLocalSettingsView.daemonFileVaultNoteKey),
          findsOneWidget,
        );
        expect(find.text(l10n.settingsDaemonFileVaultNote), findsOneWidget);
        expect(
          find.byKey(VibeLocalSettingsView.daemonRequirementHintKey),
          findsNothing,
        );

        await tester.tap(find.byKey(VibeLocalSettingsView.daemonActionButtonKey));
        await tester.pump();
        expect(installClicks, 1);
      });

      testWidgets('renders installed daemon state and triggers uninstall (${locale.configCode})', (tester) async {
        var uninstallClicks = 0;
        await pumpSettings(
          tester,
          locale: locale,
          snapshot: const VibeLocalSettingsSnapshot(
            allowIncoming: true,
            privacyAutoMute: false,
            defaultPrivacyMode: false,
            defaultLockAfterSessionEnd: false,
            keepAwakeWhenIdle: false,
            gatewayHost: 'vr.example.test:9443',
            wssEnabled: true,
            svcStatus: SvcStatus.ready,
            isAppInstalled: true,
            daemonInstalled: true,
          ),
          onUninstallDaemon: () => uninstallClicks++,
        );

        final l10n = VibeL10n.stringsFor(locale);
        expect(find.text(l10n.settingsDaemonInstalledBadge), findsOneWidget);
        expect(find.text(l10n.settingsDaemonUninstallBtn), findsOneWidget);

        await tester.tap(find.byKey(VibeLocalSettingsView.daemonActionButtonKey));
        await tester.pump();
        expect(uninstallClicks, 1);
      });

      testWidgets('disables install and displays /Applications hint when app is not installed (${locale.configCode})', (tester) async {
        var installClicks = 0;
        await pumpSettings(
          tester,
          locale: locale,
          snapshot: const VibeLocalSettingsSnapshot(
            allowIncoming: true,
            privacyAutoMute: false,
            defaultPrivacyMode: false,
            defaultLockAfterSessionEnd: false,
            keepAwakeWhenIdle: false,
            gatewayHost: 'vr.example.test:9443',
            wssEnabled: true,
            svcStatus: SvcStatus.ready,
            isAppInstalled: false,
            daemonInstalled: false,
          ),
          onInstallDaemon: () => installClicks++,
        );

        final l10n = VibeL10n.stringsFor(locale);
        expect(
          find.byKey(VibeLocalSettingsView.daemonRequirementHintKey),
          findsOneWidget,
        );
        expect(
          find.text(l10n.settingsDaemonNeedApplicationsHint),
          findsOneWidget,
        );

        await tester.tap(find.byKey(VibeLocalSettingsView.daemonActionButtonKey));
        await tester.pump();
        expect(installClicks, 0);
      });
    }
  });
}
