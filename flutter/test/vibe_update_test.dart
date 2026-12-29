import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_hbb/common/vibe_control_center_state.dart';
import 'package:flutter_hbb/common/vibe_glass/vibe_glass_theme.dart';
import 'package:flutter_hbb/common/vibe_update_controller.dart';
import 'package:flutter_hbb/consts.dart';
import 'package:flutter_hbb/common/vibe_devices_controller.dart';
import 'package:flutter_hbb/desktop/pages/vibe_home_workbench.dart';
import 'package:flutter_hbb/desktop/widgets/vibe_local_settings_panel.dart';
import 'package:flutter_hbb/desktop/widgets/vibe_update_dialog.dart';
import 'package:flutter_hbb/models/state_model.dart';
import 'package:flutter_hbb/utils/multi_window_manager.dart';
import 'package:flutter_test/flutter_test.dart';

class _FakeUpdateBridge implements VibeUpdateBridge {
  _FakeUpdateBridge({
    this.isPlatformSupported = true,
    this.portalUrl = 'https://viberemote.example.com',
    this.appVersion = '1.5.13',
    this.initialStateJson = '',
    Map<String, String>? initialLocalOptions,
  }) : localOptions = Map<String, String>.from(initialLocalOptions ?? const {});

  @override
  final bool isPlatformSupported;

  String portalUrl;
  String appVersion;
  String initialStateJson;
  final Map<String, String> localOptions;

  final List<(String, String)> setCalls = [];
  final List<String> getCalls = [];
  final List<Uri> launchedUrls = [];
  final List<({String version, String title, String body, bool onlyWhenBackground})>
      notifications = [];
  void Function(Map<String, dynamic> evt)? _listener;
  bool listenerRegistered = false;

  @override
  Future<String> getCommon(String key) async {
    getCalls.add(key);
    if (key == kVibePortalUrlKey && portalUrlCompleter != null) {
      return portalUrlCompleter!.future;
    }
    if (key == kVibePortalUrlKey) return portalUrl;
    if (key == kVibeUpdateStateKey) return initialStateJson;
    return '';
  }

  Completer<String>? portalUrlCompleter;

  @override
  Future<void> setCommon(String key, String value) async {
    setCalls.add((key, value));
  }

  @override
  String getLocalOption(String key) => localOptions[key] ?? '';

  @override
  Future<void> setLocalOption(String key, String value) async {
    localOptions[key] = value;
  }

  @override
  Future<String> getAppVersion() async => appVersion;

  @override
  void registerStateListener(void Function(Map<String, dynamic> evt) onEvent) {
    _listener = onEvent;
    listenerRegistered = true;
  }

  @override
  void unregisterStateListener() {
    _listener = null;
    listenerRegistered = false;
  }

  @override
  Future<bool> launchExternalUrl(Uri uri) async {
    launchedUrls.add(uri);
    return true;
  }

  @override
  Future<bool> showUpdateNotification({
    required String version,
    required String title,
    required String body,
    bool onlyWhenBackground = true,
  }) async {
    notifications.add((
      version: version,
      title: title,
      body: body,
      onlyWhenBackground: onlyWhenBackground,
    ));
    return true;
  }

  void emitEvent(Map<String, dynamic> evt) {
    _listener?.call(evt);
  }
}

Map<String, dynamic> _sampleEvent({
  String phase = 'available',
  bool manual = false,
  String currentVersion = '1.5.13',
  int currentBuild = 81,
  String latestVersion = '1.5.14',
  int latestBuild = 82,
  int sizeBytes = 36700160,
  String sizeLabel = '35 MB',
  String publishedAt = '2026-12-08T12:00:00Z',
  String minMacOS = 'macOS 12.3+',
  List<String> releaseNotes = const [
    '新增应用内检查更新与一键自动升级重启',
    '优化多屏切换与高分屏画面清晰度',
  ],
  int downloadedBytes = 0,
  int speedBytesPerSec = 0,
  int activeConnectionCount = 0,
  String skippedVersion = '',
  String errorCode = '',
  String errorMessage = '',
}) {
  return {
    'name': kVibeUpdateEventName,
    'phase': phase,
    'manual': manual,
    'currentVersion': currentVersion,
    'currentBuild': currentBuild,
    'latestVersion': latestVersion,
    'latestBuild': latestBuild,
    'sizeBytes': sizeBytes,
    'sizeLabel': sizeLabel,
    'publishedAt': publishedAt,
    'minMacOS': minMacOS,
    'releaseNotes': releaseNotes,
    'downloadedBytes': downloadedBytes,
    'speedBytesPerSec': speedBytesPerSec,
    'activeConnectionCount': activeConnectionCount,
    'skippedVersion': skippedVersion,
    'errorCode': errorCode,
    'errorMessage': errorMessage,
  };
}

Widget _wrapApp({
  required Widget child,
  VibeGlassTheme glass = VibeGlassTheme.light,
}) {
  return MaterialApp(
    theme: ThemeData(
      brightness: glass.brightness,
      extensions: [glass],
    ),
    home: Scaffold(body: Center(child: child)),
  );
}

void main() {
  group('VibeUpdateState · JSON parsing & formatting', () {
    test('parses every wire phase and formats version, date, size & speed', () {
      const phases = <(String, VibeUpdatePhase)>[
        ('idle', VibeUpdatePhase.idle),
        ('checking', VibeUpdatePhase.checking),
        ('up_to_date', VibeUpdatePhase.upToDate),
        ('available', VibeUpdatePhase.available),
        ('downloading', VibeUpdatePhase.downloading),
        ('verifying', VibeUpdatePhase.verifying),
        ('ready_to_install', VibeUpdatePhase.readyToInstall),
        ('installing', VibeUpdatePhase.installing),
        ('error', VibeUpdatePhase.error),
        ('unknown_future_phase', VibeUpdatePhase.idle),
      ];
      for (final (wire, expected) in phases) {
        final s = VibeUpdateState.fromJson(_sampleEvent(phase: wire));
        expect(s.phase, expected);
      }

      final downloading = VibeUpdateState.fromJson(_sampleEvent(
        phase: 'downloading',
        sizeBytes: 36700160,
        downloadedBytes: 18350080,
        speedBytesPerSec: 4194304,
      ));
      expect(downloading.formattedCurrentVersion, 'v1.5.13');
      expect(downloading.formattedLatestVersion, 'v1.5.14');
      expect(downloading.formattedPublishedDate, '2026-12-08');
      expect(downloading.effectiveSizeLabel, '35 MB');
      expect(downloading.progressPercent, 50);
      expect(downloading.formattedDownloadStats, '17.5 / 35.0 MB · 4.0 MB/s');

      final emptyNotes = VibeUpdateState.fromJson(
        _sampleEvent(releaseNotes: const []),
      );
      expect(emptyNotes.effectiveReleaseNotes, ['包含稳定性改进与体验优化']);

      expect(VibeUpdateState.tryParseJsonString(''), isNull);
      expect(VibeUpdateState.tryParseJsonString('{bad json'), isNull);
      final parsedFromString = VibeUpdateState.tryParseJsonString(
        jsonEncode(_sampleEvent(phase: 'available')),
      );
      expect(parsedFromString, isNotNull);
      expect(parsedFromString!.latestVersion, '1.5.14');
    });

    test('maps every errorCode to friendly Chinese copy with zero jargon', () {
      const forbiddenJargon = <String>[
        'codesign',
        'TeamIdentifier',
        'osascript',
        'SHA-256',
        'AppTranslocation',
        'HTTP 403',
      ];
      const expectedSnippets = <String, String>{
        'NETWORK_ERROR': '暂时无法连接更新服务，请检查网络后重试',
        'UNSUPPORTED_MACOS': '新版本需要 macOS 12.3+ 及以上系统，当前系统暂不支持自动升级',
        'INVALID_INSTALL_LOCATION': '请先将 VibeRemote 拖入「应用程序」文件夹后再使用自动更新',
        'DEBUG_BUILD_UNSUPPORTED': '当前为开发调试版本，暂不支持应用内覆盖更新',
        'INTEGRITY_CHECK_FAILED': '安装包安全校验未通过，为保护设备安全已取消更新，请重试或前往官网下载',
        'PERMISSION_DENIED': '已取消系统授权，你可以重新点击安装或前往官网下载',
        'INSTALL_FAILED': '更新安装未能完成，已自动恢复原版本，请重试或前往官网下载',
        'ACTIVE_CONNECTIONS': '当前有远程连接进行中',
        'SOMETHING_UNKNOWN': '暂时无法完成自动更新',
      };

      for (final entry in expectedSnippets.entries) {
        final mapped = mapVibeUpdateErrorMessage(
          errorCode: entry.key,
          minMacOS: 'macOS 12.3+',
        );
        expect(mapped, contains(entry.value));
        for (final jargon in forbiddenJargon) {
          expect(
            mapped.toLowerCase(),
            isNot(contains(jargon.toLowerCase())),
            reason: 'Copy for ${entry.key} must not expose $jargon',
          );
        }
      }
    });
  });

  group('VibeUpdateController · lifecycle, gating & scheduling', () {
    test('disables itself cleanly on unsupported platform or empty portalUrl',
        () async {
      final nonMacBridge = _FakeUpdateBridge(isPlatformSupported: false);
      final nonMacCtrl = VibeUpdateController(bridge: nonMacBridge);
      await nonMacCtrl.initialize();
      expect(nonMacCtrl.isSupported, isFalse);
      expect(nonMacBridge.getCalls, isEmpty);
      expect(nonMacBridge.listenerRegistered, isFalse);
      nonMacCtrl.dispose();

      final noPortalBridge = _FakeUpdateBridge(portalUrl: '');
      final noPortalCtrl = VibeUpdateController(bridge: noPortalBridge);
      await noPortalCtrl.initialize();
      expect(noPortalCtrl.isSupported, isFalse);
      expect(noPortalCtrl.canOpenPortal, isFalse);
      expect(noPortalBridge.listenerRegistered, isFalse);
      await noPortalCtrl.checkForUpdates(manual: true);
      expect(noPortalBridge.setCalls, isEmpty);
      noPortalCtrl.dispose();
    });

    test('hydrates persisted state snapshot and appVersion on initialize',
        () async {
      final bridge = _FakeUpdateBridge(
        appVersion: '1.5.12',
        initialStateJson: jsonEncode(_sampleEvent(
          phase: 'downloading',
          currentVersion: '',
          latestVersion: '1.5.14',
          sizeBytes: 36700160,
          downloadedBytes: 18350080,
        )),
      );
      final ctrl = VibeUpdateController(
        bridge: bridge,
        initialDelay: const Duration(hours: 1),
      );
      addTearDown(ctrl.dispose);
      await ctrl.initialize();

      expect(ctrl.isSupported, isTrue);
      expect(ctrl.state.phase, VibeUpdatePhase.downloading);
      expect(ctrl.state.currentVersion, '1.5.12');
      expect(ctrl.formattedProgress, '50%');
      expect(ctrl.showSidebarDot, isTrue);
      expect(ctrl.showTopBanner, isTrue);
    });

    test('distinguishes session banner dismiss from persistent skip version',
        () async {
      final bridge = _FakeUpdateBridge();
      final ctrl = VibeUpdateController(
        bridge: bridge,
        initialDelay: const Duration(hours: 1),
      );
      addTearDown(ctrl.dispose);
      await ctrl.initialize();

      bridge.emitEvent(_sampleEvent(phase: 'available'));
      expect(ctrl.hasVisibleUpdate, isTrue);
      expect(ctrl.showSidebarDot, isTrue);
      expect(ctrl.showTopBanner, isTrue);

      // Dismissing hides only the top banner for this session.
      ctrl.dismissBannerForSession();
      expect(ctrl.showTopBanner, isFalse);
      expect(ctrl.showSidebarDot, isTrue);
      expect(
        bridge.setCalls.where((c) => c.$1 == kVibeUpdateSkipKey),
        isEmpty,
      );

      // Skipping persists via vibe-update-skip and hides both dot & banner.
      await ctrl.skipCurrentVersion();
      expect(ctrl.hasVisibleUpdate, isFalse);
      expect(ctrl.showSidebarDot, isFalse);
      expect(ctrl.showTopBanner, isFalse);
      expect(bridge.setCalls.last.$1, kVibeUpdateSkipKey);
      expect(jsonDecode(bridge.setCalls.last.$2), {'version': '1.5.14'});
    });

    test(
        'auto-installs once when ready with 0 connections, respects background download, and gates active connections',
        () async {
      final bridge = _FakeUpdateBridge();
      final ctrl = VibeUpdateController(
        bridge: bridge,
        initialDelay: const Duration(hours: 1),
      );
      addTearDown(ctrl.dispose);
      await ctrl.initialize();

      // Case 1: Immediate download & update -> ready with 0 active conns -> auto install once
      bridge.emitEvent(_sampleEvent(phase: 'available'));
      await ctrl.startDownload(autoInstallOnReady: true);
      expect(bridge.setCalls.last, (kVibeUpdateDownloadKey, ''));
      expect(ctrl.autoInstallOnReady, isTrue);

      bridge.emitEvent(
        _sampleEvent(phase: 'ready_to_install', activeConnectionCount: 0),
      );
      await Future<void>.delayed(Duration.zero);
      final installCalls =
          bridge.setCalls.where((c) => c.$1 == kVibeUpdateInstallKey).toList();
      expect(installCalls, hasLength(1));
      expect(jsonDecode(installCalls.first.$2), {'forceDisconnect': false});

      // Re-emitting ready_to_install for the same version must NOT double-trigger
      bridge.emitEvent(
        _sampleEvent(phase: 'ready_to_install', activeConnectionCount: 0),
      );
      await Future<void>.delayed(Duration.zero);
      expect(
        bridge.setCalls.where((c) => c.$1 == kVibeUpdateInstallKey),
        hasLength(1),
      );

      // Case 2: Background download -> ready_to_install does NOT auto-install
      bridge.setCalls.clear();
      await ctrl.startDownload(autoInstallOnReady: true);
      ctrl.continueInBackground();
      expect(ctrl.autoInstallOnReady, isFalse);
      bridge.emitEvent(
        _sampleEvent(
          phase: 'ready_to_install',
          latestVersion: '1.5.15',
          activeConnectionCount: 0,
        ),
      );
      await Future<void>.delayed(Duration.zero);
      expect(
        bridge.setCalls.where((c) => c.$1 == kVibeUpdateInstallKey),
        isEmpty,
      );

      // Case 3: Active connections > 0 -> does NOT auto-install; explicit click sends forceDisconnect: true
      bridge.setCalls.clear();
      await ctrl.startDownload(autoInstallOnReady: true);
      bridge.emitEvent(
        _sampleEvent(
          phase: 'ready_to_install',
          latestVersion: '1.5.16',
          activeConnectionCount: 2,
        ),
      );
      await Future<void>.delayed(Duration.zero);
      expect(
        bridge.setCalls.where((c) => c.$1 == kVibeUpdateInstallKey),
        isEmpty,
      );
      await ctrl.installUpdate();
      final forced =
          bridge.setCalls.where((c) => c.$1 == kVibeUpdateInstallKey).toList();
      expect(forced, hasLength(1));
      expect(jsonDecode(forced.first.$2), {'forceDisconnect': true});
    });

    test(
        'enforces 10m resume throttle, silent initial check, and non-intrusive silent error',
        () async {
      var now = DateTime.utc(2026, 12, 8, 10, 0, 0);
      final bridge = _FakeUpdateBridge();
      final ctrl = VibeUpdateController(
        bridge: bridge,
        clock: () => now,
        initialDelay: const Duration(milliseconds: 20),
        checkInterval: const Duration(minutes: 30),
      );
      addTearDown(ctrl.dispose);
      await ctrl.initialize();

      // Wait for initial silent check
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(bridge.setCalls, hasLength(1));
      expect(bridge.setCalls.first.$1, kVibeUpdateCheckKey);
      expect(jsonDecode(bridge.setCalls.first.$2), {'manual': false});

      // Silent error must never surface dot or banner
      bridge.emitEvent(_sampleEvent(
        phase: 'error',
        manual: false,
        errorCode: 'NETWORK_ERROR',
        errorMessage: 'HTTP 403 raw debug detail',
      ));
      expect(ctrl.hasVisibleUpdate, isFalse);
      expect(ctrl.showSidebarDot, isFalse);
      expect(ctrl.showTopBanner, isFalse);

      // Resume within 10m -> throttled
      now = now.add(const Duration(minutes: 9));
      await ctrl.onAppResumed();
      expect(bridge.setCalls, hasLength(1));

      // Resume after >= 10m -> triggers silent check
      now = now.add(const Duration(minutes: 2));
      await ctrl.onAppResumed();
      expect(bridge.setCalls, hasLength(2));
      expect(jsonDecode(bridge.setCalls.last.$2), {'manual': false});
    });

    test('retry and openPortalDownloadPage dispatch expected bridge actions',
        () async {
      final bridge = _FakeUpdateBridge(
        portalUrl: 'https://viberemote.example.com',
      );
      final ctrl = VibeUpdateController(
        bridge: bridge,
        initialDelay: const Duration(hours: 1),
      );
      addTearDown(ctrl.dispose);
      await ctrl.initialize();

      bridge.emitEvent(_sampleEvent(
        phase: 'error',
        errorCode: 'NETWORK_ERROR',
      ));
      await ctrl.retry();
      expect(bridge.setCalls.last.$1, kVibeUpdateCheckKey);
      expect(jsonDecode(bridge.setCalls.last.$2), {'manual': true});

      bridge.emitEvent(_sampleEvent(
        phase: 'error',
        errorCode: 'PERMISSION_DENIED',
      ));
      await ctrl.retry();
      expect(bridge.setCalls.last.$1, kVibeUpdateDownloadKey);

      final opened = await ctrl.openPortalDownloadPage();
      expect(opened, isTrue);
      expect(
        bridge.launchedUrls,
        [Uri.parse('https://viberemote.example.com')],
      );
    });
  });

  group('VibeUpdateDialog · Light & Dark all states', () {
    Future<void> pumpDialog(
      WidgetTester tester, {
      required VibeUpdateController controller,
      VibeGlassTheme glass = VibeGlassTheme.light,
      VoidCallback? onClose,
    }) async {
      tester.view.physicalSize = const Size(800, 760);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      await tester.pumpWidget(
        _wrapApp(
          glass: glass,
          child: VibeUpdateDialog(
            controller: controller,
            onClose: onClose,
          ),
        ),
      );
      await tester.pump();
    }

    testWidgets('renders checking, up_to_date, and available states (Light & Dark) without BackdropFilter',
        (tester) async {
      for (final glass in [VibeGlassTheme.light, VibeGlassTheme.dark]) {
        final bridge = _FakeUpdateBridge();
        final ctrl = VibeUpdateController(
          bridge: bridge,
          initialDelay: const Duration(hours: 1),
        );
        await ctrl.initialize();

        await pumpDialog(tester, controller: ctrl, glass: glass);
        expect(find.byType(BackdropFilter), findsNothing);
        expect(find.text('正在检查更新…'), findsOneWidget);

        // up_to_date
        bridge.emitEvent(_sampleEvent(phase: 'up_to_date'));
        await tester.pump();
        expect(find.text('已是最新版本'), findsOneWidget);
        expect(find.text('v1.5.13'), findsOneWidget);
        expect(find.byKey(VibeUpdateDialog.doneButtonKey), findsOneWidget);

        // available with notes
        bridge.emitEvent(_sampleEvent(phase: 'available'));
        await tester.pump();
        expect(find.text('发现新版本'), findsOneWidget);
        expect(find.text('v1.5.13 → v1.5.14'), findsOneWidget);
        expect(find.text('35 MB · 2026-12-08'), findsOneWidget);
        expect(find.text('新增应用内检查更新与一键自动升级重启'), findsOneWidget);

        await tester.tap(find.byKey(VibeUpdateDialog.downloadAndUpdateButtonKey));
        await tester.pump();
        expect(bridge.setCalls.last.$1, kVibeUpdateDownloadKey);

        // available with empty release notes falls back cleanly
        bridge.emitEvent(_sampleEvent(
          phase: 'available',
          releaseNotes: const [],
        ));
        await tester.pump();
        expect(find.text('包含稳定性改进与体验优化'), findsOneWidget);

        await tester.pumpWidget(const SizedBox.shrink());
        ctrl.dispose();
      }
    });

    testWidgets('renders downloading & verifying states and handles background/cancel actions',
        (tester) async {
      var closedCount = 0;
      final bridge = _FakeUpdateBridge();
      final ctrl = VibeUpdateController(
        bridge: bridge,
        initialDelay: const Duration(hours: 1),
      );
      try {
        await ctrl.initialize();

        bridge.emitEvent(_sampleEvent(
          phase: 'downloading',
          sizeBytes: 36700160,
          downloadedBytes: 18350080,
          speedBytesPerSec: 4194304,
        ));
        await pumpDialog(
          tester,
          controller: ctrl,
          onClose: () => closedCount++,
        );

        expect(find.text('正在下载新版本'), findsOneWidget);
        expect(find.text('50%'), findsOneWidget);
        expect(find.text('17.5 / 35.0 MB · 4.0 MB/s'), findsOneWidget);
        expect(find.text('下载完成后将自动验证安装包完整性与开发者签名'), findsOneWidget);

        await tester.tap(find.byKey(VibeUpdateDialog.cancelDownloadButtonKey));
        await tester.pump();
        expect(bridge.setCalls.last.$1, kVibeUpdateCancelKey);

        await tester.tap(find.byKey(VibeUpdateDialog.backgroundDownloadButtonKey));
        await tester.pump();
        expect(closedCount, 1);
        expect(ctrl.autoInstallOnReady, isFalse);

        // verifying disables cancel
        bridge.setCalls.clear();
        bridge.emitEvent(_sampleEvent(phase: 'verifying'));
        await tester.pump();
        expect(find.text('正在验证安装包安全性…'), findsOneWidget);
        await tester.tap(find.byKey(VibeUpdateDialog.cancelDownloadButtonKey));
        await tester.pump();
        expect(bridge.setCalls, isEmpty);
      } finally {
        await tester.pumpWidget(const SizedBox.shrink());
        ctrl.dispose();
      }
    });

    testWidgets(
        'renders ready_to_install, ACTIVE_CONNECTIONS confirmation, installing, and friendly error state',
        (tester) async {
      final bridge = _FakeUpdateBridge(
        portalUrl: 'https://viberemote.example.com',
      );
      final ctrl = VibeUpdateController(
        bridge: bridge,
        initialDelay: const Duration(hours: 1),
      );
      try {
        await ctrl.initialize();

        // ACTIVE_CONNECTIONS renders confirmation UI (NOT generic error)
        bridge.emitEvent(_sampleEvent(
          phase: 'error',
          errorCode: 'ACTIVE_CONNECTIONS',
          activeConnectionCount: 2,
        ));
        await pumpDialog(tester, controller: ctrl, glass: VibeGlassTheme.dark);
        expect(find.text('新版本已准备就绪'), findsOneWidget);
        expect(find.text('未能完成自动更新'), findsNothing);
        expect(
          find.byKey(VibeUpdateDialog.activeConnectionsNoticeKey),
          findsOneWidget,
        );
        expect(
          find.text('当前有 2 个远程连接进行中，安装更新将短暂断开，并在数秒后自动重启恢复。'),
          findsOneWidget,
        );

        await tester.tap(find.byKey(VibeUpdateDialog.installAndRestartButtonKey));
        await tester.pump();
        expect(bridge.setCalls.last.$1, kVibeUpdateInstallKey);
        expect(jsonDecode(bridge.setCalls.last.$2), {'forceDisconnect': true});

        // installing state
        bridge.emitEvent(_sampleEvent(phase: 'installing'));
        await tester.pump();
        expect(find.text('正在安装更新…'), findsOneWidget);
        expect(find.text('正在安装并重启…'), findsOneWidget);
        expect(find.byKey(VibeUpdateDialog.closeButtonKey), findsNothing);

        // error state must never leak raw engineer errorMessage
        bridge.emitEvent(_sampleEvent(
          phase: 'error',
          errorCode: 'INTEGRITY_CHECK_FAILED',
          errorMessage: 'codesign TeamIdentifier SHA-256 mismatch HTTP 403',
        ));
        await tester.pump();
        expect(find.text('未能完成自动更新'), findsOneWidget);
        expect(
          find.text('安装包安全校验未通过，为保护设备安全已取消更新，请重试或前往官网下载'),
          findsOneWidget,
        );
        expect(find.text('当前运行的 v1.5.13 未受任何影响，可继续正常使用。'), findsOneWidget);
        expect(find.textContaining('codesign'), findsNothing);
        expect(find.textContaining('TeamIdentifier'), findsNothing);
        expect(find.textContaining('SHA-256'), findsNothing);
        expect(find.textContaining('HTTP 403'), findsNothing);
        expect(find.byKey(VibeUpdateDialog.openPortalButtonKey), findsOneWidget);

        await tester.tap(find.byKey(VibeUpdateDialog.openPortalButtonKey));
        await tester.pump();
        expect(
          bridge.launchedUrls,
          [Uri.parse('https://viberemote.example.com')],
        );
      } finally {
        await tester.pumpWidget(const SizedBox.shrink());
        ctrl.dispose();
      }
    });

    testWidgets(
          'dismissing showVibeUpdateDialog via barrier tap during download disables auto-install on ready',
          (tester) async {
        tester.view.physicalSize = const Size(900, 760);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        final bridge = _FakeUpdateBridge();
        final ctrl = VibeUpdateController(
          bridge: bridge,
          initialDelay: const Duration(hours: 1),
        );
        try {
          await ctrl.initialize();
          bridge.emitEvent(_sampleEvent(phase: 'available'));

          await tester.pumpWidget(
            MaterialApp(
              theme: ThemeData(
                brightness: Brightness.light,
                extensions: const [VibeGlassTheme.light],
              ),
              home: Builder(
                builder: (ctx) => Scaffold(
                  body: Center(
                    child: ElevatedButton(
                      onPressed: () =>
                          showVibeUpdateDialog(ctx, controller: ctrl),
                      child: const Text('OPEN_DIALOG'),
                    ),
                  ),
                ),
              ),
            ),
          );

          await tester.tap(find.text('OPEN_DIALOG'));
          await tester.pumpAndSettle();
          expect(find.byKey(VibeUpdateDialog.dialogKey), findsOneWidget);

          // User starts download with autoInstallOnReady = true
          await tester
              .tap(find.byKey(VibeUpdateDialog.downloadAndUpdateButtonKey));
          await tester.pump();
          expect(ctrl.autoInstallOnReady, isTrue);

          bridge.emitEvent(_sampleEvent(
            phase: 'downloading',
            sizeBytes: 36700160,
            downloadedBytes: 18350080,
            speedBytesPerSec: 4194304,
          ));
          await tester.pump();

          // Tap outside on the modal barrier (top-left corner outside 428px dialog)
          await tester.tapAt(const Offset(12, 12));
          await tester.pumpAndSettle();
          expect(find.byKey(VibeUpdateDialog.dialogKey), findsNothing);
          expect(ctrl.autoInstallOnReady, isFalse);

          // When download finishes in background, must NOT auto-trigger installUpdate
          bridge.setCalls.clear();
          bridge.emitEvent(_sampleEvent(
            phase: 'ready_to_install',
            activeConnectionCount: 0,
          ));
          await tester.pump();
          expect(
            bridge.setCalls.where((c) => c.$1 == kVibeUpdateInstallKey),
            isEmpty,
          );
        } finally {
          await tester.pumpWidget(const SizedBox.shrink());
          ctrl.dispose();
        }
    });
  });

  group('VibeUpdateBanner & Workbench / Local Settings touchpoints', () {
    testWidgets('renders VibeUpdateBanner and fires view/dismiss callbacks',
        (tester) async {
      var viewed = 0;
      var dismissed = 0;
      final state = VibeUpdateState.fromJson(_sampleEvent(phase: 'available'));

      await tester.pumpWidget(
        _wrapApp(
          child: SizedBox(
            width: 680,
            child: VibeUpdateBanner(
              state: state,
              onViewUpdate: () => viewed++,
              onDismiss: () => dismissed++,
            ),
          ),
        ),
      );
      await tester.pump();

      expect(find.byKey(VibeUpdateBanner.bannerKey), findsOneWidget);
      expect(find.text('发现新版本'), findsOneWidget);
      expect(find.text('v1.5.14'), findsOneWidget);
      expect(find.text('· 35 MB'), findsOneWidget);
      expect(find.text('查看更新'), findsOneWidget);

      await tester.tap(find.byKey(VibeUpdateBanner.actionButtonKey));
      await tester.tap(find.byKey(VibeUpdateBanner.dismissButtonKey));
      await tester.pump();
      expect(viewed, 1);
      expect(dismissed, 1);
    });

    testWidgets('shows sidebar glow dot & top banner in VibeHomeWorkbenchView',
        (tester) async {
      tester.view.physicalSize = const Size(1120, 720);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      var opened = 0;
      var dismissed = 0;
      final state = VibeUpdateState.fromJson(_sampleEvent(phase: 'available'));

      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData(
            brightness: Brightness.light,
            extensions: const [VibeGlassTheme.light],
          ),
          home: VibeHomeWorkbenchView(
            devices: const [],
            serverTime: 1700000080,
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
            updateState: state,
            showSettingsUpdateDot: true,
            showUpdateBanner: true,
            onOpenUpdateDialog: () => opened++,
            onDismissUpdateBanner: () => dismissed++,
          ),
        ),
      );
      await tester.pump();

      expect(
        find.byKey(const ValueKey('vibe-sidebar-settings-update-dot')),
        findsOneWidget,
      );
      expect(find.byKey(VibeUpdateBanner.bannerKey), findsOneWidget);

      await tester.tap(find.byKey(VibeUpdateBanner.actionButtonKey));
      await tester.tap(find.byKey(VibeUpdateBanner.dismissButtonKey));
      await tester.pump();
      expect(opened, 1);
      expect(dismissed, 1);
    });

    testWidgets('renders all 5 update states in VibeLocalSettingsView version row',
        (tester) async {
      tester.view.physicalSize = const Size(960, 1080);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      var checkClicks = 0;
      var openClicks = 0;
      VibeUpdateState? updateState = const VibeUpdateState(
        phase: VibeUpdatePhase.idle,
        currentVersion: '1.5.13',
      );

      late StateSetter outerSetState;
      await tester.pumpWidget(
        StatefulBuilder(
          builder: (context, setState) {
            outerSetState = setState;
            return _wrapApp(
              child: VibeLocalSettingsView(
                snapshot: const VibeLocalSettingsSnapshot(
                  allowIncoming: true,
                  privacyAutoMute: false,
                  defaultPrivacyMode: false,
                  defaultLockAfterSessionEnd: false,
                  keepAwakeWhenIdle: false,
                  gatewayHost: 'vr.example.test:9443',
                  wssEnabled: true,
                  svcStatus: SvcStatus.ready,
                  appVersion: '1.5.13',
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
                updateState: updateState,
                onCheckForUpdates: () => checkClicks++,
                onOpenUpdateDialog: () => openClicks++,
              ),
            );
          },
        ),
      );
      await tester.pump();

      // 1. Default idle state
      expect(find.text('macOS Apple Silicon · 专注办公'), findsNothing);
      expect(find.byKey(VibeLocalSettingsView.checkUpdateButtonKey), findsOneWidget);
      expect(find.text('检查更新'), findsOneWidget);
      await tester.ensureVisible(
        find.byKey(VibeLocalSettingsView.checkUpdateButtonKey),
      );
      await tester.tap(find.byKey(VibeLocalSettingsView.checkUpdateButtonKey));
      await tester.pump();
      expect(checkClicks, 1);

      // 2. Checking state
      outerSetState(() {
        updateState = VibeUpdateState.fromJson(_sampleEvent(phase: 'checking'));
      });
      await tester.pump();
      expect(find.text('检查中…'), findsOneWidget);

      // 3. Up-to-date state
      outerSetState(() {
        updateState = VibeUpdateState.fromJson(_sampleEvent(phase: 'up_to_date'));
      });
      await tester.pump();
      expect(find.text('已是最新版本'), findsOneWidget);
      expect(find.text('重新检查'), findsOneWidget);

      // 4. Available state
      outerSetState(() {
        updateState = VibeUpdateState.fromJson(_sampleEvent(phase: 'available'));
      });
      await tester.pump();
      expect(find.text('新版本 v1.5.14 可用'), findsOneWidget);
      expect(find.text('立即更新'), findsOneWidget);
      await tester.tap(find.byKey(VibeLocalSettingsView.openUpdateButtonKey));
      await tester.pump();
      expect(openClicks, 1);

      // 5. Downloading state
      outerSetState(() {
        updateState = VibeUpdateState.fromJson(_sampleEvent(
          phase: 'downloading',
          sizeBytes: 36700160,
          downloadedBytes: 18350080,
        ));
      });
      await tester.pump();
      expect(find.text('50%'), findsOneWidget);
      expect(find.text('查看进度'), findsOneWidget);
    });

    test(
        'ensureMainWindowRegisteredForNativeWake re-registers hidden main window before menu bar update check',
        () async {
      final manager = rustDeskWinManager;
      final savedActive = Set<int>.from(manager.getActiveWindows());
      var notifications = 0;
      Future<void> onActiveChanged() async {
        notifications++;
      }

      manager.registerActiveWindowListener(onActiveChanged);
      addTearDown(() async {
        manager.unregisterActiveWindowListener(onActiveChanged);
        for (final id in Set<int>.from(manager.getActiveWindows())) {
          await manager.unregisterActiveWindow(id);
        }
        for (final id in savedActive) {
          await manager.registerActiveWindow(id);
        }
      });

      // Simulate: main window hidden via red close button while remote window 1 is open
      await manager.registerActiveWindow(1);
      await manager.unregisterActiveWindow(kMainWindowId);
      expect(manager.getActiveWindows().contains(kMainWindowId), isFalse);
      notifications = 0;

      // Native menu bar wakes main window -> must re-register kMainWindowId
      await ensureMainWindowRegisteredForNativeWake(winManager: manager);
      expect(manager.getActiveWindows().contains(kMainWindowId), isTrue);
      expect(notifications, 1);

      // Closing last remote window must NOT leave active windows empty
      await manager.unregisterActiveWindow(1);
      expect(manager.getActiveWindows(), contains(kMainWindowId));

      // Calling again when already registered is a no-op
      notifications = 0;
      await ensureMainWindowRegisteredForNativeWake(winManager: manager);
      expect(notifications, 0);
    });
  });

  group('V1.1 Titlebar entry, piggyback release hint & native notification', () {
    test('VibeUpdateController handles server release hints with anti-downgrade & dedup',
        () async {
      var now = DateTime.utc(2026, 12, 8, 10, 0, 0);
      final bridge = _FakeUpdateBridge(appVersion: '1.5.14');
      final ctrl = VibeUpdateController(
        bridge: bridge,
        clock: () => now,
        initialDelay: const Duration(hours: 1),
      );
      addTearDown(ctrl.dispose);
      await ctrl.initialize();
      bridge.setCalls.clear();

      // Same or older version hint is ignored (anti-downgrade)
      ctrl.onServerReleaseHint(version: '1.5.14', buildNumber: 0);
      ctrl.onServerReleaseHint(version: '1.5.13', buildNumber: 99);
      await Future<void>.delayed(Duration.zero);
      expect(bridge.setCalls, isEmpty);

      // Newer version triggers immediate silent check
      ctrl.onServerReleaseHint(version: '1.5.15', buildNumber: 83);
      await Future<void>.delayed(Duration.zero);
      expect(bridge.setCalls.length, 1);
      expect(bridge.setCalls.single.$1, kVibeUpdateCheckKey);
      expect(jsonDecode(bridge.setCalls.single.$2), {'manual': false});

      // Repeated 12s polls with same hint are deduplicated within 65s cooldown
      now = now.add(const Duration(seconds: 20));
      ctrl.onServerReleaseHint(version: '1.5.15', buildNumber: 83);
      await Future<void>.delayed(Duration.zero);
      expect(bridge.setCalls.length, 1);

      // Resume debounce uses 10 minutes instead of 6 hours
      now = now.add(const Duration(minutes: 5));
      await ctrl.onAppResumed();
      expect(bridge.setCalls.length, 1);

      now = now.add(const Duration(minutes: 6));
      await ctrl.onAppResumed();
      expect(bridge.setCalls.length, 2);
    });

    test(
        'onServerReleaseHint recovers from Rust 10s dedup collision, CDN 60s lag, and transient errors',
        () async {
      var now = DateTime.utc(2026, 12, 8, 10, 0, 0);
      final bridge = _FakeUpdateBridge(appVersion: '1.5.14');
      final ctrl = VibeUpdateController(
        bridge: bridge,
        clock: () => now,
        initialDelay: const Duration(hours: 1),
      );
      addTearDown(ctrl.dispose);
      await ctrl.initialize();
      bridge.setCalls.clear();

      // 1) Startup silent check just ran 7s ago (< 12s gap / Rust 10s dedup window)
      await ctrl.checkForUpdates(manual: false);
      bridge.emitEvent(_sampleEvent(
        phase: 'up_to_date',
        currentVersion: '1.5.14',
        currentBuild: 82,
        latestVersion: '1.5.14',
        latestBuild: 82,
      ));
      expect(bridge.setCalls.length, 1);

      now = now.add(const Duration(seconds: 7));
      ctrl.onServerReleaseHint(version: '1.5.15', buildNumber: 83);
      await Future<void>.delayed(Duration.zero);
      // Deferred without locking `_lastHintedReleaseKey`
      expect(bridge.setCalls.length, 1);

      // Next 12s poll clears the 12s gap -> triggers check immediately
      now = now.add(const Duration(seconds: 12));
      ctrl.onServerReleaseHint(version: '1.5.15', buildNumber: 83);
      await Future<void>.delayed(Duration.zero);
      expect(bridge.setCalls.length, 2);

      // 2) CDN edge PoP returns stale 1.5.14 (up_to_date) -> suppressed within 65s
      bridge.emitEvent(_sampleEvent(
        phase: 'up_to_date',
        currentVersion: '1.5.14',
        currentBuild: 82,
        latestVersion: '1.5.14',
        latestBuild: 82,
      ));
      now = now.add(const Duration(seconds: 40));
      ctrl.onServerReleaseHint(version: '1.5.15', buildNumber: 83);
      await Future<void>.delayed(Duration.zero);
      expect(bridge.setCalls.length, 2);

      // After >65s cooldown -> auto-retries and heals stale CDN / transient error
      now = now.add(const Duration(seconds: 30));
      ctrl.onServerReleaseHint(version: '1.5.15', buildNumber: 83);
      await Future<void>.delayed(Duration.zero);
      expect(bridge.setCalls.length, 3);

      // Transient network error also self-heals after 65s cooldown
      bridge.emitEvent(_sampleEvent(
        phase: 'error',
        errorCode: 'NETWORK_ERROR',
      ));
      now = now.add(const Duration(seconds: 70));
      ctrl.onServerReleaseHint(version: '1.5.15', buildNumber: 83);
      await Future<void>.delayed(Duration.zero);
      expect(bridge.setCalls.length, 4);

      // 3) Once target release actually loads into `available`, future polls short-circuit permanently
      bridge.emitEvent(_sampleEvent(
        phase: 'available',
        currentVersion: '1.5.14',
        currentBuild: 82,
        latestVersion: '1.5.15',
        latestBuild: 83,
      ));
      now = now.add(const Duration(minutes: 5));
      ctrl.onServerReleaseHint(version: '1.5.15', buildNumber: 83);
      await Future<void>.delayed(Duration.zero);
      expect(bridge.setCalls.length, 4);

      // 4) Terminal UNSUPPORTED_MACOS for a newer release also short-circuits after first check
      ctrl.onServerReleaseHint(version: '1.6.0', buildNumber: 100);
      await Future<void>.delayed(Duration.zero);
      expect(bridge.setCalls.length, 5);

      bridge.emitEvent(_sampleEvent(
        phase: 'error',
        errorCode: 'UNSUPPORTED_MACOS',
        minMacOS: 'macOS 15.0+',
        currentVersion: '1.5.14',
        currentBuild: 82,
        latestVersion: '1.6.0',
        latestBuild: 100,
      ));
      now = now.add(const Duration(minutes: 5));
      ctrl.onServerReleaseHint(version: '1.6.0', buildNumber: 100);
      await Future<void>.delayed(Duration.zero);
      expect(bridge.setCalls.length, 5);

      // 5) Server rolls back to currently installed version (1.5.14+82):
      //    triggers one silent recheck, then converges to up_to_date and stays silent.
      bridge.emitEvent(_sampleEvent(
        phase: 'available',
        currentVersion: '1.5.14',
        currentBuild: 82,
        latestVersion: '1.5.15',
        latestBuild: 83,
      ));
      now = now.add(const Duration(seconds: 20));
      ctrl.onServerReleaseHint(version: '1.5.14', buildNumber: 82);
      await Future<void>.delayed(Duration.zero);
      expect(bridge.setCalls.length, 6);

      bridge.emitEvent(_sampleEvent(
        phase: 'up_to_date',
        currentVersion: '1.5.14',
        currentBuild: 82,
        latestVersion: '1.5.14',
        latestBuild: 82,
      ));
      expect(ctrl.hasUpdateAvailable, isFalse);

      // Subsequent polls with rolled-back version remain permanently silent
      now = now.add(const Duration(minutes: 5));
      ctrl.onServerReleaseHint(version: '1.5.14', buildNumber: 82);
      await Future<void>.delayed(Duration.zero);
      expect(bridge.setCalls.length, 6);
    });

    test('dispatches macOS notification once per version and respects manual/skip/persistence',
        () async {
      final bridge = _FakeUpdateBridge(
        appVersion: '1.5.14',
        initialLocalOptions: {
          kVibeUpdateLastNotifiedOptionKey: '1.5.14+82',
        },
      );
      final ctrl = VibeUpdateController(
        bridge: bridge,
        initialDelay: const Duration(hours: 1),
      );
      addTearDown(ctrl.dispose);
      await ctrl.initialize();

      // Already-notified version after restart does not re-notify
      bridge.emitEvent(_sampleEvent(
        phase: 'available',
        manual: false,
        latestVersion: '1.5.14',
        latestBuild: 82,
      ));
      await Future<void>.delayed(Duration.zero);
      expect(bridge.notifications, isEmpty);

      // Manual check does NOT fire background OS notification
      bridge.emitEvent(_sampleEvent(
        phase: 'available',
        manual: true,
        latestVersion: '1.5.15',
        latestBuild: 83,
      ));
      await Future<void>.delayed(Duration.zero);
      expect(bridge.notifications, isEmpty);

      // Skipped version does NOT fire OS notification
      bridge.emitEvent(_sampleEvent(
        phase: 'available',
        manual: false,
        latestVersion: '1.5.15',
        latestBuild: 83,
        skippedVersion: '1.5.15',
      ));
      await Future<void>.delayed(Duration.zero);
      expect(bridge.notifications, isEmpty);

      // Fresh silent available release fires once & persists key
      bridge.emitEvent(_sampleEvent(
        phase: 'available',
        manual: false,
        latestVersion: '1.5.15',
        latestBuild: 83,
      ));
      await Future<void>.delayed(Duration.zero);
      expect(bridge.notifications.length, 1);
      expect(bridge.notifications.single.version, '1.5.15+83');
      expect(bridge.notifications.single.onlyWhenBackground, isTrue);
      expect(
        bridge.localOptions[kVibeUpdateLastNotifiedOptionKey],
        '1.5.15+83',
      );

      // Subsequent event for same release does not duplicate notification
      bridge.emitEvent(_sampleEvent(
        phase: 'ready_to_install',
        manual: false,
        latestVersion: '1.5.15',
        latestBuild: 83,
      ));
      await Future<void>.delayed(Duration.zero);
      expect(bridge.notifications.length, 1);
    });

    test('VrDevicesResponse & VibeDevicesController parse and forward latest_release hint',
        () async {
      final parsed = VrDevicesResponse.tryParseJson(jsonEncode({
        'devices': [
          {'id': '123456789', 'online': true, 'alias': 'Work-Mac'},
        ],
        'ttl_seconds': 90,
        'server_time': 1700000100,
        'latest_release': {'version': '1.5.15', 'build_number': 83},
      }));
      expect(parsed, isNotNull);
      expect(
        parsed!.latestRelease,
        const VibeReleaseHint(version: '1.5.15', buildNumber: 83),
      );

      final hints = <VibeReleaseHint>[];
      final devicesCtrl = VibeDevicesController(
        fetchVrDevices: () async => parsed,
        queryHbbsOnlines: (_) async {},
        loadLocalPeers: () {},
        getWssEnabled: () async => true,
        getIsLoggedIn: () => true,
        getMyId: () => '999888777',
        getAbPeers: () => const [],
        getFavPeers: () => const [],
        getRecentPeers: () => const [],
        onReleaseHint: hints.add,
      );
      addTearDown(devicesCtrl.dispose);

      await devicesCtrl.refresh();
      expect(hints, [const VibeReleaseHint(version: '1.5.15', buildNumber: 83)]);
      expect(
        devicesCtrl.latestReleaseHint,
        const VibeReleaseHint(version: '1.5.15', buildNumber: 83),
      );
    });

    testWidgets(
        'VibeHomeWorkbenchView titlebar update control renders all 5 adaptive states next to theme/settings',
        (tester) async {
      tester.view.physicalSize = const Size(1180, 720);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      var checkClicks = 0;
      var openClicks = 0;
      VibeUpdateState state = const VibeUpdateState(
        phase: VibeUpdatePhase.idle,
        currentVersion: '1.5.14',
      );
      late StateSetter outerSetState;

      await tester.pumpWidget(
        StatefulBuilder(
          builder: (context, setState) {
            outerSetState = setState;
            return MaterialApp(
              theme: ThemeData(
                brightness: Brightness.light,
                extensions: const [VibeGlassTheme.light],
              ),
              home: VibeHomeWorkbenchView(
                devices: const [],
                serverTime: 1700000080,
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
                updateState: state,
                onCheckForUpdates: () => checkClicks++,
                onOpenUpdateDialog: () => openClicks++,
              ),
            );
          },
        ),
      );
      await tester.pump();

      final updateBtnFinder =
          find.byKey(const ValueKey('vibe-titlebar-update-button'));
      final themeBtnFinder =
          find.byKey(const ValueKey('vibe-theme-toggle-button'));
      expect(updateBtnFinder, findsOneWidget);
      expect(themeBtnFinder, findsOneWidget);
      // Positioned directly to the left of the theme toggle button
      expect(
        tester.getRect(updateBtnFinder).right,
        lessThan(tester.getRect(themeBtnFinder).left),
      );

      // 1. Idle -> tap triggers manual check
      await tester.tap(updateBtnFinder);
      await tester.pump();
      expect(checkClicks, 1);

      // 2. Checking -> shows spinner inside 30x30 button
      outerSetState(() {
        state = VibeUpdateState.fromJson(_sampleEvent(phase: 'checking'));
      });
      await tester.pump();
      expect(
        find.descendant(
          of: updateBtnFinder,
          matching: find.byType(CircularProgressIndicator),
        ),
        findsOneWidget,
      );

      // 3. Available -> expands into brand version pill and opens dialog on tap
      outerSetState(() {
        state = VibeUpdateState.fromJson(
          _sampleEvent(phase: 'available', latestVersion: '1.5.15'),
        );
      });
      await tester.pump();
      expect(
        find.descendant(of: updateBtnFinder, matching: find.text('v1.5.15')),
        findsOneWidget,
      );
      await tester.tap(updateBtnFinder);
      await tester.pump();
      expect(openClicks, 1);

      // 4. Downloading -> shows percentage pill
      outerSetState(() {
        state = VibeUpdateState.fromJson(_sampleEvent(
          phase: 'downloading',
          sizeBytes: 36700160,
          downloadedBytes: 18350080,
        ));
      });
      await tester.pump();
      expect(
        find.descendant(of: updateBtnFinder, matching: find.text('50%')),
        findsOneWidget,
      );

      // 5. Ready to install -> shows mint restart pill
      outerSetState(() {
        state = VibeUpdateState.fromJson(_sampleEvent(phase: 'ready_to_install'));
      });
      await tester.pump();
      expect(
        find.descendant(of: updateBtnFinder, matching: find.text('重启更新')),
        findsOneWidget,
      );
      await tester.tap(updateBtnFinder);
      await tester.pump();
      expect(openClicks, 2);
    });

    test('concurrent initialize() callers await the same in-flight hydration',
        () async {
      final portalCompleter = Completer<String>();
      final bridge = _FakeUpdateBridge(
        initialStateJson: jsonEncode(_sampleEvent(phase: 'available')),
      )..portalUrlCompleter = portalCompleter;

      final ctrl = VibeUpdateController(
        bridge: bridge,
        initialDelay: const Duration(hours: 1),
      );
      addTearDown(ctrl.dispose);

      // Simulate initState() kicking off initialize() without awaiting,
      // followed immediately by cold-start native notification wake awaiting it.
      final firstInit = ctrl.initialize();
      var secondResolved = false;
      final secondInit = ctrl.initialize().then((_) {
        secondResolved = true;
      });

      await Future<void>.delayed(Duration.zero);
      expect(secondResolved, isFalse);
      expect(ctrl.isSupported, isFalse);

      portalCompleter.complete('https://viberemote.example.com');
      await Future.wait([firstInit, secondInit]);

      expect(secondResolved, isTrue);
      expect(ctrl.isSupported, isTrue);
      expect(ctrl.state.effectivePhase, VibeUpdatePhase.available);
    });
  });
}
