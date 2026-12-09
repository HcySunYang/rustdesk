import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_hbb/common/vibe_glass/vibe_glass_dialogs.dart';
import 'package:flutter_hbb/common/vibe_glass/vibe_glass_theme.dart';
import 'package:flutter_hbb/common/vibe_l10n/vibe_l10n.dart';

/// Semantic accent tones for VibeGlass L2 form, auth, and confirm dialogs
/// matching Figma `L02` / `L02-Dark`.
enum VibeGlassBadgeTone {
  indigo,
  mint,
  amber,
  coral,
}

Color _toneForeground(VibeGlassTheme glass, VibeGlassBadgeTone tone) {
  switch (tone) {
    case VibeGlassBadgeTone.indigo:
      return glass.brandOrbitStart;
    case VibeGlassBadgeTone.mint:
      return glass.mint;
    case VibeGlassBadgeTone.amber:
      return glass.amber;
    case VibeGlassBadgeTone.coral:
      return glass.coral;
  }
}

Color _toneSoftBg(VibeGlassTheme glass, VibeGlassBadgeTone tone) {
  switch (tone) {
    case VibeGlassBadgeTone.indigo:
      return glass.brandSoft;
    case VibeGlassBadgeTone.mint:
      return glass.mintSoft;
    case VibeGlassBadgeTone.amber:
      return glass.amberSoft;
    case VibeGlassBadgeTone.coral:
      return glass.coralSoft;
  }
}

/// Computes the 3-level password strength (`0` = empty, `1` = weak,
/// `2` = medium, `3` = strong) matching Figma `L02` Panel 02.
int computeVibePasswordStrengthLevel(String password) {
  final trimmed = password.trim();
  if (trimmed.isEmpty) return 0;
  final hasDigit = RegExp(r'[0-9]').hasMatch(trimmed);
  final hasUpper = RegExp(r'[A-Z]').hasMatch(trimmed);
  final hasLower = RegExp(r'[a-z]').hasMatch(trimmed);
  final hasMinLen = trimmed.length >= 8;
  final classCount = (hasDigit ? 1 : 0) + (hasUpper ? 1 : 0) + (hasLower ? 1 : 0);
  if (hasMinLen && classCount == 3) return 3;
  if (trimmed.length >= 6 && classCount >= 2) return 2;
  return 1;
}

/// Standard icon-badge + title + optional subtitle header for L2 dialogs.
class VibeGlassDialogHeader extends StatelessWidget {
  const VibeGlassDialogHeader({
    super.key,
    required this.icon,
    required this.title,
    this.subtitle,
    this.tone = VibeGlassBadgeTone.indigo,
  });

  final IconData icon;
  final String title;
  final String? subtitle;
  final VibeGlassBadgeTone tone;

  @override
  Widget build(BuildContext context) {
    final glass = VibeGlassTheme.of(context);
    final fg = _toneForeground(glass, tone);
    final bg = _toneSoftBg(glass, tone);

    return Row(
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        Container(
          width: 32,
          height: 32,
          decoration: BoxDecoration(
            color: bg,
            borderRadius: BorderRadius.circular(10),
            border: Border.all(
              color: fg.withAlpha(glass.isDark ? 64 : 44),
              width: 1,
            ),
          ),
          alignment: Alignment.center,
          child: Icon(icon, size: 17, color: fg),
        ),
        const SizedBox(width: 10),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                title,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 14.5,
                  fontWeight: FontWeight.w700,
                  color: glass.textPrimary,
                  height: 1.25,
                ),
              ),
              if (subtitle != null && subtitle!.trim().isNotEmpty) ...[
                const SizedBox(height: 2),
                Text(
                  subtitle!,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 11,
                    color: glass.textMuted,
                    height: 1.25,
                  ),
                ),
              ],
            ],
          ),
        ),
      ],
    );
  }
}

/// Soft-tinted semantic pill badge (used for target host, hint, status, rules).
class VibeGlassSemanticPill extends StatelessWidget {
  const VibeGlassSemanticPill({
    super.key,
    required this.label,
    this.icon,
    this.tone,
    this.mono = false,
  });

  final String label;
  final IconData? icon;
  final VibeGlassBadgeTone? tone;
  final bool mono;

  @override
  Widget build(BuildContext context) {
    final glass = VibeGlassTheme.of(context);
    final isNeutral = tone == null;
    final bg = isNeutral
        ? (glass.isDark
            ? const Color.fromRGBO(255, 255, 255, 0.07)
            : const Color.fromRGBO(15, 23, 42, 0.05))
        : _toneSoftBg(glass, tone!);
    final fg = isNeutral ? glass.textSecondary : _toneForeground(glass, tone!);

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(glass.pillRadius),
        border: isNeutral
            ? null
            : Border.all(
                color: fg.withAlpha(glass.isDark ? 64 : 46),
                width: 0.75,
              ),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (icon != null) ...[
            Icon(icon, size: 12.5, color: fg),
            const SizedBox(width: 4),
          ],
          Flexible(
            child: Text(
              label,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: mono
                  ? glass.monoStyle(
                      fontSize: 11,
                      color: fg,
                      fontWeight: FontWeight.w500,
                    )
                  : TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w500,
                      color: fg,
                      height: 1.3,
                    ),
            ),
          ),
        ],
      ),
    );
  }
}

/// Sleek tactile VibeGlass checkbox row replacing heavy Material `CheckboxListTile`.
class VibeGlassCheckboxRow extends StatelessWidget {
  const VibeGlassCheckboxRow({
    super.key,
    required this.label,
    required this.value,
    required this.onChanged,
  });

  final String label;
  final bool value;
  final ValueChanged<bool>? onChanged;

  @override
  Widget build(BuildContext context) {
    final glass = VibeGlassTheme.of(context);
    final enabled = onChanged != null;
    final uncheckedBg = glass.isDark
        ? const Color.fromRGBO(15, 23, 42, 0.56)
        : const Color.fromRGBO(255, 255, 255, 0.90);
    final uncheckedBorder = glass.isDark
        ? const Color.fromRGBO(255, 255, 255, 0.24)
        : const Color.fromRGBO(15, 23, 42, 0.22);

    return MouseRegion(
      cursor: enabled ? SystemMouseCursors.click : SystemMouseCursors.basic,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: enabled ? () => onChanged!(!value) : null,
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 4),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              AnimatedContainer(
                duration: const Duration(milliseconds: 120),
                width: 16,
                height: 16,
                decoration: BoxDecoration(
                  color: value ? glass.brandOrbitStart : uncheckedBg,
                  borderRadius: BorderRadius.circular(5),
                  border: value
                      ? null
                      : Border.all(color: uncheckedBorder, width: 1.2),
                ),
                alignment: Alignment.center,
                child: value
                    ? const Icon(
                        Icons.check_rounded,
                        size: 12,
                        color: Colors.white,
                      )
                    : null,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  label,
                  style: TextStyle(
                    fontSize: 12,
                    color: enabled ? glass.textSecondary : glass.textMuted,
                    height: 1.35,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Coral soft inline error banner (used in wrongPasswordDialog & form errors).
class VibeGlassErrorBanner extends StatelessWidget {
  const VibeGlassErrorBanner({
    super.key,
    required this.message,
  });

  final String message;

  @override
  Widget build(BuildContext context) {
    final glass = VibeGlassTheme.of(context);
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: glass.coralSoft,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: glass.coral.withAlpha(glass.isDark ? 90 : 80),
          width: 1,
        ),
      ),
      child: SelectionArea(
        child: Text(
          message,
          style: TextStyle(
            fontSize: 12,
            height: 1.45,
            color: glass.textPrimary,
          ),
        ),
      ),
    );
  }
}

/// Six-slot monospace 2FA OTP input (`L02` Panel 01 · Card 1C) backed by a real
/// [TextField] so typing, paste, backspace, focus, and automated tests all work
/// identically to standard text input.
class VibeGlassOtpCodeInput extends StatefulWidget {
  const VibeGlassOtpCodeInput({
    super.key,
    required this.controller,
    this.focusNode,
    this.errorText,
    this.helperText,
    this.autoFocus = true,
    this.onChanged,
  });

  final TextEditingController controller;
  final FocusNode? focusNode;
  final String? errorText;
  final String? helperText;
  final bool autoFocus;
  final ValueChanged<String>? onChanged;

  @override
  State<VibeGlassOtpCodeInput> createState() => _VibeGlassOtpCodeInputState();
}

class _VibeGlassOtpCodeInputState extends State<VibeGlassOtpCodeInput> {
  FocusNode? _ownedFocusNode;

  FocusNode get _effectiveFocusNode =>
      widget.focusNode ?? (_ownedFocusNode ??= FocusNode());

  @override
  void initState() {
    super.initState();
    widget.controller.addListener(_onTextChanged);
    _effectiveFocusNode.addListener(_onFocusChanged);
    if (widget.autoFocus) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) {
          _effectiveFocusNode.requestFocus();
        }
      });
    }
  }

  @override
  void didUpdateWidget(covariant VibeGlassOtpCodeInput oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      oldWidget.controller.removeListener(_onTextChanged);
      widget.controller.addListener(_onTextChanged);
    }
    if (oldWidget.focusNode != widget.focusNode) {
      (oldWidget.focusNode ?? _ownedFocusNode)?.removeListener(_onFocusChanged);
      _effectiveFocusNode.addListener(_onFocusChanged);
    }
  }

  @override
  void dispose() {
    widget.controller.removeListener(_onTextChanged);
    _effectiveFocusNode.removeListener(_onFocusChanged);
    _ownedFocusNode?.dispose();
    super.dispose();
  }

  void _onTextChanged() {
    if (mounted) setState(() {});
  }

  void _onFocusChanged() {
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final glass = VibeGlassTheme.of(context);
    final code = widget.controller.text.trim();
    final hasFocus = _effectiveFocusNode.hasFocus;
    final hasError = widget.errorText != null && widget.errorText!.isNotEmpty;
    final activeIndex = code.length.clamp(0, 5);
    final slotFill = glass.isDark
        ? const Color.fromRGBO(15, 23, 42, 0.62)
        : const Color.fromRGBO(255, 255, 255, 0.94);
    final defaultBorder = glass.isDark
        ? const Color.fromRGBO(255, 255, 255, 0.16)
        : const Color.fromRGBO(15, 23, 42, 0.12);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: () => _effectiveFocusNode.requestFocus(),
          child: SizedBox(
            height: 44,
            child: Stack(
              alignment: Alignment.center,
              children: [
                Row(
                  children: List.generate(6, (index) {
                    final char = index < code.length ? code[index] : '';
                    final isActive = hasFocus && index == activeIndex;
                    final borderColor = hasError
                        ? glass.coral
                        : (isActive ? glass.brandOrbitStart : defaultBorder);
                    return Expanded(
                      child: Padding(
                        padding: EdgeInsets.only(right: index == 5 ? 0 : 7),
                        child: AnimatedContainer(
                          duration: const Duration(milliseconds: 110),
                          height: 44,
                          decoration: BoxDecoration(
                            color: slotFill,
                            borderRadius: BorderRadius.circular(11),
                            border: Border.all(
                              color: borderColor,
                              width: (isActive || hasError) ? 1.5 : 1.0,
                            ),
                          ),
                          alignment: Alignment.center,
                          child: Text(
                            char,
                            style: glass.monoStyle(
                              fontSize: 17,
                              fontWeight: FontWeight.w700,
                              color: glass.textPrimary,
                            ),
                          ),
                        ),
                      ),
                    );
                  }),
                ),
                Positioned.fill(
                  child: Opacity(
                    opacity: 0.0,
                    child: TextField(
                      controller: widget.controller,
                      focusNode: _effectiveFocusNode,
                      autofocus: widget.autoFocus,
                      keyboardType: TextInputType.number,
                      maxLength: 6,
                      showCursor: false,
                      decoration: const InputDecoration(
                        border: InputBorder.none,
                        counterText: '',
                        contentPadding: EdgeInsets.zero,
                      ),
                      inputFormatters: [
                        FilteringTextInputFormatter.allow(RegExp(r'[0-9]')),
                        LengthLimitingTextInputFormatter(6),
                      ],
                      onChanged: widget.onChanged,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
        if (hasError) ...[
          const SizedBox(height: 6),
          Text(
            widget.errorText!,
            style: TextStyle(
              fontSize: 11.5,
              fontWeight: FontWeight.w500,
              color: glass.coral,
            ),
          ),
        ] else if (widget.helperText != null &&
            widget.helperText!.trim().isNotEmpty) ...[
          const SizedBox(height: 6),
          Text(
            widget.helperText!,
            style: TextStyle(
              fontSize: 11,
              color: glass.textMuted,
              height: 1.35,
            ),
          ),
        ],
      ],
    );
  }
}

/// Smooth 3-segment rounded password strength bar replacing legacy thick
/// yellow/blue/green blocks (`L02` Panel 02).
class VibeGlassPasswordStrengthBar extends StatelessWidget {
  const VibeGlassPasswordStrengthBar({
    super.key,
    required this.password,
  });

  final String password;

  @override
  Widget build(BuildContext context) {
    final glass = VibeGlassTheme.of(context);
    final l10n = context.vibeL10n;
    final level = computeVibePasswordStrengthLevel(password);
    final trackColor = glass.isDark
        ? const Color.fromRGBO(255, 255, 255, 0.10)
        : const Color.fromRGBO(15, 23, 42, 0.08);

    Color activeColor;
    String label;
    switch (level) {
      case 1:
        activeColor = glass.coral;
        label = l10n.dialogPwdStrengthWeak;
        break;
      case 2:
        activeColor = glass.amber;
        label = l10n.dialogPwdStrengthMedium;
        break;
      case 3:
        activeColor = glass.mint;
        label = l10n.dialogPwdStrengthStrong;
        break;
      default:
        activeColor = trackColor;
        label = '';
    }

    return Row(
      children: [
        Expanded(
          child: Row(
            children: List.generate(3, (index) {
              final filled = index < level;
              return Expanded(
                child: Padding(
                  padding: EdgeInsets.only(right: index == 2 ? 0 : 6),
                  child: AnimatedContainer(
                    duration: const Duration(milliseconds: 160),
                    height: 5,
                    decoration: BoxDecoration(
                      color: filled ? activeColor : trackColor,
                      borderRadius: BorderRadius.circular(glass.pillRadius),
                    ),
                  ),
                ),
              );
            }),
          ),
        ),
        if (label.isNotEmpty) ...[
          const SizedBox(width: 10),
          Text(
            label,
            style: TextStyle(
              fontSize: 11.5,
              fontWeight: FontWeight.w700,
              color: activeColor,
            ),
          ),
        ],
      ],
    );
  }
}

/// Soft-tinted password validation rule pills (`L02` Panel 02).
class VibeGlassPasswordRulePills extends StatelessWidget {
  const VibeGlassPasswordRulePills({
    super.key,
    required this.items,
  });

  final List<({String label, bool met})> items;

  @override
  Widget build(BuildContext context) {
    final glass = VibeGlassTheme.of(context);
    final neutralBg = glass.isDark
        ? const Color.fromRGBO(255, 255, 255, 0.06)
        : const Color.fromRGBO(15, 23, 42, 0.05);

    return Wrap(
      spacing: 6,
      runSpacing: 6,
      children: items.map((item) {
        final fg = item.met ? glass.mint : glass.textMuted;
        final bg = item.met ? glass.mintSoft : neutralBg;
        return AnimatedContainer(
          duration: const Duration(milliseconds: 140),
          padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
          decoration: BoxDecoration(
            color: bg,
            borderRadius: BorderRadius.circular(glass.pillRadius),
            border: item.met
                ? Border.all(
                    color: glass.mint.withAlpha(glass.isDark ? 68 : 48),
                    width: 0.75,
                  )
                : null,
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                item.met ? Icons.check_rounded : Icons.close_rounded,
                size: 12,
                color: fg,
              ),
              const SizedBox(width: 4),
              Text(
                item.label,
                style: TextStyle(
                  fontSize: 11,
                  fontWeight: FontWeight.w500,
                  color: fg,
                ),
              ),
            ],
          ),
        );
      }).toList(),
    );
  }
}

/// Unified high-risk / multi-tab / account / reset confirmation dialog
/// replacing legacy `AlertDialog` and old warning modals (`L02` Panel 04 & 05B).
class VibeGlassConfirmDialog extends StatelessWidget {
  const VibeGlassConfirmDialog({
    super.key,
    required this.title,
    required this.message,
    required this.cancelLabel,
    required this.confirmLabel,
    required this.onCancel,
    required this.onConfirm,
    this.subtitle,
    this.icon = Icons.warning_amber_rounded,
    this.tone = VibeGlassBadgeTone.coral,
    this.targetBadge,
    this.checkboxLabel,
    this.checkboxValue = false,
    this.onCheckboxChanged,
    this.confirmVariant = VibeGlassButtonVariant.danger,
    this.confirmKey,
    this.maxWidth = 390,
  });

  final String title;
  final String? subtitle;
  final String message;
  final String cancelLabel;
  final String confirmLabel;
  final VoidCallback onCancel;
  final VoidCallback onConfirm;
  final IconData icon;
  final VibeGlassBadgeTone tone;
  final String? targetBadge;
  final String? checkboxLabel;
  final bool checkboxValue;
  final ValueChanged<bool>? onCheckboxChanged;
  final VibeGlassButtonVariant confirmVariant;
  final Key? confirmKey;
  final double maxWidth;

  @override
  Widget build(BuildContext context) {
    final glass = VibeGlassTheme.of(context);
    return VibeGlassDialogShell(
      contentBoxConstraints: BoxConstraints(maxWidth: maxWidth),
      onCancel: onCancel,
      onSubmit: onConfirm,
      title: VibeGlassDialogHeader(
        icon: icon,
        title: title,
        subtitle: subtitle,
        tone: tone,
      ),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            message,
            style: TextStyle(
              fontSize: 12.5,
              height: 1.5,
              color: glass.textSecondary,
            ),
          ),
          if (targetBadge != null && targetBadge!.trim().isNotEmpty) ...[
            const SizedBox(height: 10),
            VibeGlassSemanticPill(
              label: targetBadge!,
              mono: true,
            ),
          ],
          if (checkboxLabel != null && onCheckboxChanged != null) ...[
            const SizedBox(height: 10),
            VibeGlassCheckboxRow(
              label: checkboxLabel!,
              value: checkboxValue,
              onChanged: onCheckboxChanged,
            ),
          ],
        ],
      ),
      actions: [
        VibeGlassDialogButton(
          label: cancelLabel,
          variant: VibeGlassButtonVariant.secondary,
          onPressed: onCancel,
        ),
        VibeGlassDialogButton(
          key: confirmKey,
          label: confirmLabel,
          variant: confirmVariant,
          onPressed: onConfirm,
        ),
      ],
    );
  }
}

/// Wait-for-remote-acceptance modal (`L02` Panel 03 · Card 3A).
class VibeGlassWaitAcceptDialog extends StatelessWidget {
  const VibeGlassWaitAcceptDialog({
    super.key,
    required this.title,
    required this.message,
    required this.cancelLabel,
    required this.onCancel,
    this.targetBadge,
  });

  final String title;
  final String message;
  final String cancelLabel;
  final VoidCallback onCancel;
  final String? targetBadge;

  @override
  Widget build(BuildContext context) {
    final glass = VibeGlassTheme.of(context);
    return VibeGlassDialogShell(
      contentBoxConstraints: const BoxConstraints(maxWidth: 380),
      onCancel: onCancel,
      title: VibeGlassDialogHeader(
        icon: Icons.schedule_rounded,
        title: title,
        tone: VibeGlassBadgeTone.indigo,
      ),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (targetBadge != null && targetBadge!.trim().isNotEmpty) ...[
            VibeGlassSemanticPill(label: targetBadge!, mono: true),
            const SizedBox(height: 10),
          ],
          Text(
            message,
            style: TextStyle(
              fontSize: 12.5,
              height: 1.5,
              color: glass.textSecondary,
            ),
          ),
          const SizedBox(height: 14),
          const VibeOrbitLinearProgress(height: 4),
        ],
      ),
      actions: [
        VibeGlassDialogButton(
          label: cancelLabel,
          variant: VibeGlassButtonVariant.secondary,
          onPressed: onCancel,
        ),
      ],
    );
  }
}

/// Relay hint modal with unified 3-tier action buttons (`L02` Panel 03 · Card 3B),
/// eliminating the legacy hardcoded `Colors.green[700]` button.
class VibeGlassRelayHintDialog extends StatelessWidget {
  const VibeGlassRelayHintDialog({
    super.key,
    required this.title,
    required this.message,
    required this.closeLabel,
    required this.retryLabel,
    required this.relayLabel,
    required this.showRelayAction,
    required this.onClose,
    required this.onRetry,
    required this.onConnectViaRelay,
  });

  final String title;
  final String message;
  final String closeLabel;
  final String retryLabel;
  final String relayLabel;
  final bool showRelayAction;
  final VoidCallback onClose;
  final VoidCallback onRetry;
  final VoidCallback onConnectViaRelay;

  @override
  Widget build(BuildContext context) {
    final glass = VibeGlassTheme.of(context);
    return VibeGlassDialogShell(
      contentBoxConstraints: const BoxConstraints(maxWidth: 420),
      onCancel: onClose,
      title: VibeGlassDialogHeader(
        icon: Icons.alt_route_rounded,
        title: title,
        tone: VibeGlassBadgeTone.amber,
      ),
      content: SelectionArea(
        child: Text(
          message,
          style: TextStyle(
            fontSize: 12.5,
            height: 1.5,
            color: glass.textSecondary,
          ),
        ),
      ),
      actions: [
        VibeGlassDialogButton(
          label: closeLabel,
          variant: VibeGlassButtonVariant.ghost,
          onPressed: onClose,
        ),
        VibeGlassDialogButton(
          label: retryLabel,
          variant: showRelayAction
              ? VibeGlassButtonVariant.secondary
              : VibeGlassButtonVariant.primary,
          onPressed: onRetry,
        ),
        if (showRelayAction)
          VibeGlassDialogButton(
            label: relayLabel,
            variant: VibeGlassButtonVariant.primary,
            onPressed: onConnectViaRelay,
          ),
      ],
    );
  }
}

/// Multiline glass audit note input with live `N / 256` character counter
/// (`L02` Panel 06).
class VibeGlassAuditNoteField extends StatelessWidget {
  const VibeGlassAuditNoteField({
    super.key,
    required this.controller,
    required this.hintText,
    this.focusNode,
    this.maxLength = 256,
  });

  final TextEditingController controller;
  final String hintText;
  final FocusNode? focusNode;
  final int maxLength;

  @override
  Widget build(BuildContext context) {
    final glass = VibeGlassTheme.of(context);
    final inputFill = glass.isDark
        ? const Color.fromRGBO(15, 23, 42, 0.60)
        : const Color.fromRGBO(255, 255, 255, 0.92);
    final inputBorder = glass.isDark
        ? const Color.fromRGBO(255, 255, 255, 0.16)
        : const Color.fromRGBO(15, 23, 42, 0.12);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        TextField(
          autofocus: true,
          controller: controller,
          focusNode: focusNode,
          keyboardType: TextInputType.multiline,
          textInputAction: TextInputAction.newline,
          minLines: 4,
          maxLines: 6,
          maxLength: maxLength,
          style: TextStyle(
            fontSize: 12.5,
            height: 1.45,
            color: glass.textPrimary,
          ),
          decoration: InputDecoration(
            hintText: hintText,
            counterText: '',
            filled: true,
            fillColor: inputFill,
            contentPadding: const EdgeInsets.all(12),
            border: OutlineInputBorder(
              borderRadius: BorderRadius.circular(12),
              borderSide: BorderSide(color: inputBorder, width: 1),
            ),
            enabledBorder: OutlineInputBorder(
              borderRadius: BorderRadius.circular(12),
              borderSide: BorderSide(color: inputBorder, width: 1),
            ),
            focusedBorder: OutlineInputBorder(
              borderRadius: BorderRadius.circular(12),
              borderSide: BorderSide(color: glass.brandOrbitStart, width: 1.5),
            ),
          ),
        ),
        const SizedBox(height: 4),
        ValueListenableBuilder<TextEditingValue>(
          valueListenable: controller,
          builder: (context, value, _) {
            return Align(
              alignment: Alignment.centerRight,
              child: Text(
                '${value.text.length} / $maxLength',
                style: glass.monoStyle(
                  fontSize: 10.5,
                  color: glass.textMuted,
                ),
              ),
            );
          },
        ),
      ],
    );
  }
}

/// Recessed keycap preview well for the shortcut recording dialog
/// (`L02` Panel 05 · Card 5A).
class VibeGlassKeycapWell extends StatelessWidget {
  const VibeGlassKeycapWell({
    super.key,
    required this.keycaps,
    required this.placeholder,
    this.highlighted = false,
  });

  final List<String> keycaps;
  final String placeholder;
  final bool highlighted;

  @override
  Widget build(BuildContext context) {
    final glass = VibeGlassTheme.of(context);
    final recessBg = glass.isDark
        ? const Color.fromRGBO(11, 16, 29, 0.58)
        : const Color.fromRGBO(241, 245, 249, 0.90);
    final borderColor = highlighted
        ? glass.brandOrbitStart
        : (glass.isDark
            ? const Color.fromRGBO(255, 255, 255, 0.14)
            : const Color.fromRGBO(15, 23, 42, 0.10));
    final capBg = glass.isDark
        ? const Color.fromRGBO(38, 49, 74, 0.92)
        : Colors.white;
    final capBorder = glass.isDark
        ? const Color.fromRGBO(255, 255, 255, 0.18)
        : const Color.fromRGBO(15, 23, 42, 0.12);

    return AnimatedContainer(
      duration: const Duration(milliseconds: 140),
      width: double.infinity,
      constraints: const BoxConstraints(minHeight: 58),
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      decoration: BoxDecoration(
        color: recessBg,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(
          color: borderColor,
          width: highlighted ? 1.5 : 1.0,
        ),
      ),
      alignment: Alignment.center,
      child: keycaps.isEmpty
          ? Text(
              placeholder,
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: 12.5,
                color: glass.textMuted,
              ),
            )
          : Wrap(
              alignment: WrapAlignment.center,
              crossAxisAlignment: WrapCrossAlignment.center,
              spacing: 8,
              runSpacing: 8,
              children: [
                for (var i = 0; i < keycaps.length; i++) ...[
                  if (i > 0)
                    Text(
                      '+',
                      style: glass.monoStyle(
                        fontSize: 12,
                        color: glass.textMuted,
                      ),
                    ),
                  Container(
                    constraints: const BoxConstraints(minWidth: 34, minHeight: 32),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 5,
                    ),
                    decoration: BoxDecoration(
                      color: capBg,
                      borderRadius: BorderRadius.circular(9),
                      border: Border.all(color: capBorder, width: 1),
                      boxShadow: [
                        BoxShadow(
                          color: glass.isDark
                              ? const Color.fromRGBO(2, 6, 23, 0.40)
                              : const Color.fromRGBO(15, 23, 42, 0.08),
                          blurRadius: 6,
                          offset: const Offset(0, 2),
                        ),
                      ],
                    ),
                    alignment: Alignment.center,
                    child: Text(
                      keycaps[i],
                      style: glass.monoStyle(
                        fontSize: 13.5,
                        fontWeight: FontWeight.w700,
                        color: glass.textPrimary,
                      ),
                    ),
                  ),
                ],
              ],
            ),
    );
  }
}

/// Computes the initial basename selection range for renaming a file or folder.
///
/// For non-directory files with an extension (e.g. `docker-compose.yml`), selects
/// only the basename before the final dot so users do not accidentally clobber
/// the extension. Dotfiles (e.g. `.env`) and directories select the full name.
TextSelection computeVibeRenameSelection(
  String name, {
  required bool isDirectory,
}) {
  if (name.isEmpty) {
    return const TextSelection.collapsed(offset: 0);
  }
  if (!isDirectory) {
    final lastDot = name.lastIndexOf('.');
    if (lastDot > 0) {
      return TextSelection(baseOffset: 0, extentOffset: lastDot);
    }
  }
  return TextSelection(baseOffset: 0, extentOffset: name.length);
}

/// File/folder name input modal (`L03` Panel 01 · Cards `1A` & `1B`) used for
/// Create Folder and Rename actions with inline coral error validation.
class VibeGlassFileNameDialog extends StatefulWidget {
  const VibeGlassFileNameDialog({
    super.key,
    required this.icon,
    required this.title,
    this.subtitle,
    this.initialText = '',
    this.selectBasename = false,
    this.isDirectory = false,
    required this.hintText,
    this.helperText,
    required this.cancelLabel,
    required this.confirmLabel,
    required this.validator,
    required this.onConfirmed,
    required this.onCancel,
  });

  final IconData icon;
  final String title;
  final String? subtitle;
  final String initialText;
  final bool selectBasename;
  final bool isDirectory;
  final String hintText;
  final String? helperText;
  final String cancelLabel;
  final String confirmLabel;
  final String? Function(String value) validator;
  final Future<void> Function(String value) onConfirmed;
  final VoidCallback onCancel;

  @override
  State<VibeGlassFileNameDialog> createState() =>
      _VibeGlassFileNameDialogState();
}

class _VibeGlassFileNameDialogState extends State<VibeGlassFileNameDialog> {
  late final TextEditingController _controller;
  late final FocusNode _focusNode;
  String? _errorText;
  bool _submitting = false;

  @override
  void initState() {
    super.initState();
    _controller = TextEditingController(text: widget.initialText);
    if (widget.selectBasename && widget.initialText.isNotEmpty) {
      _controller.selection = computeVibeRenameSelection(
        widget.initialText,
        isDirectory: widget.isDirectory,
      );
    }
    _focusNode = FocusNode(debugLabel: 'VibeGlassFileNameInput');
    _controller.addListener(_onTextChanged);
  }

  @override
  void dispose() {
    _controller.removeListener(_onTextChanged);
    _controller.dispose();
    _focusNode.dispose();
    super.dispose();
  }

  void _onTextChanged() {
    if (_errorText != null && mounted) {
      setState(() => _errorText = null);
    }
  }

  Future<void> _submit() async {
    if (_submitting) return;
    final raw = _controller.text;
    final error = widget.validator(raw);
    if (error != null) {
      if (mounted) {
        setState(() => _errorText = error);
      }
      return;
    }
    _submitting = true;
    try {
      await widget.onConfirmed(raw);
    } finally {
      _submitting = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    final glass = VibeGlassTheme.of(context);
    final hasError = _errorText != null && _errorText!.isNotEmpty;
    final inputFill = glass.isDark
        ? const Color.fromRGBO(15, 23, 42, 0.62)
        : const Color.fromRGBO(255, 255, 255, 0.92);
    final defaultBorder = glass.isDark
        ? const Color.fromRGBO(255, 255, 255, 0.16)
        : const Color.fromRGBO(15, 23, 42, 0.12);

    OutlineInputBorder makeBorder(Color color, {double width = 1.0}) {
      return OutlineInputBorder(
        borderRadius: BorderRadius.circular(10),
        borderSide: BorderSide(color: color, width: width),
      );
    }

    return VibeGlassDialogShell(
      contentBoxConstraints: const BoxConstraints(maxWidth: 380),
      onCancel: widget.onCancel,
      onSubmit: _submit,
      title: VibeGlassDialogHeader(
        icon: widget.icon,
        title: widget.title,
        subtitle: widget.subtitle,
        tone: VibeGlassBadgeTone.indigo,
      ),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          TextField(
            controller: _controller,
            focusNode: _focusNode,
            autofocus: true,
            style: glass.monoStyle(
              fontSize: 12.5,
              color: glass.textPrimary,
              fontWeight: FontWeight.w500,
            ),
            decoration: InputDecoration(
              hintText: widget.hintText,
              filled: true,
              fillColor: inputFill,
              isDense: true,
              contentPadding: const EdgeInsets.symmetric(
                horizontal: 11,
                vertical: 10,
              ),
              suffixIcon: hasError
                  ? Padding(
                      padding: const EdgeInsets.only(right: 8),
                      child: Icon(
                        Icons.error_outline_rounded,
                        size: 16,
                        color: glass.coral,
                      ),
                    )
                  : null,
              suffixIconConstraints: const BoxConstraints(
                minWidth: 28,
                minHeight: 28,
              ),
              border: makeBorder(hasError ? glass.coral : defaultBorder,
                  width: hasError ? 1.5 : 1.0),
              enabledBorder: makeBorder(hasError ? glass.coral : defaultBorder,
                  width: hasError ? 1.5 : 1.0),
              focusedBorder: makeBorder(
                hasError ? glass.coral : glass.brandOrbitStart,
                width: 1.5,
              ),
            ),
          ),
          if (hasError) ...[
            const SizedBox(height: 8),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
              decoration: BoxDecoration(
                color: glass.coralSoft,
                borderRadius: BorderRadius.circular(8),
              ),
              child: Text(
                _errorText!,
                style: TextStyle(
                  fontSize: 11.5,
                  fontWeight: FontWeight.w500,
                  color: glass.coral,
                  height: 1.35,
                ),
              ),
            ),
          ],
          if (widget.helperText != null && widget.helperText!.isNotEmpty) ...[
            const SizedBox(height: 8),
            Text(
              widget.helperText!,
              style: TextStyle(
                fontSize: 11,
                color: glass.textMuted,
                height: 1.35,
              ),
            ),
          ],
        ],
      ),
      actions: [
        VibeGlassDialogButton(
          label: widget.cancelLabel,
          variant: VibeGlassButtonVariant.secondary,
          onPressed: widget.onCancel,
        ),
        VibeGlassDialogButton(
          label: widget.confirmLabel,
          variant: VibeGlassButtonVariant.primary,
          onPressed: _submit,
        ),
      ],
    );
  }
}

/// Irreversible file/directory deletion confirmation modal (`L03` Panel 01 · Card `1C`).
class VibeGlassFileRemoveDialog extends StatelessWidget {
  const VibeGlassFileRemoveDialog({
    super.key,
    required this.title,
    required this.subtitle,
    required this.content,
    required this.irreversibleWarning,
    required this.showCheckbox,
    required this.checkboxLabel,
    required this.checkboxValue,
    required this.onCheckboxChanged,
    required this.cancelLabel,
    required this.confirmLabel,
    required this.onCancel,
    required this.onConfirm,
  });

  final String title;
  final String subtitle;
  final String content;
  final String irreversibleWarning;
  final bool showCheckbox;
  final String checkboxLabel;
  final bool checkboxValue;
  final ValueChanged<bool> onCheckboxChanged;
  final String cancelLabel;
  final String confirmLabel;
  final VoidCallback onCancel;
  final VoidCallback onConfirm;

  @override
  Widget build(BuildContext context) {
    final glass = VibeGlassTheme.of(context);
    final trimmed = content.trim();
    final splitIdx = trimmed.indexOf('\n\n');
    final String? promptLine =
        splitIdx > 0 ? trimmed.substring(0, splitIdx).trim() : null;
    final String targetPath =
        splitIdx > 0 ? trimmed.substring(splitIdx + 2).trim() : trimmed;
    final monoPillBg = glass.isDark
        ? const Color.fromRGBO(11, 18, 34, 0.62)
        : const Color.fromRGBO(241, 245, 249, 0.85);

    return VibeGlassDialogShell(
      contentBoxConstraints: const BoxConstraints(maxWidth: 400),
      onCancel: onCancel,
      onSubmit: onConfirm,
      title: VibeGlassDialogHeader(
        icon: Icons.delete_outline_rounded,
        title: title,
        subtitle: subtitle,
        tone: VibeGlassBadgeTone.coral,
      ),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (promptLine != null && promptLine.isNotEmpty) ...[
            Text(
              promptLine,
              style: TextStyle(
                fontSize: 12,
                color: glass.textSecondary,
                height: 1.4,
              ),
            ),
            const SizedBox(height: 8),
          ],
          if (targetPath.isNotEmpty)
            Container(
              width: double.infinity,
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
              decoration: BoxDecoration(
                color: monoPillBg,
                borderRadius: BorderRadius.circular(9),
              ),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Padding(
                    padding: const EdgeInsets.only(top: 1),
                    child: Icon(
                      Icons.folder_outlined,
                      size: 14,
                      color: glass.brandOrbitStart,
                    ),
                  ),
                  const SizedBox(width: 7),
                  Expanded(
                    child: Text(
                      targetPath,
                      maxLines: 3,
                      overflow: TextOverflow.ellipsis,
                      style: glass.monoStyle(
                        fontSize: 11.5,
                        color: glass.textPrimary,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          const SizedBox(height: 10),
          Container(
            width: double.infinity,
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
            decoration: BoxDecoration(
              color: glass.coralSoft,
              borderRadius: BorderRadius.circular(9),
              border: Border.all(
                color: glass.coral.withAlpha(glass.isDark ? 68 : 60),
                width: 1,
              ),
            ),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                Icon(Icons.warning_amber_rounded, size: 15, color: glass.coral),
                const SizedBox(width: 7),
                Expanded(
                  child: Text(
                    irreversibleWarning,
                    style: TextStyle(
                      fontSize: 11.5,
                      fontWeight: FontWeight.w600,
                      color: glass.coral,
                      height: 1.35,
                    ),
                  ),
                ),
              ],
            ),
          ),
          if (showCheckbox) ...[
            const SizedBox(height: 10),
            VibeGlassCheckboxRow(
              label: checkboxLabel,
              value: checkboxValue,
              onChanged: onCheckboxChanged,
            ),
          ],
        ],
      ),
      actions: [
        VibeGlassDialogButton(
          label: cancelLabel,
          variant: VibeGlassButtonVariant.secondary,
          onPressed: onCancel,
        ),
        VibeGlassDialogButton(
          label: confirmLabel,
          variant: VibeGlassButtonVariant.danger,
          onPressed: onConfirm,
        ),
      ],
    );
  }
}

/// File transfer conflict overwrite modal (`L03` Panel 01 · Card `1D`) with
/// three-tier action hierarchy (`Cancel` ghost · `Skip` secondary · `Overwrite` primary).
class VibeGlassFileOverwriteDialog extends StatelessWidget {
  const VibeGlassFileOverwriteDialog({
    super.key,
    required this.title,
    required this.subtitle,
    required this.filePath,
    required this.isIdentical,
    required this.identicalTip,
    required this.showCheckbox,
    required this.checkboxLabel,
    required this.checkboxValue,
    required this.onCheckboxChanged,
    required this.cancelLabel,
    required this.skipLabel,
    required this.overwriteLabel,
    required this.onCancel,
    required this.onSkip,
    required this.onOverwrite,
  });

  final String title;
  final String subtitle;
  final String filePath;
  final bool isIdentical;
  final String identicalTip;
  final bool showCheckbox;
  final String checkboxLabel;
  final bool checkboxValue;
  final ValueChanged<bool> onCheckboxChanged;
  final String cancelLabel;
  final String skipLabel;
  final String overwriteLabel;
  final VoidCallback onCancel;
  final VoidCallback onSkip;
  final VoidCallback onOverwrite;

  @override
  Widget build(BuildContext context) {
    final glass = VibeGlassTheme.of(context);
    final monoPillBg = glass.isDark
        ? const Color.fromRGBO(11, 18, 34, 0.62)
        : const Color.fromRGBO(241, 245, 249, 0.85);

    return VibeGlassDialogShell(
      contentBoxConstraints: const BoxConstraints(maxWidth: 400),
      onCancel: onCancel,
      onSubmit: onOverwrite,
      title: VibeGlassDialogHeader(
        icon: Icons.warning_amber_rounded,
        title: title,
        subtitle: subtitle,
        tone: VibeGlassBadgeTone.amber,
      ),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            width: double.infinity,
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
            decoration: BoxDecoration(
              color: monoPillBg,
              borderRadius: BorderRadius.circular(9),
            ),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Padding(
                  padding: const EdgeInsets.only(top: 1),
                  child: Icon(
                    Icons.description_outlined,
                    size: 14,
                    color: glass.amber,
                  ),
                ),
                const SizedBox(width: 7),
                Expanded(
                  child: Text(
                    filePath,
                    maxLines: 3,
                    overflow: TextOverflow.ellipsis,
                    style: glass.monoStyle(
                      fontSize: 11.5,
                      color: glass.textPrimary,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                ),
              ],
            ),
          ),
          if (isIdentical) ...[
            const SizedBox(height: 10),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
              decoration: BoxDecoration(
                color: glass.amberSoft,
                borderRadius: BorderRadius.circular(9),
                border: Border.all(
                  color: glass.amber.withAlpha(glass.isDark ? 68 : 60),
                  width: 1,
                ),
              ),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.center,
                children: [
                  Icon(Icons.info_outline_rounded, size: 15, color: glass.amber),
                  const SizedBox(width: 7),
                  Expanded(
                    child: Text(
                      identicalTip,
                      style: TextStyle(
                        fontSize: 11.5,
                        fontWeight: FontWeight.w500,
                        color: glass.amber,
                        height: 1.35,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
          if (showCheckbox) ...[
            const SizedBox(height: 10),
            VibeGlassCheckboxRow(
              label: checkboxLabel,
              value: checkboxValue,
              onChanged: onCheckboxChanged,
            ),
          ],
        ],
      ),
      actions: [
        VibeGlassDialogButton(
          label: cancelLabel,
          variant: VibeGlassButtonVariant.ghost,
          onPressed: onCancel,
        ),
        VibeGlassDialogButton(
          label: skipLabel,
          variant: VibeGlassButtonVariant.secondary,
          onPressed: onSkip,
        ),
        VibeGlassDialogButton(
          label: overwriteLabel,
          variant: VibeGlassButtonVariant.primary,
          onPressed: onOverwrite,
        ),
      ],
    );
  }
}

