import 'package:flutter/material.dart';
import 'package:flutter_hbb/common/vibe_display_utils.dart';
import 'package:flutter_hbb/common/vibe_glass/vibe_glass_theme.dart';
import 'package:flutter_hbb/common/vibe_l10n/vibe_l10n.dart';
import 'package:flutter_hbb/common/vibe_p2p_diagnostics.dart';
import 'package:flutter_hbb/common/vibe_quality.dart';
import 'package:flutter_hbb/consts.dart';
import 'package:flutter_hbb/mobile/widgets/vibe_ios_action_sheet.dart';
import 'package:flutter_hbb/mobile/widgets/vibe_ios_diagnostics_sheet.dart';
import 'package:flutter_hbb/mobile/widgets/vibe_ios_prompt_bar.dart';
import 'package:flutter_hbb/mobile/widgets/vibe_ios_touch_controller.dart';
import 'package:flutter_hbb/models/model.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:uuid/uuid.dart';

final _testSessionId = UuidValue('00000000-0000-4000-8000-0000000000c3');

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
  String fps = '{"0":60}',
  int speedBps = 2500000,
  int rxBytes = 10485760,
}) {
  final fakeFfi = _FakeFFI();
  if (direct != null) {
    fakeFfi.ffiModel.setConnectionType('128490317', true, direct, streamType);
  }
  final model = fakeFfi.qualityMonitorModel;
  model.setShow(true);
  model.updateQualityStatus({
    'fps': fps,
    'speed_bps': '$speedBps',
    if (delayMs != null) 'delay': '$delayMs',
    'rx_bytes_total': '$rxBytes',
    'tx_bytes_total': '0',
  });
  return model;
}

Future<void> _setViewport(WidgetTester tester, Size size) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(() {
    tester.view.resetPhysicalSize();
    tester.view.resetDevicePixelRatio();
  });
}

Widget _wrapLightHost(
  Widget child, {
  required Size size,
  EdgeInsets padding = EdgeInsets.zero,
  EdgeInsets viewInsets = EdgeInsets.zero,
}) {
  return MaterialApp(
    theme: ThemeData(
      brightness: Brightness.light,
      extensions: const [VibeGlassTheme.light],
    ),
    home: MediaQuery(
      data: MediaQueryData(
        size: size,
        padding: padding,
        viewInsets: viewInsets,
      ),
      child: Scaffold(body: child),
    ),
  );
}

void _expectMinTouchTarget(WidgetTester tester, Key key, {String? reason}) {
  final finder = find.byKey(key);
  expect(finder, findsOneWidget, reason: reason ?? 'Expected $key to exist');
  final size = tester.getSize(finder);
  expect(
    size.width,
    greaterThanOrEqualTo(44.0),
    reason: '${reason ?? key}: width ${size.width} < 44',
  );
  expect(
    size.height,
    greaterThanOrEqualTo(44.0),
    reason: '${reason ?? key}: height ${size.height} < 44',
  );
}

VibeIosActionSheet _buildSheet({
  required QualityMonitorModel qualityMonitorModel,
  VoidCallback? onClose,
  VoidCallback? onExitRemote,
  VibeIosOrientationLock orientationLock = VibeIosOrientationLock.auto,
  VoidCallback? onCycleOrientationLock,
  bool remoteMuted = false,
  ValueChanged<bool>? onToggleRemoteMuted,
  bool viewOnly = false,
  VoidCallback? onToggleViewOnly,
  bool pipSupported = true,
  bool pipActive = false,
  VoidCallback? onTapPip,
  bool shortcutStripPinned = false,
  VoidCallback? onToggleShortcutStripPinned,
  VoidCallback? onTapShowDesktop,
  bool canCreateVirtualDisplay = true,
  VoidCallback? onOpenVirtualDisplay,
  VibeIosTouchMode touchMode = VibeIosTouchMode.trackpad,
  ValueChanged<VibeIosTouchMode>? onSelectTouchMode,
  bool showMouseButtons = true,
  ValueChanged<bool>? onToggleShowMouseButtons,
  double pointerSensitivity = 1.0,
  ValueChanged<double>? onPointerSensitivityChanged,
  VibeQualityPreset qualityPreset = VibeQualityPreset.balanced,
  ValueChanged<VibeQualityPreset>? onSelectQualityPreset,
  int maxBitrateMbps = 15,
  ValueChanged<int>? onBitrateChanged,
  VibeTargetFps targetFps = VibeTargetFps.fps60,
  ValueChanged<VibeTargetFps>? onSelectTargetFps,
  bool isRetinaSupported = true,
  VibeRetinaCaptureMode retinaCaptureMode = VibeRetinaCaptureMode.auto,
  ValueChanged<VibeRetinaCaptureMode>? onSelectRetinaCaptureMode,
  int currentDisplayNumber = 1,
  String currentResolutionLabel = '2560×1440',
  List<VibeIosActionDisplayItem> displays = const [
    VibeIosActionDisplayItem(
      index: 0,
      label: 'Screen 1 · Main',
      resolutionLabel: '2560×1440',
      isPrimary: true,
      isSelected: true,
    ),
    VibeIosActionDisplayItem(
      index: 1,
      label: 'Screen 2',
      resolutionLabel: '1920×1080',
      isVirtual: true,
      isSelected: false,
    ),
  ],
  ValueChanged<int>? onSelectDisplay,
  List<VibeVirtualDisplayPreset> virtualDisplayPresets = const [
    VibeVirtualDisplayPreset(width: 1280, height: 800, isMatchLocal: true),
    VibeVirtualDisplayPreset(width: 1920, height: 1080),
  ],
  List<VibeMacosVirtualDisplayInfo> virtualDisplays = const [
    VibeMacosVirtualDisplayInfo(
      slot: 1,
      displayId: 101,
      name: 'VibeRemote Virtual 1',
      width: 1920,
      height: 1080,
      hidpi: true,
      headless: false,
    ),
    VibeMacosVirtualDisplayInfo(
      slot: 2,
      displayId: 102,
      name: 'VibeRemote Virtual 2',
      width: 1440,
      height: 900,
      hidpi: true,
      headless: false,
    ),
  ],
  int virtualDisplayMaxCount = 3,
  ValueChanged<VibeVirtualDisplayPreset>? onCreateVirtualDisplay,
  ValueChanged<int>? onRemoveVirtualDisplaySlot,
  VoidCallback? onRemoveAllVirtualDisplays,
  String viewStyle = kRemoteViewStyleAdaptive,
  ValueChanged<String>? onSelectViewStyle,
  VoidCallback? onResetZoom,
  List<Resolution> quickResolutions = const [],
  Resolution? originalResolution,
  ValueChanged<Resolution>? onSelectResolution,
  VoidCallback? onRestoreOriginalResolution,
  bool clipboardSyncEnabled = true,
  ValueChanged<bool>? onToggleClipboardSync,
  bool autoClipboardSyncEnabled = true,
  ValueChanged<bool>? onToggleAutoClipboardSync,
  VoidCallback? onPasteToRemote,
  VoidCallback? onSyncClipboardOnly,
  VoidCallback? onOpenAppSettings,
  bool pasteToRemoteEnabled = true,
  VibeIosExternalPeripheralState externalPeripherals =
      VibeIosExternalPeripheralState.none,
  bool naturalScroll = true,
  ValueChanged<bool>? onToggleNaturalScroll,
  bool privacyModeActive = false,
  bool privacyModeAvailable = true,
  ValueChanged<bool>? onTogglePrivacyMode,
  bool lockAfterDisconnect = false,
  ValueChanged<bool>? onToggleLockAfterDisconnect,
  VoidCallback? onLockScreenNow,
  VoidCallback? onOpenPortForward,
  VoidCallback? onOpenFileTransfer,
  VoidCallback? onOpenTerminal,
  VoidCallback? onOpenShortcutManager,
  VoidCallback? onOpenLongPromptDrawer,
  VoidCallback? onOpenDiagnostics,
  bool pipAutoStart = false,
  ValueChanged<bool>? onTogglePipAutoStart,
  bool showSignalBadge = true,
  ValueChanged<bool>? onToggleShowSignalBadge,
  bool shortcutStripInKb = true,
  ValueChanged<bool>? onToggleShortcutStripInKb,
  VibeIosActionSubpage initialSubpage = VibeIosActionSubpage.root,
  GlobalKey? panelKey,
}) {
  return VibeIosActionSheet(
    onClose: onClose ?? () {},
    qualityMonitorModel: qualityMonitorModel,
    onExitRemote: onExitRemote ?? () {},
    orientationLock: orientationLock,
    onCycleOrientationLock: onCycleOrientationLock ?? () {},
    remoteMuted: remoteMuted,
    onToggleRemoteMuted: onToggleRemoteMuted ?? (_) {},
    viewOnly: viewOnly,
    onToggleViewOnly: onToggleViewOnly ?? () {},
    pipSupported: pipSupported,
    pipActive: pipActive,
    onTapPip: onTapPip ?? () {},
    shortcutStripPinned: shortcutStripPinned,
    onToggleShortcutStripPinned: onToggleShortcutStripPinned ?? () {},
    onTapShowDesktop: onTapShowDesktop ?? () {},
    canCreateVirtualDisplay: canCreateVirtualDisplay,
    onOpenVirtualDisplay: onOpenVirtualDisplay,
    touchMode: touchMode,
    onSelectTouchMode: onSelectTouchMode ?? (_) {},
    showMouseButtons: showMouseButtons,
    onToggleShowMouseButtons: onToggleShowMouseButtons ?? (_) {},
    pointerSensitivity: pointerSensitivity,
    onPointerSensitivityChanged: onPointerSensitivityChanged ?? (_) {},
    qualityPreset: qualityPreset,
    onSelectQualityPreset: onSelectQualityPreset ?? (_) {},
    maxBitrateMbps: maxBitrateMbps,
    onBitrateChanged: onBitrateChanged ?? (_) {},
    targetFps: targetFps,
    onSelectTargetFps: onSelectTargetFps ?? (_) {},
    isRetinaSupported: isRetinaSupported,
    retinaCaptureMode: retinaCaptureMode,
    onSelectRetinaCaptureMode: onSelectRetinaCaptureMode ?? (_) {},
    currentDisplayNumber: currentDisplayNumber,
    currentResolutionLabel: currentResolutionLabel,
    displays: displays,
    onSelectDisplay: onSelectDisplay,
    virtualDisplayPresets: virtualDisplayPresets,
    virtualDisplays: virtualDisplays,
    virtualDisplayMaxCount: virtualDisplayMaxCount,
    onCreateVirtualDisplay: onCreateVirtualDisplay,
    onRemoveVirtualDisplaySlot: onRemoveVirtualDisplaySlot,
    onRemoveAllVirtualDisplays: onRemoveAllVirtualDisplays,
    viewStyle: viewStyle,
    onSelectViewStyle: onSelectViewStyle,
    onResetZoom: onResetZoom,
    quickResolutions: quickResolutions,
    originalResolution: originalResolution,
    onSelectResolution: onSelectResolution,
    onRestoreOriginalResolution: onRestoreOriginalResolution,
    clipboardSyncEnabled: clipboardSyncEnabled,
    onToggleClipboardSync: onToggleClipboardSync ?? (_) {},
    autoClipboardSyncEnabled: autoClipboardSyncEnabled,
    onToggleAutoClipboardSync: onToggleAutoClipboardSync ?? (_) {},
    onPasteToRemote: onPasteToRemote ?? () {},
    onSyncClipboardOnly: onSyncClipboardOnly ?? () {},
    onOpenAppSettings: onOpenAppSettings ?? () {},
    pasteToRemoteEnabled: pasteToRemoteEnabled,
    externalPeripherals: externalPeripherals,
    naturalScroll: naturalScroll,
    onToggleNaturalScroll: onToggleNaturalScroll ?? (_) {},
    privacyModeActive: privacyModeActive,
    privacyModeAvailable: privacyModeAvailable,
    onTogglePrivacyMode: onTogglePrivacyMode ?? (_) {},
    lockAfterDisconnect: lockAfterDisconnect,
    onToggleLockAfterDisconnect: onToggleLockAfterDisconnect ?? (_) {},
    onLockScreenNow: onLockScreenNow ?? () {},
    onOpenPortForward: onOpenPortForward ?? () {},
    onOpenFileTransfer: onOpenFileTransfer ?? () {},
    onOpenTerminal: onOpenTerminal ?? () {},
    onOpenShortcutManager: onOpenShortcutManager ?? () {},
    onOpenLongPromptDrawer: onOpenLongPromptDrawer ?? () {},
    onOpenDiagnostics: onOpenDiagnostics ?? () {},
    pipAutoStart: pipAutoStart,
    onTogglePipAutoStart: onTogglePipAutoStart,
    showSignalBadge: showSignalBadge,
    onToggleShowSignalBadge: onToggleShowSignalBadge ?? (_) {},
    shortcutStripInKb: shortcutStripInKb,
    onToggleShortcutStripInKb: onToggleShortcutStripInKb ?? (_) {},
    initialSubpage: initialSubpage,
    panelKey: panelKey,
  );
}

void main() {
  tearDown(() {
    VibeL10n.setTestLocale(null);
  });

  // -------------------------------------------------------------------------
  // 1. Root panel: darkroom isolation, status banner, quick tiles, touch mode,
  //    zero game clutter
  // -------------------------------------------------------------------------
  group('VibeIosActionSheet root panel', () {
    testWidgets(
        'enforces darkroom under Light ThemeData, privacy banner navigates to security, and zero game clutter',
        (tester) async {
      VibeL10n.setTestLocale(VibeLocale.zhCn);
      await _setViewport(tester, const Size(393, 852));

      final quality = _makeQualityMonitor(direct: true, delayMs: 18);
      await tester.pumpWidget(
        _wrapLightHost(
          _buildSheet(
            qualityMonitorModel: quality,
            privacyModeActive: false,
            privacyModeAvailable: true,
          ),
          size: const Size(393, 852),
        ),
      );
      await tester.pumpAndSettle();

      final sheetFinder = find.byKey(VibeIosActionSheet.sheetKey);
      expect(sheetFinder, findsOneWidget);
      final sheetCtx = tester.element(sheetFinder);
      expect(Theme.of(sheetCtx).brightness, Brightness.dark);

      final sheetContainer = tester.widget<Container>(sheetFinder);
      final deco = sheetContainer.decoration! as BoxDecoration;
      expect(deco.color, VibeIosActionSheet.kSurfaceColor);

      // Height bounded by <= 56% of 852pt in portrait.
      final sheetSize = tester.getSize(sheetFinder);
      expect(sheetSize.height, lessThanOrEqualTo(852 * 0.56 + 1.0));

      // Zero game key-mapping / gamepad clutter.
      expect(find.textContaining('按键映射'), findsNothing);
      expect(find.textContaining('游戏手柄'), findsNothing);
      expect(find.textContaining('Key Mapping'), findsNothing);
      expect(find.textContaining('Gamepad'), findsNothing);

      // Live summary in More row reflects qualityMonitorModel (`P2P 18ms`).
      expect(find.textContaining('18ms'), findsOneWidget);

      // Privacy-off amber status banner jumps directly to Security subpage.
      expect(find.byKey(VibeIosActionSheet.statusBannerKey), findsOneWidget);
      await tester.tap(find.byKey(VibeIosActionSheet.statusBannerKey));
      await tester.pumpAndSettle();
      expect(find.byKey(VibeIosActionSheet.privacySwitchKey), findsOneWidget);
      expect(find.byKey(VibeIosActionSheet.backButtonKey), findsOneWidget);

      // Back returns to root.
      await tester.tap(find.byKey(VibeIosActionSheet.backButtonKey));
      await tester.pumpAndSettle();
      expect(find.byKey(VibeIosActionSheet.tileExitKey), findsOneWidget);
    });

    testWidgets(
        'privacy-on emerald banner + external keyboard/mouse micro-badge renders cleanly',
        (tester) async {
      VibeL10n.setTestLocale(VibeLocale.zhCn);
      await _setViewport(tester, const Size(393, 852));

      final quality = _makeQualityMonitor();
      await tester.pumpWidget(
        _wrapLightHost(
          _buildSheet(
            qualityMonitorModel: quality,
            privacyModeActive: true,
            privacyModeAvailable: true,
            externalPeripherals: const VibeIosExternalPeripheralState(
              hasExternalKeyboard: true,
              hasExternalMouse: true,
            ),
          ),
          size: const Size(393, 852),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byKey(VibeIosActionSheet.statusBannerKey), findsOneWidget);
      expect(find.byKey(VibeIosActionSheet.externalBadgeKey), findsOneWidget);
      expect(
        find.text(VibeL10n.current.iosActionBannerPrivacyOn),
        findsOneWidget,
      );
    });

    testWidgets(
        'all horizontal quick tiles fire callbacks, highlight when active, and hide virtual display when unsupported',
        (tester) async {
      VibeL10n.setTestLocale(VibeLocale.en);
      await _setViewport(tester, const Size(393, 852));

      final quality = _makeQualityMonitor();
      var exitCalls = 0;
      var rotateCalls = 0;
      bool? mutedArg;
      var viewOnlyCalls = 0;
      var pipCalls = 0;
      var pinCalls = 0;
      var showDesktopCalls = 0;
      var virtualCalls = 0;

      await tester.pumpWidget(
        _wrapLightHost(
          _buildSheet(
            qualityMonitorModel: quality,
            remoteMuted: false, // sound active -> #4F7CFF
            viewOnly: true,
            pipActive: true,
            shortcutStripPinned: true,
            canCreateVirtualDisplay: true,
            onExitRemote: () => exitCalls++,
            onCycleOrientationLock: () => rotateCalls++,
            onToggleRemoteMuted: (v) => mutedArg = v,
            onToggleViewOnly: () => viewOnlyCalls++,
            onTapPip: () => pipCalls++,
            onToggleShortcutStripPinned: () => pinCalls++,
            onTapShowDesktop: () => showDesktopCalls++,
            onOpenVirtualDisplay: () => virtualCalls++,
          ),
          size: const Size(393, 852),
        ),
      );
      await tester.pumpAndSettle();

      // Verify active highlight fill (#4F7CFF) on Sound / ViewOnly / PiP / Shortcuts.
      for (final activeKey in const [
        VibeIosActionSheet.tileSoundKey,
        VibeIosActionSheet.tileViewOnlyKey,
        VibeIosActionSheet.tilePipKey,
        VibeIosActionSheet.tileShortcutStripKey,
      ]) {
        final mat = tester.widget<Material>(
          find.descendant(
            of: find.byKey(activeKey),
            matching: find.byType(Material),
          ),
        );
        expect(mat.color, VibeIosActionSheet.kAccentColor);
      }

      // Tap all 8 tiles (scrolling horizontally as needed).
      for (final key in const [
        VibeIosActionSheet.tileExitKey,
        VibeIosActionSheet.tileRotateKey,
        VibeIosActionSheet.tileSoundKey,
        VibeIosActionSheet.tileViewOnlyKey,
        VibeIosActionSheet.tilePipKey,
        VibeIosActionSheet.tileShortcutStripKey,
        VibeIosActionSheet.tileShowDesktopKey,
        VibeIosActionSheet.tileVirtualDisplayKey,
      ]) {
        await tester.ensureVisible(find.byKey(key));
        _expectMinTouchTarget(tester, key);
        await tester.tap(find.byKey(key));
        await tester.pump();
      }

      expect(exitCalls, 1);
      expect(rotateCalls, 1);
      expect(mutedArg, isTrue);
      expect(viewOnlyCalls, 1);
      expect(pipCalls, 1);
      expect(pinCalls, 1);
      expect(showDesktopCalls, 1);
      expect(virtualCalls, 1);

      // When canCreateVirtualDisplay is false, Virtual tile is hidden.
      await tester.pumpWidget(
        _wrapLightHost(
          _buildSheet(
            qualityMonitorModel: quality,
            canCreateVirtualDisplay: false,
          ),
          size: const Size(393, 852),
        ),
      );
      await tester.pumpAndSettle();
      expect(
        find.byKey(VibeIosActionSheet.tileVirtualDisplayKey),
        findsNothing,
      );
    });

    testWidgets(
        'touch mode segment toggles direct/pointer and shows mouse buttons + sensitivity only in pointer mode',
        (tester) async {
      VibeL10n.setTestLocale(VibeLocale.zhCn);
      await _setViewport(tester, const Size(393, 852));

      final quality = _makeQualityMonitor();
      var mode = VibeIosTouchMode.trackpad;
      var showButtons = true;
      double sensitivity = 1.0;

      await tester.pumpWidget(
        _wrapLightHost(
          StatefulBuilder(
            builder: (ctx, setState) => _buildSheet(
              qualityMonitorModel: quality,
              touchMode: mode,
              onSelectTouchMode: (m) => setState(() => mode = m),
              showMouseButtons: showButtons,
              onToggleShowMouseButtons: (v) => setState(() => showButtons = v),
              pointerSensitivity: sensitivity,
              onPointerSensitivityChanged: (v) =>
                  setState(() => sensitivity = v),
            ),
          ),
          size: const Size(393, 852),
        ),
      );
      await tester.pumpAndSettle();

      expect(
        find.byKey(VibeIosActionSheet.showMouseButtonsSwitchKey),
        findsOneWidget,
      );
      expect(
        find.byKey(VibeIosActionSheet.pointerSensitivitySliderKey),
        findsOneWidget,
      );

      // Toggle mouse buttons switch.
      await tester.tap(
        find.byKey(VibeIosActionSheet.showMouseButtonsSwitchKey),
      );
      await tester.pump();
      expect(showButtons, isFalse);

      // Switch to Direct Touch -> hides floating mouse buttons & sensitivity card.
      await tester.tap(find.byKey(VibeIosActionSheet.touchDirectKey));
      await tester.pumpAndSettle();
      expect(mode, VibeIosTouchMode.direct);
      expect(
        find.byKey(VibeIosActionSheet.showMouseButtonsSwitchKey),
        findsNothing,
      );
      expect(
        find.byKey(VibeIosActionSheet.pointerSensitivitySliderKey),
        findsNothing,
      );

      // Switch back to Pointer -> restores both controls.
      await tester.tap(find.byKey(VibeIosActionSheet.touchPointerKey));
      await tester.pumpAndSettle();
      expect(mode, VibeIosTouchMode.trackpad);
      expect(
        find.byKey(VibeIosActionSheet.showMouseButtonsSwitchKey),
        findsOneWidget,
      );
    });
  });

  // -------------------------------------------------------------------------
  // 2. All 6 Category Subpages Navigation & Callbacks
  // -------------------------------------------------------------------------
  group('VibeIosActionSheet 6 subpages', () {
    testWidgets('Quality subpage controls & < Back navigation', (tester) async {
      VibeL10n.setTestLocale(VibeLocale.zhCn);
      await _setViewport(tester, const Size(393, 852));

      final quality = _makeQualityMonitor();
      VibeQualityPreset? pickedPreset;
      VibeTargetFps? pickedFps;

      await tester.pumpWidget(
        _wrapLightHost(
          _buildSheet(
            qualityMonitorModel: quality,
            onSelectQualityPreset: (p) => pickedPreset = p,
            onSelectTargetFps: (f) => pickedFps = f,
          ),
          size: const Size(393, 852),
        ),
      );
      await tester.pumpAndSettle();

      await tester.ensureVisible(find.byKey(VibeIosActionSheet.groupQualityKey));
      await tester.tap(find.byKey(VibeIosActionSheet.groupQualityKey));
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(VibeIosActionSheet.presetCodeClarityKey));
      await tester.pump();
      expect(pickedPreset, VibeQualityPreset.codeClarity);

      await tester.ensureVisible(find.byKey(VibeIosActionSheet.fps120Key));
      await tester.tap(find.byKey(VibeIosActionSheet.fps120Key));
      await tester.pump();
      expect(pickedFps, VibeTargetFps.fps120);

      expect(find.byKey(VibeIosActionSheet.retinaSectionKey), findsOneWidget);
      // Production iOS UI hides developer GPU/Metal escape switches.
      expect(find.textContaining('VideoToolbox'), findsNothing);
      expect(find.textContaining('RGBA'), findsNothing);

      await tester.tap(find.byKey(VibeIosActionSheet.backButtonKey));
      await tester.pumpAndSettle();
      expect(find.byKey(VibeIosActionSheet.groupQualityKey), findsOneWidget);
    });

    testWidgets(
        'Display subpage shows read-only native resolution, virtual displays, local scale, and collapsed advanced resolution',
        (tester) async {
      VibeL10n.setTestLocale(VibeLocale.zhCn);
      await _setViewport(tester, const Size(393, 852));

      final quality = _makeQualityMonitor();
      int? selectedDisplay;
      VibeVirtualDisplayPreset? createdPreset;
      int? removedSlot;
      var removedAll = 0;
      String? pickedViewStyle;
      var resetZoomCalls = 0;
      Resolution? pickedRes;
      var restoreResCalls = 0;

      await tester.pumpWidget(
        _wrapLightHost(
          _buildSheet(
            qualityMonitorModel: quality,
            currentResolutionLabel: '1920×1080',
            quickResolutions: [
              Resolution(1440, 900),
              Resolution(1920, 1080),
            ],
            originalResolution: Resolution(2560, 1440),
            onSelectDisplay: (idx) => selectedDisplay = idx,
            onCreateVirtualDisplay: (p) => createdPreset = p,
            onRemoveVirtualDisplaySlot: (s) => removedSlot = s,
            onRemoveAllVirtualDisplays: () => removedAll++,
            onSelectViewStyle: (s) => pickedViewStyle = s,
            onResetZoom: () => resetZoomCalls++,
            onSelectResolution: (r) => pickedRes = r,
            onRestoreOriginalResolution: () => restoreResCalls++,
          ),
          size: const Size(393, 852),
        ),
      );
      await tester.pumpAndSettle();

      await tester.ensureVisible(find.byKey(VibeIosActionSheet.groupDisplayKey));
      await tester.tap(find.byKey(VibeIosActionSheet.groupDisplayKey));
      await tester.pumpAndSettle();

      // Read-only native resolution declaration card is present.
      expect(
        find.byKey(VibeIosActionSheet.nativeResolutionCardKey),
        findsOneWidget,
      );
      expect(
        find.text(VibeL10n.current.iosActionDisplayNativeTitle),
        findsOneWidget,
      );

      // Multi-display item selection.
      await tester.ensureVisible(
        find.byKey(VibeIosActionSheet.displayItemKey(1)),
      );
      await tester.tap(find.byKey(VibeIosActionSheet.displayItemKey(1)));
      await tester.pump();
      expect(selectedDisplay, 1);

      // Virtual display create, remove single, remove all.
      await tester.ensureVisible(
        find.byKey(VibeIosActionSheet.virtualPresetKey(1280, 800)),
      );
      await tester.tap(
        find.byKey(VibeIosActionSheet.virtualPresetKey(1280, 800)),
      );
      await tester.pump();
      expect(createdPreset?.width, 1280);

      await tester.ensureVisible(
        find.byKey(VibeIosActionSheet.virtualRemoveSlotKey(1)),
      );
      await tester.tap(find.byKey(VibeIosActionSheet.virtualRemoveSlotKey(1)));
      await tester.pump();
      expect(removedSlot, 1);

      await tester.ensureVisible(
        find.byKey(VibeIosActionSheet.virtualRemoveAllKey),
      );
      await tester.tap(find.byKey(VibeIosActionSheet.virtualRemoveAllKey));
      await tester.pump();
      expect(removedAll, 1);

      // Local view scale & reset zoom.
      await tester.ensureVisible(
        find.byKey(VibeIosActionSheet.viewStyleOriginalKey),
      );
      await tester.tap(find.byKey(VibeIosActionSheet.viewStyleOriginalKey));
      await tester.pump();
      expect(pickedViewStyle, kRemoteViewStyleOriginal);

      await tester.ensureVisible(
        find.byKey(VibeIosActionSheet.resetZoomButtonKey),
      );
      await tester.tap(find.byKey(VibeIosActionSheet.resetZoomButtonKey));
      await tester.pump();
      expect(resetZoomCalls, 1);

      // Collapsible advanced manual resolution is collapsed by default!
      expect(
        find.byKey(VibeIosActionSheet.advancedResolutionBodyKey),
        findsNothing,
      );
      expect(
        find.byKey(VibeIosActionSheet.quickResolutionKey(1440, 900)),
        findsNothing,
      );

      // Expanding reveals manual resolution chips and restore button.
      await tester.ensureVisible(
        find.byKey(VibeIosActionSheet.advancedResolutionToggleKey),
      );
      await tester.tap(
        find.byKey(VibeIosActionSheet.advancedResolutionToggleKey),
      );
      await tester.pumpAndSettle();

      expect(
        find.byKey(VibeIosActionSheet.advancedResolutionBodyKey),
        findsOneWidget,
      );
      await tester.ensureVisible(
        find.byKey(VibeIosActionSheet.quickResolutionKey(1440, 900)),
      );
      await tester.tap(
        find.byKey(VibeIosActionSheet.quickResolutionKey(1440, 900)),
      );
      await tester.pump();
      expect(pickedRes?.width, 1440);

      await tester.ensureVisible(
        find.byKey(VibeIosActionSheet.restoreResolutionButtonKey),
      );
      await tester.tap(
        find.byKey(VibeIosActionSheet.restoreResolutionButtonKey),
      );
      await tester.pump();
      expect(restoreResCalls, 1);
    });

    testWidgets('Peripherals, Security, Tools & More subpages fire callbacks',
        (tester) async {
      VibeL10n.setTestLocale(VibeLocale.en);
      await _setViewport(tester, const Size(393, 852));

      final quality = _makeQualityMonitor();
      bool? clipToggled;
      var pasteCalls = 0;
      bool? naturalScrollArg;
      bool? privacyArg;
      bool? muteArg;
      bool? lockAfterArg;
      var lockNowCalls = 0;
      var pfCalls = 0;
      var ftCalls = 0;
      var termCalls = 0;
      var shortcutCalls = 0;
      var promptCalls = 0;
      var diagCalls = 0;
      bool? pipAutoArg;
      bool? signalBadgeArg;
      bool? stripInKbArg;
      var stripPinnedCalls = 0;

      await tester.pumpWidget(
        _wrapLightHost(
          _buildSheet(
            qualityMonitorModel: quality,
            onToggleClipboardSync: (v) => clipToggled = v,
            onPasteToRemote: () => pasteCalls++,
            onToggleNaturalScroll: (v) => naturalScrollArg = v,
            onTogglePrivacyMode: (v) => privacyArg = v,
            onToggleRemoteMuted: (v) => muteArg = v,
            onToggleLockAfterDisconnect: (v) => lockAfterArg = v,
            onLockScreenNow: () => lockNowCalls++,
            onOpenPortForward: () => pfCalls++,
            onOpenFileTransfer: () => ftCalls++,
            onOpenTerminal: () => termCalls++,
            onOpenShortcutManager: () => shortcutCalls++,
            onOpenLongPromptDrawer: () => promptCalls++,
            onOpenDiagnostics: () => diagCalls++,
            onTogglePipAutoStart: (v) => pipAutoArg = v,
            onToggleShowSignalBadge: (v) => signalBadgeArg = v,
            onToggleShortcutStripInKb: (v) => stripInKbArg = v,
            onToggleShortcutStripPinned: () => stripPinnedCalls++,
          ),
          size: const Size(393, 852),
        ),
      );
      await tester.pumpAndSettle();

      // --- Peripherals ---
      await tester.ensureVisible(
        find.byKey(VibeIosActionSheet.groupPeripheralsKey),
      );
      await tester.tap(find.byKey(VibeIosActionSheet.groupPeripheralsKey));
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(VibeIosActionSheet.clipboardSyncSwitchKey));
      await tester.tap(find.byKey(VibeIosActionSheet.pasteToRemoteButtonKey));
      await tester.ensureVisible(
        find.byKey(VibeIosActionSheet.scrollTraditionalKey),
      );
      await tester.tap(find.byKey(VibeIosActionSheet.scrollTraditionalKey));
      await tester.pump();
      expect(clipToggled, isFalse);
      expect(pasteCalls, 1);
      expect(naturalScrollArg, isFalse);

      await tester.tap(find.byKey(VibeIosActionSheet.backButtonKey));
      await tester.pumpAndSettle();

      // --- Security ---
      await tester.ensureVisible(
        find.byKey(VibeIosActionSheet.groupSecurityKey),
      );
      await tester.tap(find.byKey(VibeIosActionSheet.groupSecurityKey));
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(VibeIosActionSheet.privacySwitchKey));
      await tester.tap(find.byKey(VibeIosActionSheet.remoteMuteSwitchKey));
      await tester.tap(
        find.byKey(VibeIosActionSheet.lockAfterDisconnectSwitchKey),
      );
      await tester.ensureVisible(
        find.byKey(VibeIosActionSheet.lockScreenNowButtonKey),
      );
      await tester.tap(find.byKey(VibeIosActionSheet.lockScreenNowButtonKey));
      await tester.pump();
      expect(privacyArg, isTrue);
      expect(muteArg, isTrue);
      expect(lockAfterArg, isTrue);
      expect(lockNowCalls, 1);

      await tester.tap(find.byKey(VibeIosActionSheet.backButtonKey));
      await tester.pumpAndSettle();

      // --- Tools ---
      await tester.ensureVisible(find.byKey(VibeIosActionSheet.groupToolsKey));
      await tester.tap(find.byKey(VibeIosActionSheet.groupToolsKey));
      await tester.pumpAndSettle();

      for (final key in const [
        VibeIosActionSheet.toolPortForwardKey,
        VibeIosActionSheet.toolFileTransferKey,
        VibeIosActionSheet.toolTerminalKey,
        VibeIosActionSheet.toolShortcutManagerKey,
        VibeIosActionSheet.toolLongPromptKey,
      ]) {
        await tester.ensureVisible(find.byKey(key));
        await tester.tap(find.byKey(key));
        await tester.pump();
      }
      expect(pfCalls, 1);
      expect(ftCalls, 1);
      expect(termCalls, 1);
      expect(shortcutCalls, 1);
      expect(promptCalls, 1);

      await tester.tap(find.byKey(VibeIosActionSheet.backButtonKey));
      await tester.pumpAndSettle();

      // --- More ---
      await tester.ensureVisible(find.byKey(VibeIosActionSheet.groupMoreKey));
      await tester.tap(find.byKey(VibeIosActionSheet.groupMoreKey));
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(VibeIosActionSheet.moreDiagnosticsKey));
      await tester.ensureVisible(
        find.byKey(VibeIosActionSheet.morePipAutoStartSwitchKey),
      );
      await tester.tap(
        find.byKey(VibeIosActionSheet.morePipAutoStartSwitchKey),
      );
      await tester.ensureVisible(
        find.byKey(VibeIosActionSheet.moreSignalBadgeSwitchKey),
      );
      await tester.tap(find.byKey(VibeIosActionSheet.moreSignalBadgeSwitchKey));
      await tester.ensureVisible(
        find.byKey(VibeIosActionSheet.moreShortcutInKbSwitchKey),
      );
      await tester.tap(
        find.byKey(VibeIosActionSheet.moreShortcutInKbSwitchKey),
      );
      await tester.ensureVisible(
        find.byKey(VibeIosActionSheet.moreShortcutPinnedSwitchKey),
      );
      await tester.tap(
        find.byKey(VibeIosActionSheet.moreShortcutPinnedSwitchKey),
      );
      await tester.pump();

      expect(diagCalls, 1);
      expect(pipAutoArg, isTrue);
      expect(signalBadgeArg, isFalse);
      expect(stripInKbArg, isFalse);
      expect(stripPinnedCalls, 1);
      expect(find.byKey(VibeIosActionSheet.moreGesturesCardKey), findsOneWidget);
    });
  });

  // -------------------------------------------------------------------------
  // 3. On-Demand Darkroom Long Prompt Drawer (`VibeIosLongPromptSheet`)
  // -------------------------------------------------------------------------
  group('VibeIosLongPromptSheet', () {
    testWidgets('supports direct & clipboard modes, Send / Send↵, and clear',
        (tester) async {
      VibeL10n.setTestLocale(VibeLocale.zhCn);
      await _setViewport(tester, const Size(393, 852));

      var mode = VibeIosPromptDeliveryMode.directInput;
      final sent = <({String text, bool enter, VibeIosPromptDeliveryMode mode})>[];
      var closed = 0;

      await tester.pumpWidget(
        _wrapLightHost(
          StatefulBuilder(
            builder: (ctx, setState) => VibeIosLongPromptSheet(
              deliveryMode: mode,
              onSelectDeliveryMode: (m) => setState(() => mode = m),
              onSendPrompt: (text, {required pressEnter}) async {
                sent.add((text: text, enter: pressEnter, mode: mode));
                return true;
              },
              onClose: () => closed++,
            ),
          ),
          size: const Size(393, 852),
        ),
      );
      await tester.pumpAndSettle();

      for (final key in const [
        VibeIosLongPromptSheet.closeButtonKey,
        VibeIosLongPromptSheet.clearButtonKey,
        VibeIosLongPromptSheet.sendButtonKey,
        VibeIosLongPromptSheet.sendEnterButtonKey,
      ]) {
        _expectMinTouchTarget(tester, key);
      }

      // Direct mode Send.
      await tester.enterText(
        find.byKey(VibeIosLongPromptSheet.inputFieldKey),
        'Fix the login flow',
      );
      await tester.tap(find.byKey(VibeIosLongPromptSheet.sendButtonKey));
      await tester.pumpAndSettle();
      expect(sent.length, 1);
      expect(sent.first.text, 'Fix the login flow');
      expect(sent.first.enter, isFalse);
      expect(sent.first.mode, VibeIosPromptDeliveryMode.directInput);

      // Switch to Clipboard mode and Send↵.
      await tester.tap(find.byKey(VibeIosLongPromptSheet.modeClipboardKey));
      await tester.pump();
      expect(mode, VibeIosPromptDeliveryMode.clipboardPaste);

      await tester.enterText(
        find.byKey(VibeIosLongPromptSheet.inputFieldKey),
        'Run cargo test',
      );
      await tester.tap(find.byKey(VibeIosLongPromptSheet.sendEnterButtonKey));
      await tester.pumpAndSettle();
      expect(sent.length, 2);
      expect(sent.last.text, 'Run cargo test');
      expect(sent.last.enter, isTrue);
      expect(sent.last.mode, VibeIosPromptDeliveryMode.clipboardPaste);

      // Close button.
      await tester.tap(find.byKey(VibeIosLongPromptSheet.closeButtonKey));
      await tester.pump();
      expect(closed, 1);
    });

    testWidgets(
        'P1-1: lifts cleanly above soft keyboard in portrait (393x852) and landscape (852x393) under resizeToAvoidBottomInset: false',
        (tester) async {
      final scenarios = <({
        String name,
        Size size,
        EdgeInsets padding,
        double keyboardInset,
        VibeLocale locale,
      })>[
        (
          name: 'iPhone portrait zh-CN',
          size: const Size(393, 852),
          padding: const EdgeInsets.only(top: 59, bottom: 34),
          keyboardInset: 336,
          locale: VibeLocale.zhCn,
        ),
        (
          name: 'iPhone portrait en',
          size: const Size(393, 852),
          padding: const EdgeInsets.only(top: 59, bottom: 34),
          keyboardInset: 336,
          locale: VibeLocale.en,
        ),
        (
          name: 'iPhone landscape zh-CN',
          size: const Size(852, 393),
          padding: const EdgeInsets.only(left: 59, right: 59, bottom: 21),
          keyboardInset: 210,
          locale: VibeLocale.zhCn,
        ),
        (
          name: 'iPhone landscape en',
          size: const Size(852, 393),
          padding: const EdgeInsets.only(left: 59, right: 59, bottom: 21),
          keyboardInset: 210,
          locale: VibeLocale.en,
        ),
      ];

      for (final sc in scenarios) {
        VibeL10n.setTestLocale(sc.locale);
        await _setViewport(tester, sc.size);

        await tester.pumpWidget(
          MaterialApp(
            theme: ThemeData(
              brightness: Brightness.light,
              extensions: const [VibeGlassTheme.light],
            ),
            home: MediaQuery(
              data: MediaQueryData(
                size: sc.size,
                padding: sc.padding,
                viewInsets: EdgeInsets.only(bottom: sc.keyboardInset),
              ),
              child: Scaffold(
                resizeToAvoidBottomInset: false,
                body: Stack(
                  fit: StackFit.expand,
                  children: [
                    VibeIosLongPromptSheet(
                      deliveryMode: VibeIosPromptDeliveryMode.directInput,
                      onSelectDeliveryMode: (_) {},
                      onSendPrompt: (_, {required pressEnter}) async => true,
                      onClose: () {},
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(
          tester.takeException(),
          isNull,
          reason: 'Zero overflow expected for ${sc.name}',
        );

        final keyboardTop = sc.size.height - sc.keyboardInset;
        final sheetRect = tester.getRect(
          find.byKey(VibeIosLongPromptSheet.sheetKey),
        );
        final inputRect = tester.getRect(
          find.byKey(VibeIosLongPromptSheet.inputFieldKey),
        );
        final sendEnterRect = tester.getRect(
          find.byKey(VibeIosLongPromptSheet.sendEnterButtonKey),
        );

        expect(
          sheetRect.top,
          greaterThanOrEqualTo(sc.padding.top),
          reason: '${sc.name}: sheet top must stay below top safe area',
        );
        expect(
          sheetRect.bottom,
          lessThanOrEqualTo(keyboardTop + 0.5),
          reason: '${sc.name}: sheet bottom must lift above soft keyboard',
        );
        expect(
          inputRect.bottom,
          lessThanOrEqualTo(keyboardTop + 0.5),
          reason: '${sc.name}: input field must stay strictly above keyboard',
        );
        expect(
          sendEnterRect.bottom,
          lessThanOrEqualTo(keyboardTop + 0.5),
          reason: '${sc.name}: Send↵ button must stay strictly above keyboard',
        );
        expect(
          sendEnterRect.height,
          greaterThanOrEqualTo(44.0),
          reason: '${sc.name}: Send↵ hit target must remain >= 44pt',
        );
      }
    });
  });

  // -------------------------------------------------------------------------
  // 4. Multi-Viewport Responsive & Bilingual Zero-Overflow Verification
  // -------------------------------------------------------------------------
  group('Responsive multi-viewport & bilingual zero-overflow', () {
    final viewports = <({String name, Size size, bool expectSideDrawer})>[
      (
        name: 'iPhone portrait 393x852',
        size: const Size(393, 852),
        expectSideDrawer: false,
      ),
      (
        name: 'iPhone landscape 852x393',
        size: const Size(852, 393),
        expectSideDrawer: true,
      ),
      (
        name: 'iPadOS 1194x834',
        size: const Size(1194, 834),
        expectSideDrawer: true,
      ),
    ];

    for (final vp in viewports) {
      for (final locale in const [VibeLocale.zhCn, VibeLocale.en]) {
        testWidgets(
            '${vp.name} (${locale.name}) renders root & all 6 subpages with zero overflow and valid geometry',
            (tester) async {
          VibeL10n.setTestLocale(locale);
          await _setViewport(tester, vp.size);

          final quality = _makeQualityMonitor(direct: true, delayMs: 22);

          for (final subpage in VibeIosActionSubpage.values) {
            await tester.pumpWidget(
              _wrapLightHost(
                _buildSheet(
                  qualityMonitorModel: quality,
                  initialSubpage: subpage,
                  externalPeripherals: const VibeIosExternalPeripheralState(
                    hasExternalKeyboard: true,
                    hasExternalMouse: true,
                  ),
                ),
                size: vp.size,
              ),
            );
            await tester.pumpAndSettle();
            expect(
              tester.takeException(),
              isNull,
              reason: 'Overflow or layout error on ${vp.name} $locale $subpage',
            );

            final sheetSize = tester.getSize(
              find.byKey(VibeIosActionSheet.sheetKey),
            );
            if (vp.expectSideDrawer) {
              expect(
                sheetSize.width,
                closeTo(VibeIosActionSheet.kSideDrawerWidth, 0.5),
                reason: '${vp.name} should dock as 360pt right drawer',
              );
            } else {
              expect(
                sheetSize.height,
                lessThanOrEqualTo(vp.size.height * 0.56 + 1.0),
                reason: '${vp.name} bottom sheet should stay <= 56% height',
              );
            }
          }
        });
      }
    }

    testWidgets(
        'VibeIosDiagnosticsSheet renders unified darkroom palette & compact overview strip',
        (tester) async {
      VibeL10n.setTestLocale(VibeLocale.zhCn);
      await _setViewport(tester, const Size(393, 852));

      final quality = _makeQualityMonitor(
        direct: true,
        delayMs: 16,
        fps: '{"0":60}',
      );
      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData(
            brightness: Brightness.dark,
            extensions: const [VibeGlassTheme.dark],
          ),
          home: Scaffold(
            body: VibeIosDiagnosticsSheet(
              snapshot: VibeP2pDiagnosticsSnapshot.empty,
              qualityMonitorModel: quality,
              currentlyDirect: true,
              onClose: () {},
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(
        find.byKey(VibeIosDiagnosticsSheet.overviewStripKey),
        findsOneWidget,
      );
      final sheetContainer = tester.widget<Container>(
        find.byKey(VibeIosDiagnosticsSheet.sheetKey),
      );
      final deco = sheetContainer.decoration! as BoxDecoration;
      expect(deco.color, const Color.fromRGBO(26, 29, 36, 0.97));
      // PG-4: Pure Liquid Glass Always-Dark Cinema uses frosted white accent (zero #4F7CFF).
      expect(VibeIosActionSheet.kAccentColor, const Color(0xFFFFFFFF));
      expect(VibeIosActionSheet.kAccentOnColor, const Color(0xFF111318));
    });

    testWidgets(
        'IOS-16: VibeIosActionSheet panelKey measures actual sheet top edge and notifies on subpage height change',
        (tester) async {
      VibeL10n.setTestLocale(VibeLocale.zhCn);
      await _setViewport(tester, const Size(393, 852));

      final quality = _makeQualityMonitor(direct: true, delayMs: 18);
      final panelKey = GlobalKey();
      var sizeChangeNotifications = 0;

      await tester.pumpWidget(
        _wrapLightHost(
          NotificationListener<SizeChangedLayoutNotification>(
            onNotification: (_) {
              sizeChangeNotifications++;
              return false;
            },
            child: _buildSheet(
              qualityMonitorModel: quality,
              panelKey: panelKey,
            ),
          ),
          size: const Size(393, 852),
        ),
      );
      await tester.pumpAndSettle();

      final rootBox =
          panelKey.currentContext!.findRenderObject()! as RenderBox;
      final rootTop = rootBox.localToGlobal(Offset.zero).dy;
      final rootHeight = rootBox.size.height;
      // Portrait panel docks at bottom (top > 0, height <= 56% of 852).
      expect(rootTop, greaterThan(200.0));
      expect(rootHeight, lessThanOrEqualTo(852 * 0.56 + 1.0));

      // Navigate into shorter Security subpage -> panel height changes and
      // SizeChangedLayoutNotification fires so remote canvas re-docks flush.
      final securityEntry = find.byKey(VibeIosActionSheet.groupSecurityKey);
      await tester.ensureVisible(securityEntry);
      await tester.tap(securityEntry);
      await tester.pumpAndSettle();

      final secBox =
          panelKey.currentContext!.findRenderObject()! as RenderBox;
      final secHeight = secBox.size.height;
      expect(secHeight, lessThan(rootHeight));
      expect(sizeChangeNotifications, greaterThan(0));
    });
  });

  // -------------------------------------------------------------------------
  // 5. IC-2 Peripherals Clipboard Controls & iOS Settings Guide
  // -------------------------------------------------------------------------
  group('IC-2 Peripherals clipboard controls & iOS Settings guide', () {
    testWidgets(
      'renders auto-sync switch, Paste+Cmd+V primary button, Sync Only secondary button, and iOS Settings guide with >=44pt targets',
      (tester) async {
        VibeL10n.setTestLocale(VibeLocale.zhCn);
        await _setViewport(tester, const Size(393, 852));

        final quality = _makeQualityMonitor();
        bool? autoSyncArg;
        var pasteCalls = 0;
        var syncOnlyCalls = 0;
        var openSettingsCalls = 0;

        await tester.pumpWidget(
          _wrapLightHost(
            _buildSheet(
              qualityMonitorModel: quality,
              initialSubpage: VibeIosActionSubpage.peripherals,
              clipboardSyncEnabled: true,
              autoClipboardSyncEnabled: true,
              onToggleAutoClipboardSync: (v) => autoSyncArg = v,
              onPasteToRemote: () => pasteCalls++,
              onSyncClipboardOnly: () => syncOnlyCalls++,
              onOpenAppSettings: () => openSettingsCalls++,
              pasteToRemoteEnabled: true,
            ),
            size: const Size(393, 852),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.byType(BackdropFilter), findsNothing);
        expect(
          find.byKey(VibeIosActionSheet.autoClipboardSyncSwitchKey),
          findsOneWidget,
        );
        expect(
          find.byKey(VibeIosActionSheet.clipboardSettingsGuideKey),
          findsOneWidget,
        );
        expect(find.text('切回自动同步'), findsOneWidget);
        expect(find.text('粘贴手机剪贴板到 Mac'), findsOneWidget);
        expect(find.text('仅同步到 Mac 剪贴板'), findsOneWidget);
        expect(find.text('前往系统设置'), findsOneWidget);

        _expectMinTouchTarget(
          tester,
          VibeIosActionSheet.pasteToRemoteButtonKey,
        );
        _expectMinTouchTarget(
          tester,
          VibeIosActionSheet.syncClipboardOnlyButtonKey,
        );
        _expectMinTouchTarget(
          tester,
          VibeIosActionSheet.openClipboardSettingsButtonKey,
        );

        await tester.tap(
          find.byKey(VibeIosActionSheet.autoClipboardSyncSwitchKey),
        );
        await tester.tap(find.byKey(VibeIosActionSheet.pasteToRemoteButtonKey));
        await tester.ensureVisible(
          find.byKey(VibeIosActionSheet.syncClipboardOnlyButtonKey),
        );
        await tester.tap(
          find.byKey(VibeIosActionSheet.syncClipboardOnlyButtonKey),
        );
        await tester.ensureVisible(
          find.byKey(VibeIosActionSheet.openClipboardSettingsButtonKey),
        );
        await tester.tap(
          find.byKey(VibeIosActionSheet.openClipboardSettingsButtonKey),
        );
        await tester.pump();

        expect(autoSyncArg, isFalse);
        expect(pasteCalls, 1);
        expect(syncOnlyCalls, 1);
        expect(openSettingsCalls, 1);
      },
    );

    testWidgets(
      'disables auto-sync, Paste, and Sync Only when master clipboard sync is off while keeping iOS Settings guide interactive',
      (tester) async {
        VibeL10n.setTestLocale(VibeLocale.en);
        await _setViewport(tester, const Size(393, 852));

        final quality = _makeQualityMonitor();
        bool? autoSyncArg;
        var pasteCalls = 0;
        var syncOnlyCalls = 0;
        var openSettingsCalls = 0;

        await tester.pumpWidget(
          _wrapLightHost(
            _buildSheet(
              qualityMonitorModel: quality,
              initialSubpage: VibeIosActionSubpage.peripherals,
              clipboardSyncEnabled: false,
              autoClipboardSyncEnabled: true,
              onToggleAutoClipboardSync: (v) => autoSyncArg = v,
              onPasteToRemote: () => pasteCalls++,
              onSyncClipboardOnly: () => syncOnlyCalls++,
              onOpenAppSettings: () => openSettingsCalls++,
              pasteToRemoteEnabled: false,
            ),
            size: const Size(393, 852),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('Auto-Sync on Return'), findsOneWidget);
        expect(find.text('Paste Phone Clipboard to Mac'), findsOneWidget);
        expect(find.text('Sync to Mac Clipboard Only'), findsOneWidget);
        expect(find.text('Open iOS Settings'), findsOneWidget);

        await tester.tap(
          find.byKey(VibeIosActionSheet.autoClipboardSyncSwitchKey),
        );
        await tester.tap(find.byKey(VibeIosActionSheet.pasteToRemoteButtonKey));
        await tester.ensureVisible(
          find.byKey(VibeIosActionSheet.syncClipboardOnlyButtonKey),
        );
        await tester.tap(
          find.byKey(VibeIosActionSheet.syncClipboardOnlyButtonKey),
        );
        await tester.ensureVisible(
          find.byKey(VibeIosActionSheet.openClipboardSettingsButtonKey),
        );
        await tester.tap(
          find.byKey(VibeIosActionSheet.openClipboardSettingsButtonKey),
        );
        await tester.pump();

        expect(autoSyncArg, isNull);
        expect(pasteCalls, 0);
        expect(syncOnlyCalls, 0);
        expect(openSettingsCalls, 1);
      },
    );
  });
}
