import 'dart:async';
import 'dart:convert';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_hbb/common/vibe_display_utils.dart';
import 'package:flutter_hbb/common/vibe_glass/vibe_glass_theme.dart';
import 'package:flutter_hbb/common/vibe_l10n/vibe_l10n.dart';
import 'package:flutter_hbb/consts.dart';
import 'package:flutter_hbb/mobile/pages/vibe_ios_remote_page.dart';
import 'package:flutter_hbb/mobile/widgets/vibe_ios_combo_editor_sheet.dart';
import 'package:flutter_hbb/mobile/widgets/vibe_ios_direct_ime_controller.dart';
import 'package:flutter_hbb/mobile/widgets/vibe_ios_floating_mouse_overlay.dart';
import 'package:flutter_hbb/mobile/widgets/vibe_ios_keyboard_dock.dart';
import 'package:flutter_hbb/mobile/widgets/vibe_ios_quick_shortcut_strip.dart';
import 'package:flutter_hbb/mobile/widgets/vibe_ios_virtual_mac_keyboard.dart';
import 'package:flutter_hbb/models/model.dart';
import 'package:flutter_test/flutter_test.dart';

Widget _wrapDarkroomApp(
  Widget child, {
  Size size = const Size(393, 852),
  EdgeInsets padding = EdgeInsets.zero,
  EdgeInsets viewInsets = EdgeInsets.zero,
}) {
  return MaterialApp(
    theme: ThemeData(
      brightness: Brightness.dark,
      extensions: const [VibeGlassTheme.dark],
    ),
    home: MediaQuery(
      data: MediaQueryData(
        size: size,
        padding: padding,
        viewInsets: viewInsets,
      ),
      child: Scaffold(
        backgroundColor: Colors.black,
        body: child,
      ),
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

void main() {
  tearDown(() {
    VibeL10n.setTestLocale(null);
  });

  // -------------------------------------------------------------------------
  // 1-3. Direct-Cursor IME Engine (Composing Gate, 30x Backspace, Mixed Text)
  // -------------------------------------------------------------------------
  group('VibeIosDirectImeController', () {
    test(
        'Sogou 9-key / Apple Pinyin multi-step composing emits 0 pinyin leakage and commits atomically',
        () {
      final events = <String>[];
      final ime = VibeIosDirectImeController(
        onSendKey: (k) => events.add('key:$k'),
        onSendString: (s) => events.add('str:$s'),
      );
      addTearDown(ime.dispose);

      // Step 1-3: user types pinyin "ni hao" inside composing range -> 0 leaks.
      ime.textController.value = const TextEditingValue(
        text: '${kVibeIosDirectImeSentinel}n',
        selection: TextSelection.collapsed(offset: 17),
        composing: TextRange(start: 16, end: 17),
      );
      ime.textController.value = const TextEditingValue(
        text: '${kVibeIosDirectImeSentinel}ni',
        selection: TextSelection.collapsed(offset: 18),
        composing: TextRange(start: 16, end: 18),
      );
      ime.textController.value = const TextEditingValue(
        text: '${kVibeIosDirectImeSentinel}ni hao',
        selection: TextSelection.collapsed(offset: 22),
        composing: TextRange(start: 16, end: 22),
      );
      expect(events, isEmpty);

      // Step 4: partial candidate commit ("你") while "hao" remains composing.
      ime.textController.value = const TextEditingValue(
        text: '$kVibeIosDirectImeSentinel你hao',
        selection: TextSelection.collapsed(offset: 20),
        composing: TextRange(start: 17, end: 20),
      );
      expect(events, ['str:你']);

      // Step 5: final candidate commit ("好"), composing collapses.
      ime.textController.value = const TextEditingValue(
        text: '$kVibeIosDirectImeSentinel你好',
        selection: TextSelection.collapsed(offset: 18),
        composing: TextRange.empty,
      );
      expect(events, ['str:你', 'str:好']);

      // Step 6: full sentence commit in one shot.
      events.clear();
      ime.textController.value = const TextEditingValue(
        text: '$kVibeIosDirectImeSentinel你好，世界！',
        selection: TextSelection.collapsed(offset: 22),
        composing: TextRange.empty,
      );
      expect(events, ['str:，世界！']);
    });

    test(
        '30 consecutive backspaces via 16-char sentinel refill emit exactly 30 VK_BACK without hitting empty buffer',
        () {
      final keys = <String>[];
      final strings = <String>[];
      final ime = VibeIosDirectImeController(
        onSendKey: keys.add,
        onSendString: strings.add,
      );
      addTearDown(ime.dispose);

      for (var i = 0; i < 30; i++) {
        final cur = ime.textController.text;
        expect(cur.length, greaterThanOrEqualTo(kVibeIosDirectImeMinBufferLength));
        final next = cur.substring(0, cur.length - 1);
        ime.textController.value = TextEditingValue(
          text: next,
          selection: TextSelection.collapsed(offset: next.length),
          composing: TextRange.empty,
        );
      }

      expect(keys.length, 30);
      expect(keys.every((k) => k == 'VK_BACK'), isTrue);
      expect(strings, isEmpty);
      expect(
        ime.textController.text.length,
        greaterThanOrEqualTo(kVibeIosDirectImeMinBufferLength),
      );
    });

    test(
        'mixed Chinese/English, multiline \\n, \\t, single space, high-watermark refill & input guard',
        () {
      final events = <String>[];
      var allowed = true;
      final ime = VibeIosDirectImeController(
        onSendKey: (k) => events.add('key:$k'),
        onSendString: (s) => events.add('str:$s'),
        isInputAllowed: () => allowed,
      );
      addTearDown(ime.dispose);

      // Single space -> VK_SPACE
      ime.textController.value = const TextEditingValue(
        text: '$kVibeIosDirectImeSentinel ',
        selection: TextSelection.collapsed(offset: 17),
      );
      expect(events, ['key:VK_SPACE']);

      // Mixed Chinese/English + \n + \t
      events.clear();
      final payload = '重构 API\n\tconst x = 1;\r\n完成';
      final nextText = '${ime.textController.text}$payload';
      ime.textController.value = TextEditingValue(
        text: nextText,
        selection: TextSelection.collapsed(offset: nextText.length),
      );
      expect(events, [
        'str:重构 API',
        'key:VK_RETURN',
        'key:VK_TAB',
        'str:const x = 1;',
        'key:VK_RETURN',
        'str:完成',
      ]);

      // Exceeding max watermark (64 chars) silently refills to 16-char sentinel.
      events.clear();
      final longChunk = 'a' * 60;
      final overflowText = '${ime.textController.text}$longChunk';
      ime.textController.value = TextEditingValue(
        text: overflowText,
        selection: TextSelection.collapsed(offset: overflowText.length),
      );
      expect(events, ['str:$longChunk']);
      expect(ime.textController.text, kVibeIosDirectImeSentinel);
      expect(ime.textController.selection.baseOffset, kVibeIosDirectImeSentinelLength);

      // Blocked when input is disallowed (viewOnly).
      events.clear();
      allowed = false;
      ime.textController.value = const TextEditingValue(
        text: '${kVibeIosDirectImeSentinel}blocked',
        selection: TextSelection.collapsed(offset: 23),
      );
      expect(events, isEmpty);

      // Reset restores sentinel cleanly with 0 emitted events.
      allowed = true;
      ime.reset();
      expect(ime.textController.text, kVibeIosDirectImeSentinel);
      expect(events, isEmpty);
    });
  });

  // -------------------------------------------------------------------------
  // 4-7. 2-Page Virtual Mac Keyboard (Symbols, Modifiers, Page 2, Repeat)
  // -------------------------------------------------------------------------
  group('VibeIosVirtualMacKeyboard', () {
    testWidgets(
        'Page 1 dual-legend symbols/digits, Shift highlight, and non-shift modifier base keyCodes',
        (tester) async {
      VibeL10n.setTestLocale(VibeLocale.zhCn);
      await _setViewport(tester, const Size(393, 852));

      final controller = VibeIosVirtualMacKeyboardController();
      addTearDown(controller.dispose);
      final keys = <({String name, bool ctrl, bool shift, bool alt, bool cmd})>[];
      final strings = <String>[];

      await tester.pumpWidget(
        _wrapDarkroomApp(
          Align(
            alignment: Alignment.bottomCenter,
            child: VibeIosVirtualMacKeyboard(
              controller: controller,
              onSendKey: ({
                required name,
                required ctrl,
                required shift,
                required alt,
                required command,
              }) =>
                  keys.add((
                name: name,
                ctrl: ctrl,
                shift: shift,
                alt: alt,
                cmd: command,
              )),
              onSendString: strings.add,
            ),
          ),
        ),
      );
      await tester.pump();

      // Enable Combo Lock + Shift to verify all 10 shifted symbols & 10 shifted digits.
      await tester.tap(find.byKey(VibeIosVirtualMacKeyboard.comboLockKey));
      await tester.tap(find.byKey(VibeIosVirtualMacKeyboard.modShiftKey));
      await tester.pump();
      expect(controller.isShiftOnly, isTrue);

      // Upper legend highlights in accent #4F7CFF when Shift-only is active.
      final underscoreText = tester.widget<Text>(find.text('_'));
      expect(underscoreText.style?.color, VibeIosVirtualMacKeyboard.kAccent);

      for (final spec in kVibeIosVirtualSymbolRowKeys) {
        await tester.tap(find.byKey(VibeIosVirtualMacKeyboard.keycapKey(spec.id)));
      }
      for (final spec in kVibeIosVirtualDigitRowKeys) {
        await tester.tap(find.byKey(VibeIosVirtualMacKeyboard.keycapKey(spec.id)));
      }
      await tester.pump();

      expect(
        strings,
        [
          '_',
          '+',
          '{',
          '}',
          '|',
          ':',
          '"',
          '<',
          '>',
          '?',
          '!',
          '@',
          '#',
          r'$',
          '%',
          '^',
          '&',
          '*',
          '(',
          ')',
        ],
      );
      expect(keys, isEmpty);

      // Uncheck Combo Lock -> releases Shift cleanly.
      await tester.tap(find.byKey(VibeIosVirtualMacKeyboard.comboLockKey));
      await tester.pump();
      expect(controller.hasAnyModifier, isFalse);

      // With Command latched, tapping '.' sends single-char '.' with cmd: true
      // (never an invalid KEY_MAP name) and auto-releases Command.
      strings.clear();
      await tester.tap(find.byKey(VibeIosVirtualMacKeyboard.modCmdKey));
      await tester.pump();
      await tester.tap(
        find.byKey(VibeIosVirtualMacKeyboard.keycapKey('sym_period')),
      );
      await tester.pump();
      expect(keys.length, 1);
      expect(keys.single.name, '.');
      expect(keys.single.cmd, isTrue);
      expect(controller.command, isFalse);

      // With Control latched, tapping '-' sends VK_MINUS with ctrl: true.
      keys.clear();
      await tester.tap(find.byKey(VibeIosVirtualMacKeyboard.modCtrlKey));
      await tester.pump();
      await tester.tap(
        find.byKey(VibeIosVirtualMacKeyboard.keycapKey('sym_minus')),
      );
      await tester.pump();
      expect(keys.single.name, 'VK_MINUS');
      expect(keys.single.ctrl, isTrue);
      expect(controller.ctrl, isFalse);
    });

    testWidgets(
        'one-shot modifier auto-release vs Combo Lock multi-key persistence & clearModifiers safety',
        (tester) async {
      VibeL10n.setTestLocale(VibeLocale.en);
      await _setViewport(tester, const Size(393, 852));

      final controller = VibeIosVirtualMacKeyboardController();
      addTearDown(controller.dispose);
      final keys = <({String name, bool ctrl, bool shift, bool alt, bool cmd})>[];
      final strings = <String>[];

      await tester.pumpWidget(
        _wrapDarkroomApp(
          Align(
            alignment: Alignment.bottomCenter,
            child: VibeIosVirtualMacKeyboard(
              controller: controller,
              onSendKey: ({
                required name,
                required ctrl,
                required shift,
                required alt,
                required command,
              }) =>
                  keys.add((
                name: name,
                ctrl: ctrl,
                shift: shift,
                alt: alt,
                cmd: command,
              )),
              onSendString: strings.add,
            ),
          ),
        ),
      );
      await tester.pump();

      // One-shot latch: tap ⌘, then C -> emits ⌘+c and auto-releases ⌘.
      await tester.tap(find.byKey(VibeIosVirtualMacKeyboard.modCmdKey));
      await tester.pump();
      expect(controller.command, isTrue);

      await tester.tap(find.byKey(VibeIosVirtualMacKeyboard.keycapKey('letter_c')));
      await tester.pump();
      expect(keys.length, 1);
      expect(keys.single, (name: 'c', ctrl: false, shift: false, alt: false, cmd: true));
      expect(controller.command, isFalse);

      // Next plain 'v' sends string 'v' without command.
      await tester.tap(find.byKey(VibeIosVirtualMacKeyboard.keycapKey('letter_v')));
      await tester.pump();
      expect(strings, ['v']);

      // Combo Lock mode: tap Combo Lock + ⌘ + Shift -> send P and K both keep modifiers.
      keys.clear();
      await tester.tap(find.byKey(VibeIosVirtualMacKeyboard.comboLockKey));
      await tester.tap(find.byKey(VibeIosVirtualMacKeyboard.modCmdKey));
      await tester.tap(find.byKey(VibeIosVirtualMacKeyboard.modShiftKey));
      await tester.pump();

      await tester.tap(find.byKey(VibeIosVirtualMacKeyboard.keycapKey('letter_p')));
      await tester.tap(find.byKey(VibeIosVirtualMacKeyboard.keycapKey('letter_k')));
      await tester.pump();
      expect(keys, [
        (name: 'p', ctrl: false, shift: true, alt: false, cmd: true),
        (name: 'k', ctrl: false, shift: true, alt: false, cmd: true),
      ]);
      expect(controller.command, isTrue);
      expect(controller.shift, isTrue);
      expect(controller.comboLock, isTrue);

      // Safety clear (dock close / tab switch / background).
      controller.clearModifiers();
      await tester.pump();
      expect(controller.hasAnyModifier, isFalse);
      expect(controller.comboLock, isFalse);
    });

    testWidgets(
        'Page 2 renders 5x6 Mac grid with 0 Windows dead keys, Caps indicator, and F1-F12/nav dispatch',
        (tester) async {
      VibeL10n.setTestLocale(VibeLocale.en);
      await _setViewport(tester, const Size(393, 852));

      final controller = VibeIosVirtualMacKeyboardController();
      addTearDown(controller.dispose);
      final keys = <({String name, bool ctrl, bool shift, bool alt, bool cmd})>[];
      final strings = <String>[];

      await tester.pumpWidget(
        _wrapDarkroomApp(
          Align(
            alignment: Alignment.bottomCenter,
            child: VibeIosVirtualMacKeyboard(
              controller: controller,
              onSendKey: ({
                required name,
                required ctrl,
                required shift,
                required alt,
                required command,
              }) =>
                  keys.add((
                name: name,
                ctrl: ctrl,
                shift: shift,
                alt: alt,
                cmd: command,
              )),
              onSendString: strings.add,
            ),
          ),
        ),
      );
      await tester.pump();

      // Switch to Page 2 by tapping page dot 1.
      await tester.tap(find.byKey(VibeIosVirtualMacKeyboard.pageDotKey(1)));
      await tester.pumpAndSettle();

      // Zero Windows dead keys anywhere.
      for (final deadKey in const ['PrtScr', 'ScrLK', 'Pause', 'Ins']) {
        expect(find.text(deadKey), findsNothing);
      }

      // Verify all F1-F12 & Mac keys present.
      for (var fn = 1; fn <= 12; fn++) {
        expect(find.text('F$fn'), findsOneWidget);
      }
      for (final label in const [
        'Esc',
        'Tab',
        '⌘L',
        '⌘K',
        '⌘S',
        '⌘Tab',
        'Home',
        'PgUp',
        'Del',
        'End',
        'PgDn',
        'Caps',
        '⌘Space',
        '▲',
        '◀',
        '▼',
        '▶',
      ]) {
        expect(find.text(label), findsOneWidget);
      }

      // Tap ~ ` key -> sends single-char '`'; with Shift -> '~'; with Cmd -> cmd+'`'
      await tester.tap(
        find.byKey(VibeIosVirtualMacKeyboard.keycapKey(kVibeIosVirtualTildeKey.id)),
      );
      await tester.tap(find.byKey(VibeIosVirtualMacKeyboard.modShiftKey));
      await tester.pump();
      await tester.tap(
        find.byKey(VibeIosVirtualMacKeyboard.keycapKey(kVibeIosVirtualTildeKey.id)),
      );
      await tester.tap(find.byKey(VibeIosVirtualMacKeyboard.modCmdKey));
      await tester.pump();
      await tester.tap(
        find.byKey(VibeIosVirtualMacKeyboard.keycapKey(kVibeIosVirtualTildeKey.id)),
      );
      await tester.pump();

      expect(strings, ['`', '~']);
      expect(keys.last, (name: '`', ctrl: false, shift: false, alt: false, cmd: true));

      // Tap Mac shortcut keys, navigation keys, and CapsLock.
      keys.clear();
      await tester.tap(find.byKey(VibeIosVirtualMacKeyboard.keycapKey('cmd_l')));
      await tester.tap(find.byKey(VibeIosVirtualMacKeyboard.keycapKey('cmd_k')));
      await tester.tap(find.byKey(VibeIosVirtualMacKeyboard.keycapKey('cmd_s')));
      await tester.tap(find.byKey(VibeIosVirtualMacKeyboard.keycapKey('cmd_tab')));
      await tester.tap(find.byKey(VibeIosVirtualMacKeyboard.keycapKey('cmd_space')));
      await tester.tap(find.byKey(VibeIosVirtualMacKeyboard.keycapKey('pgup')));
      await tester.tap(find.byKey(VibeIosVirtualMacKeyboard.keycapKey('pgdn')));
      await tester.tap(find.byKey(VibeIosVirtualMacKeyboard.keycapKey('caps')));
      await tester.pump();

      expect(keys, [
        (name: 'l', ctrl: false, shift: false, alt: false, cmd: true),
        (name: 'k', ctrl: false, shift: false, alt: false, cmd: true),
        (name: 's', ctrl: false, shift: false, alt: false, cmd: true),
        (name: 'VK_TAB', ctrl: false, shift: false, alt: false, cmd: true),
        (name: 'VK_SPACE', ctrl: false, shift: false, alt: false, cmd: true),
        (name: 'VK_PRIOR', ctrl: false, shift: false, alt: false, cmd: false),
        (name: 'VK_NEXT', ctrl: false, shift: false, alt: false, cmd: false),
        (name: 'VK_CAPITAL', ctrl: false, shift: false, alt: false, cmd: false),
      ]);
      expect(controller.capsLock, isTrue);

      final capsDot = tester.widget<Container>(
        find.byKey(VibeIosVirtualMacKeyboard.capsDotKey),
      );
      expect(
        (capsDot.decoration! as BoxDecoration).color,
        VibeIosVirtualMacKeyboard.kSuccess,
      );
    });

    testWidgets(
        'long-press repeat on Backspace, Del, and arrows fires after 380ms every 65ms and stops cleanly on up',
        (tester) async {
      VibeL10n.setTestLocale(VibeLocale.en);
      await _setViewport(tester, const Size(393, 852));

      final controller = VibeIosVirtualMacKeyboardController();
      addTearDown(controller.dispose);
      final fired = <String>[];

      await tester.pumpWidget(
        _wrapDarkroomApp(
          Align(
            alignment: Alignment.bottomCenter,
            child: VibeIosVirtualMacKeyboard(
              controller: controller,
              onSendKey: ({
                required name,
                required ctrl,
                required shift,
                required alt,
                required command,
              }) =>
                  fired.add(name),
              onSendString: (_) {},
            ),
          ),
        ),
      );
      await tester.pump();

      // Quick tap on Backspace fires once on pointer up (0 on pointer down so
      // horizontal PageView swipes never misfire).
      final bsCenter = tester.getCenter(
        find.byKey(VibeIosVirtualMacKeyboard.keycapKey('backspace')),
      );
      final quickTap =
          await tester.startGesture(bsCenter, kind: PointerDeviceKind.touch);
      await tester.pump();
      expect(fired, isEmpty);
      await quickTap.up();
      await tester.pump();
      expect(fired, ['VK_BACK']);

      // Hold Backspace on Page 1 for 380ms + 3 * 65ms = 575ms -> 1 + 3 = 4 fires.
      fired.clear();
      final g1 = await tester.startGesture(bsCenter, kind: PointerDeviceKind.touch);
      await tester.pump();
      expect(fired, isEmpty);

      await tester.pump(const Duration(milliseconds: 380));
      expect(fired.length, 1);

      await tester.pump(const Duration(milliseconds: 195));
      expect(fired.length, 4);

      await g1.up();
      await tester.pump(const Duration(milliseconds: 260));
      expect(fired.length, 4);

      // Switch to Page 2 and test Del & Right arrow repeat + cancel.
      await tester.tap(find.byKey(VibeIosVirtualMacKeyboard.pageDotKey(1)));
      await tester.pumpAndSettle();

      fired.clear();
      final delCenter = tester.getCenter(
        find.byKey(VibeIosVirtualMacKeyboard.keycapKey('del')),
      );
      final gDel = await tester.startGesture(delCenter, kind: PointerDeviceKind.touch);
      await tester.pump(const Duration(milliseconds: 380 + 130));
      expect(fired.where((k) => k == 'VK_DELETE').length, 3);
      await gDel.cancel();
      await tester.pump(const Duration(milliseconds: 200));
      expect(fired.length, 3);

      fired.clear();
      final rightCenter = tester.getCenter(
        find.byKey(VibeIosVirtualMacKeyboard.keycapKey('right')),
      );
      final gArrow = await tester.startGesture(rightCenter, kind: PointerDeviceKind.touch);
      await tester.pump(const Duration(milliseconds: 380 + 65));
      expect(fired.where((k) => k == 'VK_RIGHT').length, 2);
      await gArrow.up();
      await tester.pump(const Duration(milliseconds: 200));
      expect(fired.length, 2);
    });

    testWidgets(
        'P1-1: swiping PageView from single, dual-legend, and repeatable keycaps flips pages with 0 misfired keys',
        (tester) async {
      VibeL10n.setTestLocale(VibeLocale.zhCn);
      await _setViewport(tester, const Size(393, 852));

      final controller = VibeIosVirtualMacKeyboardController();
      addTearDown(controller.dispose);
      final keys = <String>[];
      final strings = <String>[];

      await tester.pumpWidget(
        _wrapDarkroomApp(
          Align(
            alignment: Alignment.bottomCenter,
            child: VibeIosVirtualMacKeyboard(
              controller: controller,
              onSendKey: ({
                required name,
                required ctrl,
                required shift,
                required alt,
                required command,
              }) =>
                  keys.add(name),
              onSendString: strings.add,
            ),
          ),
        ),
      );
      await tester.pump();

      // 1. Drag left from a single keycap (`letter_l`) -> flips to Page 2, 0 events.
      await tester.fling(
        find.byKey(VibeIosVirtualMacKeyboard.keycapKey('letter_l')),
        const Offset(-220, 0),
        800,
      );
      await tester.pumpAndSettle();
      expect(find.text('F1'), findsOneWidget);
      expect(keys, isEmpty);
      expect(strings, isEmpty);

      // 2. Drag right from Page 2 repeatable keycap (`del`) -> flips to Page 1, 0 events.
      await tester.fling(
        find.byKey(VibeIosVirtualMacKeyboard.keycapKey('del')),
        const Offset(220, 0),
        800,
      );
      await tester.pumpAndSettle();
      expect(
        find.byKey(VibeIosVirtualMacKeyboard.keycapKey('letter_q')),
        findsOneWidget,
      );
      expect(keys, isEmpty);
      expect(strings, isEmpty);

      // 3. Drag left from a dual-legend keycap (`sym_slash`) -> flips to Page 2, 0 events.
      await tester.fling(
        find.byKey(VibeIosVirtualMacKeyboard.keycapKey('sym_slash')),
        const Offset(-220, 0),
        800,
      );
      await tester.pumpAndSettle();
      expect(find.text('F12'), findsOneWidget);
      expect(keys, isEmpty);
      expect(strings, isEmpty);

      // 4. Slow drag right from Page 2 `esc` -> back to Page 1, 0 events.
      await tester.drag(
        find.byKey(VibeIosVirtualMacKeyboard.keycapKey('esc')),
        const Offset(260, 0),
      );
      await tester.pumpAndSettle();
      expect(
        find.byKey(VibeIosVirtualMacKeyboard.keycapKey('letter_q')),
        findsOneWidget,
      );
      expect(keys, isEmpty);
      expect(strings, isEmpty);

      // 5. Slow drag left from Page 1 repeatable `backspace` -> flips to Page 2, 0 events.
      await tester.drag(
        find.byKey(VibeIosVirtualMacKeyboard.keycapKey('backspace')),
        const Offset(-260, 0),
      );
      await tester.pumpAndSettle();
      expect(find.text('Esc'), findsOneWidget);
      expect(keys, isEmpty);
      expect(strings, isEmpty);
    });

    testWidgets(
        'KBD-1 live modifier hold lifecycle: one-shot avoids bare Shift taps, Combo Lock holds remote modifiers for Ctrl+Left / Cmd+Tab and releases cleanly',
        (tester) async {
      VibeL10n.setTestLocale(VibeLocale.en);
      await _setViewport(tester, const Size(393, 852));

      final holds = <({VibeIosVirtualModifier mod, bool down})>[];
      final keys = <({String name, bool ctrl, bool shift, bool alt, bool cmd})>[];
      final strings = <String>[];
      var inputAllowed = true;

      final controller = VibeIosVirtualMacKeyboardController(
        onModifierHoldChange: (mod, down) => holds.add((mod: mod, down: down)),
        isInputAllowed: () => inputAllowed,
      );
      addTearDown(controller.dispose);

      await tester.pumpWidget(
        _wrapDarkroomApp(
          Align(
            alignment: Alignment.bottomCenter,
            child: VibeIosVirtualMacKeyboard(
              controller: controller,
              onSendKey: ({
                required name,
                required ctrl,
                required shift,
                required alt,
                required command,
              }) =>
                  keys.add((
                name: name,
                ctrl: ctrl,
                shift: shift,
                alt: alt,
                cmd: command,
              )),
              onSendString: strings.add,
            ),
          ),
        ),
      );
      await tester.pump();

      // 1. One-shot mode: toggling Shift on and cancelling sends 0 remote holds
      // (never triggers bare Shift CJK IME toggle on macOS).
      await tester.tap(find.byKey(VibeIosVirtualMacKeyboard.modShiftKey));
      await tester.tap(find.byKey(VibeIosVirtualMacKeyboard.modShiftKey));
      await tester.pump();
      expect(holds, isEmpty);

      // 2. One-shot Option + Z dispatches atomic key with alt=true and 0 live holds.
      await tester.tap(find.byKey(VibeIosVirtualMacKeyboard.modAltKey));
      await tester.tap(find.byKey(VibeIosVirtualMacKeyboard.keycapKey('letter_z')));
      await tester.pump();
      expect(holds, isEmpty);
      expect(keys, [(name: 'z', ctrl: false, shift: false, alt: true, cmd: false)]);
      expect(controller.alt, isFalse);

      // 3. One-shot Cmd + canvas click wraps click with Meta down -> action -> Meta up.
      keys.clear();
      final clickTrace = <String>[];
      await tester.tap(find.byKey(VibeIosVirtualMacKeyboard.modCmdKey));
      await tester.pump();
      await controller.runWithOneShotModifiers(() async {
        clickTrace.add('click:${holds.length}');
      });
      expect(clickTrace, ['click:1']);
      expect(holds, [
        (mod: VibeIosVirtualModifier.command, down: true),
        (mod: VibeIosVirtualModifier.command, down: false),
      ]);
      expect(controller.command, isFalse);

      // 4. Combo Lock + Control on Page 2: holds VK_CONTROL remotely across repeated
      // Left/Right Space switches so Control is never released prematurely.
      holds.clear();
      keys.clear();
      await tester.tap(find.byKey(VibeIosVirtualMacKeyboard.pageDotKey(1)));
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(VibeIosVirtualMacKeyboard.comboLockKey));
      await tester.tap(find.byKey(VibeIosVirtualMacKeyboard.modCtrlKey));
      await tester.pump();
      expect(holds, [(mod: VibeIosVirtualModifier.ctrl, down: true)]);
      expect(controller.liveHeldModifiers, {VibeIosVirtualModifier.ctrl});

      await tester.tap(find.byKey(VibeIosVirtualMacKeyboard.keycapKey('left')));
      await tester.tap(find.byKey(VibeIosVirtualMacKeyboard.keycapKey('right')));
      await tester.pump();
      // Since Control is already live-held remotely, primary arrow events pass ctrl=false
      // so Rust Map dispatch does not release Control after the first arrow press.
      expect(keys, [
        (name: 'VK_LEFT', ctrl: false, shift: false, alt: false, cmd: false),
        (name: 'VK_RIGHT', ctrl: false, shift: false, alt: false, cmd: false),
      ]);

      // Tapping ⌘L while Control is live-held adds only Command (not Control).
      keys.clear();
      await tester.tap(find.byKey(VibeIosVirtualMacKeyboard.keycapKey('cmd_l')));
      await tester.pump();
      expect(keys, [(name: 'l', ctrl: false, shift: false, alt: false, cmd: true)]);

      // 5. Combo Lock + ⌘ + repeated Tab keeps ⌘ held for macOS App Switcher cycling.
      keys.clear();
      await tester.tap(find.byKey(VibeIosVirtualMacKeyboard.modCtrlKey));
      await tester.tap(find.byKey(VibeIosVirtualMacKeyboard.modCmdKey));
      await tester.pump();
      expect(holds.skip(1).toList(), [
        (mod: VibeIosVirtualModifier.ctrl, down: false),
        (mod: VibeIosVirtualModifier.command, down: true),
      ]);

      await tester.tap(find.byKey(VibeIosVirtualMacKeyboard.keycapKey('cmd_tab')));
      await tester.tap(find.byKey(VibeIosVirtualMacKeyboard.keycapKey('tab')));
      await tester.pump();
      expect(keys, [
        (name: 'VK_TAB', ctrl: false, shift: false, alt: false, cmd: false),
        (name: 'VK_TAB', ctrl: false, shift: false, alt: false, cmd: false),
      ]);
      // Quick shortcut filtering also respects live-held ⌘.
      final filtered = controller.filterOutLiveHeldModifiers(
        ctrl: false,
        shift: true,
        alt: false,
        command: true,
      );
      expect(filtered, (ctrl: false, shift: true, alt: false, command: false));

      // 6. clearModifiers() releases all live-held modifiers in reverse canonical order.
      holds.clear();
      await tester.tap(find.byKey(VibeIosVirtualMacKeyboard.modShiftKey));
      await tester.pump();
      expect(holds, [(mod: VibeIosVirtualModifier.shift, down: true)]);
      holds.clear();
      controller.clearModifiers();
      await tester.pump();
      expect(holds, [
        (mod: VibeIosVirtualModifier.command, down: false),
        (mod: VibeIosVirtualModifier.shift, down: false),
      ]);
      expect(controller.liveHeldModifiers, isEmpty);
      expect(controller.comboLock, isFalse);

      // 7. View-only / denied keyboard permission never presses remote modifiers.
      holds.clear();
      inputAllowed = false;
      controller.setComboLock(true);
      controller.toggleCtrl();
      expect(holds, isEmpty);
      expect(controller.liveHeldModifiers, isEmpty);
      controller.clearModifiers();
    });

    test(
        'KBD-1 P1 regressions: runWithOneShotModifiers strictly serializes async down -> click -> up, and clearModifiersAndWait completes before sessionClose',
        () async {
      final trace = <String>[];
      final downGate = Completer<void>();
      final upGate = Completer<void>();

      final controller = VibeIosVirtualMacKeyboardController(
        onModifierHoldChange: (mod, down) async {
          trace.add('${mod.keyName}:${down ? 'down_start' : 'up_start'}');
          if (down && !downGate.isCompleted) {
            await downGate.future;
          } else if (!down && !upGate.isCompleted) {
            await upGate.future;
          }
          trace.add('${mod.keyName}:${down ? 'down_done' : 'up_done'}');
        },
      );
      addTearDown(controller.dispose);

      // 1. One-shot Cmd + Click must NOT start action() until Meta down completes,
      // and must wait for Meta up before resolving.
      controller.toggleCommand();
      var actionStarted = false;
      final clickFuture = controller.runWithOneShotModifiers(() async {
        actionStarted = true;
        trace.add('mouse_click');
      });

      await Future<void>.delayed(Duration.zero);
      expect(actionStarted, isFalse);
      expect(trace, ['Meta:down_start']);

      downGate.complete();
      await Future<void>.delayed(Duration.zero);
      expect(actionStarted, isTrue);
      expect(trace, ['Meta:down_start', 'Meta:down_done', 'mouse_click', 'Meta:up_start']);

      upGate.complete();
      await clickFuture;
      expect(trace, [
        'Meta:down_start',
        'Meta:down_done',
        'mouse_click',
        'Meta:up_start',
        'Meta:up_done',
      ]);
      expect(controller.command, isFalse);

      // 2. Combo Lock teardown: clearModifiersAndWait() finishes all async releases
      // strictly before a chained sessionClose executes.
      final teardownTrace = <String>[];
      final releaseGate = Completer<void>();
      final c2 = VibeIosVirtualMacKeyboardController(
        onModifierHoldChange: (mod, down) async {
          teardownTrace.add('${mod.keyName}:${down ? 'down' : 'up_start'}');
          if (!down) {
            await releaseGate.future;
            teardownTrace.add('${mod.keyName}:up_done');
          }
        },
      );
      addTearDown(c2.dispose);

      c2.setComboLock(true);
      c2.toggleCtrl();
      c2.toggleCommand();
      expect(c2.liveHeldModifiers, {
        VibeIosVirtualModifier.ctrl,
        VibeIosVirtualModifier.command,
      });

      var sessionClosed = false;
      final closeChain = c2.clearModifiersAndWait().whenComplete(() {
        sessionClosed = true;
        teardownTrace.add('session_close');
      });

      await Future<void>.delayed(Duration.zero);
      expect(sessionClosed, isFalse);
      expect(c2.liveHeldModifiers, isEmpty);
      expect(c2.comboLock, isFalse);

      releaseGate.complete();
      await closeChain;
      expect(sessionClosed, isTrue);
      expect(teardownTrace.last, 'session_close');
      expect(
        teardownTrace.indexOf('Meta:up_done'),
        lessThan(teardownTrace.indexOf('session_close')),
      );
      expect(
        teardownTrace.indexOf('VK_CONTROL:up_done'),
        lessThan(teardownTrace.indexOf('session_close')),
      );
    });
  });

  // -------------------------------------------------------------------------
  // 8. Quick Shortcut Actions, v1 Migration, Preferences & Non-Focus-Stealing
  // -------------------------------------------------------------------------
  group('VibeIosQuickAction engine, persistence & strip', () {
    test(
        'dispatches combo repeat (3x -), Shift+Enter, Cmd+C/V, and snippet with suffixes',
        () async {
      VibeL10n.setTestLocale(VibeLocale.zhCn);
      final l10n = VibeL10n.current;
      final defaults = buildDefaultVibeIosQuickActions(l10n);
      expect(defaults.length, 8);
      expect(defaults[0].subLabel, '⌘C');
      expect(defaults[1].subLabel, '⌘V');
      expect(defaults[2].subLabel, '⇧↵');
      expect(defaults[3].subLabel, '3× -');
      expect(defaults[4].subLabel, '⇧↵');

      final log = <String>[];
      Future<void> sendKey({
        required String name,
        required bool ctrl,
        required bool shift,
        required bool alt,
        required bool command,
      }) async {
        final mods = [
          if (ctrl) 'ctrl',
          if (alt) 'alt',
          if (shift) 'shift',
          if (command) 'cmd',
        ].join('+');
        log.add(mods.isEmpty ? 'key:$name' : 'key:$mods+$name');
      }

      Future<void> sendString(String s) async => log.add('str:$s');

      // 3x '-'
      await dispatchVibeIosQuickAction(
        action: defaults[3],
        viewOnly: false,
        keyboardPermissionAllowed: true,
        sendKey: sendKey,
        sendString: sendString,
        repeatInterval: Duration.zero,
      );
      expect(log, ['key:VK_MINUS', 'key:VK_MINUS', 'key:VK_MINUS']);

      // Shift+Enter
      log.clear();
      await dispatchVibeIosQuickAction(
        action: defaults[2],
        viewOnly: false,
        keyboardPermissionAllowed: true,
        sendKey: sendKey,
        sendString: sendString,
        repeatInterval: Duration.zero,
      );
      expect(log, ['key:shift+VK_RETURN']);

      // ``` + Shift+Enter snippet
      log.clear();
      await dispatchVibeIosQuickAction(
        action: defaults[4],
        viewOnly: false,
        keyboardPermissionAllowed: true,
        sendKey: sendKey,
        sendString: sendString,
        repeatInterval: Duration.zero,
      );
      expect(log, ['str:```', 'key:shift+VK_RETURN']);

      // Snippet with Enter suffix & multi-line text
      log.clear();
      const enterSnippet = VibeIosQuickAction(
        id: 'snip_enter',
        label: 'Test',
        kind: VibeIosQuickActionKind.snippet,
        snippetText: 'line1\nline2',
        suffix: VibeIosSnippetSuffix.enter,
      );
      await dispatchVibeIosQuickAction(
        action: enterSnippet,
        viewOnly: false,
        keyboardPermissionAllowed: true,
        sendKey: sendKey,
        sendString: sendString,
        repeatInterval: Duration.zero,
      );
      expect(log, ['str:line1', 'key:VK_RETURN', 'str:line2', 'key:VK_RETURN']);

      // Snippet with no suffix
      log.clear();
      const plainSnippet = VibeIosQuickAction(
        id: 'snip_none',
        label: 'Todo',
        kind: VibeIosQuickActionKind.snippet,
        snippetText: '- [ ] ',
        suffix: VibeIosSnippetSuffix.none,
      );
      await dispatchVibeIosQuickAction(
        action: plainSnippet,
        viewOnly: false,
        keyboardPermissionAllowed: true,
        sendKey: sendKey,
        sendString: sendString,
        repeatInterval: Duration.zero,
      );
      expect(log, ['str:- [ ] ']);
    });

    test('v2 JSON round-trip & seamless legacy v1 JSON array migration', () async {
      VibeL10n.setTestLocale(VibeLocale.en);
      final l10n = VibeL10n.current;

      // Legacy v1 JSON array (stored by IOS-6 VibeIosCustomCombosPreference).
      final v1Json = encodeVibeIosCustomCombosJson(const [
        VibeIosDevCombo(
          id: 'legacy_palette',
          label: 'Palette',
          modifiers: [VibeIosComboModifier.shift, VibeIosComboModifier.command],
          keyCode: 'p',
          isCustom: true,
        ),
        // Duplicate of default Copy (⌘C) should be deduplicated on migration.
        VibeIosDevCombo(
          id: 'legacy_copy',
          label: 'DupCopy',
          modifiers: [VibeIosComboModifier.command],
          keyCode: 'c',
          isCustom: true,
        ),
      ]);

      final migrated = decodeVibeIosQuickActionsJson(v1Json, l10n: l10n);
      expect(migrated.length, 9); // 8 defaults + 1 non-duplicate legacy
      expect(migrated.last.label, 'Palette');
      expect(migrated.last.subLabel, '⇧⌘P');

      // v2 round-trip via VibeIosQuickActionsPreference
      final storage = <String, String>{};
      await VibeIosQuickActionsPreference.save(
        migrated,
        writeLocalOption: (k, v) async => storage[k] = v,
      );
      final decodedMap =
          jsonDecode(storage[kOptionVibeIosCustomCombosJson]!) as Map;
      expect(decodedMap['v'], 2);

      final reloaded = VibeIosQuickActionsPreference.load(
        l10n: l10n,
        readLocalOption: (k) => storage[k] ?? '',
      );
      expect(reloaded.length, 9);
      expect(reloaded.last.label, 'Palette');

      // Shortcut strip preferences defaults & persistence.
      expect(
        VibeIosRemoteV2Preferences.loadShortcutStripInKb(
          reader: (k) => storage[k] ?? '',
        ),
        isTrue,
      );
      expect(
        VibeIosRemoteV2Preferences.loadShortcutStripPinned(
          reader: (k) => storage[k] ?? '',
        ),
        isFalse,
      );
      await VibeIosRemoteV2Preferences.saveShortcutStripInKb(
        false,
        writer: (k, v) async => storage[k] = v,
      );
      await VibeIosRemoteV2Preferences.saveShortcutStripPinned(
        true,
        writer: (k, v) async => storage[k] = v,
      );
      expect(
        VibeIosRemoteV2Preferences.loadShortcutStripInKb(
          reader: (k) => storage[k] ?? '',
        ),
        isFalse,
      );
      expect(
        VibeIosRemoteV2Preferences.loadShortcutStripPinned(
          reader: (k) => storage[k] ?? '',
        ),
        isTrue,
      );
    });

    testWidgets(
        'tapping QuickShortcutStrip pills/manage/pin never steals focus from active IME TextField',
        (tester) async {
      VibeL10n.setTestLocale(VibeLocale.zhCn);
      await _setViewport(tester, const Size(393, 852));

      final focusNode = FocusNode();
      final ime = VibeIosDirectImeController(
        onSendKey: (_) {},
        onSendString: (_) {},
      );
      addTearDown(() {
        focusNode.dispose();
        ime.dispose();
      });

      final actions = buildDefaultVibeIosQuickActions(VibeL10n.current);
      final triggered = <String>[];
      var manageTaps = 0;
      var pinTaps = 0;

      await tester.pumpWidget(
        _wrapDarkroomApp(
          Column(
            children: [
              VibeIosDirectImeHost(
                controller: ime,
                focusNode: focusNode,
                autofocus: true,
              ),
              VibeIosQuickShortcutStrip(
                mode: VibeIosQuickShortcutStripMode.inKeyboard,
                actions: actions,
                isPinned: false,
                onTriggerAction: (a) => triggered.add(a.id),
                onTapManage: () => manageTaps++,
                onTogglePin: () => pinTaps++,
              ),
            ],
          ),
        ),
      );
      await tester.pump();
      expect(focusNode.hasFocus, isTrue);

      await tester.tap(
        find.byKey(VibeIosQuickShortcutStrip.actionPillKey('default_copy')),
      );
      await tester.tap(find.byKey(VibeIosQuickShortcutStrip.manageButtonKey));
      await tester.tap(find.byKey(VibeIosQuickShortcutStrip.pinButtonKey));
      await tester.pump();

      expect(triggered, ['default_copy']);
      expect(manageTaps, 1);
      expect(pinTaps, 1);
      expect(
        focusNode.hasFocus,
        isTrue,
        reason: 'Quick shortcut strip must never steal focus from system IME',
      );

      // Verify >= 44x44pt hit targets on strip buttons.
      for (final key in [
        VibeIosQuickShortcutStrip.actionPillKey('default_copy'),
        VibeIosQuickShortcutStrip.manageButtonKey,
        VibeIosQuickShortcutStrip.pinButtonKey,
      ]) {
        final sz = tester.getSize(find.byKey(key));
        expect(sz.width, greaterThanOrEqualTo(44));
        expect(sz.height, greaterThanOrEqualTo(44));
      }
    });

    testWidgets(
        'pinned strip lifts VibeIosFloatingMouseOverlay by 42pt with zero overlap',
        (tester) async {
      VibeL10n.setTestLocale(VibeLocale.zhCn);
      await _setViewport(tester, const Size(393, 852));

      final actions = buildDefaultVibeIosQuickActions(VibeL10n.current);
      const reservedBottom = 54.0;

      await tester.pumpWidget(
        _wrapDarkroomApp(
          Stack(
            fit: StackFit.expand,
            children: [
              VibeIosFloatingMouseOverlay(
                visible: true,
                reservedBottomHeight: reservedBottom,
                bottomExtraOffset:
                    VibeIosQuickShortcutStrip.kPinnedFloatingMouseOffset,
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
              Positioned(
                left: 0,
                right: 0,
                bottom: reservedBottom,
                child: VibeIosQuickShortcutStrip(
                  mode: VibeIosQuickShortcutStripMode.pinned,
                  actions: actions,
                  isPinned: true,
                  onTriggerAction: (_) {},
                  onTapManage: () {},
                  onTogglePin: () {},
                ),
              ),
            ],
          ),
        ),
      );
      await tester.pump();

      final stripRect =
          tester.getRect(find.byKey(VibeIosQuickShortcutStrip.stripKey));
      final leftBtnRect = tester.getRect(
        find.byKey(VibeIosFloatingMouseOverlay.leftButtonKey),
      );
      expect(
        leftBtnRect.bottom,
        lessThanOrEqualTo(stripRect.top),
        reason: 'Floating mouse buttons must sit cleanly above pinned strip',
      );
    });
  });

  // -------------------------------------------------------------------------
  // 9. Management & Create/Edit Sheet Flows
  // -------------------------------------------------------------------------
  group('VibeIosQuickShortcutManagerSheet & EditorSheet', () {
    testWidgets(
        'supports template add, create combo with repeat, create snippet with suffix, test send & reset defaults',
        (tester) async {
      VibeL10n.setTestLocale(VibeLocale.zhCn);
      await _setViewport(tester, const Size(393, 852));

      var actions = buildDefaultVibeIosQuickActions(VibeL10n.current);
      final testSent = <VibeIosQuickAction>[];
      late StateSetter setHostState;

      await tester.pumpWidget(
        _wrapDarkroomApp(
          StatefulBuilder(
            builder: (ctx, setState) {
              setHostState = setState;
              return VibeIosQuickShortcutManagerSheet(
                actions: actions,
                onActionsChanged: (next) => setHostState(() => actions = next),
                onTestSend: (a) async => testSent.add(a),
                onClose: () {},
              );
            },
          ),
        ),
      );
      await tester.pump();

      // 1. One-tap template add (`tpl_ai_chat`).
      await tester.tap(
        find.byKey(VibeIosQuickShortcutManagerSheet.templateKey('tpl_ai_chat')),
      );
      await tester.pump();
      expect(actions.length, 9);
      expect(actions.last.subLabel, '⌘L');

      // 2. Toggle enabled switch off on first default action.
      await tester.tap(
        find.byKey(VibeIosQuickShortcutManagerSheet.toggleKey('default_copy')),
      );
      await tester.pump();
      expect(actions.first.enabled, isFalse);

      // 3. Create new combo with repeat 3x via `+ 新建`.
      await tester.tap(find.byKey(VibeIosQuickShortcutManagerSheet.newButtonKey));
      await tester.pump();
      expect(
        find.byKey(VibeIosQuickShortcutEditorSheet.sheetKey),
        findsOneWidget,
      );

      // Uncheck default Command modifier so it's a pure repeat combo.
      await tester.tap(
        find.byKey(
          VibeIosQuickShortcutEditorSheet.modifierKey(
            VibeIosComboModifier.command,
          ),
        ),
      );
      await tester.pump();
      await tester.tap(
        find.byKey(VibeIosQuickShortcutEditorSheet.repeatPlusKey),
      );
      await tester.tap(
        find.byKey(VibeIosQuickShortcutEditorSheet.repeatPlusKey),
      );
      await tester.pump();
      expect(find.text('3×'), findsOneWidget);

      // Test send before saving.
      await tester.tap(
        find.byKey(VibeIosQuickShortcutEditorSheet.testSendButtonKey),
      );
      await tester.pump();
      expect(testSent.length, 1);
      expect(testSent.single.repeatCount, 3);

      // Save combo.
      await tester.tap(
        find.byKey(VibeIosQuickShortcutEditorSheet.saveButtonKey),
      );
      await tester.pump();
      expect(actions.length, 10);
      expect(actions.last.kind, VibeIosQuickActionKind.combo);
      expect(actions.last.repeatCount, 3);

      // 4. Create new snippet with Shift+Enter suffix.
      await tester.tap(find.byKey(VibeIosQuickShortcutManagerSheet.newButtonKey));
      await tester.pump();
      await tester.tap(
        find.byKey(VibeIosQuickShortcutEditorSheet.modeSnippetKey),
      );
      await tester.pump();

      // Saving empty snippet shows validation error.
      await tester.tap(
        find.byKey(VibeIosQuickShortcutEditorSheet.saveButtonKey),
      );
      await tester.pump();
      expect(
        find.byKey(VibeIosQuickShortcutEditorSheet.validationKey),
        findsOneWidget,
      );

      await tester.enterText(
        find.byKey(VibeIosQuickShortcutEditorSheet.snippetFieldKey),
        '/plan ',
      );
      await tester.tap(
        find.byKey(
          VibeIosQuickShortcutEditorSheet.suffixKey(
            VibeIosSnippetSuffix.shiftEnter,
          ),
        ),
      );
      await tester.pump();
      await tester.tap(
        find.byKey(VibeIosQuickShortcutEditorSheet.saveButtonKey),
      );
      await tester.pump();
      expect(actions.length, 11);
      expect(actions.last.kind, VibeIosQuickActionKind.snippet);
      expect(actions.last.snippetText, '/plan ');
      expect(actions.last.suffix, VibeIosSnippetSuffix.shiftEnter);

      // 5. Reset defaults restores exact 8 defaults.
      await tester.tap(
        find.byKey(VibeIosQuickShortcutManagerSheet.resetButtonKey),
      );
      await tester.pump();
      expect(actions.length, 8);
      expect(actions.first.enabled, isTrue);
    });

    testWidgets(
        'P2-1: manager rows render max-length 12-char labels + multi-mod/repeat subLabels with 0 overflow on 393pt & 375pt iPhone',
        (tester) async {
      final longActions = <VibeIosQuickAction>[
        const VibeIosQuickAction(
          id: 'long_en_multi_mod',
          label: 'Format Code!',
          kind: VibeIosQuickActionKind.combo,
          modifiers: [
            VibeIosComboModifier.alt,
            VibeIosComboModifier.shift,
            VibeIosComboModifier.command,
          ],
          keyCode: 'f',
        ),
        const VibeIosQuickAction(
          id: 'long_zh_repeat',
          label: '一键清空当前终端输入行末',
          kind: VibeIosQuickActionKind.combo,
          modifiers: [],
          keyCode: 'VK_SPACE',
          repeatCount: 10,
        ),
        const VibeIosQuickAction(
          id: 'long_snippet_row',
          label: '插入代码块分隔线模板测试',
          kind: VibeIosQuickActionKind.snippet,
          snippetText: '```dart\n// code\n```',
          suffix: VibeIosSnippetSuffix.shiftEnter,
        ),
      ];

      for (final viewport in const [Size(393, 852), Size(375, 812)]) {
        for (final locale in const [VibeLocale.zhCn, VibeLocale.en]) {
          VibeL10n.setTestLocale(locale);
          await _setViewport(tester, viewport);
          await tester.pumpWidget(
            _wrapDarkroomApp(
              VibeIosQuickShortcutManagerSheet(
                actions: longActions,
                onActionsChanged: (_) {},
                onTestSend: (_) async {},
                onClose: () {},
              ),
            ),
          );
          await tester.pump();
          expect(
            tester.takeException(),
            isNull,
            reason:
                'Zero RenderFlex overflow allowed on $viewport ($locale)',
          );
          expect(
            find.byKey(
              VibeIosQuickShortcutManagerSheet.rowKey('long_en_multi_mod'),
            ),
            findsOneWidget,
          );
          expect(
            find.byKey(
              VibeIosQuickShortcutManagerSheet.rowKey('long_zh_repeat'),
            ),
            findsOneWidget,
          );
        }
      }
    });
  });

  // -------------------------------------------------------------------------
  // 10. Unified Keyboard Dock, Occlusion Helper & Responsive Bilingual Layout
  // -------------------------------------------------------------------------
  group('VibeIosKeyboardDock & responsive layout', () {
    test('computeVibeIosKeyboardDockOcclusionHeight covers closed, IME & virtual',
        () {
      expect(
        computeVibeIosKeyboardDockOcclusionHeight(
          isOpen: false,
          activeTab: VibeIosKeyboardDockTab.ime,
          showShortcutStrip: true,
          systemKeyboardInsetBottom: 300,
          viewportSize: const Size(393, 852),
          viewPadding: const EdgeInsets.only(bottom: 34),
        ),
        0.0,
      );

      expect(
        computeVibeIosKeyboardDockOcclusionHeight(
          isOpen: true,
          activeTab: VibeIosKeyboardDockTab.ime,
          showShortcutStrip: true,
          systemKeyboardInsetBottom: 291,
          viewportSize: const Size(393, 852),
          viewPadding: const EdgeInsets.only(bottom: 34),
        ),
        291 +
            VibeIosKeyboardDock.kHeaderHeight +
            VibeIosQuickShortcutStrip.kInteractiveHeight,
      );

      expect(
        computeVibeIosKeyboardDockOcclusionHeight(
          isOpen: true,
          activeTab: VibeIosKeyboardDockTab.virtual,
          showShortcutStrip: true,
          systemKeyboardInsetBottom: 0,
          viewportSize: const Size(393, 852),
          viewPadding: const EdgeInsets.only(bottom: 34),
        ),
        VibeIosKeyboardDock.kHeaderHeight +
            VibeIosQuickShortcutStrip.kInteractiveHeight +
            VibeIosVirtualMacKeyboard.kPortraitContentHeight +
            34,
      );

      expect(
        computeVibeIosKeyboardDockOcclusionHeight(
          isOpen: true,
          activeTab: VibeIosKeyboardDockTab.virtual,
          showShortcutStrip: false,
          systemKeyboardInsetBottom: 0,
          viewportSize: const Size(852, 393),
          viewPadding: const EdgeInsets.only(bottom: 21),
        ),
        VibeIosKeyboardDock.kHeaderHeight +
            VibeIosVirtualMacKeyboard.kLandscapeContentHeight +
            21,
      );
    });

    test(
        'IOS-16: computeVibeIosBottomPanelFallbackOcclusionHeight covers keyboard dock and portrait action sheet while skipping side drawers',
        () {
      // Closed -> 0
      expect(
        computeVibeIosBottomPanelFallbackOcclusionHeight(
          keyboardDockOpen: false,
          keyboardDockTab: VibeIosKeyboardDockTab.ime,
          showShortcutStrip: true,
          systemKeyboardInsetBottom: 0,
          actionSheetOpen: false,
          reservedBottomHeight: 88,
          viewportSize: const Size(393, 852),
          viewPadding: const EdgeInsets.only(bottom: 34),
        ),
        0.0,
      );

      // Keyboard dock active -> delegates to dock occlusion helper
      expect(
        computeVibeIosBottomPanelFallbackOcclusionHeight(
          keyboardDockOpen: true,
          keyboardDockTab: VibeIosKeyboardDockTab.ime,
          showShortcutStrip: true,
          systemKeyboardInsetBottom: 336,
          actionSheetOpen: false,
          reservedBottomHeight: 88,
          viewportSize: const Size(393, 852),
          viewPadding: const EdgeInsets.only(bottom: 34),
        ),
        336 +
            VibeIosKeyboardDock.kHeaderHeight +
            VibeIosQuickShortcutStrip.kInteractiveHeight,
      );

      // Portrait phone Action Sheet -> reserves bar + sheet height
      final portraitSheetOcclusion =
          computeVibeIosBottomPanelFallbackOcclusionHeight(
        keyboardDockOpen: false,
        keyboardDockTab: VibeIosKeyboardDockTab.ime,
        showShortcutStrip: true,
        systemKeyboardInsetBottom: 0,
        actionSheetOpen: true,
        reservedBottomHeight: 88,
        viewportSize: const Size(393, 852),
        viewPadding: const EdgeInsets.only(bottom: 34),
      );
      expect(portraitSheetOcclusion, closeTo(88 + 852 * 0.56, 0.1));

      // Landscape phone Action Sheet (right-side drawer) -> 0 vertical push
      expect(
        computeVibeIosBottomPanelFallbackOcclusionHeight(
          keyboardDockOpen: false,
          keyboardDockTab: VibeIosKeyboardDockTab.ime,
          showShortcutStrip: true,
          systemKeyboardInsetBottom: 0,
          actionSheetOpen: true,
          reservedBottomHeight: 65,
          viewportSize: const Size(852, 393),
          viewPadding: const EdgeInsets.only(bottom: 21),
        ),
        0.0,
      );

      // iPad Action Sheet (right-side drawer) -> 0 vertical push
      expect(
        computeVibeIosBottomPanelFallbackOcclusionHeight(
          keyboardDockOpen: false,
          keyboardDockTab: VibeIosKeyboardDockTab.ime,
          showShortcutStrip: true,
          systemKeyboardInsetBottom: 0,
          actionSheetOpen: true,
          reservedBottomHeight: 86,
          viewportSize: const Size(1194, 834),
          viewPadding: const EdgeInsets.only(bottom: 20),
        ),
        0.0,
      );
    });

    test(
        'IOS-16: shouldResyncVibeIosBottomOcclusionForGeometryChange triggers on same-display resolution/scale changes and ignores same-resolution switches or pinch/pan',
        () {
      final res2560 = ViewStyle(
        style: kRemoteViewStyleAdaptive,
        width: 393,
        height: 793,
        displayWidth: 2560,
        displayHeight: 1600,
      );
      final res1920 = ViewStyle(
        style: kRemoteViewStyleAdaptive,
        width: 393,
        height: 793,
        displayWidth: 1920,
        displayHeight: 1080,
      );
      final originalStyle = ViewStyle(
        style: kRemoteViewStyleOriginal,
        width: 393,
        height: 793,
        displayWidth: 2560,
        displayHeight: 1600,
      );

      // No recorded snapshot (panel closed) -> false
      expect(
        shouldResyncVibeIosBottomOcclusionForGeometryChange(
          previousViewStyle: null,
          previousDisplayScale: null,
          previousDevicePixelRatio: null,
          currentViewStyle: res2560,
          currentDisplayScale: 2.0,
          currentDevicePixelRatio: 3.0,
        ),
        isFalse,
      );

      // Scenario A: same-display resolution change (2560x1600 -> 1920x1080) -> true
      expect(
        shouldResyncVibeIosBottomOcclusionForGeometryChange(
          previousViewStyle: res2560,
          previousDisplayScale: 2.0,
          previousDevicePixelRatio: 3.0,
          currentViewStyle: res1920,
          currentDisplayScale: 2.0,
          currentDevicePixelRatio: 3.0,
        ),
        isTrue,
      );

      // ViewStyle switch (adaptive -> original) -> true
      expect(
        shouldResyncVibeIosBottomOcclusionForGeometryChange(
          previousViewStyle: res2560,
          previousDisplayScale: 2.0,
          previousDevicePixelRatio: 3.0,
          currentViewStyle: originalStyle,
          currentDisplayScale: 2.0,
          currentDevicePixelRatio: 3.0,
        ),
        isTrue,
      );

      // Display scale (Retina 1x <-> 2x) or DPR change -> true
      expect(
        shouldResyncVibeIosBottomOcclusionForGeometryChange(
          previousViewStyle: res2560,
          previousDisplayScale: 2.0,
          previousDevicePixelRatio: 3.0,
          currentViewStyle: res2560,
          currentDisplayScale: 1.0,
          currentDevicePixelRatio: 3.0,
        ),
        isTrue,
      );
      expect(
        shouldResyncVibeIosBottomOcclusionForGeometryChange(
          previousViewStyle: res2560,
          previousDisplayScale: 2.0,
          previousDevicePixelRatio: 3.0,
          currentViewStyle: res2560,
          currentDisplayScale: 2.0,
          currentDevicePixelRatio: 2.0,
        ),
        isTrue,
      );

      // Scenario B: same-resolution multi-display switch or manual pinch/pan
      // (viewStyle, displayScale, DPR unchanged) -> false (never hijacks gesture)
      expect(
        shouldResyncVibeIosBottomOcclusionForGeometryChange(
          previousViewStyle: res2560,
          previousDisplayScale: 2.0,
          previousDevicePixelRatio: 3.0,
          currentViewStyle: ViewStyle(
            style: kRemoteViewStyleAdaptive,
            width: 393,
            height: 793,
            displayWidth: 2560,
            displayHeight: 1600,
          ),
          currentDisplayScale: 2.0,
          currentDevicePixelRatio: 3.0,
        ),
        isFalse,
      );
    });

    testWidgets(
        'renders VibeIosKeyboardDock with 0 overflow across 393x852, 852x393 & 1194x834 in ZH and EN',
        (tester) async {
      final ime = VibeIosDirectImeController(
        onSendKey: (_) {},
        onSendString: (_) {},
      );
      final focusNode = FocusNode();
      final vkb = VibeIosVirtualMacKeyboardController();
      addTearDown(() {
        ime.dispose();
        focusNode.dispose();
        vkb.dispose();
      });

      for (final (size, pad) in const [
        (Size(393, 852), EdgeInsets.only(top: 59, bottom: 34)),
        (Size(852, 393), EdgeInsets.only(left: 44, right: 44, bottom: 21)),
        (Size(1194, 834), EdgeInsets.only(top: 24, bottom: 20)),
      ]) {
        await _setViewport(tester, size);
        for (final locale in const [VibeLocale.zhCn, VibeLocale.en]) {
          VibeL10n.setTestLocale(locale);
          final actions = buildDefaultVibeIosQuickActions(VibeL10n.current);
          var tab = VibeIosKeyboardDockTab.ime;
          var closed = 0;

          await tester.pumpWidget(
            _wrapDarkroomApp(
              StatefulBuilder(
                builder: (ctx, setState) => Align(
                  alignment: Alignment.bottomCenter,
                  child: VibeIosKeyboardDock(
                    activeTab: tab,
                    onSelectTab: (next) => setState(() => tab = next),
                    onClose: () => closed++,
                    imeController: ime,
                    imeFocusNode: focusNode,
                    virtualController: vkb,
                    onVirtualSendKey: ({
                      required name,
                      required ctrl,
                      required shift,
                      required alt,
                      required command,
                    }) {},
                    onVirtualSendString: (_) {},
                    showShortcutStrip: true,
                    quickActions: actions,
                    shortcutStripPinned: false,
                    onTriggerQuickAction: (_) {},
                    onTapManageShortcuts: () {},
                    onTogglePinShortcuts: () {},
                  ),
                ),
              ),
              size: size,
              padding: pad,
            ),
          );
          await tester.pump();
          expect(tester.takeException(), isNull);

          // Switch to Mac Virtual Keyboard tab -> renders Page 1 cleanly.
          await tester.tap(find.byKey(VibeIosKeyboardDock.virtualTabKey));
          await tester.pump();
          expect(tester.takeException(), isNull);
          expect(
            find.byKey(VibeIosVirtualMacKeyboard.boardKey),
            findsOneWidget,
          );

          // Close button >= 44x44pt and triggers onClose.
          final closeSize =
              tester.getSize(find.byKey(VibeIosKeyboardDock.closeButtonKey));
          expect(closeSize.width, greaterThanOrEqualTo(44));
          expect(closeSize.height, greaterThanOrEqualTo(44));
          await tester.tap(find.byKey(VibeIosKeyboardDock.closeButtonKey));
          await tester.pump();
          expect(closed, 1);
        }
      }
    });
  });
}
