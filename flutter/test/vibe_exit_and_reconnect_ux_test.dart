import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_hbb/common/vibe_glass/vibe_glass_dialogs.dart';
import 'package:flutter_hbb/common/vibe_glass/vibe_glass_theme.dart';
import 'package:flutter_hbb/common/vibe_glass/vibe_glass_widgets.dart';
import 'package:flutter_hbb/common/vibe_l10n/vibe_l10n.dart';
import 'package:flutter_hbb/common/vibe_reconnect_state.dart';
import 'package:flutter_hbb/desktop/widgets/vibe_reconnect_capsule.dart';
import 'package:flutter_hbb/mobile/pages/vibe_ios_remote_page.dart';
import 'package:flutter_hbb/mobile/widgets/vibe_ios_floating_mouse_overlay.dart';
import 'package:flutter_hbb/mobile/widgets/vibe_ios_reconnect_capsule.dart';
import 'package:flutter_hbb/mobile/widgets/vibe_ios_touch_controller.dart';
import 'package:flutter_test/flutter_test.dart';

Widget _wrapGlassApp(
  Widget child, {
  Brightness brightness = Brightness.dark,
  VibeLocale locale = VibeLocale.zhCn,
}) {
  VibeL10n.setTestLocale(locale);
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
  tearDown(() {
    VibeL10n.setTestLocale(null);
  });

  group('iOS Remote Exit Single-Confirmation Contract', () {
    test('shouldConfirmVibeIosRemoteExit only prompts for active established sessions',
        () {
      expect(
        shouldConfirmVibeIosRemoteExit(
          isPeerInfoSet: true,
          isWaitingForFirstImage: false,
          isReconnecting: false,
        ),
        isTrue,
      );

      // Initial connecting (PeerInfo not yet received) -> 0 prompts.
      expect(
        shouldConfirmVibeIosRemoteExit(
          isPeerInfoSet: false,
          isWaitingForFirstImage: false,
          isReconnecting: false,
        ),
        isFalse,
      );

      // Waiting for first frame -> 0 prompts.
      expect(
        shouldConfirmVibeIosRemoteExit(
          isPeerInfoSet: true,
          isWaitingForFirstImage: true,
          isReconnecting: false,
        ),
        isFalse,
      );

      // Disconnected / auto-reconnecting -> 0 prompts (matches initial connect Cancel).
      expect(
        shouldConfirmVibeIosRemoteExit(
          isPeerInfoSet: true,
          isWaitingForFirstImage: false,
          isReconnecting: true,
        ),
        isFalse,
      );
    });

    test('vibe_ios_remote_page.dart never delegates exit to legacy double-prompt clientClose',
        () {
      final source = File('lib/mobile/pages/vibe_ios_remote_page.dart')
          .readAsStringSync();
      expect(
        RegExp(r'\bclientClose\s*\(').hasMatch(source),
        isFalse,
        reason:
            'VibeIosRemotePage must route all exits through _handleExitRemote -> '
            'executeConfirmedClientClose so users never see a second legacy Close msgBox.',
      );
      expect(source.contains('executeConfirmedClientClose(gFFI)'), isTrue);
      expect(source.contains('_exitConfirmInFlight'), isTrue);
    });

    test('computeVibeIosReconnectBottomInset centers above bar, pinned strip, or open keyboard/sheet',
        () {
      // Portrait idle: bottom 4-slot bar only.
      expect(
        computeVibeIosReconnectBottomInset(
          viewportHeight: 852,
          reservedBottomHeight: 88,
          bottomPanelOcclusionHeight: 0,
          showPinnedShortcutStrip: false,
        ),
        88.0,
      );

      // Portrait with pinned shortcut strip.
      expect(
        computeVibeIosReconnectBottomInset(
          viewportHeight: 852,
          reservedBottomHeight: 88,
          bottomPanelOcclusionHeight: 0,
          showPinnedShortcutStrip: true,
          pinnedShortcutStripHeight: 40,
        ),
        128.0,
      );

      // Portrait with open soft keyboard dock (~420pt occupied).
      expect(
        computeVibeIosReconnectBottomInset(
          viewportHeight: 852,
          reservedBottomHeight: 88,
          bottomPanelOcclusionHeight: 420,
          showPinnedShortcutStrip: false,
        ),
        420.0,
      );

      // Extreme short viewport clamps so at least 150pt remains for the card.
      expect(
        computeVibeIosReconnectBottomInset(
          viewportHeight: 220,
          reservedBottomHeight: 42,
          bottomPanelOcclusionHeight: 180,
          showPinnedShortcutStrip: false,
        ),
        70.0,
      );
    });

    test('shouldShowVibeIosFloatingMouseOverlay hides floating mouse controls during reconnect',
        () {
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
          isReconnecting: false,
        ),
        isTrue,
      );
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
          isReconnecting: true,
        ),
        isFalse,
      );
    });
  });

  group('Unified Liquid Glass Reconnect Card (Initial-Connect Style Parity)', () {
    test('resolveVibeReconnectHeadline covers all states in ZH and EN', () {
      expect(
        resolveVibeReconnectHeadline(
          VibeL10n.zhCn,
          const VibeReconnectState(
            active: true,
            isConnecting: true,
            triggerReason: 'network',
          ),
        ),
        VibeL10n.zhCn.reconnectNetworkRecovering,
      );
      expect(
        resolveVibeReconnectHeadline(
          VibeL10n.en,
          const VibeReconnectState(
            active: true,
            isConnecting: true,
            triggerReason: 'wake',
          ),
        ),
        VibeL10n.en.reconnectWakeRecovering,
      );
      expect(
        resolveVibeReconnectHeadline(
          VibeL10n.zhCn,
          const VibeReconnectState(
            active: true,
            isConnecting: true,
            forceRelay: true,
          ),
        ),
        VibeL10n.zhCn.reconnectConnectingRelay,
      );
      expect(
        resolveVibeReconnectHeadline(
          VibeL10n.en,
          const VibeReconnectState(
            active: true,
            isConnecting: true,
            pendingRelaySwitch: true,
          ),
        ),
        VibeL10n.en.reconnectRelayQueued,
      );
      expect(
        resolveVibeReconnectHeadline(
          VibeL10n.zhCn,
          const VibeReconnectState(
            active: true,
            isConnecting: false,
            countdownSeconds: 4,
          ),
        ),
        VibeL10n.zhCn.reconnectCountdown(4),
      );
    });

    testWidgets(
      'VibeIosReconnectCapsule shares VibeOrbitSpinner + VibeBotBadge, enforces >=44pt touch targets, fires callbacks once, and uses zero BackdropFilter',
      (tester) async {
        await _setViewport(tester, const Size(393, 852));

        var retryTaps = 0;
        var relayTaps = 0;
        var closeTaps = 0;

        await tester.pumpWidget(
          _wrapGlassApp(
            VibeIosReconnectCapsule(
              state: const VibeReconnectState(
                active: true,
                isConnecting: false,
                countdownSeconds: 3,
                reasonText: 'Connection reset by peer',
              ),
              onRetryNow: () => retryTaps++,
              onSwitchRelay: () => relayTaps++,
              onClose: () => closeTaps++,
            ),
            brightness: Brightness.dark,
            locale: VibeLocale.zhCn,
          ),
        );
        await tester.pump();

        expect(find.byKey(VibeIosReconnectCapsule.capsuleKey), findsOneWidget);
        expect(find.byType(VibeOrbitSpinner), findsOneWidget);
        expect(find.byType(VibeBotBadge), findsOneWidget);
        expect(find.byType(BackdropFilter), findsNothing);
        expect(find.text(VibeL10n.zhCn.reconnectCountdown(3)), findsOneWidget);
        expect(find.text('Connection reset by peer'), findsOneWidget);
        expect(find.text(VibeL10n.zhCn.commonCancel), findsOneWidget);

        // Verify >= 44x44pt mobile hit targets on every interactive action.
        for (final key in const [
          VibeIosReconnectCapsule.retryButtonKey,
          VibeIosReconnectCapsule.relayButtonKey,
          VibeIosReconnectCapsule.closeButtonKey,
        ]) {
          final size = tester.getSize(find.byKey(key));
          expect(size.width, greaterThanOrEqualTo(44.0));
          expect(size.height, greaterThanOrEqualTo(44.0));
        }

        await tester.tap(find.byKey(VibeIosReconnectCapsule.retryButtonKey));
        await tester.tap(find.byKey(VibeIosReconnectCapsule.relayButtonKey));
        await tester.tap(find.byKey(VibeIosReconnectCapsule.closeButtonKey));
        await tester.pump();

        expect(retryTaps, 1);
        expect(relayTaps, 1);
        expect(closeTaps, 1);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'VibeGlassReconnectCard does not steal focus from an active IME TextField',
      (tester) async {
        await _setViewport(tester, const Size(393, 852));
        final focusNode = FocusNode();
        addTearDown(focusNode.dispose);

        await tester.pumpWidget(
          _wrapGlassApp(
            Stack(
              children: [
                TextField(focusNode: focusNode, autofocus: true),
                Positioned(
                  top: 0,
                  left: 0,
                  right: 0,
                  bottom: 420,
                  child: VibeIosReconnectCapsule(
                    state: const VibeReconnectState(
                      active: true,
                      isConnecting: true,
                      triggerReason: 'network',
                    ),
                    onRetryNow: () {},
                    onSwitchRelay: () {},
                    onClose: () {},
                  ),
                ),
              ],
            ),
            brightness: Brightness.dark,
            locale: VibeLocale.zhCn,
          ),
        );
        await tester.pump();

        expect(focusNode.hasFocus, isTrue);
        expect(
          find.text(VibeL10n.zhCn.reconnectNetworkRecovering),
          findsOneWidget,
        );
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'renders cleanly with zero overflow in short viewports (iPhone keyboard open, landscape, and macOS PiP)',
      (tester) async {
        for (final entry in const [
          (Size(393, 340), true), // iPhone portrait above open keyboard
          (Size(852, 175), true), // iPhone landscape above open keyboard
          (Size(380, 240), false), // macOS PiP mini window
        ]) {
          final size = entry.$1;
          final isIos = entry.$2;
          await _setViewport(tester, size);

          await tester.pumpWidget(
            _wrapGlassApp(
              isIos
                  ? VibeIosReconnectCapsule(
                      state: const VibeReconnectState(
                        active: true,
                        isConnecting: false,
                        countdownSeconds: 2,
                        reasonText: 'Network path switched to cellular',
                      ),
                      onRetryNow: () {},
                      onSwitchRelay: () {},
                      onClose: () {},
                    )
                  : VibeReconnectCapsule(
                      state: const VibeReconnectState(
                        active: true,
                        isConnecting: false,
                        countdownSeconds: 2,
                        reasonText: 'Network path switched to Wi-Fi',
                      ),
                      onRetryNow: () {},
                      onSwitchRelay: () {},
                      onClose: () {},
                    ),
              brightness: Brightness.dark,
              locale: VibeLocale.en,
            ),
          );
          await tester.pump();

          expect(find.byType(VibeOrbitSpinner), findsOneWidget);
          expect(find.byType(BackdropFilter), findsNothing);
          expect(tester.takeException(), isNull);
        }
      },
    );
  });
}
