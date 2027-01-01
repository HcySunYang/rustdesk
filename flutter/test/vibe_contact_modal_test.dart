import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_hbb/common/vibe_auth_service.dart';
import 'package:flutter_hbb/common/vibe_control_center_state.dart';
import 'package:flutter_hbb/common/vibe_glass/vibe_glass_theme.dart';
import 'package:flutter_hbb/desktop/pages/vibe_home_workbench.dart';
import 'package:flutter_hbb/desktop/widgets/vibe_auth_modal.dart';
import 'package:flutter_hbb/desktop/widgets/vibe_contact_modal.dart';
import 'package:flutter_hbb/desktop/widgets/vibe_local_settings_panel.dart';
import 'package:flutter_hbb/models/state_model.dart';
import 'package:flutter_test/flutter_test.dart';

class _StubPersistence implements VibeAuthPersistence {
  @override
  Future<void> clearSession() async {}
  @override
  String getAccessToken() => '';
  @override
  Future<String> getDeviceId() async => '482910336';
  @override
  Future<Map<String, dynamic>> getDeviceInfo() async => const {};
  @override
  Future<String> getDeviceUuid() async => 'uuid-contact-test';
  @override
  VibeUserProfile? getLocalUser() => null;
  @override
  Future<void> saveSession({
    required String accessToken,
    required VibeUserProfile user,
  }) async {}
  @override
  Future<void> saveUser(VibeUserProfile user) async {}
  @override
  Future<void> syncOtherModels() async {}
}

class _StubAuthClient implements VibeAuthClient {
  _StubAuthClient({this.registrationMode = 'invite'});

  final String registrationMode;

  @override
  Future<VibeAuthConfig> getAuthConfig() async => VibeAuthConfig(
        smsEnabled: true,
        registrationMode: registrationMode,
        inviteRequiredForSignup: registrationMode == 'invite',
        codeLength: 6,
        cooldownSeconds: 60,
      );

  @override
  Future<VibeCaptchaChallenge> createCaptcha() async =>
      const VibeCaptchaChallenge(
        challengeId: 'cap_contact_test',
        targetRatio: 0.5,
        expiresIn: 120,
      );

  @override
  Future<VibeSmsSendResult> sendSms({
    required String phone,
    required String scene,
    required String deviceUuid,
    String? inviteCode,
    VibeCaptchaSubmission? captcha,
  }) async {
    throw const VibeAuthException(
      statusCode: 403,
      errorCode: 'INVITE_REQUIRED',
      message: '受邀内测中，请先填写邀请码',
    );
  }

  @override
  Future<VibeLoginResult> smsLogin({
    required String phone,
    required String code,
    String? inviteCode,
    required String deviceId,
    required String deviceUuid,
    required Map<String, dynamic> deviceInfo,
  }) async {
    throw UnimplementedError();
  }

  @override
  Future<void> bindCurrentDevice({String? alias}) async {}

  @override
  Future<VibeUserProfile> changePhone({
    required String rebindTicket,
    required String newPhone,
    required String code,
    bool revokeOthers = false,
  }) =>
      throw UnimplementedError();

  @override
  Future<VibeInviteItem> createInvite({
    required int maxUses,
    required String note,
    required int expiresInDays,
  }) =>
      throw UnimplementedError();

  @override
  Future<void> deleteAccount({required String code}) async {}

  @override
  Future<VibeMeResponse> getMe() => throw UnimplementedError();

  @override
  Future<VibeAccountDevicesResponse> getMyDevices() =>
      throw UnimplementedError();

  @override
  Future<List<VibeInviteItem>> listInvites() async => const [];

  @override
  Future<void> logout({
    required String deviceId,
    required String deviceUuid,
  }) async {}

  @override
  Future<void> removeDevice(String deviceId) async {}

  @override
  Future<VibeInviteItem?> revokeInvite(String code) async => null;

  @override
  Future<void> revokeOtherSessions() async {}

  @override
  Future<VibeMeResponse> updateMe({
    String? displayName,
    bool? allowPasswordless,
    bool? onboardingDone,
    String? deviceAlias,
  }) =>
      throw UnimplementedError();

  @override
  Future<VibeLoginResult> passLogin({
    required String code,
    required String deviceId,
    required String deviceUuid,
    required Map<String, dynamic> deviceInfo,
  }) =>
      throw UnimplementedError();

  @override
  Future<List<VibeAccessPassItem>> listAccessPasses() async => const [];

  @override
  Future<VibeIssuedAccessPass> createAccessPass({
    required String displayName,
    required int maxUses,
    required int expiresInDays,
    String note = '',
    int? maxDevices,
  }) =>
      throw UnimplementedError();

  @override
  Future<VibeIssuedAccessPass> reissueAccessPass({
    required String passId,
    int? maxUses,
    int? expiresInDays,
    String? note,
    bool revokePrevious = true,
    bool reactivateUser = false,
  }) =>
      throw UnimplementedError();

  @override
  Future<int> revokeAccessPass(
    String passId, {
    bool revokeSessions = false,
  }) async =>
      0;

  @override
  Future<String> verifyOldPhone(String code) async => 'ticket';
}

void main() {
  Widget wrap(Widget child, {Brightness brightness = Brightness.light}) {
    return MaterialApp(
      theme: ThemeData(brightness: brightness, useMaterial3: true),
      home: Scaffold(body: Center(child: child)),
    );
  }

  group('VibeContactModal', () {
    testWidgets('renders general & invite contexts and saves real QR bytes',
        (tester) async {
      Uint8List? savedBytes;
      String? savedFilename;
      String? notice;

      await tester.pumpWidget(
        wrap(
          VibeContactModal(
            contextMode: VibeContactContext.general,
            onSaveQrBytes: (bytes, name) async {
              savedBytes = bytes;
              savedFilename = name;
              return '/tmp/$name';
            },
            onNotice: (msg) => notice = msg,
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('联系我们'), findsOneWidget);
      expect(find.text('我知道了'), findsOneWidget);
      expect(find.byKey(VibeContactModal.qrImageKey), findsOneWidget);

      await tester.tap(find.byKey(VibeContactModal.saveButtonKey));
      await tester.pumpAndSettle();

      expect(savedFilename, kVibeContactQrDefaultFileName);
      expect(savedBytes, isNotNull);
      expect(savedBytes!.length, greaterThan(1000));
      expect(notice, contains('二维码已保存'));
      final okFeedback = tester.widget<Text>(
        find.byKey(VibeContactModal.inlineFeedbackKey),
      );
      expect(okFeedback.style?.color, VibeGlassTheme.light.mint);

      // Dark mode + invite context
      await tester.pumpWidget(
        wrap(
          const VibeContactModal(contextMode: VibeContactContext.invite),
          brightness: Brightness.dark,
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('获取邀请码'), findsOneWidget);
      expect(find.text('返回填写邀请码'), findsOneWidget);
    });

    testWidgets('renders error feedback in coral color when saving fails',
        (tester) async {
      String? notice;

      await tester.pumpWidget(
        wrap(
          VibeContactModal(
            onSaveQrBytes: (_, __) async =>
                throw const FileSystemException('Read-only volume'),
            onNotice: (msg) => notice = msg,
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(VibeContactModal.saveButtonKey));
      await tester.pumpAndSettle();

      expect(notice, contains('保存失败'));
      final errFeedback = tester.widget<Text>(
        find.byKey(VibeContactModal.inlineFeedbackKey),
      );
      expect(errFeedback.data, contains('保存失败'));
      expect(errFeedback.style?.color, VibeGlassTheme.light.coral);
    });
  });

  group('Contact Us entry points', () {
    testWidgets('sidebar entry in VibeHomeWorkbenchView triggers callback',
        (tester) async {
      tester.view.physicalSize = const Size(1280, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      var contactOpened = 0;

      await tester.pumpWidget(
        wrap(
          VibeHomeWorkbenchView(
            devices: const [],
            serverTime: 0,
            isLoading: false,
            isRefreshing: false,
            myId: '482910336',
            gatewayHost: 'vr.example.test',
            svcStatus: SvcStatus.ready,
            svcStopped: false,
            wssEnabled: true,
            isLoggedIn: true,
            userName: 'Tester',
            apiServerConfigured: true,
            hasWhitelist: true,
            hasPermanentPassword: false,
            permissions: const VibePermissionSnapshot(
              screenRecording: true,
              accessibility: true,
              inputMonitoring: true,
            ),
            activeNav: VibeHomeNavTab.devices,
            themeMode: ThemeMode.light,
            onSelectNav: (_) {},
            onToggleService: (_) {},
            onRefreshDevices: () {},
            onConnect: (_, __) {},
            onCopyMyId: () {},
            onLogin: () {},
            onLogout: () {},
            onOpenContact: () => contactOpened++,
            onRequestPermission: (_) {},
            onCycleThemeMode: () {},
            settingsBuilder: (_) => const SizedBox.shrink(),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Open S03b top-bar refractive menu and tap "联系与反馈"
      await tester.tap(find.byIcon(Icons.more_horiz_rounded));
      await tester.pumpAndSettle();
      final contactMenuItem = find.text('联系与反馈');
      expect(contactMenuItem, findsOneWidget);
      await tester.tap(contactMenuItem);
      await tester.pumpAndSettle();
      expect(contactOpened, 1);
    });

    testWidgets(
        'VibeAuthModal opens invite contact from phone entry and invite gate',
        (tester) async {
      tester.view.physicalSize = const Size(1200, 860);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final service = VibeAuthService(
        client: _StubAuthClient(registrationMode: 'invite'),
        persistence: _StubPersistence(),
      );
      var inviteContactTaps = 0;

      await tester.pumpWidget(
        wrap(
          VibeAuthModal(
            authService: service,
            onOpenContactForInvite: () => inviteContactTaps++,
          ),
        ),
      );
      await tester.pumpAndSettle();

      final phoneLink =
          find.byKey(const ValueKey('vibe-auth-phone-get-invite-link'));
      expect(phoneLink, findsOneWidget);
      await tester.tap(phoneLink);
      await tester.pump();
      expect(inviteContactTaps, 1);

      // Advance to invite gate step
      await tester.enterText(
        find.byKey(const ValueKey('vibe-auth-phone-input')),
        '13800138000',
      );
      await tester.tap(find.byKey(const ValueKey('vibe-auth-agree-checkbox')));
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('vibe-auth-send-code-btn')));
      await tester.pumpAndSettle();

      final inviteBtn =
          find.byKey(const ValueKey('vibe-auth-invite-get-code-btn'));
      expect(inviteBtn, findsOneWidget);
      await tester.tap(inviteBtn);
      await tester.pump();
      expect(inviteContactTaps, 2);
    });

    testWidgets('VibeLocalSettingsView bottom contact card triggers callback',
        (tester) async {
      tester.view.physicalSize = const Size(1000, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      var contactOpened = 0;

      await tester.pumpWidget(
        wrap(
          VibeLocalSettingsView(
            snapshot: const VibeLocalSettingsSnapshot(
              allowIncoming: true,
              privacyAutoMute: true,
              defaultPrivacyMode: false,
              defaultLockAfterSessionEnd: true,
              keepAwakeWhenIdle: false,
              gatewayHost: 'vr.example.test',
              wssEnabled: true,
              svcStatus: SvcStatus.ready,
              appVersion: '1.5.12',
            ),
            permissions: const VibePermissionSnapshot(
              screenRecording: true,
              accessibility: true,
              inputMonitoring: true,
            ),
            hotkeyConfig: VibeHotkeyConfig.defaults,
            onToggleAllowIncoming: (_) {},
            onTogglePrivacyAutoMute: (_) {},
            onToggleDefaultPrivacyMode: (_) {},
            onToggleDefaultLockAfterEnd: (_) {},
            onToggleKeepAwakeWhenIdle: (_) {},
            onOpenHotkeyEditor: () {},
            onRequestPermission: (_) {},
            onOpenContact: () => contactOpened++,
          ),
        ),
      );
      await tester.pumpAndSettle();

      final btn = find.byKey(VibeLocalSettingsView.contactButtonKey);
      await tester.scrollUntilVisible(btn, 200);
      expect(btn, findsOneWidget);
      await tester.tap(btn);
      await tester.pump();
      expect(contactOpened, 1);
    });
  });
}
