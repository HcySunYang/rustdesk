import 'package:flutter/material.dart';

/// 16-char sentinel buffer guaranteeing consecutive backspaces never hit an
/// empty field before automatic silent refill.
const int kVibeIosDirectImeSentinelLength = 16;
const String kVibeIosDirectImeSentinel = '1111111111111111';
const int kVibeIosDirectImeMinBufferLength = 6;
const int kVibeIosDirectImeMaxBufferLength = 64;

const TextEditingValue kVibeIosDirectImeSentinelValue = TextEditingValue(
  text: kVibeIosDirectImeSentinel,
  selection: TextSelection.collapsed(offset: kVibeIosDirectImeSentinelLength),
  composing: TextRange.empty,
);

typedef VibeIosDirectImeSendKey = void Function(String keyName);
typedef VibeIosDirectImeSendString = void Function(String text);

/// Direct-cursor iOS/iPadOS system IME engine (`P10`).
///
/// Streams committed text directly to the remote Mac cursor without a visible
/// local prompt box:
/// - Strict `composing` range gating ensures 0 raw pinyin / 9-key candidate
///   leakage while the user is composing in Sogou / Apple Pinyin / dictation.
/// - 16-char sentinel buffer silently refills when `length < 6` or `> 64` (only
///   while composing is collapsed/invalid) so 30-50+ consecutive backspaces
///   emit exact `VK_BACK` events without ever hitting buffer floor.
/// - Splits committed text on `\n` (`VK_RETURN`), `\t` (`VK_TAB`), standalone
///   `' '` (`VK_SPACE`), and dispatches non-empty Unicode segments atomically
///   via `onSendString` (`sessionInputString` -> `CGEventKeyboardSetUnicodeString`).
class VibeIosDirectImeController {
  VibeIosDirectImeController({
    required this.onSendKey,
    required this.onSendString,
    this.isInputAllowed,
    TextEditingController? textController,
  })  : _ownsTextController = textController == null,
        textController = textController ??
            TextEditingController.fromValue(kVibeIosDirectImeSentinelValue) {
    if (!_ownsTextController) {
      this.textController.value = kVibeIosDirectImeSentinelValue;
    }
    this.textController.addListener(_onTextControllerChanged);
  }

  final VibeIosDirectImeSendKey onSendKey;
  final VibeIosDirectImeSendString onSendString;
  final bool Function()? isInputAllowed;
  final TextEditingController textController;
  final bool _ownsTextController;

  String _lastCommitted = kVibeIosDirectImeSentinel;
  bool _suppressNextChange = false;
  bool _disposed = false;

  String get lastCommitted => _lastCommitted;

  void _onTextControllerChanged() {
    if (_disposed) return;
    handleEditingValue(textController.value);
  }

  /// Resets internal committed state and refills the hidden text buffer to the
  /// 16-char sentinel without emitting any remote key events.
  void reset() {
    if (_disposed) return;
    _refillSentinel();
  }

  void _refillSentinel() {
    _lastCommitted = kVibeIosDirectImeSentinel;
    _suppressNextChange = true;
    try {
      textController.value = kVibeIosDirectImeSentinelValue;
    } finally {
      _suppressNextChange = false;
    }
  }

  /// Processes a [TextEditingValue] update from iOS IME (or directly in pure
  /// unit tests).
  void handleEditingValue(TextEditingValue val) {
    if (_disposed) return;
    if (_suppressNextChange) {
      _suppressNextChange = false;
      return;
    }
    if (isInputAllowed != null && !isInputAllowed!()) {
      return;
    }

    final bool hasActiveComposing =
        val.composing.isValid && !val.composing.isCollapsed;
    final int committedEnd = hasActiveComposing
        ? val.composing.start.clamp(0, val.text.length)
        : val.text.length;
    final String currentCommitted = val.text.substring(0, committedEnd);

    // Longest common prefix between `_lastCommitted` and `currentCommitted`.
    var common = 0;
    final minLen = _lastCommitted.length < currentCommitted.length
        ? _lastCommitted.length
        : currentCommitted.length;
    while (common < minLen &&
        _lastCommitted.codeUnitAt(common) ==
            currentCommitted.codeUnitAt(common)) {
      common++;
    }

    // Avoid splitting a UTF-16 surrogate pair (e.g. two emoji sharing a high
    // surrogate) at the common prefix boundary.
    if (common > 0) {
      final prevUnit = _lastCommitted.codeUnitAt(common - 1);
      if (prevUnit >= 0xD800 && prevUnit <= 0xDBFF) {
        common--;
      }
    }

    final String removed = _lastCommitted.substring(common);
    final int delCount = removed.runes.length;
    for (var i = 0; i < delCount; i++) {
      onSendKey('VK_BACK');
    }

    final String added = currentCommitted.substring(common);
    if (added.isNotEmpty) {
      _emitCommittedText(added);
    }

    _lastCommitted = currentCommitted;

    // Silently refill sentinel buffer when outside safe watermark band and no
    // active IME composition is in flight.
    if (!hasActiveComposing &&
        (val.text.length < kVibeIosDirectImeMinBufferLength ||
            val.text.length > kVibeIosDirectImeMaxBufferLength)) {
      _refillSentinel();
    }
  }

  void _emitCommittedText(String raw) {
    final normalized = raw.replaceAll('\r\n', '\n').replaceAll('\r', '\n');
    final lines = normalized.split('\n');
    for (var i = 0; i < lines.length; i++) {
      if (i > 0) {
        onSendKey('VK_RETURN');
      }
      _emitLine(lines[i]);
    }
  }

  void _emitLine(String line) {
    if (line.isEmpty) return;
    final tabParts = line.split('\t');
    for (var i = 0; i < tabParts.length; i++) {
      if (i > 0) {
        onSendKey('VK_TAB');
      }
      final part = tabParts[i];
      if (part.isEmpty) continue;
      if (part == ' ') {
        onSendKey('VK_SPACE');
      } else {
        onSendString(part);
      }
    }
  }

  void dispose() {
    if (_disposed) return;
    _disposed = true;
    textController.removeListener(_onTextControllerChanged);
    if (_ownsTextController) {
      textController.dispose();
    }
  }
}

/// Zero-footprint hidden `TextField` host driving iOS system IMEs (Sogou 9-key,
/// Apple Pinyin, English, Voice Dictation) directly into the remote Mac cursor.
class VibeIosDirectImeHost extends StatelessWidget {
  const VibeIosDirectImeHost({
    super.key,
    required this.controller,
    required this.focusNode,
    this.autofocus = false,
  });

  final VibeIosDirectImeController controller;
  final FocusNode focusNode;
  final bool autofocus;

  static const Key hostKey = Key('vibe_ios_direct_ime_host');
  static const Key textFieldKey = Key('vibe_ios_direct_ime_text_field');

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      key: hostKey,
      width: 1,
      height: 1,
      child: Opacity(
        opacity: 0.0,
        child: TextField(
          key: textFieldKey,
          controller: controller.textController,
          focusNode: focusNode,
          autofocus: autofocus,
          autocorrect: false,
          enableSuggestions: true,
          keyboardType: TextInputType.multiline,
          textInputAction: TextInputAction.newline,
          maxLines: null,
          showCursor: false,
          cursorColor: Colors.transparent,
          style: const TextStyle(
            fontSize: 1,
            color: Colors.transparent,
          ),
          decoration: const InputDecoration.collapsed(hintText: ''),
        ),
      ),
    );
  }
}
