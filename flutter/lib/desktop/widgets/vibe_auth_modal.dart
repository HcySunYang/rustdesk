import 'dart:async';
import 'dart:io' show Platform;
import 'dart:math' as math;
import 'dart:ui';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_hbb/common.dart';
import 'package:flutter_hbb/common/vibe_auth_service.dart';
import 'package:flutter_hbb/common/vibe_glass/vibe_glass_theme.dart';
import 'package:flutter_hbb/common/vibe_glass/vibe_glass_widgets.dart';
import 'package:flutter_hbb/common/vibe_l10n/vibe_l10n.dart';
import 'package:flutter_hbb/desktop/widgets/vibe_contact_modal.dart';
import 'package:url_launcher/url_launcher.dart';

enum _AuthModalStep {
  phoneEntry,
  passEntry,
  inviteGate,
  otpVerify,
  onboarding,
}

/// Presents the Liquid Glass SMS login & onboarding modal (`U01` / `U02` / `U03`).
///
/// Returns `true` when the user completes authentication, or `false` / `null`
/// if dismissed.
Future<bool?> showVibeAuthModal(
  BuildContext context, {
  VibeAuthService? authService,
  String? defaultDeviceName,
  Future<void> Function(Uri uri)? urlLauncher,
  ValueChanged<String>? onNotice,
}) {
  final service = authService ?? VibeAuthService.instance;
  final isDark = Theme.of(context).brightness == Brightness.dark;
  final l10n = context.vibeL10n;
  return showGeneralDialog<bool>(
    context: context,
    barrierDismissible: true,
    barrierLabel: l10n.authBarrierLabel,
    barrierColor: Colors.black.withAlpha(isDark ? 145 : 75),
    transitionDuration: const Duration(milliseconds: 180),
    pageBuilder: (ctx, animation, secondaryAnimation) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(20),
          child: VibeAuthModal(
            authService: service,
            defaultDeviceName: defaultDeviceName,
            urlLauncher: urlLauncher,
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

class VibeAuthModal extends StatefulWidget {
  const VibeAuthModal({
    super.key,
    required this.authService,
    this.defaultDeviceName,
    this.urlLauncher,
    this.onNotice,
    this.onOpenContactForInvite,
  });

  final VibeAuthService authService;
  final String? defaultDeviceName;
  final Future<void> Function(Uri uri)? urlLauncher;
  final ValueChanged<String>? onNotice;
  final VoidCallback? onOpenContactForInvite;

  @override
  State<VibeAuthModal> createState() => _VibeAuthModalState();
}

class _VibeAuthModalState extends State<VibeAuthModal> {
  final TextEditingController _phoneController = TextEditingController();
  final TextEditingController _inlineCodeController = TextEditingController();
  final TextEditingController _passController = TextEditingController();
  final TextEditingController _inviteController = TextEditingController();
  final TextEditingController _nicknameController = TextEditingController();
  final TextEditingController _deviceNameController = TextEditingController();

  final FocusNode _phoneFocus = FocusNode();
  final FocusNode _inlineCodeFocus = FocusNode();
  final FocusNode _passFocus = FocusNode();
  final FocusNode _inviteFocus = FocusNode();

  final GlobalKey<VibeOtpInputRowState> _otpKey =
      GlobalKey<VibeOtpInputRowState>();

  late final TapGestureRecognizer _termsTap;
  late final TapGestureRecognizer _privacyTap;

  _AuthModalStep _step = _AuthModalStep.phoneEntry;
  VibeAuthConfig _config = const VibeAuthConfig();
  bool _agreed = false;
  bool _busy = false;
  String Function(VibeStrings l10n)? _errorBuilder;
  String _otpValue = '';
  String _maskedPhone = '';
  String? _verifiedInviteCode;

  static const int _maxButtonCooldownSeconds = 120;

  VibeCaptchaChallenge? _pendingCaptcha;
  int _captchaAttempt = 0;
  int _cooldownSeconds = 0;
  String _cooldownPhone = '';
  String Function(VibeStrings l10n)? _pendingQuotaNoticeBuilder;
  Timer? _cooldownTimer;

  @override
  void initState() {
    super.initState();
    _config = widget.authService.authConfig ?? const VibeAuthConfig();
    _termsTap = TapGestureRecognizer()..onTap = () => _openLegalUrl(_config.termsUrl);
    _privacyTap = TapGestureRecognizer()
      ..onTap = () => _openLegalUrl(_config.privacyUrl);
    _phoneController.addListener(_onInputEdited);
    _inlineCodeController.addListener(_onInputEdited);
    _passController.addListener(_onPassInputEdited);
    _inviteController.addListener(_onInputEdited);
    _nicknameController.addListener(_onNicknameEdited);
    _phoneFocus.addListener(_onFocusChanged);
    _inlineCodeFocus.addListener(_onFocusChanged);
    _passFocus.addListener(_onFocusChanged);
    _inviteFocus.addListener(_onFocusChanged);
    _loadConfig();
  }

  @override
  void dispose() {
    _cooldownTimer?.cancel();
    _termsTap.dispose();
    _privacyTap.dispose();
    _phoneController.dispose();
    _inlineCodeController.dispose();
    _passController.dispose();
    _inviteController.dispose();
    _nicknameController.dispose();
    _deviceNameController.dispose();
    _phoneFocus.removeListener(_onFocusChanged);
    _inlineCodeFocus.removeListener(_onFocusChanged);
    _passFocus.removeListener(_onFocusChanged);
    _inviteFocus.removeListener(_onFocusChanged);
    _phoneFocus.dispose();
    _inlineCodeFocus.dispose();
    _passFocus.dispose();
    _inviteFocus.dispose();
    super.dispose();
  }

  void _onFocusChanged() {
    if (mounted) {
      setState(() {});
    }
  }

  void _onPassInputEdited() {
    if (!mounted) return;
    setState(() {
      if (_errorBuilder != null) {
        _errorBuilder = null;
      }
    });
  }

  void _onInputEdited() {
    if (!mounted) return;
    final currentPhone = normalizeChinaPhone(_phoneController.text);
    final phoneChanged =
        _cooldownPhone.isNotEmpty && currentPhone != _cooldownPhone;
    final inviteStale = _verifiedInviteCode != null &&
        _maskedPhone.isNotEmpty &&
        currentPhone.length == 11 &&
        maskChinaPhone(currentPhone) != _maskedPhone;
    if (phoneChanged || inviteStale || _errorBuilder != null) {
      if (phoneChanged) {
        _cooldownTimer?.cancel();
      }
      setState(() {
        if (phoneChanged) {
          _cooldownSeconds = 0;
          _cooldownPhone = '';
          _verifiedInviteCode = null;
        } else if (inviteStale) {
          _verifiedInviteCode = null;
        }
        _errorBuilder = null;
      });
    }
  }

  void _onNicknameEdited() {
    if (mounted && _step == _AuthModalStep.onboarding) {
      setState(() {});
    }
  }

  Future<void> _loadConfig() async {
    final loaded = await widget.authService.loadAuthConfig(force: true);
    if (!mounted) return;
    setState(() {
      _config = loaded;
    });
  }

  Future<void> _openLegalUrl(String rawUrl) async {
    final trimmed = rawUrl.trim();
    if (trimmed.isEmpty) return;
    final uri = Uri.tryParse(trimmed);
    if (uri == null) return;
    if (widget.urlLauncher != null) {
      await widget.urlLauncher!(uri);
    } else {
      await launchUrl(uri, mode: LaunchMode.externalApplication);
    }
  }

  void _emitNotice(String message) {
    if (widget.onNotice != null) {
      widget.onNotice!(message);
    } else {
      showToast(message);
    }
  }

  void _openContactForInvite() {
    if (widget.onOpenContactForInvite != null) {
      widget.onOpenContactForInvite!();
      return;
    }
    showVibeContactModal(
      context,
      contextMode: VibeContactContext.invite,
      onNotice: widget.onNotice,
    );
  }

  void _startCooldown(int seconds, {required String phone}) {
    _cooldownTimer?.cancel();
    final safe = seconds > 0 ? seconds : _config.cooldownSeconds;
    setState(() {
      _cooldownSeconds = safe;
      _cooldownPhone = phone;
    });
    _cooldownTimer = Timer.periodic(const Duration(seconds: 1), (timer) {
      if (!mounted) {
        timer.cancel();
        return;
      }
      if (_cooldownSeconds <= 1) {
        timer.cancel();
        setState(() {
          _cooldownSeconds = 0;
          _cooldownPhone = '';
        });
      } else {
        setState(() => _cooldownSeconds -= 1);
      }
    });
  }

  bool _validatePhoneAndAgreement() {
    final phone = normalizeChinaPhone(_phoneController.text);
    if (!isValidChinaPhone(phone)) {
      setState(() => _errorBuilder = (s) => s.authErrInvalidPhone);
      return false;
    }
    if (!_agreed) {
      setState(() => _errorBuilder = (s) => s.authErrAgreeTerms);
      return false;
    }
    return true;
  }

  Future<void> _requestSms({
    String? inviteCode,
    VibeCaptchaSubmission? captcha,
  }) async {
    if (_busy) return;
    if (!_validatePhoneAndAgreement()) return;

    final phone = normalizeChinaPhone(_phoneController.text);
    final effectiveInvite = inviteCode ?? _verifiedInviteCode;

    setState(() {
      _busy = true;
      _errorBuilder = null;
    });

    try {
      final res = await widget.authService.sendSms(
        phone: phone,
        scene: 'login',
        inviteCode: effectiveInvite,
        captcha: captcha,
      );
      if (!mounted) return;
      _startCooldown(res.cooldownSeconds, phone: phone);
      setState(() {
        _maskedPhone =
            res.maskedPhone.isNotEmpty ? res.maskedPhone : maskChinaPhone(phone);
        _verifiedInviteCode = effectiveInvite;
        _pendingCaptcha = null;
        _otpValue = '';
        _errorBuilder = null;
        _step = _AuthModalStep.otpVerify;
      });
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        _otpKey.currentState?.clear();
        _otpKey.currentState?.focusFirst();
      });
    } on VibeAuthException catch (e) {
      if (!mounted) return;
      if (e.isInviteRequired) {
        setState(() {
          _maskedPhone = maskChinaPhone(phone);
          _pendingCaptcha = null;
          _errorBuilder = null;
          _step = _AuthModalStep.inviteGate;
        });
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) _inviteFocus.requestFocus();
        });
        return;
      }
      if (e.errorCode == 'INVALID_INVITE') {
        setState(() {
          _maskedPhone = maskChinaPhone(phone);
          _verifiedInviteCode = null;
          _pendingCaptcha = null;
          _step = _AuthModalStep.inviteGate;
          _errorBuilder = (s) => e.localizedMessage(s);
        });
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) _inviteFocus.requestFocus();
        });
        return;
      }
      if (e.isCaptchaRequired) {
        await _fetchCaptchaChallenge(
          errorBuilder: captcha != null ? (s) => s.authErrCaptchaFailed : null,
        );
        return;
      }
      if (e.retryAfter != null &&
          e.retryAfter! > 0 &&
          e.retryAfter! <= _maxButtonCooldownSeconds) {
        _startCooldown(e.retryAfter!, phone: phone);
      }
      setState(() {
        if (captcha != null) {
          _pendingCaptcha = null;
        }
        _errorBuilder = (s) => e.localizedMessage(s);
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        if (captcha != null) {
          _pendingCaptcha = null;
        }
        _errorBuilder = (s) => s.authErrGeneric;
      });
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _fetchCaptchaChallenge({
    String Function(VibeStrings l10n)? errorBuilder,
  }) async {
    try {
      final challenge = await widget.authService.createCaptcha();
      if (!mounted) return;
      setState(() {
        _pendingCaptcha = challenge;
        _captchaAttempt += 1;
        _errorBuilder = errorBuilder;
      });
    } on VibeAuthException catch (e) {
      if (!mounted) return;
      setState(() => _errorBuilder = (s) => e.localizedMessage(s));
    }
  }

  Future<void> _handleInviteSubmit() async {
    final code = normalizeInviteCode(_inviteController.text);
    if (code.length < 6) {
      setState(() => _errorBuilder = (s) => s.authErrInviteIncomplete);
      return;
    }
    await _requestSms(inviteCode: code);
  }

  Future<void> _handlePhoneEntryPrimaryCta() async {
    if (_busy) return;
    if (!_validatePhoneAndAgreement()) return;
    final inlineCode = _inlineCodeController.text.replaceAll(RegExp(r'[^0-9]'), '');
    if (inlineCode.length == _config.codeLength) {
      await _submitLogin(inlineCode);
    } else {
      await _requestSms();
    }
  }

  Future<void> _submitPassLogin() async {
    if (_busy) return;
    final extracted = extractPassCodeFromInput(_passController.text);
    if (extracted.isEmpty) {
      setState(() => _errorBuilder = (s) => s.authPassErrIncomplete);
      return;
    }
    if (!_agreed) {
      setState(() => _errorBuilder = (s) => s.authErrAgreeTerms);
      return;
    }

    setState(() {
      _busy = true;
      _errorBuilder = null;
    });

    try {
      final result = await widget.authService.loginWithPass(code: extracted);
      if (!mounted) return;
      if (result.deviceQuotaExceeded) {
        _emitNotice(
          context.vibeL10n.authQuotaExceededNotice(
            result.user.boundDevicesCount,
            result.user.maxDevices,
          ),
        );
      }
      Navigator.of(context).pop(true);
    } on VibeAuthException catch (e) {
      if (!mounted) return;
      setState(() => _errorBuilder = (s) => e.localizedMessage(s));
    } catch (_) {
      if (!mounted) return;
      setState(() => _errorBuilder = (s) => s.authErrGeneric);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _submitLogin(String code) async {
    if (_busy) return;
    final cleanCode = code.replaceAll(RegExp(r'[^0-9]'), '');
    if (cleanCode.length != _config.codeLength) {
      final len = _config.codeLength;
      setState(() => _errorBuilder = (s) => s.authErrCodeLength(len));
      return;
    }

    final phone = normalizeChinaPhone(_phoneController.text);
    setState(() {
      _busy = true;
      _errorBuilder = null;
    });

    try {
      final result = await widget.authService.loginWithSms(
        phone: phone,
        code: cleanCode,
        inviteCode: _verifiedInviteCode,
      );
      if (!mounted) return;
      final String Function(VibeStrings)? quotaNoticeBuilder =
          result.deviceQuotaExceeded
              ? (s) => s.authQuotaExceededNotice(
                    result.user.boundDevicesCount,
                    result.user.maxDevices,
                  )
              : null;
      if (result.isNewUser || !result.user.onboardingDone) {
        _nicknameController.text = result.user.displayName.isNotEmpty
            ? result.user.displayName
            : result.user.effectiveDisplayName;
        _deviceNameController.text = _resolveDefaultDeviceName(context.vibeL10n);
        _pendingQuotaNoticeBuilder = quotaNoticeBuilder;
        setState(() {
          _errorBuilder = null;
          _pendingCaptcha = null;
          _step = _AuthModalStep.onboarding;
        });
      } else {
        if (quotaNoticeBuilder != null) {
          _emitNotice(quotaNoticeBuilder(context.vibeL10n));
        }
        Navigator.of(context).pop(true);
      }
    } on VibeAuthException catch (e) {
      if (!mounted) return;
      if (e.isInviteRequired) {
        setState(() {
          _maskedPhone = maskChinaPhone(phone);
          _step = _AuthModalStep.inviteGate;
          _errorBuilder = null;
        });
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) _inviteFocus.requestFocus();
        });
        return;
      }
      if (e.errorCode == 'INVALID_INVITE') {
        setState(() {
          _maskedPhone = maskChinaPhone(phone);
          _verifiedInviteCode = null;
          _pendingCaptcha = null;
          _step = _AuthModalStep.inviteGate;
          _errorBuilder = (s) => e.localizedMessage(s);
        });
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) _inviteFocus.requestFocus();
        });
        return;
      }
      setState(() {
        _errorBuilder = (s) => e.localizedMessage(s);
      });
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  String _resolveDefaultDeviceName(VibeStrings l10n) {
    final override = widget.defaultDeviceName?.trim();
    if (override != null && override.isNotEmpty) return override;
    try {
      final host = Platform.localHostname.trim();
      if (host.isNotEmpty) {
        return host.endsWith('.local')
            ? host.substring(0, host.length - 6)
            : host;
      }
    } catch (_) {}
    return l10n.authDefaultDeviceName;
  }

  Future<void> _submitOnboarding() async {
    if (_busy) return;
    final nickname = _nicknameController.text.trim();
    final deviceAlias = _deviceNameController.text.trim();
    if (nickname.length < 2 || nickname.length > 24) {
      setState(() => _errorBuilder = (s) => s.authErrNicknameLength);
      return;
    }

    setState(() {
      _busy = true;
      _errorBuilder = null;
    });

    try {
      await widget.authService.updateProfile(
        displayName: nickname,
        onboardingDone: true,
        deviceAlias: deviceAlias.isNotEmpty ? deviceAlias : null,
      );
      if (!mounted) return;
      _flushPendingQuotaNotice();
      Navigator.of(context).pop(true);
    } on VibeAuthException catch (e) {
      if (!mounted) return;
      setState(() => _errorBuilder = (s) => e.localizedMessage(s));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _flushPendingQuotaNotice() {
    if (_pendingQuotaNoticeBuilder != null) {
      final builder = _pendingQuotaNoticeBuilder!;
      _pendingQuotaNoticeBuilder = null;
      _emitNotice(builder(mounted ? context.vibeL10n : VibeL10n.current));
    }
  }

  @override
  Widget build(BuildContext context) {
    final glass = VibeGlassTheme.of(context);
    final surfaceColor = glass.isDark
        ? const Color.fromRGBO(22, 25, 34, 0.96)
        : const Color.fromRGBO(255, 255, 255, 0.96);

    return PopScope(
      onPopInvokedWithResult: (didPop, _) {
        if (didPop && _step == _AuthModalStep.onboarding) {
          _flushPendingQuotaNotice();
        }
      },
      child: Material(
        type: MaterialType.transparency,
        child: ConstrainedBox(
          constraints: const BoxConstraints(
            maxWidth: 436,
            minWidth: 320,
            maxHeight: 680,
          ),
          child: SizedBox(
            width: 436,
            child: DecoratedBox(
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(28),
                border: Border.all(color: glass.glassBorderOuter, width: 1),
                boxShadow: [
                  BoxShadow(
                    color: glass.isDark
                        ? const Color.fromRGBO(2, 6, 23, 0.56)
                        : const Color.fromRGBO(15, 23, 42, 0.14),
                    blurRadius: 36,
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
                    child: Stack(
                      children: [
                        SingleChildScrollView(
                          padding: const EdgeInsets.fromLTRB(36, 36, 36, 28),
                          child: AnimatedSwitcher(
                            duration: const Duration(milliseconds: 180),
                            switchInCurve: Curves.easeOutCubic,
                            switchOutCurve: Curves.easeInCubic,
                            child: _buildActiveStep(context, glass),
                          ),
                        ),
                        Positioned(
                          top: 16,
                          right: 16,
                          child: _ModalCloseButton(
                            key: const ValueKey('vibe-auth-close-button'),
                            onTap: () {
                              if (_step == _AuthModalStep.onboarding) {
                                _flushPendingQuotaNotice();
                                Navigator.of(context).pop(true);
                              } else {
                                Navigator.of(context).pop(false);
                              }
                            },
                          ),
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

  Widget _buildActiveStep(BuildContext context, VibeGlassTheme glass) {
    final l10n = context.vibeL10n;
    switch (_step) {
      case _AuthModalStep.phoneEntry:
        return _buildPhoneEntryStep(glass, l10n);
      case _AuthModalStep.passEntry:
        return _buildPassEntryStep(glass, l10n);
      case _AuthModalStep.inviteGate:
        return _buildInviteGateStep(glass, l10n);
      case _AuthModalStep.otpVerify:
        return _buildOtpVerifyStep(glass, l10n);
      case _AuthModalStep.onboarding:
        return _buildOnboardingStep(glass, l10n);
    }
  }

  Widget _buildLogoTile(VibeGlassTheme glass) {
    return Container(
      width: 54,
      height: 54,
      decoration: BoxDecoration(
        color: glass.isDark
            ? const Color.fromRGBO(255, 255, 255, 0.08)
            : Colors.white,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: glass.glassBorderOuter, width: 1),
        boxShadow: [
          BoxShadow(
            color: glass.glassShadow,
            blurRadius: 14,
            offset: const Offset(0, 6),
          ),
        ],
      ),
      alignment: Alignment.center,
      child: const VibeBotBadge(size: 34),
    );
  }

  Widget _buildPhoneEntryStep(VibeGlassTheme glass, VibeStrings l10n) {
    final slotBg = _slotBackground(glass);
    final phoneDigits = normalizeChinaPhone(_phoneController.text);
    final canSend = !_busy && _cooldownSeconds == 0 && isValidChinaPhone(phoneDigits);
    final errorText = _errorBuilder?.call(l10n);

    return Column(
      key: const ValueKey('vibe-auth-step-phone'),
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Center(child: _buildLogoTile(glass)),
        const SizedBox(height: 16),
        Text(
          l10n.authSignInTitle,
          textAlign: TextAlign.center,
          style: TextStyle(
            fontSize: 22,
            fontWeight: FontWeight.w700,
            letterSpacing: -0.3,
            color: glass.textPrimary,
          ),
        ),
        const SizedBox(height: 6),
        Text(
          l10n.authSignInSubtitle,
          textAlign: TextAlign.center,
          style: TextStyle(
            fontSize: 13,
            color: glass.textSecondary,
          ),
        ),
        const SizedBox(height: 24),

        // +86 phone input
        Container(
          height: 48,
          padding: const EdgeInsets.symmetric(horizontal: 12),
          decoration: BoxDecoration(
            color: slotBg,
            borderRadius: BorderRadius.circular(14),
            border: Border.all(
              color: _phoneFocus.hasFocus
                  ? glass.brandOrbitStart
                  : glass.glassBorderOuter,
              width: _phoneFocus.hasFocus ? 1.5 : 1,
            ),
          ),
          child: Row(
            children: [
              Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                decoration: BoxDecoration(
                  color: glass.brandSoft,
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Text(
                  '+86',
                  style: glass.monoStyle(
                    fontSize: 13,
                    color: glass.brandOrbitStart,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              const SizedBox(width: 10),
              Container(width: 1, height: 20, color: glass.divider),
              const SizedBox(width: 10),
              Expanded(
                child: TextField(
                  key: const ValueKey('vibe-auth-phone-input'),
                  controller: _phoneController,
                  focusNode: _phoneFocus,
                  keyboardType: TextInputType.phone,
                  inputFormatters: const [ChinaPhoneInputFormatter()],
                  style: glass.monoStyle(
                    fontSize: 15,
                    color: glass.textPrimary,
                    fontWeight: FontWeight.w600,
                  ),
                  decoration: InputDecoration(
                    isDense: true,
                    border: InputBorder.none,
                    hintText: l10n.authPhoneHint,
                    hintStyle: TextStyle(
                      fontSize: 14,
                      color: glass.textMuted,
                    ),
                  ),
                  onChanged: (_) => setState(() {}),
                  onSubmitted: (_) => _requestSms(),
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 12),

        // Inline SMS code row + Get Code pill button
        Container(
          height: 48,
          padding: const EdgeInsets.only(left: 14, right: 6),
          decoration: BoxDecoration(
            color: slotBg,
            borderRadius: BorderRadius.circular(14),
            border: Border.all(
              color: _inlineCodeFocus.hasFocus
                  ? glass.brandOrbitStart
                  : glass.glassBorderOuter,
              width: _inlineCodeFocus.hasFocus ? 1.5 : 1,
            ),
          ),
          child: Row(
            children: [
              Expanded(
                child: TextField(
                  key: const ValueKey('vibe-auth-inline-code-input'),
                  controller: _inlineCodeController,
                  focusNode: _inlineCodeFocus,
                  keyboardType: TextInputType.number,
                  inputFormatters: [
                    FilteringTextInputFormatter.digitsOnly,
                    LengthLimitingTextInputFormatter(_config.codeLength),
                  ],
                  style: glass.monoStyle(
                    fontSize: 15,
                    color: glass.textPrimary,
                    fontWeight: FontWeight.w600,
                  ),
                  decoration: InputDecoration(
                    isDense: true,
                    border: InputBorder.none,
                    hintText: l10n.authSmsCodeHint,
                    hintStyle: TextStyle(
                      fontSize: 14,
                      color: glass.textMuted,
                    ),
                  ),
                  onChanged: (_) => setState(() {}),
                  onSubmitted: (_) => _handlePhoneEntryPrimaryCta(),
                ),
              ),
              const SizedBox(width: 8),
              SizedBox(
                height: 36,
                child: TextButton(
                  key: const ValueKey('vibe-auth-send-code-btn'),
                  onPressed: _busy || _cooldownSeconds > 0
                      ? null
                      : () => _requestSms(),
                  style: TextButton.styleFrom(
                    padding: const EdgeInsets.symmetric(horizontal: 14),
                    backgroundColor: canSend
                        ? glass.brandSoft
                        : glass.divider,
                    foregroundColor:
                        canSend ? glass.brandOrbitStart : glass.textMuted,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(10),
                    ),
                  ),
                  child: Text(
                    _cooldownSeconds > 0
                        ? '${_cooldownSeconds}s'
                        : l10n.authGetCodeButton,
                    style: const TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 14),

        // Agreement row
        _buildAgreementRow(glass, l10n),

        if (errorText != null) ...[
          const SizedBox(height: 12),
          _InlineErrorBanner(message: errorText),
        ],

        if (_pendingCaptcha != null) ...[
          const SizedBox(height: 12),
          VibeSliderCaptchaCard(
            key: ValueKey(
                'vibe-phone-captcha-${_pendingCaptcha!.challengeId}-$_captchaAttempt'),
            challenge: _pendingCaptcha!,
            busy: _busy,
            onCompleted: (ratio, durationMs) {
              _requestSms(
                captcha: VibeCaptchaSubmission(
                  challengeId: _pendingCaptcha!.challengeId,
                  ratio: ratio,
                  durationMs: durationMs,
                ),
              );
            },
          ),
        ],

        const SizedBox(height: 18),
        _AuthPrimaryButton(
          key: const ValueKey('vibe-auth-primary-cta'),
          label: l10n.authPrimaryCta,
          loading: _busy,
          onPressed: _busy ? null : _handlePhoneEntryPrimaryCta,
        ),
        const SizedBox(height: 16),

        // Dynamic mode hint from /api/vr/auth/config + invite acquisition bridge
        Wrap(
          alignment: WrapAlignment.center,
          crossAxisAlignment: WrapCrossAlignment.center,
          spacing: 6,
          runSpacing: 4,
          children: [
            Text(
              _config.registrationModeHint(l10n),
              key: const ValueKey('vibe-auth-footer-hint'),
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: 12,
                color: glass.textMuted,
              ),
            ),
            if (_config.registrationMode == 'invite')
              InkWell(
                key: const ValueKey('vibe-auth-phone-get-invite-link'),
                borderRadius: BorderRadius.circular(6),
                onTap: _openContactForInvite,
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 4,
                    vertical: 2,
                  ),
                  child: Text(
                    l10n.authContactForInviteLink,
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w700,
                      color: glass.brandOrbitStart,
                    ),
                  ),
                ),
              ),
          ],
        ),
        const SizedBox(height: 10),
        Wrap(
          alignment: WrapAlignment.center,
          crossAxisAlignment: WrapCrossAlignment.center,
          spacing: 8,
          runSpacing: 4,
          children: [
            TextButton(
              key: const ValueKey('vibe-auth-skip-button'),
              onPressed: () => Navigator.of(context).pop(false),
              child: Text(
                l10n.authSkipSignIn,
                style: TextStyle(
                  fontSize: 12.5,
                  fontWeight: FontWeight.w500,
                  color: glass.textSecondary,
                ),
              ),
            ),
            Container(width: 1, height: 12, color: glass.divider),
            TextButton(
              key: const ValueKey('vibe-auth-pass-entry-btn'),
              onPressed: _busy
                  ? null
                  : () {
                      setState(() {
                        _step = _AuthModalStep.passEntry;
                        _errorBuilder = null;
                        _pendingCaptcha = null;
                      });
                      WidgetsBinding.instance.addPostFrameCallback((_) {
                        if (mounted) _passFocus.requestFocus();
                      });
                    },
              child: Text(
                l10n.authUsePassEntry,
                style: TextStyle(
                  fontSize: 12.5,
                  fontWeight: FontWeight.w500,
                  color: glass.textSecondary,
                ),
              ),
            ),
          ],
        ),
      ],
    );
  }

  Widget _buildAgreementRow(VibeGlassTheme glass, VibeStrings l10n) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        InkWell(
          key: const ValueKey('vibe-auth-agree-checkbox'),
          borderRadius: BorderRadius.circular(6),
          onTap: () => setState(() {
            _agreed = !_agreed;
            if (_agreed && _errorBuilder != null) _errorBuilder = null;
          }),
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 120),
            width: 18,
            height: 18,
            decoration: BoxDecoration(
              color: _agreed ? glass.brandOrbitStart : Colors.transparent,
              borderRadius: BorderRadius.circular(5),
              border: Border.all(
                color: _agreed ? glass.brandOrbitStart : glass.textMuted,
                width: 1.5,
              ),
            ),
            alignment: Alignment.center,
            child: _agreed
                ? Icon(
                    Icons.check_rounded,
                    size: 13,
                    color: glass.primaryCtaFg,
                  )
                : null,
          ),
        ),
        const SizedBox(width: 8),
        Expanded(
          child: Text.rich(
            TextSpan(
              style: TextStyle(fontSize: 12, color: glass.textSecondary),
              children: [
                TextSpan(text: l10n.authAgreePrefix),
                TextSpan(
                  text: l10n.authAgreeTerms,
                  style: TextStyle(
                    color: glass.brandOrbitStart,
                    fontWeight: FontWeight.w600,
                  ),
                  recognizer: _termsTap,
                ),
                TextSpan(text: l10n.authAgreeAnd),
                TextSpan(
                  text: l10n.authAgreePrivacy,
                  style: TextStyle(
                    color: glass.brandOrbitStart,
                    fontWeight: FontWeight.w600,
                  ),
                  recognizer: _privacyTap,
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildPassEntryStep(VibeGlassTheme glass, VibeStrings l10n) {
    final slotBg = _slotBackground(glass);
    final extracted = extractPassCodeFromInput(_passController.text);
    final errorText = _errorBuilder?.call(l10n);

    return Column(
      key: const ValueKey('vibe-auth-pass-view'),
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Center(child: _buildLogoTile(glass)),
        const SizedBox(height: 16),
        Text(
          l10n.authPassTitle,
          textAlign: TextAlign.center,
          style: TextStyle(
            fontSize: 22,
            fontWeight: FontWeight.w700,
            letterSpacing: -0.3,
            color: glass.textPrimary,
          ),
        ),
        const SizedBox(height: 6),
        Text(
          l10n.authPassSubtitle,
          textAlign: TextAlign.center,
          style: TextStyle(
            fontSize: 13,
            color: glass.textSecondary,
          ),
        ),
        const SizedBox(height: 22),
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
          decoration: BoxDecoration(
            color: slotBg,
            borderRadius: BorderRadius.circular(14),
            border: Border.all(
              color: errorText != null
                  ? glass.coral
                  : (_passFocus.hasFocus
                      ? glass.brandOrbitStart
                      : glass.glassBorderOuter),
              width: _passFocus.hasFocus ? 1.5 : 1,
            ),
          ),
          child: TextField(
            key: const ValueKey('vibe-auth-pass-input'),
            controller: _passController,
            focusNode: _passFocus,
            minLines: 1,
            maxLines: 3,
            textInputAction: TextInputAction.done,
            style: glass.monoStyle(
              fontSize: 14,
              color: glass.textPrimary,
              fontWeight: FontWeight.w600,
            ),
            decoration: InputDecoration(
              isDense: true,
              border: InputBorder.none,
              hintText: l10n.authPassInputHint,
              hintStyle: TextStyle(
                fontSize: 13,
                color: glass.textMuted,
              ),
            ),
            onSubmitted: (_) => _submitPassLogin(),
          ),
        ),
        if (extracted.isNotEmpty) ...[
          const SizedBox(height: 10),
          Container(
            key: const ValueKey('vibe-auth-pass-detected-preview'),
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
            decoration: BoxDecoration(
              color: glass.mintSoft,
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: glass.mint.withAlpha(85)),
            ),
            child: Row(
              children: [
                Icon(Icons.check_circle_outline_rounded,
                    size: 15, color: glass.mint),
                const SizedBox(width: 7),
                Expanded(
                  child: Text(
                    l10n.authPassDetectedPrefix(
                      formatAccessPassCode(extracted),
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
        const SizedBox(height: 14),
        _buildAgreementRow(glass, l10n),
        if (errorText != null) ...[
          const SizedBox(height: 12),
          _InlineErrorBanner(message: errorText),
        ],
        const SizedBox(height: 18),
        _AuthPrimaryButton(
          key: const ValueKey('vibe-auth-pass-submit-btn'),
          label: l10n.authPassSubmitBtn,
          loading: _busy,
          onPressed: _busy ? null : _submitPassLogin,
        ),
        const SizedBox(height: 10),
        Center(
          child: TextButton(
            key: const ValueKey('vibe-auth-pass-back-btn'),
            onPressed: _busy
                ? null
                : () => setState(() {
                      _step = _AuthModalStep.phoneEntry;
                      _errorBuilder = null;
                    }),
            child: Text(
              l10n.authPassBackToPhone,
              style: TextStyle(fontSize: 12.5, color: glass.textSecondary),
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildInviteGateStep(VibeGlassTheme glass, VibeStrings l10n) {
    final slotBg = _slotBackground(glass);
    final displayPhone = _maskedPhone.isNotEmpty
        ? _maskedPhone
        : maskChinaPhone(_phoneController.text);
    final errorText = _errorBuilder?.call(l10n);

    return Column(
      key: const ValueKey('vibe-auth-step-invite'),
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Center(
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
            decoration: BoxDecoration(
              color: glass.amberSoft,
              borderRadius: BorderRadius.circular(999),
              border: Border.all(color: glass.amber.withAlpha(80)),
            ),
            child: Text(
              l10n.authInviteBadge,
              style: TextStyle(
                fontSize: 11.5,
                fontWeight: FontWeight.w700,
                color: glass.amber,
              ),
            ),
          ),
        ),
        const SizedBox(height: 14),
        Center(child: _buildLogoTile(glass)),
        const SizedBox(height: 14),
        Text(
          l10n.authInviteTitle,
          textAlign: TextAlign.center,
          style: TextStyle(
            fontSize: 22,
            fontWeight: FontWeight.w700,
            color: glass.textPrimary,
          ),
        ),
        const SizedBox(height: 6),
        Text(
          l10n.authInviteSubtitle,
          textAlign: TextAlign.center,
          style: TextStyle(fontSize: 13, color: glass.textSecondary),
        ),
        const SizedBox(height: 16),

        Center(
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
            decoration: BoxDecoration(
              color: glass.brandSoft,
              borderRadius: BorderRadius.circular(999),
            ),
            child: Text(
              l10n.authInvitePhoneLabel(displayPhone),
              style: glass.monoStyle(
                fontSize: 12,
                color: glass.brandOrbitStart,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
        ),
        const SizedBox(height: 18),

        Container(
          height: 50,
          alignment: Alignment.center,
          padding: const EdgeInsets.symmetric(horizontal: 16),
          decoration: BoxDecoration(
            color: slotBg,
            borderRadius: BorderRadius.circular(14),
            border: Border.all(
              color: errorText != null
                  ? glass.coral
                  : (_inviteFocus.hasFocus
                      ? glass.brandOrbitStart
                      : glass.glassBorderOuter),
              width: 1.4,
            ),
          ),
          child: TextField(
            key: const ValueKey('vibe-auth-invite-input'),
            controller: _inviteController,
            focusNode: _inviteFocus,
            textAlign: TextAlign.center,
            inputFormatters: const [InviteCodeInputFormatter()],
            style: glass
                .monoStyle(
                  fontSize: 18,
                  color: glass.textPrimary,
                  fontWeight: FontWeight.w700,
                )
                .copyWith(letterSpacing: 2.2),
            decoration: InputDecoration(
              isDense: true,
              border: InputBorder.none,
              hintText: 'VR26 - K8M9',
              hintStyle: glass
                  .monoStyle(fontSize: 16, color: glass.textMuted)
                  .copyWith(letterSpacing: 2.0),
            ),
            onSubmitted: (_) => _handleInviteSubmit(),
          ),
        ),
        const SizedBox(height: 10),
        Text(
          l10n.authInviteHelper,
          textAlign: TextAlign.center,
          style: TextStyle(fontSize: 12, color: glass.textMuted),
        ),

        if (errorText != null) ...[
          const SizedBox(height: 12),
          _InlineErrorBanner(message: errorText),
        ],

        if (_pendingCaptcha != null) ...[
          const SizedBox(height: 12),
          VibeSliderCaptchaCard(
            key: ValueKey(
                'vibe-invite-captcha-${_pendingCaptcha!.challengeId}-$_captchaAttempt'),
            challenge: _pendingCaptcha!,
            busy: _busy,
            onCompleted: (ratio, durationMs) {
              _requestSms(
                inviteCode: normalizeInviteCode(_inviteController.text),
                captcha: VibeCaptchaSubmission(
                  challengeId: _pendingCaptcha!.challengeId,
                  ratio: ratio,
                  durationMs: durationMs,
                ),
              );
            },
          ),
        ],

        const SizedBox(height: 20),
        _AuthPrimaryButton(
          key: const ValueKey('vibe-auth-invite-submit'),
          label: l10n.authInviteSubmit,
          loading: _busy,
          onPressed: _busy ? null : _handleInviteSubmit,
        ),
        const SizedBox(height: 12),
        InkWell(
          key: const ValueKey('vibe-auth-invite-get-code-btn'),
          borderRadius: BorderRadius.circular(12),
          onTap: _openContactForInvite,
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
            decoration: BoxDecoration(
              color: glass.mintSoft,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(
                color: glass.mint.withAlpha(glass.isDark ? 95 : 85),
                width: 1,
              ),
            ),
            child: Row(
              children: [
                Icon(
                  Icons.qr_code_2_rounded,
                  size: 16,
                  color: glass.mint,
                ),
                const SizedBox(width: 7),
                Expanded(
                  child: Text(
                    l10n.authInviteNoCodeQuestion,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w500,
                      color: glass.textPrimary,
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                Text(
                  l10n.authInviteScanAuthor,
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w700,
                    color: glass.mint,
                  ),
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 10),
        Center(
          child: TextButton(
            key: const ValueKey('vibe-auth-invite-back'),
            onPressed: _busy
                ? null
                : () => setState(() {
                      _step = _AuthModalStep.phoneEntry;
                      _errorBuilder = null;
                      _pendingCaptcha = null;
                    }),
            child: Text(
              l10n.authInviteBackToPhone,
              style: TextStyle(fontSize: 12.5, color: glass.textSecondary),
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildOtpVerifyStep(VibeGlassTheme glass, VibeStrings l10n) {
    final displayPhone = _maskedPhone.isNotEmpty
        ? _maskedPhone
        : maskChinaPhone(_phoneController.text);
    final errorText = _errorBuilder?.call(l10n);

    return Column(
      key: const ValueKey('vibe-auth-step-otp'),
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Center(child: _buildLogoTile(glass)),
        const SizedBox(height: 16),
        Text(
          l10n.authOtpTitle,
          textAlign: TextAlign.center,
          style: TextStyle(
            fontSize: 22,
            fontWeight: FontWeight.w700,
            color: glass.textPrimary,
          ),
        ),
        const SizedBox(height: 6),
        Text(
          l10n.authOtpSentTo(displayPhone),
          textAlign: TextAlign.center,
          style: glass.monoStyle(fontSize: 13, color: glass.textSecondary),
        ),
        const SizedBox(height: 24),

        VibeOtpInputRow(
          key: _otpKey,
          length: _config.codeLength,
          hasError: errorText != null,
          enabled: !_busy,
          onChanged: (value) {
            setState(() {
              _otpValue = value;
              if (_errorBuilder != null) _errorBuilder = null;
            });
          },
          onCompleted: (value) {
            _otpValue = value;
            _submitLogin(value);
          },
        ),
        const SizedBox(height: 14),

        // Countdown pill / Resend
        Center(
          child: _cooldownSeconds > 0
              ? Container(
                  key: const ValueKey('vibe-auth-resend-button'),
                  padding:
                      const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                  decoration: BoxDecoration(
                    color: glass.divider,
                    borderRadius: BorderRadius.circular(999),
                  ),
                  child: Text(
                    l10n.authOtpResendCountdown(_cooldownSeconds),
                    style: glass.monoStyle(
                      fontSize: 12,
                      color: glass.textMuted,
                    ),
                  ),
                )
              : TextButton(
                  key: const ValueKey('vibe-auth-resend-button'),
                  onPressed: _busy ? null : () => _requestSms(),
                  style: TextButton.styleFrom(
                    backgroundColor: glass.brandSoft,
                    foregroundColor: glass.brandOrbitStart,
                    padding:
                        const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(999),
                    ),
                  ),
                  child: Text(
                    l10n.authOtpResendButton,
                    style: const TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
        ),

        if (errorText != null) ...[
          const SizedBox(height: 12),
          _InlineErrorBanner(message: errorText),
        ],

        if (_pendingCaptcha != null) ...[
          const SizedBox(height: 12),
          VibeSliderCaptchaCard(
            key: ValueKey(
                'vibe-otp-captcha-${_pendingCaptcha!.challengeId}-$_captchaAttempt'),
            challenge: _pendingCaptcha!,
            busy: _busy,
            onCompleted: (ratio, durationMs) {
              _requestSms(
                captcha: VibeCaptchaSubmission(
                  challengeId: _pendingCaptcha!.challengeId,
                  ratio: ratio,
                  durationMs: durationMs,
                ),
              );
            },
          ),
        ],

        const SizedBox(height: 20),
        _AuthPrimaryButton(
          key: const ValueKey('vibe-auth-otp-submit'),
          label: l10n.authOtpSubmit,
          loading: _busy,
          onPressed: _busy ? null : () => _submitLogin(_otpValue),
        ),
        const SizedBox(height: 10),
        Center(
          child: TextButton(
            key: const ValueKey('vibe-auth-change-phone'),
            onPressed: _busy
                ? null
                : () => setState(() {
                      _step = _AuthModalStep.phoneEntry;
                      _errorBuilder = null;
                      _pendingCaptcha = null;
                    }),
            child: Text(
              l10n.authChangePhoneButton,
              style: TextStyle(fontSize: 12.5, color: glass.textSecondary),
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildOnboardingStep(VibeGlassTheme glass, VibeStrings l10n) {
    final slotBg = _slotBackground(glass);
    final initials = computeAvatarInitials(_nicknameController.text);
    final errorText = _errorBuilder?.call(l10n);

    return Column(
      key: const ValueKey('vibe-auth-step-onboarding'),
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Center(
          child: Container(
            width: 60,
            height: 60,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              gradient: glass.primaryCtaGradient,
              boxShadow: [
                BoxShadow(
                  color: glass.isDark
                      ? const Color.fromRGBO(255, 255, 255, 0.10)
                      : const Color.fromRGBO(17, 19, 24, 0.18),
                  blurRadius: 16,
                  offset: const Offset(0, 6),
                ),
              ],
            ),
            alignment: Alignment.center,
            child: Text(
              initials,
              style: TextStyle(
                fontSize: 22,
                fontWeight: FontWeight.w700,
                color: glass.primaryCtaFg,
              ),
            ),
          ),
        ),
        const SizedBox(height: 16),
        Text(
          l10n.authOnboardingTitle,
          textAlign: TextAlign.center,
          style: TextStyle(
            fontSize: 22,
            fontWeight: FontWeight.w700,
            color: glass.textPrimary,
          ),
        ),
        const SizedBox(height: 6),
        Text(
          l10n.authOnboardingSubtitle,
          textAlign: TextAlign.center,
          style: TextStyle(fontSize: 13, color: glass.textSecondary),
        ),
        const SizedBox(height: 22),

        Text(
          l10n.authOnboardingNicknameLabel,
          style: TextStyle(
            fontSize: 12.5,
            fontWeight: FontWeight.w600,
            color: glass.textSecondary,
          ),
        ),
        const SizedBox(height: 6),
        Container(
          height: 46,
          padding: const EdgeInsets.symmetric(horizontal: 14),
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: slotBg,
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: glass.glassBorderOuter),
          ),
          child: TextField(
            key: const ValueKey('vibe-onboarding-nickname'),
            controller: _nicknameController,
            maxLength: 24,
            style: TextStyle(
              fontSize: 14.5,
              fontWeight: FontWeight.w600,
              color: glass.textPrimary,
            ),
            decoration: InputDecoration(
              counterText: '',
              isDense: true,
              border: InputBorder.none,
              hintText: l10n.authOnboardingNicknameHint,
              hintStyle: TextStyle(fontSize: 13.5, color: glass.textMuted),
            ),
          ),
        ),
        const SizedBox(height: 14),

        Text(
          l10n.authOnboardingDeviceLabel,
          style: TextStyle(
            fontSize: 12.5,
            fontWeight: FontWeight.w600,
            color: glass.textSecondary,
          ),
        ),
        const SizedBox(height: 6),
        Container(
          height: 46,
          padding: const EdgeInsets.symmetric(horizontal: 14),
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: slotBg,
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: glass.glassBorderOuter),
          ),
          child: TextField(
            key: const ValueKey('vibe-onboarding-device-name'),
            controller: _deviceNameController,
            maxLength: 32,
            style: TextStyle(
              fontSize: 14.5,
              fontWeight: FontWeight.w600,
              color: glass.textPrimary,
            ),
            decoration: InputDecoration(
              counterText: '',
              isDense: true,
              border: InputBorder.none,
              hintText: l10n.authOnboardingDeviceHint,
              hintStyle: TextStyle(fontSize: 13.5, color: glass.textMuted),
            ),
            onSubmitted: (_) => _submitOnboarding(),
          ),
        ),

        if (errorText != null) ...[
          const SizedBox(height: 12),
          _InlineErrorBanner(message: errorText),
        ],

        const SizedBox(height: 22),
        _AuthPrimaryButton(
          key: const ValueKey('vibe-onboarding-submit'),
          label: l10n.authOnboardingSubmit,
          loading: _busy,
          onPressed: _busy ? null : _submitOnboarding,
        ),
      ],
    );
  }

  Color _slotBackground(VibeGlassTheme glass) {
    return glass.surfaceInset;
  }
}

/// 6-box OTP entry row supporting single-digit auto-advance, backspace
/// navigation, and full 6-digit clipboard paste auto-fill & auto-submit.
class VibeOtpInputRow extends StatefulWidget {
  const VibeOtpInputRow({
    super.key,
    this.length = 6,
    this.hasError = false,
    this.enabled = true,
    required this.onChanged,
    required this.onCompleted,
  });

  final int length;
  final bool hasError;
  final bool enabled;
  final ValueChanged<String> onChanged;
  final ValueChanged<String> onCompleted;

  @override
  State<VibeOtpInputRow> createState() => VibeOtpInputRowState();
}

class VibeOtpInputRowState extends State<VibeOtpInputRow> {
  late final List<TextEditingController> _controllers;
  late final List<FocusNode> _focusNodes;
  late final List<String> _prevValues;
  bool _updating = false;

  @override
  void initState() {
    super.initState();
    _controllers = List.generate(widget.length, (_) => TextEditingController());
    _prevValues = List<String>.filled(widget.length, '');
    _focusNodes = List.generate(widget.length, (i) {
      final node = FocusNode(
        onKeyEvent: (node, event) => _handleKeyEvent(i, event),
      );
      node.addListener(() {
        if (node.hasFocus) {
          final controller = _controllers[i];
          if (controller.text.isNotEmpty) {
            controller.selection = TextSelection(
              baseOffset: 0,
              extentOffset: controller.text.length,
            );
          }
        }
        if (mounted) setState(() {});
      });
      return node;
    });
  }

  @override
  void dispose() {
    for (final c in _controllers) {
      c.dispose();
    }
    for (final f in _focusNodes) {
      f.dispose();
    }
    super.dispose();
  }

  void focusFirst() {
    if (_focusNodes.isNotEmpty) {
      _focusNodes.first.requestFocus();
    }
  }

  void clear() {
    _updating = true;
    for (var i = 0; i < _controllers.length; i++) {
      _controllers[i].clear();
      _prevValues[i] = '';
    }
    _updating = false;
    if (!mounted) return;
    widget.onChanged('');
    focusFirst();
  }

  String get _combined => _controllers.map((c) => c.text).join();

  KeyEventResult _handleKeyEvent(int index, KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    if (event.logicalKey == LogicalKeyboardKey.backspace) {
      if (_controllers[index].text.isEmpty && index > 0) {
        _updating = true;
        _controllers[index - 1].clear();
        _prevValues[index - 1] = '';
        _updating = false;
        _focusNodes[index - 1].requestFocus();
        widget.onChanged(_combined);
        return KeyEventResult.handled;
      }
    } else if (event.logicalKey == LogicalKeyboardKey.arrowLeft && index > 0) {
      _focusNodes[index - 1].requestFocus();
      return KeyEventResult.handled;
    } else if (event.logicalKey == LogicalKeyboardKey.arrowRight &&
        index < widget.length - 1) {
      _focusNodes[index + 1].requestFocus();
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  void _onBoxChanged(int index, String raw) {
    if (_updating) return;
    final digits = raw.replaceAll(RegExp(r'\D'), '');
    final prev = _prevValues[index];
    var shouldComplete = false;

    _updating = true;
    try {
      if (digits.length >= widget.length) {
        // Case B: Full paste of 6 digits into an empty OR already-filled box.
        var pasted = digits;
        if (prev.isNotEmpty && pasted.length == widget.length + 1) {
          if (pasted.startsWith(prev)) {
            pasted = pasted.substring(1);
          } else if (pasted.endsWith(prev)) {
            pasted = pasted.substring(0, pasted.length - 1);
          }
        }
        final take = pasted.substring(0, widget.length);
        for (var i = 0; i < widget.length; i++) {
          _controllers[i].text = take[i];
          _controllers[i].selection = const TextSelection.collapsed(offset: 1);
          _prevValues[i] = take[i];
        }
        _focusNodes[widget.length - 1].requestFocus();
        shouldComplete = true;
      } else if (digits.length == 2 && prev.isNotEmpty) {
        // Case A: Single-box edit on an already-filled box.
        final nextDigit = digits[0] == prev
            ? digits[1]
            : (digits[1] == prev ? digits[0] : digits[digits.length - 1]);
        _controllers[index].text = nextDigit;
        _controllers[index].selection =
            const TextSelection.collapsed(offset: 1);
        _prevValues[index] = nextDigit;
        if (index < widget.length - 1) {
          _focusNodes[index + 1].requestFocus();
        }
        shouldComplete = _combined.length == widget.length;
      } else if (digits.length >= 2) {
        // Case C: Short multi-digit paste starting at index up to last box.
        var lastFilled = index;
        for (var i = 0; i < digits.length && index + i < widget.length; i++) {
          _controllers[index + i].text = digits[i];
          _controllers[index + i].selection =
              const TextSelection.collapsed(offset: 1);
          _prevValues[index + i] = digits[i];
          lastFilled = index + i;
        }
        final nextFocus = math.min(lastFilled + 1, widget.length - 1);
        _focusNodes[nextFocus].requestFocus();
        shouldComplete = _combined.length == widget.length;
      } else if (digits.isEmpty) {
        // Case D (empty): clear current box and keep focus here so user can
        // immediately type a replacement digit; a second Backspace on the empty
        // box steps back via _handleKeyEvent.
        _controllers[index].clear();
        _prevValues[index] = '';
      } else {
        // Case D (single digit): write box & advance.
        final ignoredNonDigit = raw != digits && digits == prev;
        _controllers[index].text = digits;
        _controllers[index].selection =
            const TextSelection.collapsed(offset: 1);
        _prevValues[index] = digits;
        if (!ignoredNonDigit) {
          if (index < widget.length - 1) {
            _focusNodes[index + 1].requestFocus();
          }
          shouldComplete = _combined.length == widget.length;
        }
      }
    } finally {
      _updating = false;
    }

    final code = _combined;
    widget.onChanged(code);
    if (shouldComplete && code.length == widget.length) {
      widget.onCompleted(code);
    }
  }

  @override
  Widget build(BuildContext context) {
    final glass = VibeGlassTheme.of(context);
    final slotBg = glass.surfaceInset;

    return Row(
      mainAxisAlignment: MainAxisAlignment.spaceBetween,
      children: List.generate(widget.length, (i) {
        final focused = _focusNodes[i].hasFocus;
        final filled = _controllers[i].text.isNotEmpty;
        final borderColor = widget.hasError
            ? glass.coral
            : (focused
                ? glass.brandOrbitStart
                : (filled
                    ? glass.brandOrbitStart.withAlpha(110)
                    : glass.glassBorderOuter));
        return Expanded(
          child: Padding(
            padding: EdgeInsets.only(
              left: i == 0 ? 0 : 5,
              right: i == widget.length - 1 ? 0 : 5,
            ),
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 120),
              height: 54,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: slotBg,
                borderRadius: BorderRadius.circular(14),
                border: Border.all(
                  color: borderColor,
                  width: focused || widget.hasError ? 1.7 : 1.1,
                ),
                boxShadow: focused
                    ? [
                        BoxShadow(
                          color: glass.brandOrbitStart.withAlpha(45),
                          blurRadius: 10,
                        ),
                      ]
                    : null,
              ),
              child: TextField(
                key: ValueKey('vibe-otp-box-$i'),
                controller: _controllers[i],
                focusNode: _focusNodes[i],
                enabled: widget.enabled,
                textAlign: TextAlign.center,
                keyboardType: TextInputType.number,
                style: glass.monoStyle(
                  fontSize: 22,
                  color: glass.textPrimary,
                  fontWeight: FontWeight.w700,
                ),
                decoration: const InputDecoration(
                  counterText: '',
                  isDense: true,
                  contentPadding: EdgeInsets.zero,
                  border: InputBorder.none,
                ),
                onChanged: (v) => _onBoxChanged(i, v),
              ),
            ),
          ),
        );
      }),
    );
  }
}

/// Friendly inline slider verification card shown when backend requests
/// `428 CAPTCHA_REQUIRED` (`U02 · 03`).
class VibeSliderCaptchaCard extends StatefulWidget {
  const VibeSliderCaptchaCard({
    super.key,
    required this.challenge,
    required this.onCompleted,
    this.busy = false,
  });

  final VibeCaptchaChallenge challenge;
  final void Function(double ratio, int durationMs) onCompleted;
  final bool busy;

  @override
  State<VibeSliderCaptchaCard> createState() => _VibeSliderCaptchaCardState();
}

class _VibeSliderCaptchaCardState extends State<VibeSliderCaptchaCard> {
  static const double _thumbWidth = 46;
  static const double _trackHeight = 44;

  double _dragX = 0;
  double _dragOriginGlobalX = 0;
  double _dragOriginX = 0;
  DateTime? _dragStart;
  bool _submitted = false;

  @override
  void didUpdateWidget(covariant VibeSliderCaptchaCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.challenge, widget.challenge) ||
        oldWidget.challenge.challengeId != widget.challenge.challengeId ||
        (oldWidget.busy && !widget.busy)) {
      _dragX = 0;
      _dragOriginGlobalX = 0;
      _dragOriginX = 0;
      _dragStart = null;
      _submitted = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    final glass = VibeGlassTheme.of(context);
    final l10n = context.vibeL10n;
    return Container(
      key: const ValueKey('vibe-captcha-card'),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: glass.surfaceInset,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: glass.glassBorderOuter),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Icon(Icons.verified_user_outlined,
                  size: 16, color: glass.brandOrbitStart),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  l10n.authErrCaptchaRequired,
                  style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w600,
                    color: glass.textPrimary,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          LayoutBuilder(
            builder: (context, constraints) {
              final trackWidth = math.max(constraints.maxWidth, _thumbWidth + 1);
              final maxDrag = math.max(1.0, trackWidth - _thumbWidth);
              final clampedX = _dragX.clamp(0.0, maxDrag);
              final targetX =
                  (widget.challenge.targetRatio * maxDrag).clamp(0.0, maxDrag);
              final currentRatio = (clampedX / maxDrag).clamp(0.0, 1.0);
              final isAligned = _dragX > 0 &&
                  (currentRatio - widget.challenge.targetRatio).abs() <= 0.05;

              return Container(
                height: _trackHeight,
                decoration: BoxDecoration(
                  color: glass.isDark
                      ? const Color.fromRGBO(255, 255, 255, 0.06)
                      : Colors.white,
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: glass.glassBorderOuter),
                ),
                child: Stack(
                  alignment: Alignment.centerLeft,
                  children: [
                    // Dragged progress fill
                    Container(
                      width: clampedX + _thumbWidth / 2,
                      height: _trackHeight,
                      decoration: BoxDecoration(
                        color: isAligned ? glass.mintSoft : glass.brandSoft,
                        borderRadius: BorderRadius.circular(11),
                      ),
                    ),
                    // High-contrast target slot cue at targetRatio
                    Positioned(
                      left: targetX,
                      top: 3,
                      bottom: 3,
                      child: Container(
                        key: const ValueKey('vibe-captcha-target-slot'),
                        width: _thumbWidth,
                        decoration: BoxDecoration(
                          color: isAligned
                              ? glass.mintSoft
                              : glass.brandOrbitStart
                                  .withAlpha(glass.isDark ? 45 : 28),
                          borderRadius: BorderRadius.circular(10),
                          border: Border.all(
                            color: isAligned
                                ? glass.mint
                                : glass.brandOrbitStart.withAlpha(190),
                            width: isAligned ? 1.8 : 1.5,
                          ),
                        ),
                        child: Center(
                          child: Icon(
                            isAligned
                                ? Icons.check_rounded
                                : Icons.my_location_rounded,
                            size: 14,
                            color: isAligned
                                ? glass.mint
                                : glass.brandOrbitStart.withAlpha(190),
                          ),
                        ),
                      ),
                    ),
                    // Hint label
                    Center(
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 52),
                        child: Text(
                          _submitted
                              ? l10n.authCaptchaVerifying
                              : (isAligned
                                  ? l10n.authCaptchaRelease
                                  : l10n.authCaptchaDragHint),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 12.5,
                            fontWeight: FontWeight.w500,
                            color: isAligned ? glass.mint : glass.textMuted,
                          ),
                        ),
                      ),
                    ),
                    // Draggable gradient thumb
                    Positioned(
                      left: clampedX,
                      top: 2,
                      bottom: 2,
                      child: GestureDetector(
                        key: const ValueKey('vibe-captcha-slider-thumb'),
                        dragStartBehavior: DragStartBehavior.down,
                        onHorizontalDragDown: widget.busy || _submitted
                            ? null
                            : (details) {
                                _dragStart = DateTime.now();
                                _dragOriginGlobalX = details.globalPosition.dx;
                                _dragOriginX = _dragX;
                              },
                        onHorizontalDragStart: widget.busy || _submitted
                            ? null
                            : (_) {
                                _dragStart ??= DateTime.now();
                              },
                        onHorizontalDragUpdate: widget.busy || _submitted
                            ? null
                            : (details) {
                                setState(() {
                                  _dragX = (_dragOriginX +
                                          (details.globalPosition.dx -
                                              _dragOriginGlobalX))
                                      .clamp(0.0, maxDrag);
                                });
                              },
                        onHorizontalDragEnd: widget.busy || _submitted
                            ? null
                            : (_) {
                                final ratio =
                                    (_dragX / maxDrag).clamp(0.0, 1.0);
                                final start = _dragStart ?? DateTime.now();
                                final durationMs = math.max(
                                  1,
                                  DateTime.now().difference(start).inMilliseconds,
                                );
                                if (ratio < 0.15) {
                                  setState(() => _dragX = 0);
                                  return;
                                }
                                setState(() => _submitted = true);
                                widget.onCompleted(ratio, durationMs);
                              },
                        child: MouseRegion(
                          cursor: SystemMouseCursors.grab,
                          child: Container(
                            width: _thumbWidth,
                            decoration: BoxDecoration(
                              gradient: glass.primaryCtaGradient,
                              borderRadius: BorderRadius.circular(10),
                              boxShadow: [
                                BoxShadow(
                                  color: glass.isDark
                                      ? const Color.fromRGBO(255, 255, 255, 0.12)
                                      : const Color.fromRGBO(17, 19, 24, 0.22),
                                  blurRadius: 8,
                                  offset: const Offset(0, 2),
                                ),
                              ],
                            ),
                            alignment: Alignment.center,
                            child: Icon(
                              Icons.arrow_forward_rounded,
                              size: 18,
                              color: glass.primaryCtaFg,
                            ),
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              );
            },
          ),
        ],
      ),
    );
  }
}

class _AuthPrimaryButton extends StatelessWidget {
  const _AuthPrimaryButton({
    super.key,
    required this.label,
    required this.onPressed,
    this.loading = false,
  });

  final String label;
  final VoidCallback? onPressed;
  final bool loading;

  @override
  Widget build(BuildContext context) {
    final glass = VibeGlassTheme.of(context);
    final enabled = onPressed != null && !loading;
    final inkColor = glass.primaryCtaFg;

    return MouseRegion(
      cursor: enabled ? SystemMouseCursors.click : SystemMouseCursors.basic,
      child: GestureDetector(
        onTap: enabled ? onPressed : null,
        child: AnimatedOpacity(
          duration: const Duration(milliseconds: 120),
          opacity: enabled ? 1.0 : 0.65,
          child: Container(
            height: 48,
            decoration: BoxDecoration(
              gradient: glass.primaryCtaGradient,
              borderRadius: BorderRadius.circular(14),
              border: Border.all(
                color: glass.isDark
                    ? const Color.fromRGBO(255, 255, 255, 0.30)
                    : glass.primaryCtaTopHighlight,
                width: 0.75,
              ),
              boxShadow: [
                BoxShadow(
                  color: glass.isDark
                      ? const Color.fromRGBO(255, 255, 255, 0.10)
                      : const Color.fromRGBO(17, 19, 24, 0.20),
                  blurRadius: 14,
                  offset: const Offset(0, 5),
                ),
              ],
            ),
            alignment: Alignment.center,
            child: loading
                ? SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(
                      strokeWidth: 2.2,
                      color: inkColor,
                    ),
                  )
                : Text(
                    label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.w700,
                      color: inkColor,
                    ),
                  ),
          ),
        ),
      ),
    );
  }
}

class _InlineErrorBanner extends StatelessWidget {
  const _InlineErrorBanner({required this.message});

  final String message;

  @override
  Widget build(BuildContext context) {
    final glass = VibeGlassTheme.of(context);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
      decoration: BoxDecoration(
        color: glass.coralSoft,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: glass.coral.withAlpha(85)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          Icon(Icons.error_outline_rounded, size: 16, color: glass.coral),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              message,
              style: TextStyle(
                fontSize: 12.5,
                fontWeight: FontWeight.w500,
                color: glass.coral,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _ModalCloseButton extends StatelessWidget {
  const _ModalCloseButton({super.key, required this.onTap});

  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final glass = VibeGlassTheme.of(context);
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      child: GestureDetector(
        onTap: onTap,
        child: Container(
          width: 28,
          height: 28,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: glass.isDark
                ? const Color.fromRGBO(255, 255, 255, 0.08)
                : const Color.fromRGBO(15, 23, 42, 0.06),
          ),
          alignment: Alignment.center,
          child: Icon(
            Icons.close_rounded,
            size: 16,
            color: glass.textSecondary,
          ),
        ),
      ),
    );
  }
}
