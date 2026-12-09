import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_hbb/common/vibe_glass/vibe_glass_dialogs.dart';
import 'package:flutter_hbb/common/vibe_glass/vibe_glass_form_dialogs.dart';
import 'package:flutter_hbb/common/vibe_glass/vibe_glass_menu.dart';
import 'package:flutter_hbb/common/vibe_glass/vibe_glass_theme.dart';
import 'package:flutter_hbb/common/vibe_l10n/vibe_l10n.dart';
import 'package:flutter_hbb/desktop/pages/terminal_tab_page.dart';
import 'package:flutter_hbb/desktop/widgets/vibe_subwindow_titlebar.dart';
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

  group('computeVibeRenameSelection', () {
    test('selects basename only for regular files with extensions', () {
      expect(
        computeVibeRenameSelection('docker-compose.yml', isDirectory: false),
        const TextSelection(baseOffset: 0, extentOffset: 14),
      );
      expect(
        computeVibeRenameSelection('archive.tar.gz', isDirectory: false),
        const TextSelection(baseOffset: 0, extentOffset: 11),
      );
    });

    test('selects full name for directories, dotfiles, and extensionless files',
        () {
      expect(
        computeVibeRenameSelection('v1.5.14', isDirectory: true),
        const TextSelection(baseOffset: 0, extentOffset: 7),
      );
      expect(
        computeVibeRenameSelection('.env', isDirectory: false),
        const TextSelection(baseOffset: 0, extentOffset: 4),
      );
      expect(
        computeVibeRenameSelection('Makefile', isDirectory: false),
        const TextSelection(baseOffset: 0, extentOffset: 8),
      );
    });
  });

  group('VibeGlassFileNameDialog (L3 · 1A & 1B)', () {
    testWidgets(
        'validates inline error without closing, clears on edit, and submits valid name',
        (tester) async {
      String? confirmed;
      bool cancelled = false;

      await tester.pumpWidget(_wrapWithTheme(
        VibeGlassFileNameDialog(
          icon: Icons.create_new_folder_rounded,
          title: 'Create Folder',
          subtitle: '~/Projects/viberemote',
          hintText: 'Please enter the folder name',
          helperText: 'Press Enter to submit · Esc to cancel',
          cancelLabel: 'Cancel',
          confirmLabel: 'Create',
          validator: (raw) =>
              raw.contains('/') ? 'Invalid folder name' : null,
          onConfirmed: (v) async => confirmed = v.trim(),
          onCancel: () => cancelled = true,
        ),
        brightness: Brightness.dark,
        locale: VibeLocale.en,
      ));
      await tester.pump();

      await tester.enterText(find.byType(TextField), 'release/v2');
      await tester.tap(find.text('Create'));
      await tester.pump();

      expect(find.text('Invalid folder name'), findsOneWidget);
      expect(confirmed, isNull);

      await tester.enterText(find.byType(TextField), 'release-v2');
      await tester.pump();
      expect(find.text('Invalid folder name'), findsNothing);

      await tester.tap(find.text('Create'));
      await tester.pump();
      expect(confirmed, 'release-v2');
      expect(cancelled, isFalse);
      expect(find.byType(BackdropFilter), findsNothing);
    });

    testWidgets('cancels cleanly on Escape key', (tester) async {
      bool cancelled = false;
      await tester.pumpWidget(_wrapWithTheme(
        VibeGlassFileNameDialog(
          icon: Icons.drive_file_rename_outline_rounded,
          title: 'Rename',
          initialText: 'docker-compose.yml',
          selectBasename: true,
          hintText: 'Rename',
          cancelLabel: 'Cancel',
          confirmLabel: 'Save',
          validator: (_) => null,
          onConfirmed: (_) async {},
          onCancel: () => cancelled = true,
        ),
      ));
      await tester.pump();

      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pump();
      expect(cancelled, isTrue);
    });
  });

  group('VibeGlassFileRemoveDialog & VibeGlassFileOverwriteDialog (L3 · 1C & 1D)',
      () {
    testWidgets('renders remove dialog path, coral warning, checkbox & confirm',
        (tester) async {
      bool remember = false;
      bool confirmed = false;

      await tester.pumpWidget(_wrapWithTheme(
        StatefulBuilder(
          builder: (context, setState) => VibeGlassFileRemoveDialog(
            title: 'Delete (1/3)',
            subtitle: context.vibeL10n.ftDialogRemoveSubtitle,
            content: 'Delete directory file?\n\n/Users/demo/build/app.dmg',
            irreversibleWarning: 'This is irreversible!',
            showCheckbox: true,
            checkboxLabel: 'Do this for all conflicts',
            checkboxValue: remember,
            onCheckboxChanged: (v) => setState(() => remember = v),
            cancelLabel: 'Cancel',
            confirmLabel: context.vibeL10n.ftDialogConfirmDeleteAction,
            onCancel: () {},
            onConfirm: () => confirmed = true,
          ),
        ),
        brightness: Brightness.dark,
        locale: VibeLocale.zhCn,
      ));
      await tester.pump();

      expect(find.text('/Users/demo/build/app.dmg'), findsOneWidget);
      expect(find.text('This is irreversible!'), findsOneWidget);
      expect(find.byType(BackdropFilter), findsNothing);

      await tester.tap(find.text('Do this for all conflicts'));
      await tester.pump();
      expect(remember, isTrue);

      await tester.tap(find.text('确认删除'));
      await tester.pump();
      expect(confirmed, isTrue);
    });

    testWidgets(
        'renders overwrite dialog identical tip, checkbox, and 3-tier actions',
        (tester) async {
      bool remember = false;
      String? action;

      await tester.pumpWidget(_wrapWithTheme(
        StatefulBuilder(
          builder: (context, setState) => VibeGlassFileOverwriteDialog(
            title: context.vibeL10n.ftDialogOverwriteTitle,
            subtitle: 'This file exists, skip or overwrite this file?',
            filePath: '/Users/demo/vibe-config.json',
            isIdentical: true,
            identicalTip: 'This file is identical',
            showCheckbox: true,
            checkboxLabel: 'Do this for all conflicts',
            checkboxValue: remember,
            onCheckboxChanged: (v) => setState(() => remember = v),
            cancelLabel: 'Cancel',
            skipLabel: 'Skip',
            overwriteLabel: 'Overwrite',
            onCancel: () => action = 'cancel',
            onSkip: () => action = 'skip',
            onOverwrite: () => action = 'overwrite',
          ),
        ),
        locale: VibeLocale.en,
      ));
      await tester.pump();

      expect(find.text('/Users/demo/vibe-config.json'), findsOneWidget);
      expect(find.text('This file is identical'), findsOneWidget);
      expect(find.byType(BackdropFilter), findsNothing);

      await tester.tap(find.text('Do this for all conflicts'));
      await tester.pump();
      expect(remember, isTrue);

      await tester.tap(find.text('Skip'));
      await tester.pump();
      expect(action, 'skip');

      await tester.tap(find.text('Overwrite'));
      await tester.pump();
      expect(action, 'overwrite');

      await tester.tap(find.text('Cancel'));
      await tester.pump();
      expect(action, 'cancel');
    });
  });

  group('showVibeGlassContextMenu & VibeGlassMenuPanel (L3 · Panel 02)', () {
    testWidgets(
        'opens clamped menu, fires item & toggle callbacks, and dismisses on Esc',
        (tester) async {
      bool actionFired = false;
      bool disabledFired = false;
      bool toggleValue = false;

      await tester.pumpWidget(_wrapWithTheme(
        Builder(
          builder: (context) => Center(
            child: ElevatedButton(
              onPressed: () {
                showVibeGlassContextMenu(
                  context: context,
                  globalPosition: const Offset(780, 580),
                  entries: [
                    VibeGlassMenuToggleItem(
                      label: 'Keep terminal sessions on disconnect',
                      icon: Icons.terminal_rounded,
                      value: toggleValue,
                      style: VibeGlassMenuToggleStyle.switchPill,
                      dismissOnTap: false,
                      onChanged: (next) => toggleValue = next,
                    ),
                    const VibeGlassMenuDivider(),
                    VibeGlassMenuItem(
                      label: 'Copy Fingerprint',
                      icon: Icons.fingerprint_rounded,
                      trailingLabel: 'SHA-256',
                      onTap: () => actionFired = true,
                    ),
                    VibeGlassMenuItem(
                      label: 'Delete Selected',
                      icon: Icons.delete_outline_rounded,
                      danger: true,
                      enabled: false,
                      onTap: () => disabledFired = true,
                    ),
                  ],
                );
              },
              child: const Text('Open Menu'),
            ),
          ),
        ),
        brightness: Brightness.dark,
        locale: VibeLocale.en,
      ));
      await tester.pumpAndSettle();

      await tester.tap(find.text('Open Menu'));
      await tester.pumpAndSettle();

      expect(find.text('Keep terminal sessions on disconnect'), findsOneWidget);
      expect(find.text('SHA-256'), findsOneWidget);
      expect(find.byType(BackdropFilter), findsNothing);

      // Disabled danger item ignores taps and does not dismiss.
      await tester.tap(find.text('Delete Selected'));
      await tester.pump();
      expect(disabledFired, isFalse);
      expect(find.text('Copy Fingerprint'), findsOneWidget);

      // Persistent switch item toggles without dismissing.
      await tester.tap(find.text('Keep terminal sessions on disconnect'));
      await tester.pump();
      expect(toggleValue, isTrue);
      expect(find.text('Copy Fingerprint'), findsOneWidget);

      // Normal item fires callback and dismisses route.
      await tester.tap(find.text('Copy Fingerprint'));
      await tester.pumpAndSettle();
      expect(actionFired, isTrue);
      expect(find.text('Copy Fingerprint'), findsNothing);

      // Re-open and dismiss with Escape.
      await tester.tap(find.text('Open Menu'));
      await tester.pumpAndSettle();
      expect(find.text('Copy Fingerprint'), findsOneWidget);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(find.text('Copy Fingerprint'), findsNothing);

      // Re-open and dismiss via secondary-click on outside barrier (native macOS NSMenu feel).
      await tester.tap(find.text('Open Menu'));
      await tester.pumpAndSettle();
      expect(find.text('Copy Fingerprint'), findsOneWidget);
      final gesture = await tester.startGesture(
        const Offset(20, 20),
        kind: PointerDeviceKind.mouse,
        buttons: kSecondaryMouseButton,
      );
      await gesture.up();
      await tester.pumpAndSettle();
      expect(find.text('Copy Fingerprint'), findsNothing);
    });

    testWidgets('reverts toggle state if async onChanged throws',
        (tester) async {
      await tester.pumpWidget(_wrapWithTheme(
        VibeGlassMenuPanel(
          entries: [
            VibeGlassMenuToggleItem(
              label: 'Show Hidden Files',
              icon: Icons.visibility_outlined,
              value: false,
              style: VibeGlassMenuToggleStyle.checkmark,
              dismissOnTap: false,
              onChanged: (_) async => throw StateError('simulated error'),
            ),
          ],
        ),
      ));
      await tester.pump();

      expect(find.byIcon(Icons.check_rounded), findsNothing);
      await tester.tap(find.text('Show Hidden Files'));
      await tester.pumpAndSettle();
      expect(find.byIcon(Icons.check_rounded), findsNothing);
    });
  });

  group('VibeGlassTerminalClipboardNotice (L3 · Panel 03)', () {
    testWidgets('renders persistent and single-shot modes in zh-CN & en',
        (tester) async {
      String? picked;

      await tester.pumpWidget(_wrapWithTheme(
        VibeGlassTerminalClipboardNotice(
          message: 'Terminal wants clipboard access.',
          persistAllowed: true,
          canClaimAction: true,
          onPositive: () => picked = 'allow',
          onNegative: () => picked = 'decline',
        ),
        brightness: Brightness.dark,
        locale: VibeLocale.zhCn,
      ));
      await tester.pump();

      expect(find.text('OSC52'), findsOneWidget);
      expect(find.text('允许'), findsOneWidget);
      expect(find.text('拒绝'), findsOneWidget);
      expect(find.byType(BackdropFilter), findsNothing);

      await tester.tap(find.text('允许'));
      await tester.pump();
      expect(picked, 'allow');

      await tester.pumpWidget(_wrapWithTheme(
        VibeGlassTerminalClipboardNotice(
          message: 'Terminal wants clipboard access.',
          persistAllowed: false,
          canClaimAction: false,
          onPositive: () => picked = 'copy',
          onNegative: () => picked = 'dismiss',
        ),
        brightness: Brightness.light,
        locale: VibeLocale.en,
      ));
      await tester.pump();

      expect(find.text('Copy Once'), findsOneWidget);
      expect(find.text('Dismiss'), findsOneWidget);
      // Disabled when canClaimAction is false.
      await tester.tap(find.text('Copy Once'));
      await tester.pump();
      expect(picked, 'allow');
    });

    testWidgets(
        'overlay wrapper clears 48px VibeSubWindowTitleBar by 12px and keeps titlebar clickable',
        (tester) async {
      bool titlebarTapped = false;
      expect(
        kVibeTerminalClipboardNoticeTopClearance,
        greaterThanOrEqualTo(kVibeSubWindowTitleBarHeight + 12.0),
      );

      await tester.pumpWidget(_wrapWithTheme(
        Stack(
          children: [
            Positioned(
              left: 0,
              right: 0,
              top: 0,
              height: kVibeSubWindowTitleBarHeight,
              child: Center(
                child: TextButton(
                  onPressed: () => titlebarTapped = true,
                  child: const Text('Titlebar Tab'),
                ),
              ),
            ),
            Align(
              alignment: Alignment.topCenter,
              child: buildVibeTerminalClipboardNoticeOverlay(
                message: 'Terminal wants clipboard access.',
                persistAllowed: true,
                canClaimAction: true,
                onPositive: () {},
                onNegative: () {},
              ),
            ),
          ],
        ),
        brightness: Brightness.dark,
        locale: VibeLocale.en,
      ));
      await tester.pump();

      final noticeRect =
          tester.getRect(find.byType(VibeGlassTerminalClipboardNotice));
      expect(
        noticeRect.top,
        greaterThanOrEqualTo(kVibeSubWindowTitleBarHeight + 12.0),
      );
      expect(noticeRect.height, lessThan(200));

      // Titlebar area (y = 0..48px) must remain unobstructed and clickable.
      await tester.tap(find.text('Titlebar Tab'));
      await tester.pump();
      expect(titlebarTapped, isTrue);
    });
  });
}
