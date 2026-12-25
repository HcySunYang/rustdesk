import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_hbb/common/vibe_auth_service.dart';
import 'package:flutter_hbb/common/vibe_glass/vibe_glass_dialogs.dart';
import 'package:flutter_hbb/common/vibe_glass/vibe_glass_theme.dart';
import 'package:flutter_hbb/common/vibe_l10n/vibe_l10n.dart';

/// Masks a 16-character access pass code for UI confirmation display
/// (`A7K9-••••-••••-Q5W6`) so the full plaintext pass code is never echoed.
String maskAccessPassCodeForUi(String raw) {
  final clean = normalizeAccessPassCode(raw);
  if (clean.length != 16) return '••••-••••-••••-••••';
  return '${clean.substring(0, 4)}-••••-••••-${clean.substring(12, 16)}';
}

/// Presents the iOS / iPadOS VIP access pass activation confirmation dialog
/// (`P01b` Light & Dark, zero `BackdropFilter`).
///
/// Supports both Deep Link prefilled activation (`pendingCode != null`) and
/// manual code / share-text paste entry (`pendingCode == null`).
Future<VibeLoginResult?> showVibeIosPassActivateDialog(
  BuildContext context, {
  required VibeAuthService authService,
  String? pendingCode,
  required bool isAuthenticated,
  String currentUserName = '',
}) {
  final isDark = Theme.of(context).brightness == Brightness.dark;
  return showGeneralDialog<VibeLoginResult?>(
    context: context,
    barrierDismissible: true,
    barrierLabel: context.vibeL10n.passDialogTitle,
    barrierColor: Colors.black.withAlpha(isDark ? 150 : 80),
    transitionDuration: const Duration(milliseconds: 160),
    pageBuilder: (ctx, animation, secondaryAnimation) =>
        VibeIosPassActivateDialog(
      authService: authService,
      pendingCode: pendingCode,
      isAuthenticated: isAuthenticated,
      currentUserName: currentUserName,
    ),
    transitionBuilder: (ctx, animation, secondaryAnimation, child) {
      final curved =
          CurvedAnimation(parent: animation, curve: Curves.easeOutCubic);
      return FadeTransition(
        opacity: curved,
        child: ScaleTransition(
          scale: Tween<double>(begin: 0.96, end: 1.0).animate(curved),
          child: child,
        ),
      );
    },
  );
}

class VibeIosPassActivateDialog extends StatefulWidget {
  const VibeIosPassActivateDialog({
    super.key,
    required this.authService,
    this.pendingCode,
    required this.isAuthenticated,
    this.currentUserName = '',
  });

  final VibeAuthService authService;
  final String? pendingCode;
  final bool isAuthenticated;
  final String currentUserName;

  @override
  State<VibeIosPassActivateDialog> createState() =>
      _VibeIosPassActivateDialogState();
}

class _VibeIosPassActivateDialogState extends State<VibeIosPassActivateDialog> {
  final TextEditingController _inputController = TextEditingController();
  bool _busy = false;
  String Function(VibeStrings l10n)? _errorBuilder;

  bool get _hasPrefilledCode =>
      widget.pendingCode != null &&
      extractPassCodeFromInput(widget.pendingCode!).isNotEmpty;

  String get _effectiveCode {
    if (_hasPrefilledCode) {
      return extractPassCodeFromInput(widget.pendingCode!);
    }
    return extractPassCodeFromInput(_inputController.text);
  }

  @override
  void dispose() {
    _inputController.dispose();
    super.dispose();
  }

  Future<void> _pasteFromClipboard() async {
    try {
      final data = await Clipboard.getData(Clipboard.kTextPlain);
      final text = data?.text?.trim() ?? '';
      if (!mounted || text.isEmpty) return;
      _inputController.text = text;
      _inputController.selection = TextSelection.collapsed(offset: text.length);
      setState(() => _errorBuilder = null);
    } catch (_) {}
  }

  Future<void> _confirm() async {
    if (_busy) return;
    final code = _effectiveCode;
    if (code.isEmpty) {
      setState(() => _errorBuilder = (s) => s.authPassErrIncomplete);
      return;
    }
    setState(() {
      _busy = true;
      _errorBuilder = null;
    });
    try {
      final result = await widget.authService.loginWithPass(code: code);
      if (!mounted) return;
      Navigator.of(context).pop(result);
    } on VibeAuthException catch (e) {
      if (!mounted) return;
      setState(() => _errorBuilder = (s) => e.localizedMessage(s));
    } catch (_) {
      if (!mounted) return;
      setState(() => _errorBuilder = (s) => s.authErrGeneric);
    } finally {
      if (mounted) {
        setState(() => _busy = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final glass = VibeGlassTheme.of(context);
    final l10n = context.vibeL10n;
    final errorText = _errorBuilder?.call(l10n);
    final currentName = widget.currentUserName.trim().isNotEmpty
        ? widget.currentUserName.trim()
        : l10n.workbenchDefaultUserName;
    final detectedCode = _effectiveCode;
    final slotBg = glass.isDark
        ? const Color.fromRGBO(14, 19, 32, 0.60)
        : const Color.fromRGBO(243, 246, 252, 0.90);

    return VibeGlassDialogShell(
      key: const ValueKey('vibe-ios-pass-dialog'),
      contentBoxConstraints: const BoxConstraints(maxWidth: 400),
      onCancel: _busy ? null : () => Navigator.of(context).pop(null),
      onSubmit: _busy ? null : _confirm,
      title: Row(
        children: [
          Container(
            width: 36,
            height: 36,
            decoration: BoxDecoration(
              color: widget.isAuthenticated ? glass.amberSoft : glass.brandSoft,
              borderRadius: BorderRadius.circular(11),
            ),
            alignment: Alignment.center,
            child: Icon(
              widget.isAuthenticated
                  ? Icons.warning_amber_rounded
                  : Icons.vpn_key_rounded,
              size: 19,
              color: widget.isAuthenticated
                  ? glass.amber
                  : glass.brandOrbitStart,
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              l10n.passDialogTitle,
              style: TextStyle(
                fontSize: 16,
                fontWeight: FontWeight.w700,
                color: glass.textPrimary,
              ),
            ),
          ),
        ],
      ),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (widget.isAuthenticated) ...[
            Container(
              key: const ValueKey('vibe-ios-pass-switch-warning'),
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: glass.coralSoft,
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: glass.coral.withAlpha(95)),
              ),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Icon(
                    Icons.warning_amber_rounded,
                    size: 18,
                    color: glass.coral,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      l10n.passDialogSwitchWarning(currentName),
                      style: TextStyle(
                        fontSize: 12.5,
                        height: 1.45,
                        fontWeight: FontWeight.w600,
                        color: glass.coral,
                      ),
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 12),
          ],
          if (_hasPrefilledCode) ...[
            Container(
              key: const ValueKey('vibe-ios-pass-masked-pill'),
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
              decoration: BoxDecoration(
                color: glass.brandSoft,
                borderRadius: BorderRadius.circular(12),
                border: Border.all(
                  color: glass.brandOrbitStart.withAlpha(75),
                ),
              ),
              child: Row(
                children: [
                  Icon(
                    Icons.link_rounded,
                    size: 16,
                    color: glass.brandOrbitStart,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      l10n.iosPassDialogCodeMaskedLabel(
                        maskAccessPassCodeForUi(widget.pendingCode!),
                      ),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: glass.monoStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                        color: glass.brandOrbitStart,
                      ),
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 10),
          ] else ...[
            Container(
              padding: const EdgeInsets.fromLTRB(12, 8, 6, 8),
              decoration: BoxDecoration(
                color: slotBg,
                borderRadius: BorderRadius.circular(14),
                border: Border.all(
                  color: errorText != null
                      ? glass.coral
                      : glass.glassBorderOuter,
                ),
              ),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.center,
                children: [
                  Expanded(
                    child: TextField(
                      key: const ValueKey('vibe-ios-pass-input'),
                      controller: _inputController,
                      minLines: 1,
                      maxLines: 3,
                      textInputAction: TextInputAction.done,
                      style: glass.monoStyle(
                        fontSize: 13.5,
                        color: glass.textPrimary,
                        fontWeight: FontWeight.w600,
                      ),
                      decoration: InputDecoration(
                        isDense: true,
                        filled: false,
                        border: InputBorder.none,
                        enabledBorder: InputBorder.none,
                        focusedBorder: InputBorder.none,
                        contentPadding: const EdgeInsets.symmetric(vertical: 6),
                        hintText: l10n.authPassInputHint,
                        hintStyle: TextStyle(
                          fontSize: 12.5,
                          color: glass.textMuted,
                        ),
                      ),
                      onChanged: (_) => setState(() {
                        if (_errorBuilder != null) _errorBuilder = null;
                      }),
                      onSubmitted: (_) => _confirm(),
                    ),
                  ),
                  SizedBox(
                    height: 44,
                    child: TextButton(
                      key: const ValueKey('vibe-ios-pass-paste-btn'),
                      onPressed: _busy ? null : _pasteFromClipboard,
                      child: Text(
                        l10n.iosPassDialogPasteBtn,
                        style: TextStyle(
                          fontSize: 12.5,
                          fontWeight: FontWeight.w600,
                          color: glass.brandOrbitStart,
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
            if (detectedCode.isNotEmpty) ...[
              const SizedBox(height: 8),
              Container(
                key: const ValueKey('vibe-ios-pass-detected-preview'),
                padding:
                    const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
                decoration: BoxDecoration(
                  color: glass.mintSoft,
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: glass.mint.withAlpha(85)),
                ),
                child: Row(
                  children: [
                    Icon(
                      Icons.check_circle_outline_rounded,
                      size: 15,
                      color: glass.mint,
                    ),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(
                        l10n.authPassDetectedPrefix(
                          formatAccessPassCode(detectedCode),
                        ),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: glass.monoStyle(
                          fontSize: 12,
                          color: glass.mint,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ],
            const SizedBox(height: 10),
          ],
          Text(
            l10n.passDialogUnauthDesc,
            style: TextStyle(
              fontSize: 13,
              height: 1.5,
              color: glass.textSecondary,
            ),
          ),
          if (errorText != null) ...[
            const SizedBox(height: 10),
            Container(
              key: const ValueKey('vibe-ios-pass-error'),
              padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 8),
              decoration: BoxDecoration(
                color: glass.coralSoft,
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: glass.coral.withAlpha(85)),
              ),
              child: Text(
                errorText,
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w500,
                  color: glass.coral,
                ),
              ),
            ),
          ],
        ],
      ),
      actions: [
        VibeGlassDialogButton(
          key: const ValueKey('vibe-ios-pass-cancel-btn'),
          label: widget.isAuthenticated
              ? l10n.passDialogKeepCurrentBtn
              : l10n.commonCancel,
          variant: VibeGlassButtonVariant.secondary,
          minHeight: 44,
          onPressed: _busy ? null : () => Navigator.of(context).pop(null),
        ),
        VibeGlassDialogButton(
          key: const ValueKey('vibe-ios-pass-confirm-btn'),
          label: _busy
              ? l10n.passDialogActivatingBtn
              : (widget.isAuthenticated
                  ? l10n.passDialogSwitchActivateBtn
                  : l10n.passDialogActivateBtn),
          variant: widget.isAuthenticated
              ? VibeGlassButtonVariant.danger
              : VibeGlassButtonVariant.primary,
          minHeight: 44,
          onPressed: _busy ? null : _confirm,
        ),
      ],
    );
  }
}
