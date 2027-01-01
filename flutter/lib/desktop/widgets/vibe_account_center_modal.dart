import 'dart:async';
import 'dart:ui';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_hbb/common/vibe_auth_service.dart';
import 'package:flutter_hbb/common/vibe_glass/vibe_glass_dialogs.dart';
import 'package:flutter_hbb/common/vibe_glass/vibe_glass_form_dialogs.dart';
import 'package:flutter_hbb/common/vibe_glass/vibe_glass_theme.dart';
import 'package:flutter_hbb/common/vibe_glass/vibe_glass_widgets.dart';
import 'package:flutter_hbb/common/vibe_l10n/vibe_l10n.dart';
import 'package:flutter_hbb/desktop/widgets/vibe_auth_modal.dart';

enum _AccountSubView {
  main,
  rebindPhone,
  deleteAccount,
}

/// Presents the Liquid Glass Account & Device Center modal (`U04`).
Future<void> showVibeAccountCenterModal(
  BuildContext context, {
  required VibeAuthService authService,
  bool initialCreateInvite = false,
  bool initialOpenPassCreator = false,
  VoidCallback? onDevicesMutated,
  VoidCallback? onSignedOut,
}) {
  final isDark = Theme.of(context).brightness == Brightness.dark;
  final l10n = context.vibeL10n;
  return showGeneralDialog<void>(
    context: context,
    barrierDismissible: true,
    barrierLabel: l10n.accountBarrierLabel,
    barrierColor: Colors.black.withAlpha(isDark ? 145 : 75),
    transitionDuration: const Duration(milliseconds: 180),
    pageBuilder: (ctx, animation, secondaryAnimation) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(20),
          child: VibeAccountCenterModal(
            authService: authService,
            initialCreateInvite: initialCreateInvite,
            initialOpenPassCreator: initialOpenPassCreator,
            onDevicesMutated: onDevicesMutated,
            onSignedOut: onSignedOut,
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

class VibeAccountCenterModal extends StatefulWidget {
  const VibeAccountCenterModal({
    super.key,
    required this.authService,
    this.initialCreateInvite = false,
    this.initialOpenPassCreator = false,
    this.onDevicesMutated,
    this.onSignedOut,
  });

  final VibeAuthService authService;
  final bool initialCreateInvite;
  final bool initialOpenPassCreator;
  final VoidCallback? onDevicesMutated;
  final VoidCallback? onSignedOut;

  @override
  State<VibeAccountCenterModal> createState() => _VibeAccountCenterModalState();
}

class _VibeAccountCenterModalState extends State<VibeAccountCenterModal> {
  _AccountSubView _subView = _AccountSubView.main;

  bool _loadingDevices = true;
  bool _busy = false;
  String Function(VibeStrings l10n)? _bannerErrorBuilder;
  String Function(VibeStrings l10n)? _bannerSuccessBuilder;

  List<VibeAccountDevice> _devices = const [];
  int _maxDevices = 5;
  int _boundCount = 0;
  int _serverTime = 0;

  // Inline nickname editing
  bool _editingNickname = false;
  final TextEditingController _nicknameController = TextEditingController();

  // Admin invite creator
  bool _showCreateInvite = false;
  int _inviteMaxUses = 1;
  int _inviteExpiresDays = 30;
  final TextEditingController _inviteNoteController = TextEditingController();

  // Admin VIP access pass creator
  bool _showCreatePass = false;
  int _passMaxUses = 5;
  int _passExpiresDays = 14;
  final TextEditingController _passNameController = TextEditingController();
  final TextEditingController _passNoteController = TextEditingController();
  VibeIssuedAccessPass? _recentlyIssuedPass;

  // Phone rebind sub-flow
  int _rebindStep = 1; // 1 = verify old, 2 = bind new
  String _rebindTicket = '';
  bool _rebindRevokeOthers = false;
  final TextEditingController _rebindOldCodeController = TextEditingController();
  final TextEditingController _rebindNewPhoneController =
      TextEditingController();
  final TextEditingController _rebindNewCodeController = TextEditingController();

  // Delete account sub-flow
  bool _deleteConfirmed = false;
  final TextEditingController _deleteCodeController = TextEditingController();

  // Per-scene SMS cooldowns & inline captcha state for rebind / delete sub-flows
  int _oldCodeCooldown = 0;
  int _newCodeCooldown = 0;
  int _deleteCodeCooldown = 0;
  Timer? _smsCooldownTimer;
  VibeCaptchaChallenge? _pendingCaptcha;
  String? _captchaScene;
  int _captchaAttempt = 0;
  bool _submittingCaptcha = false;
  bool _closingForAuthExpiry = false;

  @override
  void initState() {
    super.initState();
    _showCreateInvite = widget.initialCreateInvite;
    _showCreatePass = widget.initialOpenPassCreator;
    widget.authService.addListener(_onAuthChanged);
    _loadInitialData();
  }

  @override
  void dispose() {
    widget.authService.removeListener(_onAuthChanged);
    _smsCooldownTimer?.cancel();
    _smsCooldownTimer = null;
    _nicknameController.dispose();
    _inviteNoteController.dispose();
    _passNameController.dispose();
    _passNoteController.dispose();
    _rebindOldCodeController.dispose();
    _rebindNewPhoneController.dispose();
    _rebindNewCodeController.dispose();
    _deleteCodeController.dispose();
    super.dispose();
  }

  void _onAuthChanged() {
    if (!mounted) return;
    if (widget.authService.currentUser == null && !_closingForAuthExpiry) {
      _closingForAuthExpiry = true;
      widget.onSignedOut?.call();
      setState(() {});
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) {
          Navigator.of(context).maybePop();
        }
      });
      return;
    }
    setState(() {});
  }

  Future<void> _loadInitialData() async {
    final user = widget.authService.currentUser;
    if (user != null) {
      _maxDevices = user.maxDevices;
      _boundCount = user.boundDevicesCount;
    }
    await _loadDevices();
    if (!mounted) return;
    if (widget.authService.isAdmin) {
      try {
        await widget.authService.fetchInvites();
      } catch (_) {}
      if (!mounted) return;
      try {
        await widget.authService.fetchAdminPasses();
      } catch (_) {}
    }
  }

  Future<void> _loadDevices() async {
    if (!mounted) return;
    setState(() => _loadingDevices = true);
    try {
      final resp = await widget.authService.fetchMyDevices();
      if (!mounted) return;
      setState(() {
        _devices = resp.devices;
        _maxDevices = resp.maxDevices;
        _boundCount = resp.boundCount;
        _serverTime = resp.serverTime;
      });
    } on VibeAuthException catch (e) {
      if (!mounted) return;
      if (e.isUnauthorized) {
        if (!_closingForAuthExpiry) {
          _closingForAuthExpiry = true;
          widget.onSignedOut?.call();
          Navigator.of(context).maybePop();
        }
        return;
      }
      setState(() => _bannerErrorBuilder = (s) => e.localizedMessage(s));
    } finally {
      if (mounted) setState(() => _loadingDevices = false);
    }
  }

  void _setFeedback({
    String Function(VibeStrings l10n)? success,
    String Function(VibeStrings l10n)? error,
  }) {
    if (!mounted) return;
    setState(() {
      _bannerSuccessBuilder = success;
      _bannerErrorBuilder = error;
    });
  }

  int _cooldownForScene(String scene) {
    switch (scene) {
      case 'bind_old':
        return _oldCodeCooldown;
      case 'bind_new':
        return _newCodeCooldown;
      case 'delete_account':
        return _deleteCodeCooldown;
      default:
        return 0;
    }
  }

  void _startCooldownForScene(String scene, int seconds) {
    if (!mounted) return;
    final safe = seconds > 0 ? seconds : 60;
    setState(() {
      if (scene == 'bind_old') {
        _oldCodeCooldown = safe;
      } else if (scene == 'bind_new') {
        _newCodeCooldown = safe;
      } else if (scene == 'delete_account') {
        _deleteCodeCooldown = safe;
      }
    });
    _smsCooldownTimer ??=
        Timer.periodic(const Duration(seconds: 1), (timer) {
      if (!mounted) {
        timer.cancel();
        _smsCooldownTimer = null;
        return;
      }
      setState(() {
        if (_oldCodeCooldown > 0) _oldCodeCooldown -= 1;
        if (_newCodeCooldown > 0) _newCodeCooldown -= 1;
        if (_deleteCodeCooldown > 0) _deleteCodeCooldown -= 1;
      });
      if (_oldCodeCooldown == 0 &&
          _newCodeCooldown == 0 &&
          _deleteCodeCooldown == 0) {
        timer.cancel();
        _smsCooldownTimer = null;
      }
    });
  }

  void _clearPendingCaptcha() {
    _pendingCaptcha = null;
    _captchaScene = null;
  }

  Future<void> _saveNickname() async {
    final trimmed = _nicknameController.text.trim();
    if (trimmed.length < 2 || trimmed.length > 24) {
      _setFeedback(error: (s) => s.authErrNicknameLength);
      return;
    }
    setState(() {
      _busy = true;
      _bannerErrorBuilder = null;
      _bannerSuccessBuilder = null;
    });
    try {
      await widget.authService.updateProfile(displayName: trimmed);
      if (!mounted) return;
      setState(() {
        _editingNickname = false;
        _bannerSuccessBuilder = (s) => s.accountNicknameUpdated;
      });
    } on VibeAuthException catch (e) {
      if (!mounted) return;
      _setFeedback(error: (s) => e.localizedMessage(s));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _togglePasswordless(bool enabled) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _bannerErrorBuilder = null;
      _bannerSuccessBuilder = null;
    });
    try {
      await widget.authService.updateProfile(allowPasswordless: enabled);
      if (!mounted) return;
      _setFeedback(
        success: (s) => enabled
            ? s.accountPasswordlessEnabled
            : s.accountPasswordlessDisabled,
      );
    } on VibeAuthException catch (e) {
      if (!mounted) return;
      _setFeedback(error: (s) => e.localizedMessage(s));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _confirmAndRemoveDevice(VibeAccountDevice device) async {
    final l10n = context.vibeL10n;
    final confirmed = await _showConfirmDialog(
      title: l10n.accountRemoveDeviceTitle,
      message: l10n.accountRemoveDeviceConfirmMsg(device.displayTitle),
      confirmLabel: l10n.accountRemoveDeviceConfirmBtn,
      destructive: true,
    );
    if (confirmed != true || !mounted) return;

    setState(() {
      _busy = true;
      _bannerErrorBuilder = null;
      _bannerSuccessBuilder = null;
    });
    try {
      await widget.authService.removeDevice(device.deviceId);
      if (!mounted) return;
      await _loadDevices();
      if (!mounted) return;
      widget.onDevicesMutated?.call();
      _setFeedback(
        success: (s) => s.accountDeviceRemoved(device.displayTitle),
      );
    } on VibeAuthException catch (e) {
      if (!mounted) return;
      _setFeedback(error: (s) => e.localizedMessage(s));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _bindCurrentDevice() async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _bannerErrorBuilder = null;
      _bannerSuccessBuilder = null;
    });
    try {
      await widget.authService.bindCurrentDevice();
      if (!mounted) return;
      await _loadDevices();
      if (!mounted) return;
      widget.onDevicesMutated?.call();
      _setFeedback(success: (s) => s.accountCurrentDeviceBound);
    } on VibeAuthException catch (e) {
      if (!mounted) return;
      _setFeedback(error: (s) => e.localizedMessage(s));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _confirmAndRevokeOthers() async {
    final l10n = context.vibeL10n;
    final confirmed = await _showConfirmDialog(
      title: l10n.accountRevokeOthersTitle,
      message: l10n.accountRevokeOthersConfirmMsg,
      confirmLabel: l10n.accountRevokeOthersTitle,
      destructive: true,
    );
    if (confirmed != true || !mounted) return;

    setState(() {
      _busy = true;
      _bannerErrorBuilder = null;
      _bannerSuccessBuilder = null;
    });
    try {
      await widget.authService.revokeOtherSessions();
      if (!mounted) return;
      await _loadDevices();
      if (!mounted) return;
      widget.onDevicesMutated?.call();
      _setFeedback(success: (s) => s.accountRevokeOthersSuccess);
    } on VibeAuthException catch (e) {
      if (!mounted) return;
      _setFeedback(error: (s) => e.localizedMessage(s));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _handleCreateInvite() async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _bannerErrorBuilder = null;
      _bannerSuccessBuilder = null;
    });
    try {
      final created = await widget.authService.createInvite(
        maxUses: _inviteMaxUses,
        note: _inviteNoteController.text.trim(),
        expiresInDays: _inviteExpiresDays,
      );
      if (!mounted) return;
      _inviteNoteController.clear();
      setState(() {
        _showCreateInvite = false;
        _bannerSuccessBuilder =
            (s) => s.accountInviteCreated(created.formattedCode);
      });
    } on VibeAuthException catch (e) {
      if (!mounted) return;
      _setFeedback(error: (s) => e.localizedMessage(s));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _handleRevokeInvite(VibeInviteItem item) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _bannerErrorBuilder = null;
      _bannerSuccessBuilder = null;
    });
    try {
      await widget.authService.revokeInvite(item.code);
      if (!mounted) return;
      _setFeedback(success: (s) => s.accountInviteRevoked(item.formattedCode));
    } on VibeAuthException catch (e) {
      if (!mounted) return;
      _setFeedback(error: (s) => e.localizedMessage(s));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _copyInvite(VibeInviteItem item) async {
    await Clipboard.setData(ClipboardData(text: item.formattedCode));
    if (!mounted) return;
    _setFeedback(
      success: (s) => s.workbenchToastInviteCopied(item.formattedCode),
    );
  }

  Future<void> _handleCreatePass() async {
    if (_busy) return;
    final displayName = _passNameController.text.trim();
    if (displayName.isEmpty || displayName.length > 24) {
      _setFeedback(error: (s) => s.accountAdminPassNameRequired);
      return;
    }
    setState(() {
      _busy = true;
      _bannerErrorBuilder = null;
      _bannerSuccessBuilder = null;
    });
    try {
      final issued = await widget.authService.createAdminPass(
        displayName: displayName,
        maxUses: _passMaxUses,
        expiresInDays: _passExpiresDays,
        note: _passNoteController.text.trim(),
      );
      if (!mounted) return;
      _passNameController.clear();
      _passNoteController.clear();
      setState(() {
        _showCreatePass = false;
        _recentlyIssuedPass = issued;
        _bannerSuccessBuilder =
            (s) => s.accountAdminPassIssuedTitle(issued.pass.displayName);
      });
    } on VibeAuthException catch (e) {
      if (!mounted) return;
      _setFeedback(error: (s) => e.localizedMessage(s));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _handleReissuePass(VibeAccessPassItem item) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _bannerErrorBuilder = null;
      _bannerSuccessBuilder = null;
    });
    try {
      final issued = await widget.authService.reissueAdminPass(
        passId: item.id,
        reactivateUser: item.isDisabled,
      );
      if (!mounted) return;
      setState(() {
        _recentlyIssuedPass = issued;
        _bannerSuccessBuilder =
            (s) => s.accountAdminPassIssuedTitle(issued.pass.displayName);
      });
    } on VibeAuthException catch (e) {
      if (!mounted) return;
      _setFeedback(error: (s) => e.localizedMessage(s));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _handleDisablePass(VibeAccessPassItem item) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _bannerErrorBuilder = null;
      _bannerSuccessBuilder = null;
    });
    try {
      await widget.authService.revokeAdminPass(item.id, revokeSessions: false);
      if (!mounted) return;
      setState(() {
        if (_recentlyIssuedPass?.pass.id == item.id) {
          _recentlyIssuedPass = null;
        }
        _bannerSuccessBuilder =
            (s) => s.accountAdminPassDisabledToast(item.displayName);
      });
    } on VibeAuthException catch (e) {
      if (!mounted) return;
      _setFeedback(error: (s) => e.localizedMessage(s));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _confirmAndRevokePassAll(VibeAccessPassItem item) async {
    final l10n = context.vibeL10n;
    final confirmed = await _showConfirmDialog(
      title: l10n.accountAdminPassRevokeAllTitle,
      message: l10n.accountAdminPassRevokeAllConfirmMsg(item.displayName),
      confirmLabel: l10n.accountAdminPassRevokeAllConfirmBtn,
      destructive: true,
    );
    if (confirmed != true || !mounted) return;

    setState(() {
      _busy = true;
      _bannerErrorBuilder = null;
      _bannerSuccessBuilder = null;
    });
    try {
      await widget.authService.revokeAdminPass(item.id, revokeSessions: true);
      if (!mounted) return;
      setState(() {
        if (_recentlyIssuedPass?.pass.userId == item.userId) {
          _recentlyIssuedPass = null;
        }
        _bannerSuccessBuilder =
            (s) => s.accountAdminPassRevokedAllToast(item.displayName);
      });
    } on VibeAuthException catch (e) {
      if (!mounted) return;
      _setFeedback(error: (s) => e.localizedMessage(s));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _copyIssuedShareText(
    VibeIssuedAccessPass issued,
    VibeStrings l10n,
  ) async {
    final text = l10n.accountAdminPassShareTemplate(
      issued.pass.displayName,
      issued.activateUrl,
      issued.formattedCode,
    );
    await Clipboard.setData(ClipboardData(text: text));
    if (!mounted) return;
    _setFeedback(success: (s) => s.accountAdminPassCopiedShareToast);
  }

  Future<void> _copyIssuedLink(VibeIssuedAccessPass issued) async {
    await Clipboard.setData(ClipboardData(text: issued.activateUrl));
    if (!mounted) return;
    _setFeedback(success: (s) => s.accountAdminPassCopiedLinkToast);
  }

  Future<void> _copyIssuedCode(VibeIssuedAccessPass issued) async {
    await Clipboard.setData(ClipboardData(text: issued.formattedCode));
    if (!mounted) return;
    _setFeedback(success: (s) => s.accountAdminPassCopiedCodeToast);
  }

  Future<void> _sendAccountSms({
    required String phone,
    required String scene,
    required String Function(VibeStrings l10n) successMessageBuilder,
    VibeCaptchaSubmission? captcha,
  }) async {
    if (_busy || _submittingCaptcha) return;
    if (captcha == null && _cooldownForScene(scene) > 0) return;
    setState(() {
      _busy = true;
      if (captcha != null) {
        _submittingCaptcha = true;
      }
      _bannerErrorBuilder = null;
      _bannerSuccessBuilder = null;
    });
    try {
      final res = await widget.authService.sendSms(
        phone: phone,
        scene: scene,
        captcha: captcha,
      );
      if (!mounted) return;
      _startCooldownForScene(scene, res.cooldownSeconds);
      setState(() {
        _clearPendingCaptcha();
        _bannerSuccessBuilder = successMessageBuilder;
        _bannerErrorBuilder = null;
      });
    } on VibeAuthException catch (e) {
      if (!mounted) return;
      if (e.isCaptchaRequired) {
        try {
          final challenge = await widget.authService.createCaptcha();
          if (!mounted) return;
          setState(() {
            _pendingCaptcha = challenge;
            _captchaScene = scene;
            _captchaAttempt += 1;
            _bannerErrorBuilder =
                captcha != null ? (s) => s.authErrCaptchaFailed : null;
          });
        } on VibeAuthException catch (ce) {
          if (!mounted) return;
          setState(() {
            _clearPendingCaptcha();
            _bannerErrorBuilder = (s) => ce.localizedMessage(s);
          });
        } catch (_) {
          if (!mounted) return;
          setState(() {
            _clearPendingCaptcha();
            _bannerErrorBuilder = (s) => s.authErrGeneric;
          });
        }
        return;
      }
      if (e.isRateLimited &&
          e.retryAfter != null &&
          e.retryAfter! > 0 &&
          e.retryAfter! <= 120) {
        _startCooldownForScene(scene, e.retryAfter!);
      }
      setState(() {
        if (captcha != null) {
          _clearPendingCaptcha();
        }
        _bannerErrorBuilder = (s) => e.localizedMessage(s);
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        if (captcha != null) {
          _clearPendingCaptcha();
        }
        _bannerErrorBuilder = (s) => s.authErrGeneric;
      });
    } finally {
      if (mounted) {
        setState(() {
          _busy = false;
          _submittingCaptcha = false;
        });
      }
    }
  }

  // --- Phone rebind flow ---
  Future<void> _sendOldPhoneSms({VibeCaptchaSubmission? captcha}) async {
    await _sendAccountSms(
      phone: '',
      scene: 'bind_old',
      successMessageBuilder: (s) => s.accountOldSmsSent,
      captcha: captcha,
    );
  }

  Future<void> _verifyRebindOldCode() async {
    final code = _rebindOldCodeController.text.replaceAll(RegExp(r'[^0-9]'), '');
    if (code.length != 6) {
      _setFeedback(error: (s) => s.authErrCodeLength(6));
      return;
    }
    setState(() {
      _busy = true;
      _bannerErrorBuilder = null;
      _bannerSuccessBuilder = null;
    });
    try {
      final ticket = await widget.authService.verifyOldPhone(code);
      if (!mounted) return;
      setState(() {
        _rebindTicket = ticket;
        _rebindStep = 2;
        _oldCodeCooldown = 0;
        _clearPendingCaptcha();
        _bannerSuccessBuilder = (s) => s.accountOldPhoneVerified;
      });
    } on VibeAuthException catch (e) {
      if (!mounted) return;
      _setFeedback(error: (s) => e.localizedMessage(s));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _sendNewPhoneSms({VibeCaptchaSubmission? captcha}) async {
    final phone = normalizeChinaPhone(_rebindNewPhoneController.text);
    if (!isValidChinaPhone(phone)) {
      _setFeedback(error: (s) => s.authErrInvalidPhone);
      return;
    }
    await _sendAccountSms(
      phone: phone,
      scene: 'bind_new',
      successMessageBuilder: (s) => s.accountNewSmsSent,
      captcha: captcha,
    );
  }

  Future<void> _confirmRebindNewPhone() async {
    final phone = normalizeChinaPhone(_rebindNewPhoneController.text);
    final code = _rebindNewCodeController.text.replaceAll(RegExp(r'[^0-9]'), '');
    if (!isValidChinaPhone(phone)) {
      _setFeedback(error: (s) => s.authErrInvalidPhone);
      return;
    }
    if (code.length != 6) {
      _setFeedback(error: (s) => s.authErrCodeLength(6));
      return;
    }
    setState(() {
      _busy = true;
      _bannerErrorBuilder = null;
      _bannerSuccessBuilder = null;
    });
    try {
      await widget.authService.changePhone(
        rebindTicket: _rebindTicket,
        newPhone: phone,
        code: code,
        revokeOthers: _rebindRevokeOthers,
      );
      if (!mounted) return;
      _resetRebindState();
      setState(() {
        _subView = _AccountSubView.main;
        _bannerSuccessBuilder = (s) => s.accountPhoneChanged;
      });
    } on VibeAuthException catch (e) {
      if (!mounted) return;
      _setFeedback(error: (s) => e.localizedMessage(s));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _resetRebindState() {
    _rebindStep = 1;
    _rebindTicket = '';
    _rebindRevokeOthers = false;
    _rebindOldCodeController.clear();
    _rebindNewPhoneController.clear();
    _rebindNewCodeController.clear();
    _oldCodeCooldown = 0;
    _newCodeCooldown = 0;
    _clearPendingCaptcha();
  }

  // --- Delete account flow ---
  Future<void> _sendDeleteSms({VibeCaptchaSubmission? captcha}) async {
    await _sendAccountSms(
      phone: '',
      scene: 'delete_account',
      successMessageBuilder: (s) => s.accountDeleteSmsSent,
      captcha: captcha,
    );
  }

  Future<void> _confirmDeleteAccount() async {
    final code = _deleteCodeController.text.replaceAll(RegExp(r'[^0-9]'), '');
    if (code.length != 6) {
      _setFeedback(error: (s) => s.authErrCodeLength(6));
      return;
    }
    if (!_deleteConfirmed) {
      _setFeedback(error: (s) => s.accountDeleteConfirmRequired);
      return;
    }
    setState(() {
      _busy = true;
      _bannerErrorBuilder = null;
      _bannerSuccessBuilder = null;
    });
    try {
      await widget.authService.deleteAccount(code: code);
      if (!mounted) return;
      if (!_closingForAuthExpiry) {
        _closingForAuthExpiry = true;
        widget.onSignedOut?.call();
        Navigator.of(context).maybePop();
      }
    } on VibeAuthException catch (e) {
      if (!mounted) return;
      _setFeedback(error: (s) => e.localizedMessage(s));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _handleLogout() async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await widget.authService.logout();
      if (!mounted) return;
      if (!_closingForAuthExpiry) {
        _closingForAuthExpiry = true;
        widget.onSignedOut?.call();
        Navigator.of(context).maybePop();
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<bool?> _showConfirmDialog({
    required String title,
    required String message,
    required String confirmLabel,
    bool destructive = false,
  }) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return showGeneralDialog<bool>(
      context: context,
      barrierDismissible: true,
      barrierLabel: title,
      barrierColor: Colors.black.withAlpha(isDark ? 145 : 75),
      transitionDuration: const Duration(milliseconds: 140),
      pageBuilder: (ctx, animation, secondaryAnimation) =>
          VibeGlassConfirmDialog(
        title: title,
        message: message,
        icon: destructive
            ? Icons.warning_amber_rounded
            : Icons.help_outline_rounded,
        tone: destructive
            ? VibeGlassBadgeTone.coral
            : VibeGlassBadgeTone.neutral,
        cancelLabel: ctx.vibeL10n.commonCancel,
        confirmLabel: confirmLabel,
        confirmVariant: destructive
            ? VibeGlassButtonVariant.danger
            : VibeGlassButtonVariant.primary,
        confirmKey: const ValueKey('vibe-confirm-dialog-ok'),
        onCancel: () => Navigator.of(ctx).pop(false),
        onConfirm: () => Navigator.of(ctx).pop(true),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final glass = VibeGlassTheme.of(context);
    final l10n = context.vibeL10n;
    final user = widget.authService.currentUser;
    if (user == null) {
      return const SizedBox.shrink();
    }
    final bannerError = _bannerErrorBuilder?.call(l10n);
    final bannerSuccess = _bannerSuccessBuilder?.call(l10n);

    final surfaceColor = glass.isDark
        ? const Color.fromRGBO(22, 25, 34, 0.96)
        : const Color.fromRGBO(255, 255, 255, 0.96);

    return Material(
      type: MaterialType.transparency,
      child: ConstrainedBox(
        constraints: const BoxConstraints(
          maxWidth: 780,
          minWidth: 340,
          maxHeight: 680,
        ),
        child: SizedBox(
          width: 740,
          child: DecoratedBox(
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(28),
              border: Border.all(color: glass.glassBorderOuter, width: 1),
              boxShadow: [
                BoxShadow(
                  color: glass.isDark
                      ? const Color.fromRGBO(2, 6, 23, 0.58)
                      : const Color.fromRGBO(15, 23, 42, 0.14),
                  blurRadius: 36,
                  offset: const Offset(0, 18),
                ),
              ],
            ),
            child: ClipRRect(
              borderRadius: BorderRadius.circular(27.5),
              child: BackdropFilter(
                filter: ImageFilter.blur(sigmaX: 20, sigmaY: 20),
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    color: surfaceColor,
                    borderRadius: BorderRadius.circular(27.5),
                    border: Border.all(color: glass.glassBorderInner, width: 1),
                  ),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      _buildHeader(glass, l10n, user),
                      Divider(height: 1, color: glass.divider),
                      Flexible(
                        child: SingleChildScrollView(
                          padding: const EdgeInsets.fromLTRB(26, 20, 26, 20),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              if (bannerError != null) ...[
                                _FeedbackBanner(
                                  message: bannerError,
                                  isError: true,
                                ),
                                const SizedBox(height: 14),
                              ] else if (bannerSuccess != null) ...[
                                _FeedbackBanner(
                                  message: bannerSuccess,
                                  isError: false,
                                ),
                                const SizedBox(height: 14),
                              ],
                              if (_subView == _AccountSubView.main)
                                _buildMainContent(glass, l10n, user)
                              else if (_subView == _AccountSubView.rebindPhone)
                                _buildRebindPhoneView(glass, l10n, user)
                              else
                                _buildDeleteAccountView(glass, l10n, user),
                            ],
                          ),
                        ),
                      ),
                      if (_subView == _AccountSubView.main) ...[
                        Divider(height: 1, color: glass.divider),
                        _buildFooter(glass, l10n, user),
                      ],
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildHeader(
    VibeGlassTheme glass,
    VibeStrings l10n,
    VibeUserProfile user,
  ) {
    final initials = computeAvatarInitials(user.effectiveDisplayName);
    return Padding(
      padding: const EdgeInsets.fromLTRB(26, 22, 20, 18),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          Container(
            width: 52,
            height: 52,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              gradient: glass.primaryCtaGradient,
              boxShadow: [
                BoxShadow(
                  color: glass.isDark
                      ? const Color.fromRGBO(255, 255, 255, 0.10)
                      : const Color.fromRGBO(17, 19, 24, 0.18),
                  blurRadius: 12,
                  offset: const Offset(0, 4),
                ),
              ],
            ),
            alignment: Alignment.center,
            child: Text(
              initials,
              style: TextStyle(
                fontSize: 19,
                fontWeight: FontWeight.w700,
                color: glass.primaryCtaFg,
              ),
            ),
          ),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (_editingNickname)
                  Row(
                    children: [
                      Flexible(
                        child: Container(
                          height: 36,
                          padding: const EdgeInsets.symmetric(horizontal: 10),
                          alignment: Alignment.center,
                          decoration: BoxDecoration(
                            color: _slotBg(glass),
                            borderRadius: BorderRadius.circular(10),
                            border: Border.all(color: glass.brandOrbitStart),
                          ),
                          child: TextField(
                            key: const ValueKey('vibe-account-nickname-input'),
                            controller: _nicknameController,
                            autofocus: true,
                            maxLength: 24,
                            style: TextStyle(
                              fontSize: 14,
                              fontWeight: FontWeight.w600,
                              color: glass.textPrimary,
                            ),
                            decoration: const InputDecoration(
                              counterText: '',
                              isDense: true,
                              border: InputBorder.none,
                            ),
                            onSubmitted: (_) => _saveNickname(),
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      VibeGlassCapsule(
                        key: const ValueKey('vibe-account-nickname-save'),
                        label: l10n.commonSave,
                        textColor: glass.brandOrbitStart,
                        backgroundColor: glass.brandSoft,
                        borderColor: glass.brandOrbitStart.withAlpha(80),
                        padding: const EdgeInsets.symmetric(
                            horizontal: 12, vertical: 7),
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                        onPressed: _busy ? null : _saveNickname,
                      ),
                      const SizedBox(width: 6),
                      VibeGlassCapsule(
                        label: l10n.commonCancel,
                        padding: const EdgeInsets.symmetric(
                            horizontal: 10, vertical: 7),
                        fontSize: 12,
                        onPressed: _busy
                            ? null
                            : () => setState(() => _editingNickname = false),
                      ),
                    ],
                  )
                else
                  Row(
                    children: [
                      Flexible(
                        child: Text(
                          user.effectiveDisplayName,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 20,
                            fontWeight: FontWeight.w700,
                            color: glass.textPrimary,
                          ),
                        ),
                      ),
                      const SizedBox(width: 10),
                      VibeGlassCapsule(
                        key: const ValueKey('vibe-account-edit-nickname-btn'),
                        label: l10n.accountEditNicknameBtn,
                        padding: const EdgeInsets.symmetric(
                            horizontal: 10, vertical: 4),
                        fontSize: 11.5,
                        fontWeight: FontWeight.w600,
                        borderRadius: 999,
                        onPressed: () {
                          _nicknameController.text = user.effectiveDisplayName;
                          setState(() {
                            _editingNickname = true;
                            _bannerErrorBuilder = null;
                            _bannerSuccessBuilder = null;
                          });
                        },
                      ),
                    ],
                  ),
                const SizedBox(height: 4),
                Text(
                  user.maskedPhone.trim().isNotEmpty
                      ? '+86 ${user.maskedPhone.trim()}'
                      : l10n.accountDirectAccessSubtitle,
                  key: const ValueKey('vibe-account-header-subtitle'),
                  style: user.maskedPhone.trim().isNotEmpty
                      ? glass.monoStyle(
                          fontSize: 12.5,
                          color: glass.textSecondary,
                        )
                      : TextStyle(
                          fontSize: 12.5,
                          fontWeight: FontWeight.w500,
                          color: glass.textSecondary,
                        ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 10),
          MouseRegion(
            cursor: SystemMouseCursors.click,
            child: GestureDetector(
              key: const ValueKey('vibe-account-close-btn'),
              onTap: () => Navigator.of(context).pop(),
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
          ),
        ],
      ),
    );
  }

  Widget _buildMainContent(
    VibeGlassTheme glass,
    VibeStrings l10n,
    VibeUserProfile user,
  ) {
    final hasCurrentBound = _devices.any((d) => d.isCurrent && d.bound);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // Logged-in devices header
        Row(
          children: [
            Expanded(
              child: Text(
                l10n.accountDevicesHeader(_boundCount, _maxDevices),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w700,
                  color: glass.textPrimary,
                ),
              ),
            ),
            const SizedBox(width: 8),
            TextButton(
              key: const ValueKey('vibe-account-revoke-others-btn'),
              onPressed: _busy ? null : _confirmAndRevokeOthers,
              style: TextButton.styleFrom(
                foregroundColor: glass.coral,
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
              ),
              child: Text(
                l10n.accountRevokeOthersTitle,
                style: const TextStyle(
                  fontSize: 12.5,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: 10),

        if (!_loadingDevices && !hasCurrentBound) ...[
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
            margin: const EdgeInsets.only(bottom: 10),
            decoration: BoxDecoration(
              color: glass.amberSoft,
              borderRadius: BorderRadius.circular(14),
              border: Border.all(color: glass.amber.withAlpha(80)),
            ),
            child: Row(
              children: [
                Icon(Icons.info_outline_rounded, size: 17, color: glass.amber),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    l10n.accountCurrentUnboundNotice,
                    style: TextStyle(fontSize: 12.5, color: glass.textPrimary),
                  ),
                ),
                const SizedBox(width: 8),
                VibeGlassCapsule(
                  key: const ValueKey('vibe-account-bind-current-btn'),
                  label: l10n.accountBindCurrentBtn,
                  textColor: glass.amber,
                  backgroundColor: Colors.transparent,
                  borderColor: glass.amber.withAlpha(110),
                  padding:
                      const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                  onPressed: _busy ? null : _bindCurrentDevice,
                ),
              ],
            ),
          ),
        ],

        if (_loadingDevices)
          const Padding(
            padding: EdgeInsets.symmetric(vertical: 24),
            child: Center(child: CircularProgressIndicator(strokeWidth: 2.2)),
          )
        else if (_devices.isEmpty)
          Container(
            padding: const EdgeInsets.symmetric(vertical: 20),
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: _slotBg(glass),
              borderRadius: BorderRadius.circular(16),
              border: Border.all(color: glass.divider),
            ),
            child: Text(
              l10n.accountNoDevices,
              style: TextStyle(fontSize: 13, color: glass.textMuted),
            ),
          )
        else
          Column(
            children: [
              for (var i = 0; i < _devices.length; i++) ...[
                _buildDeviceRow(glass, l10n, _devices[i]),
                if (i < _devices.length - 1) const SizedBox(height: 8),
              ],
            ],
          ),

        const SizedBox(height: 18),

        // Setting tiles (hide phone-rebind cleanly for no-phone VIP accounts)
        if (user.maskedPhone.trim().isEmpty)
          _buildPasswordlessTile(glass, l10n, user)
        else
          LayoutBuilder(
            builder: (context, constraints) {
              final sideBySide = constraints.maxWidth >= 520;
              final passwordlessTile = _buildPasswordlessTile(glass, l10n, user);
              final rebindTile = _buildRebindPhoneTile(glass, l10n, user);
              if (sideBySide) {
                return Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(child: passwordlessTile),
                    const SizedBox(width: 12),
                    Expanded(child: rebindTile),
                  ],
                );
              }
              return Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  passwordlessTile,
                  const SizedBox(height: 10),
                  rebindTile,
                ],
              );
            },
          ),

        // Admin-only sections (strictly hidden for regular users)
        if (user.hasAdminRole) ...[
          const SizedBox(height: 20),
          _buildAdminInvitesSection(glass, l10n),
          const SizedBox(height: 16),
          _buildAdminPassesSection(glass, l10n),
        ],
      ],
    );
  }

  Widget _buildDeviceRow(
    VibeGlassTheme glass,
    VibeStrings l10n,
    VibeAccountDevice dev,
  ) {
    final badgeText = dev.isCurrent
        ? l10n.accountCurrentDeviceBadge
        : (dev.online ? l10n.deviceStatusOnline : l10n.deviceStatusOffline);
    final badgeFg = dev.isCurrent
        ? glass.brandOrbitStart
        : (dev.online ? glass.mint : glass.textMuted);
    final badgeBg = dev.isCurrent
        ? glass.brandSoft
        : (dev.online ? glass.mintSoft : glass.divider);

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
      decoration: BoxDecoration(
        color: _slotBg(glass),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(
          color: dev.isCurrent
              ? glass.brandOrbitStart.withAlpha(75)
              : glass.glassBorderOuter,
        ),
      ),
      child: Row(
        children: [
          VibeDeviceGlyph(
            formFactor: dev.formFactor,
            online: dev.online,
            size: 42,
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Flexible(
                      child: Text(
                        dev.displayTitle,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 14,
                          fontWeight: FontWeight.w600,
                          color: glass.textPrimary,
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 8, vertical: 2),
                      decoration: BoxDecoration(
                        color: badgeBg,
                        borderRadius: BorderRadius.circular(999),
                      ),
                      child: Text(
                        badgeText,
                        style: TextStyle(
                          fontSize: 11,
                          fontWeight: FontWeight.w600,
                          color: badgeFg,
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 3),
                Text(
                  '${dev.platformLabel} · ${dev.activityLabel(_serverTime, l10n)}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 12, color: glass.textSecondary),
                ),
              ],
            ),
          ),
          if (!dev.isCurrent) ...[
            const SizedBox(width: 10),
            VibeGlassCapsule(
              key: ValueKey('vibe-account-remove-device-${dev.deviceId}'),
              label: l10n.accountRemoveBtn,
              textColor: glass.coral,
              backgroundColor: glass.coralSoft,
              borderColor: glass.coral.withAlpha(80),
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
              fontSize: 12,
              fontWeight: FontWeight.w600,
              onPressed: _busy ? null : () => _confirmAndRemoveDevice(dev),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildPasswordlessTile(
    VibeGlassTheme glass,
    VibeStrings l10n,
    VibeUserProfile user,
  ) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
      decoration: BoxDecoration(
        color: _slotBg(glass),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: glass.glassBorderOuter),
      ),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  l10n.accountPasswordlessTitle,
                  style: TextStyle(
                    fontSize: 13.5,
                    fontWeight: FontWeight.w600,
                    color: glass.textPrimary,
                  ),
                ),
                const SizedBox(height: 3),
                Text(
                  l10n.accountPasswordlessSubtitle,
                  style: TextStyle(fontSize: 11.5, color: glass.textSecondary),
                ),
              ],
            ),
          ),
          const SizedBox(width: 10),
          Switch(
            key: const ValueKey('vibe-account-passwordless-switch'),
            value: user.allowPasswordless,
            activeThumbColor: glass.switchOnThumb,
            activeTrackColor: glass.switchOnTrackStart,
            inactiveTrackColor: glass.switchOffTrack,
            onChanged: _busy ? null : _togglePasswordless,
          ),
        ],
      ),
    );
  }

  Widget _buildRebindPhoneTile(
    VibeGlassTheme glass,
    VibeStrings l10n,
    VibeUserProfile user,
  ) {
    return InkWell(
      key: const ValueKey('vibe-account-rebind-phone-tile'),
      borderRadius: BorderRadius.circular(16),
      onTap: _busy
          ? null
          : () {
              _resetRebindState();
              setState(() {
                _subView = _AccountSubView.rebindPhone;
                _bannerErrorBuilder = null;
                _bannerSuccessBuilder = null;
              });
            },
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
        decoration: BoxDecoration(
          color: _slotBg(glass),
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: glass.glassBorderOuter),
        ),
        child: Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    l10n.accountRebindPhoneTitle,
                    style: TextStyle(
                      fontSize: 13.5,
                      fontWeight: FontWeight.w600,
                      color: glass.textPrimary,
                    ),
                  ),
                  const SizedBox(height: 3),
                  Text(
                    l10n.accountRebindPhoneCurrent(user.maskedPhone),
                    style: glass.monoStyle(
                      fontSize: 11.5,
                      color: glass.textSecondary,
                    ),
                  ),
                ],
              ),
            ),
            Icon(
              Icons.chevron_right_rounded,
              size: 20,
              color: glass.textMuted,
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildAdminInvitesSection(VibeGlassTheme glass, VibeStrings l10n) {
    final invites = widget.authService.invites;
    return Container(
      key: const ValueKey('vibe-account-admin-invites'),
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: glass.amberSoft,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: glass.amber.withAlpha(80)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: Row(
                  children: [
                    Flexible(
                      child: Text(
                        l10n.workbenchAdminInvitesTitle,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 14,
                          fontWeight: FontWeight.w700,
                          color: glass.textPrimary,
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 8, vertical: 2.5),
                      decoration: BoxDecoration(
                        color: glass.amber.withAlpha(35),
                        borderRadius: BorderRadius.circular(999),
                      ),
                      child: Text(
                        l10n.workbenchAdminOnlyBadge,
                        style: TextStyle(
                          fontSize: 11,
                          fontWeight: FontWeight.w700,
                          color: glass.amber,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              VibeGlassCapsule(
                key: const ValueKey('vibe-admin-create-invite-toggle'),
                label: _showCreateInvite
                    ? l10n.accountInviteCollapse
                    : l10n.workbenchAdminCreateInvite,
                textColor: glass.amber,
                backgroundColor: glass.isDark
                    ? const Color.fromRGBO(251, 191, 36, 0.12)
                    : Colors.white.withAlpha(215),
                borderColor: glass.amber.withAlpha(95),
                padding:
                    const EdgeInsets.symmetric(horizontal: 11, vertical: 5),
                fontSize: 12,
                fontWeight: FontWeight.w600,
                onPressed: () =>
                    setState(() => _showCreateInvite = !_showCreateInvite),
              ),
            ],
          ),
          if (_showCreateInvite) ...[
            const SizedBox(height: 12),
            Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: glass.isDark
                    ? const Color.fromRGBO(14, 19, 32, 0.55)
                    : Colors.white.withAlpha(220),
                borderRadius: BorderRadius.circular(14),
                border: Border.all(color: glass.divider),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      Text(
                        l10n.accountInviteMaxUsesLabel,
                        style: TextStyle(
                            fontSize: 12, color: glass.textSecondary),
                      ),
                      for (final count in const [1, 5, 10])
                        ChoiceChip(
                          label: Text(l10n.accountInviteUsesChip(count)),
                          selected: _inviteMaxUses == count,
                          onSelected: (_) =>
                              setState(() => _inviteMaxUses = count),
                        ),
                      const SizedBox(width: 8),
                      Text(
                        l10n.accountInviteExpiryLabel,
                        style: TextStyle(
                            fontSize: 12, color: glass.textSecondary),
                      ),
                      for (final days in const [7, 30, 90])
                        ChoiceChip(
                          label: Text(l10n.accountInviteDaysChip(days)),
                          selected: _inviteExpiresDays == days,
                          onSelected: (_) =>
                              setState(() => _inviteExpiresDays = days),
                        ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  Row(
                    children: [
                      Expanded(
                        child: Container(
                          height: 38,
                          padding: const EdgeInsets.symmetric(horizontal: 12),
                          alignment: Alignment.center,
                          decoration: BoxDecoration(
                            color: _slotBg(glass),
                            borderRadius: BorderRadius.circular(10),
                            border: Border.all(color: glass.glassBorderOuter),
                          ),
                          child: TextField(
                            key: const ValueKey('vibe-admin-invite-note'),
                            controller: _inviteNoteController,
                            style: TextStyle(
                                fontSize: 13, color: glass.textPrimary),
                            decoration: InputDecoration(
                              isDense: true,
                              border: InputBorder.none,
                              hintText: l10n.accountInviteNoteHint,
                              hintStyle: TextStyle(
                                  fontSize: 12.5, color: glass.textMuted),
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(width: 10),
                      VibeOrbitButton(
                        key: const ValueKey('vibe-admin-create-invite-submit'),
                        label: l10n.accountInviteGenerateBtn,
                        padding: const EdgeInsets.symmetric(
                            horizontal: 14, vertical: 9),
                        onPressed: _busy ? null : _handleCreateInvite,
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ],
          const SizedBox(height: 12),
          if (invites.isEmpty)
            Text(
              l10n.accountInviteEmptyHint,
              style: TextStyle(fontSize: 12.5, color: glass.textSecondary),
            )
          else
            Column(
              children: [
                for (var i = 0; i < invites.length; i++) ...[
                  _buildInviteRow(glass, l10n, invites[i]),
                  if (i < invites.length - 1) const SizedBox(height: 8),
                ],
              ],
            ),
        ],
      ),
    );
  }

  Widget _buildInviteRow(
    VibeGlassTheme glass,
    VibeStrings l10n,
    VibeInviteItem inv,
  ) {
    final inactiveLabel = inv.revoked
        ? l10n.accountInviteRevokedBadge
        : (inv.isExhausted
            ? l10n.accountInviteExhaustedBadge
            : (inv.isExpired ? l10n.accountInviteExpiredBadge : ''));
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
      decoration: BoxDecoration(
        color: glass.isDark
            ? const Color.fromRGBO(14, 19, 32, 0.52)
            : Colors.white.withAlpha(225),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: glass.divider),
      ),
      child: Row(
        children: [
          Text(
            inv.formattedCode,
            style: glass.monoStyle(
              fontSize: 13.5,
              fontWeight: FontWeight.w700,
              color: inv.isActive ? glass.textPrimary : glass.textMuted,
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Text(
              [
                if (inv.note.trim().isNotEmpty) inv.note.trim(),
                l10n.accountInviteUsedCount(inv.usedCount, inv.maxUses),
              ].join(' · '),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 12, color: glass.textSecondary),
            ),
          ),
          if (inv.isActive) ...[
            VibeGlassCapsule(
              key: ValueKey('vibe-invite-copy-${inv.code}'),
              label: l10n.commonCopy,
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
              fontSize: 11.5,
              fontWeight: FontWeight.w600,
              onPressed: () => _copyInvite(inv),
            ),
            const SizedBox(width: 6),
            TextButton(
              key: ValueKey('vibe-invite-revoke-${inv.code}'),
              onPressed: _busy ? null : () => _handleRevokeInvite(inv),
              style: TextButton.styleFrom(
                foregroundColor: glass.coral,
                padding:
                    const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                minimumSize: Size.zero,
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              ),
              child: Text(
                l10n.accountInviteRevokeBtn,
                style: const TextStyle(fontSize: 12),
              ),
            ),
          ] else
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
              decoration: BoxDecoration(
                color: glass.divider,
                borderRadius: BorderRadius.circular(999),
              ),
              child: Text(
                inactiveLabel,
                style: TextStyle(fontSize: 11, color: glass.textMuted),
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildAdminPassesSection(VibeGlassTheme glass, VibeStrings l10n) {
    final passes = widget.authService.accessPasses;
    final issued = _recentlyIssuedPass;
    return Container(
      key: const ValueKey('vibe-account-admin-passes'),
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: glass.amberSoft,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: glass.amber.withAlpha(80)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: Row(
                  children: [
                    Flexible(
                      child: Text(
                        l10n.accountAdminPassesTitle,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 14,
                          fontWeight: FontWeight.w700,
                          color: glass.textPrimary,
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 8, vertical: 2.5),
                      decoration: BoxDecoration(
                        color: glass.amber.withAlpha(35),
                        borderRadius: BorderRadius.circular(999),
                      ),
                      child: Text(
                        l10n.workbenchAdminOnlyBadge,
                        style: TextStyle(
                          fontSize: 11,
                          fontWeight: FontWeight.w700,
                          color: glass.amber,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              VibeGlassCapsule(
                key: const ValueKey('vibe-admin-create-pass-toggle'),
                label: _showCreatePass
                    ? l10n.accountInviteCollapse
                    : l10n.accountAdminPassesCreateToggle,
                textColor: glass.amber,
                backgroundColor: glass.isDark
                    ? const Color.fromRGBO(251, 191, 36, 0.12)
                    : Colors.white.withAlpha(215),
                borderColor: glass.amber.withAlpha(95),
                padding:
                    const EdgeInsets.symmetric(horizontal: 11, vertical: 5),
                fontSize: 12,
                fontWeight: FontWeight.w600,
                onPressed: () =>
                    setState(() => _showCreatePass = !_showCreatePass),
              ),
            ],
          ),
          if (_showCreatePass) ...[
            const SizedBox(height: 12),
            Container(
              key: const ValueKey('vibe-admin-pass-form'),
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: glass.isDark
                    ? const Color.fromRGBO(14, 19, 32, 0.55)
                    : Colors.white.withAlpha(220),
                borderRadius: BorderRadius.circular(14),
                border: Border.all(color: glass.divider),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(
                    l10n.accountAdminPassNameLabel,
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                      color: glass.textSecondary,
                    ),
                  ),
                  const SizedBox(height: 6),
                  Container(
                    height: 38,
                    padding: const EdgeInsets.symmetric(horizontal: 12),
                    alignment: Alignment.center,
                    decoration: BoxDecoration(
                      color: _slotBg(glass),
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(color: glass.glassBorderOuter),
                    ),
                    child: TextField(
                      key: const ValueKey('vibe-admin-pass-name-input'),
                      controller: _passNameController,
                      maxLength: 24,
                      style: TextStyle(fontSize: 13, color: glass.textPrimary),
                      decoration: InputDecoration(
                        counterText: '',
                        isDense: true,
                        border: InputBorder.none,
                        hintText: l10n.accountAdminPassNameHint,
                        hintStyle: TextStyle(
                            fontSize: 12.5, color: glass.textMuted),
                      ),
                    ),
                  ),
                  const SizedBox(height: 10),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      Text(
                        l10n.accountAdminPassMaxUsesLabel,
                        style: TextStyle(
                            fontSize: 12, color: glass.textSecondary),
                      ),
                      for (final count in const [2, 5, 10])
                        ChoiceChip(
                          key: ValueKey('vibe-admin-pass-uses-$count'),
                          label: Text(l10n.accountAdminPassDevicesChip(count)),
                          selected: _passMaxUses == count,
                          onSelected: (_) =>
                              setState(() => _passMaxUses = count),
                        ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      Text(
                        l10n.accountAdminPassExpiryLabel,
                        style: TextStyle(
                            fontSize: 12, color: glass.textSecondary),
                      ),
                      for (final days in const [7, 14, 30, 90])
                        ChoiceChip(
                          key: ValueKey('vibe-admin-pass-days-$days'),
                          label: Text(l10n.accountInviteDaysChip(days)),
                          selected: _passExpiresDays == days,
                          onSelected: (_) =>
                              setState(() => _passExpiresDays = days),
                        ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  Row(
                    children: [
                      Expanded(
                        child: Container(
                          height: 38,
                          padding: const EdgeInsets.symmetric(horizontal: 12),
                          alignment: Alignment.center,
                          decoration: BoxDecoration(
                            color: _slotBg(glass),
                            borderRadius: BorderRadius.circular(10),
                            border: Border.all(color: glass.glassBorderOuter),
                          ),
                          child: TextField(
                            key: const ValueKey('vibe-admin-pass-note-input'),
                            controller: _passNoteController,
                            maxLength: 128,
                            style: TextStyle(
                                fontSize: 13, color: glass.textPrimary),
                            decoration: InputDecoration(
                              counterText: '',
                              isDense: true,
                              border: InputBorder.none,
                              hintText: l10n.accountAdminPassNoteHint,
                              hintStyle: TextStyle(
                                  fontSize: 12.5, color: glass.textMuted),
                            ),
                            onSubmitted: (_) => _handleCreatePass(),
                          ),
                        ),
                      ),
                      const SizedBox(width: 10),
                      VibeOrbitButton(
                        key: const ValueKey('vibe-admin-pass-create-btn'),
                        label: l10n.accountAdminPassGenerateBtn,
                        padding: const EdgeInsets.symmetric(
                            horizontal: 14, vertical: 9),
                        onPressed: _busy ? null : _handleCreatePass,
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ],
          if (issued != null) ...[
            const SizedBox(height: 12),
            _buildIssuedPassCard(glass, l10n, issued),
          ],
          const SizedBox(height: 12),
          if (passes.isEmpty)
            Text(
              l10n.accountAdminPassEmptyHint,
              style: TextStyle(fontSize: 12.5, color: glass.textSecondary),
            )
          else
            Column(
              children: [
                for (var i = 0; i < passes.length; i++) ...[
                  _buildAccessPassRow(glass, l10n, passes[i]),
                  if (i < passes.length - 1) const SizedBox(height: 8),
                ],
              ],
            ),
        ],
      ),
    );
  }

  Widget _buildIssuedPassCard(
    VibeGlassTheme glass,
    VibeStrings l10n,
    VibeIssuedAccessPass issued,
  ) {
    return Container(
      key: const ValueKey('vibe-admin-pass-issued-card'),
      padding: const EdgeInsets.all(13),
      decoration: BoxDecoration(
        color: glass.isDark
            ? const Color.fromRGBO(16, 28, 40, 0.78)
            : Colors.white.withAlpha(242),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: glass.mint.withAlpha(110), width: 1.2),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Icon(Icons.link_rounded, size: 17, color: glass.mint),
              const SizedBox(width: 7),
              Expanded(
                child: Text(
                  l10n.accountAdminPassIssuedTitle(issued.pass.displayName),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w700,
                    color: glass.textPrimary,
                  ),
                ),
              ),
              InkWell(
                key: const ValueKey('vibe-admin-pass-issued-dismiss'),
                borderRadius: BorderRadius.circular(999),
                onTap: () => setState(() => _recentlyIssuedPass = null),
                child: Padding(
                  padding: const EdgeInsets.all(4),
                  child: Icon(
                    Icons.close_rounded,
                    size: 16,
                    color: glass.textMuted,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
            decoration: BoxDecoration(
              color: _slotBg(glass),
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: glass.divider),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                SelectableText(
                  issued.activateUrl,
                  style: glass.monoStyle(
                    fontSize: 12,
                    color: glass.brandOrbitStart,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: 4),
                SelectableText(
                  issued.formattedCode,
                  style: glass.monoStyle(
                    fontSize: 13,
                    color: glass.textPrimary,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 8),
          Text(
            l10n.accountAdminPassIssuedSecurityHint,
            style: TextStyle(fontSize: 11.5, color: glass.textSecondary),
          ),
          const SizedBox(height: 10),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              VibeOrbitButton(
                key: const ValueKey('vibe-admin-pass-copy-share-btn'),
                label: l10n.accountAdminPassCopyShareBtn,
                padding:
                    const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
                onPressed: () => _copyIssuedShareText(issued, l10n),
              ),
              VibeGlassCapsule(
                key: const ValueKey('vibe-admin-pass-copy-link-btn'),
                label: l10n.accountAdminPassCopyLinkBtn,
                padding:
                    const EdgeInsets.symmetric(horizontal: 11, vertical: 6),
                fontSize: 12,
                fontWeight: FontWeight.w600,
                onPressed: () => _copyIssuedLink(issued),
              ),
              VibeGlassCapsule(
                key: const ValueKey('vibe-admin-pass-copy-code-btn'),
                label: l10n.accountAdminPassCopyCodeBtn,
                padding:
                    const EdgeInsets.symmetric(horizontal: 11, vertical: 6),
                fontSize: 12,
                fontWeight: FontWeight.w600,
                onPressed: () => _copyIssuedCode(issued),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildAccessPassRow(
    VibeGlassTheme glass,
    VibeStrings l10n,
    VibeAccessPassItem item,
  ) {
    final String statusLabel;
    final Color statusFg;
    final Color statusBg;
    if (item.isActive) {
      statusLabel = l10n.accountAdminPassStatusActive;
      statusFg = glass.mint;
      statusBg = glass.mintSoft;
    } else if (item.isRevoked || item.isDisabled) {
      statusLabel = l10n.accountAdminPassStatusRevoked;
      statusFg = glass.coral;
      statusBg = glass.coralSoft;
    } else if (item.isExhausted) {
      statusLabel = l10n.accountAdminPassStatusExhausted;
      statusFg = glass.amber;
      statusBg = glass.amberSoft;
    } else {
      statusLabel = l10n.accountAdminPassStatusExpired;
      statusFg = glass.textMuted;
      statusBg = glass.divider;
    }

    return Container(
      key: ValueKey('vibe-admin-pass-row-${item.id}'),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: glass.isDark
            ? const Color.fromRGBO(14, 19, 32, 0.52)
            : Colors.white.withAlpha(225),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: glass.divider),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: Row(
                  children: [
                    Flexible(
                      child: Text(
                        item.displayName,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 13.5,
                          fontWeight: FontWeight.w700,
                          color: item.isActive
                              ? glass.textPrimary
                              : glass.textSecondary,
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 7, vertical: 2),
                      decoration: BoxDecoration(
                        color: statusBg,
                        borderRadius: BorderRadius.circular(999),
                      ),
                      child: Text(
                        statusLabel,
                        style: TextStyle(
                          fontSize: 10.5,
                          fontWeight: FontWeight.w600,
                          color: statusFg,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              Text(
                item.codeHint,
                style: glass.monoStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                  color: item.isActive ? glass.textPrimary : glass.textMuted,
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Row(
            children: [
              Expanded(
                child: Text(
                  [
                    l10n.accountAdminPassUsageSummary(
                      item.usedCount,
                      item.maxUses,
                      item.boundDevicesCount,
                    ),
                    if (item.note.trim().isNotEmpty) item.note.trim(),
                  ].join(' · '),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 11.5, color: glass.textSecondary),
                ),
              ),
              const SizedBox(width: 8),
              VibeGlassCapsule(
                key: ValueKey('vibe-admin-pass-reissue-${item.id}'),
                label: l10n.accountAdminPassReissueBtn,
                padding:
                    const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
                fontSize: 11.5,
                fontWeight: FontWeight.w600,
                onPressed: _busy ? null : () => _handleReissuePass(item),
              ),
              if (item.isActive) ...[
                const SizedBox(width: 6),
                TextButton(
                  key: ValueKey('vibe-admin-pass-disable-${item.id}'),
                  onPressed: _busy ? null : () => _handleDisablePass(item),
                  style: TextButton.styleFrom(
                    foregroundColor: glass.amber,
                    padding:
                        const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                    minimumSize: Size.zero,
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  ),
                  child: Text(
                    l10n.accountAdminPassDisableBtn,
                    style: const TextStyle(
                      fontSize: 11.5,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ],
              if (!item.isDisabled || item.activeSessionsCount > 0) ...[
                const SizedBox(width: 4),
                TextButton(
                  key: ValueKey('vibe-admin-pass-revoke-all-${item.id}'),
                  onPressed:
                      _busy ? null : () => _confirmAndRevokePassAll(item),
                  style: TextButton.styleFrom(
                    foregroundColor: glass.coral,
                    padding:
                        const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                    minimumSize: Size.zero,
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  ),
                  child: Text(
                    l10n.accountAdminPassRevokeAllBtn,
                    style: const TextStyle(
                      fontSize: 11.5,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ],
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildAccountCaptchaSlot(String expectedScene) {
    final challenge = _pendingCaptcha;
    if (challenge == null || _captchaScene != expectedScene) {
      return const SizedBox.shrink();
    }
    return Padding(
      padding: const EdgeInsets.only(top: 12),
      child: VibeSliderCaptchaCard(
        key: ValueKey(
            'vibe-acct-captcha-${challenge.challengeId}-$_captchaAttempt'),
        challenge: challenge,
        busy: _busy || _submittingCaptcha,
        onCompleted: (ratio, durationMs) {
          final submission = VibeCaptchaSubmission(
            challengeId: challenge.challengeId,
            ratio: ratio,
            durationMs: durationMs,
          );
          if (expectedScene == 'bind_old') {
            _sendOldPhoneSms(captcha: submission);
          } else if (expectedScene == 'bind_new') {
            _sendNewPhoneSms(captcha: submission);
          } else if (expectedScene == 'delete_account') {
            _sendDeleteSms(captcha: submission);
          }
        },
      ),
    );
  }

  Widget _buildRebindPhoneView(
    VibeGlassTheme glass,
    VibeStrings l10n,
    VibeUserProfile user,
  ) {
    return Column(
      key: const ValueKey('vibe-rebind-phone-view'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            VibeGlassCapsule(
              label: l10n.accountBackToSettings,
              icon: Icons.arrow_back_rounded,
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
              fontSize: 12,
              onPressed: () {
                _resetRebindState();
                setState(() {
                  _subView = _AccountSubView.main;
                  _bannerErrorBuilder = null;
                  _bannerSuccessBuilder = null;
                });
              },
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Text(
                _rebindStep == 1
                    ? l10n.accountRebindStep1Title
                    : l10n.accountRebindStep2Title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 15,
                  fontWeight: FontWeight.w700,
                  color: glass.textPrimary,
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: 18),
        if (_rebindStep == 1) ...[
          Text(
            l10n.accountRebindStep1Desc(user.maskedPhone),
            style: TextStyle(fontSize: 13, color: glass.textSecondary),
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              Expanded(
                child: _buildTextInputBox(
                  glass,
                  key: const ValueKey('vibe-rebind-old-code'),
                  controller: _rebindOldCodeController,
                  hintText: l10n.accountCode6Hint,
                  digitsOnly: true,
                  maxLength: 6,
                ),
              ),
              const SizedBox(width: 10),
              VibeGlassCapsule(
                key: const ValueKey('vibe-rebind-send-old-btn'),
                label: _oldCodeCooldown > 0
                    ? '${_oldCodeCooldown}s'
                    : l10n.authGetCodeButton,
                textColor: glass.brandOrbitStart,
                backgroundColor: glass.brandSoft,
                borderColor: glass.brandOrbitStart.withAlpha(80),
                padding:
                    const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                onPressed: _busy || _oldCodeCooldown > 0
                    ? null
                    : () => _sendOldPhoneSms(),
              ),
            ],
          ),
          _buildAccountCaptchaSlot('bind_old'),
          const SizedBox(height: 18),
          Align(
            alignment: Alignment.centerRight,
            child: VibeOrbitButton(
              key: const ValueKey('vibe-rebind-verify-old-btn'),
              label: l10n.accountNextStepBtn,
              onPressed: _busy ? null : _verifyRebindOldCode,
            ),
          ),
        ] else ...[
          Text(
            l10n.accountRebindStep2Desc,
            style: TextStyle(fontSize: 13, color: glass.textSecondary),
          ),
          const SizedBox(height: 12),
          _buildTextInputBox(
            glass,
            key: const ValueKey('vibe-rebind-new-phone'),
            controller: _rebindNewPhoneController,
            hintText: l10n.accountNewPhoneHint,
            formatters: const [ChinaPhoneInputFormatter()],
          ),
          const SizedBox(height: 10),
          Row(
            children: [
              Expanded(
                child: _buildTextInputBox(
                  glass,
                  key: const ValueKey('vibe-rebind-new-code'),
                  controller: _rebindNewCodeController,
                  hintText: l10n.accountNewCodeHint,
                  digitsOnly: true,
                  maxLength: 6,
                ),
              ),
              const SizedBox(width: 10),
              VibeGlassCapsule(
                key: const ValueKey('vibe-rebind-send-new-btn'),
                label: _newCodeCooldown > 0
                    ? '${_newCodeCooldown}s'
                    : l10n.authGetCodeButton,
                textColor: glass.brandOrbitStart,
                backgroundColor: glass.brandSoft,
                borderColor: glass.brandOrbitStart.withAlpha(80),
                padding:
                    const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                onPressed: _busy || _newCodeCooldown > 0
                    ? null
                    : () => _sendNewPhoneSms(),
              ),
            ],
          ),
          _buildAccountCaptchaSlot('bind_new'),
          const SizedBox(height: 10),
          Row(
            children: [
              Checkbox(
                value: _rebindRevokeOthers,
                onChanged: (v) =>
                    setState(() => _rebindRevokeOthers = v == true),
              ),
              Expanded(
                child: Text(
                  l10n.accountRebindRevokeOthers,
                  style: TextStyle(fontSize: 12.5, color: glass.textSecondary),
                ),
              ),
            ],
          ),
          const SizedBox(height: 14),
          Align(
            alignment: Alignment.centerRight,
            child: VibeOrbitButton(
              key: const ValueKey('vibe-rebind-confirm-btn'),
              label: l10n.accountRebindConfirmBtn,
              onPressed: _busy ? null : _confirmRebindNewPhone,
            ),
          ),
        ],
      ],
    );
  }

  Widget _buildDeleteAccountView(
    VibeGlassTheme glass,
    VibeStrings l10n,
    VibeUserProfile user,
  ) {
    final canSubmit = !_busy &&
        _deleteConfirmed &&
        _deleteCodeController.text.replaceAll(RegExp(r'[^0-9]'), '').length == 6;

    return Column(
      key: const ValueKey('vibe-delete-account-view'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            VibeGlassCapsule(
              label: l10n.accountBackToSettings,
              icon: Icons.arrow_back_rounded,
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
              fontSize: 12,
              onPressed: () {
                _deleteConfirmed = false;
                _deleteCodeController.clear();
                _deleteCodeCooldown = 0;
                _clearPendingCaptcha();
                setState(() {
                  _subView = _AccountSubView.main;
                  _bannerErrorBuilder = null;
                  _bannerSuccessBuilder = null;
                });
              },
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Text(
                l10n.accountDeleteTitle,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 15,
                  fontWeight: FontWeight.w700,
                  color: glass.coral,
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: 16),
        Container(
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
            color: glass.coralSoft,
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: glass.coral.withAlpha(85)),
          ),
          child: Text(
            l10n.accountDeleteWarning,
            style: TextStyle(fontSize: 13, height: 1.45, color: glass.coral),
          ),
        ),
        const SizedBox(height: 16),
        Text(
          l10n.accountDeleteSendHint(user.maskedPhone),
          style: TextStyle(fontSize: 13, color: glass.textSecondary),
        ),
        const SizedBox(height: 10),
        Row(
          children: [
            Expanded(
              child: _buildTextInputBox(
                glass,
                key: const ValueKey('vibe-delete-code-input'),
                controller: _deleteCodeController,
                hintText: l10n.accountCode6Hint,
                digitsOnly: true,
                maxLength: 6,
                onChanged: (_) => setState(() {}),
              ),
            ),
            const SizedBox(width: 10),
            VibeGlassCapsule(
              key: const ValueKey('vibe-delete-send-sms-btn'),
              label: _deleteCodeCooldown > 0
                  ? '${_deleteCodeCooldown}s'
                  : l10n.authGetCodeButton,
              textColor: glass.coral,
              backgroundColor: glass.coralSoft,
              borderColor: glass.coral.withAlpha(85),
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
              onPressed: _busy || _deleteCodeCooldown > 0
                  ? null
                  : () => _sendDeleteSms(),
            ),
          ],
        ),
        _buildAccountCaptchaSlot('delete_account'),
        const SizedBox(height: 12),
        Row(
          children: [
            Checkbox(
              key: const ValueKey('vibe-delete-confirm-checkbox'),
              value: _deleteConfirmed,
              activeColor: glass.coral,
              onChanged: (v) => setState(() => _deleteConfirmed = v == true),
            ),
            Expanded(
              child: Text(
                l10n.accountDeleteConfirmCheck,
                style: TextStyle(fontSize: 12.5, color: glass.textPrimary),
              ),
            ),
          ],
        ),
        const SizedBox(height: 16),
        Align(
          alignment: Alignment.centerRight,
          child: TextButton(
            key: const ValueKey('vibe-delete-confirm-btn'),
            onPressed: canSubmit ? _confirmDeleteAccount : null,
            style: TextButton.styleFrom(
              backgroundColor:
                  canSubmit ? glass.coral : glass.coral.withAlpha(60),
              foregroundColor: Colors.white,
              padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 12),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(12),
              ),
            ),
            child: Text(
              l10n.accountDeleteConfirmBtn,
              style: const TextStyle(
                fontSize: 13.5,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildFooter(
    VibeGlassTheme glass,
    VibeStrings l10n,
    VibeUserProfile user,
  ) {
    final hasPhone = user.maskedPhone.trim().isNotEmpty;
    return Padding(
      padding: const EdgeInsets.fromLTRB(26, 14, 26, 16),
      child: Row(
        children: [
          if (hasPhone)
            TextButton(
              key: const ValueKey('vibe-account-delete-btn'),
              onPressed: _busy
                  ? null
                  : () {
                      _deleteConfirmed = false;
                      _deleteCodeController.clear();
                      _clearPendingCaptcha();
                      setState(() {
                        _subView = _AccountSubView.deleteAccount;
                        _bannerErrorBuilder = null;
                        _bannerSuccessBuilder = null;
                      });
                    },
              style: TextButton.styleFrom(
                foregroundColor: glass.textMuted,
                padding:
                    const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
              ),
              child: Text(
                l10n.accountDeleteTitle,
                style: const TextStyle(fontSize: 12.5),
              ),
            ),
          const Spacer(),
          VibeGlassCapsule(
            key: const ValueKey('vibe-account-logout-btn'),
            label: l10n.accountSignOutBtn,
            icon: Icons.logout_rounded,
            iconColor: glass.coral,
            textColor: glass.coral,
            backgroundColor: glass.coralSoft,
            borderColor: glass.coral.withAlpha(85),
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 9),
            fontSize: 13,
            fontWeight: FontWeight.w600,
            onPressed: _busy ? null : _handleLogout,
          ),
        ],
      ),
    );
  }

  Widget _buildTextInputBox(
    VibeGlassTheme glass, {
    required Key key,
    required TextEditingController controller,
    required String hintText,
    bool digitsOnly = false,
    int? maxLength,
    List<TextInputFormatter>? formatters,
    ValueChanged<String>? onChanged,
  }) {
    return Container(
      height: 44,
      padding: const EdgeInsets.symmetric(horizontal: 12),
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: _slotBg(glass),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: glass.glassBorderOuter),
      ),
      child: TextField(
        key: key,
        controller: controller,
        maxLength: maxLength,
        inputFormatters: formatters ??
            (digitsOnly ? [FilteringTextInputFormatter.digitsOnly] : null),
        style: glass.monoStyle(
          fontSize: 14,
          color: glass.textPrimary,
          fontWeight: FontWeight.w600,
        ),
        decoration: InputDecoration(
          counterText: '',
          isDense: true,
          border: InputBorder.none,
          hintText: hintText,
          hintStyle: TextStyle(fontSize: 13, color: glass.textMuted),
        ),
        onChanged: onChanged,
      ),
    );
  }

  Color _slotBg(VibeGlassTheme glass) {
    return glass.surfaceInset;
  }
}

class _FeedbackBanner extends StatelessWidget {
  const _FeedbackBanner({
    required this.message,
    required this.isError,
  });

  final String message;
  final bool isError;

  @override
  Widget build(BuildContext context) {
    final glass = VibeGlassTheme.of(context);
    final fg = isError ? glass.coral : glass.mint;
    final bg = isError ? glass.coralSoft : glass.mintSoft;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: fg.withAlpha(85)),
      ),
      child: Row(
        children: [
          Icon(
            isError
                ? Icons.error_outline_rounded
                : Icons.check_circle_outline_rounded,
            size: 16,
            color: fg,
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              message,
              style: TextStyle(
                fontSize: 12.5,
                fontWeight: FontWeight.w500,
                color: fg,
              ),
            ),
          ),
        ],
      ),
    );
  }
}
