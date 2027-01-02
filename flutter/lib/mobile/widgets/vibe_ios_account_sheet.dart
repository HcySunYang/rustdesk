import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_hbb/common/vibe_auth_service.dart';
import 'package:flutter_hbb/common/vibe_glass/vibe_glass_dialogs.dart';
import 'package:flutter_hbb/common/vibe_glass/vibe_glass_form_dialogs.dart';
import 'package:flutter_hbb/common/vibe_glass/vibe_glass_theme.dart';
import 'package:flutter_hbb/common/vibe_glass/vibe_glass_widgets.dart';
import 'package:flutter_hbb/common/vibe_l10n/vibe_l10n.dart';
import 'package:flutter_hbb/mobile/widgets/vibe_ios_modal_sheet.dart';

const double _kIosAccountTabletBreakpoint = 700.0;

/// Presents the iOS / iPadOS Account & Device Center sheet (`P06` Light & Dark,
/// zero `BackdropFilter`).
///
/// Uses a Bottom Sheet with grabber handle on iPhone (`< 700pt`) and a
/// centered floating liquid-glass dialog on iPad (`>= 700pt`).
Future<void> showVibeIosAccountSheet(
  BuildContext context, {
  required VibeAuthService authService,
  VoidCallback? onDevicesMutated,
  VoidCallback? onSignedOut,
}) {
  final width = MediaQuery.sizeOf(context).width;
  final isDark = Theme.of(context).brightness == Brightness.dark;

  if (width >= _kIosAccountTabletBreakpoint) {
    return showGeneralDialog<void>(
      context: context,
      barrierDismissible: true,
      barrierLabel: context.vibeL10n.accountBarrierLabel,
      barrierColor: Colors.black.withAlpha(isDark ? 150 : 75),
      transitionDuration: const Duration(milliseconds: 180),
      pageBuilder: (ctx, animation, secondaryAnimation) {
        return Center(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 500),
              child: VibeIosAccountSheet(
                authService: authService,
                isSheetPresentation: false,
                onDevicesMutated: onDevicesMutated,
                onSignedOut: onSignedOut,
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

  return showVibeIosModalSheet<void>(
    context: context,
    barrierLabel: context.vibeL10n.accountBarrierLabel,
    barrierColor: Colors.black.withAlpha(isDark ? 155 : 78),
    builder: (ctx, scrollController) => VibeIosAccountSheet(
      authService: authService,
      isSheetPresentation: true,
      scrollController: scrollController,
      onDevicesMutated: onDevicesMutated,
      onSignedOut: onSignedOut,
    ),
  );
}

class VibeIosAccountSheet extends StatefulWidget {
  const VibeIosAccountSheet({
    super.key,
    required this.authService,
    this.isSheetPresentation = true,
    this.scrollController,
    this.onDevicesMutated,
    this.onSignedOut,
  });

  final VibeAuthService authService;
  final bool isSheetPresentation;
  final ScrollController? scrollController;
  final VoidCallback? onDevicesMutated;
  final VoidCallback? onSignedOut;

  @override
  State<VibeIosAccountSheet> createState() => _VibeIosAccountSheetState();
}

class _VibeIosAccountSheetState extends State<VibeIosAccountSheet> {
  bool _loadingDevices = true;
  bool _busy = false;
  bool _closingForAuthExpiry = false;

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

  // Admin VIP pass creator
  bool _showCreatePass = false;
  int _passMaxUses = 5;
  int _passExpiresDays = 14;
  final TextEditingController _passNameController = TextEditingController();
  final TextEditingController _passNoteController = TextEditingController();
  VibeIssuedAccessPass? _recentlyIssuedPass;

  @override
  void initState() {
    super.initState();
    widget.authService.addListener(_onAuthChanged);
    _loadInitialData();
  }

  @override
  void dispose() {
    widget.authService.removeListener(_onAuthChanged);
    _nicknameController.dispose();
    _inviteNoteController.dispose();
    _passNameController.dispose();
    _passNoteController.dispose();
    super.dispose();
  }

  void _onAuthChanged() {
    if (!mounted) return;
    if (widget.authService.currentUser == null && !_closingForAuthExpiry) {
      _closingForAuthExpiry = true;
      widget.onSignedOut?.call();
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) Navigator.of(context).maybePop();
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
      _setFeedback(error: (s) => e.localizedMessage(s));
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

  Future<bool?> _confirm({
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
      barrierColor: Colors.black.withAlpha(isDark ? 150 : 80),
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
            : VibeGlassBadgeTone.indigo,
        cancelLabel: ctx.vibeL10n.commonCancel,
        confirmLabel: confirmLabel,
        confirmVariant: destructive
            ? VibeGlassButtonVariant.danger
            : VibeGlassButtonVariant.primary,
        confirmKey: const ValueKey('vibe-ios-confirm-dialog-ok'),
        onCancel: () => Navigator.of(ctx).pop(false),
        onConfirm: () => Navigator.of(ctx).pop(true),
      ),
    );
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

  Future<void> _removeDevice(VibeAccountDevice device) async {
    final l10n = context.vibeL10n;
    final ok = await _confirm(
      title: l10n.accountRemoveDeviceTitle,
      message: l10n.accountRemoveDeviceConfirmMsg(device.displayTitle),
      confirmLabel: l10n.accountRemoveDeviceConfirmBtn,
      destructive: true,
    );
    if (ok != true || !mounted) return;

    setState(() {
      _busy = true;
      _bannerErrorBuilder = null;
      _bannerSuccessBuilder = null;
    });
    try {
      await widget.authService.removeDevice(device.deviceId);
      if (!mounted) return;
      widget.onDevicesMutated?.call();
      await _loadDevices();
      if (!mounted) return;
      _setFeedback(success: (s) => s.accountDeviceRemoved(device.displayTitle));
    } on VibeAuthException catch (e) {
      if (!mounted) return;
      _setFeedback(error: (s) => e.localizedMessage(s));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _revokeOtherSessions() async {
    final l10n = context.vibeL10n;
    final ok = await _confirm(
      title: l10n.accountRevokeOthersTitle,
      message: l10n.iosAccountRevokeOthersConfirmBody,
      confirmLabel: l10n.iosAccountRevokeOthersBtn,
      destructive: true,
    );
    if (ok != true || !mounted) return;

    setState(() {
      _busy = true;
      _bannerErrorBuilder = null;
      _bannerSuccessBuilder = null;
    });
    try {
      await widget.authService.revokeOtherSessions();
      if (!mounted) return;
      _setFeedback(success: (s) => s.accountRevokeOthersSuccess);
    } on VibeAuthException catch (e) {
      if (!mounted) return;
      _setFeedback(error: (s) => e.localizedMessage(s));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _createInvite() async {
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

  Future<void> _copyInviteCode(VibeInviteItem item) async {
    await Clipboard.setData(ClipboardData(text: item.formattedCode));
    if (!mounted) return;
    _setFeedback(
      success: (s) => s.workbenchToastInviteCopied(item.formattedCode),
    );
  }

  Future<void> _revokeInvite(VibeInviteItem item) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _bannerErrorBuilder = null;
      _bannerSuccessBuilder = null;
    });
    try {
      await widget.authService.revokeInvite(item.code);
      if (!mounted) return;
      _setFeedback(
        success: (s) => s.accountInviteRevoked(item.formattedCode),
      );
    } on VibeAuthException catch (e) {
      if (!mounted) return;
      _setFeedback(error: (s) => e.localizedMessage(s));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _createAccessPass() async {
    if (_busy) return;
    final name = _passNameController.text.trim();
    if (name.isEmpty) {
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
        displayName: name,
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
      });
    } on VibeAuthException catch (e) {
      if (!mounted) return;
      _setFeedback(error: (s) => e.localizedMessage(s));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _copyPassShare(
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

  Future<void> _copyPassLink(VibeIssuedAccessPass issued) async {
    await Clipboard.setData(ClipboardData(text: issued.activateUrl));
    if (!mounted) return;
    _setFeedback(success: (s) => s.accountAdminPassCopiedLinkToast);
  }

  Future<void> _copyPassCode(VibeIssuedAccessPass issued) async {
    await Clipboard.setData(ClipboardData(text: issued.formattedCode));
    if (!mounted) return;
    _setFeedback(success: (s) => s.accountAdminPassCopiedCodeToast);
  }

  Future<void> _revokePass(
    VibeAccessPassItem item, {
    required bool revokeSessions,
  }) async {
    final l10n = context.vibeL10n;
    if (revokeSessions) {
      final ok = await _confirm(
        title: l10n.accountAdminPassRevokeAllTitle,
        message: l10n.accountAdminPassRevokeAllConfirmMsg(item.displayName),
        confirmLabel: l10n.accountAdminPassRevokeAllConfirmBtn,
        destructive: true,
      );
      if (ok != true || !mounted) return;
    }
    setState(() {
      _busy = true;
      _bannerErrorBuilder = null;
      _bannerSuccessBuilder = null;
    });
    try {
      await widget.authService.revokeAdminPass(
        item.id,
        revokeSessions: revokeSessions,
      );
      if (!mounted) return;
      _setFeedback(
        success: (s) => revokeSessions
            ? s.accountAdminPassRevokedAllToast(item.displayName)
            : s.accountAdminPassDisabledToast(item.displayName),
      );
    } on VibeAuthException catch (e) {
      if (!mounted) return;
      _setFeedback(error: (s) => e.localizedMessage(s));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _confirmSignOut() async {
    final l10n = context.vibeL10n;
    final ok = await _confirm(
      title: l10n.iosAccountSignOutConfirmTitle,
      message: l10n.iosAccountSignOutConfirmBody,
      confirmLabel: l10n.accountSignOutBtn,
      destructive: true,
    );
    if (ok != true || !mounted) return;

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

  Color _sectionBg(VibeGlassTheme glass) {
    return glass.surfaceInset;
  }

  @override
  Widget build(BuildContext context) {
    final glass = VibeGlassTheme.of(context);
    final l10n = context.vibeL10n;
    final user = widget.authService.currentUser;
    if (user == null) {
      return const SizedBox.shrink();
    }

    final surfaceBg = glass.isDark
        ? const Color.fromRGBO(23, 25, 33, 0.97)
        : const Color.fromRGBO(255, 255, 255, 0.97);
    final borderRadius = widget.isSheetPresentation
        ? const BorderRadius.vertical(top: Radius.circular(28))
        : BorderRadius.circular(26);
    final errorMsg = _bannerErrorBuilder?.call(l10n);
    final successMsg = _bannerSuccessBuilder?.call(l10n);

    return Material(
      type: MaterialType.transparency,
      child: AnimatedPadding(
        duration: const Duration(milliseconds: 140),
        curve: Curves.easeOutCubic,
        padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
        child: Container(
          key: const ValueKey('vibe-ios-account-sheet'),
          decoration: BoxDecoration(
            color: surfaceBg,
            borderRadius: borderRadius,
            border: Border.all(
              color: glass.isDark
                  ? glass.glassBorderInner
                  : glass.glassBorderOuter,
            ),
            boxShadow: [
              BoxShadow(
                color: glass.isDark
                    ? const Color.fromRGBO(2, 6, 23, 0.56)
                    : const Color.fromRGBO(15, 23, 42, 0.14),
                blurRadius: 30,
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
                      pillKey: ValueKey('vibe-ios-account-grabber'),
                      topPadding: 10,
                      bottomPadding: 10,
                    ),
                  Flexible(
                    child: SingleChildScrollView(
                      controller: widget.scrollController,
                      padding: EdgeInsets.fromLTRB(
                        18,
                        widget.isSheetPresentation ? 2 : 20,
                        18,
                        20,
                      ),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          _buildProfileCard(glass, l10n, user),
                          if (successMsg != null) ...[
                            const SizedBox(height: 10),
                            _buildFeedbackBanner(glass, successMsg,
                                isError: false),
                          ],
                          if (errorMsg != null) ...[
                            const SizedBox(height: 10),
                            _buildFeedbackBanner(glass, errorMsg,
                                isError: true),
                          ],
                          const SizedBox(height: 14),
                          _buildDevicesSection(glass, l10n),
                          const SizedBox(height: 14),
                          _buildSecuritySection(glass, l10n, user),
                          if (widget.authService.isAdmin) ...[
                            const SizedBox(height: 14),
                            _buildAdminInvitesSection(glass, l10n),
                            const SizedBox(height: 14),
                            _buildAdminPassesSection(glass, l10n),
                          ],
                          const SizedBox(height: 16),
                          VibeGlassDialogButton(
                            key: const ValueKey('vibe-ios-account-signout-btn'),
                            label: l10n.accountSignOutBtn,
                            variant: VibeGlassButtonVariant.dangerSoft,
                            minHeight: 46,
                            onPressed: _busy ? null : _confirmSignOut,
                          ),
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

  Widget _buildProfileCard(
    VibeGlassTheme glass,
    VibeStrings l10n,
    VibeUserProfile user,
  ) {
    final initials = computeAvatarInitials(user.effectiveDisplayName);
    final phoneLabel = user.maskedPhone.trim().isNotEmpty
        ? '+86 ${user.maskedPhone}'
        : l10n.accountDirectAccessSubtitle;

    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: _sectionBg(glass),
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: glass.divider),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Container(
                width: 48,
                height: 48,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  gradient: glass.orbitGradient,
                ),
                alignment: Alignment.center,
                child: Text(
                  initials,
                  style: TextStyle(
                    fontSize: 18,
                    fontWeight: FontWeight.w700,
                    color:
                        glass.isDark ? const Color(0xFF0F172A) : Colors.white,
                  ),
                ),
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
                            user.effectiveDisplayName,
                            key: const ValueKey('vibe-ios-account-display-name'),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 16,
                              fontWeight: FontWeight.w700,
                              color: glass.textPrimary,
                            ),
                          ),
                        ),
                        if (user.hasAdminRole) ...[
                          const SizedBox(width: 6),
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 7,
                              vertical: 2,
                            ),
                            decoration: BoxDecoration(
                              color: glass.brandSoft,
                              borderRadius: BorderRadius.circular(999),
                            ),
                            child: Text(
                              l10n.workbenchAdminOnlyBadge,
                              style: TextStyle(
                                fontSize: 10.5,
                                fontWeight: FontWeight.w600,
                                color: glass.brandOrbitStart,
                              ),
                            ),
                          ),
                        ],
                      ],
                    ),
                    const SizedBox(height: 3),
                    Text(
                      phoneLabel,
                      key: const ValueKey('vibe-ios-account-masked-phone'),
                      style: glass.monoStyle(
                        fontSize: 12.5,
                        color: glass.textSecondary,
                      ),
                    ),
                  ],
                ),
              ),
              SizedBox(
                height: 44,
                child: TextButton(
                  key: const ValueKey('vibe-ios-account-edit-nickname-btn'),
                  onPressed: _busy
                      ? null
                      : () {
                          setState(() {
                            _editingNickname = !_editingNickname;
                            if (_editingNickname) {
                              _nicknameController.text =
                                  user.effectiveDisplayName;
                            }
                          });
                        },
                  child: Text(
                    _editingNickname
                        ? l10n.commonCancel
                        : l10n.accountEditNicknameBtn,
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
          if (_editingNickname) ...[
            const SizedBox(height: 10),
            Row(
              children: [
                Expanded(
                  child: TextField(
                    key: const ValueKey('vibe-ios-account-nickname-input'),
                    controller: _nicknameController,
                    maxLength: 24,
                    decoration: InputDecoration(
                      counterText: '',
                      hintText: l10n.authOnboardingNicknameHint,
                    ),
                    onSubmitted: (_) => _saveNickname(),
                  ),
                ),
                const SizedBox(width: 8),
                VibeGlassDialogButton(
                  key: const ValueKey('vibe-ios-account-save-nickname-btn'),
                  label: l10n.commonSave,
                  minHeight: 44,
                  onPressed: _busy ? null : _saveNickname,
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildFeedbackBanner(
    VibeGlassTheme glass,
    String text, {
    required bool isError,
  }) {
    final fg = isError ? glass.coral : glass.mint;
    final bg = isError ? glass.coralSoft : glass.mintSoft;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: fg.withAlpha(85)),
      ),
      child: Text(
        text,
        style: TextStyle(
          fontSize: 12.5,
          fontWeight: FontWeight.w500,
          color: fg,
        ),
      ),
    );
  }

  Widget _buildDevicesSection(VibeGlassTheme glass, VibeStrings l10n) {
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: _sectionBg(glass),
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: glass.divider),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Icon(Icons.devices_rounded, size: 17, color: glass.brandOrbitStart),
              const SizedBox(width: 7),
              Expanded(
                child: Text(
                  l10n.accountDevicesHeader(_boundCount, _maxDevices),
                  style: TextStyle(
                    fontSize: 13.5,
                    fontWeight: FontWeight.w700,
                    color: glass.textPrimary,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          if (_loadingDevices)
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 14),
              child: Center(
                child: SizedBox(
                  width: 22,
                  height: 22,
                  child: CircularProgressIndicator(strokeWidth: 2.2),
                ),
              ),
            )
          else if (_devices.isEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 10),
              child: Text(
                l10n.accountNoDevices,
                style: TextStyle(fontSize: 12.5, color: glass.textMuted),
              ),
            )
          else
            ..._devices.map((device) => _buildDeviceRow(glass, l10n, device)),
        ],
      ),
    );
  }

  Widget _buildDeviceRow(
    VibeGlassTheme glass,
    VibeStrings l10n,
    VibeAccountDevice device,
  ) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
        decoration: BoxDecoration(
          color: glass.isDark
              ? const Color.fromRGBO(14, 19, 32, 0.48)
              : Colors.white.withAlpha(220),
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: glass.divider),
        ),
        child: Row(
          children: [
            VibeDeviceGlyph(
              formFactor: device.formFactor,
              online: device.online,
              size: 40,
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Flexible(
                        child: Text(
                          device.displayTitle,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 13.5,
                            fontWeight: FontWeight.w600,
                            color: glass.textPrimary,
                          ),
                        ),
                      ),
                      if (device.isCurrent) ...[
                        const SizedBox(width: 6),
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 6,
                            vertical: 2,
                          ),
                          decoration: BoxDecoration(
                            color: glass.mintSoft,
                            borderRadius: BorderRadius.circular(999),
                          ),
                          child: Text(
                            l10n.accountCurrentDeviceBadge,
                            style: TextStyle(
                              fontSize: 10,
                              fontWeight: FontWeight.w600,
                              color: glass.mint,
                            ),
                          ),
                        ),
                      ],
                    ],
                  ),
                  const SizedBox(height: 2),
                  Text(
                    '${device.platformLabel} · ${device.activityLabel(_serverTime, l10n)}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 11.5,
                      color: device.online ? glass.mint : glass.textMuted,
                    ),
                  ),
                ],
              ),
            ),
            if (!device.isCurrent)
              SizedBox(
                height: 44,
                child: TextButton(
                  key: ValueKey('vibe-ios-account-remove-device-${device.deviceId}'),
                  onPressed: _busy ? null : () => _removeDevice(device),
                  child: Text(
                    l10n.accountRemoveBtn,
                    style: TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w600,
                      color: glass.coral,
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _buildSecuritySection(
    VibeGlassTheme glass,
    VibeStrings l10n,
    VibeUserProfile user,
  ) {
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: _sectionBg(glass),
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: glass.divider),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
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
                    const SizedBox(height: 2),
                    Text(
                      l10n.accountPasswordlessSubtitle,
                      style: TextStyle(
                        fontSize: 11.5,
                        color: glass.textSecondary,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              Switch.adaptive(
                key: const ValueKey('vibe-ios-account-passwordless-switch'),
                value: user.allowPasswordless,
                activeTrackColor: glass.switchOnTrackStart,
                activeThumbColor: glass.switchOnThumb,
                onChanged: _busy ? null : _togglePasswordless,
              ),
            ],
          ),
          const SizedBox(height: 8),
          Divider(height: 1, color: glass.divider),
          const SizedBox(height: 8),
          Align(
            alignment: Alignment.centerLeft,
            child: SizedBox(
              height: 44,
              child: TextButton.icon(
                key: const ValueKey('vibe-ios-account-revoke-others-btn'),
                onPressed: _busy ? null : _revokeOtherSessions,
                icon: Icon(Icons.logout_rounded, size: 16, color: glass.amber),
                label: Text(
                  l10n.iosAccountRevokeOthersBtn,
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    color: glass.amber,
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildAdminInvitesSection(VibeGlassTheme glass, VibeStrings l10n) {
    final invites = widget.authService.invites;
    return Container(
      key: const ValueKey('vibe-ios-admin-invites-section'),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: _sectionBg(glass),
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: glass.divider),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Icon(Icons.confirmation_number_outlined,
                  size: 17, color: glass.brandOrbitStart),
              const SizedBox(width: 7),
              Expanded(
                child: Text(
                  l10n.workbenchAdminInvitesTitle,
                  style: TextStyle(
                    fontSize: 13.5,
                    fontWeight: FontWeight.w700,
                    color: glass.textPrimary,
                  ),
                ),
              ),
              SizedBox(
                height: 44,
                child: TextButton(
                  key: const ValueKey('vibe-ios-admin-toggle-invite-btn'),
                  onPressed: () =>
                      setState(() => _showCreateInvite = !_showCreateInvite),
                  child: Text(
                    _showCreateInvite
                        ? l10n.accountInviteCollapse
                        : l10n.workbenchAdminCreateInvite,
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
          if (_showCreateInvite) ...[
            const SizedBox(height: 8),
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: [1, 5, 10].map((uses) {
                final selected = _inviteMaxUses == uses;
                return ChoiceChip(
                  label: Text(l10n.accountInviteUsesChip(uses)),
                  selected: selected,
                  onSelected: (_) => setState(() => _inviteMaxUses = uses),
                );
              }).toList(),
            ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: [7, 30, 90].map((days) {
                final selected = _inviteExpiresDays == days;
                return ChoiceChip(
                  label: Text(l10n.accountInviteDaysChip(days)),
                  selected: selected,
                  onSelected: (_) => setState(() => _inviteExpiresDays = days),
                );
              }).toList(),
            ),
            const SizedBox(height: 8),
            TextField(
              key: const ValueKey('vibe-ios-admin-invite-note-input'),
              controller: _inviteNoteController,
              decoration: InputDecoration(hintText: l10n.accountInviteNoteHint),
            ),
            const SizedBox(height: 10),
            VibeGlassDialogButton(
              key: const ValueKey('vibe-ios-admin-create-invite-submit'),
              label: l10n.accountInviteGenerateBtn,
              minHeight: 44,
              onPressed: _busy ? null : _createInvite,
            ),
            const SizedBox(height: 10),
          ],
          if (invites.isEmpty)
            Text(
              l10n.accountInviteEmptyHint,
              style: TextStyle(fontSize: 12, color: glass.textMuted),
            )
          else
            ...invites.map((item) => Padding(
                  padding: const EdgeInsets.only(top: 6),
                  child: Row(
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              item.formattedCode,
                              style: glass.monoStyle(
                                fontSize: 13.5,
                                fontWeight: FontWeight.w700,
                                color: item.isActive
                                    ? glass.textPrimary
                                    : glass.textMuted,
                              ),
                            ),
                            Text(
                              l10n.accountInviteUsedCount(
                                item.usedCount,
                                item.maxUses,
                              ),
                              style: TextStyle(
                                fontSize: 11.5,
                                color: glass.textSecondary,
                              ),
                            ),
                          ],
                        ),
                      ),
                      if (item.isActive) ...[
                        SizedBox(
                          height: 44,
                          child: TextButton(
                            key: ValueKey('vibe-ios-copy-invite-${item.code}'),
                            onPressed: () => _copyInviteCode(item),
                            child: Text(l10n.commonCopy),
                          ),
                        ),
                        SizedBox(
                          height: 44,
                          child: TextButton(
                            key: ValueKey('vibe-ios-revoke-invite-${item.code}'),
                            onPressed: _busy ? null : () => _revokeInvite(item),
                            child: Text(
                              l10n.accountInviteRevokeBtn,
                              style: TextStyle(color: glass.coral),
                            ),
                          ),
                        ),
                      ],
                    ],
                  ),
                )),
        ],
      ),
    );
  }

  Widget _buildAdminPassesSection(VibeGlassTheme glass, VibeStrings l10n) {
    final passes = widget.authService.accessPasses;
    return Container(
      key: const ValueKey('vibe-ios-admin-passes-section'),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: _sectionBg(glass),
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: glass.divider),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Icon(Icons.link_rounded, size: 17, color: glass.brandOrbitStart),
              const SizedBox(width: 7),
              Expanded(
                child: Text(
                  l10n.accountAdminPassesTitle,
                  style: TextStyle(
                    fontSize: 13.5,
                    fontWeight: FontWeight.w700,
                    color: glass.textPrimary,
                  ),
                ),
              ),
              SizedBox(
                height: 44,
                child: TextButton(
                  key: const ValueKey('vibe-ios-admin-toggle-pass-btn'),
                  onPressed: () =>
                      setState(() => _showCreatePass = !_showCreatePass),
                  child: Text(
                    _showCreatePass
                        ? l10n.accountInviteCollapse
                        : l10n.accountAdminPassesCreateToggle,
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
          if (_recentlyIssuedPass != null) ...[
            const SizedBox(height: 8),
            Container(
              key: const ValueKey('vibe-ios-admin-issued-pass-card'),
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: glass.mintSoft,
                borderRadius: BorderRadius.circular(14),
                border: Border.all(color: glass.mint.withAlpha(85)),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(
                    l10n.accountAdminPassIssuedTitle(
                      _recentlyIssuedPass!.pass.displayName,
                    ),
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w700,
                      color: glass.textPrimary,
                    ),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    _recentlyIssuedPass!.formattedCode,
                    style: glass.monoStyle(
                      fontSize: 13.5,
                      fontWeight: FontWeight.w700,
                      color: glass.mint,
                    ),
                  ),
                  const SizedBox(height: 6),
                  Wrap(
                    spacing: 8,
                    runSpacing: 6,
                    children: [
                      VibeGlassDialogButton(
                        key: const ValueKey('vibe-ios-copy-pass-share-btn'),
                        label: l10n.accountAdminPassCopyShareBtn,
                        variant: VibeGlassButtonVariant.primary,
                        minHeight: 40,
                        onPressed: () =>
                            _copyPassShare(_recentlyIssuedPass!, l10n),
                      ),
                      VibeGlassDialogButton(
                        key: const ValueKey('vibe-ios-copy-pass-link-btn'),
                        label: l10n.accountAdminPassCopyLinkBtn,
                        variant: VibeGlassButtonVariant.secondary,
                        minHeight: 40,
                        onPressed: () => _copyPassLink(_recentlyIssuedPass!),
                      ),
                      VibeGlassDialogButton(
                        key: const ValueKey('vibe-ios-copy-pass-code-btn'),
                        label: l10n.accountAdminPassCopyCodeBtn,
                        variant: VibeGlassButtonVariant.secondary,
                        minHeight: 40,
                        onPressed: () => _copyPassCode(_recentlyIssuedPass!),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ],
          if (_showCreatePass) ...[
            const SizedBox(height: 8),
            TextField(
              key: const ValueKey('vibe-ios-admin-pass-name-input'),
              controller: _passNameController,
              decoration: InputDecoration(
                hintText: l10n.accountAdminPassNameHint,
              ),
            ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: [1, 5, 10].map((uses) {
                return ChoiceChip(
                  label: Text(l10n.accountAdminPassDevicesChip(uses)),
                  selected: _passMaxUses == uses,
                  onSelected: (_) => setState(() => _passMaxUses = uses),
                );
              }).toList(),
            ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: [7, 14, 30].map((days) {
                return ChoiceChip(
                  label: Text(l10n.accountInviteDaysChip(days)),
                  selected: _passExpiresDays == days,
                  onSelected: (_) => setState(() => _passExpiresDays = days),
                );
              }).toList(),
            ),
            const SizedBox(height: 8),
            TextField(
              key: const ValueKey('vibe-ios-admin-pass-note-input'),
              controller: _passNoteController,
              decoration: InputDecoration(
                hintText: l10n.accountAdminPassNoteHint,
              ),
            ),
            const SizedBox(height: 10),
            VibeGlassDialogButton(
              key: const ValueKey('vibe-ios-admin-create-pass-submit'),
              label: l10n.accountAdminPassGenerateBtn,
              minHeight: 44,
              onPressed: _busy ? null : _createAccessPass,
            ),
            const SizedBox(height: 10),
          ],
          if (passes.isEmpty)
            Text(
              l10n.accountAdminPassEmptyHint,
              style: TextStyle(fontSize: 12, color: glass.textMuted),
            )
          else
            ...passes.map((item) => Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: Row(
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              item.displayName,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 13.5,
                                fontWeight: FontWeight.w600,
                                color: glass.textPrimary,
                              ),
                            ),
                            Text(
                              l10n.accountAdminPassUsageSummary(
                                item.usedCount,
                                item.maxUses,
                                item.boundDevicesCount,
                              ),
                              style: TextStyle(
                                fontSize: 11.5,
                                color: glass.textSecondary,
                              ),
                            ),
                          ],
                        ),
                      ),
                      if (item.isActive)
                        SizedBox(
                          height: 44,
                          child: TextButton(
                            key: ValueKey('vibe-ios-revoke-pass-${item.id}'),
                            onPressed: _busy
                                ? null
                                : () =>
                                    _revokePass(item, revokeSessions: true),
                            child: Text(
                              l10n.accountAdminPassRevokeAllBtn,
                              style: TextStyle(
                                fontSize: 12,
                                color: glass.coral,
                              ),
                            ),
                          ),
                        ),
                    ],
                  ),
                )),
        ],
      ),
    );
  }
}
