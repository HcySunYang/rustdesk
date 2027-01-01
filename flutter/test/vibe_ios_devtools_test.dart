import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_hbb/common/vibe_glass/vibe_glass_menu.dart';
import 'package:flutter_hbb/common/vibe_glass/vibe_glass_theme.dart';
import 'package:flutter_hbb/common/vibe_l10n/vibe_l10n.dart';
import 'package:flutter_hbb/common/vibe_port_forward_controller.dart';
import 'package:flutter_hbb/mobile/pages/file_manager_page.dart';
import 'package:flutter_hbb/mobile/pages/terminal_page.dart';
import 'package:flutter_hbb/mobile/pages/vibe_ios_port_forward_sheet.dart';
import 'package:flutter_hbb/models/file_model.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:uuid/uuid.dart';

class _FakePortForwardAdapter implements VibePortForwardSessionAdapter {
  final List<VibePortForwardEntry> saved = <VibePortForwardEntry>[];
  int startedSessions = 0;
  int closedSessions = 0;

  @override
  List<VibePortForwardEntry> loadSavedEntries(String peerId) =>
      List<VibePortForwardEntry>.unmodifiable(saved);

  @override
  bool isMuxEnabled() => false;

  @override
  Future<Stream<VibePortForwardStreamEvent>> startIsolatedTunnelSession({
    required UuidValue sessionId,
    required String peerId,
    required bool forceRelay,
    required String password,
    required bool isSharedPassword,
    required String? connToken,
    required String loginMethod,
    VibePortForwardEntry? initialEntry,
  }) async {
    startedSessions++;
    if (initialEntry != null &&
        !saved.any((e) => e.localPort == initialEntry.localPort)) {
      saved.add(initialEntry);
    }
    final controller = StreamController<VibePortForwardStreamEvent>();
    return controller.stream;
  }

  @override
  Future<void> addPortForward({
    required UuidValue sessionId,
    required int localPort,
    required String remoteHost,
    required int remotePort,
  }) async {
    saved.removeWhere((e) => e.localPort == localPort);
    saved.add(
      VibePortForwardEntry(
        localPort: localPort,
        remoteHost: remoteHost,
        remotePort: remotePort,
      ),
    );
  }

  @override
  Future<void> removePortForward({
    required UuidValue sessionId,
    required int localPort,
  }) async {
    saved.removeWhere((e) => e.localPort == localPort);
  }

  @override
  Future<void> removeSavedPortForward({
    required String peerId,
    required int localPort,
  }) async {
    saved.removeWhere((e) => e.localPort == localPort);
  }

  @override
  Future<void> closeSession({required UuidValue sessionId}) async {
    closedSessions++;
  }
}

Widget _wrapGlassApp(
  Widget child, {
  Brightness brightness = Brightness.light,
  Size surfaceSize = const Size(393, 852),
}) {
  final isDark = brightness == Brightness.dark;
  return MediaQuery(
    data: MediaQueryData(size: surfaceSize),
    child: MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        brightness: brightness,
        useMaterial3: true,
        extensions: [isDark ? VibeGlassTheme.dark : VibeGlassTheme.light],
      ),
      home: child,
    ),
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  tearDown(() {
    VibeL10n.setTestLocale(null);
  });

  group('iOS in-app Safari URL allowlist (IOS-7)', () {
    test('allows loopback 127.0.0.1:<port> HTTP and valid HTTPS URLs', () {
      const allowed = [
        'http://127.0.0.1:3000',
        'http://127.0.0.1:5173/dashboard?tab=live#top',
        'http://127.0.0.1:1',
        'http://127.0.0.1:65535',
        'https://example.com',
        'https://sub.example.com:8443/preview?x=1',
      ];
      for (final raw in allowed) {
        final uri = parseAllowedVibeIosSafariUri(raw);
        expect(uri, isNotNull, reason: 'Expected $raw to be allowed');
        expect(isVibeIosSafariUrlAllowed(uri!), isTrue);
      }
    });

    test('blocks non-loopback HTTP, missing/invalid port, userinfo and non-HTTP schemes', () {
      const blocked = [
        '',
        'http://127.0.0.1',
        'http://127.0.0.1:0',
        'http://127.0.0.1:70000',
        'http://localhost:3000',
        'http://192.168.1.20:3000',
        'http://example.com:8080',
        'http://user:pass@127.0.0.1:3000',
        'https://user:pass@example.com/app',
        'javascript:alert(1)',
        'file:///etc/passwd',
        'data:text/html,<h1>hi</h1>',
        'ftp://127.0.0.1:21',
        'tel:+1234567890',
      ];
      for (final raw in blocked) {
        expect(
          parseAllowedVibeIosSafariUri(raw),
          isNull,
          reason: 'Expected $raw to be blocked',
        );
      }
    });

    test('launchVibeIosInAppSafari invokes ios_host channel only for allowlisted URLs', () async {
      final calls = <MethodCall>[];
      const channel = MethodChannel('viberemote/ios_host');
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
        calls.add(call);
        return true;
      });
      addTearDown(() {
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(channel, null);
      });

      final blockedOk = await launchVibeIosInAppSafari(
        Uri.parse('http://192.168.1.10:3000'),
        channel: channel,
      );
      expect(blockedOk, isFalse);
      expect(calls, isEmpty);

      final allowedOk = await launchVibeIosInAppSafari(
        Uri.parse('http://127.0.0.1:5173'),
        channel: channel,
      );
      expect(allowedOk, isTrue);
      expect(calls.length, 1);
      expect(calls.first.method, 'vibeIosOpenInAppSafari');
      expect(calls.first.arguments, {'url': 'http://127.0.0.1:5173'});
    });
  });

  group('VibeIosPortForwardSheet (P05 Panel 1)', () {
    testWidgets('toggles preset, previews via in-app Safari, adds/removes custom port with zero overflow in ZH/EN',
        (tester) async {
      final adapter = _FakePortForwardAdapter();
      final openedUris = <Uri>[];
      final controller = VibePortForwardTunnelController(
        peerId: '128490317',
        adapter: adapter,
        urlLauncher: (uri) async {
          openedUris.add(uri);
          return true;
        },
      );
      addTearDown(controller.dispose);

      for (final locale in [VibeLocale.zhCn, VibeLocale.en]) {
        VibeL10n.setTestLocale(locale);
        tester.view.physicalSize = const Size(393, 852);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        await tester.pumpWidget(
          _wrapGlassApp(
            Scaffold(
              body: Align(
                alignment: Alignment.bottomCenter,
                child: VibeIosPortForwardSheet(
                  controller: controller,
                  deviceTitle: 'Work MacBook Pro',
                  onClose: () {},
                ),
              ),
            ),
            brightness:
                locale == VibeLocale.en ? Brightness.dark : Brightness.light,
          ),
        );
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        expect(find.byKey(VibeIosPortForwardSheet.sheetKey), findsOneWidget);
      }

      // Click "Start & Open" on Vite 5173 -> starts isolated tunnel & opens 127.0.0.1:5173.
      await tester.tap(
        find.byKey(VibeIosPortForwardSheet.presetPreviewButtonKey(5173)),
      );
      await tester.pumpAndSettle();
      expect(adapter.startedSessions, 1);
      expect(controller.isPresetActive(5173), isTrue);
      expect(openedUris, [Uri.parse('http://127.0.0.1:5173')]);

      // Invalid custom port shows inline validation error.
      await tester.enterText(
        find.byKey(VibeIosPortForwardSheet.customInputKey),
        '99999',
      );
      await tester.tap(find.byKey(VibeIosPortForwardSheet.customAddButtonKey));
      await tester.pumpAndSettle();
      expect(
        find.byKey(VibeIosPortForwardSheet.customValidationErrorKey),
        findsOneWidget,
      );

      // Valid custom mapping 4000:3001 adds entry and allows delete.
      await tester.enterText(
        find.byKey(VibeIosPortForwardSheet.customInputKey),
        '4000:3001',
      );
      await tester.tap(find.byKey(VibeIosPortForwardSheet.customAddButtonKey));
      await tester.pumpAndSettle();
      expect(
        find.byKey(VibeIosPortForwardSheet.customPreviewButtonKey(4000)),
        findsOneWidget,
      );

      await tester.tap(
        find.byKey(VibeIosPortForwardSheet.customRemoveButtonKey(4000)),
      );
      await tester.pumpAndSettle();
      expect(
        find.byKey(VibeIosPortForwardSheet.customPreviewButtonKey(4000)),
        findsNothing,
      );
    });
  });

  group('VibeIosFileTransferSurface (P05 Panel 2)', () {
    test('resolveVibeIosUniqueFilePath appends numeric suffix on collision', () async {
      final tmp = await Directory.systemTemp.createTemp('vibe_ios_ft_test_');
      addTearDown(() => tmp.delete(recursive: true));

      final first = await resolveVibeIosUniqueFilePath(
        directoryPath: tmp.path,
        fileName: 'report.pdf',
      );
      expect(first.endsWith('report.pdf'), isTrue);
      await File(first).writeAsString('v1');

      final second = await resolveVibeIosUniqueFilePath(
        directoryPath: tmp.path,
        fileName: 'report.pdf',
      );
      expect(second.endsWith('report (1).pdf'), isTrue);
    });

    test('P1-1: resolveVibeIosCompletedDownloadFilePath handles sendFiles dir, loadLastJob file, and skips directories',
        () async {
      final tmp = await Directory.systemTemp.createTemp('vibe_ios_dl_test_');
      addTearDown(() => tmp.delete(recursive: true));

      final downloadedFile = File('${tmp.path}/build.log');
      await downloadedFile.writeAsString('ok');
      final downloadedDir = Directory('${tmp.path}/exported_folder');
      await downloadedDir.create();

      // Case 1: FileController.sendFiles sets job.to to destination directory.
      final sendFilesJob = JobProgress()
        ..id = 21
        ..fileName = 'build.log'
        ..isRemoteToLocal = true
        ..to = tmp.path
        ..state = JobState.done;
      expect(
        resolveVibeIosCompletedDownloadFilePath(sendFilesJob),
        downloadedFile.path,
      );

      // Case 2: loadLastJob sets job.to to the full destination file path.
      final loadLastJob = JobProgress()
        ..id = 22
        ..fileName = 'build.log'
        ..isRemoteToLocal = true
        ..to = downloadedFile.path
        ..state = JobState.done;
      expect(
        resolveVibeIosCompletedDownloadFilePath(loadLastJob),
        downloadedFile.path,
      );

      // Case 3: Folder download resolves to a directory, never shareable as file.
      final folderDownloadJob = JobProgress()
        ..id = 23
        ..fileName = 'exported_folder'
        ..isRemoteToLocal = true
        ..to = tmp.path
        ..state = JobState.done;
      expect(
        resolveVibeIosCompletedDownloadFilePath(folderDownloadJob),
        isNull,
      );
    });

    test('P1-2: cancelAndRemoveVibeIosTransferJob cancels backend and removes job from table even on error',
        () async {
      final jobA = JobProgress()
        ..id = 31
        ..fileName = 'archive.zip'
        ..state = JobState.inProgress;
      final jobB = JobProgress()
        ..id = 32
        ..fileName = 'paused.bin'
        ..state = JobState.paused;
      final table = <JobProgress>[jobA, jobB];
      final cancelledIds = <int>[];
      var refreshCalls = 0;

      await cancelAndRemoveVibeIosTransferJob(
        job: jobA,
        cancelBackendJob: (id) async => cancelledIds.add(id),
        jobTable: table,
        refreshTable: () => refreshCalls++,
      );
      expect(cancelledIds, [31]);
      expect(table, [jobB]);
      expect(refreshCalls, 1);

      await expectLater(
        cancelAndRemoveVibeIosTransferJob(
          job: jobB,
          cancelBackendJob: (_) async => throw StateError('disconnected'),
          jobTable: table,
          refreshTable: () => refreshCalls++,
        ),
        throwsStateError,
      );
      expect(table, isEmpty);
      expect(refreshCalls, 2);
    });

    test('P2-1: local import toast copy is distinct from remote transfer queue toast in ZH and EN', () {
      for (final locale in [VibeLocale.zhCn, VibeLocale.en]) {
        VibeL10n.setTestLocale(locale);
        final localMsg = VibeL10n.current.iosFtImportedLocalToast(2);
        final queueMsg = VibeL10n.current.iosFtQueuedTransferToast(2);
        expect(localMsg, isNot(queueMsg));
        expect(localMsg.contains('2'), isTrue);
      }
    });

    testWidgets('renders Remote/Local switch, breadcrumbs, multi-select bar and collapsible resume queue cleanly in ZH/EN',
        (tester) async {
      tester.view.physicalSize = const Size(393, 852);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final tmp = Directory.systemTemp.createTempSync('vibe_ios_ft_ui_');
      addTearDown(() => tmp.deleteSync(recursive: true));
      final downloadedScreenshot = File('${tmp.path}/screenshot.png');
      downloadedScreenshot.writeAsStringSync('png');
      final downloadedFolder = Directory('${tmp.path}/folder_pkg');
      downloadedFolder.createSync();

      final folderEntry = Entry()
        ..entryType = 1
        ..name = 'viberemote'
        ..path = '/Users/dev/viberemote';
      final fileEntry = Entry()
        ..entryType = 4
        ..name = 'main.rs'
        ..path = '/Users/dev/main.rs'
        ..size = 4200
        ..modifiedTime = 1735000000;

      final pausedJob = JobProgress()
        ..id = 11
        ..fileName = 'build-artifact.tar.gz'
        ..isRemoteToLocal = true
        ..totalSize = 10000
        ..finishedSize = 4000
        ..state = JobState.paused;
      // Mirrors FileController.sendFiles: job.to is the local directory path.
      final doneDownloadJob = JobProgress()
        ..id = 12
        ..fileName = 'screenshot.png'
        ..isRemoteToLocal = true
        ..to = tmp.path
        ..totalSize = 2048
        ..finishedSize = 2048
        ..state = JobState.done;
      // Folder download should not render a share button.
      final doneFolderJob = JobProgress()
        ..id = 13
        ..fileName = 'folder_pkg'
        ..isRemoteToLocal = true
        ..to = tmp.path
        ..totalSize = 4096
        ..finishedSize = 4096
        ..state = JobState.done;

      var showLocal = false;
      var queueExpanded = false;
      var resumedId = -1;
      var sharedPath = '';
      var pickedFiles = 0;
      var pickedPhotos = 0;

      for (final locale in [VibeLocale.zhCn, VibeLocale.en]) {
        VibeL10n.setTestLocale(locale);
        await tester.pumpWidget(
          _wrapGlassApp(
            StatefulBuilder(
              builder: (context, setState) {
                return VibeIosFileTransferSurface(
                  peerTitle: 'Mac Studio',
                  showLocal: showLocal,
                  breadcrumbSegments: const ['Users', 'dev', 'workspace'],
                  fullPath: '/Users/dev/workspace',
                  entries: [folderEntry, fileEntry],
                  selectionMode: true,
                  selectedEntries: {fileEntry},
                  jobs: [pausedJob, doneDownloadJob, doneFolderJob],
                  queueExpanded: queueExpanded,
                  onToggleQueueExpanded: () =>
                      setState(() => queueExpanded = !queueExpanded),
                  onBack: () {},
                  onSegmentChanged: (v) => setState(() => showLocal = v),
                  onRefresh: () {},
                  onGoHome: () {},
                  onGoParent: () {},
                  onTapBreadcrumbIndex: (_) {},
                  onPickFiles: () => pickedFiles++,
                  onPickPhotos: () => pickedPhotos++,
                  onOpenMoreMenu: (_) {},
                  onTapEntry: (_) {},
                  onLongPressEntry: (_) {},
                  onQuickTransferEntry: (_) {},
                  onOpenEntryMenu: (_, __) {},
                  onTransferSelected: () {},
                  onDeleteSelected: () {},
                  onCancelSelection: () {},
                  onResumeJob: (j) => resumedId = j.id,
                  onCancelJob: (_) {},
                  onShareCompletedJob: (j) =>
                      sharedPath =
                          resolveVibeIosCompletedDownloadFilePath(j) ?? '',
                  onClearFinishedJobs: () {},
                );
              },
            ),
            brightness:
                locale == VibeLocale.en ? Brightness.dark : Brightness.light,
          ),
        );
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        expect(find.byKey(VibeIosFileTransferSurface.surfaceKey), findsOneWidget);
        expect(
          find.byKey(VibeIosFileTransferSurface.selectionBarKey),
          findsOneWidget,
        );
      }

      await tester.tap(find.byKey(VibeIosFileTransferSurface.segmentLocalKey));
      await tester.pumpAndSettle();
      expect(showLocal, isTrue);

      await tester.tap(find.byKey(VibeIosFileTransferSurface.pickFilesButtonKey));
      await tester.tap(find.byKey(VibeIosFileTransferSurface.pickPhotosButtonKey));
      expect(pickedFiles, 1);
      expect(pickedPhotos, 1);

      // Expand resume queue and trigger Resume + Share/Save.
      expect(find.byKey(VibeIosFileTransferSurface.queueListKey), findsNothing);
      await tester.tap(find.byKey(VibeIosFileTransferSurface.queueHeaderKey));
      await tester.pumpAndSettle();
      expect(find.byKey(VibeIosFileTransferSurface.queueListKey), findsOneWidget);

      await tester.tap(find.byKey(VibeIosFileTransferSurface.resumeJobButtonKey(11)));
      await tester.tap(find.byKey(VibeIosFileTransferSurface.shareJobButtonKey(12)));
      // Folder download (id 13) must not show a broken share button.
      expect(find.byKey(VibeIosFileTransferSurface.shareJobButtonKey(13)), findsNothing);
      expect(resumedId, 11);
      expect(sharedPath, downloadedScreenshot.path);
    });
  });

  group('iOS Mobile Terminal VibeGlass UI (P05 Panel 3)', () {
    test('resolveVibeIosTerminalKeySequence maps dev & arrow keys accurately', () {
      expect(resolveVibeIosTerminalKeySequence('Esc'), '\x1B');
      expect(resolveVibeIosTerminalKeySequence('Tab'), '\t');
      expect(resolveVibeIosTerminalKeySequence('Ctrl+C'), '\x03');
      expect(resolveVibeIosTerminalKeySequence('Ctrl+D'), '\x04');
      expect(resolveVibeIosTerminalKeySequence('Ctrl+Z'), '\x1A');
      expect(resolveVibeIosTerminalKeySequence('Ctrl+L'), '\x0C');
      expect(resolveVibeIosTerminalKeySequence('↑'), '\x1B[A');
      expect(resolveVibeIosTerminalKeySequence('↓'), '\x1B[B');
      expect(resolveVibeIosTerminalKeySequence('→'), '\x1B[C');
      expect(resolveVibeIosTerminalKeySequence('←'), '\x1B[D');
      expect(resolveVibeIosTerminalKeySequence('|'), '|');
      expect(resolveVibeIosTerminalKeySequence('~'), '~');
    });

    testWidgets('renders dark top bar, OSC52 floating notice and extra keys bar cleanly in ZH/EN',
        (tester) async {
      tester.view.physicalSize = const Size(393, 852);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      var ctrlLocked = false;
      var metaLocked = false;
      var expanded = false;
      final sentKeys = <String>[];
      var allowedOsc52 = 0;
      var pasted = 0;

      for (final locale in [VibeLocale.zhCn, VibeLocale.en]) {
        VibeL10n.setTestLocale(locale);
        await tester.pumpWidget(
          _wrapGlassApp(
            Scaffold(
              backgroundColor: kVibeIosTerminalBackgroundColor,
              body: StatefulBuilder(
                builder: (context, setState) {
                  return Column(
                    children: [
                      VibeIosTerminalTopBar(
                        peerTitle: 'Work Mac',
                        extraKeysVisible: true,
                        onClose: () {},
                        onPaste: () => pasted++,
                        onToggleExtraKeys: () {},
                      ),
                      Padding(
                        padding: const EdgeInsets.all(12),
                        child: VibeGlassTerminalClipboardNotice(
                          message: 'OSC52 clipboard request',
                          persistAllowed: true,
                          canClaimAction: true,
                          onPositive: () => allowedOsc52++,
                          onNegative: () {},
                        ),
                      ),
                      const Spacer(),
                      VibeIosTerminalExtraKeysBar(
                        ctrlLocked: ctrlLocked,
                        metaLocked: metaLocked,
                        expanded: expanded,
                        useBottomSafeArea: false,
                        onToggleCtrl: () =>
                            setState(() => ctrlLocked = !ctrlLocked),
                        onToggleMeta: () =>
                            setState(() => metaLocked = !metaLocked),
                        onToggleExpanded: () =>
                            setState(() => expanded = !expanded),
                        onKeyPressed: sentKeys.add,
                      ),
                    ],
                  );
                },
              ),
            ),
            brightness: Brightness.dark,
          ),
        );
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        expect(find.byKey(VibeIosTerminalTopBar.topBarKey), findsOneWidget);
        expect(find.byKey(VibeIosTerminalExtraKeysBar.barKey), findsOneWidget);
      }

      await tester.tap(find.byKey(VibeIosTerminalTopBar.pasteButtonKey));
      expect(pasted, 1);

      await tester.tap(find.byKey(VibeIosTerminalExtraKeysBar.keyCapKey('Esc')));
      await tester.tap(find.byKey(VibeIosTerminalExtraKeysBar.keyCapKey('Tab')));
      await tester.tap(find.byKey(VibeIosTerminalExtraKeysBar.keyCapKey('Ctrl')));
      await tester.tap(find.byKey(VibeIosTerminalExtraKeysBar.keyCapKey('⌘')));
      await tester.tap(find.byKey(VibeIosTerminalExtraKeysBar.keyCapKey('|')));
      await tester.ensureVisible(
        find.byKey(VibeIosTerminalExtraKeysBar.keyCapKey('~')),
      );
      await tester.tap(find.byKey(VibeIosTerminalExtraKeysBar.keyCapKey('~')));
      await tester.pumpAndSettle();

      expect(ctrlLocked, isTrue);
      expect(metaLocked, isTrue);
      expect(sentKeys, ['Esc', 'Tab', '|', '~']);

      // Expand second dev row and verify Ctrl+C tap.
      await tester.tap(find.byKey(VibeIosTerminalExtraKeysBar.expandToggleKey));
      await tester.pumpAndSettle();
      expect(expanded, isTrue);
      await tester.tap(find.byKey(VibeIosTerminalExtraKeysBar.keyCapKey('Ctrl+C')));
      expect(sentKeys.last, 'Ctrl+C');

      // Tap Allow on OSC52 notice.
      await tester.tap(find.text(VibeL10n.current.termClipboardAllow));
      expect(allowedOsc52, 1);
    });
  });

  group('PG-4 Cold-Review R1: Dark & Cinema foreground contrast regressions', () {
    for (final (label, glassTheme) in [
      ('VibeGlassTheme.dark', VibeGlassTheme.dark),
      ('VibeGlassTheme.cinema', VibeGlassTheme.cinema),
    ]) {
      testWidgets(
          'VibeIosPortForwardSheet uses primaryCtaFg & switchOnThumb under $label',
          (tester) async {
        VibeL10n.setTestLocale(VibeLocale.zhCn);
        tester.view.physicalSize = const Size(393, 852);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        final adapter = _FakePortForwardAdapter();
        final controller = VibePortForwardTunnelController(
          peerId: '987654321',
          adapter: adapter,
          urlLauncher: (_) async => true,
        );
        addTearDown(controller.dispose);

        await controller.togglePreset(3000, true);

        await tester.pumpWidget(
          MaterialApp(
            theme: ThemeData.dark(useMaterial3: true).copyWith(
              extensions: [glassTheme],
            ),
            home: Scaffold(
              body: VibeIosPortForwardSheet(
                controller: controller,
                deviceTitle: 'Mac Studio',
                onClose: () {},
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // 1. Header hub icon badge uses dark primaryCtaFg (#111318), never Colors.white.
        final hubIcon = tester.widget<Icon>(find.byIcon(Icons.hub_outlined).first);
        expect(hubIcon.color, glassTheme.primaryCtaFg);
        expect(hubIcon.color, isNot(Colors.white));

        // 2. Preset switch uses switchOnTrackStart & switchOnThumb.
        final sw = tester.widget<Switch>(
          find.byKey(VibeIosPortForwardSheet.presetSwitchKey(3000)),
        );
        expect(sw.activeTrackColor, glassTheme.switchOnTrackStart);
        expect(sw.activeThumbColor, glassTheme.switchOnThumb);

        // 3. Active "Open in Safari" button uses primaryCtaFg for both text & icon.
        final previewBtn = tester.widget<TextButton>(
          find.byKey(VibeIosPortForwardSheet.presetPreviewButtonKey(3000)),
        );
        expect(
          previewBtn.style?.foregroundColor?.resolve(<WidgetState>{}),
          glassTheme.primaryCtaFg,
        );
        final previewIcon = tester.widget<Icon>(
          find.descendant(
            of: find.byKey(VibeIosPortForwardSheet.presetPreviewButtonKey(3000)),
            matching: find.byIcon(Icons.open_in_browser_rounded),
          ),
        );
        expect(previewIcon.color, glassTheme.primaryCtaFg);

        // 4. Custom port "Add" button uses primaryCtaFg.
        final addBtn = tester.widget<ElevatedButton>(
          find.byKey(VibeIosPortForwardSheet.customAddButtonKey),
        );
        expect(
          addBtn.style?.foregroundColor?.resolve(<WidgetState>{}),
          glassTheme.primaryCtaFg,
        );
      });
    }

    testWidgets(
        'VibeIosFileTransferSurface batch transfer button uses primaryCtaFg in dark mode',
        (tester) async {
      VibeL10n.setTestLocale(VibeLocale.en);
      tester.view.physicalSize = const Size(393, 852);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final fileEntry = Entry()
        ..entryType = 4
        ..name = 'main.rs'
        ..path = '/Users/dev/main.rs'
        ..size = 4200
        ..modifiedTime = 1735000000;

      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData.dark(useMaterial3: true).copyWith(
            extensions: const [VibeGlassTheme.dark],
          ),
          home: Scaffold(
            body: VibeIosFileTransferSurface(
              peerTitle: 'Mac Studio',
              showLocal: false,
              breadcrumbSegments: const ['Users', 'dev'],
              fullPath: '/Users/dev',
              entries: [fileEntry],
              selectionMode: true,
              selectedEntries: {fileEntry},
              jobs: const [],
              queueExpanded: false,
              onToggleQueueExpanded: () {},
              onBack: () {},
              onSegmentChanged: (_) {},
              onRefresh: () {},
              onGoHome: () {},
              onGoParent: () {},
              onTapBreadcrumbIndex: (_) {},
              onPickFiles: () {},
              onPickPhotos: () {},
              onOpenMoreMenu: (_) {},
              onTapEntry: (_) {},
              onLongPressEntry: (_) {},
              onQuickTransferEntry: (_) {},
              onOpenEntryMenu: (_, __) {},
              onTransferSelected: () {},
              onDeleteSelected: () {},
              onCancelSelection: () {},
              onResumeJob: (_) {},
              onCancelJob: (_) {},
              onShareCompletedJob: (_) {},
              onClearFinishedJobs: () {},
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final selectionBar = find.byKey(VibeIosFileTransferSurface.selectionBarKey);
      final transferBtn = tester.widget<TextButton>(
        find.descendant(
          of: selectionBar,
          matching: find.byWidgetPredicate((w) => w is TextButton),
        ),
      );
      expect(
        transferBtn.style?.foregroundColor?.resolve(<WidgetState>{}),
        VibeGlassTheme.dark.primaryCtaFg,
      );
      expect(
        transferBtn.style?.foregroundColor?.resolve(<WidgetState>{}),
        isNot(Colors.white),
      );
    });
  });
}
