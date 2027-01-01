import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_hbb/common/vibe_glass/vibe_glass_dialogs.dart';
import 'package:flutter_hbb/common/vibe_glass/vibe_glass_form_dialogs.dart';
import 'package:flutter_hbb/common/vibe_glass/vibe_glass_theme.dart';
import 'package:flutter_hbb/common/vibe_glass/vibe_takeover_dialogs.dart';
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

  group('computeVibePasswordStrengthLevel & password UI', () {
    test('classifies empty / weak / medium / strong passwords accurately', () {
      expect(computeVibePasswordStrengthLevel(''), 0);
      expect(computeVibePasswordStrengthLevel('   '), 0);
      expect(computeVibePasswordStrengthLevel('abc'), 1);
      expect(computeVibePasswordStrengthLevel('12345678'), 1);
      expect(computeVibePasswordStrengthLevel('Abc123'), 2);
      expect(computeVibePasswordStrengthLevel('abcdef12'), 2);
      expect(computeVibePasswordStrengthLevel('Vibe2026Mac'), 3);
    });

    testWidgets('renders 3-segment strength bar and rule pills in zh-CN & en',
        (tester) async {
      await tester.pumpWidget(_wrapWithTheme(
        Column(
          children: const [
            VibeGlassPasswordStrengthBar(password: 'Vibe2026Mac'),
            VibeGlassPasswordRulePills(
              items: [
                (label: 'Digit', met: true),
                (label: 'Uppercase', met: true),
                (label: 'Lowercase', met: false),
              ],
            ),
          ],
        ),
        brightness: Brightness.dark,
        locale: VibeLocale.en,
      ));
      await tester.pump();

      expect(find.text('Strong'), findsOneWidget);
      expect(find.text('Digit'), findsOneWidget);
      expect(find.text('Uppercase'), findsOneWidget);
      expect(find.text('Lowercase'), findsOneWidget);
      expect(find.byIcon(Icons.check_rounded), findsNWidgets(2));
      expect(find.byIcon(Icons.close_rounded), findsOneWidget);
      expect(find.byType(BackdropFilter), findsNothing);

      await tester.pumpWidget(_wrapWithTheme(
        const VibeGlassPasswordStrengthBar(password: 'abc'),
        brightness: Brightness.light,
        locale: VibeLocale.zhCn,
      ));
      await tester.pump();
      expect(find.text('弱'), findsOneWidget);
    });
  });

  group('VibeGlassOtpCodeInput', () {
    testWidgets('displays 6 digit slots and filters non-digits',
        (tester) async {
      final controller = TextEditingController();
      addTearDown(controller.dispose);
      String latest = '';

      await tester.pumpWidget(_wrapWithTheme(
        VibeGlassOtpCodeInput(
          controller: controller,
          onChanged: (v) => latest = v,
        ),
      ));
      await tester.pump();

      await tester.enterText(find.byType(TextField), '48a2916');
      await tester.pump();

      expect(controller.text, '482916');
      expect(latest, '482916');
      for (final d in ['4', '8', '2', '9', '1', '6']) {
        expect(find.text(d), findsOneWidget);
      }
      expect(find.byType(BackdropFilter), findsNothing);
    });

    testWidgets(
        'supports PasteTextIntent (Cmd+V) and SelectAllTextIntent (Cmd+A)',
        (tester) async {
      final controller = TextEditingController();
      addTearDown(controller.dispose);
      String latest = '';

      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        (call) async {
          if (call.method == 'Clipboard.getData') {
            return <String, dynamic>{'text': '482 916'};
          }
          return null;
        },
      );
      addTearDown(() {
        tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          SystemChannels.platform,
          null,
        );
      });

      await tester.pumpWidget(_wrapWithTheme(
        VibeGlassOtpCodeInput(
          controller: controller,
          onChanged: (v) => latest = v,
        ),
      ));
      await tester.pump();

      final focusContext = FocusManager.instance.primaryFocus!.context!;
      Actions.invoke(
        focusContext,
        const PasteTextIntent(SelectionChangedCause.keyboard),
      );
      await tester.pump();

      expect(controller.text, '482916');
      expect(latest, '482916');

      Actions.invoke(
        focusContext,
        const SelectAllTextIntent(SelectionChangedCause.keyboard),
      );
      await tester.pump();

      expect(controller.selection.baseOffset, 0);
      expect(controller.selection.extentOffset, 6);
    });
  });

  group('VibeGlassDialogShell multi-field Tab + Enter regression', () {
    testWidgets(
        'Tab between TextFields still allows Enter submit while Tab to Cancel button activates Cancel',
        (tester) async {
      final firstCtrl = TextEditingController();
      final secondCtrl = TextEditingController();
      addTearDown(firstCtrl.dispose);
      addTearDown(secondCtrl.dispose);
      var submits = 0;
      var buttonCancels = 0;

      await tester.pumpWidget(_wrapWithTheme(
        VibeGlassDialogShell(
          title: const Text('Set Password'),
          onSubmit: () => submits++,
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                controller: firstCtrl,
                autofocus: true,
                decoration: InputDecoration(
                  suffixIcon: ExcludeFocusTraversal(
                    child: IconButton(
                      icon: const Icon(Icons.visibility_off_rounded),
                      onPressed: () {},
                    ),
                  ),
                ),
              ),
              TextField(
                controller: secondCtrl,
                decoration: InputDecoration(
                  suffixIcon: ExcludeFocusTraversal(
                    child: IconButton(
                      icon: const Icon(Icons.visibility_off_rounded),
                      onPressed: () {},
                    ),
                  ),
                ),
              ),
            ],
          ),
          actions: [
            VibeGlassDialogButton(
              label: 'Cancel',
              variant: VibeGlassButtonVariant.secondary,
              onPressed: () => buttonCancels++,
            ),
            VibeGlassDialogButton(
              label: 'OK',
              variant: VibeGlassButtonVariant.primary,
              onPressed: () => submits++,
            ),
          ],
        ),
      ));
      await tester.pump();

      // Tab from first TextField directly to second TextField (skipping eye button).
      await tester.sendKeyDownEvent(LogicalKeyboardKey.tab);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.tab);
      await tester.pump();

      await tester.sendKeyDownEvent(LogicalKeyboardKey.enter);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.enter);
      await tester.pump();
      expect(submits, 1);
      expect(buttonCancels, 0);

      // Tab from second TextField to Cancel button; Enter must trigger Cancel, not submit.
      await tester.sendKeyDownEvent(LogicalKeyboardKey.tab);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.tab);
      await tester.pump();

      await tester.sendKeyDownEvent(LogicalKeyboardKey.enter);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.enter);
      await tester.pump();
      expect(submits, 1);
      expect(buttonCancels, 1);
    });
  });

  group('VibeGlassConfirmDialog', () {
    testWidgets(
        'renders checkbox, target pill, Enter submit, Esc cancel, zero BackdropFilter',
        (tester) async {
      var canceled = 0;
      var confirmed = 0;
      var checked = true;

      await tester.pumpWidget(_wrapWithTheme(
        StatefulBuilder(
          builder: (context, setState) => VibeGlassConfirmDialog(
            title: 'Disconnect all devices?',
            message: 'Closing will disconnect active sessions.',
            targetBadge: 'chunyang@MacBook-Pro (391820)',
            checkboxLabel: 'Confirm before closing multiple tabs',
            checkboxValue: checked,
            onCheckboxChanged: (v) => setState(() => checked = v),
            cancelLabel: 'Cancel',
            confirmLabel: 'Disconnect',
            confirmKey: const ValueKey('vibe-confirm-dialog-ok'),
            onCancel: () => canceled++,
            onConfirm: () => confirmed++,
          ),
        ),
        brightness: Brightness.dark,
        locale: VibeLocale.en,
      ));
      await tester.pump();

      expect(find.byType(BackdropFilter), findsNothing);
      expect(find.byType(AlertDialog), findsNothing);
      expect(find.text('chunyang@MacBook-Pro (391820)'), findsOneWidget);

      await tester.tap(find.text('Confirm before closing multiple tabs'));
      await tester.pump();
      expect(checked, isFalse);

      await tester.tap(find.byKey(const ValueKey('vibe-confirm-dialog-ok')));
      await tester.pump();
      expect(confirmed, 1);

      await tester.sendKeyDownEvent(LogicalKeyboardKey.escape);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.escape);
      await tester.pump();
      expect(canceled, 1);
    });
  });

  group('VibeGlassWaitAcceptDialog & VibeGlassRelayHintDialog', () {
    testWidgets('wait accept dialog renders progress bar and cancel action',
        (tester) async {
      var canceled = 0;
      await tester.pumpWidget(_wrapWithTheme(
        VibeGlassWaitAcceptDialog(
          title: 'Waiting for acceptance',
          message: 'Please wait for remote peer...',
          cancelLabel: 'Cancel',
          onCancel: () => canceled++,
        ),
      ));
      await tester.pump();

      expect(find.byType(VibeOrbitLinearProgress), findsOneWidget);
      expect(find.byType(BackdropFilter), findsNothing);

      await tester.tap(find.text('Cancel'));
      await tester.pump();
      expect(canceled, 1);
    });

    testWidgets('relay hint dialog exposes Close / Retry / Connect via relay',
        (tester) async {
      var closed = 0;
      var retried = 0;
      var relayed = 0;

      await tester.pumpWidget(_wrapWithTheme(
        VibeGlassRelayHintDialog(
          title: 'Direct connection slow',
          message: 'Try relay server.',
          closeLabel: 'Close',
          retryLabel: 'Retry',
          relayLabel: 'Connect via relay',
          showRelayAction: true,
          onClose: () => closed++,
          onRetry: () => retried++,
          onConnectViaRelay: () => relayed++,
        ),
        brightness: Brightness.dark,
      ));
      await tester.pump();

      expect(find.byType(BackdropFilter), findsNothing);
      await tester.tap(find.text('Close'));
      await tester.tap(find.text('Retry'));
      await tester.tap(find.text('Connect via relay'));
      await tester.pump();

      expect(closed, 1);
      expect(retried, 1);
      expect(relayed, 1);
    });
  });

  group('VibeGlassAuditNoteField', () {
    testWidgets('updates live character count as user types', (tester) async {
      final controller = TextEditingController();
      addTearDown(controller.dispose);

      await tester.pumpWidget(_wrapWithTheme(
        VibeGlassAuditNoteField(
          controller: controller,
          hintText: 'input note here',
          maxLength: 256,
        ),
      ));
      await tester.pump();
      expect(find.text('0 / 256'), findsOneWidget);

      await tester.enterText(find.byType(TextField), 'VibeRemote audit');
      await tester.pump();
      expect(find.text('16 / 256'), findsOneWidget);
    });
  });

  group('VibeGlassKeycapWell & VibeGlassErrorBanner', () {
    testWidgets(
        'renders placeholder when empty and physical keycaps with + separators when populated',
        (tester) async {
      await tester.pumpWidget(_wrapWithTheme(
        const VibeGlassKeycapWell(
          keycaps: [],
          placeholder: 'Press a shortcut combo…',
        ),
        brightness: Brightness.light,
        locale: VibeLocale.en,
      ));
      await tester.pump();
      expect(find.text('Press a shortcut combo…'), findsOneWidget);
      expect(find.byType(BackdropFilter), findsNothing);

      await tester.pumpWidget(_wrapWithTheme(
        Column(
          children: const [
            VibeGlassDialogHeader(
              icon: Icons.keyboard_rounded,
              title: 'Set shortcut: Fullscreen',
              subtitle: 'macOS',
            ),
            VibeGlassKeycapWell(
              keycaps: ['⌘', '⇧', 'F'],
              placeholder: 'Press a shortcut combo…',
              highlighted: true,
            ),
            VibeGlassErrorBanner(message: 'Incorrect password'),
          ],
        ),
        brightness: Brightness.dark,
        locale: VibeLocale.en,
      ));
      await tester.pump();

      expect(find.text('⌘'), findsOneWidget);
      expect(find.text('⇧'), findsOneWidget);
      expect(find.text('F'), findsOneWidget);
      expect(find.text('+'), findsNWidgets(2));
      expect(find.text('Incorrect password'), findsOneWidget);
      expect(find.byType(BackdropFilter), findsNothing);
    });
  });

  group('VibeTakeoverConfirmDialog (Pure Liquid Glass V2.1)', () {
    testWidgets(
        'renders amber occupied pill, neutral controller chip, and zero BackdropFilter',
        (tester) async {
      var confirmed = 0;
      var canceled = 0;

      for (final brightness in [Brightness.light, Brightness.dark]) {
        await tester.pumpWidget(_wrapWithTheme(
          VibeTakeoverConfirmDialog(
            payload: const VibeRemoteOccupiedPayload(
              count: 1,
              controllers: [
                VibeOccupiedControllerInfo(
                  name: "Chunyang's iPhone",
                  platform: 'iOS',
                ),
              ],
            ),
            onConfirm: () => confirmed++,
            onCancel: () => canceled++,
          ),
          brightness: brightness,
          locale: VibeLocale.zhCn,
        ));
        await tester.pump();

        expect(find.text('设备正在被控制'), findsOneWidget);
        expect(find.text("Chunyang's iPhone · iOS"), findsOneWidget);
        expect(find.byType(BackdropFilter), findsNothing);
      }

      await tester.tap(find.byKey(const ValueKey('vibe-takeover-confirm-btn')));
      await tester.pump();
      expect(confirmed, 1);

      await tester.tap(find.byKey(const ValueKey('vibe-takeover-cancel-btn')));
      await tester.pump();
      expect(canceled, 1);
    });
  });
}
