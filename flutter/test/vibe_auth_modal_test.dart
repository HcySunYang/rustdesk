import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_hbb/common.dart';
import 'package:flutter_hbb/common/vibe_auth_service.dart';
import 'package:flutter_hbb/desktop/widgets/vibe_auth_modal.dart';
import 'package:flutter_test/flutter_test.dart';

class _MemoryPersistence implements VibeAuthPersistence {
  String token = '';
  VibeUserProfile? user;

  @override
  Future<void> clearSession() async {
    token = '';
    user = null;
  }

  @override
  String getAccessToken() => token;

  @override
  Future<String> getDeviceId() async => '128490317';

  @override
  Future<Map<String, dynamic>> getDeviceInfo() async => {
        'os': 'macOS 15.3',
        'type': 'desktop',
        'name': 'Test-MacBook-Pro',
      };

  @override
  Future<String> getDeviceUuid() async => 'test-uuid-001';

  @override
  VibeUserProfile? getLocalUser() => user;

  @override
  Future<void> saveSession({
    required String accessToken,
    required VibeUserProfile user,
  }) async {
    token = accessToken;
    this.user = user;
  }

  @override
  Future<void> saveUser(VibeUserProfile user) async {
    this.user = user;
  }

  @override
  Future<void> syncOtherModels() async {}
}

class _FakeAuthClient implements VibeAuthClient {
  VibeAuthConfig config = const VibeAuthConfig(
    smsEnabled: true,
    registrationMode: 'invite',
    inviteRequiredForSignup: true,
    codeLength: 6,
    cooldownSeconds: 60,
    termsUrl: 'https://example.test/legal/terms',
    privacyUrl: 'https://example.test/legal/privacy',
  );

  Future<VibeSmsSendResult> Function({
    required String phone,
    required String scene,
    required String deviceUuid,
    String? inviteCode,
    VibeCaptchaSubmission? captcha,
  })? onSendSms;

  Future<VibeLoginResult> Function({
    required String phone,
    required String code,
    String? inviteCode,
  })? onSmsLogin;

  VibeCaptchaChallenge captchaToReturn = const VibeCaptchaChallenge(
    challengeId: 'cap_test_1',
    targetRatio: 0.72,
    expiresIn: 120,
  );

  Map<String, dynamic>? lastUpdateMePayload;
  VibeCaptchaSubmission? lastCaptchaSubmission;
  String? lastInviteSubmitted;

  @override
  Future<VibeAuthConfig> getAuthConfig() async => config;

  @override
  Future<VibeCaptchaChallenge> createCaptcha() async => captchaToReturn;

  @override
  Future<VibeSmsSendResult> sendSms({
    required String phone,
    required String scene,
    required String deviceUuid,
    String? inviteCode,
    VibeCaptchaSubmission? captcha,
  }) async {
    lastInviteSubmitted = inviteCode;
    lastCaptchaSubmission = captcha;
    if (onSendSms != null) {
      return onSendSms!(
        phone: phone,
        scene: scene,
        deviceUuid: deviceUuid,
        inviteCode: inviteCode,
        captcha: captcha,
      );
    }
    return VibeSmsSendResult(
      ok: true,
      maskedPhone: maskChinaPhone(phone),
      cooldownSeconds: 60,
      validSeconds: 300,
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
    if (onSmsLogin != null) {
      return onSmsLogin!(phone: phone, code: code, inviteCode: inviteCode);
    }
    return VibeLoginResult(
      accessToken: 'tok_demo_123',
      isNewUser: false,
      deviceBound: true,
      deviceQuotaExceeded: false,
      user: VibeUserProfile(
        uid: 'u_001',
        name: 'u_demo',
        displayName: 'Chunyang',
        maskedPhone: maskChinaPhone(phone),
        onboardingDone: true,
      ),
    );
  }

  @override
  Future<VibeMeResponse> updateMe({
    String? displayName,
    bool? allowPasswordless,
    bool? onboardingDone,
    String? deviceAlias,
  }) async {
    lastUpdateMePayload = {
      if (displayName != null) 'display_name': displayName,
      if (allowPasswordless != null) 'allow_passwordless': allowPasswordless,
      if (onboardingDone != null) 'onboarding_done': onboardingDone,
      if (deviceAlias != null) 'device_alias': deviceAlias,
    };
    return VibeMeResponse(
      user: VibeUserProfile(
        uid: 'u_001',
        name: 'u_demo',
        displayName: displayName ?? 'Chunyang',
        maskedPhone: '138****8000',
        onboardingDone: onboardingDone ?? true,
        allowPasswordless: allowPasswordless ?? true,
      ),
      currentDeviceId: '128490317',
    );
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

Future<void> _pumpModal(
  WidgetTester tester, {
  required VibeAuthService service,
  required ThemeData theme,
  String? defaultDeviceName,
  void Function(bool?)? onResult,
  ValueChanged<String>? onNotice,
}) async {
  tester.view.physicalSize = const Size(1120, 720);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(() {
    tester.view.resetPhysicalSize();
    tester.view.resetDevicePixelRatio();
  });

  await tester.pumpWidget(
    MaterialApp(
      theme: theme,
      home: Scaffold(
        body: Builder(
          builder: (context) => Center(
            child: ElevatedButton(
              key: const ValueKey('open-auth'),
              onPressed: () async {
                final res = await showVibeAuthModal(
                  context,
                  authService: service,
                  defaultDeviceName: defaultDeviceName ?? 'Office-MBP',
                  onNotice: onNotice,
                );
                onResult?.call(res);
              },
              child: const Text('OPEN'),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.tap(find.byKey(const ValueKey('open-auth')));
  await tester.pumpAndSettle();
}

void main() {
  group('Formatting & Validation helpers', () {
    test('formats China phone 3-4-4, validates, and normalizes invite codes',
        () {
      expect(formatChinaPhone('13800138000'), '138 0013 8000');
      expect(formatChinaPhone('+86 13800138000'), '138 0013 8000');
      expect(isValidChinaPhone('138 0013 8000'), isTrue);
      expect(isValidChinaPhone('12800138000'), isFalse);
      expect(isValidChinaPhone('1380013800'), isFalse);
      expect(maskChinaPhone('13800138000'), '138****8000');

      expect(normalizeInviteCode('vr26-k8m9'), 'VR26K8M9');
      expect(formatInviteCode('vr26k8m9'), 'VR26-K8M9');

      expect(computeAvatarInitials('张三'), '张');
      expect(computeAvatarInitials('Chun Yang'), 'CY');
      expect(computeAvatarInitials('ChunYang'), 'CY');
      expect(computeAvatarInitials('Chunyang'), 'CH');
    });

    test('sanitizeApiBaseUrl enforces HTTPS in release mode and trims slashes',
        () {
      expect(
        sanitizeApiBaseUrl('http://127.0.0.1:8080/', isDebugMode: false),
        '',
      );
      expect(
        sanitizeApiBaseUrl('http://127.0.0.1:8080///', isDebugMode: true),
        'http://127.0.0.1:8080',
      );
      expect(
        sanitizeApiBaseUrl('  https://vr.example.test:9443///  ',
            isDebugMode: false),
        'https://vr.example.test:9443',
      );
      expect(
        sanitizeApiBaseUrl('  HTTPS://vr.example.test/  ', isDebugMode: false),
        'HTTPS://vr.example.test',
      );
      expect(
        sanitizeApiBaseUrl('https://vr.example.test/', isDebugMode: true),
        'https://vr.example.test',
      );
      expect(sanitizeApiBaseUrl('   ', isDebugMode: false), '');
      expect(sanitizeApiBaseUrl('ftp://vr.example.test', isDebugMode: false),
          '');
    });

    test(
        'VibeAuthException.friendlyMessage maps INVALID_OTP, OTP_LOCKED, and INVALID_REBIND_TICKET explicitly',
        () {
      expect(
        const VibeAuthException(
          statusCode: 400,
          errorCode: 'INVALID_OTP',
          message: 'invalid otp',
        ).friendlyMessage,
        '验证码不正确或已过期，请检查短信内容后重新输入',
      );
      expect(
        const VibeAuthException(
          statusCode: 429,
          errorCode: 'OTP_LOCKED',
          message: 'otp locked',
        ).friendlyMessage,
        '验证码错误次数过多，请 15 分钟后再试',
      );
      expect(
        const VibeAuthException(
          statusCode: 429,
          errorCode: 'CODE_LOCKED',
          message: 'code locked',
        ).friendlyMessage,
        '验证码错误次数过多，请 15 分钟后再试',
      );
      expect(
        const VibeAuthException(
          statusCode: 429,
          errorCode: 'SMS_PHONE_HOURLY_LIMIT',
          message: 'hourly',
          retryAfter: 3600,
        ).friendlyMessage,
        '当前手机号获取验证码过于频繁，请稍后再试',
      );
      for (final dailyCode in const [
        'SMS_PHONE_DAILY_LIMIT',
        'SMS_IP_DAILY_LIMIT',
        'SMS_DEVICE_DAILY_LIMIT',
      ]) {
        expect(
          VibeAuthException(
            statusCode: 429,
            errorCode: dailyCode,
            message: 'daily',
            retryAfter: 43200,
          ).friendlyMessage,
          '今日获取验证码次数已达上限，请明日再试',
        );
      }
      expect(
        const VibeAuthException(
          statusCode: 429,
          errorCode: 'UNKNOWN_429',
          message: 'too many',
          retryAfter: 3600,
        ).friendlyMessage,
        '操作过于频繁，请稍后再试',
      );
      expect(
        const VibeAuthException(
          statusCode: 429,
          errorCode: 'UNKNOWN_429',
          message: 'too many',
          retryAfter: 45,
        ).friendlyMessage,
        '操作过于频繁，请 45s 后再试',
      );
    });

    test(
        'parseCachedUserProfile prefers vibe_user_profile over stripped legacy user_info',
        () {
      const fullAdmin = VibeUserProfile(
        uid: 'vr_u_admin',
        name: 'u_admin',
        displayName: '站长',
        maskedPhone: '138****8000',
        role: 'admin',
        isAdmin: true,
        maxDevices: 32,
        boundDevicesCount: 2,
        allowPasswordless: true,
        onboardingDone: true,
      );
      final strippedLegacy = <String, dynamic>{
        'name': 'u_admin',
        'display_name': '站长',
        'avatar': '',
        'status': 1,
      };

      final restored = parseCachedUserProfile(
        vibeProfileJson: jsonEncode(fullAdmin.toJson()),
        legacyUserInfo: strippedLegacy,
      );
      expect(restored, isNotNull);
      expect(restored!.hasAdminRole, isTrue);
      expect(restored.maskedPhone, '138****8000');
      expect(restored.maxDevices, 32);

      // Falls back to legacy user_info when vibe_user_profile is empty.
      final fallback = parseCachedUserProfile(
        vibeProfileJson: '',
        legacyUserInfo: strippedLegacy,
      );
      expect(fallback, isNotNull);
      expect(fallback!.name, 'u_admin');
      expect(fallback.displayName, '站长');
      expect(
        const VibeAuthException(
          statusCode: 400,
          errorCode: 'INVALID_REBIND_TICKET',
          message: 'invalid ticket',
        ).friendlyMessage,
        '原手机号验证已过期，请返回重新验证',
      );
    });
  });

  group('VibeAuthModal', () {
    testWidgets(
        'enforces phone 3-4-4 formatting, agreement checkbox gate, and dynamic invite vs open footer copy',
        (tester) async {
      final client = _FakeAuthClient();
      final persistence = _MemoryPersistence();
      final service = VibeAuthService(client: client, persistence: persistence);

      await _pumpModal(tester, service: service, theme: MyTheme.lightTheme);

      expect(find.text('登录 VibeRemote'), findsOneWidget);
      expect(find.text('当前仅对受邀用户开放注册 · 新用户需填写邀请码'), findsOneWidget);

      await tester.enterText(
          find.byKey(const ValueKey('vibe-auth-phone-input')), '13800138000');
      await tester.pump();
      final tf = tester.widget<TextField>(
          find.byKey(const ValueKey('vibe-auth-phone-input')));
      expect(tf.controller!.text, '138 0013 8000');

      // Clicking send without checking agreement blocks with gentle message.
      await tester.tap(find.byKey(const ValueKey('vibe-auth-send-code-btn')));
      await tester.pump();
      expect(find.text('请先阅读并同意《用户协议》和《隐私政策》'), findsOneWidget);

      // Re-open in open registration mode and verify dynamic footer copy.
      await tester.tap(find.byKey(const ValueKey('vibe-auth-skip-button')));
      await tester.pumpAndSettle();

      client.config = const VibeAuthConfig(
        smsEnabled: true,
        registrationMode: 'open',
        inviteRequiredForSignup: false,
      );
      await tester.tap(find.byKey(const ValueKey('open-auth')));
      await tester.pumpAndSettle();
      expect(find.text('未注册的手机号验证后将自动创建账号'), findsOneWidget);
    });

    testWidgets(
        'handles INVITE_REQUIRED -> invite step -> SMS send -> 60s countdown -> 6-box paste auto-submit & onboarding',
        (tester) async {
      final client = _FakeAuthClient();
      client.onSendSms = ({
        required phone,
        required scene,
        required deviceUuid,
        inviteCode,
        captcha,
      }) async {
        if (inviteCode == null || inviteCode.isEmpty) {
          throw const VibeAuthException(
            statusCode: 403,
            errorCode: 'INVITE_REQUIRED',
            message: 'Invite required',
          );
        }
        return VibeSmsSendResult(
          ok: true,
          maskedPhone: maskChinaPhone(phone),
          cooldownSeconds: 60,
          validSeconds: 300,
        );
      };
      String? loginCodeSubmitted;
      String? loginInviteSubmitted;
      client.onSmsLogin = ({
        required phone,
        required code,
        inviteCode,
      }) async {
        loginCodeSubmitted = code;
        loginInviteSubmitted = inviteCode;
        return VibeLoginResult(
          accessToken: 'tok_new_user',
          isNewUser: true,
          deviceBound: true,
          deviceQuotaExceeded: false,
          user: VibeUserProfile(
            uid: 'u_new',
            name: 'u_new',
            displayName: 'Vibe_8000',
            maskedPhone: '138****8000',
            onboardingDone: false,
          ),
        );
      };

      bool? modalResult;
      final persistence = _MemoryPersistence();
      final service = VibeAuthService(client: client, persistence: persistence);

      await _pumpModal(
        tester,
        service: service,
        theme: MyTheme.darkTheme,
        defaultDeviceName: 'Studio-M3',
        onResult: (r) => modalResult = r,
      );

      await tester.enterText(
          find.byKey(const ValueKey('vibe-auth-phone-input')), '13800138000');
      await tester.tap(find.byKey(const ValueKey('vibe-auth-agree-checkbox')));
      await tester.tap(find.byKey(const ValueKey('vibe-auth-send-code-btn')));
      await tester.pumpAndSettle();

      // Switched inline to Invite Code Gate (U02 · 01).
      expect(find.text('输入邀请码'), findsOneWidget);
      expect(find.text('注册手机号：+86 138****8000'), findsOneWidget);

      await tester.enterText(
          find.byKey(const ValueKey('vibe-auth-invite-input')), 'vr26k8m9');
      await tester.pump();
      final inviteField = tester.widget<TextField>(
          find.byKey(const ValueKey('vibe-auth-invite-input')));
      expect(inviteField.controller!.text, 'VR26-K8M9');

      await tester.tap(find.byKey(const ValueKey('vibe-auth-invite-submit')));
      await tester.pumpAndSettle();

      // Entered 6-box OTP step (U02 · 02) with active countdown.
      expect(find.text('输入短信验证码'), findsOneWidget);
      expect(find.text('60s 后重新获取'), findsOneWidget);
      expect(client.lastInviteSubmitted, 'VR26K8M9');

      // Paste full 6-digit code into first box -> auto-fills & auto-submits!
      await tester.enterText(
          find.byKey(const ValueKey('vibe-otp-box-0')), '482910');
      await tester.pumpAndSettle();

      expect(loginCodeSubmitted, '482910');
      expect(loginInviteSubmitted, 'VR26K8M9');

      // Entered New User Onboarding step (U02 · 04).
      expect(find.text('欢迎使用 VibeRemote'), findsOneWidget);
      await tester.enterText(
          find.byKey(const ValueKey('vibe-onboarding-nickname')), '星港开发者');
      await tester.enterText(
          find.byKey(const ValueKey('vibe-onboarding-device-name')),
          '公司 MacBook Pro');
      await tester.tap(find.byKey(const ValueKey('vibe-onboarding-submit')));
      await tester.pumpAndSettle();

      expect(modalResult, isTrue);
      expect(persistence.token, 'tok_new_user');
      expect(client.lastUpdateMePayload, {
        'display_name': '星港开发者',
        'onboarding_done': true,
        'device_alias': '公司 MacBook Pro',
      });
    });

    testWidgets(
        'supports single-digit OTP typing, backspace navigation, wrong-code error banner, and 428 slider captcha drag retry',
        (tester) async {
      final client = _FakeAuthClient();
      var sendCount = 0;
      client.onSendSms = ({
        required phone,
        required scene,
        required deviceUuid,
        inviteCode,
        captcha,
      }) async {
        sendCount += 1;
        if (sendCount == 1) {
          return VibeSmsSendResult(
            ok: true,
            maskedPhone: '138****8000',
            cooldownSeconds: 1,
            validSeconds: 300,
          );
        }
        if (captcha == null || (captcha.ratio - 0.72).abs() > 0.05) {
          throw const VibeAuthException(
            statusCode: 428,
            errorCode: 'CAPTCHA_REQUIRED',
            message: 'Captcha required',
          );
        }
        return VibeSmsSendResult(
          ok: true,
          maskedPhone: '138****8000',
          cooldownSeconds: 60,
          validSeconds: 300,
        );
      };
      client.onSmsLogin = ({
        required phone,
        required code,
        inviteCode,
      }) async {
        throw const VibeAuthException(
          statusCode: 400,
          errorCode: 'INVALID_CODE',
          message: 'bad code',
        );
      };

      final persistence = _MemoryPersistence();
      final service = VibeAuthService(client: client, persistence: persistence);
      await _pumpModal(tester, service: service, theme: MyTheme.lightTheme);

      await tester.enterText(
          find.byKey(const ValueKey('vibe-auth-phone-input')), '13800138000');
      await tester.tap(find.byKey(const ValueKey('vibe-auth-agree-checkbox')));
      await tester.tap(find.byKey(const ValueKey('vibe-auth-send-code-btn')));
      await tester.pumpAndSettle();

      // Type digit 0, then type digit 1, then backspace from empty box 2 -> clears box 1.
      await tester.enterText(find.byKey(const ValueKey('vibe-otp-box-0')), '1');
      await tester.enterText(find.byKey(const ValueKey('vibe-otp-box-1')), '2');
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.backspace);
      await tester.pump();
      final box1 = tester.widget<TextField>(
          find.byKey(const ValueKey('vibe-otp-box-1')));
      expect(box1.controller!.text, isEmpty);

      // Submit invalid 6 digits -> friendly error banner appears.
      await tester.enterText(
          find.byKey(const ValueKey('vibe-otp-box-0')), '000000');
      await tester.pumpAndSettle();
      expect(find.text('验证码不正确，请检查短信内容后重新输入'), findsOneWidget);

      // Wait for 1s cooldown to expire and click resend -> triggers 428 slider captcha!
      await tester.pump(const Duration(seconds: 2));
      expect(find.text('重新获取验证码'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('vibe-auth-resend-button')));
      await tester.pumpAndSettle();

      expect(find.byKey(const ValueKey('vibe-captcha-card')), findsOneWidget);
      expect(find.text('拖动滑块对齐目标框'), findsOneWidget);

      // Misaligned drag all the way to the right -> backend rejects with 428,
      // card refreshes and displays explicit misalignment guidance (P1-1).
      await tester.drag(
        find.byKey(const ValueKey('vibe-captcha-slider-thumb')),
        const Offset(300, 0),
      );
      await tester.pumpAndSettle();
      expect(find.text('未对齐目标框或拖动过快，请重新拖动'), findsOneWidget);
      expect(find.byKey(const ValueKey('vibe-captcha-card')), findsOneWidget);

      // Aligned drag directly onto the target slot -> passes ±0.05 tolerance!
      final thumbCenter =
          tester.getCenter(find.byKey(const ValueKey('vibe-captcha-slider-thumb')));
      final targetCenter =
          tester.getCenter(find.byKey(const ValueKey('vibe-captcha-target-slot')));
      await tester.drag(
        find.byKey(const ValueKey('vibe-captcha-slider-thumb')),
        Offset(targetCenter.dx - thumbCenter.dx, 0),
      );
      await tester.pumpAndSettle();

      expect(client.lastCaptchaSubmission, isNotNull);
      expect(client.lastCaptchaSubmission!.challengeId, 'cap_test_1');
      expect((client.lastCaptchaSubmission!.ratio - 0.72).abs(), lessThanOrEqualTo(0.05));
      expect(client.lastCaptchaSubmission!.ratio, greaterThan(0.5));
      expect(find.byKey(const ValueKey('vibe-captcha-card')), findsNothing);
    });

    testWidgets(
        'clears stale OTP boxes on resend, edits single filled box without corrupting neighbors, and pastes 6 digits into filled box',
        (tester) async {
      final client = _FakeAuthClient();
      var sendCount = 0;
      client.onSendSms = ({
        required phone,
        required scene,
        required deviceUuid,
        inviteCode,
        captcha,
      }) async {
        sendCount += 1;
        return VibeSmsSendResult(
          ok: true,
          maskedPhone: '138****8000',
          cooldownSeconds: sendCount == 1 ? 1 : 60,
          validSeconds: 300,
        );
      };

      String? submittedCode;
      client.onSmsLogin = ({
        required phone,
        required code,
        inviteCode,
      }) async {
        submittedCode = code;
        return VibeLoginResult(
          accessToken: 'tok_otp_ok',
          isNewUser: false,
          deviceBound: true,
          deviceQuotaExceeded: false,
          user: const VibeUserProfile(
            uid: 'u_otp',
            name: 'u_otp',
            displayName: 'OTPUser',
            maskedPhone: '138****8000',
            onboardingDone: true,
          ),
        );
      };

      final persistence = _MemoryPersistence();
      final service = VibeAuthService(client: client, persistence: persistence);
      await _pumpModal(tester, service: service, theme: MyTheme.lightTheme);

      await tester.enterText(
          find.byKey(const ValueKey('vibe-auth-phone-input')), '13800138000');
      await tester.tap(find.byKey(const ValueKey('vibe-auth-agree-checkbox')));
      await tester.tap(find.byKey(const ValueKey('vibe-auth-send-code-btn')));
      await tester.pumpAndSettle();

      // Enter 5 digits across boxes 0..4.
      for (var i = 0; i < 5; i++) {
        await tester.enterText(
          find.byKey(ValueKey('vibe-otp-box-$i')),
          '${i + 1}',
        );
      }
      await tester.pump();
      expect(submittedCode, isNull);

      // 1) Edit already-filled box 1 ('2') by appending '9' -> raw '29'.
      // Must replace ONLY box 1 with '9' without corrupting box 2 ('3').
      await tester.enterText(
          find.byKey(const ValueKey('vibe-otp-box-1')), '29');
      await tester.pump();

      String boxText(int idx) => tester
          .widget<TextField>(find.byKey(ValueKey('vibe-otp-box-$idx')))
          .controller!
          .text;

      expect(boxText(0), '1');
      expect(boxText(1), '9');
      expect(boxText(2), '3');
      expect(boxText(3), '4');
      expect(boxText(4), '5');
      expect(boxText(5), '');
      expect(submittedCode, isNull);

      // 2) Wait for 1s cooldown and resend SMS -> stale digits must be cleared.
      await tester.pump(const Duration(seconds: 2));
      await tester.tap(find.byKey(const ValueKey('vibe-auth-resend-button')));
      await tester.pumpAndSettle();

      for (var i = 0; i < 6; i++) {
        expect(boxText(i), isEmpty);
      }

      // 3) Fill box 0 with '1', then paste '654321' into already-filled box 0
      // (simulating caret-at-end paste resulting in raw '1654321').
      await tester.enterText(find.byKey(const ValueKey('vibe-otp-box-0')), '1');
      await tester.pump();
      await tester.enterText(
          find.byKey(const ValueKey('vibe-otp-box-0')), '1654321');
      await tester.pumpAndSettle();

      expect(submittedCode, '654321');
    });

    testWidgets(
        'clears and resets VibeSliderCaptchaCard cleanly when sendSms fails with non-428 error after drag',
        (tester) async {
      final client = _FakeAuthClient();
      var attempts = 0;
      client.onSendSms = ({
        required phone,
        required scene,
        required deviceUuid,
        inviteCode,
        captcha,
      }) async {
        attempts += 1;
        if (attempts == 1) {
          throw const VibeAuthException(
            statusCode: 428,
            errorCode: 'CAPTCHA_REQUIRED',
            message: 'captcha required',
          );
        }
        throw const VibeAuthException(
          statusCode: 503,
          errorCode: 'SMS_PROVIDER_ERROR',
          message: 'provider error',
        );
      };

      final persistence = _MemoryPersistence();
      final service = VibeAuthService(client: client, persistence: persistence);
      await _pumpModal(tester, service: service, theme: MyTheme.lightTheme);

      await tester.enterText(
          find.byKey(const ValueKey('vibe-auth-phone-input')), '13800138000');
      await tester.tap(find.byKey(const ValueKey('vibe-auth-agree-checkbox')));
      await tester.tap(find.byKey(const ValueKey('vibe-auth-send-code-btn')));
      await tester.pumpAndSettle();

      expect(find.byKey(const ValueKey('vibe-captcha-card')), findsOneWidget);

      await tester.drag(
        find.byKey(const ValueKey('vibe-captcha-slider-thumb')),
        const Offset(220, 0),
      );
      await tester.pumpAndSettle();

      // Slider must clear cleanly and never stay stuck on '验证中...'.
      expect(find.byKey(const ValueKey('vibe-captcha-card')), findsNothing);
      expect(find.text('验证中...'), findsNothing);
      expect(find.text('服务暂时繁忙，请稍后再试'), findsOneWidget);
    });

    testWidgets(
        'VibeSliderCaptchaCard resets drag state when busy transitions from true to false',
        (tester) async {
      var busy = false;
      late StateSetter setHostState;
      await tester.pumpWidget(
        MaterialApp(
          theme: MyTheme.lightTheme,
          home: Scaffold(
            body: Center(
              child: SizedBox(
                width: 340,
                child: StatefulBuilder(
                  builder: (context, setState) {
                    setHostState = setState;
                    return VibeSliderCaptchaCard(
                      challenge: const VibeCaptchaChallenge(
                        challengeId: 'cap_reset_1',
                        targetRatio: 0.72,
                        expiresIn: 120,
                      ),
                      busy: busy,
                      onCompleted: (_, __) {
                        setState(() => busy = true);
                      },
                    );
                  },
                ),
              ),
            ),
          ),
        ),
      );

      await tester.drag(
        find.byKey(const ValueKey('vibe-captcha-slider-thumb')),
        const Offset(200, 0),
      );
      await tester.pump();
      expect(find.text('验证中...'), findsOneWidget);

      setHostState(() => busy = false);
      await tester.pump();
      expect(find.text('验证中...'), findsNothing);
      expect(find.text('拖动滑块对齐目标框'), findsOneWidget);
    });

    testWidgets(
        'emits quota-exceeded notice when login succeeds with deviceQuotaExceeded=true',
        (tester) async {
      final client = _FakeAuthClient();
      client.onSmsLogin = ({
        required phone,
        required code,
        inviteCode,
      }) async {
        return VibeLoginResult(
          accessToken: 'tok_quota_1',
          isNewUser: false,
          deviceBound: false,
          deviceQuotaExceeded: true,
          user: VibeUserProfile(
            uid: 'u_quota',
            name: 'u_quota',
            displayName: '满配用户',
            maskedPhone: maskChinaPhone(phone),
            maxDevices: 5,
            boundDevicesCount: 5,
            onboardingDone: true,
          ),
        );
      };

      final notices = <String>[];
      bool? modalResult;
      final service = VibeAuthService(
        client: client,
        persistence: _MemoryPersistence(),
      );
      await _pumpModal(
        tester,
        service: service,
        theme: MyTheme.lightTheme,
        onResult: (r) => modalResult = r,
        onNotice: notices.add,
      );

      await tester.enterText(
          find.byKey(const ValueKey('vibe-auth-phone-input')), '13800138000');
      await tester.tap(find.byKey(const ValueKey('vibe-auth-agree-checkbox')));
      await tester.enterText(
          find.byKey(const ValueKey('vibe-auth-inline-code-input')), '123456');
      await tester.tap(find.byKey(const ValueKey('vibe-auth-primary-cta')));
      await tester.pumpAndSettle();

      expect(modalResult, isTrue);
      expect(notices, hasLength(1));
      expect(notices.single, contains('已达设备绑定上限（5/5）'));
    });

    testWidgets(
        'resets cooldown on phone change and ignores long daily 429 retryAfter on button',
        (tester) async {
      final client = _FakeAuthClient();
      var callCount = 0;
      client.onSendSms = ({
        required phone,
        required scene,
        required deviceUuid,
        inviteCode,
        captcha,
      }) async {
        callCount += 1;
        if (callCount == 1) {
          return VibeSmsSendResult(
            ok: true,
            maskedPhone: maskChinaPhone(phone),
            cooldownSeconds: 60,
            validSeconds: 300,
          );
        }
        throw const VibeAuthException(
          statusCode: 429,
          errorCode: 'SMS_PHONE_DAILY_LIMIT',
          message: 'daily limit',
          retryAfter: 43200,
        );
      };

      final service = VibeAuthService(
        client: client,
        persistence: _MemoryPersistence(),
      );
      await _pumpModal(tester, service: service, theme: MyTheme.lightTheme);

      await tester.enterText(
          find.byKey(const ValueKey('vibe-auth-phone-input')), '13800138000');
      await tester.tap(find.byKey(const ValueKey('vibe-auth-agree-checkbox')));
      await tester.tap(find.byKey(const ValueKey('vibe-auth-send-code-btn')));
      await tester.pumpAndSettle();

      // Switch back to phone entry and change phone number -> cooldown must reset immediately.
      await tester.tap(find.byKey(const ValueKey('vibe-auth-change-phone')));
      await tester.pumpAndSettle();
      expect(find.text('60s'), findsOneWidget);

      await tester.enterText(
          find.byKey(const ValueKey('vibe-auth-phone-input')), '13900139000');
      await tester.pump();
      expect(find.text('获取验证码'), findsOneWidget);
      expect(find.text('60s'), findsNothing);

      // Trigger daily 429 with retryAfter=43200 -> friendly daily limit message, never raw 43200s!
      await tester.tap(find.byKey(const ValueKey('vibe-auth-send-code-btn')));
      await tester.pumpAndSettle();
      expect(find.textContaining('43200'), findsNothing);
      expect(find.text('获取验证码'), findsOneWidget);
      expect(find.text('今日获取验证码次数已达上限，请明日再试'), findsOneWidget);
    });

    testWidgets(
        'closing modal during onboarding returns true and flushes quota notice',
        (tester) async {
      final client = _FakeAuthClient();
      client.onSmsLogin = ({
        required phone,
        required code,
        inviteCode,
      }) async {
        return VibeLoginResult(
          accessToken: 'tok_new_quota',
          isNewUser: true,
          deviceBound: false,
          deviceQuotaExceeded: true,
          user: VibeUserProfile(
            uid: 'u_new_q',
            name: 'u_new_q',
            displayName: 'Vibe_8000',
            maskedPhone: maskChinaPhone(phone),
            maxDevices: 5,
            boundDevicesCount: 5,
            onboardingDone: false,
          ),
        );
      };

      bool? modalResult;
      final notices = <String>[];
      final service = VibeAuthService(
        client: client,
        persistence: _MemoryPersistence(),
      );
      await _pumpModal(
        tester,
        service: service,
        theme: MyTheme.lightTheme,
        onResult: (r) => modalResult = r,
        onNotice: notices.add,
      );

      await tester.enterText(
          find.byKey(const ValueKey('vibe-auth-phone-input')), '13800138000');
      await tester.tap(find.byKey(const ValueKey('vibe-auth-agree-checkbox')));
      await tester.enterText(
          find.byKey(const ValueKey('vibe-auth-inline-code-input')), '123456');
      await tester.tap(find.byKey(const ValueKey('vibe-auth-primary-cta')));
      await tester.pumpAndSettle();

      expect(find.byKey(const ValueKey('vibe-auth-step-onboarding')),
          findsOneWidget);

      // Dismiss onboarding directly via close '×' -> returns true & flushes quota notice!
      await tester.tap(find.byKey(const ValueKey('vibe-auth-close-button')));
      await tester.pumpAndSettle();

      expect(modalResult, isTrue);
      expect(notices, hasLength(1));
      expect(notices.single, contains('已达设备绑定上限（5/5）'));
    });

    testWidgets(
        'returns to invite gate and clears stale invite code when INVALID_INVITE occurs on login submit',
        (tester) async {
      final client = _FakeAuthClient();
      final sentInvites = <String?>[];
      client.onSendSms = ({
        required phone,
        required scene,
        required deviceUuid,
        inviteCode,
        captcha,
      }) async {
        sentInvites.add(inviteCode);
        if (inviteCode == null || inviteCode.isEmpty) {
          throw const VibeAuthException(
            statusCode: 403,
            errorCode: 'INVITE_REQUIRED',
            message: 'invite required',
          );
        }
        return VibeSmsSendResult(
          ok: true,
          maskedPhone: maskChinaPhone(phone),
          cooldownSeconds: 60,
          validSeconds: 300,
        );
      };
      client.onSmsLogin = ({
        required phone,
        required code,
        inviteCode,
      }) async {
        if (inviteCode == 'VR26K8M9') {
          throw const VibeAuthException(
            statusCode: 403,
            errorCode: 'INVALID_INVITE',
            message: 'invite exhausted',
          );
        }
        return VibeLoginResult(
          accessToken: 'tok_new_inv',
          isNewUser: false,
          deviceBound: true,
          deviceQuotaExceeded: false,
          user: VibeUserProfile(
            uid: 'u_inv2',
            name: 'u_inv2',
            displayName: '受邀用户',
            maskedPhone: maskChinaPhone(phone),
            onboardingDone: true,
          ),
        );
      };

      bool? modalResult;
      final service = VibeAuthService(
        client: client,
        persistence: _MemoryPersistence(),
      );
      await _pumpModal(
        tester,
        service: service,
        theme: MyTheme.lightTheme,
        onResult: (r) => modalResult = r,
      );

      await tester.enterText(
          find.byKey(const ValueKey('vibe-auth-phone-input')), '13800138000');
      await tester.tap(find.byKey(const ValueKey('vibe-auth-agree-checkbox')));
      await tester.tap(find.byKey(const ValueKey('vibe-auth-send-code-btn')));
      await tester.pumpAndSettle();

      // Enter first invite code -> enters OTP step.
      await tester.enterText(
          find.byKey(const ValueKey('vibe-auth-invite-input')), 'VR26-K8M9');
      await tester.tap(find.byKey(const ValueKey('vibe-auth-invite-submit')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('vibe-auth-step-otp')), findsOneWidget);

      // Submit OTP after invite was exhausted -> returns to inviteGate with clear error!
      await tester.enterText(
          find.byKey(const ValueKey('vibe-otp-box-0')), '123456');
      await tester.pumpAndSettle();
      expect(
          find.byKey(const ValueKey('vibe-auth-step-invite')), findsOneWidget);
      expect(find.text('邀请码无效或已用完，请核对后重试'), findsOneWidget);

      // Enter replacement invite code -> succeeds!
      await tester.enterText(
          find.byKey(const ValueKey('vibe-auth-invite-input')), 'VR26-NEW2');
      await tester.tap(find.byKey(const ValueKey('vibe-auth-invite-submit')));
      await tester.pumpAndSettle();
      expect(sentInvites, [null, 'VR26K8M9', 'VR26NEW2']);

      await tester.enterText(
          find.byKey(const ValueKey('vibe-otp-box-0')), '654321');
      await tester.pumpAndSettle();
      expect(modalResult, isTrue);
    });
  });
}
