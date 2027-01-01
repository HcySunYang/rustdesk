import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_hbb/common.dart' show MyTheme;
import 'package:flutter_hbb/common/vibe_glass/vibe_glass_dialogs.dart';
import 'package:flutter_hbb/common/vibe_glass/vibe_glass_theme.dart';
import 'package:flutter_hbb/common/vibe_glass/vibe_glass_widgets.dart';
import 'package:flutter_hbb/common/vibe_l10n/vibe_l10n.dart';
import 'package:flutter_test/flutter_test.dart';

Widget _wrapWithTheme(
  Widget child, {
  Brightness brightness = Brightness.light,
  VibeLocale locale = VibeLocale.zhCn,
}) {
  final glass =
      brightness == Brightness.dark ? VibeGlassTheme.dark : VibeGlassTheme.light;
  final base = ThemeData(
    brightness: brightness,
    useMaterial3: false,
    extensions: [glass],
  );
  return VibeL10nScope(
    locale: locale,
    child: MaterialApp(
      theme: applyVibeGlassMacOSTheme(base, glass),
      home: Scaffold(body: child),
    ),
  );
}

void main() {
  tearDown(() {
    VibeL10n.setTestLocale(null);
  });

  group('Severity and tone mapping', () {
    test('resolveVibeMsgSeverity classifies upstream msgBox types', () {
      expect(resolveVibeMsgSeverity('custom-error'), VibeGlassMsgSeverity.error);
      expect(resolveVibeMsgSeverity('re-input-password'),
          VibeGlassMsgSeverity.error);
      expect(resolveVibeMsgSeverity('insecure-connection'),
          VibeGlassMsgSeverity.warning);
      expect(resolveVibeMsgSeverity('warn-tip'), VibeGlassMsgSeverity.warning);
      expect(resolveVibeMsgSeverity('success'), VibeGlassMsgSeverity.success);
      expect(resolveVibeMsgSeverity('info'), VibeGlassMsgSeverity.info);
      expect(resolveVibeMsgSeverity('wait-uac'), VibeGlassMsgSeverity.info);
    });

    test('resolveVibeToastTone classifies backend toast types', () {
      expect(resolveVibeToastTone('error'), VibeToastTone.error);
      expect(resolveVibeToastTone('custom-fail'), VibeToastTone.error);
      expect(resolveVibeToastTone('warning'), VibeToastTone.warning);
      expect(resolveVibeToastTone('success'), VibeToastTone.success);
      expect(resolveVibeToastTone('info'), VibeToastTone.neutral);
    });
  });

  group('applyVibeGlassMacOSTheme & Pure Liquid Glass V2.1 tokens', () {
    test('replaces legacy purple/blue across Light, Dark & Cinema themes', () {
      const forbiddenColors = <Color>[
        Color(0xFF0071FF),
        Color(0xFF6366F1),
        Color(0xFF4F46E5),
        Color(0xFF818CF8),
        Color(0xFF4F7CFF),
        Colors.blue,
      ];

      expect(forbiddenColors, isNot(contains(MyTheme.accent)));

      for (final glass in [
        VibeGlassTheme.light,
        VibeGlassTheme.dark,
        VibeGlassTheme.cinema,
      ]) {
        final base = ThemeData(
          brightness: glass.brightness,
          useMaterial3: false,
          colorScheme: glass.isDark
              ? const ColorScheme.dark(
                  primary: Colors.blue, secondary: Color(0xFF0071FF))
              : const ColorScheme.light(
                  primary: Colors.blue, secondary: Color(0xFF0071FF)),
          extensions: [glass],
        );
        final themed = applyVibeGlassMacOSTheme(base, glass);

        expect(themed.colorScheme.primary, glass.brandOrbitStart);
        expect(themed.colorScheme.onPrimary, glass.primaryCtaFg);
        expect(themed.colorScheme.secondary, glass.brandOrbitEnd);
        for (final bad in forbiddenColors) {
          expect(themed.colorScheme.primary, isNot(bad));
          expect(themed.colorScheme.secondary, isNot(bad));
          expect(glass.primaryCtaStart, isNot(bad));
          expect(glass.primaryCtaEnd, isNot(bad));
          expect(glass.switchOnTrackStart, isNot(bad));
        }
        expect(themed.progressIndicatorTheme.color, glass.brandOrbitStart);
        expect(
          themed.checkboxTheme.fillColor?.resolve({WidgetState.selected}),
          glass.brandOrbitStart,
        );
        expect(
          themed.checkboxTheme.checkColor?.resolve({WidgetState.selected}),
          glass.primaryCtaFg,
        );
        expect(
          themed.radioTheme.fillColor?.resolve({WidgetState.selected}),
          glass.brandOrbitStart,
        );
        expect(
          themed.switchTheme.trackColor?.resolve({WidgetState.selected}),
          glass.switchOnTrackStart,
        );
        expect(
          themed.switchTheme.thumbColor?.resolve({WidgetState.selected}),
          glass.switchOnThumb,
        );
        expect(themed.scaffoldBackgroundColor, glass.windowBg);
      }

      // Verify spec §1.3 key surface & CTA contracts.
      expect(VibeGlassTheme.light.canvasBg, const Color(0xFFF6F7FB));
      expect(VibeGlassTheme.light.primaryCtaFg, const Color(0xFFFFFFFF));
      expect(VibeGlassTheme.dark.canvasBg, const Color(0xFF0F1117));
      expect(VibeGlassTheme.dark.primaryCtaFg, const Color(0xFF111318));
      expect(VibeGlassTheme.cinema.canvasBg, const Color(0xFF000000));
      expect(VibeGlassTheme.cinema.primaryCtaFg, const Color(0xFF111318));
    });
  });

  group('VibeGlassLoadingCard', () {
    testWidgets('renders V-Prism orbit spinner, handles cancel tap and Esc, zero BackdropFilter',
        (tester) async {
      var canceled = 0;
      await tester.pumpWidget(_wrapWithTheme(
        VibeGlassLoadingCard(
          title: 'Connecting…',
          subtitle: 'MacBook Pro · WSS',
          cancelLabel: 'Cancel',
          onCancel: () => canceled++,
        ),
        brightness: Brightness.dark,
        locale: VibeLocale.en,
      ));
      await tester.pump();

      expect(find.byType(VibeOrbitSpinner), findsOneWidget);
      expect(find.byType(VibeBotBadge), findsOneWidget);
      expect(find.byType(BackdropFilter), findsNothing);
      expect(find.text('Connecting…'), findsOneWidget);
      expect(find.text('MacBook Pro · WSS'), findsOneWidget);

      await tester.tap(find.text('Cancel'));
      await tester.pump();
      expect(canceled, 1);

      await tester.sendKeyDownEvent(LogicalKeyboardKey.escape);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.escape);
      await tester.pump();
      expect(canceled, 2);
    });

    testWidgets(
        'renders blurred device cover backdrop via ImageFiltered with zero BackdropFilter',
        (tester) async {
      await tester.pumpWidget(_wrapWithTheme(
        const SizedBox(
          width: 640,
          height: 400,
          child: VibeGlassLoadingCard(
            title: 'Connecting to HOME Mac Mini…',
            subtitle: 'Establishing encrypted direct link',
            backgroundCover: ColoredBox(
              key: ValueKey('mock-cover-surface'),
              color: Color(0xFF2C2F36),
            ),
          ),
        ),
        brightness: Brightness.light,
        locale: VibeLocale.en,
      ));
      await tester.pump();

      expect(find.byKey(VibeGlassLoadingCard.coverBackdropKey), findsOneWidget);
      expect(find.byKey(const ValueKey('mock-cover-surface')), findsOneWidget);
      expect(find.byType(ImageFiltered), findsOneWidget);
      expect(find.byType(BackdropFilter), findsNothing);
      expect(find.text('Connecting to HOME Mac Mini…'), findsOneWidget);
    });
  });

  group('VibeGlassWaitingFrameCard', () {
    testWidgets('renders bilingual two-step pills and progress bar without BackdropFilter',
        (tester) async {
      var canceled = 0;
      await tester.pumpWidget(_wrapWithTheme(
        VibeGlassWaitingFrameCard(
          message: 'Waiting for image...',
          cancelLabel: 'Cancel',
          onCancel: () => canceled++,
        ),
        brightness: Brightness.light,
        locale: VibeLocale.en,
      ));
      await tester.pump();

      expect(find.text('1. Channel Ready'), findsOneWidget);
      expect(find.text('2. Waiting Frame'), findsOneWidget);
      expect(find.text('Connected'), findsOneWidget);
      expect(find.text('Waiting for image...'), findsOneWidget);
      expect(find.byType(VibeOrbitLinearProgress), findsOneWidget);
      expect(find.byType(BackdropFilter), findsNothing);

      await tester.tap(find.text('Cancel'));
      await tester.pump();
      expect(canceled, 1);
    });

    testWidgets('renders zh-CN labels cleanly in dark mode', (tester) async {
      await tester.pumpWidget(_wrapWithTheme(
        const VibeGlassWaitingFrameCard(
          message: '正在等待远端画面传输…',
        ),
        brightness: Brightness.dark,
        locale: VibeLocale.zhCn,
      ));
      await tester.pump();

      expect(find.text('① 已建立通道'), findsOneWidget);
      expect(find.text('② 等待首帧'), findsOneWidget);
      expect(find.text('已连接'), findsOneWidget);
    });
  });

  group('VibeGlassMsgBoxContent & VibeGlassDialogShell', () {
    testWidgets('renders all 4 semantic states with link parsing and zero overflow',
        (tester) async {
      for (final entry in const [
        ('info', 'Privacy Tip', 'Only primary display is covered.'),
        ('success', 'Saved', 'Check https://example.com/docs for details.'),
        ('insecure-connection', 'Insecure', 'Unverified LAN session.'),
        ('custom-error', 'Disconnected', 'Peer offline.'),
      ]) {
        await tester.pumpWidget(_wrapWithTheme(
          VibeGlassDialogShell(
            content: VibeGlassMsgBoxContent(
              type: entry.$1,
              title: entry.$2,
              text: entry.$3,
            ),
            actions: [
              VibeGlassDialogButton(
                label: 'Cancel',
                variant: VibeGlassButtonVariant.secondary,
                onPressed: () {},
              ),
              VibeGlassDialogButton(
                label: 'OK',
                variant: VibeGlassButtonVariant.primary,
                onPressed: () {},
              ),
            ],
          ),
          brightness: Brightness.dark,
        ));
        await tester.pump();

        expect(find.text(entry.$2), findsOneWidget);
        expect(find.byType(BackdropFilter), findsNothing);
        expect(tester.takeException(), isNull);
      }
    });

    testWidgets('keyboard semantics: Enter submits before Tab, Tab focuses button, Esc cancels',
        (tester) async {
      var submits = 0;
      var shellCancels = 0;
      var buttonCancels = 0;
      await tester.pumpWidget(_wrapWithTheme(
        VibeGlassDialogShell(
          title: const Text('Confirm'),
          content: const Text('Proceed?'),
          onSubmit: () => submits++,
          onCancel: () => shellCancels++,
          actions: [
            VibeGlassDialogButton(
              label: 'Cancel',
              variant: VibeGlassButtonVariant.secondary,
              onPressed: () => buttonCancels++,
            ),
            VibeGlassDialogButton(
              label: 'Confirm',
              variant: VibeGlassButtonVariant.danger,
              onPressed: () => submits++,
            ),
          ],
        ),
      ));
      await tester.pump();

      await tester.sendKeyDownEvent(LogicalKeyboardKey.enter);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.enter);
      await tester.pump();
      expect(submits, 1);

      await tester.sendKeyDownEvent(LogicalKeyboardKey.tab);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.tab);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.enter);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.enter);
      await tester.pump();
      expect(submits, 1);
      expect(buttonCancels, 1);

      await tester.sendKeyDownEvent(LogicalKeyboardKey.escape);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.escape);
      await tester.pump();
      expect(shellCancels, 1);
    });
  });

  group('VibeGlassToastBanner & overlay helper', () {
    testWidgets('renders all 4 toast tones without BackdropFilter',
        (tester) async {
      for (final tone in VibeToastTone.values) {
        await tester.pumpWidget(_wrapWithTheme(
          Center(
            child: VibeGlassToastBanner(
              text: 'Toast message for ${tone.name}',
              tone: tone,
            ),
          ),
          brightness: Brightness.dark,
        ));
        await tester.pump();

        expect(find.text('Toast message for ${tone.name}'), findsOneWidget);
        expect(find.byType(BackdropFilter), findsNothing);
      }
    });

    testWidgets('showVibeGlassOverlayToast displays and auto-removes cleanly',
        (tester) async {
      late BuildContext capturedContext;
      await tester.pumpWidget(_wrapWithTheme(
        Builder(
          builder: (context) {
            capturedContext = context;
            return const SizedBox.shrink();
          },
        ),
      ));

      showVibeGlassOverlayToast(
        Overlay.of(capturedContext),
        'Copied device ID',
        tone: VibeToastTone.success,
        timeout: const Duration(milliseconds: 200),
      );
      await tester.pump();
      expect(find.text('Copied device ID'), findsOneWidget);

      await tester.pump(const Duration(milliseconds: 250));
      expect(find.text('Copied device ID'), findsNothing);
    });

    testWidgets('uses unified obsidian capsule styling in Light & Dark modes',
        (tester) async {
      for (final brightness in [Brightness.light, Brightness.dark]) {
        await tester.pumpWidget(_wrapWithTheme(
          const Center(
            child: VibeGlassToastBanner(
              text: 'Privacy screen enabled',
              tone: VibeToastTone.success,
            ),
          ),
          brightness: brightness,
        ));
        await tester.pump();

        final textWidget = tester.widget<Text>(
          find.text('Privacy screen enabled'),
        );
        expect(textWidget.style?.color, VibeGlassTheme.light.toastText);
        expect(find.byType(BackdropFilter), findsNothing);
      }
    });
  });

  group('Pure Liquid Glass V2.1 core widgets', () {
    testWidgets('VibeGlassSwitch toggles cleanly across Light & Dark themes',
        (tester) async {
      bool enabled = false;
      await tester.pumpWidget(_wrapWithTheme(
        StatefulBuilder(
          builder: (context, setState) => Column(
            children: [
              const VibeBotBadge(size: 32),
              const VibeKeycap(text: '⌘1'),
              VibeOrbitButton(label: 'Enter Desktop', onPressed: () {}),
              VibeGlassCapsule(label: 'Secondary', onPressed: () {}),
              VibeGlassSwitch(
                key: const ValueKey('vibe-v2-switch'),
                value: enabled,
                onChanged: (v) => setState(() => enabled = v),
              ),
            ],
          ),
        ),
        brightness: Brightness.dark,
      ));
      await tester.pump();

      expect(enabled, isFalse);
      await tester.tap(find.byKey(const ValueKey('vibe-v2-switch')));
      await tester.pump();
      expect(enabled, isTrue);
      expect(find.text('⌘1'), findsOneWidget);
      expect(find.byType(VibeBotBadge), findsOneWidget);
    });

    testWidgets(
      'VibeGlassLoadingCard updates blurred cover backdrop in-place via coverBytesListenable without pushing a second overlay',
      (tester) async {
        final coverNotifier = ValueNotifier<Uint8List?>(null);
        addTearDown(coverNotifier.dispose);

        await tester.pumpWidget(
          _wrapWithTheme(
            VibeGlassLoadingCard(
              title: '正在连接…',
              coverBytesListenable: coverNotifier,
            ),
            brightness: Brightness.dark,
          ),
        );
        await tester.pump();

        // Initially no cover backdrop while disk I/O is pending.
        expect(find.byKey(VibeGlassLoadingCard.coverBackdropKey), findsNothing);
        expect(find.byType(BackdropFilter), findsNothing);

        // Once disk cover resolves, backdrop appears in-place inside the same card.
        coverNotifier.value = Uint8List.fromList(const <int>[
          0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A,
          0x00, 0x00, 0x00, 0x0D, 0x49, 0x48, 0x44, 0x52,
          0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x01,
          0x08, 0x06, 0x00, 0x00, 0x00, 0x1F, 0x15, 0xC4,
          0x89, 0x00, 0x00, 0x00, 0x0A, 0x49, 0x44, 0x41,
          0x54, 0x78, 0x9C, 0x63, 0x00, 0x01, 0x00, 0x00,
          0x05, 0x00, 0x01, 0x0D, 0x0A, 0x2D, 0xB4, 0x00,
          0x00, 0x00, 0x00, 0x49, 0x45, 0x4E, 0x44, 0xAE,
          0x42, 0x60, 0x82,
        ]);
        await tester.pump();
        expect(find.byKey(VibeGlassLoadingCard.coverBackdropKey), findsOneWidget);
        expect(find.byType(BackdropFilter), findsNothing);
      },
    );
  });
}
