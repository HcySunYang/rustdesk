import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_hbb/common/vibe_l10n/vibe_l10n.dart';

typedef VibeIosVirtualSendKey = void Function({
  required String name,
  required bool ctrl,
  required bool shift,
  required bool alt,
  required bool command,
});

typedef VibeIosVirtualSendString = void Function(String text);

/// Modifier keys exposed in the fixed modifier bar of [VibeIosVirtualMacKeyboard].
enum VibeIosVirtualModifier {
  ctrl('VK_CONTROL'),
  shift('VK_SHIFT'),
  alt('VK_MENU'),
  command('Meta');

  const VibeIosVirtualModifier(this.keyName);

  /// RustDesk `KEY_MAP` / macOS `KeyboardMode::Map` key name accepted by
  /// `bind.sessionInputKey`.
  final String keyName;
}

typedef VibeIosVirtualModifierHoldCallback = FutureOr<void> Function(
  VibeIosVirtualModifier modifier,
  bool down,
);

/// Initial delay before long-press repeat starts on `⌫`, `Del`, and arrows.
const Duration kVibeIosVirtualKeyRepeatInitialDelay =
    Duration(milliseconds: 380);

/// Interval between repeated dispatches while holding a repeatable key.
const Duration kVibeIosVirtualKeyRepeatInterval = Duration(milliseconds: 65);

/// Descriptor for a dual-legend programming symbol or digit keycap on Page 1
/// (plus `` ~ ` `` on Page 2).
@immutable
class VibeIosDualLegendKeySpec {
  const VibeIosDualLegendKeySpec({
    required this.id,
    required this.primaryChar,
    required this.shiftedChar,
    required this.baseKeyCode,
  });

  final String id;
  final String primaryChar;
  final String shiftedChar;
  final String baseKeyCode;
}

/// Row 1 programming symbol dual-legend keys (10 keys, strictly mapped to
/// verified Rust `KEY_MAP` / single-char `.`).
const List<VibeIosDualLegendKeySpec> kVibeIosVirtualSymbolRowKeys = [
  VibeIosDualLegendKeySpec(
    id: 'sym_minus',
    primaryChar: '-',
    shiftedChar: '_',
    baseKeyCode: 'VK_MINUS',
  ),
  VibeIosDualLegendKeySpec(
    id: 'sym_equal',
    primaryChar: '=',
    shiftedChar: '+',
    baseKeyCode: 'VK_PLUS',
  ),
  VibeIosDualLegendKeySpec(
    id: 'sym_lbracket',
    primaryChar: '[',
    shiftedChar: '{',
    baseKeyCode: 'VK_LBRACKET',
  ),
  VibeIosDualLegendKeySpec(
    id: 'sym_rbracket',
    primaryChar: ']',
    shiftedChar: '}',
    baseKeyCode: 'VK_RBRACKET',
  ),
  VibeIosDualLegendKeySpec(
    id: 'sym_backslash',
    primaryChar: r'\',
    shiftedChar: '|',
    baseKeyCode: 'VK_BACKSLASH',
  ),
  VibeIosDualLegendKeySpec(
    id: 'sym_semicolon',
    primaryChar: ';',
    shiftedChar: ':',
    baseKeyCode: 'VK_SEMICOLON',
  ),
  VibeIosDualLegendKeySpec(
    id: 'sym_quote',
    primaryChar: "'",
    shiftedChar: '"',
    baseKeyCode: 'VK_QUOTE',
  ),
  VibeIosDualLegendKeySpec(
    id: 'sym_comma',
    primaryChar: ',',
    shiftedChar: '<',
    baseKeyCode: 'VK_COMMA',
  ),
  VibeIosDualLegendKeySpec(
    id: 'sym_period',
    primaryChar: '.',
    shiftedChar: '>',
    baseKeyCode: '.',
  ),
  VibeIosDualLegendKeySpec(
    id: 'sym_slash',
    primaryChar: '/',
    shiftedChar: '?',
    baseKeyCode: 'VK_SLASH',
  ),
];

/// Row 2 dual-legend digit keys (`1 !` .. `0 )`).
const List<VibeIosDualLegendKeySpec> kVibeIosVirtualDigitRowKeys = [
  VibeIosDualLegendKeySpec(
    id: 'digit_1',
    primaryChar: '1',
    shiftedChar: '!',
    baseKeyCode: '1',
  ),
  VibeIosDualLegendKeySpec(
    id: 'digit_2',
    primaryChar: '2',
    shiftedChar: '@',
    baseKeyCode: '2',
  ),
  VibeIosDualLegendKeySpec(
    id: 'digit_3',
    primaryChar: '3',
    shiftedChar: '#',
    baseKeyCode: '3',
  ),
  VibeIosDualLegendKeySpec(
    id: 'digit_4',
    primaryChar: '4',
    shiftedChar: r'$',
    baseKeyCode: '4',
  ),
  VibeIosDualLegendKeySpec(
    id: 'digit_5',
    primaryChar: '5',
    shiftedChar: '%',
    baseKeyCode: '5',
  ),
  VibeIosDualLegendKeySpec(
    id: 'digit_6',
    primaryChar: '6',
    shiftedChar: '^',
    baseKeyCode: '6',
  ),
  VibeIosDualLegendKeySpec(
    id: 'digit_7',
    primaryChar: '7',
    shiftedChar: '&',
    baseKeyCode: '7',
  ),
  VibeIosDualLegendKeySpec(
    id: 'digit_8',
    primaryChar: '8',
    shiftedChar: '*',
    baseKeyCode: '8',
  ),
  VibeIosDualLegendKeySpec(
    id: 'digit_9',
    primaryChar: '9',
    shiftedChar: '(',
    baseKeyCode: '9',
  ),
  VibeIosDualLegendKeySpec(
    id: 'digit_0',
    primaryChar: '0',
    shiftedChar: ')',
    baseKeyCode: '0',
  ),
];

/// Backtick / tilde dual-legend key on Page 2 (single-char `` ` `` since it is
/// not in Rust `KEY_MAP`).
const VibeIosDualLegendKeySpec kVibeIosVirtualTildeKey =
    VibeIosDualLegendKeySpec(
  id: 'page2_tilde',
  primaryChar: '`',
  shiftedChar: '~',
  baseKeyCode: '`',
);

/// Testable modifier-latch & dispatch controller for [VibeIosVirtualMacKeyboard].
///
/// - Default `comboLock == false` (one-shot latch): tapping `⌘` highlights it
///   locally without sending a bare modifier tap to macOS (preventing unwanted
///   CJK IME switches when cancelling `Shift`); tapping `C` dispatches an atomic
///   `⌘+C` combo and automatically releases all latched modifiers.
/// - `comboLock == true`: when [onModifierHoldChange] is provided, toggling
///   modifiers immediately holds/releases the corresponding real Mac modifier
///   keys on the remote host so `⌘+Tab` App Switcher cycling, repeated
///   `Ctrl+←/→` Space switching, and `⌘/⇧/⌥/⌃+Click` work identically to a
///   physical Mac keyboard.
/// - Call [clearModifiers] on dock close, tab switch to IME, drawer open, app
///   pause/hidden, and disconnect/dispose so modifiers can never stick.
class VibeIosVirtualMacKeyboardController extends ChangeNotifier {
  VibeIosVirtualMacKeyboardController({
    this.onModifierHoldChange,
    this.isInputAllowed,
  });

  final VibeIosVirtualModifierHoldCallback? onModifierHoldChange;
  final bool Function()? isInputAllowed;

  static const List<VibeIosVirtualModifier> _kCanonicalModifierOrder = [
    VibeIosVirtualModifier.ctrl,
    VibeIosVirtualModifier.alt,
    VibeIosVirtualModifier.shift,
    VibeIosVirtualModifier.command,
  ];

  bool _comboLock = false;
  bool _ctrl = false;
  bool _shift = false;
  bool _alt = false;
  bool _command = false;
  bool _capsLock = false;
  final Set<VibeIosVirtualModifier> _liveHeldModifiers =
      <VibeIosVirtualModifier>{};

  bool get comboLock => _comboLock;
  bool get ctrl => _ctrl;
  bool get shift => _shift;
  bool get alt => _alt;
  bool get command => _command;
  bool get capsLock => _capsLock;
  Set<VibeIosVirtualModifier> get liveHeldModifiers =>
      Set<VibeIosVirtualModifier>.unmodifiable(_liveHeldModifiers);

  bool get hasAnyModifier => _ctrl || _shift || _alt || _command;
  bool get hasNonShiftModifier => _ctrl || _alt || _command;
  bool get isShiftOnly => _shift && !hasNonShiftModifier;

  bool _canPressRemoteModifier() {
    if (onModifierHoldChange == null) return false;
    final guard = isInputAllowed;
    return guard == null || guard();
  }

  bool _isModifierSelected(VibeIosVirtualModifier mod) {
    switch (mod) {
      case VibeIosVirtualModifier.ctrl:
        return _ctrl;
      case VibeIosVirtualModifier.shift:
        return _shift;
      case VibeIosVirtualModifier.alt:
        return _alt;
      case VibeIosVirtualModifier.command:
        return _command;
    }
  }

  void _syncLiveHeldModifiers() {
    final cb = onModifierHoldChange;
    if (cb == null) return;

    final target = <VibeIosVirtualModifier>{};
    if (_comboLock && _canPressRemoteModifier()) {
      for (final mod in _kCanonicalModifierOrder) {
        if (_isModifierSelected(mod)) {
          target.add(mod);
        }
      }
    }

    // Release modifiers no longer held in reverse canonical order.
    for (final mod in _kCanonicalModifierOrder.reversed) {
      if (_liveHeldModifiers.contains(mod) && !target.contains(mod)) {
        _liveHeldModifiers.remove(mod);
        final res = cb(mod, false);
        if (res is Future<void>) unawaited(res);
      }
    }

    // Press newly held modifiers in canonical order.
    for (final mod in _kCanonicalModifierOrder) {
      if (target.contains(mod) && !_liveHeldModifiers.contains(mod)) {
        _liveHeldModifiers.add(mod);
        final res = cb(mod, true);
        if (res is Future<void>) unawaited(res);
      }
    }
  }

  List<Future<void>> _releaseAllLiveHeldModifiers() {
    final cb = onModifierHoldChange;
    if (cb == null || _liveHeldModifiers.isEmpty) {
      _liveHeldModifiers.clear();
      return const <Future<void>>[];
    }
    final pending = <Future<void>>[];
    for (final mod in _kCanonicalModifierOrder.reversed) {
      if (_liveHeldModifiers.remove(mod)) {
        final res = cb(mod, false);
        if (res is Future<void>) {
          pending.add(res);
        }
      }
    }
    return pending;
  }

  void setComboLock(bool enabled) {
    if (_comboLock == enabled) return;
    _comboLock = enabled;
    if (!enabled) {
      _ctrl = false;
      _shift = false;
      _alt = false;
      _command = false;
    }
    _syncLiveHeldModifiers();
    notifyListeners();
  }

  void toggleComboLock() => setComboLock(!_comboLock);

  void toggleCtrl() {
    _ctrl = !_ctrl;
    _syncLiveHeldModifiers();
    notifyListeners();
  }

  void toggleShift() {
    _shift = !_shift;
    _syncLiveHeldModifiers();
    notifyListeners();
  }

  void toggleAlt() {
    _alt = !_alt;
    _syncLiveHeldModifiers();
    notifyListeners();
  }

  void toggleCommand() {
    _command = !_command;
    _syncLiveHeldModifiers();
    notifyListeners();
  }

  void toggleCapsLock() {
    _capsLock = !_capsLock;
    notifyListeners();
  }

  /// Releases all latched & remotely held modifiers and resets `comboLock`.
  /// Returns a [Future] that completes once all remote modifier release calls
  /// finish (completing immediately when no modifiers were remotely held).
  Future<void> clearModifiersAndWait() {
    final hadHeld = _liveHeldModifiers.isNotEmpty;
    if (!_comboLock && !_ctrl && !_shift && !_alt && !_command && !hadHeld) {
      return Future<void>.value();
    }
    _comboLock = false;
    _ctrl = false;
    _shift = false;
    _alt = false;
    _command = false;
    final pending = _releaseAllLiveHeldModifiers();
    notifyListeners();
    if (pending.isEmpty) return Future<void>.value();
    return Future.wait(pending).then((_) {});
  }

  /// Releases all latched & remotely held modifiers and resets `comboLock`.
  void clearModifiers() {
    unawaited(clearModifiersAndWait());
  }

  void releaseOneShotModifiersIfNeeded() {
    if (_comboLock || !hasAnyModifier) return;
    _ctrl = false;
    _shift = false;
    _alt = false;
    _command = false;
    notifyListeners();
  }

  /// Filters out modifiers already held down on the remote Mac in Combo Lock
  /// mode so atomic key presses never prematurely release a held modifier.
  ({bool ctrl, bool shift, bool alt, bool command})
      filterOutLiveHeldModifiers({
    required bool ctrl,
    required bool shift,
    required bool alt,
    required bool command,
  }) =>
          (
            ctrl: ctrl &&
                !_liveHeldModifiers.contains(VibeIosVirtualModifier.ctrl),
            shift: shift &&
                !_liveHeldModifiers.contains(VibeIosVirtualModifier.shift),
            alt: alt &&
                !_liveHeldModifiers.contains(VibeIosVirtualModifier.alt),
            command: command &&
                !_liveHeldModifiers.contains(VibeIosVirtualModifier.command),
          );

  ({bool ctrl, bool shift, bool alt, bool command}) snapshotModifiers() =>
      filterOutLiveHeldModifiers(
        ctrl: _ctrl,
        shift: _shift,
        alt: _alt,
        command: _command,
      );

  /// Wraps a remote mouse click action with any one-shot latched modifiers
  /// (e.g. tapping `⌘` then tapping a symbol on the canvas triggers `⌘+Click`).
  /// In Combo Lock mode modifiers are already held remotely, so [action] runs
  /// directly.
  Future<void> runWithOneShotModifiers(Future<void> Function() action) async {
    if (_comboLock || !hasAnyModifier || !_canPressRemoteModifier()) {
      await action();
      return;
    }
    final cb = onModifierHoldChange!;
    final mods = <VibeIosVirtualModifier>[
      for (final mod in _kCanonicalModifierOrder)
        if (_isModifierSelected(mod)) mod,
    ];
    final pressed = <VibeIosVirtualModifier>[];
    try {
      for (final mod in mods) {
        await cb(mod, true);
        pressed.add(mod);
      }
      await action();
    } finally {
      for (final mod in pressed.reversed) {
        await cb(mod, false);
      }
      releaseOneShotModifiersIfNeeded();
    }
  }

  /// Dispatches a dual-legend symbol/digit keycap (Row 1, Row 2, or `` ~ ` ``).
  void dispatchDualLegendKey({
    required VibeIosDualLegendKeySpec spec,
    required VibeIosVirtualSendKey onSendKey,
    required VibeIosVirtualSendString onSendString,
  }) {
    if (hasNonShiftModifier) {
      final mods = snapshotModifiers();
      onSendKey(
        name: spec.baseKeyCode,
        ctrl: mods.ctrl,
        shift: mods.shift,
        alt: mods.alt,
        command: mods.command,
      );
    } else if (_shift) {
      onSendString(spec.shiftedChar);
    } else {
      onSendString(spec.primaryChar);
    }
    releaseOneShotModifiersIfNeeded();
  }

  /// Dispatches an alphabetic key (`a`..`z`), honoring `Shift XOR CapsLock`
  /// for plain text input and lowercase base letter + modifiers for shortcuts.
  void dispatchLetterKey({
    required String lowerLetter,
    required VibeIosVirtualSendKey onSendKey,
    required VibeIosVirtualSendString onSendString,
  }) {
    final lower = lowerLetter.toLowerCase();
    if (hasNonShiftModifier) {
      final mods = snapshotModifiers();
      onSendKey(
        name: lower,
        ctrl: mods.ctrl,
        shift: mods.shift,
        alt: mods.alt,
        command: mods.command,
      );
    } else {
      final uppercase = _shift ^ _capsLock;
      onSendString(uppercase ? lower.toUpperCase() : lower);
    }
    releaseOneShotModifiersIfNeeded();
  }

  /// Dispatches a non-text keycode (e.g. `VK_ESCAPE`, `VK_F1`, `VK_RETURN`,
  /// or preset macOS combo key like `⌘L` / `⌘Tab` / `⌘Space`).
  void dispatchKeyCode({
    required String keyCode,
    required VibeIosVirtualSendKey onSendKey,
    bool extraCtrl = false,
    bool extraShift = false,
    bool extraAlt = false,
    bool extraCommand = false,
    bool releaseModifiers = true,
  }) {
    final mods = filterOutLiveHeldModifiers(
      ctrl: _ctrl || extraCtrl,
      shift: _shift || extraShift,
      alt: _alt || extraAlt,
      command: _command || extraCommand,
    );
    onSendKey(
      name: keyCode,
      ctrl: mods.ctrl,
      shift: mods.shift,
      alt: mods.alt,
      command: mods.command,
    );
    if (releaseModifiers) {
      releaseOneShotModifiersIfNeeded();
    }
  }

  @override
  void dispose() {
    final pending = _releaseAllLiveHeldModifiers();
    if (pending.isNotEmpty) {
      unawaited(Future.wait(pending));
    }
    super.dispose();
  }
}

/// 2-page swipeable darkroom Mac virtual keyboard (`P11`).
///
/// - Top `42pt` modifier bar fixed across both pages (`Combo Lock` + `Control`,
///   `Shift`, `Option`, `⌘`).
/// - Page 1: 10 dual-legend programming symbols + 10 dual-legend digits +
///   QWERTY + `⌫` (long-press repeat) + `Space` (`1.5×`) + `Enter` (`1.5×`).
/// - Page 2: 5×6 uniform Mac function/navigation/IDE grid (`Esc`, `Tab`,
///   `` ~ ` ``, `⌘L`, `⌘K`, `⌘S`, `F1–F12`, `⌘Tab`, `Home`/`End`/`PgUp`/`PgDn`,
///   `Del` repeat, `Caps` with lit dot, `⌘Space`, inverted-T arrows repeat) —
///   zero Windows dead keys.
/// - Zero `BackdropFilter`, zero `VibeGlassCard`, 100% `VibeL10n` bilingual.
class VibeIosVirtualMacKeyboard extends StatefulWidget {
  const VibeIosVirtualMacKeyboard({
    super.key,
    required this.controller,
    required this.onSendKey,
    required this.onSendString,
    this.repeatInitialDelay = kVibeIosVirtualKeyRepeatInitialDelay,
    this.repeatInterval = kVibeIosVirtualKeyRepeatInterval,
  });

  final VibeIosVirtualMacKeyboardController controller;
  final VibeIosVirtualSendKey onSendKey;
  final VibeIosVirtualSendString onSendString;
  final Duration repeatInitialDelay;
  final Duration repeatInterval;

  static const Color kBoardBg = Color(0xFF0C0E12);
  static const Color kKeycapBg = Color(0xFF262934);
  static const Color kKeycapPressed = Color(0xFF3A3F4D);
  static const Color kKeycapFunction = Color(0xFF1D202A);
  static const Color kBorder = Color.fromRGBO(255, 255, 255, 0.10);
  static const Color kAccent = Color(0xFFFFFFFF);
  static const Color kAccentEnd = Color(0xFFE5E7EB);
  static const Color kAccentOnColor = Color(0xFF111318);
  static const Color kTextPrimary = Color(0xFFF3F5F9);
  static const Color kTextSecondary = Color(0xFF9CA3AF);
  static const Color kTextMuted = Color(0xFF6B7280);
  static const Color kSuccess = Color(0xFF34D399);
  static const Color kDotInactive = Color(0xFF4B5263);

  static const double kPortraitContentHeight = 272.0;
  static const double kLandscapeContentHeight = 186.0;

  static const Key boardKey = Key('vibe_ios_virtual_mac_keyboard');
  static const Key comboLockKey = Key('vibe_ios_vkb_combo_lock');
  static const Key modCtrlKey = Key('vibe_ios_vkb_mod_ctrl');
  static const Key modShiftKey = Key('vibe_ios_vkb_mod_shift');
  static const Key modAltKey = Key('vibe_ios_vkb_mod_alt');
  static const Key modCmdKey = Key('vibe_ios_vkb_mod_cmd');
  static const Key pageViewKey = Key('vibe_ios_vkb_page_view');
  static const Key capsDotKey = Key('vibe_ios_vkb_caps_dot');

  static Key pageDotKey(int pageIndex) => Key('vibe_ios_vkb_page_dot_$pageIndex');
  static Key keycapKey(String id) => Key('vibe_ios_vkb_key_$id');

  /// Returns exact rendered board height (including bottom safe area) for
  /// responsive portrait / landscape layouts and anti-occlusion math.
  static double computeBoardHeight({
    required Size viewportSize,
    required EdgeInsets viewPadding,
  }) {
    final isLandscapePhone =
        viewportSize.width > viewportSize.height && viewportSize.height < 500;
    final contentHeight =
        isLandscapePhone ? kLandscapeContentHeight : kPortraitContentHeight;
    return contentHeight + viewPadding.bottom;
  }

  @override
  State<VibeIosVirtualMacKeyboard> createState() =>
      _VibeIosVirtualMacKeyboardState();
}

class _VibeIosVirtualMacKeyboardState extends State<VibeIosVirtualMacKeyboard> {
  final PageController _pageController = PageController();
  int _activePage = 0;

  @override
  void dispose() {
    _pageController.dispose();
    super.dispose();
  }

  void _animateToPage(int page) {
    if (page == _activePage) return;
    setState(() => _activePage = page);
    if (_pageController.hasClients) {
      _pageController.animateToPage(
        page,
        duration: const Duration(milliseconds: 180),
        curve: Curves.easeOutCubic,
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = VibeL10n.of(context);
    final viewportSize = MediaQuery.sizeOf(context);
    final viewPadding = MediaQuery.paddingOf(context);
    final isLandscapePhone =
        viewportSize.width > viewportSize.height && viewportSize.height < 500;
    final totalHeight = VibeIosVirtualMacKeyboard.computeBoardHeight(
      viewportSize: viewportSize,
      viewPadding: viewPadding,
    );
    final modBarHeight = isLandscapePhone ? 36.0 : 42.0;
    final pageDotsHeight = isLandscapePhone ? 18.0 : 20.0;
    final sidePadding = math.max(viewPadding.left, viewPadding.right) + 6.0;

    return Focus(
      canRequestFocus: false,
      descendantsAreFocusable: false,
      child: AnimatedBuilder(
        animation: widget.controller,
        builder: (context, _) {
          return Container(
            key: VibeIosVirtualMacKeyboard.boardKey,
            width: double.infinity,
            height: totalHeight,
            color: VibeIosVirtualMacKeyboard.kBoardBg,
            padding: EdgeInsets.only(bottom: viewPadding.bottom),
            child: Column(
              children: [
                _buildModifierBar(
                  l10n: l10n,
                  height: modBarHeight,
                  sidePadding: sidePadding,
                  compact: isLandscapePhone,
                ),
                Expanded(
                  child: PageView(
                    key: VibeIosVirtualMacKeyboard.pageViewKey,
                    controller: _pageController,
                    onPageChanged: (idx) {
                      if (_activePage != idx) {
                        setState(() => _activePage = idx);
                      }
                    },
                    children: [
                      _buildPage1(
                        sidePadding: sidePadding,
                        compact: isLandscapePhone,
                      ),
                      _buildPage2(
                        sidePadding: sidePadding,
                        compact: isLandscapePhone,
                      ),
                    ],
                  ),
                ),
                _buildPageIndicator(
                  l10n: l10n,
                  height: pageDotsHeight,
                ),
              ],
            ),
          );
        },
      ),
    );
  }

  Widget _buildModifierBar({
    required VibeStrings l10n,
    required double height,
    required double sidePadding,
    required bool compact,
  }) {
    final c = widget.controller;
    return Container(
      height: height,
      padding: EdgeInsets.symmetric(horizontal: sidePadding),
      decoration: const BoxDecoration(
        color: Color(0xFF14171F),
        border: Border(
          bottom: BorderSide(
            color: VibeIosVirtualMacKeyboard.kBorder,
            width: 0.5,
          ),
        ),
      ),
      child: Row(
        children: [
          Semantics(
            toggled: c.comboLock,
            button: true,
            label: l10n.iosKbComboLockLabel,
            child: GestureDetector(
              key: VibeIosVirtualMacKeyboard.comboLockKey,
              behavior: HitTestBehavior.opaque,
              onTap: c.toggleComboLock,
              child: ConstrainedBox(
                constraints: const BoxConstraints(minWidth: 44),
                child: SizedBox(
                  height: height,
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Container(
                        width: compact ? 15 : 17,
                        height: compact ? 15 : 17,
                        decoration: BoxDecoration(
                          color: c.comboLock
                              ? VibeIosVirtualMacKeyboard.kAccent
                              : Colors.transparent,
                          borderRadius: BorderRadius.circular(4),
                          border: Border.all(
                            color: c.comboLock
                                ? VibeIosVirtualMacKeyboard.kAccent
                                : VibeIosVirtualMacKeyboard.kTextSecondary,
                            width: 1.3,
                          ),
                        ),
                        child: c.comboLock
                            ? const Icon(
                                Icons.check_rounded,
                                size: 12,
                                color: VibeIosVirtualMacKeyboard.kAccentOnColor,
                              )
                            : null,
                      ),
                      const SizedBox(width: 6),
                      Text(
                        l10n.iosKbComboLockLabel,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: compact ? 11 : 12,
                          fontWeight:
                              c.comboLock ? FontWeight.w600 : FontWeight.w500,
                          color: c.comboLock
                              ? VibeIosVirtualMacKeyboard.kTextPrimary
                              : VibeIosVirtualMacKeyboard.kTextSecondary,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
          const SizedBox(width: 6),
          Expanded(
            child: Row(
              mainAxisAlignment: MainAxisAlignment.end,
              children: [
                Flexible(
                  child: _ModifierPill(
                    key: VibeIosVirtualMacKeyboard.modCtrlKey,
                    label: l10n.iosKbModControl,
                    active: c.ctrl,
                    compact: compact,
                    onTap: c.toggleCtrl,
                  ),
                ),
                const SizedBox(width: 4),
                Flexible(
                  child: _ModifierPill(
                    key: VibeIosVirtualMacKeyboard.modShiftKey,
                    label: l10n.iosKbModShift,
                    active: c.shift,
                    compact: compact,
                    onTap: c.toggleShift,
                  ),
                ),
                const SizedBox(width: 4),
                Flexible(
                  child: _ModifierPill(
                    key: VibeIosVirtualMacKeyboard.modAltKey,
                    label: l10n.iosKbModOption,
                    active: c.alt,
                    compact: compact,
                    onTap: c.toggleAlt,
                  ),
                ),
                const SizedBox(width: 4),
                _ModifierPill(
                  key: VibeIosVirtualMacKeyboard.modCmdKey,
                  label: l10n.iosKbModCommand,
                  active: c.command,
                  compact: compact,
                  minWidth: 44,
                  onTap: c.toggleCommand,
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildPage1({
    required double sidePadding,
    required bool compact,
  }) {
    final c = widget.controller;
    final rowGap = compact ? 3.0 : 5.0;
    final colGap = compact ? 3.0 : 4.0;
    final highlightUpper = c.isShiftOnly;
    final showUpperLetters = (c.shift ^ c.capsLock) && !c.hasNonShiftModifier;

    return Padding(
      padding: EdgeInsets.fromLTRB(
        sidePadding,
        compact ? 4 : 6,
        sidePadding,
        compact ? 2 : 4,
      ),
      child: Column(
        children: [
          // Row 1: 10 dual-legend programming symbol keys
          Expanded(
            child: Row(
              children: [
                for (var i = 0; i < kVibeIosVirtualSymbolRowKeys.length; i++) ...[
                  if (i > 0) SizedBox(width: colGap),
                  Expanded(
                    child: _DualLegendKeycap(
                      key: VibeIosVirtualMacKeyboard.keycapKey(
                        kVibeIosVirtualSymbolRowKeys[i].id,
                      ),
                      spec: kVibeIosVirtualSymbolRowKeys[i],
                      highlightShifted: highlightUpper,
                      compact: compact,
                      onTap: () => c.dispatchDualLegendKey(
                        spec: kVibeIosVirtualSymbolRowKeys[i],
                        onSendKey: widget.onSendKey,
                        onSendString: widget.onSendString,
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ),
          SizedBox(height: rowGap),
          // Row 2: 10 dual-legend digit keys
          Expanded(
            child: Row(
              children: [
                for (var i = 0; i < kVibeIosVirtualDigitRowKeys.length; i++) ...[
                  if (i > 0) SizedBox(width: colGap),
                  Expanded(
                    child: _DualLegendKeycap(
                      key: VibeIosVirtualMacKeyboard.keycapKey(
                        kVibeIosVirtualDigitRowKeys[i].id,
                      ),
                      spec: kVibeIosVirtualDigitRowKeys[i],
                      highlightShifted: highlightUpper,
                      compact: compact,
                      onTap: () => c.dispatchDualLegendKey(
                        spec: kVibeIosVirtualDigitRowKeys[i],
                        onSendKey: widget.onSendKey,
                        onSendString: widget.onSendString,
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ),
          SizedBox(height: rowGap),
          // Row 3: QWERTY
          Expanded(
            child: Row(
              children: [
                for (var i = 0; i < _kQwertyRow.length; i++) ...[
                  if (i > 0) SizedBox(width: colGap),
                  Expanded(
                    child: _SingleKeycap(
                      key: VibeIosVirtualMacKeyboard.keycapKey(
                        'letter_${_kQwertyRow[i]}',
                      ),
                      label: showUpperLetters
                          ? _kQwertyRow[i].toUpperCase()
                          : _kQwertyRow[i],
                      compact: compact,
                      onTap: () => c.dispatchLetterKey(
                        lowerLetter: _kQwertyRow[i],
                        onSendKey: widget.onSendKey,
                        onSendString: widget.onSendString,
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ),
          SizedBox(height: rowGap),
          // Row 4: ASDFGHJKL + Backspace (repeat)
          Expanded(
            child: Row(
              children: [
                for (var i = 0; i < _kAsdfRow.length; i++) ...[
                  if (i > 0) SizedBox(width: colGap),
                  Expanded(
                    child: _SingleKeycap(
                      key: VibeIosVirtualMacKeyboard.keycapKey(
                        'letter_${_kAsdfRow[i]}',
                      ),
                      label: showUpperLetters
                          ? _kAsdfRow[i].toUpperCase()
                          : _kAsdfRow[i],
                      compact: compact,
                      onTap: () => c.dispatchLetterKey(
                        lowerLetter: _kAsdfRow[i],
                        onSendKey: widget.onSendKey,
                        onSendString: widget.onSendString,
                      ),
                    ),
                  ),
                ],
                SizedBox(width: colGap),
                Expanded(
                  child: _RepeatableKeycap(
                    key: VibeIosVirtualMacKeyboard.keycapKey('backspace'),
                    label: '⌫',
                    isFunctionStyle: true,
                    compact: compact,
                    initialDelay: widget.repeatInitialDelay,
                    repeatInterval: widget.repeatInterval,
                    onFire: (mods) => widget.onSendKey(
                      name: 'VK_BACK',
                      ctrl: mods.ctrl,
                      shift: mods.shift,
                      alt: mods.alt,
                      command: mods.command,
                    ),
                    snapshotModifiers: c.snapshotModifiers,
                    onReleaseEnd: c.releaseOneShotModifiersIfNeeded,
                  ),
                ),
              ],
            ),
          ),
          SizedBox(height: rowGap),
          // Row 5: ZXCVBNM (7 × 10) + Space (15) + Enter (15)
          Expanded(
            child: Row(
              children: [
                for (var i = 0; i < _kZxcvRow.length; i++) ...[
                  if (i > 0) SizedBox(width: colGap),
                  Expanded(
                    flex: 10,
                    child: _SingleKeycap(
                      key: VibeIosVirtualMacKeyboard.keycapKey(
                        'letter_${_kZxcvRow[i]}',
                      ),
                      label: showUpperLetters
                          ? _kZxcvRow[i].toUpperCase()
                          : _kZxcvRow[i],
                      compact: compact,
                      onTap: () => c.dispatchLetterKey(
                        lowerLetter: _kZxcvRow[i],
                        onSendKey: widget.onSendKey,
                        onSendString: widget.onSendString,
                      ),
                    ),
                  ),
                ],
                SizedBox(width: colGap),
                Expanded(
                  flex: 15,
                  child: _SingleKeycap(
                    key: VibeIosVirtualMacKeyboard.keycapKey('space'),
                    label: 'Space',
                    isFunctionStyle: true,
                    compact: compact,
                    fontSizeOverride: compact ? 11 : 12.5,
                    onTap: () => c.dispatchKeyCode(
                      keyCode: 'VK_SPACE',
                      onSendKey: widget.onSendKey,
                    ),
                  ),
                ),
                SizedBox(width: colGap),
                Expanded(
                  flex: 15,
                  child: _SingleKeycap(
                    key: VibeIosVirtualMacKeyboard.keycapKey('enter'),
                    label: 'Enter',
                    isAccentStyle: true,
                    compact: compact,
                    fontSizeOverride: compact ? 11 : 12.5,
                    onTap: () => c.dispatchKeyCode(
                      keyCode: 'VK_RETURN',
                      onSendKey: widget.onSendKey,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildPage2({
    required double sidePadding,
    required bool compact,
  }) {
    final c = widget.controller;
    final rowGap = compact ? 3.0 : 5.0;
    final colGap = compact ? 4.0 : 5.0;

    Widget fnKey(
      String id,
      String label,
      String keyCode, {
      bool extraCommand = false,
      bool isAccent = false,
    }) {
      return Expanded(
        child: _SingleKeycap(
          key: VibeIosVirtualMacKeyboard.keycapKey(id),
          label: label,
          isFunctionStyle: !isAccent,
          isAccentStyle: isAccent,
          compact: compact,
          fontSizeOverride: compact ? 11 : 12.5,
          onTap: () => c.dispatchKeyCode(
            keyCode: keyCode,
            extraCommand: extraCommand,
            onSendKey: widget.onSendKey,
          ),
        ),
      );
    }

    Widget repeatKey(String id, String label, String keyCode) {
      return Expanded(
        child: _RepeatableKeycap(
          key: VibeIosVirtualMacKeyboard.keycapKey(id),
          label: label,
          isFunctionStyle: true,
          compact: compact,
          initialDelay: widget.repeatInitialDelay,
          repeatInterval: widget.repeatInterval,
          onFire: (mods) => widget.onSendKey(
            name: keyCode,
            ctrl: mods.ctrl,
            shift: mods.shift,
            alt: mods.alt,
            command: mods.command,
          ),
          snapshotModifiers: c.snapshotModifiers,
          onReleaseEnd: c.releaseOneShotModifiersIfNeeded,
        ),
      );
    }

    return Padding(
      padding: EdgeInsets.fromLTRB(
        sidePadding,
        compact ? 4 : 6,
        sidePadding,
        compact ? 2 : 4,
      ),
      child: Column(
        children: [
          // Row 1: Esc | Tab | ~ ` | ⌘L | ⌘K | ⌘S
          Expanded(
            child: Row(
              children: [
                fnKey('esc', 'Esc', 'VK_ESCAPE'),
                SizedBox(width: colGap),
                fnKey('tab', 'Tab', 'VK_TAB'),
                SizedBox(width: colGap),
                Expanded(
                  child: _DualLegendKeycap(
                    key: VibeIosVirtualMacKeyboard.keycapKey(
                      kVibeIosVirtualTildeKey.id,
                    ),
                    spec: kVibeIosVirtualTildeKey,
                    highlightShifted: c.isShiftOnly,
                    compact: compact,
                    isFunctionStyle: true,
                    onTap: () => c.dispatchDualLegendKey(
                      spec: kVibeIosVirtualTildeKey,
                      onSendKey: widget.onSendKey,
                      onSendString: widget.onSendString,
                    ),
                  ),
                ),
                SizedBox(width: colGap),
                fnKey('cmd_l', '⌘L', 'l', extraCommand: true),
                SizedBox(width: colGap),
                fnKey('cmd_k', '⌘K', 'k', extraCommand: true),
                SizedBox(width: colGap),
                fnKey('cmd_s', '⌘S', 's', extraCommand: true),
              ],
            ),
          ),
          SizedBox(height: rowGap),
          // Row 2: F1 | F2 | F3 | ⌘Tab | Home | PgUp
          Expanded(
            child: Row(
              children: [
                fnKey('f1', 'F1', 'VK_F1'),
                SizedBox(width: colGap),
                fnKey('f2', 'F2', 'VK_F2'),
                SizedBox(width: colGap),
                fnKey('f3', 'F3', 'VK_F3'),
                SizedBox(width: colGap),
                fnKey('cmd_tab', '⌘Tab', 'VK_TAB', extraCommand: true),
                SizedBox(width: colGap),
                fnKey('home', 'Home', 'VK_HOME'),
                SizedBox(width: colGap),
                fnKey('pgup', 'PgUp', 'VK_PRIOR'),
              ],
            ),
          ),
          SizedBox(height: rowGap),
          // Row 3: F4 | F5 | F6 | Del (repeat) | End | PgDn
          Expanded(
            child: Row(
              children: [
                fnKey('f4', 'F4', 'VK_F4'),
                SizedBox(width: colGap),
                fnKey('f5', 'F5', 'VK_F5'),
                SizedBox(width: colGap),
                fnKey('f6', 'F6', 'VK_F6'),
                SizedBox(width: colGap),
                repeatKey('del', 'Del', 'VK_DELETE'),
                SizedBox(width: colGap),
                fnKey('end', 'End', 'VK_END'),
                SizedBox(width: colGap),
                fnKey('pgdn', 'PgDn', 'VK_NEXT'),
              ],
            ),
          ),
          SizedBox(height: rowGap),
          // Row 4: F7 | F8 | F9 | Caps (indicator) | ▲ | ⌘Space
          Expanded(
            child: Row(
              children: [
                fnKey('f7', 'F7', 'VK_F7'),
                SizedBox(width: colGap),
                fnKey('f8', 'F8', 'VK_F8'),
                SizedBox(width: colGap),
                fnKey('f9', 'F9', 'VK_F9'),
                SizedBox(width: colGap),
                Expanded(
                  child: _SingleKeycap(
                    key: VibeIosVirtualMacKeyboard.keycapKey('caps'),
                    label: 'Caps',
                    isFunctionStyle: true,
                    compact: compact,
                    fontSizeOverride: compact ? 11 : 12.5,
                    indicatorDot: Container(
                      key: VibeIosVirtualMacKeyboard.capsDotKey,
                      width: 6,
                      height: 6,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        color: c.capsLock
                            ? VibeIosVirtualMacKeyboard.kSuccess
                            : VibeIosVirtualMacKeyboard.kDotInactive,
                      ),
                    ),
                    onTap: () {
                      c.toggleCapsLock();
                      widget.onSendKey(
                        name: 'VK_CAPITAL',
                        ctrl: false,
                        shift: false,
                        alt: false,
                        command: false,
                      );
                    },
                  ),
                ),
                SizedBox(width: colGap),
                repeatKey('up', '▲', 'VK_UP'),
                SizedBox(width: colGap),
                fnKey('cmd_space', '⌘Space', 'VK_SPACE', extraCommand: true),
              ],
            ),
          ),
          SizedBox(height: rowGap),
          // Row 5: F10 | F11 | F12 | ◀ | ▼ | ▶
          Expanded(
            child: Row(
              children: [
                fnKey('f10', 'F10', 'VK_F10'),
                SizedBox(width: colGap),
                fnKey('f11', 'F11', 'VK_F11'),
                SizedBox(width: colGap),
                fnKey('f12', 'F12', 'VK_F12'),
                SizedBox(width: colGap),
                repeatKey('left', '◀', 'VK_LEFT'),
                SizedBox(width: colGap),
                repeatKey('down', '▼', 'VK_DOWN'),
                SizedBox(width: colGap),
                repeatKey('right', '▶', 'VK_RIGHT'),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildPageIndicator({
    required VibeStrings l10n,
    required double height,
  }) {
    return SizedBox(
      height: height,
      child: Row(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          for (var i = 0; i < 2; i++)
            Semantics(
              button: true,
              selected: _activePage == i,
              label: l10n.iosKbPageLabel(i + 1, 2),
              child: GestureDetector(
                key: VibeIosVirtualMacKeyboard.pageDotKey(i),
                behavior: HitTestBehavior.opaque,
                onTap: () => _animateToPage(i),
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 6),
                  child: Center(
                    child: AnimatedContainer(
                      duration: const Duration(milliseconds: 160),
                      width: _activePage == i ? 18 : 12,
                      height: 4,
                      decoration: BoxDecoration(
                        color: _activePage == i
                            ? VibeIosVirtualMacKeyboard.kTextPrimary
                            : VibeIosVirtualMacKeyboard.kDotInactive,
                        borderRadius: BorderRadius.circular(999),
                      ),
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

const List<String> _kQwertyRow = [
  'q',
  'w',
  'e',
  'r',
  't',
  'y',
  'u',
  'i',
  'o',
  'p',
];

const List<String> _kAsdfRow = [
  'a',
  's',
  'd',
  'f',
  'g',
  'h',
  'j',
  'k',
  'l',
];

const List<String> _kZxcvRow = [
  'z',
  'x',
  'c',
  'v',
  'b',
  'n',
  'm',
];

class _ModifierPill extends StatelessWidget {
  const _ModifierPill({
    super.key,
    required this.label,
    required this.active,
    required this.compact,
    required this.onTap,
    this.minWidth = 44.0,
  });

  final String label;
  final bool active;
  final bool compact;
  final VoidCallback onTap;
  final double minWidth;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      selected: active,
      label: label,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: ConstrainedBox(
          constraints: BoxConstraints(minWidth: minWidth),
          child: Container(
            height: compact ? 26 : 30,
            padding: EdgeInsets.symmetric(horizontal: compact ? 7 : 9),
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: active
                  ? VibeIosVirtualMacKeyboard.kAccent
                  : VibeIosVirtualMacKeyboard.kKeycapBg,
              borderRadius: BorderRadius.circular(7),
              border: Border.all(
                color: active
                    ? VibeIosVirtualMacKeyboard.kAccent
                    : VibeIosVirtualMacKeyboard.kBorder,
                width: 0.75,
              ),
            ),
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              softWrap: false,
              style: TextStyle(
                fontSize: compact ? 10.5 : 11.5,
                fontWeight: FontWeight.w600,
                color: active
                    ? VibeIosVirtualMacKeyboard.kAccentOnColor
                    : VibeIosVirtualMacKeyboard.kTextPrimary,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _DualLegendKeycap extends StatefulWidget {
  const _DualLegendKeycap({
    super.key,
    required this.spec,
    required this.highlightShifted,
    required this.compact,
    required this.onTap,
    this.isFunctionStyle = false,
  });

  final VibeIosDualLegendKeySpec spec;
  final bool highlightShifted;
  final bool compact;
  final VoidCallback onTap;
  final bool isFunctionStyle;

  @override
  State<_DualLegendKeycap> createState() => _DualLegendKeycapState();
}

class _DualLegendKeycapState extends State<_DualLegendKeycap> {
  bool _pressed = false;

  @override
  Widget build(BuildContext context) {
    final bg = _pressed
        ? VibeIosVirtualMacKeyboard.kKeycapPressed
        : (widget.isFunctionStyle
            ? VibeIosVirtualMacKeyboard.kKeycapFunction
            : VibeIosVirtualMacKeyboard.kKeycapBg);
    final upperColor = widget.highlightShifted
        ? VibeIosVirtualMacKeyboard.kAccent
        : VibeIosVirtualMacKeyboard.kTextMuted;
    final lowerColor = widget.highlightShifted
        ? VibeIosVirtualMacKeyboard.kTextSecondary
        : VibeIosVirtualMacKeyboard.kTextPrimary;

    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTapDown: (_) => setState(() => _pressed = true),
      onTapUp: (_) {
        if (_pressed) setState(() => _pressed = false);
      },
      onTapCancel: () {
        if (_pressed) setState(() => _pressed = false);
      },
      onTap: widget.onTap,
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: bg,
          borderRadius: BorderRadius.circular(6),
          border: Border.all(
            color: widget.highlightShifted
                ? VibeIosVirtualMacKeyboard.kAccent.withAlpha(110)
                : const Color(0x14FFFFFF),
            width: 0.5,
          ),
        ),
        child: Center(
          child: widget.compact
              ? Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      widget.spec.primaryChar,
                      style: TextStyle(
                        fontSize: 11.5,
                        height: 1.0,
                        fontWeight: FontWeight.w600,
                        color: lowerColor,
                      ),
                    ),
                    const SizedBox(width: 2),
                    Text(
                      widget.spec.shiftedChar,
                      style: TextStyle(
                        fontSize: 9.5,
                        height: 1.0,
                        fontWeight: widget.highlightShifted
                            ? FontWeight.w700
                            : FontWeight.w500,
                        color: upperColor,
                      ),
                    ),
                  ],
                )
              : Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      widget.spec.shiftedChar,
                      style: TextStyle(
                        fontSize: 9.5,
                        height: 1.05,
                        fontWeight: widget.highlightShifted
                            ? FontWeight.w700
                            : FontWeight.w500,
                        color: upperColor,
                      ),
                    ),
                    Text(
                      widget.spec.primaryChar,
                      style: TextStyle(
                        fontSize: 13.5,
                        height: 1.1,
                        fontWeight: FontWeight.w600,
                        color: lowerColor,
                      ),
                    ),
                  ],
                ),
        ),
      ),
    );
  }
}

class _SingleKeycap extends StatefulWidget {
  const _SingleKeycap({
    super.key,
    required this.label,
    required this.compact,
    required this.onTap,
    this.isFunctionStyle = false,
    this.isAccentStyle = false,
    this.fontSizeOverride,
    this.indicatorDot,
  });

  final String label;
  final bool compact;
  final VoidCallback onTap;
  final bool isFunctionStyle;
  final bool isAccentStyle;
  final double? fontSizeOverride;
  final Widget? indicatorDot;

  @override
  State<_SingleKeycap> createState() => _SingleKeycapState();
}

class _SingleKeycapState extends State<_SingleKeycap> {
  bool _pressed = false;

  @override
  Widget build(BuildContext context) {
    final Color? bg;
    final Gradient? gradient;
    if (widget.isAccentStyle) {
      bg = null;
      gradient = LinearGradient(
        begin: Alignment.topCenter,
        end: Alignment.bottomCenter,
        colors: _pressed
            ? const [Color(0xFFE5E7EB), Color(0xFFD1D5DB)]
            : const [
                VibeIosVirtualMacKeyboard.kAccent,
                VibeIosVirtualMacKeyboard.kAccentEnd,
              ],
      );
    } else if (_pressed) {
      bg = VibeIosVirtualMacKeyboard.kKeycapPressed;
      gradient = null;
    } else if (widget.isFunctionStyle) {
      bg = VibeIosVirtualMacKeyboard.kKeycapFunction;
      gradient = null;
    } else {
      bg = VibeIosVirtualMacKeyboard.kKeycapBg;
      gradient = null;
    }

    final borderColor = widget.isAccentStyle
        ? const Color.fromRGBO(255, 255, 255, 0.45)
        : const Color(0x14FFFFFF);

    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTapDown: (_) => setState(() => _pressed = true),
      onTapUp: (_) {
        if (_pressed) setState(() => _pressed = false);
      },
      onTapCancel: () {
        if (_pressed) setState(() => _pressed = false);
      },
      onTap: widget.onTap,
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: bg,
          gradient: gradient,
          borderRadius: BorderRadius.circular(6),
          border: Border.all(color: borderColor, width: 0.6),
        ),
        child: Stack(
          alignment: Alignment.center,
          children: [
            Center(
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 2),
                child: Text(
                  widget.label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  softWrap: false,
                  style: TextStyle(
                    fontSize:
                        widget.fontSizeOverride ?? (widget.compact ? 12 : 14.5),
                    fontWeight: FontWeight.w600,
                    color: widget.isAccentStyle
                        ? VibeIosVirtualMacKeyboard.kAccentOnColor
                        : VibeIosVirtualMacKeyboard.kTextPrimary,
                  ),
                ),
              ),
            ),
            if (widget.indicatorDot != null)
              Positioned(
                top: 4,
                right: 5,
                child: widget.indicatorDot!,
              ),
          ],
        ),
      ),
    );
  }
}

class _RepeatableKeycap extends StatefulWidget {
  const _RepeatableKeycap({
    super.key,
    required this.label,
    required this.compact,
    required this.initialDelay,
    required this.repeatInterval,
    required this.onFire,
    required this.snapshotModifiers,
    required this.onReleaseEnd,
    this.isFunctionStyle = false,
  });

  final String label;
  final bool compact;
  final Duration initialDelay;
  final Duration repeatInterval;
  final void Function(({bool ctrl, bool shift, bool alt, bool command}) mods)
      onFire;
  final ({bool ctrl, bool shift, bool alt, bool command}) Function()
      snapshotModifiers;
  final VoidCallback onReleaseEnd;
  final bool isFunctionStyle;

  @override
  State<_RepeatableKeycap> createState() => _RepeatableKeycapState();
}

class _RepeatableKeycapState extends State<_RepeatableKeycap> {
  bool _pressed = false;
  int? _activePointer;
  Offset _downPosition = Offset.zero;
  bool _didRepeat = false;
  bool _cancelledByMove = false;
  Timer? _initialTimer;
  Timer? _repeatTimer;
  ({bool ctrl, bool shift, bool alt, bool command}) _heldMods = (
    ctrl: false,
    shift: false,
    alt: false,
    command: false,
  );

  void _cancelTimers() {
    _initialTimer?.cancel();
    _initialTimer = null;
    _repeatTimer?.cancel();
    _repeatTimer = null;
  }

  void _handleDown(PointerDownEvent event) {
    if (_activePointer != null) return;
    _activePointer = event.pointer;
    _downPosition = event.position;
    _didRepeat = false;
    _cancelledByMove = false;
    _heldMods = widget.snapshotModifiers();
    setState(() => _pressed = true);

    _cancelTimers();
    _initialTimer = Timer(widget.initialDelay, () {
      if (!mounted || !_pressed || _cancelledByMove) return;
      _didRepeat = true;
      widget.onFire(_heldMods);
      _repeatTimer = Timer.periodic(widget.repeatInterval, (_) {
        if (!mounted || !_pressed || _cancelledByMove) {
          _cancelTimers();
          return;
        }
        widget.onFire(_heldMods);
      });
    });
  }

  void _handleMove(PointerMoveEvent event) {
    if (_activePointer != event.pointer || _cancelledByMove) return;
    if ((event.position - _downPosition).distance > kTouchSlop) {
      _cancelledByMove = true;
      _cancelTimers();
      if (_pressed && mounted) {
        setState(() => _pressed = false);
      } else {
        _pressed = false;
      }
      if (_didRepeat) {
        widget.onReleaseEnd();
      }
    }
  }

  void _handleUp(PointerUpEvent event) {
    if (_activePointer != event.pointer) return;
    final shouldTapFire = !_cancelledByMove && !_didRepeat;
    final shouldRelease = !_cancelledByMove;
    _activePointer = null;
    _cancelTimers();
    if (_pressed && mounted) {
      setState(() => _pressed = false);
    } else {
      _pressed = false;
    }
    if (shouldTapFire) {
      widget.onFire(_heldMods);
    }
    if (shouldRelease) {
      widget.onReleaseEnd();
    }
  }

  void _handleCancel(PointerCancelEvent event) {
    if (_activePointer != event.pointer) return;
    final hadFired = _didRepeat && !_cancelledByMove;
    _activePointer = null;
    _cancelTimers();
    if (_pressed && mounted) {
      setState(() => _pressed = false);
    } else {
      _pressed = false;
    }
    if (hadFired) {
      widget.onReleaseEnd();
    }
  }

  @override
  void dispose() {
    _cancelTimers();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final bg = _pressed
        ? VibeIosVirtualMacKeyboard.kKeycapPressed
        : (widget.isFunctionStyle
            ? VibeIosVirtualMacKeyboard.kKeycapFunction
            : VibeIosVirtualMacKeyboard.kKeycapBg);

    return Listener(
      behavior: HitTestBehavior.opaque,
      onPointerDown: _handleDown,
      onPointerMove: _handleMove,
      onPointerUp: _handleUp,
      onPointerCancel: _handleCancel,
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: bg,
          borderRadius: BorderRadius.circular(6),
          border: Border.all(color: const Color(0x14FFFFFF), width: 0.6),
        ),
        child: Center(
          child: Text(
            widget.label,
            maxLines: 1,
            softWrap: false,
            style: TextStyle(
              fontSize: widget.compact ? 12 : 14,
              fontWeight: FontWeight.w600,
              color: VibeIosVirtualMacKeyboard.kTextPrimary,
            ),
          ),
        ),
      ),
    );
  }
}
