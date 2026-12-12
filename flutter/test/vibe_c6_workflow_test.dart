import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_hbb/common.dart'
    show
        DesktopType,
        OverlayDialogManager,
        SessionID,
        shouldTerminateWhenAllWindowsClosed;
import 'package:flutter_hbb/common/vibe_canvas_drop_controller.dart';
import 'package:flutter_hbb/common/vibe_control_center_state.dart';
import 'package:flutter_hbb/common/vibe_glass/vibe_glass_theme.dart';
import 'package:flutter_hbb/common/vibe_l10n/vibe_l10n.dart';
import 'package:flutter_hbb/common/vibe_reconnect_state.dart';
import 'package:flutter_hbb/common/vibe_tray_menu_state.dart';
import 'package:flutter_hbb/common/vibe_window_geometry.dart';
import 'package:flutter_hbb/consts.dart';
import 'package:flutter_hbb/desktop/pages/vibe_devices_controller.dart';
import 'package:flutter_hbb/desktop/pages/vibe_home_workbench.dart';
import 'package:flutter_hbb/desktop/widgets/vibe_canvas_drop_overlay.dart';
import 'package:flutter_hbb/desktop/widgets/vibe_local_settings_panel.dart';
import 'package:flutter_hbb/desktop/widgets/vibe_reconnect_capsule.dart';
import 'package:flutter_hbb/models/model.dart'
    show ConnType, FFI, FfiModel, translateVibeToastText;
import 'package:flutter_hbb/models/state_model.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:uuid/uuid.dart';

class _RecordingReconnectFfiModel extends FfiModel {
  _RecordingReconnectFfiModel(super.parent);

  int reconnectCalls = 0;

  @override
  void reconnect(
    OverlayDialogManager dialogManager,
    SessionID sessionId,
    bool forceRelay, {
    bool silent = false,
    String triggerReason = '',
  }) {
    reconnectCalls++;
  }
}

class _FakeReconnectFFI implements FFI {
  @override
  String id = '123456789';

  @override
  final SessionID sessionId = const Uuid().v4obj();

  @override
  ConnType connType = ConnType.defaultConn;

  @override
  bool closed = false;

  @override
  bool initialForceRelay = false;

  @override
  late final _RecordingReconnectFfiModel ffiModel =
      _RecordingReconnectFfiModel(WeakReference(this));

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _KeepAliveDropTabPage extends StatefulWidget {
  const _KeepAliveDropTabPage({
    required this.tabIndex,
    required this.selectedTabNotifier,
    required this.onEnter,
    required this.onDrop,
  });

  final int tabIndex;
  final ValueNotifier<int> selectedTabNotifier;
  final VoidCallback onEnter;
  final ValueChanged<List<String>> onDrop;

  @override
  State<_KeepAliveDropTabPage> createState() => _KeepAliveDropTabPageState();
}

class _KeepAliveDropTabPageState extends State<_KeepAliveDropTabPage>
    with AutomaticKeepAliveClientMixin {
  @override
  bool get wantKeepAlive => true;

  @override
  Widget build(BuildContext context) {
    super.build(context);
    return ValueListenableBuilder<int>(
      valueListenable: widget.selectedTabNotifier,
      builder: (context, selected, _) {
        return VibeCanvasDropTarget(
          enabled: selected == widget.tabIndex,
          onDragEntered: widget.onEnter,
          onDragExited: () {},
          onDragDone: (details) => widget.onDrop(
            details.files.map((f) => f.path).toList(growable: false),
          ),
          child: SizedBox.expand(
            child: Center(child: Text('Tab ${widget.tabIndex}')),
          ),
        );
      },
    );
  }
}

class _FakeCanvasDropAdapter implements VibeCanvasDropAdapter {
  _FakeCanvasDropAdapter({
    this.targetSubdir = 'Desktop',
    this.savedRemoteDir = '',
  });

  String targetSubdir;
  String savedRemoteDir;
  int _nextId = 100;
  int startCount = 0;
  int requestHomeCount = 0;
  final List<UuidValue> closedSessions = [];
  final List<({UuidValue sid, int jobId, String local, String remote, bool isDir})>
      sentFiles = [];
  final List<({UuidValue sid, int jobId, int fileNum, bool override})>
      overrideConfirmations = [];
  final List<({UuidValue sid, int jobId})> canceledJobs = [];

  StreamController<VibeCanvasDropStreamEvent>? currentStream;
  UuidValue? lastSessionId;

  @override
  String loadTargetSubdir() => sanitizeVibeDropTargetSubdir(targetSubdir);

  @override
  int nextJobId() => ++_nextId;

  @override
  Future<Stream<VibeCanvasDropStreamEvent>> startIsolatedFileSession({
    required UuidValue sessionId,
    required String peerId,
    required bool forceRelay,
    required String password,
    required bool isSharedPassword,
    required String? connToken,
    required String loginMethod,
  }) async {
    startCount++;
    lastSessionId = sessionId;
    currentStream = StreamController<VibeCanvasDropStreamEvent>.broadcast();
    return currentStream!.stream;
  }

  @override
  Future<String> getSavedRemoteDir(UuidValue sessionId) async => savedRemoteDir;

  @override
  Future<void> requestRemoteHomeDir(UuidValue sessionId) async {
    requestHomeCount++;
  }

  @override
  Future<void> sendFile({
    required UuidValue sessionId,
    required int jobId,
    required String localPath,
    required String remoteTargetPath,
    required bool isDir,
  }) async {
    sentFiles.add((
      sid: sessionId,
      jobId: jobId,
      local: localPath,
      remote: remoteTargetPath,
      isDir: isDir,
    ));
  }

  @override
  Future<void> confirmOverride({
    required UuidValue sessionId,
    required int jobId,
    required int fileNum,
    required bool override,
  }) async {
    overrideConfirmations.add((
      sid: sessionId,
      jobId: jobId,
      fileNum: fileNum,
      override: override,
    ));
  }

  @override
  Future<void> cancelJob({
    required UuidValue sessionId,
    required int jobId,
  }) async {
    canceledJobs.add((sid: sessionId, jobId: jobId));
  }

  @override
  Future<void> closeSession({required UuidValue sessionId}) async {
    closedSessions.add(sessionId);
    await currentStream?.close();
    currentStream = null;
  }
}

Widget _wrapGlassApp(
  Widget child, {
  VibeLocale locale = VibeLocale.zhCn,
  Brightness brightness = Brightness.dark,
}) {
  final glass =
      brightness == Brightness.dark ? VibeGlassTheme.dark : VibeGlassTheme.light;
  return MaterialApp(
    theme: ThemeData(
      brightness: brightness,
      extensions: [glass],
    ),
    home: VibeL10nScope(
      locale: locale,
      child: Scaffold(body: child),
    ),
  );
}

void main() {
  tearDown(() {
    VibeL10n.setTestLocale(null);
  });

  group('C6 · Clipboard File Paste Semantic Toast Localization', () {
    test('translates all 3 frozen semantic keys accurately in ZH and EN', () {
      expect(
        translateVibeToastText('vibe_clip_file_too_many_temp', VibeL10n.zhCn),
        '剪贴板文件暂存区已满，请先完成粘贴或稍后重试',
      );
      expect(
        translateVibeToastText('vibe_clip_file_paste_busy', VibeL10n.zhCn),
        '上一个文件粘贴任务尚未完成，请稍候再试',
      );
      expect(
        translateVibeToastText('vibe_clip_file_paste_failed', VibeL10n.zhCn),
        '跨机文件粘贴失败，可改用拖放上传或文件传输',
      );

      expect(
        translateVibeToastText('vibe_clip_file_too_many_temp', VibeL10n.en),
        'File clipboard cache is full. Finish pasting or try again shortly.',
      );
      expect(
        translateVibeToastText('vibe_clip_file_paste_busy', VibeL10n.en),
        'Previous file paste is still in progress. Please wait.',
      );
      expect(
        translateVibeToastText('vibe_clip_file_paste_failed', VibeL10n.en),
        'File clipboard paste failed. Try drag-and-drop or File Transfer.',
      );
    });
  });

  group('C6 · Canvas Drag & Drop Path Sanitizer & Raw Event Parser', () {
    test('sanitizes target subdir and blocks path traversal or invalid paths',
        () {
      expect(sanitizeVibeDropTargetSubdir(''), 'Desktop');
      expect(sanitizeVibeDropTargetSubdir('   '), 'Desktop');
      expect(sanitizeVibeDropTargetSubdir('/Desktop/'), 'Desktop');
      expect(sanitizeVibeDropTargetSubdir('Downloads/Drops/'), 'Downloads/Drops');
      expect(sanitizeVibeDropTargetSubdir(r'\Work\Inbox\'), 'Work/Inbox');
      expect(sanitizeVibeDropTargetSubdir('../etc'), 'Desktop');
      expect(sanitizeVibeDropTargetSubdir('Desktop/../../secret'), 'Desktop');
      expect(sanitizeVibeDropTargetSubdir('C:/Windows'), 'Desktop');
      expect(sanitizeVibeDropTargetSubdir('foo\x00bar'), 'Desktop');
    });

    test('resolves remote target dir cleanly for macOS/POSIX and Windows', () {
      expect(
        resolveVibeDropTargetDir('/Users/alice/', 'Desktop'),
        '/Users/alice/Desktop',
      );
      expect(
        resolveVibeDropTargetDir('/Users/alice', 'Downloads/Inbox'),
        '/Users/alice/Downloads/Inbox',
      );
      expect(
        resolveVibeDropTargetDir('/Users/alice', '../escape'),
        '/Users/alice/Desktop',
      );
      expect(
        resolveVibeDropTargetDir(r'C:\Users\alice\', 'Desktop/Sub',
            isWindows: true),
        r'C:\Users\alice\Desktop\Sub',
      );
    });

    test('parses file_dir, float job_progress, override_file_confirm & close',
        () {
      expect(
        parseVibeCanvasDropRawEvent('close')?.type,
        VibeCanvasDropStreamEventType.closed,
      );

      final dirEvt = parseVibeCanvasDropRawEvent(jsonEncode({
        'name': 'file_dir',
        'is_local': 'false',
        'value': jsonEncode({'id': 0, 'path': '/Users/alice', 'entries': []}),
      }));
      expect(dirEvt?.type, VibeCanvasDropStreamEventType.fileDir);
      expect(dirEvt?.isLocal, isFalse);
      expect(dirEvt?.dirPath, '/Users/alice');

      final progEvt = parseVibeCanvasDropRawEvent(jsonEncode({
        'name': 'job_progress',
        'id': '101',
        'file_num': '0',
        'speed': '5242880.5',
        'finished_size': '2048.0',
      }));
      expect(progEvt?.type, VibeCanvasDropStreamEventType.jobProgress);
      expect(progEvt?.jobId, 101);
      expect(progEvt?.finishedBytes, 2048);
      expect(progEvt?.speedBytesPerSec, closeTo(5242880.5, 0.1));

      final conflictEvt = parseVibeCanvasDropRawEvent(jsonEncode({
        'name': 'override_file_confirm',
        'id': '101',
        'file_num': '0',
        'read_path': '/Users/alice/Desktop/spec.md',
        'is_upload': 'true',
        'is_identical': 'false',
      }));
      expect(conflictEvt?.type, VibeCanvasDropStreamEventType.overrideFileConfirm);
      expect(conflictEvt?.readPath, '/Users/alice/Desktop/spec.md');
      expect(conflictEvt?.isUpload, isTrue);
    });
  });

  group('C6 · Canvas Drag & Drop Controller State Machine', () {
    test('connect -> file_dir -> upload -> progress -> done & reuse session',
        () async {
      final adapter = _FakeCanvasDropAdapter();
      final completions = <(int, String)>[];
      final controller = VibeCanvasDropController(
        peerId: '123456789',
        adapter: adapter,
        autoDismissDelay: const Duration(milliseconds: 80),
        idleCloseDelay: const Duration(seconds: 5),
        onBatchCompleted: (count, target) => completions.add((count, target)),
      );

      await controller.enqueueLocalItems(const [
        VibeDroppedLocalItem(
          path: '/tmp/report.pdf',
          name: 'report.pdf',
          isDirectory: false,
          size: 1000,
        ),
        VibeDroppedLocalItem(
          path: '/tmp/notes',
          name: 'notes',
          isDirectory: true,
          size: 0,
        ),
      ]);

      expect(controller.state.phase, VibeCanvasDropPhase.connecting);
      expect(adapter.startCount, 1);
      expect(adapter.sentFiles, isEmpty);

      adapter.currentStream!.add(const VibeCanvasDropStreamEvent.fileDir(
        isLocal: false,
        dirId: 0,
        dirPath: '/Users/remote',
      ));
      await Future<void>.delayed(Duration.zero);

      expect(controller.state.phase, VibeCanvasDropPhase.uploading);
      expect(adapter.sentFiles, hasLength(2));
      expect(adapter.sentFiles[0].remote, '/Users/remote/Desktop/report.pdf');
      expect(adapter.sentFiles[0].isDir, isFalse);
      expect(adapter.sentFiles[1].remote, '/Users/remote/Desktop/notes');
      expect(adapter.sentFiles[1].isDir, isTrue);

      final job1 = adapter.sentFiles[0].jobId;
      final job2 = adapter.sentFiles[1].jobId;

      adapter.currentStream!.add(VibeCanvasDropStreamEvent.jobProgress(
        jobId: job1,
        fileNum: 0,
        finishedBytes: 500,
        speedBytesPerSec: 1024 * 1024,
      ));
      await Future<void>.delayed(Duration.zero);
      expect(controller.state.progress, closeTo(0.5, 0.01));
      expect(controller.state.speedBytesPerSec, closeTo(1024 * 1024, 0.1));

      adapter.currentStream!.add(VibeCanvasDropStreamEvent.jobDone(
        jobId: job1,
        fileNum: 0,
      ));
      await Future<void>.delayed(Duration.zero);
      expect(controller.state.completedCount, 1);
      expect(controller.state.phase, VibeCanvasDropPhase.uploading);

      adapter.currentStream!.add(VibeCanvasDropStreamEvent.jobDone(
        jobId: job2,
        fileNum: 0,
      ));
      await Future<void>.delayed(Duration.zero);

      expect(controller.state.phase, VibeCanvasDropPhase.completed);
      expect(controller.state.progress, 1.0);
      expect(completions, [(2, 'Desktop')]);

      // Dropping again while the isolated session is warm reuses the session.
      await controller.enqueueLocalItems(const [
        VibeDroppedLocalItem(
          path: '/tmp/second.txt',
          name: 'second.txt',
          isDirectory: false,
          size: 400,
        ),
      ]);
      expect(adapter.startCount, 1);
      expect(adapter.sentFiles, hasLength(3));
      expect(adapter.sentFiles[2].remote, '/Users/remote/Desktop/second.txt');

      controller.dispose();
      await Future<void>.delayed(Duration.zero);
      expect(adapter.closedSessions, hasLength(1));
    });

    test('requests remote home dir when initial file_dir matches saved remote_dir',
        () async {
      final adapter = _FakeCanvasDropAdapter(
        targetSubdir: 'Downloads/Drops',
        savedRemoteDir: '/Users/remote/Downloads',
      );
      final controller = VibeCanvasDropController(
        peerId: '123456789',
        adapter: adapter,
      );

      await controller.enqueueLocalItems(const [
        VibeDroppedLocalItem(
          path: '/tmp/a.txt',
          name: 'a.txt',
          isDirectory: false,
          size: 100,
        ),
      ]);

      // First file_dir is the saved Downloads path -> should request home dir.
      adapter.currentStream!.add(const VibeCanvasDropStreamEvent.fileDir(
        isLocal: false,
        dirId: 0,
        dirPath: '/Users/remote/Downloads',
      ));
      await Future<void>.delayed(Duration.zero);
      expect(adapter.requestHomeCount, 1);
      expect(adapter.sentFiles, isEmpty);

      // Second file_dir is true remote home -> dispatches to ~/Downloads/Drops.
      adapter.currentStream!.add(const VibeCanvasDropStreamEvent.fileDir(
        isLocal: false,
        dirId: 0,
        dirPath: '/Users/remote',
      ));
      await Future<void>.delayed(Duration.zero);
      expect(adapter.sentFiles, hasLength(1));
      expect(
        adapter.sentFiles.single.remote,
        '/Users/remote/Downloads/Drops/a.txt',
      );

      controller.dispose();
    });

    test('handles inline conflict overwrite, skip, skipped job_error, and cancel',
        () async {
      final adapter = _FakeCanvasDropAdapter();
      final completions = <(int, String)>[];
      final controller = VibeCanvasDropController(
        peerId: '123456789',
        adapter: adapter,
        onBatchCompleted: (count, target) => completions.add((count, target)),
      );

      await controller.enqueueLocalItems(const [
        VibeDroppedLocalItem(
          path: '/tmp/a.txt',
          name: 'a.txt',
          isDirectory: false,
          size: 100,
        ),
        VibeDroppedLocalItem(
          path: '/tmp/b.txt',
          name: 'b.txt',
          isDirectory: false,
          size: 200,
        ),
        VibeDroppedLocalItem(
          path: '/tmp/c.txt',
          name: 'c.txt',
          isDirectory: false,
          size: 300,
        ),
      ]);

      adapter.currentStream!.add(const VibeCanvasDropStreamEvent.fileDir(
        isLocal: false,
        dirId: 0,
        dirPath: '/Users/remote',
      ));
      await Future<void>.delayed(Duration.zero);

      final jobA = adapter.sentFiles[0].jobId;
      final jobB = adapter.sentFiles[1].jobId;
      final jobC = adapter.sentFiles[2].jobId;

      // Conflict on jobA -> Overwrite
      adapter.currentStream!.add(VibeCanvasDropStreamEvent.overrideFileConfirm(
        jobId: jobA,
        fileNum: 0,
        readPath: '/Users/remote/Desktop/a.txt',
        isUpload: true,
        isIdentical: false,
      ));
      await Future<void>.delayed(Duration.zero);
      expect(controller.state.phase, VibeCanvasDropPhase.conflict);
      expect(controller.state.conflict?.fileName, 'a.txt');

      await controller.resolveConflictOverwrite();
      expect(adapter.overrideConfirmations.last.override, isTrue);
      expect(controller.state.conflict, isNull);

      // Conflict on jobB -> Skip -> job_error('skipped') treated as done
      adapter.currentStream!.add(VibeCanvasDropStreamEvent.overrideFileConfirm(
        jobId: jobB,
        fileNum: 0,
        readPath: '/Users/remote/Desktop/b.txt',
        isUpload: true,
        isIdentical: false,
      ));
      await Future<void>.delayed(Duration.zero);
      await controller.resolveConflictSkip();
      expect(adapter.overrideConfirmations.last.override, isFalse);

      adapter.currentStream!.add(VibeCanvasDropStreamEvent.jobError(
        jobId: jobB,
        fileNum: 0,
        error: 'skipped',
      ));
      await Future<void>.delayed(Duration.zero);

      // Conflict on jobC -> Cancel
      adapter.currentStream!.add(VibeCanvasDropStreamEvent.overrideFileConfirm(
        jobId: jobC,
        fileNum: 0,
        readPath: '/Users/remote/Desktop/c.txt',
        isUpload: true,
        isIdentical: false,
      ));
      await Future<void>.delayed(Duration.zero);
      await controller.resolveConflictCancel();
      expect(adapter.canceledJobs.single.jobId, jobC);

      // Finish jobA -> batch completes with 2 items (jobA + skipped jobB).
      adapter.currentStream!.add(VibeCanvasDropStreamEvent.jobDone(
        jobId: jobA,
        fileNum: 0,
      ));
      await Future<void>.delayed(Duration.zero);
      expect(controller.state.phase, VibeCanvasDropPhase.completed);
      expect(completions, [(2, 'Desktop')]);

      controller.dispose();
    });

    test('fails gracefully on password prompt, connect timeout, and cancelAll',
        () async {
      VibeL10n.setTestLocale(VibeLocale.en);
      final errors = <String>[];
      final adapter = _FakeCanvasDropAdapter();
      final controller = VibeCanvasDropController(
        peerId: '123456789',
        adapter: adapter,
        connectTimeout: const Duration(milliseconds: 40),
        onErrorToast: errors.add,
      );

      // Connect timeout triggers bilingual error and closes isolated session.
      await controller.enqueueLocalItems(const [
        VibeDroppedLocalItem(
          path: '/tmp/slow.bin',
          name: 'slow.bin',
          isDirectory: false,
          size: 1024,
        ),
      ]);
      await Future<void>.delayed(const Duration(milliseconds: 90));
      expect(controller.state.phase, VibeCanvasDropPhase.error);
      expect(errors.last, VibeL10n.en.canvasDropConnectTimeout);
      expect(adapter.closedSessions, hasLength(1));

      // Password prompt fails gracefully without hanging.
      await controller.enqueueLocalItems(const [
        VibeDroppedLocalItem(
          path: '/tmp/auth.bin',
          name: 'auth.bin',
          isDirectory: false,
          size: 512,
        ),
      ]);
      adapter.currentStream!.add(const VibeCanvasDropStreamEvent.msgbox(
        msgType: 'input-password',
        title: 'Password',
        text: 'Password required',
      ));
      await Future<void>.delayed(Duration.zero);
      expect(controller.state.phase, VibeCanvasDropPhase.error);
      expect(errors.last, VibeL10n.en.canvasDropPasswordRequired);

      // cancelAll cancels active jobs and returns state to idle.
      await controller.enqueueLocalItems(const [
        VibeDroppedLocalItem(
          path: '/tmp/cancel.bin',
          name: 'cancel.bin',
          isDirectory: false,
          size: 512,
        ),
      ]);
      adapter.currentStream!.add(const VibeCanvasDropStreamEvent.fileDir(
        isLocal: false,
        dirId: 0,
        dirPath: '/Users/remote',
      ));
      await Future<void>.delayed(Duration.zero);
      await controller.cancelAll();
      expect(adapter.canceledJobs, hasLength(1));
      expect(controller.state.phase, VibeCanvasDropPhase.idle);

      controller.dispose();
    });

    test(
        'cancelAll during connecting closes incomplete session and re-drop starts fresh session with timeout (P1-2)',
        () async {
      VibeL10n.setTestLocale(VibeLocale.en);
      final errors = <String>[];
      final adapter = _FakeCanvasDropAdapter();
      final controller = VibeCanvasDropController(
        peerId: '123456789',
        adapter: adapter,
        connectTimeout: const Duration(milliseconds: 50),
        onErrorToast: errors.add,
      );

      // 1. Start drop; stream returns immediately while remote file_dir has not arrived yet.
      await controller.enqueueLocalItems(const [
        VibeDroppedLocalItem(
          path: '/tmp/first.bin',
          name: 'first.bin',
          isDirectory: false,
          size: 128,
        ),
      ]);
      expect(controller.state.phase, VibeCanvasDropPhase.connecting);
      expect(adapter.startCount, 1);
      expect(adapter.closedSessions, isEmpty);

      // 2. Cancel before file_dir arrives -> must close incomplete session immediately.
      await controller.cancelAll();
      expect(controller.state.phase, VibeCanvasDropPhase.idle);
      expect(adapter.closedSessions, hasLength(1));

      // 3. Drop again -> must start a brand-new session (startCount == 2) with full connectTimeout.
      await controller.enqueueLocalItems(const [
        VibeDroppedLocalItem(
          path: '/tmp/retry.bin',
          name: 'retry.bin',
          isDirectory: false,
          size: 256,
        ),
      ]);
      expect(controller.state.phase, VibeCanvasDropPhase.connecting);
      expect(adapter.startCount, 2);

      // 4. If second session also stalls, connectTimeout must still fire and close it.
      await Future<void>.delayed(const Duration(milliseconds: 100));
      expect(controller.state.phase, VibeCanvasDropPhase.error);
      expect(errors.last, VibeL10n.en.canvasDropConnectTimeout);
      expect(adapter.closedSessions, hasLength(2));

      controller.dispose();
    });
  });

  group('C6 · Canvas Drop Overlay & Progress Pill Widget Tests', () {
    testWidgets('renders VibeCanvasDropOverlay in ZH and EN with target pill',
        (tester) async {
      await tester.pumpWidget(_wrapGlassApp(
        const VibeCanvasDropOverlay(targetSubdir: 'Desktop'),
        locale: VibeLocale.zhCn,
      ));
      expect(find.byKey(VibeCanvasDropOverlay.overlayKey), findsOneWidget);
      expect(find.text('松手上传至远端桌面'), findsOneWidget);
      expect(find.text('~/Desktop'), findsOneWidget);

      await tester.pumpWidget(_wrapGlassApp(
        const VibeCanvasDropOverlay(targetSubdir: 'Downloads'),
        locale: VibeLocale.en,
      ));
      expect(find.text('Drop to upload to remote Downloads'), findsOneWidget);
      expect(find.text('~/Downloads'), findsOneWidget);
    });

    testWidgets(
        'VibeCanvasUploadProgressPill invokes overwrite, skip, cancel, and dismiss callbacks',
        (tester) async {
      var overwrote = false;
      var skipped = false;
      var canceledConflict = false;
      var canceledAll = false;
      var dismissed = false;

      const conflictState = VibeCanvasDropState(
        phase: VibeCanvasDropPhase.conflict,
        targetSubdir: 'Desktop',
        totalCount: 2,
        completedCount: 0,
        currentFileName: 'design.png',
        totalBytes: 2048,
        finishedBytes: 1024,
        speedBytesPerSec: 2 * 1024 * 1024,
        conflict: VibeDropConflictPrompt(
          jobId: 101,
          fileName: 'design.png',
          fileNum: 0,
          isDir: false,
        ),
      );

      await tester.pumpWidget(_wrapGlassApp(
        VibeCanvasUploadProgressPill(
          state: conflictState,
          onOverwriteConflict: () => overwrote = true,
          onSkipConflict: () => skipped = true,
          onCancelConflict: () => canceledConflict = true,
          onCancelAll: () => canceledAll = true,
          onDismiss: () => dismissed = true,
        ),
        locale: VibeLocale.en,
      ));

      expect(find.byKey(VibeCanvasUploadProgressPill.pillKey), findsOneWidget);
      expect(find.byKey(VibeCanvasUploadProgressPill.conflictSectionKey),
          findsOneWidget);

      await tester.tap(find.byKey(VibeCanvasUploadProgressPill.overwriteButtonKey));
      await tester.tap(find.byKey(VibeCanvasUploadProgressPill.skipButtonKey));
      await tester
          .tap(find.byKey(VibeCanvasUploadProgressPill.conflictCancelButtonKey));
      await tester.tap(find.byKey(VibeCanvasUploadProgressPill.cancelButtonKey));
      expect(overwrote, isTrue);
      expect(skipped, isTrue);
      expect(canceledConflict, isTrue);
      expect(canceledAll, isTrue);

      await tester.pumpWidget(_wrapGlassApp(
        VibeCanvasUploadProgressPill(
          state: const VibeCanvasDropState(
            phase: VibeCanvasDropPhase.completed,
            targetSubdir: 'Desktop',
            totalCount: 1,
            completedCount: 1,
          ),
          onDismiss: () => dismissed = true,
        ),
        locale: VibeLocale.en,
      ));
      await tester.tap(find.byKey(VibeCanvasUploadProgressPill.dismissButtonKey));
      expect(dismissed, isTrue);
    });

    testWidgets(
        'VibeCanvasDropTarget disables background keep-alive PageView tabs so drops never upload to inactive hosts (P1-1)',
        (tester) async {
      final pageController = PageController(initialPage: 0);
      final selectedTab = ValueNotifier<int>(0);
      var tab0Enters = 0;
      var tab1Enters = 0;
      final tab0Drops = <List<String>>[];
      final tab1Drops = <List<String>>[];

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: PageView(
              controller: pageController,
              children: [
                _KeepAliveDropTabPage(
                  tabIndex: 0,
                  selectedTabNotifier: selectedTab,
                  onEnter: () => tab0Enters++,
                  onDrop: tab0Drops.add,
                ),
                _KeepAliveDropTabPage(
                  tabIndex: 1,
                  selectedTabNotifier: selectedTab,
                  onEnter: () => tab1Enters++,
                  onDrop: tab1Drops.add,
                ),
              ],
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Switch to Tab 1 while Tab 0 remains parked in _keepAliveBucket.
      pageController.jumpToPage(1);
      selectedTab.value = 1;
      await tester.pumpAndSettle();

      // Dispatch real DesktopDrop platform-channel entered + performOperation events.
      const codec = StandardMethodCodec();
      final messenger =
          tester.binding.defaultBinaryMessenger;
      await messenger.handlePlatformMessage(
        'desktop_drop',
        codec.encodeMethodCall(const MethodCall('entered', <double>[120.0, 120.0])),
        (_) {},
      );
      await messenger.handlePlatformMessage(
        'desktop_drop',
        codec.encodeMethodCall(
          const MethodCall('performOperation', <String>['/tmp/secret.env']),
        ),
        (_) {},
      );
      await tester.pump();

      expect(tab0Enters, 0, reason: 'Keep-alive background tab must not receive drag enter');
      expect(tab0Drops, isEmpty, reason: 'Keep-alive background tab must not upload dropped files');
      expect(tab1Enters, 1);
      expect(tab1Drops, [
        ['/tmp/secret.env'],
      ]);

      pageController.dispose();
      selectedTab.dispose();
    });
  });

  group('C6 · Native Tray Menu Snapshot Filtering, Serialization & Diffing', () {
    test('filters online non-self devices, caps at 12, and diffs by value', () {
      final devices = <VibeDeviceItem>[
        const VibeDeviceItem(
          id: 'self-001',
          alias: 'This Mac',
          online: true,
          isSelf: true,
        ),
        const VibeDeviceItem(
          id: 'offline-002',
          alias: 'Sleeping Mac',
          online: false,
          isSelf: false,
        ),
        for (var i = 1; i <= 15; i++)
          VibeDeviceItem(
            id: 'peer-$i',
            alias: 'Office Mac #$i',
            hostname: 'mac-$i',
            online: true,
            isSelf: false,
          ),
      ];

      final snapA = VibeTrayMenuSnapshot.fromDevices(
        allowIncoming: true,
        svcStatus: SvcStatus.ready,
        activeIncomingCount: 2,
        devices: devices,
        locale: VibeLocale.zhCn,
      );
      final snapB = VibeTrayMenuSnapshot.fromDevices(
        allowIncoming: true,
        svcStatus: SvcStatus.ready,
        activeIncomingCount: 2,
        devices: devices,
        locale: VibeLocale.zhCn,
      );
      final snapDiffLocale = VibeTrayMenuSnapshot.fromDevices(
        allowIncoming: true,
        svcStatus: SvcStatus.ready,
        activeIncomingCount: 2,
        devices: devices,
        locale: VibeLocale.en,
      );
      final snapDiffCount = VibeTrayMenuSnapshot.fromDevices(
        allowIncoming: true,
        svcStatus: SvcStatus.ready,
        activeIncomingCount: 0,
        devices: devices,
        locale: VibeLocale.zhCn,
      );

      expect(snapA.devices, hasLength(kVibeTrayMaxOnlineDevices));
      expect(snapA.devices.any((d) => d.isSelf), isFalse);
      expect(snapA.devices.any((d) => !d.online), isFalse);
      expect(snapA, equals(snapB));
      expect(snapA.hashCode, equals(snapB.hashCode));
      expect(snapA, isNot(equals(snapDiffLocale)));
      expect(snapA, isNot(equals(snapDiffCount)));

      final zhPayload = snapA.toChannelPayload(VibeL10n.zhCn);
      expect(zhPayload['allowIncoming'], isTrue);
      expect(zhPayload['svcStatus'], 'ready');
      expect(zhPayload['activeIncomingCount'], 2);
      expect((zhPayload['devices'] as List), hasLength(12));
      final zhLabels = zhPayload['labels'] as Map<String, dynamic>;
      expect(zhLabels['svcStatusLabel'], VibeL10n.zhCn.traySvcReady);
      expect(zhLabels['activeSessions'], VibeL10n.zhCn.trayActiveSessions(2));

      final enPayload = snapDiffLocale.toChannelPayload(VibeL10n.en);
      final enLabels = enPayload['labels'] as Map<String, dynamic>;
      expect(enLabels['onlineDevicesHeader'],
          VibeL10n.en.trayOnlineDevicesHeader);
      expect(enLabels['quit'], VibeL10n.en.trayQuit);
    });

    test(
        'shouldTerminateWhenAllWindowsClosed keeps macOS main app resident for NSStatusItem (P1-1)',
        () {
      expect(
        shouldTerminateWhenAllWindowsClosed(
          isMacOSHost: true,
          isWebHost: false,
          currentDesktopType: DesktopType.main,
        ),
        isFalse,
      );
      // Connection manager (--cm) and non-macOS / web hosts keep legacy quit behavior.
      expect(
        shouldTerminateWhenAllWindowsClosed(
          isMacOSHost: true,
          isWebHost: false,
          currentDesktopType: DesktopType.cm,
        ),
        isTrue,
      );
      expect(
        shouldTerminateWhenAllWindowsClosed(
          isMacOSHost: false,
          isWebHost: false,
          currentDesktopType: DesktopType.main,
        ),
        isTrue,
      );
      expect(
        shouldTerminateWhenAllWindowsClosed(
          isMacOSHost: true,
          isWebHost: true,
          currentDesktopType: DesktopType.main,
        ),
        isTrue,
      );
    });
  });

  group('C6 · Reconnect Backoff, Error Classifier & Non-Blocking Capsule', () {
    test('computeVibeReconnectDelaySeconds caps strictly at 1 -> 2 -> 4 -> 5s',
        () {
      expect(computeVibeReconnectDelaySeconds(-1), 1);
      expect(computeVibeReconnectDelaySeconds(0), 1);
      expect(computeVibeReconnectDelaySeconds(1), 2);
      expect(computeVibeReconnectDelaySeconds(2), 4);
      expect(computeVibeReconnectDelaySeconds(3), 5);
      expect(computeVibeReconnectDelaySeconds(4), 5);
      expect(computeVibeReconnectDelaySeconds(99), 5);
    });

    test('isVibeTransientDisconnectError separates transient vs in-session/manual/auth (P1-1)',
        () {
      // Transient disconnects -> true
      expect(
        isVibeTransientDisconnectError(
          type: 'error',
          title: 'Connection Error',
          text: 'Connection reset by peer',
          hasRetry: false,
        ),
        isTrue,
      );
      expect(
        isVibeTransientDisconnectError(
          type: 'error',
          title: 'Connection Error',
          text: 'Remote desktop is offline',
          hasRetry: true,
        ),
        isTrue,
      );
      expect(
        isVibeTransientDisconnectError(
          type: 'error',
          title: 'Connection Error',
          text: 'Failed to connect via relay server: timeout',
          hasRetry: false,
        ),
        isTrue,
      );

      // Non-retryable in-session notices, manual peer disconnects, and auth/policy rejections -> false
      for (final sample in [
        ('custom-error', 'Privacy mode', 'Peer exit', false),
        ('custom-error', 'Privacy mode', 'Unsupported', false),
        ('custom-error', 'Privacy mode', 'Failed', false),
        ('custom-error', 'Prompt', 'Failed', false),
        ('elevation-error', 'Elevation', 'Failed', false),
        ('error', 'Connection Error', 'Closed manually by the peer', false),
        ('error', 'Connecting...', 'Someone turns on privacy mode, exit', false),
        ('error', 'Connection Error', 'Key mismatch', false),
        ('error', 'Connection Error', 'Incoming only mode', false),
        ('error', 'Connection Error', 'Connection restricted by policy', false),
        ('error', 'Connection Error', 'ID does not exist', false),
        ('re-input-password', 'Password', 'Wrong password', false),
        ('error', 'Connection Error', 'Wrong password', true),
        ('error', 'Connection Error', 'Connection rejected by remote', true),
        ('error', 'Connection Error', 'Access denied', false),
        ('error', 'Connection Error', 'ID not found', false),
        ('error', 'Connection Error', 'Not in whitelist', false),
        ('error', 'Connection Error', '2FA verification failed', false),
        ('error', 'Connection Error', 'Service stopped on remote', false),
        ('error', 'Connection Error', 'Audit note required', false),
        ('error', 'Connection Error', 'Session disallowed by policy', true),
      ]) {
        expect(
          isVibeTransientDisconnectError(
            type: sample.$1,
            title: sample.$2,
            text: sample.$3,
            hasRetry: sample.$4,
          ),
          isFalse,
          reason: 'Expected non-retryable for $sample',
        );
      }
    });

    testWidgets(
        'VibeReconnectCapsule displays bilingual status, hides Retry while dialing, and shows queued relay state (P2-1)',
        (tester) async {
      var retried = false;
      var relayed = false;
      var closed = false;

      await tester.pumpWidget(_wrapGlassApp(
        VibeReconnectCapsule(
          state: const VibeReconnectState(
            active: true,
            isConnecting: false,
            attempt: 2,
            countdownSeconds: 3,
            reasonText: 'Connection reset by peer',
          ),
          onRetryNow: () => retried = true,
          onSwitchRelay: () => relayed = true,
          onClose: () => closed = true,
        ),
        locale: VibeLocale.zhCn,
      ));

      expect(find.byKey(VibeReconnectCapsule.capsuleKey), findsOneWidget);
      expect(find.text('网络波动，3 秒后自动重连…'), findsOneWidget);
      expect(find.text('Connection reset by peer'), findsOneWidget);

      await tester.tap(find.byKey(VibeReconnectCapsule.retryButtonKey));
      await tester.tap(find.byKey(VibeReconnectCapsule.relayButtonKey));
      await tester.tap(find.byKey(VibeReconnectCapsule.closeButtonKey));
      expect(retried, isTrue);
      expect(relayed, isTrue);
      expect(closed, isTrue);

      // While actively connecting (Rust ConnectionState::Connecting), Retry Now is hidden
      // while Relay stays available to queue a switch-to-relay for the next attempt.
      await tester.pumpWidget(_wrapGlassApp(
        VibeReconnectCapsule(
          state: const VibeReconnectState(
            active: true,
            isConnecting: true,
            triggerReason: 'wake',
          ),
          onRetryNow: () {},
          onSwitchRelay: () {},
          onClose: () {},
        ),
        locale: VibeLocale.en,
      ));
      expect(find.text('Resuming connection after wake…'), findsOneWidget);
      expect(find.byKey(VibeReconnectCapsule.retryButtonKey), findsNothing);
      expect(find.byKey(VibeReconnectCapsule.relayButtonKey), findsOneWidget);

      // Once switch-to-relay is queued during connecting, show honest queued headline
      // and hide duplicate Relay button.
      await tester.pumpWidget(_wrapGlassApp(
        VibeReconnectCapsule(
          state: const VibeReconnectState(
            active: true,
            isConnecting: true,
            forceRelay: true,
            pendingRelaySwitch: true,
          ),
          onRetryNow: () {},
          onSwitchRelay: () {},
          onClose: () {},
        ),
        locale: VibeLocale.zhCn,
      ));
      expect(find.text('本轮拨号结束后将切中继重连…'), findsOneWidget);
      expect(find.byKey(VibeReconnectCapsule.retryButtonKey), findsNothing);
      expect(find.byKey(VibeReconnectCapsule.relayButtonKey), findsNothing);
    });

    test(
        'FfiModel.resetReconnectOnConnected cancels pending auto-reconnect timer (P1-1)',
        () async {
      final ffi = _FakeReconnectFFI();
      final model = ffi.ffiModel;
      model.pi.isSet.value = true;
      final sid = const Uuid().v4obj();
      final dialogManager = OverlayDialogManager();

      // Arm the 1-second auto-reconnect timer (simulating a late transient
      // disconnect from a superseded round).
      model.scheduleVibeTransientReconnect(
        sid,
        dialogManager,
        delaySeconds: 1,
        reasonText: 'Reset by the peer',
        preferRelay: false,
      );
      expect(model.vibeReconnectState.value.active, isTrue);

      // Simulate the active round recovering in < 1s and reaching handlePeerInfo.
      model.resetReconnectOnConnected();
      expect(model.vibeReconnectState.value, VibeReconnectState.idle);

      // Wait past the 1-second deadline to verify the old timer was canceled and
      // never tears down the newly recovered session.
      await Future<void>.delayed(const Duration(milliseconds: 1150));
      expect(model.reconnectCalls, 0);

      model.dispose();
    });
  });

  group('C6 · Multi-Screen Window Geometry & Remember Last Display', () {
    test('builds exact (peerId, displayIndex) keys and round-trips targets',
        () {
      expect(
        vibeDisplayWindowPositionKey('window_frame_', 'RemoteDesktop', 1),
        'window_frame_RemoteDesktop_display_1',
      );
      final encoded = encodeVibeRemoteWindowTargets(const [
        VibeRemoteWindowTarget(peerId: '111222333'),
        VibeRemoteWindowTarget(peerId: '444555666', display: 2),
      ]);
      final decoded = decodeVibeRemoteWindowTargets(encoded);
      expect(decoded, const [
        VibeRemoteWindowTarget(peerId: '111222333'),
        VibeRemoteWindowTarget(peerId: '444555666', display: 2),
      ]);
    });

    test('resolveVibeRestoredWindowPosition prefers exact display rect without offset',
        () {
      final peerStore = <String, String>{
        'peerA:wf_RemoteDesktop': '1200,800,100,100,0,0',
        'peerA:wf_RemoteDesktop_display_1': '1440,900,1920,40,0,0',
      };
      final localStore = <String, String>{
        'wf_RemoteDesktop': '1280,720,20,20,0,0',
      };

      // 1. Exact (peerId, display) match on macOS -> NO window/display offset!
      final exact = resolveVibeRestoredWindowPosition(
        isMacOSHost: true,
        prefix: 'wf_',
        windowTypeName: 'RemoteDesktop',
        peerId: 'peerA',
        display: 1,
        readPeerOption: (id, key) => peerStore['$id:$key'] ?? '',
        readLocalOption: (key) => localStore[key] ?? '',
      );
      expect(exact.rawPos, '1440,900,1920,40,0,0');
      expect(exact.matchedDisplayExact, isTrue);
      expect(exact.applyWindowOffset, isFalse);
      expect(exact.applyDisplayOffset, isFalse);

      // 2. Fallback to legacy peer pos when display 2 has no exact key yet.
      final legacyPeer = resolveVibeRestoredWindowPosition(
        isMacOSHost: true,
        prefix: 'wf_',
        windowTypeName: 'RemoteDesktop',
        peerId: 'peerA',
        display: 2,
        readPeerOption: (id, key) => peerStore['$id:$key'] ?? '',
        readLocalOption: (key) => localStore[key] ?? '',
      );
      expect(legacyPeer.rawPos, '1200,800,100,100,0,0');
      expect(legacyPeer.matchedDisplayExact, isFalse);
      expect(legacyPeer.applyWindowOffset, isFalse);
      expect(legacyPeer.applyDisplayOffset, isTrue);

      // 3. Unknown peer falls back to local option with both offsets.
      final localFallback = resolveVibeRestoredWindowPosition(
        isMacOSHost: true,
        prefix: 'wf_',
        windowTypeName: 'RemoteDesktop',
        peerId: 'peerUnknown',
        display: 1,
        readPeerOption: (id, key) => peerStore['$id:$key'] ?? '',
        readLocalOption: (key) => localStore[key] ?? '',
      );
      expect(localFallback.rawPos, '1280,720,20,20,0,0');
      expect(localFallback.applyWindowOffset, isTrue);
      expect(localFallback.applyDisplayOffset, isTrue);

      // 4. Non-macOS ignores macOS exact display key and preserves legacy path.
      final nonMac = resolveVibeRestoredWindowPosition(
        isMacOSHost: false,
        prefix: 'wf_',
        windowTypeName: 'RemoteDesktop',
        peerId: 'peerA',
        display: 1,
        readPeerOption: (id, key) => peerStore['$id:$key'] ?? '',
        readLocalOption: (key) => localStore[key] ?? '',
      );
      expect(nonMac.rawPos, '1200,800,100,100,0,0');
      expect(nonMac.matchedDisplayExact, isFalse);
      expect(nonMac.applyDisplayOffset, isTrue);
    });

    test('VibeRememberLastDisplayPreference & peer display storage rules',
        () async {
      final localStore = <String, String>{};
      expect(
        VibeRememberLastDisplayPreference.load(
          reader: (k) => localStore[k] ?? '',
        ),
        isTrue,
      );

      await VibeRememberLastDisplayPreference.save(
        false,
        writer: (k, v) async => localStore[k] = v,
      );
      expect(localStore[kOptionVibeRememberLastDisplay], 'N');
      expect(
        VibeRememberLastDisplayPreference.load(
          reader: (k) => localStore[k] ?? '',
        ),
        isFalse,
      );

      await VibeRememberLastDisplayPreference.save(
        true,
        writer: (k, v) async => localStore[k] = v,
      );
      expect(localStore[kOptionVibeRememberLastDisplay], 'Y');
      expect(
        VibeRememberLastDisplayPreference.load(
          reader: (k) => localStore[k] ?? '',
        ),
        isTrue,
      );

      final peerStore = <String, String>{};
      saveVibePeerLastDisplay(
        'peer-1',
        2,
        writer: (id, k, v) => peerStore['$id:$k'] = v,
      );
      expect(
        loadVibePeerLastDisplay(
          'peer-1',
          reader: (id, k) => peerStore['$id:$k'] ?? '',
        ),
        2,
      );

      // Negative / kAllDisplayValue must never overwrite saved single display.
      saveVibePeerLastDisplay(
        'peer-1',
        kAllDisplayValue,
        writer: (id, k, v) => peerStore['$id:$k'] = v,
      );
      expect(
        loadVibePeerLastDisplay(
          'peer-1',
          reader: (id, k) => peerStore['$id:$k'] ?? '',
        ),
        2,
      );
    });

    testWidgets(
        'VibeLocalSettingsView exposes bilingual rememberLastDisplaySwitchKey',
        (tester) async {
      bool? lastValue;
      await tester.pumpWidget(_wrapGlassApp(
        VibeLocalSettingsView(
          snapshot: const VibeLocalSettingsSnapshot(
            allowIncoming: true,
            privacyAutoMute: false,
            defaultPrivacyMode: false,
            defaultLockAfterSessionEnd: false,
            keepAwakeWhenIdle: false,
            gatewayHost: 'vr.example.invalid',
            wssEnabled: true,
            svcStatus: SvcStatus.ready,
            rememberLastDisplay: true,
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
          onToggleRememberLastDisplay: (v) => lastValue = v,
        ),
        locale: VibeLocale.zhCn,
      ));

      final switchFinder =
          find.byKey(VibeLocalSettingsView.rememberLastDisplaySwitchKey);
      expect(switchFinder, findsOneWidget);
      expect(find.text('记住每台设备上次查看的屏幕'), findsOneWidget);

      await tester.ensureVisible(switchFinder);
      await tester.tap(switchFinder);
      await tester.pump();
      expect(lastValue, isFalse);
    });
  });
}
