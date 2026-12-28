import 'package:flutter/material.dart';
import 'package:flutter_hbb/common/vibe_display_utils.dart';
import 'package:flutter_hbb/common/vibe_glass/vibe_glass_theme.dart';
import 'package:flutter_hbb/common/vibe_l10n/vibe_l10n.dart';
import 'package:flutter_hbb/common/vibe_p2p_diagnostics.dart';
import 'package:flutter_hbb/common/vibe_quality.dart';
import 'package:flutter_hbb/common/vibe_reconnect_state.dart';
import 'package:flutter_hbb/common/widgets/overlay.dart';
import 'package:flutter_hbb/consts.dart';
import 'package:flutter_hbb/desktop/pages/terminal_connection_manager.dart';
import 'package:flutter_hbb/mobile/pages/vibe_ios_remote_page.dart';
import 'package:flutter_hbb/mobile/widgets/vibe_ios_control_center_sheet.dart';
import 'package:flutter_hbb/mobile/widgets/vibe_ios_diagnostics_sheet.dart';
import 'package:flutter_hbb/mobile/widgets/vibe_ios_reconnect_capsule.dart';
import 'package:flutter_hbb/mobile/widgets/vibe_ios_top_bar.dart';
import 'package:flutter_hbb/models/model.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:uuid/uuid.dart';

final _testSessionId = UuidValue('00000000-0000-4000-8000-000000000055');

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

Display _makeDisplay({
  double x = 0,
  double y = 0,
  required int width,
  required int height,
  String name = '',
  double scale = 1.0,
}) {
  final fakeFfi = _FakeFFI();
  return fakeFfi.ffiModel.evtToDisplay({
    'x': x,
    'y': y,
    'width': width,
    'height': height,
    'name': name,
    'scale': scale,
  });
}

Widget _wrapTestApp(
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

QualityMonitorModel _makeQualityMonitor({
  String? fps = '{"0":60}',
  int? speedBps = 2500000,
  int? delayMs = 18,
  int? frameDelayMs = 8,
  double? packetLossPct = 0.0,
  int totalBytes = 44040192,
  bool? direct = true,
  String streamType = 'p2p/udp',
  String? codecFormat = 'H265',
  String? chroma = '4:2:0',
  bool qosDegraded = false,
  String? qosDegradedReason,
  String? renderPipeline = 'metal_nv12_p3',
  double? decodeP50Ms = 1.42,
  double? decodeP95Ms = 2.18,
}) {
  final fakeFfi = _FakeFFI();
  if (direct != null) {
    fakeFfi.ffiModel.setConnectionType('128490317', true, direct, streamType);
  }
  final model = fakeFfi.qualityMonitorModel;
  model.setShow(true);
  model.updateQualityStatus({
    if (fps != null) 'fps': fps,
    if (speedBps != null) 'speed_bps': '$speedBps',
    if (delayMs != null) 'delay_ms': '$delayMs',
    if (frameDelayMs != null) 'frame_delay_ms': '$frameDelayMs',
    if (packetLossPct != null) 'packet_loss_pct': '$packetLossPct',
    'rx_bytes_total': '$totalBytes',
    'tx_bytes_total': '0',
    if (codecFormat != null) 'codec_format': codecFormat,
    if (chroma != null) 'chroma': chroma,
    'qos_degraded': qosDegraded,
    if (qosDegradedReason != null) 'qos_degraded_reason': qosDegradedReason,
    if (renderPipeline != null) 'render_pipeline': renderPipeline,
    if (decodeP50Ms != null) 'decode_p50_ms': '$decodeP50Ms',
    if (decodeP95Ms != null) 'decode_p95_ms': '$decodeP95Ms',
  });
  return model;
}

void main() {
  tearDown(() {
    VibeL10n.setTestLocale(null);
  });

  // -------------------------------------------------------------------------
  // 1. Mobile HiDPI Adaptive Algorithm & Preferences
  // -------------------------------------------------------------------------
  group('Mobile HiDPI adaptive matching & preferences', () {
    final standardMacModes = <Resolution>[
      Resolution(1280, 720),
      Resolution(1280, 800),
      Resolution(1440, 900),
      Resolution(1680, 1050),
      Resolution(1920, 1080),
      Resolution(2560, 1440),
      Resolution(3840, 2160),
    ];

    test('iPhone landscape picks readable widescreen HiDPI mode and avoids 4K',
        () {
      final best = pickBestFitMobileHiDpiResolution(
        viewportLogicalSize: const Size(852, 393),
        availableResolutions: standardMacModes,
      );
      expect(best, isNotNull);
      expect(best!.width, inInclusiveRange(960, 1680));
      expect(best.width, isNot(3840));
      expect((best.width, best.height), equals((1280, 720)));
    });

    test('iPhone portrait picks readable mode with narrower aspect and avoids 4K',
        () {
      final best = pickBestFitMobileHiDpiResolution(
        viewportLogicalSize: const Size(393, 852),
        availableResolutions: standardMacModes,
      );
      expect(best, isNotNull);
      expect(best!.width, inInclusiveRange(960, 1680));
      expect(best.width, isNot(3840));
      expect((best.width, best.height), equals((1280, 800)));
    });

    test('iPad landscape picks exact match when advertised, else readable band',
        () {
      final exact = pickBestFitMobileHiDpiResolution(
        viewportLogicalSize: const Size(1194, 834),
        availableResolutions: [
          ...standardMacModes,
          Resolution(1194, 834),
        ],
      );
      expect((exact?.width, exact?.height), equals((1194, 834)));

      final fit = pickBestFitMobileHiDpiResolution(
        viewportLogicalSize: const Size(1194, 834),
        availableResolutions: standardMacModes,
      );
      expect(fit, isNotNull);
      expect(fit!.width, inInclusiveRange(1024, 2048));
      expect((fit.width, fit.height), equals((1280, 800)));
    });

    test('virtual display computes even-rounded readable dimensions', () {
      final phoneVirtual = pickBestFitMobileHiDpiResolution(
        viewportLogicalSize: const Size(852, 393),
        availableResolutions: const [],
        isVirtualDisplay: true,
      );
      expect(phoneVirtual, isNotNull);
      expect(phoneVirtual!.width % 2, 0);
      expect(phoneVirtual.height % 2, 0);
      expect(phoneVirtual.width, inInclusiveRange(960, 1680));

      final ipadVirtual = pickBestFitMobileHiDpiResolution(
        viewportLogicalSize: const Size(1194, 834),
        availableResolutions: const [],
        isVirtualDisplay: true,
      );
      expect((ipadVirtual?.width, ipadVirtual?.height), equals((1194, 834)));
    });

    test('empty list and invalid sizes safely return null; fallback avoids 4K',
        () {
      expect(
        pickBestFitMobileHiDpiResolution(
          viewportLogicalSize: const Size(852, 393),
          availableResolutions: const [],
        ),
        isNull,
      );
      expect(
        pickBestFitMobileHiDpiResolution(
          viewportLogicalSize: Size.zero,
          availableResolutions: standardMacModes,
        ),
        isNull,
      );

      final fallback = pickBestFitMobileHiDpiResolution(
        viewportLogicalSize: const Size(852, 393),
        availableResolutions: [
          Resolution(1920, 1080),
          Resolution(2560, 1440),
          Resolution(3840, 2160),
        ],
      );
      expect((fallback?.width, fallback?.height), equals((1920, 1080)));
    });

    test('buildVibeIosQuickResolutionPresets deduplicates and stays in remote list',
        () {
      final presets = buildVibeIosQuickResolutionPresets(
        viewportLogicalSize: const Size(852, 393),
        availableResolutions: [
          Resolution(1280, 720),
          Resolution(1280, 720),
          Resolution(1440, 900),
          Resolution(1920, 1080),
        ],
      );
      expect(presets, isNotEmpty);
      expect((presets.first.width, presets.first.height), equals((1280, 720)));
      final uniqueKeys = presets.map((r) => '${r.width}x${r.height}').toSet();
      expect(uniqueKeys.length, presets.length);
      for (final p in presets) {
        expect(
          const {(1280, 720), (1440, 900), (1920, 1080)},
          contains((p.width, p.height)),
        );
      }
    });

    test('VibeIosAutoHiDpiMatcher is single-shot and re-arms on new epoch', () {
      final matcher = VibeIosAutoHiDpiMatcher();
      final displays = [
        _makeDisplay(width: 3840, height: 2160, scale: 2.0),
      ];

      matcher.syncPeerInfoEpoch(1);
      final first = matcher.takeResolutionToApply(
        enabled: true,
        isIOSHost: true,
        canChangeResolution: true,
        currentDisplay: 0,
        displays: displays,
        resolutions: standardMacModes,
        viewportLogicalSize: const Size(852, 393),
      );
      expect((first?.width, first?.height), equals((1280, 720)));
      expect(matcher.attempted, isTrue);

      // Second call on same epoch returns null.
      final second = matcher.takeResolutionToApply(
        enabled: true,
        isIOSHost: true,
        canChangeResolution: true,
        currentDisplay: 0,
        displays: displays,
        resolutions: standardMacModes,
        viewportLogicalSize: const Size(852, 393),
      );
      expect(second, isNull);

      // New epoch re-arms cleanly.
      matcher.syncPeerInfoEpoch(2);
      expect(matcher.attempted, isFalse);
      final third = matcher.takeResolutionToApply(
        enabled: true,
        isIOSHost: true,
        canChangeResolution: true,
        currentDisplay: 0,
        displays: displays,
        resolutions: standardMacModes,
        viewportLogicalSize: const Size(852, 393),
      );
      expect((third?.width, third?.height), equals((1280, 720)));
    });

    test('iOS preferences round-trip with defaults', () async {
      final storage = <String, String>{};
      expect(
        VibeIosAutoHiDpiPreference.load(reader: (k) => storage[k] ?? ''),
        isFalse,
      );
      await VibeIosAutoHiDpiPreference.save(
        true,
        writer: (k, v) async => storage[k] = v,
      );
      expect(storage[kOptionVibeIosAutoHiDpi], 'N');
      expect(
        VibeIosAutoHiDpiPreference.load(reader: (k) => storage[k] ?? ''),
        isFalse,
      );

      expect(
        VibeIosTouchModePreference.load(reader: (k) => storage[k] ?? ''),
        VibeIosTouchMode.trackpad,
      );
      await VibeIosTouchModePreference.save(
        VibeIosTouchMode.direct,
        writer: (k, v) async => storage[k] = v,
      );
      expect(
        VibeIosTouchModePreference.load(reader: (k) => storage[k] ?? ''),
        VibeIosTouchMode.direct,
      );
    });
  });

  // -------------------------------------------------------------------------
  // 2. Top Bar Multi-Display Tabs, Virtual Display & Mini HUD
  // -------------------------------------------------------------------------
  group('VibeIosTopBar & VibeIosVirtualDisplaySheet', () {
    testWidgets(
      'renders multi-display tabs, virtual badge/remove, HUD tap, collapse/expand',
      (tester) async {
        VibeL10n.setTestLocale(VibeLocale.zhCn);
        await _setViewport(tester, const Size(852, 393));

        final displays = [
          _makeDisplay(x: 0, y: 0, width: 2560, height: 1600, scale: 2.0, name: '1'),
          _makeDisplay(x: 2560, y: 0, width: 1920, height: 1080, scale: 2.0, name: '99'),
        ];
        final virtuals = const [
          VibeMacosVirtualDisplayInfo(
            slot: 1,
            displayId: 99,
            name: '99',
            headless: false,
            width: 1920,
            height: 1080,
            hidpi: true,
          ),
        ];
        final quality = _makeQualityMonitor(qosDegraded: true);

        int selectedDisplay = 1;
        int? removedSlot;
        bool hudTapped = false;
        bool pipTapped = false;
        bool ccTapped = false;
        bool virtualManagerTapped = false;
        bool collapsed = false;

        await tester.pumpWidget(
          StatefulBuilder(
            builder: (context, setState) {
              return _wrapTestApp(
                VibeIosTopBar(
                  displays: displays,
                  currentDisplay: selectedDisplay,
                  qualityMonitorModel: quality,
                  collapsed: collapsed,
                  virtualDisplays: virtuals,
                  supportVirtualDisplay: true,
                  onBack: () {},
                  onSelectDisplay: (idx) =>
                      setState(() => selectedDisplay = idx),
                  onTapVirtualDisplayManager: () => virtualManagerTapped = true,
                  onRemoveVirtualDisplay: (slot) => removedSlot = slot,
                  onTapHud: () => hudTapped = true,
                  onTapPip: () => pipTapped = true,
                  onTapControlCenter: () => ccTapped = true,
                  onToggleCollapsed: () =>
                      setState(() => collapsed = !collapsed),
                ),
              );
            },
          ),
        );

        expect(find.byKey(VibeIosTopBar.barKey), findsOneWidget);
        expect(find.byKey(VibeIosTopBar.displayTabKey(0)), findsOneWidget);
        expect(find.byKey(VibeIosTopBar.displayTabKey(1)), findsOneWidget);
        expect(find.byKey(VibeIosTopBar.removeVirtualTabKey(1)), findsOneWidget);
        expect(find.byKey(VibeIosTopBar.hudQosWarningKey), findsOneWidget);

        await tester.tap(find.byKey(VibeIosTopBar.removeVirtualTabKey(1)));
        expect(removedSlot, 1);

        await tester.tap(find.byKey(VibeIosTopBar.addVirtualButtonKey));
        expect(virtualManagerTapped, isTrue);

        await tester.tap(find.byKey(VibeIosTopBar.hudPillKey));
        expect(hudTapped, isTrue);

        await tester.tap(find.byKey(VibeIosTopBar.pipButtonKey));
        expect(pipTapped, isTrue);

        await tester.tap(find.byKey(VibeIosTopBar.controlCenterButtonKey));
        expect(ccTapped, isTrue);

        // Collapse and expand back.
        await tester.tap(find.byKey(VibeIosTopBar.collapseButtonKey));
        await tester.pumpAndSettle();
        expect(find.byKey(VibeIosTopBar.expandPillKey), findsOneWidget);

        await tester.tap(find.byKey(VibeIosTopBar.expandPillKey));
        await tester.pumpAndSettle();
        expect(find.byKey(VibeIosTopBar.barKey), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets('VibeIosVirtualDisplaySheet creates preset and removes slots',
        (tester) async {
      VibeL10n.setTestLocale(VibeLocale.en);
      await _setViewport(tester, const Size(393, 852));

      VibeVirtualDisplayPreset? created;
      int? removedSlot;
      bool removedAll = false;

      await tester.pumpWidget(
        _wrapTestApp(
          Align(
            alignment: Alignment.bottomCenter,
            child: VibeIosVirtualDisplaySheet(
              presets: const [
                VibeVirtualDisplayPreset(
                  width: 1440,
                  height: 900,
                  hidpi: true,
                  isMatchLocal: true,
                ),
                VibeVirtualDisplayPreset(width: 1920, height: 1080),
              ],
              virtualDisplays: const [
                VibeMacosVirtualDisplayInfo(
                  slot: 1,
                  displayId: 101,
                  name: '101',
                  headless: false,
                  width: 1920,
                  height: 1080,
                  hidpi: true,
                ),
                VibeMacosVirtualDisplayInfo(
                  slot: 2,
                  displayId: 102,
                  name: '102',
                  headless: false,
                  width: 1440,
                  height: 900,
                  hidpi: true,
                ),
              ],
              maxCount: 3,
              onCreatePreset: (p) => created = p,
              onRemoveSlot: (s) => removedSlot = s,
              onRemoveAll: () => removedAll = true,
              onClose: () {},
            ),
          ),
          brightness: Brightness.dark,
        ),
      );

      await tester.tap(find.byKey(VibeIosVirtualDisplaySheet.presetTileKey(1440, 900)));
      expect(created?.width, 1440);

      await tester.tap(find.byKey(VibeIosVirtualDisplaySheet.removeSlotKey(1)));
      expect(removedSlot, 1);

      await tester.tap(find.byKey(VibeIosVirtualDisplaySheet.removeAllButtonKey));
      expect(removedAll, isTrue);
      expect(tester.takeException(), isNull);
    });
  });

  // -------------------------------------------------------------------------
  // 3. Star-Core Control Center 5 Groups + Floating Orb + Multi-Viewport Zero Overflow
  // -------------------------------------------------------------------------
  group('VibeIosControlCenterSheet & VibeIosFloatingOrb', () {
    Widget buildControlCenter({
      required QualityMonitorModel quality,
      VibeIosTouchMode touchMode = VibeIosTouchMode.trackpad,
      ValueChanged<VibeIosTouchMode>? onTouchMode,
      ValueChanged<Resolution>? onSelectRes,
      VoidCallback? onRestoreRes,
      ValueChanged<VibeQualityPreset>? onPreset,
      ValueChanged<int>? onBitrate,
      ValueChanged<VibeTargetFps>? onFps,
      ValueChanged<bool>? onNativeMetal,
      ValueChanged<String>? onScaling,
      ValueChanged<int>? onCas,
      VoidCallback? onPasteRemote,
      ValueChanged<bool>? onPrivacy,
      ValueChanged<bool>? onMute,
      VoidCallback? onLockNow,
      ValueChanged<bool>? onLockAfterEnd,
      VoidCallback? onOpenDiag,
      bool privacyActive = false,
      bool nativeMetal = true,
      bool isRetinaSupported = true,
    }) {
      return VibeIosControlCenterSheet(
        onClose: () {},
        qualityMonitorModel: quality,
        touchMode: touchMode,
        onSelectTouchMode: onTouchMode ?? (_) {},
        autoHiDpiEnabled: true,
        onToggleAutoHiDpi: (_) {},
        currentResolutionLabel: '1280×720',
        quickResolutions: [
          Resolution(1280, 720),
          Resolution(1440, 900),
        ],
        bestFitResolution: Resolution(1280, 720),
        originalResolution: Resolution(2560, 1440),
        onSelectResolution: onSelectRes ?? (_) {},
        onRestoreOriginalResolution: onRestoreRes ?? () {},
        onTapPip: () {},
        orientationLock: VibeIosOrientationLock.auto,
        onSelectOrientationLock: (_) {},
        topBarVisible: true,
        onToggleTopBarVisible: (_) {},
        qualityPreset: VibeQualityPreset.balanced,
        onSelectQualityPreset: onPreset ?? (_) {},
        maxBitrateMbps: 16,
        onBitrateChanged: onBitrate ?? (_) {},
        targetFps: VibeTargetFps.fps60,
        onSelectTargetFps: onFps ?? (_) {},
        isRetinaSupported: isRetinaSupported,
        retinaCaptureMode: VibeRetinaCaptureMode.auto,
        onSelectRetinaCaptureMode: (_) {},
        hudVisible: true,
        onToggleHudVisible: (_) {},
        nativeMetalEnabled: nativeMetal,
        onToggleNativeMetal: onNativeMetal ?? (_) {},
        metalScalingFilter: 'bicubic',
        onSelectMetalScalingFilter: onScaling ?? (_) {},
        metalCasPercent: 15,
        onMetalCasPercentChanged: onCas ?? (_) {},
        clipboardSyncEnabled: true,
        onToggleClipboardSync: (_) {},
        onPasteToRemote: onPasteRemote ?? () {},
        onOpenSoftKeyboard: () {},
        privacyModeActive: privacyActive,
        privacyModeAvailable: true,
        onTogglePrivacyMode: onPrivacy ?? (_) {},
        remoteMuted: false,
        onToggleRemoteMuted: onMute ?? (_) {},
        onLockScreenNow: onLockNow ?? () {},
        lockAfterDisconnect: false,
        onToggleLockAfterDisconnect: onLockAfterEnd ?? (_) {},
        onOpenPortForward: () {},
        onOpenFileTransfer: () {},
        onOpenTerminal: () {},
        onOpenDiagnostics: onOpenDiag ?? () {},
      );
    }

    testWidgets('5-group interactions invoke callbacks accurately',
        (tester) async {
      VibeL10n.setTestLocale(VibeLocale.zhCn);
      await _setViewport(tester, const Size(1194, 834));

      final quality = _makeQualityMonitor();
      VibeIosTouchMode? pickedTouch;
      Resolution? pickedRes;
      bool restoredRes = false;
      VibeQualityPreset? pickedPreset;
      VibeTargetFps? pickedFps;
      bool? metalToggled;
      String? pickedScaling;
      bool pastedRemote = false;
      bool? privacyToggled;
      bool? muteToggled;
      bool lockedNow = false;
      bool? lockAfterEndToggled;
      bool openedDiag = false;

      await tester.pumpWidget(
        _wrapTestApp(
          buildControlCenter(
            quality: quality,
            privacyActive: true,
            onTouchMode: (m) => pickedTouch = m,
            onSelectRes: (r) => pickedRes = r,
            onRestoreRes: () => restoredRes = true,
            onPreset: (p) => pickedPreset = p,
            onFps: (f) => pickedFps = f,
            onNativeMetal: (v) => metalToggled = v,
            onScaling: (s) => pickedScaling = s,
            onPasteRemote: () => pastedRemote = true,
            onPrivacy: (v) => privacyToggled = v,
            onMute: (v) => muteToggled = v,
            onLockNow: () => lockedNow = true,
            onLockAfterEnd: (v) => lockAfterEndToggled = v,
            onOpenDiag: () => openedDiag = true,
          ),
        ),
      );

      // Verify iPad right-docked 360pt width + privacy badge.
      final sheetSize = tester.getSize(
        find.byKey(VibeIosControlCenterSheet.sheetKey),
      );
      expect(sheetSize.width, closeTo(360.0, 0.5));
      expect(
        find.byKey(VibeIosControlCenterSheet.privacyActiveBadgeKey),
        findsOneWidget,
      );

      // Group 1
      await tester.tap(find.byKey(VibeIosControlCenterSheet.touchModeDirectKey));
      expect(pickedTouch, VibeIosTouchMode.direct);
      await tester.tap(
        find.byKey(VibeIosControlCenterSheet.quickResolutionKey(1440, 900)),
      );
      expect((pickedRes?.width, pickedRes?.height), equals((1440, 900)));
      await tester.ensureVisible(
        find.byKey(VibeIosControlCenterSheet.restoreResolutionKey),
      );
      await tester.tap(
        find.byKey(VibeIosControlCenterSheet.restoreResolutionKey),
      );
      expect(restoredRes, isTrue);

      // Group 2
      await tester.ensureVisible(
        find.byKey(VibeIosControlCenterSheet.presetCodeClarityKey),
      );
      await tester.tap(
        find.byKey(VibeIosControlCenterSheet.presetCodeClarityKey),
      );
      expect(pickedPreset, VibeQualityPreset.codeClarity);

      await tester.ensureVisible(find.byKey(VibeIosControlCenterSheet.fps120Key));
      await tester.tap(find.byKey(VibeIosControlCenterSheet.fps120Key));
      expect(pickedFps, VibeTargetFps.fps120);

      expect(
        find.byKey(VibeIosControlCenterSheet.retinaSectionKey),
        findsOneWidget,
      );

      await tester.ensureVisible(
        find.byKey(VibeIosControlCenterSheet.scalingBilinearKey),
      );
      await tester.tap(
        find.byKey(VibeIosControlCenterSheet.scalingBilinearKey),
      );
      expect(pickedScaling, 'bilinear');

      await tester.ensureVisible(
        find.byKey(VibeIosControlCenterSheet.nativeMetalSwitchKey),
      );
      await tester.tap(
        find.byKey(VibeIosControlCenterSheet.nativeMetalSwitchKey),
      );
      expect(metalToggled, isFalse);

      // Group 3
      await tester.ensureVisible(
        find.byKey(VibeIosControlCenterSheet.pasteToRemoteButtonKey),
      );
      await tester.tap(
        find.byKey(VibeIosControlCenterSheet.pasteToRemoteButtonKey),
      );
      expect(pastedRemote, isTrue);

      // Group 4
      await tester.ensureVisible(
        find.byKey(VibeIosControlCenterSheet.privacySwitchKey),
      );
      await tester.tap(find.byKey(VibeIosControlCenterSheet.privacySwitchKey));
      expect(privacyToggled, isFalse);

      await tester.ensureVisible(
        find.byKey(VibeIosControlCenterSheet.muteSwitchKey),
      );
      await tester.tap(find.byKey(VibeIosControlCenterSheet.muteSwitchKey));
      expect(muteToggled, isTrue);

      await tester.ensureVisible(
        find.byKey(VibeIosControlCenterSheet.lockAfterDisconnectKey),
      );
      await tester.tap(
        find.byKey(VibeIosControlCenterSheet.lockAfterDisconnectKey),
      );
      expect(lockAfterEndToggled, isTrue);

      await tester.ensureVisible(
        find.byKey(VibeIosControlCenterSheet.lockScreenNowKey),
      );
      await tester.tap(find.byKey(VibeIosControlCenterSheet.lockScreenNowKey));
      expect(lockedNow, isTrue);

      // Group 5
      await tester.ensureVisible(
        find.byKey(VibeIosControlCenterSheet.diagnosticsTileKey),
      );
      await tester.tap(
        find.byKey(VibeIosControlCenterSheet.diagnosticsTileKey),
      );
      expect(openedDiag, isTrue);
      expect(tester.takeException(), isNull);
    });

    testWidgets(
      'zero overflow across iPhone 393x852, 852x393 and iPad 1194x834 in ZH & EN',
      (tester) async {
        final quality = _makeQualityMonitor();
        final configs = <(Size, VibeLocale, Brightness)>[
          (const Size(393, 852), VibeLocale.zhCn, Brightness.light),
          (const Size(393, 852), VibeLocale.en, Brightness.dark),
          (const Size(852, 393), VibeLocale.zhCn, Brightness.dark),
          (const Size(852, 393), VibeLocale.en, Brightness.light),
          (const Size(1194, 834), VibeLocale.zhCn, Brightness.light),
          (const Size(1194, 834), VibeLocale.en, Brightness.dark),
        ];

        for (final (size, locale, brightness) in configs) {
          VibeL10n.setTestLocale(locale);
          await _setViewport(tester, size);
          await tester.pumpWidget(
            _wrapTestApp(
              buildControlCenter(quality: quality),
              brightness: brightness,
            ),
          );
          await tester.pump();
          expect(
            tester.takeException(),
            isNull,
            reason: 'Overflow for $size $locale $brightness',
          );
        }
      },
    );

    testWidgets('VibeIosFloatingOrb taps cleanly and meets 44x44pt hit target',
        (tester) async {
      await _setViewport(tester, const Size(852, 393));
      bool tapped = false;
      await tester.pumpWidget(
        _wrapTestApp(
          Stack(
            children: [
              VibeIosFloatingOrb(onTap: () => tapped = true),
            ],
          ),
        ),
      );

      final orbFinder = find.byKey(VibeIosFloatingOrb.orbKey);
      expect(orbFinder, findsOneWidget);
      final orbSize = tester.getSize(orbFinder);
      expect(orbSize.width, greaterThanOrEqualTo(44.0));
      expect(orbSize.height, greaterThanOrEqualTo(44.0));

      await tester.tap(orbFinder);
      expect(tapped, isTrue);
      // Advance past the 3s idle dim timer so no pending timers remain.
      await tester.pump(const Duration(seconds: 4));
    });
  });

  // -------------------------------------------------------------------------
  // 4. Link & Punch Diagnostics Sheet
  // -------------------------------------------------------------------------
  group('VibeIosDiagnosticsSheet', () {
    testWidgets(
      'displays NAT topology, Metal pipeline, Tailscale, backup relay, L0-L5 trace, retry & sanitized report',
      (tester) async {
        VibeL10n.setTestLocale(VibeLocale.en);
        await _setViewport(tester, const Size(1194, 834));

        final quality = _makeQualityMonitor(
          qosDegraded: true,
          qosDegradedReason: 'high_loss',
          renderPipeline: 'metal_nv12_p3',
          decodeP50Ms: 1.35,
          decodeP95Ms: 2.10,
        );
        final snapshot = VibeP2pDiagnosticsSnapshot(
          peerIdMasked: '128***317',
          localNat: 'eim',
          localIpv6Ready: true,
          localUpnpReady: false,
          localEgressMasked: const ['203.0.*.*'],
          localEgressIface: 'en0',
          remoteNat: 'edm_seq',
          remoteStride: 2,
          remoteIpv6Ready: true,
          stage: 'steady',
          activeTransport: 'p2p/udp',
          backupRelayConfigured: true,
          backupRelayProbeStatus: 'ok',
          backupRelayRttMs: 32,
          backupRelayScore: 32.0,
          qosDegraded: true,
          qosDegradedReason: 'high_loss',
          qosPathScore: 88.0,
          fecEnabled: true,
          fecMode: 'light',
          fecRecoveredPackets: 12,
          fastInputActive: true,
          tailscaleDetected: true,
          tailscalePeerPath: 'direct',
          tailscaleZeroServer: true,
          tailscalePolicy: 'auto',
          attempts: const [
            VibePunchAttempt(
              stage: 'stage1',
              layer: 'L0_LAN',
              status: 'failed',
              durationMs: 12,
              reasonCode: 'no_lan_match',
              tsMs: 1000,
            ),
            VibePunchAttempt(
              stage: 'stage2',
              layer: 'L3_UDP',
              status: 'succeeded',
              durationMs: 48,
              reasonCode: 'ok',
              tsMs: 1060,
            ),
          ],
        );

        bool manualRetried = false;
        bool probedBackup = false;
        bool? forceRelaySet;
        String? copiedReport;

        await tester.pumpWidget(
          _wrapTestApp(
            VibeIosDiagnosticsSheet(
              snapshot: snapshot,
              qualityMonitorModel: quality,
              currentlyDirect: true,
              isNativeMetalActive: true,
              isGpuTextureActive: true,
              onClose: () {},
              onManualRetry: () async => manualRetried = true,
              onProbeBackupRelay: ({bool force = false}) async =>
                  probedBackup = true,
              onToggleTempForceRelay: (v) async => forceRelaySet = v,
              onCopyReport: (r) async => copiedReport = r,
            ),
            brightness: Brightness.dark,
          ),
        );

        expect(find.byKey(VibeIosDiagnosticsSheet.sheetKey), findsOneWidget);
        expect(
          find.byKey(VibeIosDiagnosticsSheet.qosAlertStripKey),
          findsOneWidget,
        );
        expect(
          find.text('Metal · NV12 · Display P3'),
          findsOneWidget,
        );
        expect(
          find.byKey(VibeIosDiagnosticsSheet.tailscaleSectionKey),
          findsOneWidget,
        );
        expect(
          find.byKey(VibeIosDiagnosticsSheet.topologyCardKey),
          findsOneWidget,
        );
        expect(
          find.byKey(VibeIosDiagnosticsSheet.pathComparisonCardKey),
          findsOneWidget,
        );
        expect(
          find.byKey(VibeIosDiagnosticsSheet.attemptsListKey),
          findsOneWidget,
        );
        expect(find.text('L0_LAN'), findsOneWidget);
        expect(find.text('L3_UDP'), findsOneWidget);
        expect(
          find.byKey(VibeIosDiagnosticsSheet.fastInputPillKey),
          findsOneWidget,
        );

        await tester.ensureVisible(
          find.byKey(VibeIosDiagnosticsSheet.probeBackupRelayButtonKey),
        );
        await tester.tap(
          find.byKey(VibeIosDiagnosticsSheet.probeBackupRelayButtonKey),
        );
        expect(probedBackup, isTrue);

        await tester.ensureVisible(
          find.byKey(VibeIosDiagnosticsSheet.retryButtonKey),
        );
        await tester.tap(find.byKey(VibeIosDiagnosticsSheet.retryButtonKey));
        expect(manualRetried, isTrue);

        await tester.ensureVisible(
          find.byKey(VibeIosDiagnosticsSheet.tempForceRelaySwitchKey),
        );
        await tester.tap(
          find.byKey(VibeIosDiagnosticsSheet.tempForceRelaySwitchKey),
        );
        expect(forceRelaySet, isTrue);

        await tester.ensureVisible(
          find.byKey(VibeIosDiagnosticsSheet.copyReportButtonKey),
        );
        await tester.tap(
          find.byKey(VibeIosDiagnosticsSheet.copyReportButtonKey),
        );
        await tester.pump();
        expect(copiedReport, isNotNull);
        expect(copiedReport, contains('Metal · NV12 · Display P3'));
        // Verify zero unmasked IPv4 addresses appear in the copied report.
        expect(
          RegExp(r'\b\d{1,3}\.\d{1,3}\.\d{1,3}\.\d{1,3}\b')
              .hasMatch(copiedReport!),
          isFalse,
        );

        // Flush the 2s copied reset timer cleanly.
        await tester.pump(const Duration(seconds: 3));
        expect(tester.takeException(), isNull);
      },
    );
  });

  // -------------------------------------------------------------------------
  // 5. Non-Blocking Reconnect Capsule
  // -------------------------------------------------------------------------
  group('VibeIosReconnectCapsule', () {
    testWidgets(
      'renders countdown, network/wake/relay-queued states & callbacks with zero overflow',
      (tester) async {
        await _setViewport(tester, const Size(393, 852));

        bool retried = false;
        bool switchedRelay = false;
        bool closed = false;

        // Countdown state (ZH)
        VibeL10n.setTestLocale(VibeLocale.zhCn);
        await tester.pumpWidget(
          _wrapTestApp(
            VibeIosReconnectCapsule(
              state: const VibeReconnectState(
                active: true,
                isConnecting: false,
                countdownSeconds: 3,
                reasonText: 'Connection reset by peer',
              ),
              onRetryNow: () => retried = true,
              onSwitchRelay: () => switchedRelay = true,
              onClose: () => closed = true,
            ),
          ),
        );
        expect(find.text(VibeL10n.zhCn.reconnectCountdown(3)), findsOneWidget);
        await tester.tap(find.byKey(VibeIosReconnectCapsule.retryButtonKey));
        expect(retried, isTrue);
        await tester.tap(find.byKey(VibeIosReconnectCapsule.relayButtonKey));
        expect(switchedRelay, isTrue);
        await tester.tap(find.byKey(VibeIosReconnectCapsule.closeButtonKey));
        expect(closed, isTrue);
        expect(tester.takeException(), isNull);

        // Network recovering state (EN)
        VibeL10n.setTestLocale(VibeLocale.en);
        await tester.pumpWidget(
          _wrapTestApp(
            VibeIosReconnectCapsule(
              state: const VibeReconnectState(
                active: true,
                isConnecting: true,
                triggerReason: 'network',
              ),
              onRetryNow: () {},
              onSwitchRelay: () {},
              onClose: () {},
            ),
            brightness: Brightness.dark,
          ),
        );
        expect(find.text(VibeL10n.en.reconnectNetworkRecovering), findsOneWidget);
        expect(find.byKey(VibeIosReconnectCapsule.retryButtonKey), findsNothing);
        expect(tester.takeException(), isNull);

        // Wake recovering state (ZH)
        VibeL10n.setTestLocale(VibeLocale.zhCn);
        await tester.pumpWidget(
          _wrapTestApp(
            VibeIosReconnectCapsule(
              state: const VibeReconnectState(
                active: true,
                isConnecting: true,
                triggerReason: 'wake',
              ),
              onRetryNow: () {},
              onSwitchRelay: () {},
              onClose: () {},
            ),
          ),
        );
        expect(find.text(VibeL10n.zhCn.reconnectWakeRecovering), findsOneWidget);
        expect(tester.takeException(), isNull);

        // Relay switch queued state (EN)
        VibeL10n.setTestLocale(VibeLocale.en);
        await tester.pumpWidget(
          _wrapTestApp(
            VibeIosReconnectCapsule(
              state: const VibeReconnectState(
                active: true,
                isConnecting: true,
                pendingRelaySwitch: true,
              ),
              onRetryNow: () {},
              onSwitchRelay: () {},
              onClose: () {},
            ),
          ),
        );
        expect(find.text(VibeL10n.en.reconnectRelayQueued), findsOneWidget);
        expect(find.byKey(VibeIosReconnectCapsule.relayButtonKey), findsNothing);
        expect(tester.takeException(), isNull);
      },
    );
  });

  // -------------------------------------------------------------------------
  // 6. Upstream Clipboard Preflight & Disabled UI Gate (P2-2)
  // -------------------------------------------------------------------------
  group('iOS upstream clipboard preflight', () {
    test('rejects disabled sync, view-only, denied permissions, and oversized payloads', () {
      expect(
        canSendVibeIosUpstreamClipboard(
          clipboardSyncEnabled: false,
          viewOnly: false,
          clipboardPermissionAllowed: true,
          keyboardPermissionAllowed: true,
        ),
        isFalse,
      );
      expect(
        canSendVibeIosUpstreamClipboard(
          clipboardSyncEnabled: true,
          viewOnly: true,
          clipboardPermissionAllowed: true,
          keyboardPermissionAllowed: true,
        ),
        isFalse,
      );
      expect(
        canSendVibeIosUpstreamClipboard(
          clipboardSyncEnabled: true,
          viewOnly: false,
          clipboardPermissionAllowed: false,
          keyboardPermissionAllowed: true,
        ),
        isFalse,
      );
      expect(
        canSendVibeIosUpstreamClipboard(
          clipboardSyncEnabled: true,
          viewOnly: false,
          clipboardPermissionAllowed: true,
          keyboardPermissionAllowed: false,
        ),
        isFalse,
      );
      expect(
        validateVibeIosClipboardPayload(
          clipboardSyncEnabled: false,
          viewOnly: false,
          clipboardPermissionAllowed: true,
          keyboardPermissionAllowed: true,
          payload: const {'format': 'text', 'text': 'hello'},
        ),
        VibeIosClipboardPreflightStatus.disabledOrDenied,
      );
      expect(
        validateVibeIosClipboardPayload(
          clipboardSyncEnabled: true,
          viewOnly: false,
          clipboardPermissionAllowed: true,
          keyboardPermissionAllowed: true,
          payload: null,
        ),
        VibeIosClipboardPreflightStatus.empty,
      );
      expect(
        validateVibeIosClipboardPayload(
          clipboardSyncEnabled: true,
          viewOnly: false,
          clipboardPermissionAllowed: true,
          keyboardPermissionAllowed: true,
          payload: {'format': 'text', 'text': 'a' * (kVibeIosClipboardMaxTextBytes + 1)},
        ),
        VibeIosClipboardPreflightStatus.tooLarge,
      );
      // 16 MiB + 4 chars base64 exceeds both base64 and 12 MiB decoded PNG limits.
      expect(
        validateVibeIosClipboardPayload(
          clipboardSyncEnabled: true,
          viewOnly: false,
          clipboardPermissionAllowed: true,
          keyboardPermissionAllowed: true,
          payload: {
            'format': 'png',
            'base64': 'A' * (kVibeIosClipboardMaxPngBase64Bytes + 4),
          },
        ),
        VibeIosClipboardPreflightStatus.tooLarge,
      );
      expect(
        validateVibeIosClipboardPayload(
          clipboardSyncEnabled: true,
          viewOnly: false,
          clipboardPermissionAllowed: true,
          keyboardPermissionAllowed: true,
          payload: const {'format': 'error', 'reason': 'too_large'},
        ),
        VibeIosClipboardPreflightStatus.tooLarge,
      );
      expect(
        validateVibeIosClipboardPayload(
          clipboardSyncEnabled: true,
          viewOnly: false,
          clipboardPermissionAllowed: true,
          keyboardPermissionAllowed: true,
          payload: const {'format': 'text', 'text': 'hello vibe'},
        ),
        VibeIosClipboardPreflightStatus.ok,
      );
      expect(
        validateVibeIosClipboardPayload(
          clipboardSyncEnabled: true,
          viewOnly: false,
          clipboardPermissionAllowed: true,
          keyboardPermissionAllowed: true,
          payload: const {'format': 'png', 'base64': 'iVBORw0KGgo='},
        ),
        VibeIosClipboardPreflightStatus.ok,
      );
    });

    testWidgets(
      'disables Paste to Remote button when pasteToRemoteEnabled is false',
      (tester) async {
        await _setViewport(tester, const Size(1194, 834));
        VibeL10n.setTestLocale(VibeLocale.zhCn);
        final qm = _FakeFFI().qualityMonitorModel;
        bool pasted = false;

        await tester.pumpWidget(
          _wrapTestApp(
            VibeIosControlCenterSheet(
              onClose: () {},
              qualityMonitorModel: qm,
              touchMode: VibeIosTouchMode.trackpad,
              onSelectTouchMode: (_) {},
              autoHiDpiEnabled: true,
              onToggleAutoHiDpi: (_) {},
              currentResolutionLabel: '1440×900',
              quickResolutions: const [],
              bestFitResolution: null,
              originalResolution: null,
              onSelectResolution: (_) {},
              onRestoreOriginalResolution: null,
              onTapPip: () {},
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
              isRetinaSupported: false,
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
              clipboardSyncEnabled: false,
              onToggleClipboardSync: (_) {},
              onPasteToRemote: () => pasted = true,
              pasteToRemoteEnabled: false,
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
          ),
        );

        final btn = find.byKey(VibeIosControlCenterSheet.pasteToRemoteButtonKey);
        await tester.ensureVisible(btn);
        await tester.tap(btn);
        expect(pasted, isFalse);
      },
    );
  });

  // -------------------------------------------------------------------------
  // 7. BlockableOverlay Reactive Subtree & SafeArea Canvas Geometry (P0-1 & P1-1)
  // -------------------------------------------------------------------------
  group('BlockableOverlay live updates & SafeArea canvas geometry', () {
    testWidgets(
      'P0-1: BlockableOverlay inner ValueListenableBuilder + Obx updates Metal hole and drawers',
      (tester) async {
        await _setViewport(tester, const Size(852, 393));
        final overlayState = BlockableOverlayState();
        final uiRevision = ValueNotifier<int>(0);
        final useNativeMetal = false.obs;
        final viewportKey = GlobalKey();
        var drawerOpen = false;
        addTearDown(uiRevision.dispose);

        await tester.pumpWidget(
          _wrapTestApp(
            BlockableOverlay(
              state: overlayState,
              underlying: ValueListenableBuilder<int>(
                valueListenable: uiRevision,
                builder: (context, _, __) => Obx(() {
                  final metal = useNativeMetal.value;
                  return Stack(
                    fit: StackFit.expand,
                    children: [
                      VibeIosCanvasSafeAreaFrame(
                        viewportKey: viewportKey,
                        useNativeMetal: metal,
                        child: const SizedBox.expand(),
                      ),
                      if (!drawerOpen)
                        VibeIosFloatingOrb(
                          onTap: () {
                            drawerOpen = true;
                            uiRevision.value++;
                          },
                        ),
                      if (drawerOpen)
                        const Center(
                          child: Text(
                            'drawer-open',
                            key: Key('test_blockable_drawer'),
                          ),
                        ),
                    ],
                  );
                }),
              ),
            ),
          ),
        );

        // Build #1: software canvas opaque & drawer closed.
        Container viewportContainer() =>
            tester.widget<Container>(find.byKey(viewportKey));
        expect(viewportContainer().color, kColorCanvas);
        expect(find.byKey(const Key('test_blockable_drawer')), findsNothing);

        // Flip RxBool -> native Metal transparent hole MUST update inside OverlayEntry.
        useNativeMetal.value = true;
        await tester.pump();
        expect(viewportContainer().color, Colors.transparent);

        // Tap orb -> uiRevision bump MUST open drawer inside OverlayEntry.
        await tester.tap(find.byKey(VibeIosFloatingOrb.orbKey));
        await tester.pump();
        expect(find.byKey(const Key('test_blockable_drawer')), findsOneWidget);
      },
    );

    testWidgets(
      'P1-1: VibeIosCanvasSafeAreaFrame aligns viewport 1:1 with CanvasModel.getSize() in landscape & portrait',
      (tester) async {
        // iPhone 15 Pro landscape: 852x393, left/right 59pt Dynamic Island insets, bottom 21pt.
        final landscapeViewportKey = GlobalKey();
        await _setViewport(tester, const Size(852, 393));
        await tester.pumpWidget(
          MediaQuery(
            data: const MediaQueryData(
              size: Size(852, 393),
              padding: EdgeInsets.only(left: 59, right: 59, bottom: 21),
            ),
            child: MaterialApp(
              theme: ThemeData.dark(useMaterial3: true).copyWith(
                extensions: const [VibeGlassTheme.dark],
              ),
              home: Scaffold(
                backgroundColor: Colors.transparent,
                body: VibeIosCanvasSafeAreaFrame(
                  viewportKey: landscapeViewportKey,
                  useNativeMetal: true,
                  child: const SizedBox.expand(),
                ),
              ),
            ),
          ),
        );

        final landBox = landscapeViewportKey.currentContext!.findRenderObject()
            as RenderBox;
        expect(landBox.localToGlobal(Offset.zero), const Offset(59, 0));
        expect(landBox.size, const Size(734, 393));
        expect(
          tester.widget<Container>(find.byKey(landscapeViewportKey)).color,
          Colors.transparent,
        );
        // Left & right opaque kColorCanvas bezels prevent white bleed outside SafeArea.
        expect(
          find.byWidgetPredicate(
            (w) => w is ColoredBox && w.color == kColorCanvas,
          ),
          findsNWidgets(2),
        );

        // iPhone 15 Pro portrait: 393x852, top 59pt notch/Dynamic Island inset, bottom 34pt.
        final portraitViewportKey = GlobalKey();
        await _setViewport(tester, const Size(393, 852));
        await tester.pumpWidget(
          MediaQuery(
            data: const MediaQueryData(
              size: Size(393, 852),
              padding: EdgeInsets.only(top: 59, bottom: 34),
            ),
            child: MaterialApp(
              theme: ThemeData.dark(useMaterial3: true).copyWith(
                extensions: const [VibeGlassTheme.dark],
              ),
              home: Scaffold(
                backgroundColor: Colors.transparent,
                body: VibeIosCanvasSafeAreaFrame(
                  viewportKey: portraitViewportKey,
                  useNativeMetal: true,
                  child: const SizedBox.expand(),
                ),
              ),
            ),
          ),
        );

        final portBox = portraitViewportKey.currentContext!.findRenderObject()
            as RenderBox;
        expect(portBox.localToGlobal(Offset.zero), const Offset(0, 59));
        expect(portBox.size, const Size(393, 793));
        expect(
          find.byWidgetPredicate(
            (w) => w is ColoredBox && w.color == kColorCanvas,
          ),
          findsOneWidget,
        );
      },
    );

    testWidgets(
      'P1-1: nested terminal sub-route onClose pops only terminal and keeps remote page alive (idempotent)',
      (tester) async {
        await _setViewport(tester, const Size(852, 393));
        var remoteReturnedFromTerminal = false;
        VoidCallback? capturedClose;

        await tester.pumpWidget(
          MaterialApp(
            routes: {
              '/': (ctx) => Scaffold(
                    body: Center(
                      child: TextButton(
                        key: const Key('open_remote_btn'),
                        onPressed: () {
                          Navigator.of(ctx).push(
                            MaterialPageRoute<void>(
                              builder: (remoteCtx) => Scaffold(
                                body: Center(
                                  child: TextButton(
                                    key: const Key('open_terminal_btn'),
                                    onPressed: () async {
                                      await pushVibeIosNestedSubRoute<void>(
                                        Navigator.of(remoteCtx),
                                        (onClose) {
                                          capturedClose = onClose;
                                          return Scaffold(
                                            body: Center(
                                              child: TextButton(
                                                key: const Key(
                                                  'close_terminal_btn',
                                                ),
                                                onPressed: onClose,
                                                child: const Text('terminal'),
                                              ),
                                            ),
                                          );
                                        },
                                      );
                                      remoteReturnedFromTerminal = true;
                                    },
                                    child: const Text('remote-page'),
                                  ),
                                ),
                              ),
                            ),
                          );
                        },
                        child: const Text('home-page'),
                      ),
                    ),
                  ),
            },
          ),
        );

        // Navigate Home ("/") -> RemotePage -> TerminalPage.
        await tester.tap(find.byKey(const Key('open_remote_btn')));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('open_terminal_btn')), findsOneWidget);

        await tester.tap(find.byKey(const Key('open_terminal_btn')));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('close_terminal_btn')), findsOneWidget);
        expect(remoteReturnedFromTerminal, isFalse);

        // Close nested terminal (and trigger a duplicate close callback to verify idempotency).
        await tester.tap(find.byKey(const Key('close_terminal_btn')));
        capturedClose?.call();
        await tester.pumpAndSettle();

        // Underlying remote page MUST remain mounted and resume cleanly (never popped to "/").
        expect(remoteReturnedFromTerminal, isTrue);
        expect(find.byKey(const Key('open_terminal_btn')), findsOneWidget);
        expect(find.byKey(const Key('open_remote_btn')), findsNothing);
      },
    );

    test(
      'P1-1: TerminalConnectionManager allocates distinct UUID SessionIDs that never collide with mobile _constSessionId',
      () {
        final mobileConstSessionId =
            UuidValue('00000000-0000-0000-0000-000000000000');
        final idA = TerminalConnectionManager.allocateTerminalSessionId();
        final idB = TerminalConnectionManager.allocateTerminalSessionId();
        expect(idA, isNot(equals(mobileConstSessionId)));
        expect(idB, isNot(equals(mobileConstSessionId)));
        expect(idA, isNot(equals(idB)));
        expect(idA.uuid.length, 36);
      },
    );
  });
}
