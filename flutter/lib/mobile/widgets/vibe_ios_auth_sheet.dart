import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_hbb/common.dart';
import 'package:flutter_hbb/common/vibe_auth_service.dart';
import 'package:flutter_hbb/common/vibe_glass/vibe_glass_theme.dart';
import 'package:flutter_hbb/common/vibe_glass/vibe_glass_widgets.dart';
import 'package:flutter_hbb/common/vibe_l10n/vibe_l10n.dart';
import 'package:flutter_hbb/mobile/widgets/vibe_ios_modal_sheet.dart';
import 'package:flutter_hbb/mobile/widgets/vibe_ios_pass_dialog.dart';
import 'package:url_launcher/url_launcher.dart';

const double _kIosAuthTabletBreakpoint = 700.0;

enum _IosAuthStep {
  phoneEntry,
  inviteGate,
  otpVerify,
  onboarding,
}

/// Presents the iOS / iPadOS VibeGlass SMS + Invite + Pass Code login sheet
/// (`P01` Light & Dark, zero `BackdropFilter`).
///
/// Uses a Bottom Sheet with grabber handle on iPhone (`< 700pt`) and a
/// centered floating liquid-glass panel on iPad (`>= 700pt`).
Future<bool?> showVibeIosAuthSheet(
  BuildContext context, {
  VibeAuthService? authService,
  String? defaultDeviceName,
  Future<void> Function(Uri uri)? urlLauncher,
  ValueChanged<String>? onNotice,
  VoidCallback? onSwitchToPassCode,
}) {
  final service = authService ?? VibeAuthService.instance;
  final width = MediaQuery.sizeOf(context).width;
  final isDark = Theme.of(context).brightness == Brightness.dark;

  if (width >= _kIosAuthTabletBreakpoint) {
    return showGeneralDialog<bool>(
      context: context,
      barrierDismissible: true,
      barrierLabel: context.vibeL10n.authBarrierLabel,
      barrierColor: Colors.black.withAlpha(isDark ? 150 : 75),
      transitionDuration: const Duration(milliseconds: 180),
      pageBuilder: (ctx, animation, secondaryAnimation) {
        return Center(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 440),
              child: VibeIosAuthSheet(
                authService: service,
                isSheetPresentation: false,
                defaultDeviceName: defaultDeviceName,
                urlLauncher: urlLauncher,
                onNotice: onNotice,
                onSwitchToPassCode: onSwitchToPassCode,
              ),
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

  return showVibeIosModalSheet<bool>(
    context: context,
    barrierLabel: context.vibeL10n.authBarrierLabel,
    barrierColor: Colors.black.withAlpha(isDark ? 155 : 78),
    builder: (ctx, scrollController) => VibeIosAuthSheet(
      authService: service,
      isSheetPresentation: true,
      scrollController: scrollController,
      defaultDeviceName: defaultDeviceName,
      urlLauncher: urlLauncher,
      onNotice: onNotice,
      onSwitchToPassCode: onSwitchToPassCode,
    ),
  );
}

class VibeIosAuthSheet extends StatefulWidget {
  const VibeIosAuthSheet({
    super.key,
    required this.authService,
    this.isSheetPresentation = true,
    this.scrollController,
    this.defaultDeviceName,
    this.urlLauncher,
    this.onNotice,
    this.onSwitchToPassCode,
  });

  final VibeAuthService authService;
  final bool isSheetPresentation;
  final ScrollController? scrollController;
  final String? defaultDeviceName;
  final Future<void> Function(Uri uri)? urlLauncher;
  final ValueChanged<String>? onNotice;
  final VoidCallback? onSwitchToPassCode;

  @override
  State<VibeIosAuthSheet> createState() => _VibeIosAuthSheetState();
}

class _VibeIosAuthSheetState extends State<VibeIosAuthSheet> {
  final TextEditingController _phoneController = TextEditingController();
  final TextEditingController _inlineCodeController = TextEditingController();
  final TextEditingController _inviteController = TextEditingController();
  final TextEditingController _otpController = TextEditingController();
  final TextEditingController _nicknameController = TextEditingController();
  final TextEditingController _deviceNameController = TextEditingController();

  final FocusNode _phoneFocus = FocusNode();
  final FocusNode _inlineCodeFocus = FocusNode();
  final FocusNode _inviteFocus = FocusNode();
  final FocusNode _otpFocus = FocusNode();

  late final TapGestureRecognizer _termsTap;
  late final TapGestureRecognizer _privacyTap;

  _IosAuthStep _step = _IosAuthStep.phoneEntry;
  VibeAuthConfig _config = const VibeAuthConfig();
  bool _agreed = false;
  bool _busy = false;
  String Function(VibeStrings l10n)? _errorBuilder;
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
    _termsTap = TapGestureRecognizer()
      ..onTap = () => _openLegalUrl(_config.termsUrl);
    _privacyTap = TapGestureRecognizer()
      ..onTap = () => _openLegalUrl(_config.privacyUrl);
    _phoneController.addListener(_onInputEdited);
    _inlineCodeController.addListener(_onInputEdited);
    _inviteController.addListener(_onInputEdited);
    _nicknameController.addListener(_onNicknameEdited);
    _phoneFocus.addListener(_onFocusChanged);
    _inlineCodeFocus.addListener(_onFocusChanged);
    _inviteFocus.addListener(_onFocusChanged);
    _otpFocus.addListener(_onFocusChanged);
    _loadConfig();
  }

  @override
  void dispose() {
    _cooldownTimer?.cancel();
    _termsTap.dispose();
    _privacyTap.dispose();
    _phoneController.dispose();
    _inlineCodeController.dispose();
    _inviteController.dispose();
    _otpController.dispose();
    _nicknameController.dispose();
    _deviceNameController.dispose();
    _phoneFocus.removeListener(_onFocusChanged);
    _inlineCodeFocus.removeListener(_onFocusChanged);
    _inviteFocus.removeListener(_onFocusChanged);
    _otpFocus.removeListener(_onFocusChanged);
    _phoneFocus.dispose();
    _inlineCodeFocus.dispose();
    _inviteFocus.dispose();
    _otpFocus.dispose();
    super.dispose();
  }

  void _onFocusChanged() {
    if (mounted) setState(() {});
  }

  void _onNicknameEdited() {
    if (mounted && _step == _IosAuthStep.onboarding) {
      setState(() {});
    }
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

  Future<void> _loadConfig() async {
    final loaded = await widget.authService.loadAuthConfig(force: true);
    if (!mounted) return;
    setState(() => _config = loaded);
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
      _otpController.clear();
      setState(() {
        _maskedPhone =
            res.maskedPhone.isNotEmpty ? res.maskedPhone : maskChinaPhone(phone);
        _verifiedInviteCode = effectiveInvite;
        _pendingCaptcha = null;
        _errorBuilder = null;
        _step = _IosAuthStep.otpVerify;
      });
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _otpFocus.requestFocus();
      });
    } on VibeAuthException catch (e) {
      if (!mounted) return;
      if (e.isInviteRequired) {
        setState(() {
          _maskedPhone = maskChinaPhone(phone);
          _pendingCaptcha = null;
          _errorBuilder = null;
          _step = _IosAuthStep.inviteGate;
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
          _errorBuilder = (s) => e.localizedMessage(s);
          _step = _IosAuthStep.inviteGate;
        });
        return;
      }
      if (e.isCaptchaRequired) {
        try {
          final challenge = await widget.authService.createCaptcha();
          if (!mounted) return;
          setState(() {
            _pendingCaptcha = challenge;
            _captchaAttempt += 1;
            _errorBuilder =
                captcha != null ? (s) => s.authErrCaptchaFailed : null;
          });
        } on VibeAuthException catch (ce) {
          if (!mounted) return;
          setState(() {
            _pendingCaptcha = null;
            _errorBuilder = (s) => ce.localizedMessage(s);
          });
        } catch (_) {
          if (!mounted) return;
          setState(() {
            _pendingCaptcha = null;
            _errorBuilder = (s) => s.authErrGeneric;
          });
        }
        return;
      }
      if (e.isRateLimited &&
          e.retryAfter != null &&
          e.retryAfter! > 0 &&
          e.retryAfter! <= _maxButtonCooldownSeconds) {
        _startCooldown(e.retryAfter!, phone: phone);
      }
      setState(() {
        _pendingCaptcha = null;
        _errorBuilder = (s) => e.localizedMessage(s);
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _pendingCaptcha = null;
        _errorBuilder = (s) => s.authErrGeneric;
      });
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _submitInviteGate() async {
    final clean = normalizeInviteCode(_inviteController.text);
    if (clean.length < 4) {
      setState(() => _errorBuilder = (s) => s.authErrInviteIncomplete);
      return;
    }
    await _requestSms(inviteCode: clean);
  }

  Future<void> _handlePhoneEntryPrimaryCta() async {
    if (_busy) return;
    if (!_validatePhoneAndAgreement()) return;

    final inlineCode =
        _inlineCodeController.text.replaceAll(RegExp(r'[^0-9]'), '');
    if (inlineCode.length == _config.codeLength) {
      await _submitLogin(inlineCode);
    } else if (inlineCode.isNotEmpty) {
      setState(() => _errorBuilder = (s) => s.authErrCodeLength(_config.codeLength));
    } else {
      await _requestSms();
    }
  }

  Future<void> _submitLogin(String rawCode) async {
    if (_busy) return;
    final code = rawCode.replaceAll(RegExp(r'[^0-9]'), '');
    if (code.length != _config.codeLength) {
      setState(() => _errorBuilder = (s) => s.authErrCodeLength(_config.codeLength));
      return;
    }
    final phone = normalizeChinaPhone(_phoneController.text);
    if (!isValidChinaPhone(phone)) {
      setState(() => _errorBuilder = (s) => s.authErrInvalidPhone);
      return;
    }

    setState(() {
      _busy = true;
      _errorBuilder = null;
    });

    try {
      final res = await widget.authService.loginWithSms(
        phone: phone,
        code: code,
        inviteCode: _verifiedInviteCode,
      );
      if (!mounted) return;
      final l10n = context.vibeL10n;

      if (res.deviceQuotaExceeded) {
        final bound = res.user.boundDevicesCount;
        final max = res.user.maxDevices;
        if (res.isNewUser && !res.user.onboardingDone) {
          _pendingQuotaNoticeBuilder =
              (s) => s.authQuotaExceededNotice(bound, max);
        } else {
          _emitNotice(l10n.authQuotaExceededNotice(bound, max));
        }
      }

      if (res.isNewUser && !res.user.onboardingDone) {
        _nicknameController.text = res.user.displayName;
        _deviceNameController.text =
            widget.defaultDeviceName ?? l10n.iosAuthDeviceNameDefault;
        setState(() {
          _step = _IosAuthStep.onboarding;
          _errorBuilder = null;
        });
      } else {
        Navigator.of(context).pop(true);
      }
    } on VibeAuthException catch (e) {
      if (!mounted) return;
      if (e.isInviteRequired) {
        setState(() {
          _maskedPhone = maskChinaPhone(phone);
          _step = _IosAuthStep.inviteGate;
          _errorBuilder = null;
        });
        return;
      }
      setState(() => _errorBuilder = (s) => e.localizedMessage(s));
    } catch (_) {
      if (!mounted) return;
      setState(() => _errorBuilder = (s) => s.authErrGeneric);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _submitOnboarding() async {
    if (_busy) return;
    final nickname = _nicknameController.text.trim();
    if (nickname.length < 2 || nickname.length > 24) {
      setState(() => _errorBuilder = (s) => s.authErrNicknameLength);
      return;
    }
    final deviceAlias = _deviceNameController.text.trim();

    setState(() {
      _busy = true;
      _errorBuilder = null;
    });
    try {
      await widget.authService.updateProfile(
        displayName: nickname,
        onboardingDone: true,
        deviceAlias: deviceAlias.isEmpty ? null : deviceAlias,
      );
      if (!mounted) return;
      if (_pendingQuotaNoticeBuilder != null) {
        _emitNotice(_pendingQuotaNoticeBuilder!(context.vibeL10n));
        _pendingQuotaNoticeBuilder = null;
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

  Future<void> _openPassActivation() async {
    if (_busy) return;
    if (widget.onSwitchToPassCode != null) {
      Navigator.of(context).pop(false);
      widget.onSwitchToPassCode!();
      return;
    }
    final result = await showVibeIosPassActivateDialog(
      context,
      authService: widget.authService,
      isAuthenticated: widget.authService.isLoggedIn,
      currentUserName:
          widget.authService.currentUser?.effectiveDisplayName ?? '',
    );
    if (!mounted) return;
    if (result != null) {
      _emitNotice(
        context.vibeL10n.passDialogWelcomeToast(
          result.user.effectiveDisplayName,
        ),
      );
      Navigator.of(context).pop(true);
    }
  }

  Color _slotBackground(VibeGlassTheme glass) {
    return glass.surfaceInset;
  }

  @override
  Widget build(BuildContext context) {
    final glass = VibeGlassTheme.of(context);
    final l10n = context.vibeL10n;
    final viewInsetsBottom = MediaQuery.viewInsetsOf(context).bottom;
    final surfaceBg = glass.isDark
        ? const Color.fromRGBO(23, 25, 33, 0.97)
        : const Color.fromRGBO(255, 255, 255, 0.97);

    final borderRadius = widget.isSheetPresentation
        ? const BorderRadius.vertical(top: Radius.circular(28))
        : BorderRadius.circular(26);

    final Widget stepBody = switch (_step) {
      _IosAuthStep.phoneEntry => _buildPhoneEntryStep(glass, l10n),
      _IosAuthStep.inviteGate => _buildInviteGateStep(glass, l10n),
      _IosAuthStep.otpVerify => _buildOtpVerifyStep(glass, l10n),
      _IosAuthStep.onboarding => _buildOnboardingStep(glass, l10n),
    };

    return Material(
      type: MaterialType.transparency,
      child: AnimatedPadding(
        duration: const Duration(milliseconds: 140),
        curve: Curves.easeOutCubic,
        padding: EdgeInsets.only(bottom: viewInsetsBottom),
        child: Container(
          key: const ValueKey('vibe-ios-auth-sheet'),
          decoration: BoxDecoration(
            color: surfaceBg,
            borderRadius: borderRadius,
            border: Border.all(
              color: glass.isDark
                  ? glass.glassBorderInner
                  : glass.glassBorderOuter,
              width: 1,
            ),
            boxShadow: [
              BoxShadow(
                color: glass.isDark
                    ? const Color.fromRGBO(2, 6, 23, 0.56)
                    : const Color.fromRGBO(15, 23, 42, 0.14),
                blurRadius: 32,
                offset: const Offset(0, -6),
              ),
            ],
          ),
          child: SafeArea(
            top: false,
            child: ConstrainedBox(
              constraints: BoxConstraints(
                maxHeight: computeVibeIosModalSheetMaxHeight(context),
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (widget.isSheetPresentation)
                    const VibeIosSheetGrabber(
                      pillKey: ValueKey('vibe-ios-auth-grabber'),
                      topPadding: 10,
                      bottomPadding: 12,
                    ),
                  Flexible(
                    child: SingleChildScrollView(
                      controller: widget.scrollController,
                      padding: EdgeInsets.fromLTRB(
                        20,
                        widget.isSheetPresentation ? 2 : 22,
                        20,
                        20,
                      ),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          stepBody,
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildHeader(
    VibeGlassTheme glass, {
    required String title,
    required String subtitle,
    Widget? badge,
  }) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (badge != null) ...[
          badge,
          const SizedBox(height: 10),
        ] else ...[
          const VibeBotBadge(size: 46),
          const SizedBox(height: 12),
        ],
        Text(
          title,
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
          subtitle,
          textAlign: TextAlign.center,
          style: TextStyle(
            fontSize: 13,
            color: glass.textSecondary,
          ),
        ),
      ],
    );
  }

  Widget _buildPhoneEntryStep(VibeGlassTheme glass, VibeStrings l10n) {
    final slotBg = _slotBackground(glass);
    final errorText = _errorBuilder?.call(l10n);
    final canSend = !_busy &&
        _cooldownSeconds == 0 &&
        isValidChinaPhone(_phoneController.text);

    return Column(
      key: const ValueKey('vibe-ios-auth-step-phone'),
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _buildHeader(
          glass,
          title: l10n.authSignInTitle,
          subtitle: l10n.authSignInSubtitle,
        ),
        const SizedBox(height: 20),

        // +86 phone input
        Container(
          height: 50,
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
                    fontWeight: FontWeight.w700,
                    color: glass.brandOrbitStart,
                  ),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: TextField(
                  key: const ValueKey('vibe-ios-auth-phone-input'),
                  controller: _phoneController,
                  focusNode: _phoneFocus,
                  keyboardType: TextInputType.phone,
                  autofillHints: const [AutofillHints.telephoneNumber],
                  inputFormatters: const [ChinaPhoneInputFormatter()],
                  style: glass.monoStyle(
                    fontSize: 15.5,
                    color: glass.textPrimary,
                    fontWeight: FontWeight.w600,
                  ),
                  decoration: InputDecoration(
                    isDense: true,
                    filled: false,
                    border: InputBorder.none,
                    enabledBorder: InputBorder.none,
                    focusedBorder: InputBorder.none,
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

        // Inline SMS code row + Get Code button
        Container(
          height: 50,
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
                  key: const ValueKey('vibe-ios-auth-inline-code-input'),
                  controller: _inlineCodeController,
                  focusNode: _inlineCodeFocus,
                  keyboardType: TextInputType.number,
                  autofillHints: const [AutofillHints.oneTimeCode],
                  inputFormatters: [
                    FilteringTextInputFormatter.digitsOnly,
                    LengthLimitingTextInputFormatter(_config.codeLength),
                  ],
                  style: glass.monoStyle(
                    fontSize: 15.5,
                    color: glass.textPrimary,
                    fontWeight: FontWeight.w600,
                  ),
                  decoration: InputDecoration(
                    isDense: true,
                    filled: false,
                    border: InputBorder.none,
                    enabledBorder: InputBorder.none,
                    focusedBorder: InputBorder.none,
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
                height: 44,
                child: TextButton(
                  key: const ValueKey('vibe-ios-auth-send-code-btn'),
                  onPressed: _busy || _cooldownSeconds > 0
                      ? null
                      : () => _requestSms(),
                  style: TextButton.styleFrom(
                    padding: const EdgeInsets.symmetric(horizontal: 14),
                    backgroundColor: canSend ? glass.brandSoft : glass.divider,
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
        const SizedBox(height: 12),

        _buildAgreementRow(glass, l10n),

        if (errorText != null) ...[
          const SizedBox(height: 10),
          _IosAuthErrorBanner(message: errorText),
        ],

        if (_pendingCaptcha != null) ...[
          const SizedBox(height: 10),
          VibeIosSliderCaptchaCard(
            key: ValueKey(
              'vibe-ios-phone-captcha-${_pendingCaptcha!.challengeId}-$_captchaAttempt',
            ),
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

        const SizedBox(height: 16),
        _IosAuthPrimaryButton(
          key: const ValueKey('vibe-ios-auth-primary-cta'),
          label: l10n.authPrimaryCta,
          loading: _busy,
          onPressed: _busy ? null : _handlePhoneEntryPrimaryCta,
        ),
        const SizedBox(height: 12),
        Text(
          _config.registrationModeHint(l10n),
          key: const ValueKey('vibe-ios-auth-footer-hint'),
          textAlign: TextAlign.center,
          style: TextStyle(
            fontSize: 12,
            color: glass.textMuted,
          ),
        ),
        const SizedBox(height: 8),
        Wrap(
          alignment: WrapAlignment.center,
          crossAxisAlignment: WrapCrossAlignment.center,
          spacing: 8,
          runSpacing: 4,
          children: [
            SizedBox(
              height: 44,
              child: TextButton(
                key: const ValueKey('vibe-ios-auth-skip-btn'),
                onPressed: () => Navigator.of(context).pop(false),
                child: Text(
                  l10n.authSkipSignIn,
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w500,
                    color: glass.textSecondary,
                  ),
                ),
              ),
            ),
            Container(width: 1, height: 14, color: glass.divider),
            SizedBox(
              height: 44,
              child: TextButton(
                key: const ValueKey('vibe-ios-auth-pass-entry-btn'),
                onPressed: _busy ? null : _openPassActivation,
                child: Text(
                  l10n.authUsePassEntry,
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    color: glass.brandOrbitStart,
                  ),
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
        GestureDetector(
          key: const ValueKey('vibe-ios-auth-agree-checkbox'),
          behavior: HitTestBehavior.opaque,
          onTap: () => setState(() {
            _agreed = !_agreed;
            if (_agreed && _errorBuilder != null) _errorBuilder = null;
          }),
          child: SizedBox(
            width: 44,
            height: 44,
            child: Center(
              child: AnimatedContainer(
                duration: const Duration(milliseconds: 120),
                width: 20,
                height: 20,
                decoration: BoxDecoration(
                  color: _agreed ? glass.brandOrbitStart : Colors.transparent,
                  borderRadius: BorderRadius.circular(6),
                  border: Border.all(
                    color: _agreed ? glass.brandOrbitStart : glass.textMuted,
                    width: 1.5,
                  ),
                ),
                alignment: Alignment.center,
                child: _agreed
                    ? Icon(
                        Icons.check_rounded,
                        size: 14,
                        color: glass.isDark
                            ? const Color(0xFF0F172A)
                            : Colors.white,
                      )
                    : null,
              ),
            ),
          ),
        ),
        Expanded(
          child: Text.rich(
            TextSpan(
              style: TextStyle(fontSize: 12.5, color: glass.textSecondary),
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

  Widget _buildInviteGateStep(VibeGlassTheme glass, VibeStrings l10n) {
    final slotBg = _slotBackground(glass);
    final displayPhone = _maskedPhone.isNotEmpty
        ? _maskedPhone
        : maskChinaPhone(_phoneController.text);
    final errorText = _errorBuilder?.call(l10n);

    return Column(
      key: const ValueKey('vibe-ios-auth-step-invite'),
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _buildHeader(
          glass,
          title: l10n.authInviteTitle,
          subtitle: l10n.authInviteSubtitle,
          badge: Container(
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
                fontWeight: FontWeight.w600,
                color: glass.amber,
              ),
            ),
          ),
        ),
        const SizedBox(height: 16),
        Text(
          l10n.authInvitePhoneLabel(displayPhone),
          textAlign: TextAlign.center,
          style: glass.monoStyle(fontSize: 12.5, color: glass.textSecondary),
        ),
        const SizedBox(height: 14),
        Container(
          height: 52,
          padding: const EdgeInsets.symmetric(horizontal: 16),
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: slotBg,
            borderRadius: BorderRadius.circular(14),
            border: Border.all(
              color: _inviteFocus.hasFocus
                  ? glass.brandOrbitStart
                  : glass.glassBorderOuter,
              width: _inviteFocus.hasFocus ? 1.5 : 1,
            ),
          ),
          child: TextField(
            key: const ValueKey('vibe-ios-auth-invite-input'),
            controller: _inviteController,
            focusNode: _inviteFocus,
            textAlign: TextAlign.center,
            textCapitalization: TextCapitalization.characters,
            inputFormatters: const [InviteCodeInputFormatter()],
            style: glass.monoStyle(
              fontSize: 19,
              fontWeight: FontWeight.w700,
              color: glass.textPrimary,
            ),
            decoration: InputDecoration(
              isDense: true,
              filled: false,
              border: InputBorder.none,
              enabledBorder: InputBorder.none,
              focusedBorder: InputBorder.none,
              hintText: 'XXXX-XXXX',
              hintStyle: glass.monoStyle(fontSize: 17, color: glass.textMuted),
            ),
            onSubmitted: (_) => _submitInviteGate(),
          ),
        ),
        const SizedBox(height: 8),
        Text(
          l10n.authInviteHelper,
          textAlign: TextAlign.center,
          style: TextStyle(fontSize: 12, color: glass.textMuted),
        ),
        if (errorText != null) ...[
          const SizedBox(height: 10),
          _IosAuthErrorBanner(message: errorText),
        ],
        const SizedBox(height: 16),
        _IosAuthPrimaryButton(
          key: const ValueKey('vibe-ios-auth-invite-submit'),
          label: l10n.authInviteSubmit,
          loading: _busy,
          onPressed: _busy ? null : _submitInviteGate,
        ),
        const SizedBox(height: 8),
        Center(
          child: SizedBox(
            height: 44,
            child: TextButton(
              key: const ValueKey('vibe-ios-auth-invite-back'),
              onPressed: _busy
                  ? null
                  : () => setState(() {
                        _step = _IosAuthStep.phoneEntry;
                        _errorBuilder = null;
                      }),
              child: Text(
                l10n.authInviteBackToPhone,
                style: TextStyle(fontSize: 13, color: glass.textSecondary),
              ),
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildOtpVerifyStep(VibeGlassTheme glass, VibeStrings l10n) {
    final errorText = _errorBuilder?.call(l10n);
    final code = _otpController.text.replaceAll(RegExp(r'[^0-9]'), '');
    final activeIndex = code.length.clamp(0, _config.codeLength - 1);
    final slotBg = _slotBackground(glass);

    return Column(
      key: const ValueKey('vibe-ios-auth-step-otp'),
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _buildHeader(
          glass,
          title: l10n.authOtpTitle,
          subtitle: l10n.authOtpSentTo(_maskedPhone),
        ),
        const SizedBox(height: 20),

        // 6-slot large OTP boxes backed by a real oneTimeCode TextField so
        // iOS SMS AutoFill populates all 6 digits cleanly.
        GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: () => _otpFocus.requestFocus(),
          child: SizedBox(
            height: 54,
            child: Stack(
              alignment: Alignment.center,
              children: [
                Row(
                  children: List.generate(_config.codeLength, (i) {
                    final char = i < code.length ? code[i] : '';
                    final focused = _otpFocus.hasFocus && i == activeIndex;
                    final borderColor = errorText != null
                        ? glass.coral
                        : (focused
                            ? glass.brandOrbitStart
                            : (char.isNotEmpty
                                ? glass.brandOrbitStart.withAlpha(110)
                                : glass.glassBorderOuter));
                    return Expanded(
                      child: Padding(
                        padding: EdgeInsets.only(
                          right: i == _config.codeLength - 1 ? 0 : 7,
                        ),
                        child: AnimatedContainer(
                          duration: const Duration(milliseconds: 110),
                          height: 54,
                          alignment: Alignment.center,
                          decoration: BoxDecoration(
                            color: slotBg,
                            borderRadius: BorderRadius.circular(14),
                            border: Border.all(
                              color: borderColor,
                              width: focused || errorText != null ? 1.7 : 1.1,
                            ),
                          ),
                          child: Text(
                            char,
                            style: glass.monoStyle(
                              fontSize: 22,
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
                      key: const ValueKey('vibe-ios-otp-field'),
                      controller: _otpController,
                      focusNode: _otpFocus,
                      enabled: !_busy,
                      keyboardType: TextInputType.number,
                      autofillHints: const [AutofillHints.oneTimeCode],
                      maxLength: _config.codeLength,
                      showCursor: false,
                      inputFormatters: [
                        FilteringTextInputFormatter.digitsOnly,
                        LengthLimitingTextInputFormatter(_config.codeLength),
                      ],
                      decoration: const InputDecoration(
                        counterText: '',
                        border: InputBorder.none,
                        contentPadding: EdgeInsets.zero,
                      ),
                      onChanged: (val) {
                        setState(() {
                          if (_errorBuilder != null) _errorBuilder = null;
                        });
                        final digits = val.replaceAll(RegExp(r'[^0-9]'), '');
                        if (digits.length == _config.codeLength) {
                          _submitLogin(digits);
                        }
                      },
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 8),
        Text(
          l10n.iosAuthOtpAutoFillHint,
          textAlign: TextAlign.center,
          style: TextStyle(fontSize: 11.5, color: glass.textMuted),
        ),
        const SizedBox(height: 12),

        Center(
          child: _cooldownSeconds > 0
              ? Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                  decoration: BoxDecoration(
                    color: glass.divider,
                    borderRadius: BorderRadius.circular(999),
                  ),
                  child: Text(
                    l10n.authOtpResendCountdown(_cooldownSeconds),
                    style: glass.monoStyle(fontSize: 12, color: glass.textMuted),
                  ),
                )
              : SizedBox(
                  height: 44,
                  child: TextButton(
                    key: const ValueKey('vibe-ios-auth-resend-btn'),
                    onPressed: _busy ? null : () => _requestSms(),
                    style: TextButton.styleFrom(
                      backgroundColor: glass.brandSoft,
                      foregroundColor: glass.brandOrbitStart,
                      padding: const EdgeInsets.symmetric(horizontal: 16),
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
        ),

        if (errorText != null) ...[
          const SizedBox(height: 10),
          _IosAuthErrorBanner(message: errorText),
        ],

        if (_pendingCaptcha != null) ...[
          const SizedBox(height: 10),
          VibeIosSliderCaptchaCard(
            key: ValueKey(
              'vibe-ios-otp-captcha-${_pendingCaptcha!.challengeId}-$_captchaAttempt',
            ),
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

        const SizedBox(height: 16),
        _IosAuthPrimaryButton(
          key: const ValueKey('vibe-ios-auth-otp-submit'),
          label: l10n.authOtpSubmit,
          loading: _busy,
          onPressed: _busy ? null : () => _submitLogin(_otpController.text),
        ),
        const SizedBox(height: 8),
        Center(
          child: SizedBox(
            height: 44,
            child: TextButton(
              key: const ValueKey('vibe-ios-auth-change-phone'),
              onPressed: _busy
                  ? null
                  : () => setState(() {
                        _step = _IosAuthStep.phoneEntry;
                        _errorBuilder = null;
                        _pendingCaptcha = null;
                      }),
              child: Text(
                l10n.authChangePhoneButton,
                style: TextStyle(fontSize: 13, color: glass.textSecondary),
              ),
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
      key: const ValueKey('vibe-ios-auth-step-onboarding'),
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Center(
          child: Container(
            width: 58,
            height: 58,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              gradient: glass.orbitGradient,
            ),
            alignment: Alignment.center,
            child: Text(
              initials,
              style: TextStyle(
                fontSize: 21,
                fontWeight: FontWeight.w700,
                color: glass.isDark ? const Color(0xFF0F172A) : Colors.white,
              ),
            ),
          ),
        ),
        const SizedBox(height: 14),
        Text(
          l10n.authOnboardingTitle,
          textAlign: TextAlign.center,
          style: TextStyle(
            fontSize: 20,
            fontWeight: FontWeight.w700,
            color: glass.textPrimary,
          ),
        ),
        const SizedBox(height: 5),
        Text(
          l10n.iosAuthOnboardingSubtitle,
          textAlign: TextAlign.center,
          style: TextStyle(fontSize: 13, color: glass.textSecondary),
        ),
        const SizedBox(height: 18),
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
          height: 48,
          padding: const EdgeInsets.symmetric(horizontal: 14),
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: slotBg,
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: glass.glassBorderOuter),
          ),
          child: TextField(
            key: const ValueKey('vibe-ios-onboarding-nickname'),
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
              filled: false,
              border: InputBorder.none,
              enabledBorder: InputBorder.none,
              focusedBorder: InputBorder.none,
              hintText: l10n.authOnboardingNicknameHint,
              hintStyle: TextStyle(fontSize: 13.5, color: glass.textMuted),
            ),
          ),
        ),
        const SizedBox(height: 12),
        Text(
          l10n.iosAuthOnboardingDeviceLabel,
          style: TextStyle(
            fontSize: 12.5,
            fontWeight: FontWeight.w600,
            color: glass.textSecondary,
          ),
        ),
        const SizedBox(height: 6),
        Container(
          height: 48,
          padding: const EdgeInsets.symmetric(horizontal: 14),
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: slotBg,
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: glass.glassBorderOuter),
          ),
          child: TextField(
            key: const ValueKey('vibe-ios-onboarding-device-name'),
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
              filled: false,
              border: InputBorder.none,
              enabledBorder: InputBorder.none,
              focusedBorder: InputBorder.none,
              hintText: l10n.iosAuthOnboardingDeviceHint,
              hintStyle: TextStyle(fontSize: 13.5, color: glass.textMuted),
            ),
            onSubmitted: (_) => _submitOnboarding(),
          ),
        ),
        if (errorText != null) ...[
          const SizedBox(height: 10),
          _IosAuthErrorBanner(message: errorText),
        ],
        const SizedBox(height: 18),
        _IosAuthPrimaryButton(
          key: const ValueKey('vibe-ios-onboarding-submit'),
          label: l10n.authOnboardingSubmit,
          loading: _busy,
          onPressed: _busy ? null : _submitOnboarding,
        ),
      ],
    );
  }
}

/// Touch-friendly inline slider captcha card for `428 CAPTCHA_REQUIRED`
/// (zero `BackdropFilter`, `>= 44pt` track & thumb).
class VibeIosSliderCaptchaCard extends StatefulWidget {
  const VibeIosSliderCaptchaCard({
    super.key,
    required this.challenge,
    required this.onCompleted,
    this.busy = false,
  });

  final VibeCaptchaChallenge challenge;
  final void Function(double ratio, int durationMs) onCompleted;
  final bool busy;

  @override
  State<VibeIosSliderCaptchaCard> createState() =>
      _VibeIosSliderCaptchaCardState();
}

class _VibeIosSliderCaptchaCardState extends State<VibeIosSliderCaptchaCard> {
  static const double _thumbWidth = 48;
  static const double _trackHeight = 46;

  double _dragX = 0;
  double _dragOriginGlobalX = 0;
  double _dragOriginX = 0;
  DateTime? _dragStart;
  bool _submitted = false;

  @override
  void didUpdateWidget(covariant VibeIosSliderCaptchaCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.challenge.challengeId != widget.challenge.challengeId ||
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
      key: const ValueKey('vibe-ios-captcha-card'),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: glass.isDark
            ? const Color.fromRGBO(14, 19, 32, 0.58)
            : const Color.fromRGBO(243, 246, 252, 0.94),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: glass.glassBorderOuter),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Icon(
                Icons.verified_user_outlined,
                size: 16,
                color: glass.brandOrbitStart,
              ),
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
              final trackWidth =
                  math.max(constraints.maxWidth, _thumbWidth + 1);
              final maxDrag = math.max(1.0, trackWidth - _thumbWidth);
              final clampedX = _dragX.clamp(0.0, maxDrag);
              final targetX =
                  (widget.challenge.targetRatio * maxDrag).clamp(0.0, maxDrag);
              final currentRatio = (clampedX / maxDrag).clamp(0.0, 1.0);
              final isAligned = _dragX > 0 &&
                  (currentRatio - widget.challenge.targetRatio).abs() <= 0.06;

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
                    Container(
                      width: clampedX + _thumbWidth / 2,
                      height: _trackHeight,
                      decoration: BoxDecoration(
                        color: isAligned ? glass.mintSoft : glass.brandSoft,
                        borderRadius: BorderRadius.circular(11),
                      ),
                    ),
                    Positioned(
                      left: targetX,
                      top: 3,
                      bottom: 3,
                      child: Container(
                        key: const ValueKey('vibe-ios-captcha-target-slot'),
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
                            width: isAligned ? 1.8 : 1.4,
                          ),
                        ),
                      ),
                    ),
                    Center(
                      child: IgnorePointer(
                        child: Text(
                          widget.busy
                              ? l10n.authCaptchaVerifying
                              : (isAligned
                                  ? l10n.authCaptchaRelease
                                  : l10n.authCaptchaDragHint),
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w500,
                            color: isAligned ? glass.mint : glass.textMuted,
                          ),
                        ),
                      ),
                    ),
                    Positioned(
                      left: clampedX,
                      top: 2,
                      bottom: 2,
                      child: GestureDetector(
                        key: const ValueKey('vibe-ios-captcha-thumb'),
                        onHorizontalDragStart: (widget.busy || _submitted)
                            ? null
                            : (details) {
                                _dragStart = DateTime.now();
                                _dragOriginGlobalX = details.globalPosition.dx;
                                _dragOriginX = _dragX;
                              },
                        onHorizontalDragUpdate: (widget.busy || _submitted)
                            ? null
                            : (details) {
                                final delta = details.globalPosition.dx -
                                    _dragOriginGlobalX;
                                setState(() {
                                  _dragX =
                                      (_dragOriginX + delta).clamp(0.0, maxDrag);
                                });
                              },
                        onHorizontalDragEnd: (widget.busy || _submitted)
                            ? null
                            : (_) {
                                final ratio =
                                    (_dragX / maxDrag).clamp(0.0, 1.0);
                                final elapsedMs = _dragStart == null
                                    ? 420
                                    : DateTime.now()
                                        .difference(_dragStart!)
                                        .inMilliseconds;
                                final durationMs = elapsedMs < 180
                                    ? 320
                                    : elapsedMs;
                                setState(() => _submitted = true);
                                widget.onCompleted(ratio, durationMs);
                              },
                        child: Container(
                          width: _thumbWidth,
                          decoration: BoxDecoration(
                            gradient: glass.primaryCtaGradient,
                            borderRadius: BorderRadius.circular(10),
                          ),
                          alignment: Alignment.center,
                          child: Icon(
                            Icons.double_arrow_rounded,
                            size: 18,
                            color: glass.primaryCtaFg,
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

class _IosAuthErrorBanner extends StatelessWidget {
  const _IosAuthErrorBanner({required this.message});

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
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(Icons.error_outline_rounded, size: 16, color: glass.coral),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              message,
              style: TextStyle(
                fontSize: 12.5,
                height: 1.4,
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

class _IosAuthPrimaryButton extends StatelessWidget {
  const _IosAuthPrimaryButton({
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
    return GestureDetector(
      onTap: enabled ? onPressed : null,
      child: Container(
        height: 48,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          gradient: enabled ? glass.primaryCtaGradient : null,
          color: enabled ? null : glass.surfaceInset,
          borderRadius: BorderRadius.circular(14),
          border: enabled
              ? Border.all(
                  color: glass.isDark
                      ? const Color.fromRGBO(255, 255, 255, 0.35)
                      : glass.primaryCtaTopHighlight,
                  width: 0.75,
                )
              : Border.all(color: glass.divider, width: 0.75),
          boxShadow: enabled
              ? [
                  BoxShadow(
                    color: glass.glassShadow,
                    blurRadius: 14,
                    offset: const Offset(0, 5),
                  ),
                ]
              : null,
        ),
        child: loading
            ? SizedBox(
                width: 20,
                height: 20,
                child: CircularProgressIndicator(
                  strokeWidth: 2.2,
                  valueColor: AlwaysStoppedAnimation<Color>(glass.primaryCtaFg),
                ),
              )
            : Text(
                label,
                style: TextStyle(
                  fontSize: 15,
                  fontWeight: FontWeight.w700,
                  color: enabled ? glass.primaryCtaFg : glass.textMuted,
                ),
              ),
      ),
    );
  }
}
