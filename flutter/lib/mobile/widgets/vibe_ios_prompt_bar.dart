import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_hbb/common/vibe_glass/vibe_glass_theme.dart';
import 'package:flutter_hbb/common/vibe_l10n/vibe_l10n.dart';
import 'package:flutter_hbb/mobile/widgets/vibe_ios_combo_editor_sheet.dart';

/// Maximum UTF-8 byte length accepted by Rust Core's iOS upstream clipboard
/// bridge (`kVibeIosClipboardMaxTextBytes` = 4 MiB).
const int kVibeIosPromptMaxClipboardBytes = 4 * 1024 * 1024;

/// How a Prompt entered via iOS keyboard or dictation is delivered to the
/// remote Mac.
enum VibeIosPromptDeliveryMode {
  /// Sends UTF-8 text directly via `sessionInputString` (`KeyEvent.seq`).
  directInput,

  /// Uploads text via `vibe-ios-send-clipboard` and triggers remote `⌘V`.
  clipboardPaste,
}

/// Deterministic outcome of [sendVibeIosPrompt] so the UI always surfaces clear
/// user feedback and never swallows failures silently.
enum VibeIosPromptDeliveryResult {
  sentDirect,
  sentDirectWithEnter,
  sentClipboard,
  empty,
  viewOnlyOrDenied,
  clipboardTooLarge,
  failed,
}

/// Dispatches a voice-dictated or typed prompt to the remote Mac with explicit
/// permission and payload validation.
Future<VibeIosPromptDeliveryResult> sendVibeIosPrompt({
  required String text,
  required bool pressEnter,
  required VibeIosPromptDeliveryMode mode,
  required bool viewOnly,
  required bool keyboardPermissionAllowed,
  required bool clipboardSyncEnabled,
  required bool clipboardPermissionAllowed,
  required Future<void> Function(String value) sendDirectText,
  required Future<void> Function(String text) sendClipboardText,
  required Future<void> Function() sendCmdV,
  required Future<void> Function() sendReturnKey,
  Duration clipboardPasteDelay = const Duration(milliseconds: 80),
}) async {
  if (text.isEmpty) {
    return VibeIosPromptDeliveryResult.empty;
  }
  if (viewOnly || !keyboardPermissionAllowed) {
    return VibeIosPromptDeliveryResult.viewOnlyOrDenied;
  }

  try {
    if (mode == VibeIosPromptDeliveryMode.clipboardPaste) {
      if (!clipboardSyncEnabled || !clipboardPermissionAllowed) {
        return VibeIosPromptDeliveryResult.viewOnlyOrDenied;
      }
      if (utf8.encode(text).length > kVibeIosPromptMaxClipboardBytes) {
        return VibeIosPromptDeliveryResult.clipboardTooLarge;
      }
      await sendClipboardText(text);
      if (clipboardPasteDelay > Duration.zero) {
        await Future<void>.delayed(clipboardPasteDelay);
      }
      await sendCmdV();
      if (pressEnter) {
        await sendReturnKey();
      }
      return VibeIosPromptDeliveryResult.sentClipboard;
    }

    await sendDirectText(text);
    if (pressEnter) {
      await sendReturnKey();
      return VibeIosPromptDeliveryResult.sentDirectWithEnter;
    }
    return VibeIosPromptDeliveryResult.sentDirect;
  } catch (_) {
    return VibeIosPromptDeliveryResult.failed;
  }
}

/// Collapsible bottom Vibe Coding capsule bar (`P03` & `P07b` Light/Dark).
///
/// Combines a native iOS voice/Chinese Prompt direct input field (`Send` /
/// `Send↵` / `Paste` mode toggle) with a horizontally scrollable developer
/// shortcut strip (`Esc`, `Tab`, `⌘L`, `⌘K`, `⌘R`, `⌘⌥I`, `⌘⇥`, `⌘C/V/Z/S`,
/// arrow keys, plus user-defined 2–4 key custom combos).
///
/// Strictly zero `BackdropFilter` layers, 100% `VibeL10n` bilingual, and every
/// interactive target maintains `>= 44×44pt` touch hit area.
class VibeIosPromptBar extends StatefulWidget {
  const VibeIosPromptBar({
    super.key,
    required this.collapsed,
    required this.onToggleCollapsed,
    required this.deliveryMode,
    required this.onToggleDeliveryMode,
    required this.onSendPrompt,
    required this.onTriggerCombo,
    required this.onOpenComboEditor,
    this.customCombos = const <VibeIosDevCombo>[],
    this.onInputFocusChanged,
    this.externalKeyboardBadgeText,
  });

  final bool collapsed;
  final VoidCallback onToggleCollapsed;
  final VibeIosPromptDeliveryMode deliveryMode;
  final VoidCallback onToggleDeliveryMode;
  final Future<bool> Function(String text, {required bool pressEnter})
      onSendPrompt;
  final ValueChanged<VibeIosDevCombo> onTriggerCombo;
  final VoidCallback onOpenComboEditor;
  final List<VibeIosDevCombo> customCombos;
  final ValueChanged<bool>? onInputFocusChanged;
  final String? externalKeyboardBadgeText;

  static const Key barKey = Key('vibe_ios_prompt_bar');
  static const Key expandPillKey = Key('vibe_ios_prompt_bar_expand');
  static const Key collapseButtonKey = Key('vibe_ios_prompt_bar_collapse');
  static const Key inputFieldKey = Key('vibe_ios_prompt_input');
  static const Key sendButtonKey = Key('vibe_ios_prompt_send');
  static const Key sendEnterButtonKey = Key('vibe_ios_prompt_send_enter');
  static const Key modeToggleKey = Key('vibe_ios_prompt_mode_toggle');
  static const Key addCustomComboKey = Key('vibe_ios_prompt_add_custom_combo');
  static const Key externalBadgeKey = Key('vibe_ios_prompt_external_badge');

  static Key comboChipKey(String id) => Key('vibe_ios_combo_chip_$id');

  @override
  State<VibeIosPromptBar> createState() => _VibeIosPromptBarState();
}

class _VibeIosPromptBarState extends State<VibeIosPromptBar> {
  final TextEditingController _controller = TextEditingController();
  final FocusNode _focusNode = FocusNode();
  bool _sending = false;

  @override
  void initState() {
    super.initState();
    _focusNode.addListener(_onFocusChange);
  }

  @override
  void dispose() {
    _focusNode.removeListener(_onFocusChange);
    _focusNode.dispose();
    _controller.dispose();
    super.dispose();
  }

  void _onFocusChange() {
    widget.onInputFocusChanged?.call(_focusNode.hasFocus);
  }

  Future<void> _submit({required bool pressEnter}) async {
    if (_sending) return;
    final text = _controller.text;
    setState(() => _sending = true);
    try {
      final ok = await widget.onSendPrompt(text, pressEnter: pressEnter);
      if (ok && mounted) {
        _controller.clear();
      }
    } finally {
      if (mounted) {
        setState(() => _sending = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final glass = VibeGlassTheme.of(context);
    final l10n = VibeL10n.of(context);
    final media = MediaQuery.of(context);
    final keyboardInset = media.viewInsets.bottom;
    final bottomSafe = keyboardInset > 0 ? 4.0 : media.padding.bottom + 6.0;

    final capsuleBg = glass.isDark
        ? const Color.fromRGBO(16, 22, 38, 0.92)
        : const Color.fromRGBO(255, 255, 255, 0.94);
    final borderColor =
        glass.isDark ? glass.glassBorderInner : glass.glassBorderOuter;

    if (widget.collapsed) {
      return Padding(
        padding: EdgeInsets.fromLTRB(
          media.padding.left + 10,
          0,
          media.padding.right + 10,
          bottomSafe,
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Material(
              color: Colors.transparent,
              child: InkWell(
                key: VibeIosPromptBar.expandPillKey,
                onTap: widget.onToggleCollapsed,
                borderRadius: BorderRadius.circular(glass.pillRadius),
                child: ConstrainedBox(
                  constraints: const BoxConstraints(minHeight: 44, minWidth: 88),
                  child: Center(
                    widthFactor: 1.0,
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 7,
                      ),
                      decoration: BoxDecoration(
                        color: capsuleBg,
                        borderRadius: BorderRadius.circular(glass.pillRadius),
                        border: Border.all(color: borderColor, width: 1),
                        boxShadow: [
                          BoxShadow(
                            color: glass.glassShadow,
                            blurRadius: 12,
                            offset: const Offset(0, 3),
                          ),
                        ],
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            Icons.keyboard_command_key_rounded,
                            size: 14,
                            color: glass.brandOrbitStart,
                          ),
                          const SizedBox(width: 5),
                          Text(
                            l10n.iosPromptExpandLabel,
                            style: TextStyle(
                              fontSize: 11.5,
                              fontWeight: FontWeight.w700,
                              color: glass.textPrimary,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
            if (widget.externalKeyboardBadgeText != null) ...[
              const SizedBox(width: 8),
              Container(
                key: VibeIosPromptBar.externalBadgeKey,
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                decoration: BoxDecoration(
                  color: glass.mintSoft,
                  borderRadius: BorderRadius.circular(glass.pillRadius),
                  border: Border.all(color: glass.mint.withAlpha(120)),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      Icons.keyboard_rounded,
                      size: 13,
                      color: glass.mint,
                    ),
                    const SizedBox(width: 5),
                    Text(
                      widget.externalKeyboardBadgeText!,
                      style: TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.w700,
                        color: glass.mint,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ],
        ),
      );
    }

    final isWide = media.size.width >= 600;
    final allCombos = <VibeIosDevCombo>[
      ...kVibeIosDefaultDevCombos,
      ...widget.customCombos,
    ];

    final promptRow = _buildPromptSection(glass: glass, l10n: l10n);
    final combosStrip = _buildCombosStrip(
      glass: glass,
      l10n: l10n,
      combos: allCombos,
    );
    final collapseButton = Tooltip(
      message: l10n.iosPromptCollapseTooltip,
      child: InkWell(
        key: VibeIosPromptBar.collapseButtonKey,
        onTap: () {
          _focusNode.unfocus();
          widget.onToggleCollapsed();
        },
        borderRadius: BorderRadius.circular(999),
        child: SizedBox(
          width: 44,
          height: 44,
          child: Center(
            child: Icon(
              Icons.keyboard_arrow_down_rounded,
              size: 20,
              color: glass.textMuted,
            ),
          ),
        ),
      ),
    );

    return Padding(
      padding: EdgeInsets.fromLTRB(
        media.padding.left + 8,
        0,
        media.padding.right + 8,
        bottomSafe,
      ),
      child: Material(
        color: Colors.transparent,
        child: Container(
          key: VibeIosPromptBar.barKey,
          padding: EdgeInsets.symmetric(
            horizontal: 6,
            vertical: isWide ? 3 : 4,
          ),
          decoration: BoxDecoration(
            color: capsuleBg,
            borderRadius: BorderRadius.circular(isWide ? 24 : 18),
            border: Border.all(color: borderColor, width: 1.0),
            boxShadow: [
              BoxShadow(
                color: glass.glassShadow,
                blurRadius: 16,
                offset: const Offset(0, 4),
              ),
            ],
          ),
          child: isWide
              ? Row(
                  children: [
                    Expanded(flex: 5, child: promptRow),
                    Container(
                      width: 1,
                      height: 24,
                      margin: const EdgeInsets.symmetric(horizontal: 6),
                      color: glass.divider,
                    ),
                    Expanded(flex: 5, child: combosStrip),
                    collapseButton,
                  ],
                )
              : Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Row(
                      children: [
                        Expanded(child: promptRow),
                        collapseButton,
                      ],
                    ),
                    const SizedBox(height: 2),
                    SizedBox(height: 44, child: combosStrip),
                  ],
                ),
        ),
      ),
    );
  }

  Widget _buildPromptSection({
    required VibeGlassTheme glass,
    required VibeStrings l10n,
  }) {
    final isClipboardMode =
        widget.deliveryMode == VibeIosPromptDeliveryMode.clipboardPaste;
    final fieldFill = glass.isDark
        ? const Color.fromRGBO(255, 255, 255, 0.06)
        : const Color.fromRGBO(15, 23, 42, 0.045);

    return Row(
      children: [
        Expanded(
          child: Container(
            height: 36,
            padding: const EdgeInsets.symmetric(horizontal: 10),
            decoration: BoxDecoration(
              color: fieldFill,
              borderRadius: BorderRadius.circular(glass.pillRadius),
              border: Border.all(color: glass.divider),
            ),
            alignment: Alignment.center,
            child: TextField(
              key: VibeIosPromptBar.inputFieldKey,
              controller: _controller,
              focusNode: _focusNode,
              textInputAction: TextInputAction.send,
              maxLines: 1,
              onSubmitted: (_) => _submit(pressEnter: true),
              style: TextStyle(fontSize: 12.5, color: glass.textPrimary),
              decoration: InputDecoration(
                isDense: true,
                border: InputBorder.none,
                contentPadding: EdgeInsets.zero,
                hintText: l10n.iosPromptInputPlaceholder,
                hintStyle: TextStyle(fontSize: 12, color: glass.textMuted),
              ),
            ),
          ),
        ),
        const SizedBox(width: 4),
        Tooltip(
          message: l10n.iosPromptClipboardModeTooltip,
          child: InkWell(
            key: VibeIosPromptBar.modeToggleKey,
            onTap: widget.onToggleDeliveryMode,
            borderRadius: BorderRadius.circular(10),
            child: ConstrainedBox(
              constraints: const BoxConstraints(minWidth: 44, minHeight: 44),
              child: Center(
                widthFactor: 1.0,
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 6,
                  ),
                  decoration: BoxDecoration(
                    color: isClipboardMode ? glass.amberSoft : fieldFill,
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(
                      color: isClipboardMode
                          ? glass.amber.withAlpha(140)
                          : glass.divider,
                    ),
                  ),
                  child: Text(
                    isClipboardMode
                        ? l10n.iosPromptClipboardModeTag
                        : l10n.iosPromptDirectModeTag,
                    style: TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w700,
                      color:
                          isClipboardMode ? glass.amber : glass.textSecondary,
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
        const SizedBox(width: 2),
        InkWell(
          key: VibeIosPromptBar.sendButtonKey,
          onTap: _sending ? null : () => _submit(pressEnter: false),
          borderRadius: BorderRadius.circular(10),
          child: ConstrainedBox(
            constraints: const BoxConstraints(minWidth: 44, minHeight: 44),
            child: Center(
              widthFactor: 1.0,
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 6),
                decoration: BoxDecoration(
                  color: glass.brandSoft,
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(
                    color: glass.brandOrbitStart.withAlpha(110),
                  ),
                ),
                child: Text(
                  l10n.iosPromptSendBtn,
                  style: TextStyle(
                    fontSize: 11.5,
                    fontWeight: FontWeight.w700,
                    color: glass.brandOrbitStart,
                  ),
                ),
              ),
            ),
          ),
        ),
        const SizedBox(width: 2),
        InkWell(
          key: VibeIosPromptBar.sendEnterButtonKey,
          onTap: _sending ? null : () => _submit(pressEnter: true),
          borderRadius: BorderRadius.circular(10),
          child: ConstrainedBox(
            constraints: const BoxConstraints(minWidth: 48, minHeight: 44),
            child: Center(
              widthFactor: 1.0,
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 6),
                decoration: BoxDecoration(
                  gradient: glass.orbitGradient,
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Text(
                  l10n.iosPromptSendEnterBtn,
                  style: const TextStyle(
                    fontSize: 11.5,
                    fontWeight: FontWeight.w700,
                    color: Colors.white,
                  ),
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildCombosStrip({
    required VibeGlassTheme glass,
    required VibeStrings l10n,
    required List<VibeIosDevCombo> combos,
  }) {
    final chipBg = glass.isDark
        ? const Color.fromRGBO(255, 255, 255, 0.07)
        : const Color.fromRGBO(15, 23, 42, 0.05);

    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      physics: const BouncingScrollPhysics(),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (final combo in combos)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 2),
              child: InkWell(
                key: VibeIosPromptBar.comboChipKey(combo.id),
                onTap: () => widget.onTriggerCombo(combo),
                borderRadius: BorderRadius.circular(9),
                child: ConstrainedBox(
                  constraints: const BoxConstraints(minWidth: 44, minHeight: 44),
                  child: Center(
                    widthFactor: 1.0,
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 9,
                        vertical: 6,
                      ),
                      decoration: BoxDecoration(
                        color: combo.isCustom ? glass.brandSoft : chipBg,
                        borderRadius: BorderRadius.circular(9),
                        border: Border.all(
                          color: combo.isCustom
                              ? glass.brandOrbitStart.withAlpha(115)
                              : glass.divider,
                        ),
                      ),
                      child: Text(
                        combo.label,
                        style: glass.monoStyle(
                          fontSize: 11.5,
                          color: combo.isCustom
                              ? glass.brandOrbitStart
                              : glass.textPrimary,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          Padding(
            padding: const EdgeInsets.only(left: 2, right: 4),
            child: InkWell(
              key: VibeIosPromptBar.addCustomComboKey,
              onTap: widget.onOpenComboEditor,
              borderRadius: BorderRadius.circular(9),
              child: ConstrainedBox(
                constraints: const BoxConstraints(minWidth: 44, minHeight: 44),
                child: Center(
                  widthFactor: 1.0,
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 9,
                      vertical: 6,
                    ),
                    decoration: BoxDecoration(
                      color: glass.brandSoft,
                      borderRadius: BorderRadius.circular(9),
                      border: Border.all(
                        color: glass.brandOrbitStart.withAlpha(120),
                      ),
                    ),
                    child: Text(
                      l10n.iosPromptAddCustomComboChip,
                      style: TextStyle(
                        fontSize: 11.5,
                        fontWeight: FontWeight.w700,
                        color: glass.brandOrbitStart,
                      ),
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
