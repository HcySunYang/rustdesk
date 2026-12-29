import 'package:flutter/material.dart';
import 'package:flutter_hbb/common/vibe_glass/vibe_glass_theme.dart';
import 'package:flutter_hbb/common/vibe_l10n/vibe_l10n.dart';
import 'package:flutter_hbb/desktop/widgets/vibe_file_transfer_view.dart';
import 'package:flutter_hbb/models/file_model.dart';
import 'package:flutter_test/flutter_test.dart';

Entry _makeEntry({
  required String name,
  int entryType = 4,
  int size = 0,
}) {
  return Entry()
    ..name = name
    ..path = '/Users/dev/$name'
    ..entryType = entryType
    ..size = size;
}

JobProgress _makeJob({
  required int id,
  required String fileName,
  required JobState state,
  bool isRemoteToLocal = false,
  int finishedSize = 0,
  int totalSize = 1024 * 1024,
  double speed = 0,
  String jobPath = '/Users/dev/github/rustdesk/file',
  String toPath = '/Users/dev/Desktop',
  String err = '',
}) {
  return JobProgress()
    ..id = id
    ..type = JobType.transfer
    ..state = state
    ..fileName = fileName
    ..jobName = jobPath
    ..to = toPath
    ..isRemoteToLocal = isRemoteToLocal
    ..finishedSize = finishedSize
    ..totalSize = totalSize
    ..speed = speed
    ..recvJobRes = speed > 0 || state == JobState.done
    ..err = err;
}

Widget _wrapWithGlass(Widget child, {Brightness brightness = Brightness.light}) {
  return MaterialApp(
    theme: ThemeData(
      brightness: brightness,
      extensions: [
        brightness == Brightness.dark
            ? VibeGlassTheme.dark
            : VibeGlassTheme.light,
      ],
    ),
    home: Scaffold(
      body: SizedBox(
        width: 1200,
        height: 400,
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: child,
        ),
      ),
    ),
  );
}

void main() {
  group('VibeFileTransfer helpers', () {
    test('classifies semantic macOS file kinds and labels', () {
      final folder = _makeEntry(name: 'projects', entryType: 1);
      final drive = _makeEntry(name: 'Macintosh HD', entryType: 3);
      final dmg = _makeEntry(name: 'vibe-build-arm64.dmg');
      final tarGz = _makeEntry(name: 'dataset-v2.tar.gz');
      final dartFile = _makeEntry(name: 'vibe_file_transfer_view.dart');
      final png = _makeEntry(name: 'demo-4k.png');
      final sh = _makeEntry(name: 'release-macos-dmg.sh');
      final md = _makeEntry(name: 'README.md');

      expect(classifyVibeFileKind(folder), VibeFileKind.folder);
      expect(vibeFileKindLabel(folder), '文件夹');

      expect(classifyVibeFileKind(drive), VibeFileKind.drive);
      expect(vibeFileKindLabel(drive), '磁盘');

      expect(classifyVibeFileKind(dmg), VibeFileKind.archive);
      expect(vibeFileKindLabel(dmg), '磁盘映像');

      expect(classifyVibeFileKind(tarGz), VibeFileKind.archive);
      expect(vibeFileKindLabel(tarGz), '归档');

      expect(classifyVibeFileKind(dartFile), VibeFileKind.code);
      expect(vibeFileKindLabel(dartFile), 'Dart');

      expect(classifyVibeFileKind(png), VibeFileKind.image);
      expect(vibeFileKindLabel(png), 'PNG 图像');

      expect(classifyVibeFileKind(sh), VibeFileKind.shell);
      expect(vibeFileKindLabel(sh), 'Shell');

      expect(classifyVibeFileKind(md), VibeFileKind.doc);
      expect(vibeFileKindLabel(md), 'Markdown');
    });

    test('abbreviates home path with tilde and leaves outside paths intact', () {
      expect(
        abbreviateHomePath('/Users/alice/github/rustdesk', '/Users/alice'),
        '~/github/rustdesk',
      );
      expect(abbreviateHomePath('/Users/alice', '/Users/alice/'), '~');
      expect(abbreviateHomePath('/opt/vr/data', '/Users/alice'), '/opt/vr/data');
    });

    test('resolves friendly device name with alias > hostname > peerId priority',
        () {
      expect(
        resolveFriendlyDeviceName(
          peerId: '261103155',
          alias: '公司 MacBook Pro',
          hostname: 'work-mbp.local',
        ),
        '公司 MacBook Pro',
      );
      expect(
        resolveFriendlyDeviceName(
          peerId: '261103155',
          alias: '   ',
          hostname: 'Home-Mac-Studio.local',
        ),
        'Home-Mac-Studio',
      );
      expect(
        resolveFriendlyDeviceName(peerId: '261103155'),
        '261103155',
      );
    });

    test('formats tabular timestamp and transfer ETA cleanly', () {
      expect(
        formatVibeFileTimestamp(DateTime(2026, 12, 7, 9, 5)),
        '2026-12-07 09:05',
      );
      expect(
        formatTransferEta(
          finishedBytes: 500,
          totalBytes: 1500,
          speedBytesPerSec: 100,
        ),
        '剩余 10s',
      );
      expect(
        formatTransferEta(
          finishedBytes: 0,
          totalBytes: 13000,
          speedBytesPerSec: 100,
        ),
        '剩余 2m 10s',
      );
      expect(
        formatTransferEta(
          finishedBytes: 1000,
          totalBytes: 1000,
          speedBytesPerSec: 100,
        ),
        '',
      );
    });

    test('maps raw OS / Rust file transfer errors to friendly bilingual copy',
        () {
      expect(formatVibeTransferError('', VibeL10n.zhCn), '');
      expect(
        formatVibeTransferError('Permission denied (os error 13)', VibeL10n.zhCn),
        VibeL10n.zhCn.ftErrPermissionDenied,
      );
      expect(
        formatVibeTransferError('Permission denied (os error 13)', VibeL10n.en),
        VibeL10n.en.ftErrPermissionDenied,
      );
      expect(
        formatVibeTransferError('No such file or directory (os error 2)', VibeL10n.zhCn),
        VibeL10n.zhCn.ftErrNotFound,
      );
      expect(
        formatVibeTransferError('No space left on device (os error 28)', VibeL10n.en),
        VibeL10n.en.ftErrDiskFull,
      );
      expect(
        formatVibeTransferError('Connection reset by peer', VibeL10n.zhCn),
        VibeL10n.zhCn.ftErrConnectionLost,
      );
      expect(
        formatVibeTransferError('unexpected internal rust panic detail', VibeL10n.zhCn),
        VibeL10n.zhCn.ftErrGeneric,
      );
      expect(
        formatVibeTransferError('unexpected internal rust panic detail', VibeL10n.en),
        VibeL10n.en.ftErrGeneric,
      );
    });
  });

  group('VibeTransferQueueCard widget', () {
    testWidgets('renders sleek empty drop state in dark mode and collapses',
        (tester) async {
      await tester.pumpWidget(
        _wrapWithGlass(
          const VibeTransferQueueCard(
            jobs: [],
            localHomePath: '/Users/dev',
            remoteHomePath: '/Users/dev',
          ),
          brightness: Brightness.dark,
        ),
      );

      expect(find.text('传输队列'), findsOneWidget);
      expect(find.text('空闲就绪'), findsOneWidget);
      expect(find.text('暂无进行中的传输'), findsOneWidget);

      await tester.tap(find.byIcon(Icons.keyboard_arrow_down_rounded));
      await tester.pumpAndSettle();
      expect(find.text('暂无进行中的传输'), findsNothing);
      expect(find.byIcon(Icons.keyboard_arrow_up_rounded), findsOneWidget);
    });

    testWidgets(
        'renders active, completed, and paused transfer rows and fires actions',
        (tester) async {
      var resumedAll = 0;
      var clearedCompleted = 0;
      var cancelledAll = 0;
      JobProgress? resumedJob;
      JobProgress? removedJob;

      final jobs = [
        _makeJob(
          id: 1,
          fileName: 'vibe-build-arm64.dmg',
          state: JobState.inProgress,
          finishedSize: 482 * 1024 * 1024,
          totalSize: 710 * 1024 * 1024,
          speed: 24.6 * 1024 * 1024,
          jobPath: '/Users/dev/github/rustdesk/vibe-build-arm64.dmg',
          toPath: '/Users/dev/Desktop',
        ),
        _makeJob(
          id: 2,
          fileName: 'projects.zip',
          state: JobState.done,
          finishedSize: 1024 * 1024 * 1024,
          totalSize: 1024 * 1024 * 1024,
          jobPath: '/Users/dev/github/rustdesk/projects.zip',
          toPath: '/Users/dev/Desktop',
        ),
        _makeJob(
          id: 3,
          fileName: 'dataset-v2.tar.gz',
          state: JobState.paused,
          isRemoteToLocal: true,
          finishedSize: 350 * 1024 * 1024,
          totalSize: 1000 * 1024 * 1024,
          jobPath: '/Users/dev/Desktop/dataset-v2.tar.gz',
          toPath: '/Users/dev/Downloads',
        ),
      ];

      await tester.pumpWidget(
        _wrapWithGlass(
          VibeTransferQueueCard(
            jobs: jobs,
            localHomePath: '/Users/dev',
            remoteHomePath: '/Users/dev',
            onResumeAll: () => resumedAll++,
            onClearCompleted: () => clearedCompleted++,
            onCancelAll: () => cancelledAll++,
            onResumeJob: (j) => resumedJob = j,
            onRemoveJob: (j) => removedJob = j,
          ),
        ),
      );

      expect(find.text('vibe-build-arm64.dmg'), findsOneWidget);
      expect(find.text('projects.zip'), findsOneWidget);
      expect(find.text('dataset-v2.tar.gz'), findsOneWidget);
      expect(find.text('已发送'), findsOneWidget);
      expect(find.text('已暂停 · 35%'), findsOneWidget);
      expect(find.text('~/github/rustdesk'), findsNWidgets(2));
      expect(find.text('~/Downloads'), findsOneWidget);

      await tester.tap(find.text('全部恢复'));
      await tester.tap(find.text('清除已完成'));
      await tester.tap(find.text('全部取消'));
      await tester.tap(find.byIcon(Icons.refresh_rounded));
      await tester.tap(find.byIcon(Icons.delete_outline_rounded));
      await tester.pump();

      expect(resumedAll, 1);
      expect(clearedCompleted, 1);
      expect(cancelledAll, 1);
      expect(resumedJob?.id, 3);
      expect(removedJob?.id, 2);
    });

    testWidgets('maps raw job.err to friendly copy in error rows',
        (tester) async {
      final errorJob = _makeJob(
        id: 4,
        fileName: 'secret.log',
        state: JobState.error,
        err: 'Permission denied (os error 13)',
      );

      await tester.pumpWidget(
        _wrapWithGlass(
          VibeTransferQueueCard(
            jobs: [errorJob],
            localHomePath: '/Users/dev',
            remoteHomePath: '/Users/dev',
          ),
        ),
      );

      expect(find.text(VibeL10n.zhCn.ftErrPermissionDenied), findsOneWidget);
      expect(find.textContaining('os error 13'), findsNothing);
    });
  });
}
