import 'dart:io';
import 'dart:ui';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_hbb/common.dart';
import 'package:flutter_hbb/common/vibe_glass/vibe_glass_theme.dart';
import 'package:flutter_hbb/common/vibe_glass/vibe_glass_widgets.dart';
import 'package:flutter_hbb/common/vibe_l10n/vibe_l10n.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

const String kVibeContactQrAssetPath = 'assets/wechat_contact_qr.jpg';
const String kVibeContactQrDefaultFileName = 'VibeRemote-WeChat-QR.jpg';

enum VibeContactContext {
  general,
  invite,
}

typedef VibeQrBytesSaver = Future<String?> Function(
  Uint8List bytes,
  String suggestedFileName,
);

/// Presents the Liquid Glass Contact Us modal (`C01` Light / `C02` Dark /
/// `C03` Invite acquisition).
Future<void> showVibeContactModal(
  BuildContext context, {
  VibeContactContext contextMode = VibeContactContext.general,
  VibeQrBytesSaver? onSaveQrBytes,
  ValueChanged<String>? onNotice,
}) {
  final isDark = Theme.of(context).brightness == Brightness.dark;
  final l10n = context.vibeL10n;
  return showGeneralDialog<void>(
    context: context,
    barrierDismissible: true,
    barrierLabel: l10n.contactBarrierLabel,
    barrierColor: Colors.black.withAlpha(isDark ? 145 : 75),
    transitionDuration: const Duration(milliseconds: 180),
    pageBuilder: (ctx, animation, secondaryAnimation) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(20),
          child: VibeContactModal(
            contextMode: contextMode,
            onSaveQrBytes: onSaveQrBytes,
            onNotice: onNotice,
          ),
        ),
      );
    },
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

class VibeContactModal extends StatefulWidget {
  const VibeContactModal({
    super.key,
    this.contextMode = VibeContactContext.general,
    this.onSaveQrBytes,
    this.onNotice,
  });

  final VibeContactContext contextMode;
  final VibeQrBytesSaver? onSaveQrBytes;
  final ValueChanged<String>? onNotice;

  static const Key modalKey = ValueKey('vibe-contact-modal');
  static const Key closeButtonKey = ValueKey('vibe-contact-close-button');
  static const Key saveButtonKey = ValueKey('vibe-contact-save-qr-button');
  static const Key primaryCloseButtonKey =
      ValueKey('vibe-contact-primary-close-button');
  static const Key qrImageKey = ValueKey('vibe-contact-qr-image');
  static const Key inlineFeedbackKey = ValueKey('vibe-contact-inline-feedback');

  @override
  State<VibeContactModal> createState() => _VibeContactModalState();
}

enum _ContactFeedbackKind {
  saved,
  saveFailed,
}

class _VibeContactModalState extends State<VibeContactModal> {
  bool _saving = false;
  _ContactFeedbackKind? _inlineFeedbackKind;

  bool get _isInvite => widget.contextMode == VibeContactContext.invite;

  void _notify(String message) {
    if (widget.onNotice != null) {
      widget.onNotice!(message);
      return;
    }
    try {
      showToast(message);
    } catch (_) {}
  }

  Future<String?> _defaultSaveQrBytes(
    Uint8List bytes,
    String suggestedFileName,
  ) async {
    String? targetPath;
    try {
      targetPath = await FilePicker.platform.saveFile(
        dialogTitle: VibeL10n.current.contactSaveQrDialogTitle,
        fileName: suggestedFileName,
        type: FileType.custom,
        allowedExtensions: const ['jpg', 'jpeg'],
      );
    } catch (_) {
      final dir = await getDownloadsDirectory() ??
          await getApplicationDocumentsDirectory();
      targetPath = p.join(dir.path, suggestedFileName);
    }

    if (targetPath == null || targetPath.trim().isEmpty) {
      return null;
    }

    var normalized = targetPath.trim();
    if (!normalized.toLowerCase().endsWith('.jpg') &&
        !normalized.toLowerCase().endsWith('.jpeg')) {
      normalized = '$normalized.jpg';
    }
    final file = File(normalized);
    await file.writeAsBytes(bytes, flush: true);
    return file.path;
  }

  Future<void> _handleSaveQr() async {
    if (_saving) return;
    setState(() {
      _saving = true;
      _inlineFeedbackKind = null;
    });
    try {
      final data = await rootBundle.load(kVibeContactQrAssetPath);
      final bytes = data.buffer.asUint8List(
        data.offsetInBytes,
        data.lengthInBytes,
      );
      final saver = widget.onSaveQrBytes ?? _defaultSaveQrBytes;
      final savedPath = await saver(bytes, kVibeContactQrDefaultFileName);
      if (!mounted) return;
      if (savedPath != null && savedPath.isNotEmpty) {
        final msg = context.vibeL10n.contactQrSavedNotice;
        setState(() {
          _inlineFeedbackKind = _ContactFeedbackKind.saved;
        });
        _notify(msg);
      }
    } catch (e) {
      debugPrint('Failed to save contact QR image: $e');
      if (!mounted) return;
      final errMsg = context.vibeL10n.contactQrSaveFailedNotice;
      setState(() {
        _inlineFeedbackKind = _ContactFeedbackKind.saveFailed;
      });
      _notify(errMsg);
    } finally {
      if (mounted) {
        setState(() => _saving = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final glass = VibeGlassTheme.of(context);
    final l10n = context.vibeL10n;
    final inlineFeedback = switch (_inlineFeedbackKind) {
      _ContactFeedbackKind.saved => l10n.contactQrSavedNotice,
      _ContactFeedbackKind.saveFailed => l10n.contactQrSaveFailedNotice,
      null => null,
    };
    final inlineFeedbackIsError =
        _inlineFeedbackKind == _ContactFeedbackKind.saveFailed;
    final surfaceColor = glass.isDark
        ? const Color.fromRGBO(22, 30, 48, 0.94)
        : const Color.fromRGBO(255, 255, 255, 0.94);

    return Material(
      type: MaterialType.transparency,
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxWidth: 436,
          maxHeight: MediaQuery.of(context).size.height - 40,
        ),
        child: SizedBox(
          key: VibeContactModal.modalKey,
          width: 432,
          child: DecoratedBox(
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(28),
              border: Border.all(color: glass.glassBorderOuter, width: 1),
              boxShadow: [
                BoxShadow(
                  color: glass.isDark
                      ? const Color.fromRGBO(2, 6, 23, 0.56)
                      : const Color.fromRGBO(15, 23, 42, 0.16),
                  blurRadius: 40,
                  offset: const Offset(0, 18),
                ),
              ],
            ),
            child: ClipRRect(
              borderRadius: BorderRadius.circular(27.5),
              child: BackdropFilter(
                filter: ImageFilter.blur(sigmaX: 18, sigmaY: 18),
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    color: surfaceColor,
                    borderRadius: BorderRadius.circular(27.5),
                    border:
                        Border.all(color: glass.glassBorderInner, width: 1),
                  ),
                  child: SingleChildScrollView(
                    padding: const EdgeInsets.fromLTRB(30, 24, 30, 24),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        // Top bar: centered logo + right close button
                        Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                          children: [
                            const SizedBox(width: 28, height: 28),
                            Container(
                              width: 50,
                              height: 50,
                              decoration: BoxDecoration(
                                color: glass.isDark
                                    ? const Color.fromRGBO(255, 255, 255, 0.08)
                                    : Colors.white,
                                borderRadius: BorderRadius.circular(15),
                                border: Border.all(
                                  color: glass.glassBorderOuter,
                                  width: 1,
                                ),
                                boxShadow: [
                                  BoxShadow(
                                    color: glass.glassShadow,
                                    blurRadius: 12,
                                    offset: const Offset(0, 4),
                                  ),
                                ],
                              ),
                              alignment: Alignment.center,
                              child: const VibeBotBadge(size: 32),
                            ),
                            InkWell(
                              key: VibeContactModal.closeButtonKey,
                              borderRadius: BorderRadius.circular(999),
                              onTap: () => Navigator.of(context).pop(),
                              child: Container(
                                width: 28,
                                height: 28,
                                decoration: BoxDecoration(
                                  color: glass.isDark
                                      ? const Color.fromRGBO(
                                          255, 255, 255, 0.08)
                                      : const Color.fromRGBO(15, 23, 42, 0.05),
                                  shape: BoxShape.circle,
                                ),
                                alignment: Alignment.center,
                                child: Icon(
                                  Icons.close_rounded,
                                  size: 16,
                                  color: glass.textSecondary,
                                ),
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 12),

                        // Heading & subtitle
                        Text(
                          _isInvite
                              ? l10n.contactInviteTitle
                              : l10n.workbenchContactTitle,
                          textAlign: TextAlign.center,
                          style: TextStyle(
                            fontSize: 21,
                            fontWeight: FontWeight.w700,
                            letterSpacing: -0.3,
                            color: glass.textPrimary,
                          ),
                        ),
                        const SizedBox(height: 5),
                        Text(
                          _isInvite
                              ? l10n.contactInviteSubtitle
                              : l10n.contactGeneralSubtitle,
                          textAlign: TextAlign.center,
                          style: TextStyle(
                            fontSize: 12.5,
                            color: glass.textSecondary,
                          ),
                        ),
                        const SizedBox(height: 12),

                        // Purpose chips
                        Wrap(
                          alignment: WrapAlignment.center,
                          spacing: 8,
                          runSpacing: 6,
                          children: [
                            _PurposeChip(
                              label: l10n.contactChipInvite,
                              dotColor: glass.brandOrbitStart,
                              textColor: glass.brandOrbitStart,
                              backgroundColor: glass.brandSoft,
                            ),
                            _PurposeChip(
                              label: l10n.contactChipBusiness,
                              dotColor: glass.mint,
                              textColor: glass.mint,
                              backgroundColor: glass.mintSoft,
                            ),
                          ],
                        ),
                        const SizedBox(height: 14),

                        // Always pure-white quiet-zone QR card so scanning works in Dark mode too
                        Center(
                          child: Container(
                            padding: const EdgeInsets.all(10),
                            decoration: BoxDecoration(
                              color: Colors.white,
                              borderRadius: BorderRadius.circular(20),
                              border: Border.all(
                                color: const Color(0xFFE2E8F0),
                                width: 1,
                              ),
                              boxShadow: const [
                                BoxShadow(
                                  color: Color.fromRGBO(15, 23, 42, 0.08),
                                  blurRadius: 24,
                                  offset: Offset(0, 8),
                                ),
                              ],
                            ),
                            child: ClipRRect(
                              borderRadius: BorderRadius.circular(12),
                              child: SizedBox(
                                width: 212,
                                height: 270,
                                child: Image.asset(
                                  kVibeContactQrAssetPath,
                                  key: VibeContactModal.qrImageKey,
                                  fit: BoxFit.contain,
                                  semanticLabel: l10n.contactQrSemanticLabel,
                                  errorBuilder: (ctx, err, stack) => Center(
                                    child: Text(
                                      l10n.contactQrLoadFailed,
                                      style: TextStyle(
                                        fontSize: 12,
                                        color: glass.textMuted,
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(height: 12),

                        // Scan hint
                        Row(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            const Icon(
                              Icons.qr_code_scanner_rounded,
                              size: 15,
                              color: Color(0xFF07C160),
                            ),
                            const SizedBox(width: 6),
                            Flexible(
                              child: Text(
                                l10n.contactScanHint,
                                textAlign: TextAlign.center,
                                style: TextStyle(
                                  fontSize: 12,
                                  color: glass.textMuted,
                                ),
                              ),
                            ),
                          ],
                        ),

                        if (inlineFeedback != null) ...[
                          const SizedBox(height: 8),
                          Text(
                            inlineFeedback,
                            key: VibeContactModal.inlineFeedbackKey,
                            textAlign: TextAlign.center,
                            style: TextStyle(
                              fontSize: 11.5,
                              fontWeight: FontWeight.w600,
                              color: inlineFeedbackIsError
                                  ? glass.coral
                                  : glass.mint,
                            ),
                          ),
                        ],
                        const SizedBox(height: 16),

                        // Action buttons
                        Row(
                          children: [
                            Expanded(
                              child: SizedBox(
                                height: 40,
                                child: OutlinedButton.icon(
                                  key: VibeContactModal.saveButtonKey,
                                  onPressed: _saving ? null : _handleSaveQr,
                                  style: OutlinedButton.styleFrom(
                                    foregroundColor: glass.textPrimary,
                                    backgroundColor: glass.isDark
                                        ? const Color(0xFF26324E)
                                        : const Color(0xFFF1F5F9),
                                    side: BorderSide(
                                      color: glass.glassBorderOuter,
                                      width: 1,
                                    ),
                                    shape: RoundedRectangleBorder(
                                      borderRadius: BorderRadius.circular(12),
                                    ),
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 12,
                                    ),
                                  ),
                                  icon: _saving
                                      ? SizedBox(
                                          width: 14,
                                          height: 14,
                                          child: CircularProgressIndicator(
                                            strokeWidth: 1.8,
                                            color: glass.brandOrbitStart,
                                          ),
                                        )
                                      : Icon(
                                          Icons.download_rounded,
                                          size: 15,
                                          color: glass.brandOrbitStart,
                                        ),
                                  label: Text(
                                    _saving
                                        ? l10n.contactSavingQrButton
                                        : l10n.contactSaveQrButton,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: const TextStyle(
                                      fontSize: 13,
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                ),
                              ),
                            ),
                            const SizedBox(width: 10),
                            SizedBox(
                              height: 40,
                              child: DecoratedBox(
                                decoration: BoxDecoration(
                                  gradient: glass.orbitGradient,
                                  borderRadius: BorderRadius.circular(12),
                                ),
                                child: TextButton(
                                  key: VibeContactModal.primaryCloseButtonKey,
                                  onPressed: () => Navigator.of(context).pop(),
                                  style: TextButton.styleFrom(
                                    foregroundColor: glass.isDark
                                        ? const Color(0xFF0F172A)
                                        : Colors.white,
                                    padding: EdgeInsets.symmetric(
                                      horizontal: _isInvite ? 16 : 22,
                                    ),
                                    shape: RoundedRectangleBorder(
                                      borderRadius: BorderRadius.circular(12),
                                    ),
                                  ),
                                  child: Text(
                                    _isInvite
                                        ? l10n.contactBackToInviteButton
                                        : l10n.contactGotItButton,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: const TextStyle(
                                      fontSize: 13,
                                      fontWeight: FontWeight.w700,
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _PurposeChip extends StatelessWidget {
  const _PurposeChip({
    required this.label,
    required this.dotColor,
    required this.textColor,
    required this.backgroundColor,
  });

  final String label;
  final Color dotColor;
  final Color textColor;
  final Color backgroundColor;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 5),
      decoration: BoxDecoration(
        color: backgroundColor,
        borderRadius: BorderRadius.circular(999),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 6,
            height: 6,
            decoration: BoxDecoration(
              color: dotColor,
              shape: BoxShape.circle,
            ),
          ),
          const SizedBox(width: 6),
          Text(
            label,
            style: TextStyle(
              fontSize: 11.5,
              fontWeight: FontWeight.w600,
              color: textColor,
            ),
          ),
        ],
      ),
    );
  }
}
