import 'dart:async';
import 'dart:ui';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_hbb/common/vibe_auth_service.dart';
import 'package:flutter_hbb/common/vibe_glass/vibe_glass_theme.dart';
import 'package:flutter_hbb/common/vibe_glass/vibe_glass_widgets.dart';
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
  VoidCallback? onDevicesMutated,
  VoidCallback? onSignedOut,
}) {
  final isDark = Theme.of(context).brightness == Brightness.dark;
  return showGeneralDialog<void>(
    context: context,
    barrierDismissible: true,
    barrierLabel: '关闭账号设置',
    barrierColor: Colors.black.withAlpha(isDark ? 145 : 75),
    transitionDuration: const Duration(milliseconds: 180),
    pageBuilder: (ctx, animation, secondaryAnimation) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(20),
          child: VibeAccountCenterModal(
            authService: authService,
            initialCreateInvite: initialCreateInvite,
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
    this.onDevicesMutated,
    this.onSignedOut,
  });

  final VibeAuthService authService;
  final bool initialCreateInvite;
  final VoidCallback? onDevicesMutated;
  final VoidCallback? onSignedOut;

  @override
  State<VibeAccountCenterModal> createState() => _VibeAccountCenterModalState();
}

class _VibeAccountCenterModalState extends State<VibeAccountCenterModal> {
  _AccountSubView _subView = _AccountSubView.main;

  bool _loadingDevices = true;
  bool _busy = false;
  String? _bannerError;
  String? _bannerSuccess;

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
      setState(() => _bannerError = e.friendlyMessage);
    } finally {
      if (mounted) setState(() => _loadingDevices = false);
    }
  }

  void _setFeedback({String? success, String? error}) {
    if (!mounted) return;
    setState(() {
      _bannerSuccess = success;
      _bannerError = error;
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
      _setFeedback(error: '昵称长度需在 2 到 24 个字符之间');
      return;
    }
    setState(() {
      _busy = true;
      _bannerError = null;
      _bannerSuccess = null;
    });
    try {
      await widget.authService.updateProfile(displayName: trimmed);
      if (!mounted) return;
      setState(() {
        _editingNickname = false;
        _bannerSuccess = '昵称已更新';
      });
    } on VibeAuthException catch (e) {
      if (!mounted) return;
      _setFeedback(error: e.friendlyMessage);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _togglePasswordless(bool enabled) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _bannerError = null;
      _bannerSuccess = null;
    });
    try {
      await widget.authService.updateProfile(allowPasswordless: enabled);
      if (!mounted) return;
      _setFeedback(
        success: enabled ? '已开启免密直连自己的电脑' : '已关闭免密直连，连接时需验证密码',
      );
    } on VibeAuthException catch (e) {
      if (!mounted) return;
      _setFeedback(error: e.friendlyMessage);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _confirmAndRemoveDevice(VibeAccountDevice device) async {
    final confirmed = await _showConfirmDialog(
      title: '移除设备',
      message: '移除「${device.displayTitle}」后，该设备将退出登录且无法免密连接，是否继续？',
      confirmLabel: '确认移除',
      destructive: true,
    );
    if (confirmed != true || !mounted) return;

    setState(() {
      _busy = true;
      _bannerError = null;
      _bannerSuccess = null;
    });
    try {
      await widget.authService.removeDevice(device.deviceId);
      if (!mounted) return;
      await _loadDevices();
      if (!mounted) return;
      widget.onDevicesMutated?.call();
      _setFeedback(success: '已移除「${device.displayTitle}」');
    } on VibeAuthException catch (e) {
      if (!mounted) return;
      _setFeedback(error: e.friendlyMessage);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _bindCurrentDevice() async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _bannerError = null;
      _bannerSuccess = null;
    });
    try {
      await widget.authService.bindCurrentDevice();
      if (!mounted) return;
      await _loadDevices();
      if (!mounted) return;
      widget.onDevicesMutated?.call();
      _setFeedback(success: '已将当前设备加入账号');
    } on VibeAuthException catch (e) {
      if (!mounted) return;
      _setFeedback(error: e.friendlyMessage);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _confirmAndRevokeOthers() async {
    final confirmed = await _showConfirmDialog(
      title: '退出其他设备',
      message: '除当前这台 Mac 外，其他已登录设备将立即退出登录，是否继续？',
      confirmLabel: '退出其他设备',
      destructive: true,
    );
    if (confirmed != true || !mounted) return;

    setState(() {
      _busy = true;
      _bannerError = null;
      _bannerSuccess = null;
    });
    try {
      await widget.authService.revokeOtherSessions();
      if (!mounted) return;
      await _loadDevices();
      if (!mounted) return;
      widget.onDevicesMutated?.call();
      _setFeedback(success: '已退出其他设备的登录状态');
    } on VibeAuthException catch (e) {
      if (!mounted) return;
      _setFeedback(error: e.friendlyMessage);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _handleCreateInvite() async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _bannerError = null;
      _bannerSuccess = null;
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
        _bannerSuccess = '已生成新邀请码 ${created.formattedCode}';
      });
    } on VibeAuthException catch (e) {
      if (!mounted) return;
      _setFeedback(error: e.friendlyMessage);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _handleRevokeInvite(VibeInviteItem item) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _bannerError = null;
      _bannerSuccess = null;
    });
    try {
      await widget.authService.revokeInvite(item.code);
      if (!mounted) return;
      _setFeedback(success: '邀请码 ${item.formattedCode} 已作废');
    } on VibeAuthException catch (e) {
      if (!mounted) return;
      _setFeedback(error: e.friendlyMessage);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _copyInvite(VibeInviteItem item) async {
    await Clipboard.setData(ClipboardData(text: item.formattedCode));
    if (!mounted) return;
    _setFeedback(success: '已复制邀请码 ${item.formattedCode}');
  }

  Future<void> _sendAccountSms({
    required String phone,
    required String scene,
    required String successMessage,
    VibeCaptchaSubmission? captcha,
  }) async {
    if (_busy || _submittingCaptcha) return;
    if (captcha == null && _cooldownForScene(scene) > 0) return;
    setState(() {
      _busy = true;
      if (captcha != null) {
        _submittingCaptcha = true;
      }
      _bannerError = null;
      _bannerSuccess = null;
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
        _bannerSuccess = successMessage;
        _bannerError = null;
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
            _bannerError =
                captcha != null ? '未对齐目标框或拖动过快，请重新拖动' : null;
          });
        } on VibeAuthException catch (ce) {
          if (!mounted) return;
          setState(() {
            _clearPendingCaptcha();
            _bannerError = ce.friendlyMessage;
          });
        } catch (_) {
          if (!mounted) return;
          setState(() {
            _clearPendingCaptcha();
            _bannerError = '操作未能完成，请稍后重试';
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
        _bannerError = e.friendlyMessage;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        if (captcha != null) {
          _clearPendingCaptcha();
        }
        _bannerError = '操作未能完成，请稍后重试';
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
      successMessage: '验证码已发送至原绑定手机号',
      captcha: captcha,
    );
  }

  Future<void> _verifyRebindOldCode() async {
    final code = _rebindOldCodeController.text.replaceAll(RegExp(r'[^0-9]'), '');
    if (code.length != 6) {
      _setFeedback(error: '请输入 6 位短信验证码');
      return;
    }
    setState(() {
      _busy = true;
      _bannerError = null;
      _bannerSuccess = null;
    });
    try {
      final ticket = await widget.authService.verifyOldPhone(code);
      if (!mounted) return;
      setState(() {
        _rebindTicket = ticket;
        _rebindStep = 2;
        _oldCodeCooldown = 0;
        _clearPendingCaptcha();
        _bannerSuccess = '原手机号验证通过，请绑定新手机号';
      });
    } on VibeAuthException catch (e) {
      if (!mounted) return;
      _setFeedback(error: e.friendlyMessage);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _sendNewPhoneSms({VibeCaptchaSubmission? captcha}) async {
    final phone = normalizeChinaPhone(_rebindNewPhoneController.text);
    if (!isValidChinaPhone(phone)) {
      _setFeedback(error: '请输入正确的 11 位中国大陆手机号');
      return;
    }
    await _sendAccountSms(
      phone: phone,
      scene: 'bind_new',
      successMessage: '验证码已发送至新手机号',
      captcha: captcha,
    );
  }

  Future<void> _confirmRebindNewPhone() async {
    final phone = normalizeChinaPhone(_rebindNewPhoneController.text);
    final code = _rebindNewCodeController.text.replaceAll(RegExp(r'[^0-9]'), '');
    if (!isValidChinaPhone(phone)) {
      _setFeedback(error: '请输入正确的 11 位中国大陆手机号');
      return;
    }
    if (code.length != 6) {
      _setFeedback(error: '请输入 6 位短信验证码');
      return;
    }
    setState(() {
      _busy = true;
      _bannerError = null;
      _bannerSuccess = null;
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
        _bannerSuccess = '手机号已更换成功';
      });
    } on VibeAuthException catch (e) {
      if (!mounted) return;
      _setFeedback(error: e.friendlyMessage);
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
      successMessage: '注销验证码已发送至当前绑定手机号',
      captcha: captcha,
    );
  }

  Future<void> _confirmDeleteAccount() async {
    final code = _deleteCodeController.text.replaceAll(RegExp(r'[^0-9]'), '');
    if (code.length != 6) {
      _setFeedback(error: '请输入 6 位短信验证码');
      return;
    }
    if (!_deleteConfirmed) {
      _setFeedback(error: '请先勾选确认注销条款');
      return;
    }
    setState(() {
      _busy = true;
      _bannerError = null;
      _bannerSuccess = null;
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
      _setFeedback(error: e.friendlyMessage);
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
    final glass = VibeGlassTheme.of(context);
    return showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: glass.isDark ? const Color(0xFF1E2840) : Colors.white,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
        title: Text(
          title,
          style: TextStyle(
            fontSize: 16,
            fontWeight: FontWeight.w700,
            color: glass.textPrimary,
          ),
        ),
        content: Text(
          message,
          style: TextStyle(fontSize: 13.5, color: glass.textSecondary),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: Text('取消', style: TextStyle(color: glass.textSecondary)),
          ),
          TextButton(
            key: const ValueKey('vibe-confirm-dialog-ok'),
            onPressed: () => Navigator.of(ctx).pop(true),
            style: TextButton.styleFrom(
              foregroundColor:
                  destructive ? glass.coral : glass.brandOrbitStart,
            ),
            child: Text(
              confirmLabel,
              style: const TextStyle(fontWeight: FontWeight.w700),
            ),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final glass = VibeGlassTheme.of(context);
    final user = widget.authService.currentUser;
    if (user == null) {
      return const SizedBox.shrink();
    }

    final surfaceColor = glass.isDark
        ? const Color.fromRGBO(28, 36, 56, 0.90)
        : const Color.fromRGBO(255, 255, 255, 0.92);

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
                      _buildHeader(glass, user),
                      Divider(height: 1, color: glass.divider),
                      Flexible(
                        child: SingleChildScrollView(
                          padding: const EdgeInsets.fromLTRB(26, 20, 26, 20),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              if (_bannerError != null) ...[
                                _FeedbackBanner(
                                  message: _bannerError!,
                                  isError: true,
                                ),
                                const SizedBox(height: 14),
                              ] else if (_bannerSuccess != null) ...[
                                _FeedbackBanner(
                                  message: _bannerSuccess!,
                                  isError: false,
                                ),
                                const SizedBox(height: 14),
                              ],
                              if (_subView == _AccountSubView.main)
                                _buildMainContent(glass, user)
                              else if (_subView == _AccountSubView.rebindPhone)
                                _buildRebindPhoneView(glass, user)
                              else
                                _buildDeleteAccountView(glass, user),
                            ],
                          ),
                        ),
                      ),
                      if (_subView == _AccountSubView.main) ...[
                        Divider(height: 1, color: glass.divider),
                        _buildFooter(glass),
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

  Widget _buildHeader(VibeGlassTheme glass, VibeUserProfile user) {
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
              gradient: glass.orbitGradient,
              boxShadow: [
                BoxShadow(
                  color: glass.brandOrbitStart.withAlpha(65),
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
                color: glass.isDark ? const Color(0xFF0F172A) : Colors.white,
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
                        label: '保存',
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
                        label: '取消',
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
                        label: '改昵称',
                        padding: const EdgeInsets.symmetric(
                            horizontal: 10, vertical: 4),
                        fontSize: 11.5,
                        fontWeight: FontWeight.w600,
                        borderRadius: 999,
                        onPressed: () {
                          _nicknameController.text = user.effectiveDisplayName;
                          setState(() {
                            _editingNickname = true;
                            _bannerError = null;
                            _bannerSuccess = null;
                          });
                        },
                      ),
                    ],
                  ),
                const SizedBox(height: 4),
                Text(
                  user.maskedPhone.isNotEmpty ? '+86 ${user.maskedPhone}' : '',
                  style: glass.monoStyle(
                    fontSize: 12.5,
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

  Widget _buildMainContent(VibeGlassTheme glass, VibeUserProfile user) {
    final hasCurrentBound = _devices.any((d) => d.isCurrent && d.bound);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // Logged-in devices header
        Row(
          children: [
            Text(
              '已登录设备 ($_boundCount / $_maxDevices)',
              style: TextStyle(
                fontSize: 14,
                fontWeight: FontWeight.w700,
                color: glass.textPrimary,
              ),
            ),
            const Spacer(),
            TextButton(
              key: const ValueKey('vibe-account-revoke-others-btn'),
              onPressed: _busy ? null : _confirmAndRevokeOthers,
              style: TextButton.styleFrom(
                foregroundColor: glass.coral,
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
              ),
              child: const Text(
                '退出其他设备',
                style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600),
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
                    '当前设备尚未加入绑定列表，请移除旧设备后重新绑定',
                    style: TextStyle(fontSize: 12.5, color: glass.textPrimary),
                  ),
                ),
                const SizedBox(width: 8),
                VibeGlassCapsule(
                  key: const ValueKey('vibe-account-bind-current-btn'),
                  label: '绑定当前设备',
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
              '暂无已绑定的设备',
              style: TextStyle(fontSize: 13, color: glass.textMuted),
            ),
          )
        else
          Column(
            children: [
              for (var i = 0; i < _devices.length; i++) ...[
                _buildDeviceRow(glass, _devices[i]),
                if (i < _devices.length - 1) const SizedBox(height: 8),
              ],
            ],
          ),

        const SizedBox(height: 18),

        // Two side-by-side setting tiles (responsive)
        LayoutBuilder(
          builder: (context, constraints) {
            final sideBySide = constraints.maxWidth >= 520;
            final passwordlessTile = _buildPasswordlessTile(glass, user);
            final rebindTile = _buildRebindPhoneTile(glass, user);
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

        // Admin-only Invites section (strictly hidden for regular users)
        if (user.hasAdminRole) ...[
          const SizedBox(height: 20),
          _buildAdminInvitesSection(glass),
        ],
      ],
    );
  }

  Widget _buildDeviceRow(VibeGlassTheme glass, VibeAccountDevice dev) {
    final badgeText = dev.isCurrent ? '当前设备' : (dev.online ? '在线' : '离线');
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
                  '${dev.platformLabel} · ${dev.activityLabel(_serverTime)}',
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
              label: '移除',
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

  Widget _buildPasswordlessTile(VibeGlassTheme glass, VibeUserProfile user) {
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
                  '连接自己的电脑免输密码',
                  style: TextStyle(
                    fontSize: 13.5,
                    fontWeight: FontWeight.w600,
                    color: glass.textPrimary,
                  ),
                ),
                const SizedBox(height: 3),
                Text(
                  '登录同一账号的 Mac 点一下直接连',
                  style: TextStyle(fontSize: 11.5, color: glass.textSecondary),
                ),
              ],
            ),
          ),
          const SizedBox(width: 10),
          Switch(
            key: const ValueKey('vibe-account-passwordless-switch'),
            value: user.allowPasswordless,
            activeThumbColor: Colors.white,
            activeTrackColor: glass.mint,
            onChanged: _busy ? null : _togglePasswordless,
          ),
        ],
      ),
    );
  }

  Widget _buildRebindPhoneTile(VibeGlassTheme glass, VibeUserProfile user) {
    return InkWell(
      key: const ValueKey('vibe-account-rebind-phone-tile'),
      borderRadius: BorderRadius.circular(16),
      onTap: _busy
          ? null
          : () {
              _resetRebindState();
              setState(() {
                _subView = _AccountSubView.rebindPhone;
                _bannerError = null;
                _bannerSuccess = null;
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
                    '更换手机号',
                    style: TextStyle(
                      fontSize: 13.5,
                      fontWeight: FontWeight.w600,
                      color: glass.textPrimary,
                    ),
                  ),
                  const SizedBox(height: 3),
                  Text(
                    '当前绑定 ${user.maskedPhone}',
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

  Widget _buildAdminInvitesSection(VibeGlassTheme glass) {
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
              Text(
                '我的邀请码',
                style: TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w700,
                  color: glass.textPrimary,
                ),
              ),
              const SizedBox(width: 8),
              Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 8, vertical: 2.5),
                decoration: BoxDecoration(
                  color: glass.amber.withAlpha(35),
                  borderRadius: BorderRadius.circular(999),
                ),
                child: Text(
                  '仅你可见',
                  style: TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w700,
                    color: glass.amber,
                  ),
                ),
              ),
              const Spacer(),
              VibeGlassCapsule(
                key: const ValueKey('vibe-admin-create-invite-toggle'),
                label: _showCreateInvite ? '收起' : '+ 生成新邀请码',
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
                      Text('可用次数',
                          style: TextStyle(
                              fontSize: 12, color: glass.textSecondary)),
                      for (final count in const [1, 5, 10])
                        ChoiceChip(
                          label: Text('$count 次'),
                          selected: _inviteMaxUses == count,
                          onSelected: (_) =>
                              setState(() => _inviteMaxUses = count),
                        ),
                      const SizedBox(width: 8),
                      Text('有效期',
                          style: TextStyle(
                              fontSize: 12, color: glass.textSecondary)),
                      for (final days in const [7, 30, 90])
                        ChoiceChip(
                          label: Text('$days 天'),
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
                              hintText: '备注（如：给朋友试用）',
                              hintStyle: TextStyle(
                                  fontSize: 12.5, color: glass.textMuted),
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(width: 10),
                      VibeOrbitButton(
                        key: const ValueKey('vibe-admin-create-invite-submit'),
                        label: '立即生成',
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
              '还没有生成邀请码，点击右上角即可创建',
              style: TextStyle(fontSize: 12.5, color: glass.textSecondary),
            )
          else
            Column(
              children: [
                for (var i = 0; i < invites.length; i++) ...[
                  _buildInviteRow(glass, invites[i]),
                  if (i < invites.length - 1) const SizedBox(height: 8),
                ],
              ],
            ),
        ],
      ),
    );
  }

  Widget _buildInviteRow(VibeGlassTheme glass, VibeInviteItem inv) {
    final inactiveLabel = inv.revoked
        ? '已作废'
        : (inv.isExhausted ? '已用完' : (inv.isExpired ? '已过期' : ''));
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
                '${inv.usedCount}/${inv.maxUses} 已用',
              ].join(' · '),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 12, color: glass.textSecondary),
            ),
          ),
          if (inv.isActive) ...[
            VibeGlassCapsule(
              key: ValueKey('vibe-invite-copy-${inv.code}'),
              label: '复制',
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
              child: const Text('作废', style: TextStyle(fontSize: 12)),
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

  Widget _buildRebindPhoneView(VibeGlassTheme glass, VibeUserProfile user) {
    return Column(
      key: const ValueKey('vibe-rebind-phone-view'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            VibeGlassCapsule(
              label: '返回账号设置',
              icon: Icons.arrow_back_rounded,
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
              fontSize: 12,
              onPressed: () {
                _resetRebindState();
                setState(() {
                  _subView = _AccountSubView.main;
                  _bannerError = null;
                  _bannerSuccess = null;
                });
              },
            ),
            const SizedBox(width: 12),
            Text(
              _rebindStep == 1 ? '更换手机号 · 第 1 步：验证原手机' : '更换手机号 · 第 2 步：绑定新手机',
              style: TextStyle(
                fontSize: 15,
                fontWeight: FontWeight.w700,
                color: glass.textPrimary,
              ),
            ),
          ],
        ),
        const SizedBox(height: 18),
        if (_rebindStep == 1) ...[
          Text(
            '先验证当前绑定手机号 +86 ${user.maskedPhone}',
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
                  hintText: '输入 6 位短信验证码',
                  digitsOnly: true,
                  maxLength: 6,
                ),
              ),
              const SizedBox(width: 10),
              VibeGlassCapsule(
                key: const ValueKey('vibe-rebind-send-old-btn'),
                label: _oldCodeCooldown > 0 ? '${_oldCodeCooldown}s' : '获取验证码',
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
              label: '下一步',
              onPressed: _busy ? null : _verifyRebindOldCode,
            ),
          ),
        ] else ...[
          Text(
            '请输入需要绑定的新手机号并完成短信验证',
            style: TextStyle(fontSize: 13, color: glass.textSecondary),
          ),
          const SizedBox(height: 12),
          _buildTextInputBox(
            glass,
            key: const ValueKey('vibe-rebind-new-phone'),
            controller: _rebindNewPhoneController,
            hintText: '输入 11 位新手机号',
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
                  hintText: '输入 6 位新手机验证码',
                  digitsOnly: true,
                  maxLength: 6,
                ),
              ),
              const SizedBox(width: 10),
              VibeGlassCapsule(
                key: const ValueKey('vibe-rebind-send-new-btn'),
                label: _newCodeCooldown > 0 ? '${_newCodeCooldown}s' : '获取验证码',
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
              Text(
                '换绑后同时退出其他设备',
                style: TextStyle(fontSize: 12.5, color: glass.textSecondary),
              ),
            ],
          ),
          const SizedBox(height: 14),
          Align(
            alignment: Alignment.centerRight,
            child: VibeOrbitButton(
              key: const ValueKey('vibe-rebind-confirm-btn'),
              label: '确认更换手机号',
              onPressed: _busy ? null : _confirmRebindNewPhone,
            ),
          ),
        ],
      ],
    );
  }

  Widget _buildDeleteAccountView(VibeGlassTheme glass, VibeUserProfile user) {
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
              label: '返回账号设置',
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
                  _bannerError = null;
                  _bannerSuccess = null;
                });
              },
            ),
            const SizedBox(width: 12),
            Text(
              '注销账号',
              style: TextStyle(
                fontSize: 15,
                fontWeight: FontWeight.w700,
                color: glass.coral,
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
            '注销账号后，将立即退出所有设备登录状态并永久清除已绑定的设备列表与个人设置，此操作不可恢复。',
            style: TextStyle(fontSize: 13, height: 1.45, color: glass.coral),
          ),
        ),
        const SizedBox(height: 16),
        Text(
          '向当前绑定手机号 +86 ${user.maskedPhone} 发送注销验证码',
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
                hintText: '输入 6 位短信验证码',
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
                  : '获取验证码',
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
                '我已知晓后果，确认永久注销当前账号',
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
            child: const Text(
              '确认注销账号',
              style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w700),
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildFooter(VibeGlassTheme glass) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(26, 14, 26, 16),
      child: Row(
        children: [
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
                      _bannerError = null;
                      _bannerSuccess = null;
                    });
                  },
            style: TextButton.styleFrom(
              foregroundColor: glass.textMuted,
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
            ),
            child: const Text('注销账号', style: TextStyle(fontSize: 12.5)),
          ),
          const Spacer(),
          VibeGlassCapsule(
            key: const ValueKey('vibe-account-logout-btn'),
            label: '退出登录',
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
    return glass.isDark
        ? const Color.fromRGBO(14, 19, 32, 0.56)
        : const Color.fromRGBO(243, 246, 252, 0.88);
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
