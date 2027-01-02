import 'dart:convert';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_hbb/common/vibe_display_utils.dart';
import 'package:flutter_hbb/common/vibe_glass/vibe_glass_theme.dart';
import 'package:flutter_hbb/common/vibe_l10n/vibe_l10n.dart';
import 'package:flutter_hbb/common/vibe_mobile_host_channel.dart';
import 'package:flutter_hbb/common/vibe_port_forward_controller.dart';
import 'package:flutter_hbb/common/vibe_quality.dart';
import 'package:flutter_hbb/common/widgets/remote_input.dart';
import 'package:flutter_hbb/consts.dart';
import 'package:flutter_hbb/generated_bridge.dart' show RustdeskImpl;
import 'package:flutter_hbb/mobile/pages/file_manager_page.dart'
    show isMobileLocalFileShareable, resolveMobileLocalImportDir;
import 'package:flutter_hbb/mobile/pages/vibe_ios_remote_page.dart';
import 'package:flutter_hbb/mobile/widgets/vibe_android_tabletop_dock.dart';
import 'package:flutter_hbb/mobile/widgets/vibe_ios_action_sheet.dart';
import 'package:flutter_hbb/mobile/widgets/vibe_ios_clipboard_coordinator.dart';
import 'package:flutter_hbb/mobile/widgets/vibe_ios_touch_controller.dart';
import 'package:flutter_hbb/mobile/widgets/vibe_ios_virtual_mac_keyboard.dart';
import 'package:flutter_hbb/models/input_model.dart';
import 'package:flutter_hbb/models/model.dart';
import 'package:flutter_hbb/models/platform_model.dart' show platformFFI;
import 'package:flutter_test/flutter_test.dart';
import 'package:uuid/uuid.dart';

class _FakeAndroidPipBackend implements VibeIosPipHostBackend {
  bool supported = true;
  bool autoStart = false;
  int startCalls = 0;
  int stopCalls = 0;

  @override
  Future<bool> isPipSupported() async => supported;

  @override
  Future<bool> getPipAutoStart() async => autoStart;

  @override
  Future<bool> setPipAutoStart({
    required bool enabled,
    int? handleId,
    bool? sessionActive,
  }) async {
    if (enabled && !supported) return false;
    autoStart = enabled;
    return true;
  }

  @override
  Future<({bool ok, String? reason})> startPip({
    int? handleId,
    bool? autoStart,
  }) async {
    startCalls++;
    if (!supported) return (ok: false, reason: 'unsupported');
    return (ok: true, reason: null);
  }

  @override
  Future<bool> stopPip({bool teardown = false}) async {
    stopCalls++;
    return true;
  }

  @override
  Future<bool> feedPipSoftFrame({
    required Uint8List bytes,
    required int width,
    required int height,
    int? stride,
  }) async =>
      false;
}

class _FakeFfi extends Fake implements FFI {
  @override
  final UuidValue sessionId = const Uuid().v4obj();

  @override
  String id = '128490317';

  @override
  ConnType connType = ConnType.defaultConn;

  @override
  late final FfiModel ffiModel = FfiModel(WeakReference(this));

  @override
  late final CanvasModel canvasModel = CanvasModel(WeakReference(this));

  @override
  late final CursorModel cursorModel = CursorModel(WeakReference(this));

  @override
  late final QualityMonitorModel qualityMonitorModel =
      QualityMonitorModel(WeakReference(this));
}

class _RecordingMouseBinding extends Fake implements RustdeskImpl {
  final List<Map<String, dynamic>> mouseEvents = <Map<String, dynamic>>[];

  @override
  Future<void> sessionSendMouse({
    required UuidValue sessionId,
    required String msg,
    dynamic hint,
  }) async {
    mouseEvents.add(jsonDecode(msg) as Map<String, dynamic>);
  }

  @override
  String mainGetLocalOption({required String key, dynamic hint}) => '';
}

QualityMonitorModel _makeTestQualityMonitor() {
  final fakeFfi = _FakeFfi();
  fakeFfi.ffiModel.setConnectionType('128490317', true, true, 'p2p/udp');
  final model = fakeFfi.qualityMonitorModel;
  model.setShow(true);
  model.updateQualityStatus({
    'fps': '{"0":60}',
    'speed_bps': '1200000',
    'delay': '14',
    'rx_bytes_total': '1048576',
    'tx_bytes_total': '0',
  });
  return model;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  tearDown(() => VibeL10n.setTestLocale(null));

  group('AND-3 VibeMobileHostChannel Android 5-piece suite routing', () {
    test('routes pointer capture, PiP aspect, gesture exclusion, posture & Custom Tabs',
        () async {
      final calls = <MethodCall>[];
      const ch = VibeMobileHostChannel.androidHostChannel;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(ch, (call) async {
        calls.add(call);
        switch (call.method) {
          case 'setPointerCapture':
          case 'updatePipAspectRatio':
          case 'setGestureExclusionZones':
          case 'openInAppBrowser':
            return true;
          case 'getPosture':
            return <String, dynamic>{
              'type': 'postureChanged',
              'posture': 'halfOpened',
              'orientation': 'horizontal',
              'hingeTop': 420.0,
              'hingeBottom': 440.0,
              'hingeLeft': 0.0,
              'hingeRight': 800.0,
            };
          default:
            return null;
        }
      });
      addTearDown(() {
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(ch, null);
      });

      expect(
        await VibeMobileHostChannel.setPointerCapture(true, channel: ch),
        isTrue,
      );
      expect(
        await VibeMobileHostChannel.updatePipAspectRatio(
          width: 3440,
          height: 1440,
          channel: ch,
        ),
        isTrue,
      );
      expect(
        await VibeMobileHostChannel.setGestureExclusionZones(
          enabled: true,
          channel: ch,
        ),
        isTrue,
      );
      expect(
        await VibeMobileHostChannel.openInAppBrowser(
          Uri.parse('http://127.0.0.1:5173/'),
          partialSheet: true,
          channel: ch,
        ),
        isTrue,
      );
      final postureMap = await VibeMobileHostChannel.getPosture(channel: ch);
      final posture = VibeAndroidPostureState.fromMap(postureMap);
      expect(posture.isTabletopActive, isTrue);
      expect(posture.hingeTop, 420.0);
      expect(posture.hingeHeight, 20.0);

      expect(
        calls.map((c) => c.method).toList(),
        <String>[
          'setPointerCapture',
          'updatePipAspectRatio',
          'setGestureExclusionZones',
          'openInAppBrowser',
          'getPosture',
        ],
      );
    });

    test('Chrome Custom Tabs URL allowlist rejects plain HTTP, credentials & dangerous schemes',
        () {
      expect(
        parseAllowedVibeIosSafariUri('http://127.0.0.1:5173/app?v=1'),
        isNotNull,
      );
      expect(
        parseAllowedVibeIosSafariUri('https://example.com:8443/preview'),
        isNotNull,
      );

      for (final bad in const [
        'http://example.com',
        'http://192.168.1.5:3000/',
        'http://127.0.0.1/',
        'http://user:pass@127.0.0.1:3000/',
        'https://user:pass@example.com/',
        'javascript:alert(1)',
        'file:///etc/passwd',
        'data:text/html,<h1>x</h1>',
        'intent://scan/#Intent;end',
      ]) {
        expect(
          parseAllowedVibeIosSafariUri(bad),
          isNull,
          reason: 'Disallowed URI must be blocked: $bad',
        );
      }
    });
  });

  group('AND-3 Android clipboard coordinator (Text + PNG + loopback suppression)',
      () {
    test('reads and writes PNG and text via android_host without loopback echo',
        () async {
      final pngBytes = Uint8List.fromList(
        const [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x00, 0x01],
      );
      final pngBase64 = base64Encode(pngBytes);
      final sentPayloads = <String>[];
      const ch = VibeMobileHostChannel.androidHostChannel;

      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(ch, (call) async {
        switch (call.method) {
          case 'peekClipboard':
            return <String, dynamic>{
              'changeCount': 12,
              'hasStrings': false,
              'hasImages': true,
              'hasURLs': false,
              'hasContent': true,
              'isActive': true,
              'isRemoteWrite': false,
            };
          case 'readClipboard':
            return <String, dynamic>{
              'status': 'ok',
              'format': 'png',
              'base64': pngBase64,
              'digest': 'deadbeef',
              'byteLength': pngBytes.length,
              'changeCount': 12,
            };
          case 'writeClipboard':
            return <String, dynamic>{
              'ok': true,
              'changeCount': 13,
              'digest': 'cafebabe',
            };
          default:
            return null;
        }
      });
      addTearDown(() {
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(ch, null);
      });

      final coordinator = VibeIosClipboardCoordinator(
        bridge: const MethodChannelVibeIosClipboardBridge(ch),
        sendUpstreamClipboard: (jsonPayload) async {
          sentPayloads.add(jsonPayload);
        },
        isSessionReady: () => true,
        isClipboardSyncEnabled: () => true,
        isAutoClipboardSyncEnabled: () => true,
        isViewOnly: () => false,
        isClipboardPermissionAllowed: () => true,
        isKeyboardPermissionAllowed: () => true,
      );
      addTearDown(coordinator.dispose);

      // Upstream PNG sync on session ready
      final upstream = await coordinator.onSessionReady();
      expect(upstream.kind, VibeIosClipboardSyncOutcomeKind.syncedPng);
      expect(sentPayloads.length, 1);
      expect(jsonDecode(sentPayloads.single)['format'], 'png');

      // Downlink PNG write -> records remote write changeCount=13
      final downlink = await coordinator.handleDownlinkClipboard(
        <String, dynamic>{
          'format': 'png',
          'base64': pngBase64,
        },
      );
      expect(downlink, VibeIosDownlinkOutcome.writtenPng);

      // Echo callback for changeCount=13 must be suppressed (no duplicate upload).
      coordinator.onForegroundClipboardChanged(
        const VibeIosClipboardPeek(
          changeCount: 13,
          hasStrings: false,
          hasImages: true,
          hasURLs: false,
          hasContent: true,
          isActive: true,
          isRemoteWrite: true,
        ),
      );
      await Future<void>.delayed(const Duration(milliseconds: 220));
      expect(sentPayloads.length, 1);
    });
  });

  group('AND-3 PiP state machine (enter, restore, manual swipe-dismiss)', () {
    test('handles active, restored, and Android onStop user-dismissed events',
        () async {
      final backend = _FakeAndroidPipBackend();
      final controller = VibeIosPipStateController(backend: backend);
      addTearDown(controller.dispose);

      await controller.initialize(sessionActive: true);
      expect(controller.snapshot.supported, isTrue);

      expect(
        controller.handleNativeEvent(const {
          'type': 'pipStateChanged',
          'state': 'active',
        }),
        'active',
      );
      expect(controller.snapshot.isActive, isTrue);

      expect(
        controller.handleNativeEvent(const {
          'type': 'pipStateChanged',
          'state': 'restored',
        }),
        'restored',
      );
      expect(controller.snapshot.isActive, isFalse);

      // Enter PiP again, then user manually swipes/closes PiP -> 'dismissed'
      controller.handleNativeEvent(const {
        'type': 'pipStateChanged',
        'state': 'active',
      });
      expect(controller.snapshot.isActive, isTrue);

      expect(
        controller.handleNativeEvent(const {
          'type': 'pipStateChanged',
          'state': 'dismissed',
          'reason': 'user_closed',
        }),
        'dismissed',
      );
      expect(controller.snapshot.isActive, isFalse);
    });
  });

  group('AND-3 External peripherals, PointerCapture & PC Keyboard Ctrl<->Cmd swap',
      () {
    test('parses Android capturedPointer move, button & scroll events', () {
      final move = VibeAndroidCapturedPointerEvent.fromMap(const {
        'type': 'capturedPointer',
        'event': 'move',
        'dx': 14.5,
        'dy': -7.25,
        'buttons': 1,
      });
      expect(move, isNotNull);
      expect(move!.kind, VibeAndroidCapturedPointerKind.move);
      expect(move.dx, 14.5);
      expect(move.dy, -7.25);
      expect(move.buttons, 1);

      final down = VibeAndroidCapturedPointerEvent.fromMap(const {
        'type': 'capturedPointer',
        'event': 'down',
        'button': 'right',
      });
      expect(down?.kind, VibeAndroidCapturedPointerKind.down);
      expect(down?.buttonName, 'right');

      final scroll = VibeAndroidCapturedPointerEvent.fromMap(const {
        'type': 'capturedPointer',
        'event': 'scroll',
        'scrollX': 0.0,
        'scrollY': -1.0,
      });
      expect(scroll?.kind, VibeAndroidCapturedPointerKind.scroll);
      expect(scroll?.scrollY, -1.0);
    });

    test('remaps Ctrl <-> Cmd for Android PC Keyboard Mode when targeting macOS',
        () {
      expect(
        isAndroidPcKeyboardSwapActive(
          isAndroidPlatform: true,
          swapEnabled: true,
          peerPlatform: kPeerPlatformMacOS,
        ),
        isTrue,
      );
      expect(
        isAndroidPcKeyboardSwapActive(
          isAndroidPlatform: true,
          swapEnabled: true,
          peerPlatform: kPeerPlatformAndroid,
        ),
        isFalse,
      );
      expect(
        isAndroidPcKeyboardSwapActive(
          isAndroidPlatform: false,
          swapEnabled: true,
          peerPlatform: kPeerPlatformMacOS,
        ),
        isFalse,
      );

      // Left Ctrl (0xE0) <-> Left Meta (0xE3), Right Ctrl (0xE4) <-> Right Meta (0xE7)
      expect(remapAndroidPcKeyboardUsbHid(0x00E0, swapCtrlCmd: true), 0x00E3);
      expect(remapAndroidPcKeyboardUsbHid(0x00E3, swapCtrlCmd: true), 0x00E0);
      expect(remapAndroidPcKeyboardUsbHid(0x00E4, swapCtrlCmd: true), 0x00E7);
      expect(remapAndroidPcKeyboardUsbHid(0x00E7, swapCtrlCmd: true), 0x00E4);
      // Full 32-bit USB HID usage preserves page bits
      expect(
        remapAndroidPcKeyboardUsbHid(0x000700E0, swapCtrlCmd: true),
        0x000700E3,
      );
      // Non-modifier keys & disabled swap remain untouched
      expect(remapAndroidPcKeyboardUsbHid(0x0006, swapCtrlCmd: true), 0x0006);
      expect(remapAndroidPcKeyboardUsbHid(0x00E0, swapCtrlCmd: false), 0x00E0);

      expect(
        remapAndroidPcKeyboardLogicalKey(
          LogicalKeyboardKey.controlLeft,
          swapCtrlCmd: true,
        ),
        LogicalKeyboardKey.metaLeft,
      );
      expect(
        remapAndroidPcKeyboardLogicalKey(
          LogicalKeyboardKey.metaRight,
          swapCtrlCmd: true,
        ),
        LogicalKeyboardKey.controlRight,
      );

      // Hardware Backspace (0x0007002A) & Enter (0x00070028) pass, soft IME synthetic IDs fail
      expect(isValidAndroidHardwareUsbHidUsage(0x0007002A), isTrue);
      expect(isValidAndroidHardwareUsbHidUsage(0x00070028), isTrue);
      expect(isValidAndroidHardwareUsbHidUsage(0x1100000042), isFalse);
      expect(isValidAndroidHardwareUsbHidUsage(0x00000000), isFalse);
    });
  });

  group('AND-3 Foldable Tabletop Dock & Android Action Sheet controls', () {
    testWidgets(
        'VibeAndroidTabletopDock switches between Trackpad & Virtual Keyboard with zero overflow',
        (tester) async {
      final virtualCtrl = VibeIosVirtualMacKeyboardController(
        onModifierHoldChange: (_, __) {},
      );
      addTearDown(virtualCtrl.dispose);
      var mode = VibeAndroidTabletopPanelMode.trackpad;
      var tappedLeft = false;

      for (final locale in const [VibeLocale.zhCn, VibeLocale.en]) {
        VibeL10n.setTestLocale(locale);
        mode = VibeAndroidTabletopPanelMode.trackpad;
        tappedLeft = false;

        await tester.pumpWidget(
          MaterialApp(
            theme: ThemeData.dark(useMaterial3: true).copyWith(
              extensions: const [VibeGlassTheme.dark],
            ),
            home: StatefulBuilder(
              builder: (context, setState) => Scaffold(
                body: SizedBox(
                  width: 720,
                  height: 360,
                  child: VibeAndroidTabletopDock(
                    mode: mode,
                    onSelectMode: (next) => setState(() => mode = next),
                    virtualController: virtualCtrl,
                    onVirtualSendKey: ({
                      required String name,
                      required bool alt,
                      required bool ctrl,
                      required bool shift,
                      required bool command,
                    }) {},
                    onVirtualSendString: (_) {},
                    onTrackpadDelta: (_) {},
                    onTrackpadLeftClick: () => tappedLeft = true,
                    onTrackpadRightClick: () {},
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.byKey(VibeAndroidTabletopDock.dockKey), findsOneWidget);
        expect(
          find.byKey(VibeAndroidTabletopDock.trackpadSurfaceKey),
          findsOneWidget,
        );
        await tester.tap(find.byKey(VibeAndroidTabletopDock.trackpadSurfaceKey));
        expect(tappedLeft, isTrue);

        await tester.tap(find.byKey(VibeAndroidTabletopDock.keyboardTabKey));
        await tester.pumpAndSettle();
        expect(find.byType(VibeIosVirtualMacKeyboard), findsOneWidget);
      }
    });

    testWidgets(
        'VibeIosActionSheet in Android mode hides iOS Settings guide and renders PointerCapture + PC Keyboard switches',
        (tester) async {
      VibeL10n.setTestLocale(VibeLocale.en);
      bool? pointerCaptureToggled;
      bool? pcSwapToggled;

      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData.dark(useMaterial3: true).copyWith(
            extensions: const [VibeGlassTheme.dark],
          ),
          home: Scaffold(
            body: Align(
              alignment: Alignment.bottomCenter,
              child: VibeIosActionSheet(
                initialSubpage: VibeIosActionSubpage.peripherals,
                showIosClipboardSettingsGuide: false,
                showAndroidPeripheralControls: true,
                androidPointerCaptureEnabled: true,
                onToggleAndroidPointerCapture: (v) => pointerCaptureToggled = v,
                androidPcKeyboardSwapEnabled: false,
                onToggleAndroidPcKeyboardSwap: (v) => pcSwapToggled = v,
                onClose: () {},
                qualityMonitorModel: _makeTestQualityMonitor(),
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
                canCreateVirtualDisplay: false,
                touchMode: VibeIosTouchMode.trackpad,
                onSelectTouchMode: (_) {},
                showMouseButtons: true,
                onToggleShowMouseButtons: (_) {},
                pointerSensitivity: 1.0,
                onPointerSensitivityChanged: (_) {},
                qualityPreset: VibeQualityPreset.balanced,
                onSelectQualityPreset: (_) {},
                maxBitrateMbps: 12,
                onBitrateChanged: (_) {},
                targetFps: VibeTargetFps.fps60,
                onSelectTargetFps: (_) {},
                isRetinaSupported: true,
                retinaCaptureMode: VibeRetinaCaptureMode.auto,
                onSelectRetinaCaptureMode: (_) {},
                currentDisplayNumber: 1,
                currentResolutionLabel: '1920×1080',
                displays: const [],
                onSelectDisplay: (_) {},
                virtualDisplayPresets: const [],
                virtualDisplays: const [],
                virtualDisplayMaxCount: 2,
                onCreateVirtualDisplay: (_) {},
                onRemoveVirtualDisplaySlot: (_) {},
                onRemoveAllVirtualDisplays: () {},
                viewStyle: kRemoteViewStyleAdaptive,
                onSelectViewStyle: (_) {},
                onResetZoom: () {},
                quickResolutions: const [],
                onSelectResolution: (_) {},
                clipboardSyncEnabled: true,
                onToggleClipboardSync: (_) {},
                autoClipboardSyncEnabled: true,
                onToggleAutoClipboardSync: (_) {},
                onPasteToRemote: () {},
                onSyncClipboardOnly: () {},
                onOpenAppSettings: () {},
                externalPeripherals: VibeIosExternalPeripheralState.none,
                naturalScroll: true,
                onToggleNaturalScroll: (_) {},
                privacyModeActive: false,
                privacyModeAvailable: false,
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
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Zero iOS Settings guide visible on Android
      expect(
        find.byKey(VibeIosActionSheet.clipboardSettingsGuideKey),
        findsNothing,
      );
      expect(find.textContaining('iOS'), findsNothing);

      // Android PointerCapture & PC Keyboard switches are present and interactive
      final captureSwitch =
          find.byKey(VibeIosActionSheet.androidPointerCaptureSwitchKey);
      final swapSwitch =
          find.byKey(VibeIosActionSheet.androidPcKeyboardSwapSwitchKey);
      await tester.ensureVisible(captureSwitch);
      await tester.tap(captureSwitch);
      await tester.ensureVisible(swapSwitch);
      await tester.tap(swapSwitch);
      expect(pointerCaptureToggled, isFalse);
      expect(pcSwapToggled, isTrue);
    });

    testWidgets(
        'VibeAndroidTabletopLayout mounts and dismisses diagnostics modal overlay cleanly above the hinge split',
        (tester) async {
      VibeL10n.setTestLocale(VibeLocale.en);
      final virtualCtrl = VibeIosVirtualMacKeyboardController(
        onModifierHoldChange: (_, __) {},
      );
      addTearDown(virtualCtrl.dispose);
      var diagnosticsOpen = false;

      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData.dark(useMaterial3: true).copyWith(
            extensions: const [VibeGlassTheme.dark],
          ),
          home: StatefulBuilder(
            builder: (context, setState) => Scaffold(
              body: SizedBox(
                width: 720,
                height: 760,
                child: VibeAndroidTabletopLayout(
                  topHeight: 360,
                  hingeHeight: 20,
                  upperChild: Stack(
                    fit: StackFit.expand,
                    children: [
                      const ColoredBox(color: Colors.black),
                      Positioned(
                        top: 12,
                        left: 12,
                        child: TextButton(
                          key: const Key('tabletop_signal_badge'),
                          onPressed: () =>
                              setState(() => diagnosticsOpen = true),
                          child: const Text('Signal'),
                        ),
                      ),
                    ],
                  ),
                  lowerChild: VibeAndroidTabletopDock(
                    mode: VibeAndroidTabletopPanelMode.trackpad,
                    onSelectMode: (_) {},
                    virtualController: virtualCtrl,
                    onVirtualSendKey: ({
                      required String name,
                      required bool alt,
                      required bool ctrl,
                      required bool shift,
                      required bool command,
                    }) {},
                    onVirtualSendString: (_) {},
                    onTrackpadDelta: (_) {},
                    onTrackpadLeftClick: () {},
                    onTrackpadRightClick: () {},
                  ),
                  overlays: [
                    if (diagnosticsOpen)
                      Positioned.fill(
                        child: Center(
                          child: Container(
                            key: const Key('tabletop_diagnostics_modal'),
                            color: Colors.black87,
                            padding: const EdgeInsets.all(16),
                            child: TextButton(
                              key: const Key('tabletop_diagnostics_close'),
                              onPressed: () =>
                                  setState(() => diagnosticsOpen = false),
                              child: const Text('Close Diagnostics'),
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byKey(VibeAndroidTabletopLayout.layoutKey), findsOneWidget);
      expect(
        find.byKey(const Key('tabletop_diagnostics_modal')),
        findsNothing,
      );

      // Tapping upper signal badge opens diagnostics modal above the split
      await tester.tap(find.byKey(const Key('tabletop_signal_badge')));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const Key('tabletop_diagnostics_modal')),
        findsOneWidget,
      );

      // Tapping close dismisses cleanly
      await tester.tap(find.byKey(const Key('tabletop_diagnostics_close')));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const Key('tabletop_diagnostics_modal')),
        findsNothing,
      );
    });
  });

  group('AND-3 Android SAF import dir & FileProvider share safety', () {
    test(
        'resolveMobileLocalImportDir skips /@rustdesk SAF virtual paths and falls back to writable Android workspace',
        () async {
      var workspaceCalls = 0;
      var iosDocsCalls = 0;

      // Active local dir & homePath are both SAF virtual paths -> falls back to Android workspace
      final resolvedSaf = await resolveMobileLocalImportDir(
        isAndroidPlatform: true,
        activeLocalPath: '/@rustdesk/tree/primary:Downloads',
        homePath: '/@rustdesk/tree/primary:Documents',
        resolveAndroidWorkspace: () async {
          workspaceCalls++;
          return '/storage/emulated/0/Android/data/dev.viberemote.android.local/files';
        },
        resolveIosDocsDir: () async {
          iosDocsCalls++;
          return '/var/mobile/Documents';
        },
      );
      expect(
        resolvedSaf,
        '/storage/emulated/0/Android/data/dev.viberemote.android.local/files',
      );
      expect(workspaceCalls, 1);
      expect(iosDocsCalls, 0);

      // Active local dir is a real POSIX app-storage path -> reused directly
      final resolvedPosix = await resolveMobileLocalImportDir(
        isAndroidPlatform: true,
        activeLocalPath:
            '/storage/emulated/0/Android/data/dev.viberemote.android.local/files/Inbox',
        homePath: '/@rustdesk/tree/primary:Documents',
        resolveAndroidWorkspace: () async =>
            throw StateError('should not be called when active path is POSIX'),
        resolveIosDocsDir: () async =>
            throw StateError('should not be called on Android'),
      );
      expect(
        resolvedPosix,
        '/storage/emulated/0/Android/data/dev.viberemote.android.local/files/Inbox',
      );

      // iOS falls back to Documents dir when paths are empty
      final resolvedIos = await resolveMobileLocalImportDir(
        isAndroidPlatform: false,
        activeLocalPath: '',
        homePath: '',
        resolveAndroidWorkspace: () async =>
            throw StateError('should not be called on iOS'),
        resolveIosDocsDir: () async {
          iosDocsCalls++;
          return '/var/mobile/Documents';
        },
      );
      expect(resolvedIos, '/var/mobile/Documents');
      expect(iosDocsCalls, 1);
    });

    test('isMobileLocalFileShareable rejects Android SAF virtual paths', () {
      expect(
        isMobileLocalFileShareable(
          isAndroidPlatform: true,
          path: '/@rustdesk/tree/primary:Downloads/report.pdf',
        ),
        isFalse,
      );
      expect(
        isMobileLocalFileShareable(
          isAndroidPlatform: true,
          path:
              '/storage/emulated/0/Android/data/dev.viberemote.android.local/files/report.pdf',
        ),
        isTrue,
      );
      expect(
        isMobileLocalFileShareable(
          isAndroidPlatform: false,
          path: '/var/mobile/Documents/report.pdf',
        ),
        isTrue,
      );
      expect(
        isMobileLocalFileShareable(isAndroidPlatform: true, path: '   '),
        isFalse,
      );
    });
  });

  group('AND-3 Round-2 regression tests (clipboard focus, PointerCapture, wheel & Ctrl<->Cmd click)',
      () {
    test(
        'P1-1: Android onResume(isActive=false) -> clipboardFocusReady(isActive=true) recovers foreground state, syncs background copy & flushes staged downlink',
        () async {
      // Scenario A: background copy while paused -> unfocused resumed -> focusReady syncs upstream
      var windowFocused = false;
      var changeCount = 1;
      var clipText = 'initial';
      final sentPayloads = <String>[];
      final writtenPayloads = <String>[];
      const ch = VibeMobileHostChannel.androidHostChannel;

      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(ch, (call) async {
        switch (call.method) {
          case 'peekClipboard':
            if (!windowFocused) {
              return <String, dynamic>{
                'changeCount': 1,
                'hasStrings': false,
                'hasImages': false,
                'hasURLs': false,
                'hasContent': false,
                'isActive': false,
                'isRemoteWrite': false,
              };
            }
            return <String, dynamic>{
              'changeCount': changeCount,
              'hasStrings': true,
              'hasImages': false,
              'hasURLs': false,
              'hasContent': true,
              'isActive': true,
              'isRemoteWrite': false,
            };
          case 'readClipboard':
            return <String, dynamic>{
              'status': 'ok',
              'format': 'text',
              'text': clipText,
              'digest': 'digest_$changeCount',
              'byteLength': clipText.length,
              'changeCount': changeCount,
            };
          case 'writeClipboard':
            final args = call.arguments as Map<dynamic, dynamic>;
            writtenPayloads.add(args['text']?.toString() ?? '');
            changeCount++;
            return <String, dynamic>{
              'ok': true,
              'changeCount': changeCount,
              'digest': 'remote_$changeCount',
            };
          default:
            return null;
        }
      });
      addTearDown(() {
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(ch, null);
      });

      final coord = VibeIosClipboardCoordinator(
        bridge: const MethodChannelVibeIosClipboardBridge(ch),
        sendUpstreamClipboard: (jsonPayload) async {
          sentPayloads.add(jsonPayload);
        },
        isSessionReady: () => true,
        isClipboardSyncEnabled: () => true,
        isAutoClipboardSyncEnabled: () => true,
        isViewOnly: () => false,
        isClipboardPermissionAllowed: () => true,
        isKeyboardPermissionAllowed: () => true,
      );
      addTearDown(coord.dispose);

      // Initial active session ready (count=1)
      windowFocused = true;
      await coord.onSessionReady();
      expect(sentPayloads.length, 1);

      // Backgrounded -> user copies new text in another app (count=2)
      await coord.onAppLifecycleChanged(AppLifecycleState.paused);
      windowFocused = false;
      changeCount = 2;
      clipText = 'copied in another android app';

      // onResume fires BEFORE onWindowFocusChanged(true) -> peek returns isActive=false
      final unfocusedResume =
          await coord.onAppLifecycleChanged(AppLifecycleState.resumed);
      expect(
        unfocusedResume?.kind,
        VibeIosClipboardSyncOutcomeKind.skippedInactive,
      );
      expect(coord.isAppForegroundActive, isFalse);

      // One frame later, onWindowFocusChanged(true) fires clipboardFocusReady -> re-triggers resumed
      windowFocused = true;
      final focusRecovered =
          await coord.onAppLifecycleChanged(AppLifecycleState.resumed);
      expect(focusRecovered?.kind, VibeIosClipboardSyncOutcomeKind.syncedText);
      expect(coord.isAppForegroundActive, isTrue);
      expect(sentPayloads.length, 2);
      expect(
        jsonDecode(sentPayloads.last)['text'],
        'copied in another android app',
      );

      // Scenario B: Mac copies while Android is backgrounded -> unfocused resumed -> focusReady flushes downlink
      await coord.onAppLifecycleChanged(AppLifecycleState.paused);
      windowFocused = false;
      final deferred = await coord.handleDownlinkClipboard(
        const <String, dynamic>{
          'format': 'text',
          'text': 'from remote mac while paused',
        },
      );
      expect(deferred, VibeIosDownlinkOutcome.deferredBackground);
      expect(writtenPayloads, isEmpty);

      // Unfocused resume stays inactive and keeps downlink staged
      await coord.onAppLifecycleChanged(AppLifecycleState.resumed);
      expect(coord.isAppForegroundActive, isFalse);
      expect(writtenPayloads, isEmpty);

      // Focus ready restores foreground active and flushes staged downlink
      windowFocused = true;
      await coord.onAppLifecycleChanged(AppLifecycleState.resumed);
      expect(coord.isAppForegroundActive, isTrue);
      expect(writtenPayloads, ['from remote mac while paused']);
    });

    test(
        'P1-2: shouldEnableAndroidPointerCapture releases capture on every modal, overlay dialog, first-image wait, sub-route, reconnect & viewOnly state',
        () {
      bool eval({
        bool pointerCaptureEnabled = true,
        bool hasExternalMouse = true,
        AppLifecycleState lifecycleState = AppLifecycleState.resumed,
        bool isPipActive = false,
        bool isWaitingForFirstImage = false,
        bool hasOverlayDialog = false,
        bool controlCenterOpen = false,
        bool diagnosticsOpen = false,
        bool shortcutManagerOpen = false,
        bool longPromptSheetOpen = false,
        bool portForwardSheetOpen = false,
        bool exitConfirmInFlight = false,
        bool keyboardDockOpen = false,
        bool obscuredBySubRoute = false,
        bool isReconnecting = false,
        bool viewOnly = false,
      }) =>
          shouldEnableAndroidPointerCapture(
            pointerCaptureEnabled: pointerCaptureEnabled,
            hasExternalMouse: hasExternalMouse,
            lifecycleState: lifecycleState,
            isPipActive: isPipActive,
            isWaitingForFirstImage: isWaitingForFirstImage,
            hasOverlayDialog: hasOverlayDialog,
            controlCenterOpen: controlCenterOpen,
            diagnosticsOpen: diagnosticsOpen,
            shortcutManagerOpen: shortcutManagerOpen,
            longPromptSheetOpen: longPromptSheetOpen,
            portForwardSheetOpen: portForwardSheetOpen,
            exitConfirmInFlight: exitConfirmInFlight,
            keyboardDockOpen: keyboardDockOpen,
            obscuredBySubRoute: obscuredBySubRoute,
            isReconnecting: isReconnecting,
            viewOnly: viewOnly,
          );

      expect(eval(), isTrue);
      expect(eval(pointerCaptureEnabled: false), isFalse);
      expect(eval(hasExternalMouse: false), isFalse);
      expect(eval(lifecycleState: AppLifecycleState.paused), isFalse);
      expect(eval(isPipActive: true), isFalse);
      expect(eval(isWaitingForFirstImage: true), isFalse);
      expect(eval(hasOverlayDialog: true), isFalse);
      expect(eval(controlCenterOpen: true), isFalse);
      expect(eval(diagnosticsOpen: true), isFalse);
      expect(eval(shortcutManagerOpen: true), isFalse);
      expect(eval(longPromptSheetOpen: true), isFalse);
      expect(eval(portForwardSheetOpen: true), isFalse);
      expect(eval(exitConfirmInFlight: true), isFalse);
      expect(eval(keyboardDockOpen: true), isFalse);
      expect(eval(obscuredBySubRoute: true), isFalse);
      expect(eval(isReconnecting: true), isFalse);
      expect(eval(viewOnly: true), isFalse);
    });

    test(
        'P1-3: computeAndroidCapturedWheelDelta maps detent units to bounded line steps with accurate polarity and horizontal scrollX',
        () {
      // Traditional scroll: +1.0 notch -> +3 lines (never 120!)
      final tradUp = computeAndroidCapturedWheelDelta(
        scrollX: 0.0,
        scrollY: 1.0,
        naturalScroll: false,
      );
      expect(tradUp.x, 0);
      expect(tradUp.y, 3);

      // Natural scroll: inverts polarity (-3 lines on +1.0 notch)
      final natUp = computeAndroidCapturedWheelDelta(
        scrollX: 1.0,
        scrollY: 1.0,
        naturalScroll: true,
      );
      expect(natUp.x, -3);
      expect(natUp.y, -3);

      // Horizontal scrollX forwarded cleanly in traditional mode
      final horiz = computeAndroidCapturedWheelDelta(
        scrollX: -1.0,
        scrollY: 0.0,
        naturalScroll: false,
      );
      expect(horiz.x, -3);
      expect(horiz.y, 0);

      // Small fractional high-res wheel tick preserves non-zero sign
      final frac = computeAndroidCapturedWheelDelta(
        scrollX: 0.05,
        scrollY: -0.05,
        naturalScroll: false,
      );
      expect(frac.x, 1);
      expect(frac.y, -1);

      // Extreme burst clamps safely within [-24, 24]
      final huge = computeAndroidCapturedWheelDelta(
        scrollX: 50.0,
        scrollY: -50.0,
        naturalScroll: false,
      );
      expect(huge.x, 24);
      expect(huge.y, -24);
    });

    test(
        'P2-1: InputModel Ctrl<->Cmd modifier tracking sets command=true & ctrl=false on controlLeft so Cmd+Click sends command instead of ctrl',
        () {
      final ffi = _FakeFfi();
      final input = InputModel(WeakReference<FFI>(ffi));

      final ctrlDown = KeyDownEvent(
        physicalKey: PhysicalKeyboardKey.controlLeft,
        logicalKey: LogicalKeyboardKey.controlLeft,
        timeStamp: Duration.zero,
      );
      final ctrlUp = KeyUpEvent(
        physicalKey: PhysicalKeyboardKey.controlLeft,
        logicalKey: LogicalKeyboardKey.controlLeft,
        timeStamp: const Duration(milliseconds: 10),
      );

      input.handleKeyDownEventModifiers(
        ctrlDown,
        swapAndroidPcCtrlCmdOverride: true,
      );
      expect(input.command, isTrue);
      expect(input.ctrl, isFalse);

      final clickPayload = input.modify(<String, dynamic>{
        'type': 'down',
        'buttons': 1,
      });
      expect(clickPayload['command'], 'true');
      expect(clickPayload.containsKey('ctrl'), isFalse);

      input.handleKeyUpEventModifiers(
        ctrlUp,
        swapAndroidPcCtrlCmdOverride: true,
      );
      expect(input.command, isFalse);
      expect(input.ctrl, isFalse);

      // Reverse direction: MetaLeft -> ctrl=true, command=false
      final metaDown = KeyDownEvent(
        physicalKey: PhysicalKeyboardKey.metaLeft,
        logicalKey: LogicalKeyboardKey.metaLeft,
        timeStamp: const Duration(milliseconds: 20),
      );
      input.handleKeyDownEventModifiers(
        metaDown,
        swapAndroidPcCtrlCmdOverride: true,
      );
      expect(input.ctrl, isTrue);
      expect(input.command, isFalse);
    });
  });

  group('AND-3 Round-3 regression tests (Android stylus & Tabletop View-Only)',
      () {
    testWidgets(
        'P1: Android stylus hover with side button emits pure move; side-button tap sends right-click without touch left-click; cancel releases right-click',
        (tester) async {
      final binding = _RecordingMouseBinding();
      platformFFI.setBindingForTesting(binding);

      final ffi = _FakeFfi();
      ffi.ffiModel.permissions['keyboard'] = true;
      ffi.ffiModel.setRectForTest(const Rect.fromLTWH(0, 0, 1920, 1080));
      ffi.ffiModel.pi.displays.add(Display()
        ..width = 1920
        ..height = 1080);

      final input = InputModel(WeakReference<FFI>(ffi))
        ..testIsAndroidOverride = true;
      var touchLeftClicks = 0;
      var touchDirectTaps = 0;

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SizedBox(
              width: 600,
              height: 400,
              child: RawPointerMouseRegion(
                inputModel: input,
                child: VibeIosTouchGestureRegion(
                  effectiveMode: VibeIosEffectiveInputMode.direct,
                  baseSensitivity: 1.0,
                  isViewOnly: false,
                  isCanvasZoomed: () => false,
                  callbacks: VibeIosTouchCallbacks(
                    onLeftClick: () => touchLeftClicks++,
                    onDirectTap: (_) => touchDirectTaps++,
                  ),
                  child: const SizedBox.expand(),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pump();

      // 1. Stylus hover while holding side button (kPrimaryStylusButton == 0x02) ->
      //    MUST emit pure move ONLY (zero down/up right-click in mid-air).
      input.onPointHoverImage(
        const PointerHoverEvent(
          pointer: 10,
          kind: PointerDeviceKind.stylus,
          position: Offset(120, 100),
          buttons: kPrimaryStylusButton,
        ),
      );
      expect(binding.mouseEvents, isNotEmpty);
      expect(
        binding.mouseEvents.every((m) => m['type'] == null || m['type'] == ''),
        isTrue,
        reason: 'Stylus hover must never synthesize down/up mouse buttons',
      );
      expect(
        binding.mouseEvents.where((m) => m['type'] == 'down' || m['type'] == 'up'),
        isEmpty,
      );

      // 2. Stylus side-button tap on canvas -> sends move + right-click down + up,
      //    while inner VibeIosTouchGestureRegion emits ZERO left clicks / direct taps.
      binding.mouseEvents.clear();
      final stylusDown = const PointerDownEvent(
        pointer: 11,
        kind: PointerDeviceKind.stylus,
        position: Offset(200, 150),
        buttons: kPrimaryStylusButton,
      );
      final stylusUp = const PointerUpEvent(
        pointer: 11,
        kind: PointerDeviceKind.stylus,
        position: Offset(200, 150),
        buttons: 0,
      );
      tester.binding.handlePointerEvent(stylusDown);
      tester.binding.handlePointerEvent(stylusUp);
      await tester.pump();

      expect(touchLeftClicks, 0);
      expect(touchDirectTaps, 0);
      final downEvents = binding.mouseEvents
          .where((m) => m['type'] == 'down' && m['buttons'] == 'right')
          .toList();
      final upEvents = binding.mouseEvents
          .where((m) => m['type'] == 'up' && m['buttons'] == 'right')
          .toList();
      expect(downEvents.length, 1);
      expect(upEvents.length, 1);

      // 3. Stylus side-button down followed by OS PointerCancelEvent (palm rejection) ->
      //    releases remote right-click cleanly (zero stuck button).
      binding.mouseEvents.clear();
      tester.binding.handlePointerEvent(
        const PointerDownEvent(
          pointer: 12,
          kind: PointerDeviceKind.stylus,
          position: Offset(240, 180),
          buttons: kPrimaryStylusButton,
        ),
      );
      tester.binding.handlePointerEvent(
        const PointerCancelEvent(
          pointer: 12,
          kind: PointerDeviceKind.stylus,
          position: Offset(240, 180),
        ),
      );
      await tester.pump();

      expect(
        binding.mouseEvents
            .where((m) => m['type'] == 'down' && m['buttons'] == 'right')
            .length,
        1,
      );
      expect(
        binding.mouseEvents
            .where((m) => m['type'] == 'up' && m['buttons'] == 'right')
            .length,
        1,
      );
    });

    testWidgets(
        'P2: VibeAndroidTabletopDock blocks trackpad clicks, long press & drag when isViewOnly is true',
        (tester) async {
      VibeL10n.setTestLocale(VibeLocale.en);
      final virtualCtrl = VibeIosVirtualMacKeyboardController(
        onModifierHoldChange: (_, __) {},
      );
      addTearDown(virtualCtrl.dispose);

      var leftClicks = 0;
      var rightClicks = 0;
      var panCount = 0;

      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData.dark(useMaterial3: true).copyWith(
            extensions: const [VibeGlassTheme.dark],
          ),
          home: Scaffold(
            body: SizedBox(
              width: 720,
              height: 360,
              child: VibeAndroidTabletopDock(
                mode: VibeAndroidTabletopPanelMode.trackpad,
                isViewOnly: true,
                onSelectMode: (_) {},
                virtualController: virtualCtrl,
                onVirtualSendKey: ({
                  required String name,
                  required bool alt,
                  required bool ctrl,
                  required bool shift,
                  required bool command,
                }) {},
                onVirtualSendString: (_) {},
                onTrackpadDelta: (_) => panCount++,
                onTrackpadLeftClick: () => leftClicks++,
                onTrackpadRightClick: () => rightClicks++,
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final surface = find.byKey(VibeAndroidTabletopDock.trackpadSurfaceKey);
      await tester.tap(surface);
      await tester.longPress(surface);
      await tester.drag(surface, const Offset(40, 20));
      await tester.pumpAndSettle();

      expect(leftClicks, 0);
      expect(rightClicks, 0);
      expect(panCount, 0);
    });
  });

  group('AND-3 Round-4 regression tests (Multi-Resume clipboard focus)', () {
    test(
        'P1-3: Multi-Resume / Notification Shade focus return syncs incremented changeCount and skips unchanged changeCount without reading clipboard',
        () async {
      var changeCount = 5;
      var clipText = 'initial text';
      var readCalls = 0;
      final sentPayloads = <String>[];
      const ch = VibeMobileHostChannel.androidHostChannel;

      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(ch, (call) async {
        switch (call.method) {
          case 'peekClipboard':
            return <String, dynamic>{
              'changeCount': changeCount,
              'hasStrings': true,
              'hasImages': false,
              'hasURLs': false,
              'hasContent': true,
              'isActive': true,
              'isRemoteWrite': false,
            };
          case 'readClipboard':
            readCalls++;
            return <String, dynamic>{
              'status': 'ok',
              'format': 'text',
              'text': clipText,
              'digest': 'digest_$changeCount',
              'byteLength': clipText.length,
              'changeCount': changeCount,
            };
          default:
            return null;
        }
      });
      addTearDown(() {
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(ch, null);
      });

      final coord = VibeIosClipboardCoordinator(
        bridge: const MethodChannelVibeIosClipboardBridge(ch),
        sendUpstreamClipboard: (jsonPayload) async {
          sentPayloads.add(jsonPayload);
        },
        isSessionReady: () => true,
        isClipboardSyncEnabled: () => true,
        isAutoClipboardSyncEnabled: () => true,
        isViewOnly: () => false,
        isClipboardPermissionAllowed: () => true,
        isKeyboardPermissionAllowed: () => true,
      );
      addTearDown(coord.dispose);

      // Initial session sync (count = 5), app remains foreground-active (Multi-Resume)
      await coord.onSessionReady();
      expect(coord.isAppForegroundActive, isTrue);
      expect(readCalls, 1);
      expect(sentPayloads.length, 1);

      // 1. Focus returns with UNCHANGED changeCount (e.g. pulled down & closed shade without copying) -> zero read!
      coord.onForegroundClipboardChanged(
        VibeIosClipboardPeek.fromMap(const {
          'type': 'clipboardFocusReady',
          'changeCount': 5,
          'hasStrings': true,
          'hasImages': false,
          'hasURLs': false,
          'hasContent': true,
          'isActive': true,
          'isRemoteWrite': false,
        }),
      );
      await Future<void>.delayed(const Duration(milliseconds: 220));
      expect(readCalls, 1);
      expect(sentPayloads.length, 1);

      // 2. User copied OTP in Split-Screen / Notification Shade while Activity stayed resumed ->
      //    focus returns with changeCount = 6 -> syncs upstream!
      changeCount = 6;
      clipText = '849201';
      coord.onForegroundClipboardChanged(
        VibeIosClipboardPeek.fromMap(const {
          'type': 'clipboardFocusReady',
          'changeCount': 6,
          'hasStrings': true,
          'hasImages': false,
          'hasURLs': false,
          'hasContent': true,
          'isActive': true,
          'isRemoteWrite': false,
        }),
      );
      await Future<void>.delayed(const Duration(milliseconds: 220));
      expect(readCalls, 2);
      expect(sentPayloads.length, 2);
      expect(jsonDecode(sentPayloads.last)['text'], '849201');
    });
  });
}
