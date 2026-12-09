import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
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

  group('applyVibeGlassMacOSTheme', () {
    test('replaces legacy #0071FF / Colors.blue across Light & Dark themes',
        () {
      const legacyBlue = Color(0xFF0071FF);
      for (final glass in [VibeGlassTheme.light, VibeGlassTheme.dark]) {
        final base = ThemeData(
          brightness: glass.brightness,
          useMaterial3: false,
          colorScheme: glass.isDark
              ? const ColorScheme.dark(
                  primary: Colors.blue, secondary: legacyBlue)
              : const ColorScheme.light(
                  primary: Colors.blue, secondary: legacyBlue),
          extensions: [glass],
        );
        final themed = applyVibeGlassMacOSTheme(base, glass);

        expect(themed.colorScheme.primary, glass.brandOrbitStart);
        expect(themed.colorScheme.secondary, glass.brandOrbitEnd);
        expect(themed.colorScheme.primary, isNot(Colors.blue));
        expect(themed.colorScheme.secondary, isNot(legacyBlue));
        expect(themed.progressIndicatorTheme.color, glass.brandOrbitStart);
        expect(
          themed.checkboxTheme.fillColor?.resolve({WidgetState.selected}),
          glass.brandOrbitStart,
        );
        expect(
          themed.radioTheme.fillColor?.resolve({WidgetState.selected}),
          glass.brandOrbitStart,
        );
        expect(
          themed.switchTheme.trackColor?.resolve({WidgetState.selected}),
          glass.brandOrbitStart,
        );
        expect(themed.scaffoldBackgroundColor, glass.windowBg);
      }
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
  });
}
