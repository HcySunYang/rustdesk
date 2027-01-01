import 'package:flutter/material.dart';
import 'package:flutter_hbb/common.dart';
import 'package:flutter_hbb/common/vibe_auth_service.dart';
import 'package:flutter_hbb/common/vibe_control_center_state.dart';
import 'package:flutter_hbb/common/vibe_display_utils.dart';
import 'package:flutter_hbb/common/vibe_l10n/vibe_l10n.dart';
import 'package:flutter_hbb/common/vibe_port_forward_controller.dart';
import 'package:flutter_hbb/common/vibe_quality.dart';
import 'package:flutter_hbb/common/vibe_update_controller.dart';
import 'package:flutter_hbb/common/vibe_devices_controller.dart';
import 'package:flutter_hbb/desktop/pages/vibe_home_workbench.dart';
import 'package:flutter_hbb/desktop/widgets/vibe_control_center.dart';
import 'package:flutter_hbb/desktop/widgets/vibe_display_tab_bar.dart';
import 'package:flutter_hbb/desktop/widgets/vibe_local_settings_panel.dart';
import 'package:flutter_hbb/desktop/widgets/vibe_pip_overlay.dart';
import 'package:flutter_hbb/desktop/widgets/vibe_port_forward_popover.dart';
import 'package:flutter_hbb/desktop/widgets/vibe_update_dialog.dart';
import 'package:flutter_hbb/models/model.dart';
import 'package:flutter_hbb/models/state_model.dart';
import 'package:flutter_test/flutter_test.dart';

class _StubUpdateBridge implements VibeUpdateBridge {
  void Function(Map<String, dynamic> evt)? _listener;

  @override
  bool get isPlatformSupported => true;

  @override
  Future<String> getAppVersion() async => '1.5.13';

  @override
  Future<String> getCommon(String key) async => '';

  @override
  String getLocalOption(String key) => '';

  @override
  Future<void> setLocalOption(String key, String value) async {}

  @override
  Future<bool> launchExternalUrl(Uri uri) async => true;

  @override
  Future<bool> showUpdateNotification({
    required String version,
    required String title,
    required String body,
    bool onlyWhenBackground = true,
  }) async =>
      false;

  @override
  void registerStateListener(void Function(Map<String, dynamic> evt) onEvent) {
    _listener = onEvent;
  }

  @override
  Future<void> setCommon(String key, String value) async {}

  @override
  void unregisterStateListener() {
    _listener = null;
  }

  void emitEvent(Map<String, dynamic> evt) => _listener?.call(evt);
}

void main() {
  tearDown(() {
    VibeL10n.setTestLocale(null);
  });

  group('resolveVibeLocale', () {
    test('resolves explicit zh-cn and en codes deterministically', () {
      expect(
        resolveVibeLocale(savedLang: 'en', systemLocaleTag: 'zh-Hans-CN'),
        VibeLocale.en,
      );
      expect(
        resolveVibeLocale(savedLang: 'en-US', systemLocaleTag: 'zh_CN'),
        VibeLocale.en,
      );
      expect(
        resolveVibeLocale(savedLang: 'zh-cn', systemLocaleTag: 'en-US'),
        VibeLocale.zhCn,
      );
      expect(
        resolveVibeLocale(savedLang: 'ZH_CN', systemLocaleTag: 'en-GB'),
        VibeLocale.zhCn,
      );
    });

    test('resolves Follow System (empty or default) from OS locale', () {
      expect(
        resolveVibeLocale(savedLang: '', systemLocaleTag: 'zh-Hans-CN'),
        VibeLocale.zhCn,
      );
      expect(
        resolveVibeLocale(savedLang: 'default', systemLocaleTag: 'zh_CN'),
        VibeLocale.zhCn,
      );
      expect(
        resolveVibeLocale(savedLang: 'default', systemLocaleTag: 'zh-Hant-TW'),
        VibeLocale.zhCn,
      );
      expect(
        resolveVibeLocale(savedLang: '', systemLocaleTag: 'en-US'),
        VibeLocale.en,
      );
      expect(
        resolveVibeLocale(savedLang: 'default', systemLocaleTag: 'ja-JP'),
        VibeLocale.en,
      );
      expect(
        resolveVibeLocale(savedLang: 'default', systemLocaleTag: ''),
        VibeLocale.en,
      );
    });

    test('maps third-party legacy codes cleanly without crashing', () {
      expect(
        resolveVibeLocale(savedLang: 'zh-tw', systemLocaleTag: 'en-US'),
        VibeLocale.zhCn,
      );
      expect(
        resolveVibeLocale(savedLang: 'fr', systemLocaleTag: 'zh-Hans-CN'),
        VibeLocale.en,
      );
      expect(
        resolveVibeLocale(savedLang: 'ja', systemLocaleTag: 'zh_CN'),
        VibeLocale.en,
      );
    });
  });

  group('Pure Liquid Glass V2.1 bilingual strings (PG-2)', () {
    test('Remote Assist & Device Cover copy aligns with D4/D5 in zh-CN and en',
        () {
      expect(VibeL10n.zhCn.workbenchQuickConnectOpen, '远程帮助');
      expect(VibeL10n.en.workbenchQuickConnectOpen, 'Remote Assist');
      expect(VibeL10n.zhCn.iosQuickConnectTitle, '远程帮助');
      expect(VibeL10n.en.iosQuickConnectTitle, 'Remote Assist');
      expect(VibeL10n.zhCn.deviceCoverChangeAction, '更换设备封面');
      expect(VibeL10n.en.deviceCoverChangeAction, 'Change Cover');
      expect(VibeL10n.zhCn.deviceCoverRestoreDefaultAction, '恢复默认封面');
      expect(VibeL10n.en.deviceCoverRestoreDefaultAction, 'Restore Default Cover');
      expect(VibeL10n.zhCn.takeoverOccupiedBadge, '设备正在被控制');
      expect(VibeL10n.en.takeoverOccupiedBadge, 'Device In Use');
      expect(VibeL10n.zhCn.toolsDragToReorderHint, isNotEmpty);
      expect(VibeL10n.en.toolsDragToReorderHint, isNotEmpty);
    });
  });

  group('normalizeVibeSettingsLangValue (RC-2 regression)', () {
    test('maps both empty and default to custom-client followSystemValue', () {
      expect(
        normalizeVibeSettingsLangValue('', followSystemValue: 'default'),
        'default',
      );
      expect(
        normalizeVibeSettingsLangValue('default', followSystemValue: 'default'),
        'default',
      );
      expect(
        normalizeVibeSettingsLangValue('default', followSystemValue: ''),
        '',
      );
    });

    test('normalizes zh-cn/en case and preserves third-party codes', () {
      expect(
        normalizeVibeSettingsLangValue('ZH-CN', followSystemValue: 'default'),
        'zh-cn',
      );
      expect(
        normalizeVibeSettingsLangValue('EN', followSystemValue: 'default'),
        'en',
      );
      expect(
        normalizeVibeSettingsLangValue('fr', followSystemValue: 'default'),
        'fr',
      );
    });

    test('isFollowSystemLangCode recognizes empty and default', () {
      expect(isFollowSystemLangCode(''), isTrue);
      expect(isFollowSystemLangCode('  default  '), isTrue);
      expect(isFollowSystemLangCode('en'), isFalse);
      expect(isFollowSystemLangCode('zh-cn'), isFalse);
    });
  });

  group('VibeLocale & VibeL10nScope', () {
    test('exposes canonical config codes and Flutter locales', () {
      expect(VibeLocale.zhCn.configCode, 'zh-cn');
      expect(VibeLocale.en.configCode, 'en');
      expect(VibeLocale.zhCn.flutterLocale, const Locale('zh', 'CN'));
      expect(VibeLocale.en.flutterLocale, const Locale('en', 'US'));
    });

    test('keeps language endonyms untranslated across locales', () {
      expect(VibeL10n.zhCn.settingsLangZhCn, '简体中文');
      expect(VibeL10n.zhCn.settingsLangEn, 'English');
      expect(VibeL10n.en.settingsLangZhCn, '简体中文');
      expect(VibeL10n.en.settingsLangEn, 'English');
      expect(VibeL10n.zhCn.settingsLangFollowSystem, '跟随系统');
      expect(VibeL10n.en.settingsLangFollowSystem, 'System');
    });

    testWidgets('rebuilds descendants reactively when VibeL10nScope switches',
        (tester) async {
      final localeNotifier = ValueNotifier<VibeLocale>(VibeLocale.zhCn);
      addTearDown(localeNotifier.dispose);

      await tester.pumpWidget(
        ValueListenableBuilder<VibeLocale>(
          valueListenable: localeNotifier,
          builder: (context, locale, _) {
            return VibeL10nScope(
              locale: locale,
              child: MaterialApp(
                locale: locale.flutterLocale,
                home: Builder(
                  builder: (ctx) => Scaffold(
                    body: Text(ctx.vibeL10n.settingsLangFollowSystem),
                  ),
                ),
              ),
            );
          },
        ),
      );

      expect(find.text('跟随系统'), findsOneWidget);
      expect(find.text('System'), findsNothing);

      localeNotifier.value = VibeLocale.en;
      await tester.pump();

      expect(find.text('System'), findsOneWidget);
      expect(find.text('跟随系统'), findsNothing);
    });
  });

  group('RC-4 dynamic localization (controllers, errors & formatters)', () {
    test('VibeUpdateState selects releaseNotesEn in English and falls back cleanly', () {
      final state = VibeUpdateState.fromJson({
        'phase': 'available',
        'latestVersion': '1.5.15',
        'releaseNotes': ['新增多语言支持'],
        'releaseNotesEn': ['Added full Chinese & English language support'],
      });

      expect(
        state.effectiveReleaseNotesFor(locale: VibeLocale.zhCn),
        ['新增多语言支持'],
      );
      expect(
        state.effectiveReleaseNotesFor(locale: VibeLocale.en),
        ['Added full Chinese & English language support'],
      );

      final fallbackState = VibeUpdateState.fromJson({
        'phase': 'available',
        'latestVersion': '1.5.15',
        'releaseNotes': ['仅中文更新说明'],
      });
      expect(
        fallbackState.effectiveReleaseNotesFor(locale: VibeLocale.en),
        ['仅中文更新说明'],
      );
    });

    test('update, auth, port-forward, hotkey, quality & display helpers switch cleanly to English', () {
      VibeL10n.setTestLocale(VibeLocale.en);

      expect(
        mapVibeUpdateErrorMessage(errorCode: 'NETWORK_ERROR'),
        isNot(contains(RegExp(r'[\u4e00-\u9fff]'))),
      );
      expect(
        mapVibeUpdateErrorMessage(
          errorCode: 'UNSUPPORTED_MACOS',
          minMacOS: 'macOS 13.0+',
        ),
        contains('macOS 13.0+'),
      );

      const authErr = VibeAuthException(
        statusCode: 429,
        errorCode: 'OTP_RATE_LIMITED',
        message: '后端中文错误不应透传',
        retryAfter: 30,
      );
      expect(authErr.localizedMessage(VibeL10n.en), contains('30s'));
      expect(
        authErr.localizedMessage(VibeL10n.en),
        isNot(contains(RegExp(r'[\u4e00-\u9fff]'))),
      );

      expect(
        formatRelativeActiveTime(
          online: false,
          lastHeartbeatAt: 1700000000,
          serverTime: 1700000300,
        ),
        isNot(contains(RegExp(r'[\u4e00-\u9fff]'))),
      );

      final parsedErr = parseVibeCustomPortInput('99999');
      expect(parsedErr.isOk, isFalse);
      expect(parsedErr.error, isNot(contains(RegExp(r'[\u4e00-\u9fff]'))));

      final dupHotkeys = VibeHotkeyConfig.defaults.copyWith(
        togglePip: VibeHotkeyConfig.defaults.toggleOrb,
      );
      final hotkeyErr = dupHotkeys.validate(VibeL10n.en);
      expect(hotkeyErr, isNotNull);
      expect(hotkeyErr, isNot(contains(RegExp(r'[\u4e00-\u9fff]'))));

      expect(VibeQualityPreset.codeClarity.title, 'Crisp Code 4:4:4');
      expect(VibeQualityPreset.balanced.title, 'Balanced');
      expect(VibeQualityPreset.lowBandwidth.title, 'Data Saver');
      expect(formatDisplayTabLabel(0, isPrimary: true), 'Display 1 · Main');
      expect(formatDisplayTabLabel(1, isPrimary: false), 'Display 2');
      expect(
        VibeL10n.en.ftFooterSelected(1, '1 selected'),
        '1 item · 1 selected',
      );
      expect(
        VibeL10n.en.ftFooterSelected(3, '1 selected'),
        '3 items · 1 selected',
      );
    });
  });

  group('English UI rendering & zero-overflow regression', () {
    final cjkRegExp = RegExp(r'[\u4e00-\u9fff]');

    void expectNoUnexpectedCjkText(WidgetTester tester) {
      final textWidgets = tester.widgetList<Text>(find.byType(Text));
      final stray = <String>[];
      for (final w in textWidgets) {
        final data = w.data ?? w.textSpan?.toPlainText() ?? '';
        if (data == '简体中文') continue; // Endonym must stay untranslated.
        if (cjkRegExp.hasMatch(data)) {
          stray.add(data);
        }
      }
      expect(
        stray,
        isEmpty,
        reason: 'Unexpected CJK text rendered under VibeLocale.en: $stray',
      );
    }

    testWidgets('VibeHomeWorkbenchView & VibeLocalSettingsView render English with zero overflow at 960x680',
        (tester) async {
      VibeL10n.setTestLocale(VibeLocale.en);
      tester.view.physicalSize = const Size(960, 680);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      var activeNav = VibeHomeNavTab.devices;
      String? selectedLang;

      await tester.pumpWidget(
        StatefulBuilder(
          builder: (context, setState) => VibeL10nScope(
            locale: VibeLocale.en,
            child: MaterialApp(
              theme: MyTheme.lightTheme,
              locale: VibeLocale.en.flutterLocale,
              home: VibeHomeWorkbenchView(
                devices: const [
                  VibeDeviceItem(
                    id: '111222333',
                    alias: 'Office Mac Studio',
                    hostname: 'mac-studio',
                    username: 'dev',
                    platform: 'Mac OS',
                    os: 'macOS 15.3',
                    cpu: 'Apple M3 Max',
                    memory: '64 GB',
                    version: '1.5.14',
                    inAddressBook: true,
                    online: true,
                    lastHeartbeatAt: 1700000060,
                    presenceSource: VibePresenceSource.vrApi,
                    vrApiBacked: true,
                  ),
                ],
                serverTime: 1700000080,
                isLoading: false,
                isRefreshing: false,
                myId: '999888777',
                gatewayHost: 'vr.example.test:9443',
                svcStatus: SvcStatus.ready,
                svcStopped: false,
                wssEnabled: true,
                isLoggedIn: true,
                userName: 'Alex',
                apiServerConfigured: true,
                hasWhitelist: true,
                hasPermanentPassword: true,
                permissions: const VibePermissionSnapshot(
                  screenRecording: true,
                  accessibility: true,
                  inputMonitoring: true,
                ),
                activeNav: activeNav,
                themeMode: ThemeMode.light,
                onSelectNav: (nav) => setState(() => activeNav = nav),
                onToggleService: (_) {},
                onRefreshDevices: () {},
                onConnect: (_, __) {},
                onCopyMyId: () {},
                onLogin: () {},
                onLogout: () {},
                onRequestPermission: (_) {},
                onCycleThemeMode: () {},
                settingsBuilder: (_) => VibeLocalSettingsView(
                  snapshot: const VibeLocalSettingsSnapshot(
                    allowIncoming: true,
                    privacyAutoMute: true,
                    defaultPrivacyMode: false,
                    defaultLockAfterSessionEnd: false,
                    keepAwakeWhenIdle: false,
                    gatewayHost: 'vr.example.test:9443',
                    wssEnabled: true,
                    svcStatus: SvcStatus.ready,
                    hasPermanentPassword: true,
                    themeMode: ThemeMode.system,
                    languageCode: 'default',
                    appVersion: '1.5.14',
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
                  onChangeLanguage: (lang) => selectedLang = lang,
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('My Devices'), findsAtLeastNWidgets(1));
      expect(find.text('Allow Remote Control'), findsOneWidget);
      expect(find.text('Screen Recording'), findsOneWidget);
      expectNoUnexpectedCjkText(tester);

      // Switch to Settings pane and verify English + endonyms + click callback.
      await tester.tap(find.text('Settings').first);
      await tester.pumpAndSettle();

      expect(find.text('Language'), findsOneWidget);
      expect(find.text('System'), findsAtLeastNWidgets(1));
      expect(find.text('简体中文'), findsOneWidget);
      expect(find.text('English'), findsOneWidget);
      expectNoUnexpectedCjkText(tester);

      await tester.ensureVisible(find.text('English'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('English'));
      await tester.pump();
      expect(selectedLang, 'en');
    });

    testWidgets('VibeUpdateDialog, VibeDisplayTabBar, VibePipHeaderBar & VibePortForwardCardView render English cleanly',
        (tester) async {
      VibeL10n.setTestLocale(VibeLocale.en);
      tester.view.physicalSize = const Size(1024, 768);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      final bridge = _StubUpdateBridge();
      final updateController = VibeUpdateController(bridge: bridge);
      addTearDown(updateController.dispose);
      await updateController.initialize();
      bridge.emitEvent({
        'name': kVibeUpdateEventName,
        'phase': 'error',
        'currentVersion': '1.5.13',
        'latestVersion': '1.5.14',
        'errorCode': 'NETWORK_ERROR',
        'errorMessage': '不应该显示的中文旧消息',
      });

      await tester.pumpWidget(
        VibeL10nScope(
          locale: VibeLocale.en,
          child: MaterialApp(
            theme: MyTheme.lightTheme,
            locale: VibeLocale.en.flutterLocale,
            home: Scaffold(
              body: SingleChildScrollView(
                child: Column(
                  children: [
                    VibeDisplayTabBar(
                      displays: [
                        Display()
                          ..x = 0
                          ..y = 0
                          ..width = 2560
                          ..height = 1440,
                        Display()
                          ..x = 2560
                          ..y = 0
                          ..width = 1920
                          ..height = 1080,
                      ],
                      currentDisplay: 0,
                      onSwitchDisplay: (_) {},
                      onDetachDisplay: (_) {},
                    ),
                    const SizedBox(height: 8),
                    VibePipHeaderBar(
                      peerTitle: 'Office Mac',
                      displayCount: 2,
                      currentDisplay: 0,
                      onSwitchDisplay: (_) {},
                      onRestoreWindow: () {},
                    ),
                    const SizedBox(height: 8),
                    VibeUpdateDialog(controller: updateController),
                    const SizedBox(height: 8),
                    SizedBox(
                      width: 468,
                      child: VibePortForwardCardView(
                        entries: const [],
                        isTunnelRunning: false,
                        lastError: const VibePortForwardError(
                          VibePortForwardErrorKind.invalidRemoteHost,
                        ).localize(VibeL10n.en),
                        onTogglePreset: (_, __) {},
                        onAddCustomMapping: (_) async => false,
                        onRemovePort: (_) {},
                        onOpenInBrowser: (_) {},
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pump();

      expect(find.text('Display 1 · Main'), findsOneWidget);
      expect(find.text('不应该显示的中文旧消息'), findsNothing);
      expectNoUnexpectedCjkText(tester);
    });

    testWidgets('VibeHotkeyEditorDialog renders English cleanly without overflow',
        (tester) async {
      VibeL10n.setTestLocale(VibeLocale.en);
      tester.view.physicalSize = const Size(960, 720);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      await tester.pumpWidget(
        VibeL10nScope(
          locale: VibeLocale.en,
          child: MaterialApp(
            theme: MyTheme.lightTheme,
            locale: VibeLocale.en.flutterLocale,
            home: Scaffold(
              body: VibeHotkeyEditorDialog(
                initialConfig: VibeHotkeyConfig.defaults,
                passThroughEnabled: true,
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Custom Hotkeys'), findsOneWidget);
      expectNoUnexpectedCjkText(tester);
    });

    testWidgets(
        'VibeHomeWorkbenchView English titlebar never overflows at 800x600 or 720x600 across update pills',
        (tester) async {
      VibeL10n.setTestLocale(VibeLocale.en);
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      final states = <VibeUpdateState>[
        const VibeUpdateState(
          phase: VibeUpdatePhase.available,
          currentVersion: '1.5.14',
          latestVersion: '1.10.15',
          sizeLabel: '35 MB',
        ),
        const VibeUpdateState(
          phase: VibeUpdatePhase.verifying,
          currentVersion: '1.5.14',
          latestVersion: '1.10.15',
        ),
        const VibeUpdateState(
          phase: VibeUpdatePhase.readyToInstall,
          currentVersion: '1.5.14',
          latestVersion: '1.10.15',
        ),
      ];

      for (final viewport in const [Size(800, 600), Size(720, 600)]) {
        tester.view.physicalSize = viewport;
        tester.view.devicePixelRatio = 1.0;

        for (final updateState in states) {
          await tester.pumpWidget(
            VibeL10nScope(
              locale: VibeLocale.en,
              child: MaterialApp(
                theme: MyTheme.lightTheme,
                locale: VibeLocale.en.flutterLocale,
                home: VibeHomeWorkbenchView(
                  devices: const [],
                  serverTime: 1700000100,
                  isLoading: false,
                  isRefreshing: false,
                  myId: '999888777',
                  gatewayHost: 'vr.example.test:9443',
                  svcStatus: SvcStatus.ready,
                  svcStopped: false,
                  wssEnabled: true,
                  isLoggedIn: true,
                  userName: 'tester',
                  apiServerConfigured: true,
                  hasWhitelist: true,
                  hasPermanentPassword: true,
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
                  onRequestPermission: (_) {},
                  onCycleThemeMode: () {},
                  settingsBuilder: (_) => const SizedBox.shrink(),
                  updateState: updateState,
                  onCheckForUpdates: () {},
                  onOpenUpdateDialog: () {},
                ),
              ),
            ),
          );
          await tester.pump();

          expect(tester.takeException(), isNull);
          expect(
            find.byKey(const ValueKey('vibe-titlebar-update-button')),
            findsOneWidget,
          );
          expect(
            find.byKey(const ValueKey('vibe-settings-gear-button')),
            findsOneWidget,
          );
          // Draggable spacer stays usable (> 0px) and settings button fits inside window
          final dragSpacerRect = tester.getRect(
            find.byKey(const ValueKey('vibe-titlebar-drag-spacer')),
          );
          expect(dragSpacerRect.width, greaterThan(0));
          final settingsRect = tester.getRect(
            find.byKey(const ValueKey('vibe-settings-gear-button')),
          );
          expect(settingsRect.right, lessThanOrEqualTo(viewport.width));
          expectNoUnexpectedCjkText(tester);
        }
      }
    });
  });
}
