import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:desktop_multi_window/desktop_multi_window.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_hbb/common/vibe_l10n/vibe_l10n.dart';
import 'package:flutter_hbb/models/platform_model.dart';
import 'package:flutter_hbb/models/state_model.dart';
import 'package:flutter_hbb/utils/platform_channel.dart';

/// Local Flutter option keys persisted via `bind.getLocalFlutterOption` / `bind.setLocalFlutterOption`.
const String kOptionVibeControlHotkeys = 'vibe-control-hotkeys';
const String kOptionVibeOrbState = 'vibe-orb-state';
const String kOptionVibeSystemShortcutPassthrough =
    'vibe-system-shortcut-passthrough';
const String kOptionVibeCapsLockPassthrough = 'vibe-caps-lock-passthrough';
const String kOptionVibeAutoMatchHiDpi = 'vibe-auto-match-hidpi';

/// macOS system keyboard grab input source (`rdev::grab`).
const String kVibeInputSourceGrab = 'Input source 1';

/// Cross-layer shortcut action IDs dispatched from Rust `src/keyboard/shortcuts.rs`
/// via `ShortcutModel` when `rdev::grab` intercepts VibeRemote macOS hotkeys.
const String kVibeShortcutActionToggleOrb = 'vibe_toggle_orb';
const String kVibeShortcutActionTogglePip = 'vibe_toggle_pip';
const String kVibeShortcutActionEscapeGrab = 'vibe_escape_grab';
const String kVibeShortcutActionOpenFileTransfer = 'vibe_open_file_transfer';

/// Orb & Control Center layout geometry constants (M03).
const double kVibeOrbSize = 44.0;
const double kVibeOrbEdgeMargin = 14.0;
const double kVibeOrbIdlePeekInset = 18.0;
const double kVibeOrbMinYFraction = 0.08;
const double kVibeOrbMaxYFraction = 0.92;
const double kVibeControlPanelWidth = 348.0;
const double kVibeControlPanelGap = 12.0;
const double kVibeControlPanelEdgePadding = 12.0;
const Duration kVibeOrbIdleDuration = Duration(milliseconds: 2500);

/// PiP cruise window geometry constants (M04).
const double kVibePipDefaultWidth = 460.0;
const double kVibePipDefaultHeight = 288.0;
const double kVibePipMinWidth = 320.0;
const double kVibePipMinHeight = 200.0;
const double kVibePipDefaultAspectRatio = 16.0 / 10.0;

/// Pause reasons for reversible macOS keyboard-grab gating.
const String kVibePauseReasonControlCenter = 'control_center';
const String kVibePauseReasonPipMode = 'pip_mode';
const String kVibePauseReasonHotkeyEditor = 'hotkey_editor';
const String kVibePauseReasonEscape = 'escape_grab';
const String kVibePauseReasonPortForward = 'port_forward_popover';
const String kVibePauseReasonDiagnostics = 'p2p_diagnostics';

// ---------------------------------------------------------------------------
// 0. Mac-to-Mac System Shortcut Passthrough Preference
// ---------------------------------------------------------------------------

/// Persists the `vibe-system-shortcut-passthrough` option (`'Y'` / `'N'`),
/// matching Rust `VIBE_SYSTEM_SHORTCUT_PASSTHROUGH` semantics (enabled by
/// default unless explicitly `'n'`, `'false'`, or `'0'`).
class VibeSystemShortcutPassthrough {
  const VibeSystemShortcutPassthrough._();

  static bool parse(String raw) {
    final normalized = raw.trim().toLowerCase();
    return normalized != 'n' && normalized != 'false' && normalized != '0';
  }

  static bool load({String Function(String key)? reader}) {
    try {
      final raw = reader != null
          ? reader(kOptionVibeSystemShortcutPassthrough)
          : bind.getLocalFlutterOption(k: kOptionVibeSystemShortcutPassthrough);
      return parse(raw);
    } catch (_) {
      return true;
    }
  }

  static Future<void> save(
    bool enabled, {
    Future<void> Function(String key, String value)? writer,
    VoidCallback? reloader,
  }) async {
    final value = enabled ? 'Y' : 'N';
    try {
      if (writer != null) {
        await writer(kOptionVibeSystemShortcutPassthrough, value);
      } else {
        await bind.setLocalFlutterOption(
          k: kOptionVibeSystemShortcutPassthrough,
          v: value,
        );
      }
    } catch (e) {
      debugPrint('Failed to persist VibeSystemShortcutPassthrough: $e');
    }
    try {
      if (reloader != null) {
        reloader();
      } else if (writer == null) {
        bind.mainReloadKeyboardShortcuts();
      }
    } catch (e) {
      debugPrint(
        'Failed to reload keyboard shortcuts for VibeSystemShortcutPassthrough: $e',
      );
    }
  }
}

/// Persists the `vibe-caps-lock-passthrough` option (`'Y'` / `'N'`),
/// enabled by default unless explicitly `'n'`, `'false'`, or `'0'`.
class VibeCapsLockPassthrough {
  const VibeCapsLockPassthrough._();

  static bool parse(String raw) {
    final normalized = raw.trim().toLowerCase();
    return normalized != 'n' && normalized != 'false' && normalized != '0';
  }

  static bool load({String Function(String key)? reader}) {
    try {
      final raw = reader != null
          ? reader(kOptionVibeCapsLockPassthrough)
          : bind.getLocalFlutterOption(k: kOptionVibeCapsLockPassthrough);
      return parse(raw);
    } catch (_) {
      return true;
    }
  }

  static Future<void> save(
    bool enabled, {
    Future<void> Function(String key, String value)? writer,
    VoidCallback? reloader,
  }) async {
    final value = enabled ? 'Y' : 'N';
    try {
      if (writer != null) {
        await writer(kOptionVibeCapsLockPassthrough, value);
      } else {
        await bind.setLocalFlutterOption(
          k: kOptionVibeCapsLockPassthrough,
          v: value,
        );
      }
    } catch (e) {
      debugPrint('Failed to persist VibeCapsLockPassthrough: $e');
    }
    try {
      if (reloader != null) {
        reloader();
      } else if (writer == null) {
        bind.mainReloadKeyboardShortcuts();
      }
    } catch (e) {
      debugPrint(
        'Failed to reload keyboard shortcuts for VibeCapsLockPassthrough: $e',
      );
    }
  }
}

/// Persists the `vibe-auto-match-hidpi` option (`'Y'` / `'N'`),
/// disabled by default (`'N'`).
class VibeAutoMatchHiDpi {
  const VibeAutoMatchHiDpi._();

  static bool parse(String raw) {
    final normalized = raw.trim().toLowerCase();
    return normalized == 'y' || normalized == 'true' || normalized == '1';
  }

  static bool load({String Function(String key)? reader}) {
    try {
      final raw = reader != null
          ? reader(kOptionVibeAutoMatchHiDpi)
          : bind.getLocalFlutterOption(k: kOptionVibeAutoMatchHiDpi);
      return parse(raw);
    } catch (_) {
      return false;
    }
  }

  static Future<void> save(
    bool enabled, {
    Future<void> Function(String key, String value)? writer,
  }) async {
    final value = enabled ? 'Y' : 'N';
    try {
      if (writer != null) {
        await writer(kOptionVibeAutoMatchHiDpi, value);
      } else {
        await bind.setLocalFlutterOption(
          k: kOptionVibeAutoMatchHiDpi,
          v: value,
        );
      }
    } catch (e) {
      debugPrint('Failed to persist VibeAutoMatchHiDpi: $e');
    }
  }
}

enum VibeInputMonitoringStatus {
  ready,
  missingPermission,
  flutterInputSource,
}

VibeInputMonitoringStatus resolveVibeInputMonitoringStatus({
  required bool isMacOSHost,
  required bool passthroughEnabled,
  required bool hasInputMonitoring,
  required bool usingFlutterInputSource,
}) {
  if (!isMacOSHost || !passthroughEnabled) {
    return VibeInputMonitoringStatus.ready;
  }
  if (!hasInputMonitoring) {
    return VibeInputMonitoringStatus.missingPermission;
  }
  if (usingFlutterInputSource) {
    return VibeInputMonitoringStatus.flutterInputSource;
  }
  return VibeInputMonitoringStatus.ready;
}

// ---------------------------------------------------------------------------
// 1. Reversible Keyboard Grab Pause Gate
// ---------------------------------------------------------------------------

/// Reversible pause-reason gate for macOS remote keyboard grabbing.
///
/// Unlike `_macOSInputSuppressed` (which permanently silences a page on tab
/// transfer or disposal), this gate tracks active local UI reasons (Control
/// Center expanded, PiP active, hotkey editor open) so removing all reasons
/// cleanly restores remote keyboard grabbing and focus.
class VibeInputPauseGate {
  final Set<String> _reasons = <String>{};

  bool get isPaused => _reasons.isNotEmpty;

  Set<String> get reasons => Set.unmodifiable(_reasons);

  bool contains(String reason) => _reasons.contains(reason);

  /// Adds [reason] and returns `true` when transitioning unpaused -> paused.
  bool pause(String reason) {
    final wasPaused = isPaused;
    _reasons.add(reason);
    return !wasPaused && isPaused;
  }

  /// Removes [reason] and returns `true` when transitioning paused -> unpaused.
  bool resume(String reason) {
    final wasPaused = isPaused;
    _reasons.remove(reason);
    return wasPaused && !isPaused;
  }

  void clear() => _reasons.clear();
}

// ---------------------------------------------------------------------------
// 2. Customizable VibeRemote Hotkey Config
// ---------------------------------------------------------------------------

enum VibeHotkeyAction {
  toggleOrb,
  togglePip,
  escapeGrab,
  switchDisplayPrev,
  switchDisplayNext,
  openFileTransfer,
  toggleHud,
}

final Map<PhysicalKeyboardKey, LogicalKeyboardKey> _kPhysicalToLogicalKey = {
  PhysicalKeyboardKey.keyA: LogicalKeyboardKey.keyA,
  PhysicalKeyboardKey.keyB: LogicalKeyboardKey.keyB,
  PhysicalKeyboardKey.keyC: LogicalKeyboardKey.keyC,
  PhysicalKeyboardKey.keyD: LogicalKeyboardKey.keyD,
  PhysicalKeyboardKey.keyE: LogicalKeyboardKey.keyE,
  PhysicalKeyboardKey.keyF: LogicalKeyboardKey.keyF,
  PhysicalKeyboardKey.keyG: LogicalKeyboardKey.keyG,
  PhysicalKeyboardKey.keyH: LogicalKeyboardKey.keyH,
  PhysicalKeyboardKey.keyI: LogicalKeyboardKey.keyI,
  PhysicalKeyboardKey.keyJ: LogicalKeyboardKey.keyJ,
  PhysicalKeyboardKey.keyK: LogicalKeyboardKey.keyK,
  PhysicalKeyboardKey.keyL: LogicalKeyboardKey.keyL,
  PhysicalKeyboardKey.keyM: LogicalKeyboardKey.keyM,
  PhysicalKeyboardKey.keyN: LogicalKeyboardKey.keyN,
  PhysicalKeyboardKey.keyO: LogicalKeyboardKey.keyO,
  PhysicalKeyboardKey.keyP: LogicalKeyboardKey.keyP,
  PhysicalKeyboardKey.keyQ: LogicalKeyboardKey.keyQ,
  PhysicalKeyboardKey.keyR: LogicalKeyboardKey.keyR,
  PhysicalKeyboardKey.keyS: LogicalKeyboardKey.keyS,
  PhysicalKeyboardKey.keyT: LogicalKeyboardKey.keyT,
  PhysicalKeyboardKey.keyU: LogicalKeyboardKey.keyU,
  PhysicalKeyboardKey.keyV: LogicalKeyboardKey.keyV,
  PhysicalKeyboardKey.keyW: LogicalKeyboardKey.keyW,
  PhysicalKeyboardKey.keyX: LogicalKeyboardKey.keyX,
  PhysicalKeyboardKey.keyY: LogicalKeyboardKey.keyY,
  PhysicalKeyboardKey.keyZ: LogicalKeyboardKey.keyZ,
  PhysicalKeyboardKey.digit0: LogicalKeyboardKey.digit0,
  PhysicalKeyboardKey.digit1: LogicalKeyboardKey.digit1,
  PhysicalKeyboardKey.digit2: LogicalKeyboardKey.digit2,
  PhysicalKeyboardKey.digit3: LogicalKeyboardKey.digit3,
  PhysicalKeyboardKey.digit4: LogicalKeyboardKey.digit4,
  PhysicalKeyboardKey.digit5: LogicalKeyboardKey.digit5,
  PhysicalKeyboardKey.digit6: LogicalKeyboardKey.digit6,
  PhysicalKeyboardKey.digit7: LogicalKeyboardKey.digit7,
  PhysicalKeyboardKey.digit8: LogicalKeyboardKey.digit8,
  PhysicalKeyboardKey.digit9: LogicalKeyboardKey.digit9,
  PhysicalKeyboardKey.f1: LogicalKeyboardKey.f1,
  PhysicalKeyboardKey.f2: LogicalKeyboardKey.f2,
  PhysicalKeyboardKey.f3: LogicalKeyboardKey.f3,
  PhysicalKeyboardKey.f4: LogicalKeyboardKey.f4,
  PhysicalKeyboardKey.f5: LogicalKeyboardKey.f5,
  PhysicalKeyboardKey.f6: LogicalKeyboardKey.f6,
  PhysicalKeyboardKey.f7: LogicalKeyboardKey.f7,
  PhysicalKeyboardKey.f8: LogicalKeyboardKey.f8,
  PhysicalKeyboardKey.f9: LogicalKeyboardKey.f9,
  PhysicalKeyboardKey.f10: LogicalKeyboardKey.f10,
  PhysicalKeyboardKey.f11: LogicalKeyboardKey.f11,
  PhysicalKeyboardKey.f12: LogicalKeyboardKey.f12,
  PhysicalKeyboardKey.space: LogicalKeyboardKey.space,
  PhysicalKeyboardKey.escape: LogicalKeyboardKey.escape,
  PhysicalKeyboardKey.tab: LogicalKeyboardKey.tab,
  PhysicalKeyboardKey.minus: LogicalKeyboardKey.minus,
  PhysicalKeyboardKey.equal: LogicalKeyboardKey.equal,
  PhysicalKeyboardKey.bracketLeft: LogicalKeyboardKey.bracketLeft,
  PhysicalKeyboardKey.bracketRight: LogicalKeyboardKey.bracketRight,
  PhysicalKeyboardKey.semicolon: LogicalKeyboardKey.semicolon,
  PhysicalKeyboardKey.quote: LogicalKeyboardKey.quote,
  PhysicalKeyboardKey.comma: LogicalKeyboardKey.comma,
  PhysicalKeyboardKey.period: LogicalKeyboardKey.period,
  PhysicalKeyboardKey.slash: LogicalKeyboardKey.slash,
  PhysicalKeyboardKey.backslash: LogicalKeyboardKey.backslash,
  PhysicalKeyboardKey.backquote: LogicalKeyboardKey.backquote,
  PhysicalKeyboardKey.arrowLeft: LogicalKeyboardKey.arrowLeft,
  PhysicalKeyboardKey.arrowRight: LogicalKeyboardKey.arrowRight,
  PhysicalKeyboardKey.arrowUp: LogicalKeyboardKey.arrowUp,
  PhysicalKeyboardKey.arrowDown: LogicalKeyboardKey.arrowDown,
};

final Map<int, String> _kLogicalKeyIdToRustKey = {
  LogicalKeyboardKey.keyA.keyId: 'a',
  LogicalKeyboardKey.keyB.keyId: 'b',
  LogicalKeyboardKey.keyC.keyId: 'c',
  LogicalKeyboardKey.keyD.keyId: 'd',
  LogicalKeyboardKey.keyE.keyId: 'e',
  LogicalKeyboardKey.keyF.keyId: 'f',
  LogicalKeyboardKey.keyG.keyId: 'g',
  LogicalKeyboardKey.keyH.keyId: 'h',
  LogicalKeyboardKey.keyI.keyId: 'i',
  LogicalKeyboardKey.keyJ.keyId: 'j',
  LogicalKeyboardKey.keyK.keyId: 'k',
  LogicalKeyboardKey.keyL.keyId: 'l',
  LogicalKeyboardKey.keyM.keyId: 'm',
  LogicalKeyboardKey.keyN.keyId: 'n',
  LogicalKeyboardKey.keyO.keyId: 'o',
  LogicalKeyboardKey.keyP.keyId: 'p',
  LogicalKeyboardKey.keyQ.keyId: 'q',
  LogicalKeyboardKey.keyR.keyId: 'r',
  LogicalKeyboardKey.keyS.keyId: 's',
  LogicalKeyboardKey.keyT.keyId: 't',
  LogicalKeyboardKey.keyU.keyId: 'u',
  LogicalKeyboardKey.keyV.keyId: 'v',
  LogicalKeyboardKey.keyW.keyId: 'w',
  LogicalKeyboardKey.keyX.keyId: 'x',
  LogicalKeyboardKey.keyY.keyId: 'y',
  LogicalKeyboardKey.keyZ.keyId: 'z',
  LogicalKeyboardKey.digit0.keyId: 'digit0',
  LogicalKeyboardKey.digit1.keyId: 'digit1',
  LogicalKeyboardKey.digit2.keyId: 'digit2',
  LogicalKeyboardKey.digit3.keyId: 'digit3',
  LogicalKeyboardKey.digit4.keyId: 'digit4',
  LogicalKeyboardKey.digit5.keyId: 'digit5',
  LogicalKeyboardKey.digit6.keyId: 'digit6',
  LogicalKeyboardKey.digit7.keyId: 'digit7',
  LogicalKeyboardKey.digit8.keyId: 'digit8',
  LogicalKeyboardKey.digit9.keyId: 'digit9',
  LogicalKeyboardKey.f1.keyId: 'f1',
  LogicalKeyboardKey.f2.keyId: 'f2',
  LogicalKeyboardKey.f3.keyId: 'f3',
  LogicalKeyboardKey.f4.keyId: 'f4',
  LogicalKeyboardKey.f5.keyId: 'f5',
  LogicalKeyboardKey.f6.keyId: 'f6',
  LogicalKeyboardKey.f7.keyId: 'f7',
  LogicalKeyboardKey.f8.keyId: 'f8',
  LogicalKeyboardKey.f9.keyId: 'f9',
  LogicalKeyboardKey.f10.keyId: 'f10',
  LogicalKeyboardKey.f11.keyId: 'f11',
  LogicalKeyboardKey.f12.keyId: 'f12',
  LogicalKeyboardKey.space.keyId: 'space',
  LogicalKeyboardKey.escape.keyId: 'escape',
  LogicalKeyboardKey.tab.keyId: 'tab',
  LogicalKeyboardKey.arrowLeft.keyId: 'arrow_left',
  LogicalKeyboardKey.arrowRight.keyId: 'arrow_right',
  LogicalKeyboardKey.arrowUp.keyId: 'arrow_up',
  LogicalKeyboardKey.arrowDown.keyId: 'arrow_down',
  LogicalKeyboardKey.minus.keyId: 'minus',
  LogicalKeyboardKey.equal.keyId: 'equal',
  LogicalKeyboardKey.bracketLeft.keyId: 'bracket_left',
  LogicalKeyboardKey.bracketRight.keyId: 'bracket_right',
  LogicalKeyboardKey.semicolon.keyId: 'semicolon',
  LogicalKeyboardKey.quote.keyId: 'quote',
  LogicalKeyboardKey.comma.keyId: 'comma',
  LogicalKeyboardKey.period.keyId: 'period',
  LogicalKeyboardKey.slash.keyId: 'slash',
  LogicalKeyboardKey.backslash.keyId: 'backslash',
  LogicalKeyboardKey.backquote.keyId: 'backquote',
  LogicalKeyboardKey.enter.keyId: 'enter',
  LogicalKeyboardKey.backspace.keyId: 'backspace',
  LogicalKeyboardKey.delete.keyId: 'delete',
  LogicalKeyboardKey.home.keyId: 'home',
  LogicalKeyboardKey.end.keyId: 'end',
  LogicalKeyboardKey.pageUp.keyId: 'page_up',
  LogicalKeyboardKey.pageDown.keyId: 'page_down',
  LogicalKeyboardKey.insert.keyId: 'insert',
};

/// Resolves the canonical Rust `event_to_key_name` / `vibe_event_to_key_name`
/// key name for a Flutter [LogicalKeyboardKey.keyId].
String? resolveVibeRustKeyName(int keyId) => _kLogicalKeyIdToRustKey[keyId];

final Set<LogicalKeyboardKey> _kModifierLogicalKeys = {
  LogicalKeyboardKey.control,
  LogicalKeyboardKey.controlLeft,
  LogicalKeyboardKey.controlRight,
  LogicalKeyboardKey.alt,
  LogicalKeyboardKey.altLeft,
  LogicalKeyboardKey.altRight,
  LogicalKeyboardKey.meta,
  LogicalKeyboardKey.metaLeft,
  LogicalKeyboardKey.metaRight,
  LogicalKeyboardKey.shift,
  LogicalKeyboardKey.shiftLeft,
  LogicalKeyboardKey.shiftRight,
  LogicalKeyboardKey.capsLock,
  LogicalKeyboardKey.fn,
};

bool isVibeModifierKey(LogicalKeyboardKey key) =>
    _kModifierLogicalKeys.contains(key);

/// Resolves a normalized [LogicalKeyboardKey] for shortcut matching/recording.
///
/// On macOS, pressing Option+G can emit a Unicode symbol (`©`) in `logicalKey`
/// while `physicalKey` remains `PhysicalKeyboardKey.keyG`. Normalizing through
/// `physicalKey` first guarantees reliable Option-chord matching.
LogicalKeyboardKey normalizeVibeEventKey(KeyEvent event) {
  final mapped = _kPhysicalToLogicalKey[event.physicalKey];
  if (mapped != null) return mapped;
  return event.logicalKey;
}

String formatVibeKeyLabel(LogicalKeyboardKey key) {
  if (key == LogicalKeyboardKey.space) return 'Space';
  if (key == LogicalKeyboardKey.escape) return 'Esc';
  if (key == LogicalKeyboardKey.tab) return 'Tab';
  if (key == LogicalKeyboardKey.arrowLeft) return '←';
  if (key == LogicalKeyboardKey.arrowRight) return '→';
  if (key == LogicalKeyboardKey.arrowUp) return '↑';
  if (key == LogicalKeyboardKey.arrowDown) return '↓';
  final label = key.keyLabel.trim();
  if (label.isEmpty) {
    return key.debugName ?? '?';
  }
  return label.length == 1 ? label.toUpperCase() : label;
}

@immutable
class VibeHotkeyBinding {
  const VibeHotkeyBinding({
    required this.keyId,
    required this.keyLabel,
    this.control = false,
    this.alt = false,
    this.meta = false,
    this.shift = false,
  });

  /// Default: `⌃ ⌥ G` (`Ctrl+Opt+G`) to toggle the floating star-core orb.
  static const VibeHotkeyBinding defaultToggleOrb = VibeHotkeyBinding(
    keyId: 0x00000067, // LogicalKeyboardKey.keyG.keyId
    keyLabel: 'G',
    control: true,
    alt: true,
  );

  /// Default: `⌥ G` (`Opt+G`) to toggle PiP cruise window mode.
  static const VibeHotkeyBinding defaultTogglePip = VibeHotkeyBinding(
    keyId: 0x00000067, // LogicalKeyboardKey.keyG.keyId
    keyLabel: 'G',
    alt: true,
  );

  /// Default: `⌃ ⌥ Esc` (`Ctrl+Opt+Esc`) local escape safety valve.
  static const VibeHotkeyBinding defaultEscapeGrab = VibeHotkeyBinding(
    keyId: 0x0010000001b, // LogicalKeyboardKey.escape.keyId
    keyLabel: 'Esc',
    control: true,
    alt: true,
  );

  /// Default: `⌥ ⌘ B` (`Opt+Cmd+B`) to switch to previous remote display.
  static const VibeHotkeyBinding defaultSwitchDisplayPrev = VibeHotkeyBinding(
    keyId: 0x00000062, // LogicalKeyboardKey.keyB.keyId
    keyLabel: 'B',
    alt: true,
    meta: true,
  );

  /// Default: `⌥ ⌘ N` (`Opt+Cmd+N`) to switch to next remote display.
  static const VibeHotkeyBinding defaultSwitchDisplayNext = VibeHotkeyBinding(
    keyId: 0x0000006e, // LogicalKeyboardKey.keyN.keyId
    keyLabel: 'N',
    alt: true,
    meta: true,
  );

  /// Default: `⌃ ⌥ F` (`Ctrl+Opt+F`) to open bidirectional file transfer.
  static const VibeHotkeyBinding defaultOpenFileTransfer = VibeHotkeyBinding(
    keyId: 0x00000066, // LogicalKeyboardKey.keyF.keyId
    keyLabel: 'F',
    control: true,
    alt: true,
  );

  /// Default: `⌃ ⌥ N` (`Ctrl+Opt+N`) to toggle the persistent network HUD.
  static const VibeHotkeyBinding defaultToggleHud = VibeHotkeyBinding(
    keyId: 0x0000006e, // LogicalKeyboardKey.keyN.keyId
    keyLabel: 'N',
    control: true,
    alt: true,
  );

  final int keyId;
  final String keyLabel;
  final bool control;
  final bool alt;
  final bool meta;
  final bool shift;

  /// Requires at least one primary modifier (`Ctrl`, `Opt`, or `Cmd`).
  /// Bare keys and Shift-only combos are rejected so typing is never hijacked.
  bool get hasPrimaryModifier => control || alt || meta;

  bool get isValid {
    if (!hasPrimaryModifier) return false;
    if (keyId <= 0) return false;
    final logical = LogicalKeyboardKey.findKeyByKeyId(keyId);
    if (logical != null && isVibeModifierKey(logical)) return false;
    // Enforce Dart/Rust key-map parity: keys without a canonical Rust
    // `shortcuts.rs` name cannot be intercepted during active remote input.
    if (rustKey == null) return false;
    return keyLabel.trim().isNotEmpty;
  }

  /// macOS keycap tokens in standard Apple menu order (`⌃`, `⌥`, `⇧`, `⌘`, Key).
  List<String> get keycapTokens => [
        if (control) '⌃',
        if (alt) '⌥',
        if (shift) '⇧',
        if (meta) '⌘',
        keyLabel,
      ];

  String formatMacKeycaps({String separator = ' '}) =>
      keycapTokens.join(separator);

  /// Builds a binding from a live [KeyDownEvent] and currently pressed keys.
  /// Returns `null` for non-KeyDown events or standalone modifier presses.
  static VibeHotkeyBinding? fromKeyEvent(
    KeyEvent event, {
    required Set<LogicalKeyboardKey> pressedKeys,
  }) {
    if (event is! KeyDownEvent) return null;
    final key = normalizeVibeEventKey(event);
    if (isVibeModifierKey(key)) return null;

    final ctrl = _hasControl(pressedKeys);
    final opt = _hasAlt(pressedKeys);
    final cmd = _hasMeta(pressedKeys);
    final sh = _hasShift(pressedKeys);

    return VibeHotkeyBinding(
      keyId: key.keyId,
      keyLabel: formatVibeKeyLabel(key),
      control: ctrl,
      alt: opt,
      meta: cmd,
      shift: sh,
    );
  }

  /// Exact match against [event] and [pressedKeys].
  ///
  /// Strictly compares all 4 modifier booleans so `Ctrl+Opt+G` will never
  /// accidentally match `Opt+G`.
  bool matchesEvent(
    KeyEvent event, {
    required Set<LogicalKeyboardKey> pressedKeys,
  }) {
    if (event is! KeyDownEvent) return false;
    if (!isValid) return false;
    final key = normalizeVibeEventKey(event);
    if (key.keyId != keyId) return false;

    return control == _hasControl(pressedKeys) &&
        alt == _hasAlt(pressedKeys) &&
        meta == _hasMeta(pressedKeys) &&
        shift == _hasShift(pressedKeys);
  }

  static bool _hasControl(Set<LogicalKeyboardKey> keys) =>
      keys.contains(LogicalKeyboardKey.control) ||
      keys.contains(LogicalKeyboardKey.controlLeft) ||
      keys.contains(LogicalKeyboardKey.controlRight);

  static bool _hasAlt(Set<LogicalKeyboardKey> keys) =>
      keys.contains(LogicalKeyboardKey.alt) ||
      keys.contains(LogicalKeyboardKey.altLeft) ||
      keys.contains(LogicalKeyboardKey.altRight);

  static bool _hasMeta(Set<LogicalKeyboardKey> keys) =>
      keys.contains(LogicalKeyboardKey.meta) ||
      keys.contains(LogicalKeyboardKey.metaLeft) ||
      keys.contains(LogicalKeyboardKey.metaRight);

  static bool _hasShift(Set<LogicalKeyboardKey> keys) =>
      keys.contains(LogicalKeyboardKey.shift) ||
      keys.contains(LogicalKeyboardKey.shiftLeft) ||
      keys.contains(LogicalKeyboardKey.shiftRight);

  String? get rustKey => resolveVibeRustKeyName(keyId);

  /// Converts this VibeRemote binding to upstream `keyboard-shortcuts`
  /// `{action, mods, key}` format for cross-store conflict detection on macOS.
  Map<String, dynamic>? toUpstreamBindingMap(String actionId) {
    final key = rustKey;
    if (key == null || !isValid) return null;
    return {
      'action': actionId,
      'key': key,
      'mods': [
        if (meta) 'primary',
        if (control) 'ctrl',
        if (alt) 'alt',
        if (shift) 'shift',
      ],
    };
  }

  Map<String, dynamic> toJson() => {
        'keyId': keyId,
        'keyLabel': keyLabel,
        'rustKey': rustKey ?? '',
        'control': control,
        'alt': alt,
        'meta': meta,
        'shift': shift,
      };

  static VibeHotkeyBinding? fromJson(dynamic raw) {
    if (raw is! Map) return null;
    final rawKeyId = raw['keyId'];
    final rawLabel = raw['keyLabel'];
    if (rawKeyId is! int || rawLabel is! String) return null;
    final binding = VibeHotkeyBinding(
      keyId: rawKeyId,
      keyLabel: rawLabel.trim(),
      control: raw['control'] == true,
      alt: raw['alt'] == true,
      meta: raw['meta'] == true,
      shift: raw['shift'] == true,
    );
    return binding.isValid ? binding : null;
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is VibeHotkeyBinding &&
        other.keyId == keyId &&
        other.control == control &&
        other.alt == alt &&
        other.meta == meta &&
        other.shift == shift;
  }

  @override
  int get hashCode => Object.hash(keyId, control, alt, meta, shift);

  @override
  String toString() => 'VibeHotkeyBinding(${formatMacKeycaps()})';
}

/// Structured validation error kinds for [VibeHotkeyConfig] (RC-4).
enum VibeHotkeyValidationErrorKind {
  missingModifier,
  unsupportedKey,
  duplicate,
}

/// Immutable, dynamically localizable hotkey validation error.
@immutable
class VibeHotkeyValidationError {
  const VibeHotkeyValidationError({
    required this.kind,
    required this.action,
    this.conflictAction,
  });

  final VibeHotkeyValidationErrorKind kind;
  final VibeHotkeyAction action;
  final VibeHotkeyAction? conflictAction;

  String localize([VibeStrings? l10n]) {
    final s = l10n ?? VibeL10n.current;
    final label = VibeHotkeyConfig.actionShortLabel(action, s);
    return switch (kind) {
      VibeHotkeyValidationErrorKind.missingModifier =>
        s.hotkeyErrMissingModifier(label),
      VibeHotkeyValidationErrorKind.unsupportedKey =>
        s.hotkeyErrUnsupportedKey(label),
      VibeHotkeyValidationErrorKind.duplicate => s.hotkeyErrDuplicate(
          label,
          VibeHotkeyConfig.actionShortLabel(conflictAction ?? action, s),
        ),
    };
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      (other is VibeHotkeyValidationError &&
          other.kind == kind &&
          other.action == action &&
          other.conflictAction == conflictAction);

  @override
  int get hashCode => Object.hash(kind, action, conflictAction);
}

@immutable
class VibeHotkeyConfig {
  const VibeHotkeyConfig({
    required this.toggleOrb,
    required this.togglePip,
    this.escapeGrab = VibeHotkeyBinding.defaultEscapeGrab,
    this.switchDisplayPrev = VibeHotkeyBinding.defaultSwitchDisplayPrev,
    this.switchDisplayNext = VibeHotkeyBinding.defaultSwitchDisplayNext,
    this.openFileTransfer = VibeHotkeyBinding.defaultOpenFileTransfer,
    this.toggleHud = VibeHotkeyBinding.defaultToggleHud,
  });

  static const VibeHotkeyConfig defaults = VibeHotkeyConfig(
    toggleOrb: VibeHotkeyBinding.defaultToggleOrb,
    togglePip: VibeHotkeyBinding.defaultTogglePip,
    escapeGrab: VibeHotkeyBinding.defaultEscapeGrab,
    switchDisplayPrev: VibeHotkeyBinding.defaultSwitchDisplayPrev,
    switchDisplayNext: VibeHotkeyBinding.defaultSwitchDisplayNext,
    openFileTransfer: VibeHotkeyBinding.defaultOpenFileTransfer,
    toggleHud: VibeHotkeyBinding.defaultToggleHud,
  );

  static const String kReservedToggleOrbId = '__vibe_reserved_toggle_orb';
  static const String kReservedTogglePipId = '__vibe_reserved_toggle_pip';
  static const String kReservedEscapeGrabId = '__vibe_reserved_escape_grab';
  static const String kReservedSwitchDisplayPrevId =
      '__vibe_reserved_switch_display_prev';
  static const String kReservedSwitchDisplayNextId =
      '__vibe_reserved_switch_display_next';
  static const String kReservedOpenFileTransferId =
      '__vibe_reserved_open_file_transfer';
  static const String kReservedToggleHudId = '__vibe_reserved_toggle_hud';

  static const Set<String> reservedActionIds = {
    kReservedToggleOrbId,
    kReservedTogglePipId,
    kReservedEscapeGrabId,
    kReservedSwitchDisplayPrevId,
    kReservedSwitchDisplayNextId,
    kReservedOpenFileTransferId,
    kReservedToggleHudId,
  };

  /// Resolves the localized label for a reserved Control Center action ID.
  static String? reservedHotkeyLabel(String id, [VibeStrings? l10n]) {
    final s = l10n ?? VibeL10n.current;
    return switch (id) {
      kReservedToggleOrbId => s.hotkeyReservedToggleOrb,
      kReservedTogglePipId => s.hotkeyReservedTogglePip,
      kReservedEscapeGrabId => s.hotkeyReservedEscapeGrab,
      kReservedSwitchDisplayPrevId => s.hotkeyReservedSwitchPrev,
      kReservedSwitchDisplayNextId => s.hotkeyReservedSwitchNext,
      kReservedOpenFileTransferId => s.hotkeyReservedFileTransfer,
      kReservedToggleHudId => s.hotkeyReservedToggleHud,
      _ => null,
    };
  }

  /// Dynamic localized map of reserved action IDs for backward compatibility.
  static Map<String, String> get reservedActionLabels {
    final s = VibeL10n.current;
    return {
      kReservedToggleOrbId: s.hotkeyReservedToggleOrb,
      kReservedTogglePipId: s.hotkeyReservedTogglePip,
      kReservedEscapeGrabId: s.hotkeyReservedEscapeGrab,
      kReservedSwitchDisplayPrevId: s.hotkeyReservedSwitchPrev,
      kReservedSwitchDisplayNextId: s.hotkeyReservedSwitchNext,
      kReservedOpenFileTransferId: s.hotkeyReservedFileTransfer,
      kReservedToggleHudId: s.hotkeyReservedToggleHud,
    };
  }

  /// Resolves the localized short label for a [VibeHotkeyAction].
  static String actionShortLabel(VibeHotkeyAction action, [VibeStrings? l10n]) {
    final s = l10n ?? VibeL10n.current;
    return switch (action) {
      VibeHotkeyAction.toggleOrb => s.hotkeyShortToggleOrb,
      VibeHotkeyAction.togglePip => s.hotkeyShortTogglePip,
      VibeHotkeyAction.escapeGrab => s.hotkeyShortEscapeGrab,
      VibeHotkeyAction.switchDisplayPrev => s.hotkeyShortSwitchPrev,
      VibeHotkeyAction.switchDisplayNext => s.hotkeyShortSwitchNext,
      VibeHotkeyAction.openFileTransfer => s.hotkeyShortFileTransfer,
      VibeHotkeyAction.toggleHud => s.hotkeyShortToggleHud,
    };
  }

  final VibeHotkeyBinding toggleOrb;
  final VibeHotkeyBinding togglePip;
  final VibeHotkeyBinding escapeGrab;
  final VibeHotkeyBinding? switchDisplayPrev;
  final VibeHotkeyBinding? switchDisplayNext;
  final VibeHotkeyBinding? openFileTransfer;
  final VibeHotkeyBinding? toggleHud;

  VibeHotkeyConfig copyWith({
    VibeHotkeyBinding? toggleOrb,
    VibeHotkeyBinding? togglePip,
    VibeHotkeyBinding? escapeGrab,
    VibeHotkeyBinding? switchDisplayPrev,
    VibeHotkeyBinding? switchDisplayNext,
    VibeHotkeyBinding? openFileTransfer,
    VibeHotkeyBinding? toggleHud,
    bool clearSwitchDisplayPrev = false,
    bool clearSwitchDisplayNext = false,
    bool clearOpenFileTransfer = false,
    bool clearToggleHud = false,
  }) {
    return VibeHotkeyConfig(
      toggleOrb: toggleOrb ?? this.toggleOrb,
      togglePip: togglePip ?? this.togglePip,
      escapeGrab: escapeGrab ?? this.escapeGrab,
      switchDisplayPrev: clearSwitchDisplayPrev
          ? null
          : (switchDisplayPrev ?? this.switchDisplayPrev),
      switchDisplayNext: clearSwitchDisplayNext
          ? null
          : (switchDisplayNext ?? this.switchDisplayNext),
      openFileTransfer: clearOpenFileTransfer
          ? null
          : (openFileTransfer ?? this.openFileTransfer),
      toggleHud: clearToggleHud ? null : (toggleHud ?? this.toggleHud),
    );
  }

  /// Returns all currently active (non-null) VibeRemote bindings in upstream
  /// `keyboard-shortcuts` `{action, mods, key}` format for cross-store conflict
  /// detection on macOS.
  List<Map<String, dynamic>> toUpstreamReservedBindings() {
    final pairs = <(String, VibeHotkeyBinding?)>[
      (kReservedToggleOrbId, toggleOrb),
      (kReservedTogglePipId, togglePip),
      (kReservedEscapeGrabId, escapeGrab),
      (kReservedSwitchDisplayPrevId, switchDisplayPrev),
      (kReservedSwitchDisplayNextId, switchDisplayNext),
      (kReservedOpenFileTransferId, openFileTransfer),
      (kReservedToggleHudId, toggleHud),
    ];
    final result = <Map<String, dynamic>>[];
    for (final (actionId, binding) in pairs) {
      final mapped = binding?.toUpstreamBindingMap(actionId);
      if (mapped != null) {
        result.add(mapped);
      }
    }
    return result;
  }

  /// Validates the config and returns a structured [VibeHotkeyValidationError]
  /// so callers can dynamically localize on language changes.
  VibeHotkeyValidationError? validateStructured() {
    final entries = <(VibeHotkeyAction, VibeHotkeyBinding)>[
      (VibeHotkeyAction.toggleOrb, toggleOrb),
      (VibeHotkeyAction.togglePip, togglePip),
      (VibeHotkeyAction.escapeGrab, escapeGrab),
      if (switchDisplayPrev != null)
        (VibeHotkeyAction.switchDisplayPrev, switchDisplayPrev!),
      if (switchDisplayNext != null)
        (VibeHotkeyAction.switchDisplayNext, switchDisplayNext!),
      if (openFileTransfer != null)
        (VibeHotkeyAction.openFileTransfer, openFileTransfer!),
      if (toggleHud != null) (VibeHotkeyAction.toggleHud, toggleHud!),
    ];
    for (final (action, binding) in entries) {
      if (!binding.hasPrimaryModifier) {
        return VibeHotkeyValidationError(
          kind: VibeHotkeyValidationErrorKind.missingModifier,
          action: action,
        );
      }
      if (!binding.isValid) {
        return VibeHotkeyValidationError(
          kind: VibeHotkeyValidationErrorKind.unsupportedKey,
          action: action,
        );
      }
    }
    for (var i = 0; i < entries.length; i++) {
      for (var j = i + 1; j < entries.length; j++) {
        if (entries[i].$2 == entries[j].$2) {
          return VibeHotkeyValidationError(
            kind: VibeHotkeyValidationErrorKind.duplicate,
            action: entries[i].$1,
            conflictAction: entries[j].$1,
          );
        }
      }
    }
    return null;
  }

  /// Validates the config and returns a localized user-facing error message on
  /// conflict, unsupported key, or invalid modifier-less binding, or `null`
  /// when valid.
  String? validate([VibeStrings? l10n]) => validateStructured()?.localize(l10n);

  /// Matches [event] against configured bindings (returns `null` if unmatched).
  VibeHotkeyAction? matchEvent(
    KeyEvent event, {
    required Set<LogicalKeyboardKey> pressedKeys,
    bool allowToggleOrb = true,
    bool allowEscapeGrab = true,
    bool allowSwitchDisplay = true,
    bool allowOpenFileTransfer = true,
    bool allowToggleHud = true,
  }) {
    if (allowEscapeGrab &&
        escapeGrab.matchesEvent(event, pressedKeys: pressedKeys)) {
      return VibeHotkeyAction.escapeGrab;
    }
    if (allowToggleOrb &&
        toggleOrb.matchesEvent(event, pressedKeys: pressedKeys)) {
      return VibeHotkeyAction.toggleOrb;
    }
    if (togglePip.matchesEvent(event, pressedKeys: pressedKeys)) {
      return VibeHotkeyAction.togglePip;
    }
    if (allowSwitchDisplay &&
        switchDisplayPrev != null &&
        switchDisplayPrev!.matchesEvent(event, pressedKeys: pressedKeys)) {
      return VibeHotkeyAction.switchDisplayPrev;
    }
    if (allowSwitchDisplay &&
        switchDisplayNext != null &&
        switchDisplayNext!.matchesEvent(event, pressedKeys: pressedKeys)) {
      return VibeHotkeyAction.switchDisplayNext;
    }
    if (allowOpenFileTransfer &&
        openFileTransfer != null &&
        openFileTransfer!.matchesEvent(event, pressedKeys: pressedKeys)) {
      return VibeHotkeyAction.openFileTransfer;
    }
    if (allowToggleHud &&
        toggleHud != null &&
        toggleHud!.matchesEvent(event, pressedKeys: pressedKeys)) {
      return VibeHotkeyAction.toggleHud;
    }
    return null;
  }

  /// Whether Flutter's `HardwareKeyboard` listener should yield to Rust
  /// `src/keyboard/shortcuts.rs` to prevent double-triggering.
  ///
  /// When macOS remote input is active:
  /// - Input source 1 (`rdev::grab`) always routes keystrokes through Rust.
  /// - Input source 2 (`isInputSourceFlutter == true`) routes non-view-only
  ///   keystrokes via `sessionHandleFlutterKeyEvent` into Rust
  ///   `shortcuts::try_dispatch`.
  /// In both cases Rust owns shortcut dispatch; Flutter handles chords when
  /// input is inactive (PiP, Control Center open, cursor outside canvas) or in
  /// Input source 2 view-only mode.
  static bool shouldYieldToRust({
    required bool macOSInputActive,
    required bool isInputSourceFlutter,
    required bool isViewOnly,
  }) =>
      macOSInputActive && (!isInputSourceFlutter || !isViewOnly);

  String toJsonString() => jsonEncode({
        'toggleOrb': toggleOrb.toJson(),
        'togglePip': togglePip.toJson(),
        'escapeGrab': escapeGrab.toJson(),
        'switchDisplayPrev': switchDisplayPrev?.toJson(),
        'switchDisplayNext': switchDisplayNext?.toJson(),
        'openFileTransfer': openFileTransfer?.toJson(),
        'toggleHud': toggleHud?.toJson(),
      });

  static VibeHotkeyBinding? _parseOptionalField(
    Map<dynamic, dynamic> decoded,
    String key,
    VibeHotkeyBinding fallback,
    Set<VibeHotkeyBinding> occupied,
  ) {
    if (!decoded.containsKey(key)) {
      return occupied.contains(fallback) ? null : fallback;
    }
    if (decoded[key] == null) {
      return null;
    }
    return VibeHotkeyBinding.fromJson(decoded[key]) ??
        (occupied.contains(fallback) ? null : fallback);
  }

  static VibeHotkeyConfig fromJsonString(String raw) => parse(raw);

  static VibeHotkeyConfig parse(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return defaults;
    try {
      final decoded = jsonDecode(trimmed);
      if (decoded is! Map) return defaults;
      final orb = VibeHotkeyBinding.fromJson(decoded['toggleOrb']) ??
          VibeHotkeyBinding.defaultToggleOrb;
      final pip = VibeHotkeyBinding.fromJson(decoded['togglePip']) ??
          VibeHotkeyBinding.defaultTogglePip;
      final escape = VibeHotkeyBinding.fromJson(decoded['escapeGrab']) ??
          VibeHotkeyBinding.defaultEscapeGrab;
      final occupied = <VibeHotkeyBinding>{orb, pip, escape};

      final prevDisplay = _parseOptionalField(
        decoded,
        'switchDisplayPrev',
        VibeHotkeyBinding.defaultSwitchDisplayPrev,
        occupied,
      );
      if (prevDisplay != null) occupied.add(prevDisplay);

      final nextDisplay = _parseOptionalField(
        decoded,
        'switchDisplayNext',
        VibeHotkeyBinding.defaultSwitchDisplayNext,
        occupied,
      );
      if (nextDisplay != null) occupied.add(nextDisplay);

      final openFileTransfer = _parseOptionalField(
        decoded,
        'openFileTransfer',
        VibeHotkeyBinding.defaultOpenFileTransfer,
        occupied,
      );
      if (openFileTransfer != null) occupied.add(openFileTransfer);

      final toggleHud = _parseOptionalField(
        decoded,
        'toggleHud',
        VibeHotkeyBinding.defaultToggleHud,
        occupied,
      );

      final config = VibeHotkeyConfig(
        toggleOrb: orb,
        togglePip: pip,
        escapeGrab: escape,
        switchDisplayPrev: prevDisplay,
        switchDisplayNext: nextDisplay,
        openFileTransfer: openFileTransfer,
        toggleHud: toggleHud,
      );
      return config.validate() == null ? config : defaults;
    } catch (_) {
      return defaults;
    }
  }

  static VibeHotkeyConfig load({String Function(String key)? reader}) {
    try {
      final raw = reader != null
          ? reader(kOptionVibeControlHotkeys)
          : bind.getLocalFlutterOption(k: kOptionVibeControlHotkeys);
      return parse(raw);
    } catch (_) {
      return defaults;
    }
  }

  static Future<void> save(
    VibeHotkeyConfig config, {
    Future<void> Function(String key, String value)? writer,
    VoidCallback? onReloadShortcuts,
  }) async {
    final encoded = config.toJsonString();
    try {
      if (writer != null) {
        await writer(kOptionVibeControlHotkeys, encoded);
      } else {
        await bind.setLocalFlutterOption(
          k: kOptionVibeControlHotkeys,
          v: encoded,
        );
      }
    } catch (e) {
      debugPrint('Failed to persist VibeHotkeyConfig: $e');
    }
    try {
      if (onReloadShortcuts != null) {
        onReloadShortcuts();
      } else if (writer == null) {
        bind.mainReloadKeyboardShortcuts();
      }
    } catch (e) {
      debugPrint('Failed to reload keyboard shortcuts for VibeHotkeyConfig: $e');
    }
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is VibeHotkeyConfig &&
        other.toggleOrb == toggleOrb &&
        other.togglePip == togglePip &&
        other.escapeGrab == escapeGrab &&
        other.switchDisplayPrev == switchDisplayPrev &&
        other.switchDisplayNext == switchDisplayNext &&
        other.openFileTransfer == openFileTransfer &&
        other.toggleHud == toggleHud;
  }

  @override
  int get hashCode => Object.hash(
        toggleOrb,
        togglePip,
        escapeGrab,
        switchDisplayPrev,
        switchDisplayNext,
        openFileTransfer,
        toggleHud,
      );
}

// ---------------------------------------------------------------------------
// 3. Floating Star-Core Orb State & Smart Control Center Panel Anchor
// ---------------------------------------------------------------------------

enum VibeOrbEdge { left, right }

@immutable
class VibePanelPlacement {
  const VibePanelPlacement({
    required this.left,
    required this.top,
    required this.width,
    required this.maxHeight,
  });

  final double left;
  final double top;
  final double width;
  final double maxHeight;
}

@immutable
class VibeOrbState {
  const VibeOrbState({
    this.edge = VibeOrbEdge.right,
    double yFraction = 0.50,
    this.hidden = false,
  }) : yFraction = yFraction < kVibeOrbMinYFraction
            ? kVibeOrbMinYFraction
            : (yFraction > kVibeOrbMaxYFraction
                ? kVibeOrbMaxYFraction
                : yFraction);

  final VibeOrbEdge edge;
  final double yFraction;
  final bool hidden;

  VibeOrbState copyWith({
    VibeOrbEdge? edge,
    double? yFraction,
    bool? hidden,
  }) {
    return VibeOrbState(
      edge: edge ?? this.edge,
      yFraction: yFraction ?? this.yFraction,
      hidden: hidden ?? this.hidden,
    );
  }

  /// Resolves the orb's top-left coordinates inside [viewport].
  ///
  /// When [dockedIdle] is `true`, shifts slightly toward the nearest edge for a
  /// subtle semi-hidden parked resting posture.
  Offset resolvePosition(Size viewport, {bool dockedIdle = false}) {
    final w = viewport.width.isFinite && viewport.width > 0
        ? viewport.width
        : 1280.0;
    final h = viewport.height.isFinite && viewport.height > 0
        ? viewport.height
        : 720.0;

    final maxY = math.max(kVibeOrbEdgeMargin, h - kVibeOrbSize - kVibeOrbEdgeMargin);
    final targetCenterY = h * yFraction;
    final y = (targetCenterY - kVibeOrbSize / 2)
        .clamp(kVibeOrbEdgeMargin, maxY)
        .toDouble();

    final x = edge == VibeOrbEdge.left
        ? (dockedIdle ? -kVibeOrbIdlePeekInset : kVibeOrbEdgeMargin)
        : (dockedIdle
            ? w - kVibeOrbSize + kVibeOrbIdlePeekInset
            : math.max(kVibeOrbEdgeMargin, w - kVibeOrbSize - kVibeOrbEdgeMargin));

    return Offset(x, y);
  }

  /// Clamps a live dragging top-left position inside [viewport].
  static Offset clampDragPosition(Offset topLeft, Size viewport) {
    final w = viewport.width.isFinite && viewport.width > 0
        ? viewport.width
        : 1280.0;
    final h = viewport.height.isFinite && viewport.height > 0
        ? viewport.height
        : 720.0;
    final maxX = math.max(0.0, w - kVibeOrbSize);
    final maxY = math.max(0.0, h - kVibeOrbSize);
    return Offset(
      topLeft.dx.clamp(0.0, maxX).toDouble(),
      topLeft.dy.clamp(0.0, maxY).toDouble(),
    );
  }

  /// Snaps a released drag position [topLeft] to the nearest left/right edge
  /// and clamps the vertical fraction into `[0.08, 0.92]`.
  static VibeOrbState snapFromDragOffset(
    Offset topLeft,
    Size viewport, {
    bool hidden = false,
  }) {
    final w = viewport.width.isFinite && viewport.width > 0
        ? viewport.width
        : 1280.0;
    final h = viewport.height.isFinite && viewport.height > 0
        ? viewport.height
        : 720.0;
    final clamped = clampDragPosition(topLeft, viewport);
    final centerX = clamped.dx + kVibeOrbSize / 2;
    final centerY = clamped.dy + kVibeOrbSize / 2;
    final snappedEdge =
        centerX < w / 2 ? VibeOrbEdge.left : VibeOrbEdge.right;
    final fraction = (centerY / h)
        .clamp(kVibeOrbMinYFraction, kVibeOrbMaxYFraction)
        .toDouble();
    return VibeOrbState(
      edge: snappedEdge,
      yFraction: fraction,
      hidden: hidden,
    );
  }

  /// Computes a safe, viewport-clamped anchor for the expanded Control Center.
  ///
  /// Guarantees `placement.top + placement.maxHeight <= viewport.height - pad`
  /// so the panel never extends past the bottom edge of the remote viewport.
  static VibePanelPlacement computePanelPlacement({
    required VibeOrbState orb,
    required Size viewport,
    double panelWidth = kVibeControlPanelWidth,
    double preferredPanelHeight = 680.0,
  }) {
    final w = viewport.width.isFinite && viewport.width > 0
        ? viewport.width
        : 1280.0;
    final h = viewport.height.isFinite && viewport.height > 0
        ? viewport.height
        : 720.0;
    const pad = kVibeControlPanelEdgePadding;

    final effectiveWidth =
        math.min(panelWidth, math.max(240.0, w - pad * 2)).toDouble();
    final fullAvailableHeight = math.max(200.0, h - pad * 2).toDouble();
    final estimatedHeight = math.min(preferredPanelHeight, fullAvailableHeight);

    final orbPos = orb.resolvePosition(viewport, dockedIdle: false);
    final rawLeft = orb.edge == VibeOrbEdge.right
        ? orbPos.dx - kVibeControlPanelGap - effectiveWidth
        : orbPos.dx + kVibeOrbSize + kVibeControlPanelGap;
    final maxLeft = math.max(pad, w - effectiveWidth - pad);
    final clampedLeft = rawLeft.clamp(pad, maxLeft).toDouble();

    final orbCenterY = orbPos.dy + kVibeOrbSize / 2;
    final rawTop = orbCenterY - estimatedHeight * 0.45;
    final maxTop = math.max(pad, h - estimatedHeight - pad);
    final clampedTop = rawTop.clamp(pad, maxTop).toDouble();
    final maxHeight = math.max(200.0, h - clampedTop - pad).toDouble();

    return VibePanelPlacement(
      left: clampedLeft,
      top: clampedTop,
      width: effectiveWidth,
      maxHeight: maxHeight,
    );
  }

  String toJsonString() => jsonEncode({
        'edge': edge.name,
        'yFraction': yFraction,
        'hidden': hidden,
      });

  static VibeOrbState parse(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return const VibeOrbState();
    try {
      final decoded = jsonDecode(trimmed);
      if (decoded is! Map) return const VibeOrbState();
      final edge = decoded['edge'] == VibeOrbEdge.left.name
          ? VibeOrbEdge.left
          : VibeOrbEdge.right;
      final rawY = decoded['yFraction'];
      final yFraction =
          (rawY is num && rawY.isFinite) ? rawY.toDouble() : 0.50;
      final hidden = decoded['hidden'] == true;
      return VibeOrbState(
        edge: edge,
        yFraction: yFraction,
        hidden: hidden,
      );
    } catch (_) {
      return const VibeOrbState();
    }
  }

  static VibeOrbState load({String Function(String key)? reader}) {
    try {
      final raw = reader != null
          ? reader(kOptionVibeOrbState)
          : bind.getLocalFlutterOption(k: kOptionVibeOrbState);
      return parse(raw);
    } catch (_) {
      return const VibeOrbState();
    }
  }

  static Future<void> save(
    VibeOrbState state, {
    Future<void> Function(String key, String value)? writer,
  }) async {
    final encoded = state.toJsonString();
    try {
      if (writer != null) {
        await writer(kOptionVibeOrbState, encoded);
      } else {
        await bind.setLocalFlutterOption(k: kOptionVibeOrbState, v: encoded);
      }
    } catch (e) {
      debugPrint('Failed to persist VibeOrbState: $e');
    }
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is VibeOrbState &&
        other.edge == edge &&
        (other.yFraction - yFraction).abs() < 1e-6 &&
        other.hidden == hidden;
  }

  @override
  int get hashCode => Object.hash(edge, yFraction.toStringAsFixed(4), hidden);
}

// ---------------------------------------------------------------------------
// 4. Always-on-Top PiP Cruise Window Controller (M04)
// ---------------------------------------------------------------------------

/// Abstract window bridge for [VibePipController] so fullscreen-to-PiP
/// transitions, rollback, and concurrency locks are deterministically testable.
abstract class VibePipWindowAdapter {
  Future<bool> isFullScreen();
  Future<void> setFullScreen(bool fullscreen);
  Future<bool> enterPip({
    required double width,
    required double height,
    required double aspectRatio,
    double? x,
    double? y,
  });
  Future<bool> exitPip();
  Future<Rect?> getWindowFrame();
  void setPipGlobalState(bool active);
}

/// Production macOS multi-window adapter backed by `org.rustdesk.rustdesk/host`
/// and `WindowController`.
class NativeVibePipWindowAdapter implements VibePipWindowAdapter {
  NativeVibePipWindowAdapter({
    RdPlatformChannel? channel,
  }) : _channel = channel ?? RdPlatformChannel.instance;

  final RdPlatformChannel _channel;

  @override
  Future<bool> isFullScreen() async {
    final nativeFs = await _channel.isMacOSWindowFullScreen();
    return nativeFs || stateGlobal.fullscreen.value;
  }

  @override
  Future<void> setFullScreen(bool fullscreen) async {
    stateGlobal.setFullscreen(fullscreen, procWnd: false);
    if (stateGlobal.windowId >= 0) {
      await WindowController.fromWindowId(stateGlobal.windowId)
          .setFullscreen(fullscreen);
    }
  }

  @override
  Future<bool> enterPip({
    required double width,
    required double height,
    required double aspectRatio,
    double? x,
    double? y,
  }) {
    return _channel.enterVibePipMode(
      width: width,
      height: height,
      aspectRatio: aspectRatio,
      x: x,
      y: y,
    );
  }

  @override
  Future<bool> exitPip() => _channel.exitVibePipMode();

  @override
  Future<Rect?> getWindowFrame() => _channel.getVibeWindowFrame();

  @override
  void setPipGlobalState(bool active) => stateGlobal.setVibePipMode(active);
}

/// Orchestrates macOS Always-on-Top PiP transitions, including safe exit from
/// native fullscreen before entering PiP, restoring fullscreen on exit, memory
/// of the last PiP window rect, re-entrancy locking, and clean rollback.
class VibePipController extends ChangeNotifier {
  static VibePipController? _windowInstance;

  /// Window-scoped shared [VibePipController] singleton.
  ///
  /// Because each desktop sub-window runs in its own Flutter isolate, all
  /// [RemotePage] tabs in the same window share this instance so entering PiP
  /// on one tab and exiting from another tab (or on new-connection / close)
  /// always operates on the same authoritative state machine.
  static VibePipController get windowInstance =>
      _windowInstance ??= VibePipController(
        adapter: NativeVibePipWindowAdapter(),
      );

  /// Replaces the window-scoped singleton instance (pass `null` to reset to
  /// the default native adapter).
  @visibleForTesting
  static void setWindowInstanceForTest(VibePipController? controller) {
    _windowInstance = controller;
  }

  VibePipController({
    required VibePipWindowAdapter adapter,
    this.fullScreenExitTimeout = const Duration(milliseconds: 2200),
    this.fullScreenPollInterval = const Duration(milliseconds: 60),
    this.postFullScreenSettleDelay = const Duration(milliseconds: 80),
  }) : _adapter = adapter;

  final VibePipWindowAdapter _adapter;
  final Duration fullScreenExitTimeout;
  final Duration fullScreenPollInterval;
  final Duration postFullScreenSettleDelay;

  bool _isActive = false;
  bool _isTransitioning = false;
  bool _restoreFullscreenOnExit = false;
  bool _disposed = false;
  Rect? _rememberedPipFrame;
  Completer<void>? _leaveFullScreenCompleter;

  /// Returns true while the window is in (or transitioning through) PiP mode so
  /// normal desktop window-frame persistence (`_saveFrame`) never overwrites the
  /// user's saved remote window geometry with the temporary 460×288 PiP frame.
  static bool shouldSkipWindowFramePersistence({
    required bool isPipMode,
    required bool isPipActive,
    required bool isPipTransitioning,
  }) =>
      isPipMode || isPipActive || isPipTransitioning;

  bool get isActive => _isActive;
  bool get isTransitioning => _isTransitioning;
  bool get restoreFullscreenOnExit => _restoreFullscreenOnExit;
  Rect? get rememberedPipFrame => _rememberedPipFrame;

  /// Called from `RemotePage.onWindowLeaveFullScreen` / `onWindowEnterFullScreen`
  /// so waiting transitions wake immediately once macOS finishes exiting fullscreen.
  void notifyFullScreenChanged(bool isFullScreen) {
    if (!isFullScreen) {
      final completer = _leaveFullScreenCompleter;
      if (completer != null && !completer.isCompleted) {
        completer.complete();
      }
    }
  }

  Future<bool> toggle({double? aspectRatio}) {
    return _isActive ? exit() : enter(aspectRatio: aspectRatio);
  }

  Future<bool> enter({double? aspectRatio}) async {
    if (_disposed || _isTransitioning) return false;
    if (_isActive) return true;

    _isTransitioning = true;
    _safeNotify();
    bool wasFullScreen = false;
    try {
      wasFullScreen = await _adapter.isFullScreen();
      if (_disposed) return false;

      if (wasFullScreen) {
        final exitedFs = await _exitFullScreenAndWait();
        if (_disposed || !exitedFs) {
          return false;
        }
        if (postFullScreenSettleDelay > Duration.zero) {
          await Future<void>.delayed(postFullScreenSettleDelay);
          if (_disposed) return false;
        }
      }

      final safeRatio = _sanitizeAspectRatio(aspectRatio);
      final targetWidth = (_rememberedPipFrame?.width ?? kVibePipDefaultWidth)
          .clamp(kVibePipMinWidth, 720.0)
          .toDouble();
      final targetHeight = _rememberedPipFrame != null
          ? _rememberedPipFrame!.height.clamp(kVibePipMinHeight, 480.0).toDouble()
          : (targetWidth / safeRatio).clamp(kVibePipMinHeight, 360.0).toDouble();

      final entered = await _adapter.enterPip(
        width: targetWidth,
        height: targetHeight,
        aspectRatio: safeRatio,
        x: _rememberedPipFrame?.left,
        y: _rememberedPipFrame?.top,
      );
      if (_disposed) {
        if (entered) {
          unawaited(_adapter.exitPip());
        }
        return false;
      }

      if (!entered) {
        if (wasFullScreen) {
          await _safeSetFullScreen(true);
        }
        _restoreFullscreenOnExit = false;
        return false;
      }

      _restoreFullscreenOnExit = wasFullScreen;
      _isActive = true;
      _adapter.setPipGlobalState(true);
      return true;
    } catch (e) {
      debugPrint('VibePipController.enter failed: $e');
      if (wasFullScreen && !_disposed) {
        await _safeSetFullScreen(true);
      }
      _restoreFullscreenOnExit = false;
      return false;
    } finally {
      _leaveFullScreenCompleter = null;
      _isTransitioning = false;
      _safeNotify();
    }
  }

  Future<bool> exit({
    bool restoreFullscreen = true,
    bool force = false,
  }) async {
    if (_isTransitioning && !force) return false;
    if (!_isActive) {
      if (force) {
        _adapter.setPipGlobalState(false);
      }
      return true;
    }

    _isTransitioning = true;
    _safeNotify();
    try {
      try {
        final frame = await _adapter.getWindowFrame();
        if (frame != null &&
            frame.width >= kVibePipMinWidth &&
            frame.height >= kVibePipMinHeight) {
          _rememberedPipFrame = frame;
        }
      } catch (_) {}

      final exited = await _adapter.exitPip();
      if (!exited && !force) {
        return false;
      }

      final shouldRestoreFs = restoreFullscreen && _restoreFullscreenOnExit;
      _restoreFullscreenOnExit = false;
      _isActive = false;
      _adapter.setPipGlobalState(false);

      if (shouldRestoreFs && !_disposed) {
        if (postFullScreenSettleDelay > Duration.zero) {
          await Future<void>.delayed(postFullScreenSettleDelay);
        }
        if (!_disposed) {
          await _safeSetFullScreen(true);
        }
      }
      return true;
    } catch (e) {
      debugPrint('VibePipController.exit failed: $e');
      if (force) {
        _restoreFullscreenOnExit = false;
        _isActive = false;
        _adapter.setPipGlobalState(false);
        return true;
      }
      return false;
    } finally {
      _isTransitioning = false;
      _safeNotify();
    }
  }

  Future<bool> _exitFullScreenAndWait() async {
    final completer = Completer<void>();
    _leaveFullScreenCompleter = completer;

    await _safeSetFullScreen(false);

    final deadline = DateTime.now().add(fullScreenExitTimeout);
    while (!completer.isCompleted && DateTime.now().isBefore(deadline)) {
      if (_disposed) return false;
      if (!await _adapter.isFullScreen()) {
        if (!completer.isCompleted) completer.complete();
        break;
      }
      await Future.any<void>([
        completer.future,
        Future<void>.delayed(fullScreenPollInterval),
      ]);
    }

    if (_disposed) return false;
    return !(await _adapter.isFullScreen());
  }

  Future<void> _safeSetFullScreen(bool fullscreen) async {
    try {
      await _adapter.setFullScreen(fullscreen);
    } catch (e) {
      debugPrint('VibePipController setFullScreen($fullscreen) failed: $e');
    }
  }

  static double _sanitizeAspectRatio(double? ratio) {
    if (ratio == null || !ratio.isFinite || ratio <= 0.2 || ratio >= 5.0) {
      return kVibePipDefaultAspectRatio;
    }
    return ratio.clamp(1.0, 2.4).toDouble();
  }

  void _safeNotify() {
    if (!_disposed) {
      notifyListeners();
    }
  }

  @override
  void dispose() {
    _disposed = true;
    final completer = _leaveFullScreenCompleter;
    if (completer != null && !completer.isCompleted) {
      completer.complete();
    }
    _leaveFullScreenCompleter = null;
    super.dispose();
  }
}
