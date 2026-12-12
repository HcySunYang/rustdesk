import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_hbb/common/vibe_l10n/vibe_l10n.dart';
import 'package:flutter_hbb/consts.dart'
    show kOptionVibeDropTargetSubdir, kPeerPlatformWindows;
import 'package:flutter_hbb/generated_bridge.dart'
    if (dart.library.html) 'package:flutter_hbb/web/bridge.dart'
    show EventToUI, EventToUI_Event;
import 'package:flutter_hbb/models/platform_model.dart';
import 'package:uuid/uuid.dart';

const String kVibeDefaultDropTargetSubdir = 'Desktop';

/// Sanitizes the configured remote drop target subdirectory.
///
/// Strips leading/trailing separators, normalizes backslashes, and rejects any
/// path-traversal (`..`), drive-letter (`:`), or control-character segment,
/// falling back safely to `'Desktop'`.
String sanitizeVibeDropTargetSubdir(String raw) {
  final normalized = raw.replaceAll('\\', '/').trim();
  if (normalized.isEmpty) return kVibeDefaultDropTargetSubdir;
  for (final codeUnit in normalized.codeUnits) {
    if (codeUnit < 0x20 || codeUnit == 0x7f) {
      return kVibeDefaultDropTargetSubdir;
    }
  }
  final segments = <String>[];
  for (final rawSeg in normalized.split('/')) {
    final seg = rawSeg.trim();
    if (seg.isEmpty || seg == '.') continue;
    if (seg == '..' || seg.contains(':')) {
      return kVibeDefaultDropTargetSubdir;
    }
    segments.add(seg);
  }
  if (segments.isEmpty) return kVibeDefaultDropTargetSubdir;
  return segments.join('/');
}

/// Joins [remoteHome] and sanitized [subdir] cleanly for POSIX or Windows hosts.
String resolveVibeDropTargetDir(
  String remoteHome,
  String subdir, {
  bool isWindows = false,
}) {
  final cleanSubdir = sanitizeVibeDropTargetSubdir(subdir);
  final sep = isWindows ? '\\' : '/';
  final formattedSubdir =
      isWindows ? cleanSubdir.replaceAll('/', '\\') : cleanSubdir;
  var cleanHome = remoteHome.trim();
  while (cleanHome.length > 1 &&
      (cleanHome.endsWith('/') || cleanHome.endsWith('\\'))) {
    cleanHome = cleanHome.substring(0, cleanHome.length - 1);
  }
  if (cleanHome.isEmpty) return formattedSubdir;
  if (cleanHome == '/' || cleanHome == '\\') {
    return '$sep$formattedSubdir';
  }
  return '$cleanHome$sep$formattedSubdir';
}

/// Joins a remote target directory and a dropped child entry's basename.
String joinVibeRemoteChildPath(
  String targetDir,
  String itemName, {
  bool isWindows = false,
}) {
  final sep = isWindows ? '\\' : '/';
  var cleanDir = targetDir.trim();
  while (cleanDir.length > 1 &&
      (cleanDir.endsWith('/') || cleanDir.endsWith('\\'))) {
    cleanDir = cleanDir.substring(0, cleanDir.length - 1);
  }
  final cleanName = _extractBasename(itemName);
  if (cleanDir.isEmpty) return cleanName;
  if (cleanDir == '/' || cleanDir == '\\') {
    return '$sep$cleanName';
  }
  return '$cleanDir$sep$cleanName';
}

String _extractBasename(String rawPath) {
  var trimmed = rawPath.trim();
  while (trimmed.length > 1 &&
      (trimmed.endsWith('/') || trimmed.endsWith('\\'))) {
    trimmed = trimmed.substring(0, trimmed.length - 1);
  }
  final slashIdx = trimmed.lastIndexOf('/');
  final backslashIdx = trimmed.lastIndexOf('\\');
  final splitIdx = slashIdx > backslashIdx ? slashIdx : backslashIdx;
  if (splitIdx >= 0 && splitIdx + 1 < trimmed.length) {
    return trimmed.substring(splitIdx + 1);
  }
  return trimmed;
}

/// One validated local file or folder dropped onto the remote desktop canvas.
@immutable
class VibeDroppedLocalItem {
  const VibeDroppedLocalItem({
    required this.path,
    required this.name,
    required this.isDirectory,
    required this.size,
  });

  final String path;
  final String name;
  final bool isDirectory;
  final int size;

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is VibeDroppedLocalItem &&
        other.path == path &&
        other.name == name &&
        other.isDirectory == isDirectory &&
        other.size == size;
  }

  @override
  int get hashCode => Object.hash(path, name, isDirectory, size);
}

/// Validates dropped local filesystem paths synchronously and skips missing ones.
List<VibeDroppedLocalItem> inspectVibeLocalDropPaths(List<String> paths) {
  final items = <VibeDroppedLocalItem>[];
  final seen = <String>{};
  for (final rawPath in paths) {
    final path = rawPath.trim();
    if (path.isEmpty || !seen.add(path)) continue;
    try {
      final type = FileSystemEntity.typeSync(path, followLinks: true);
      if (type == FileSystemEntityType.notFound) continue;
      final isDir = type == FileSystemEntityType.directory;
      final size = isDir ? 0 : File(path).lengthSync();
      final name = _extractBasename(path);
      if (name.isEmpty) continue;
      items.add(
        VibeDroppedLocalItem(
          path: path,
          name: name,
          isDirectory: isDir,
          size: size < 0 ? 0 : size,
        ),
      );
    } catch (e) {
      debugPrint('Skipping unreadable dropped path $path: $e');
    }
  }
  return items;
}

/// Active inline overwrite confirmation prompt surfaced inside the progress pill.
@immutable
class VibeDropConflictPrompt {
  const VibeDropConflictPrompt({
    required this.jobId,
    required this.fileName,
    required this.fileNum,
    required this.isDir,
    this.isIdentical = false,
  });

  final int jobId;
  final String fileName;
  final int fileNum;
  final bool isDir;
  final bool isIdentical;

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is VibeDropConflictPrompt &&
        other.jobId == jobId &&
        other.fileName == fileName &&
        other.fileNum == fileNum &&
        other.isDir == isDir &&
        other.isIdentical == isIdentical;
  }

  @override
  int get hashCode => Object.hash(jobId, fileName, fileNum, isDir, isIdentical);
}

enum VibeCanvasDropPhase {
  idle,
  connecting,
  uploading,
  conflict,
  completed,
  error,
}

/// Immutable UI snapshot rendered by [VibeCanvasUploadProgressPill].
@immutable
class VibeCanvasDropState {
  const VibeCanvasDropState({
    this.phase = VibeCanvasDropPhase.idle,
    this.targetSubdir = kVibeDefaultDropTargetSubdir,
    this.remoteTargetDir,
    this.totalCount = 0,
    this.completedCount = 0,
    this.currentFileName = '',
    this.totalBytes = 0,
    this.finishedBytes = 0,
    this.speedBytesPerSec = 0,
    this.conflict,
    this.errorMessage,
  });

  static const VibeCanvasDropState idle = VibeCanvasDropState();

  final VibeCanvasDropPhase phase;
  final String targetSubdir;
  final String? remoteTargetDir;
  final int totalCount;
  final int completedCount;
  final String currentFileName;
  final int totalBytes;
  final int finishedBytes;
  final double speedBytesPerSec;
  final VibeDropConflictPrompt? conflict;
  final String? errorMessage;

  bool get isVisible => phase != VibeCanvasDropPhase.idle;

  bool get isActive =>
      phase == VibeCanvasDropPhase.connecting ||
      phase == VibeCanvasDropPhase.uploading ||
      phase == VibeCanvasDropPhase.conflict;

  /// Aggregate progress in `[0.0, 1.0]`, or `null` when indeterminate.
  double? get progress {
    if (phase == VibeCanvasDropPhase.completed) return 1.0;
    if (phase == VibeCanvasDropPhase.connecting) return null;
    if (totalBytes > 0) {
      return (finishedBytes / totalBytes).clamp(0.0, 1.0);
    }
    if (totalCount > 0 && completedCount > 0) {
      return (completedCount / totalCount).clamp(0.0, 1.0);
    }
    return null;
  }

  VibeCanvasDropState copyWith({
    VibeCanvasDropPhase? phase,
    String? targetSubdir,
    String? remoteTargetDir,
    bool clearRemoteTargetDir = false,
    int? totalCount,
    int? completedCount,
    String? currentFileName,
    int? totalBytes,
    int? finishedBytes,
    double? speedBytesPerSec,
    VibeDropConflictPrompt? conflict,
    bool clearConflict = false,
    String? errorMessage,
    bool clearErrorMessage = false,
  }) {
    return VibeCanvasDropState(
      phase: phase ?? this.phase,
      targetSubdir: targetSubdir ?? this.targetSubdir,
      remoteTargetDir: clearRemoteTargetDir
          ? null
          : (remoteTargetDir ?? this.remoteTargetDir),
      totalCount: totalCount ?? this.totalCount,
      completedCount: completedCount ?? this.completedCount,
      currentFileName: currentFileName ?? this.currentFileName,
      totalBytes: totalBytes ?? this.totalBytes,
      finishedBytes: finishedBytes ?? this.finishedBytes,
      speedBytesPerSec: speedBytesPerSec ?? this.speedBytesPerSec,
      conflict: clearConflict ? null : (conflict ?? this.conflict),
      errorMessage:
          clearErrorMessage ? null : (errorMessage ?? this.errorMessage),
    );
  }
}

enum VibeCanvasDropStreamEventType {
  closed,
  peerInfo,
  fileDir,
  jobProgress,
  jobDone,
  jobError,
  overrideFileConfirm,
  msgbox,
}

/// Normalized event emitted from the isolated file-transfer session stream.
@immutable
class VibeCanvasDropStreamEvent {
  const VibeCanvasDropStreamEvent._({
    required this.type,
    this.platform = '',
    this.isLocal = false,
    this.dirId = 0,
    this.dirPath = '',
    this.jobId = 0,
    this.fileNum = 0,
    this.finishedBytes = 0,
    this.speedBytesPerSec = 0,
    this.error = '',
    this.readPath = '',
    this.isUpload = true,
    this.isIdentical = false,
    this.msgType = '',
    this.title = '',
    this.text = '',
  });

  const VibeCanvasDropStreamEvent.closed()
      : this._(type: VibeCanvasDropStreamEventType.closed);

  const VibeCanvasDropStreamEvent.peerInfo({required String platform})
      : this._(
          type: VibeCanvasDropStreamEventType.peerInfo,
          platform: platform,
        );

  const VibeCanvasDropStreamEvent.fileDir({
    required bool isLocal,
    required int dirId,
    required String dirPath,
  }) : this._(
          type: VibeCanvasDropStreamEventType.fileDir,
          isLocal: isLocal,
          dirId: dirId,
          dirPath: dirPath,
        );

  const VibeCanvasDropStreamEvent.jobProgress({
    required int jobId,
    required int fileNum,
    required int finishedBytes,
    required double speedBytesPerSec,
  }) : this._(
          type: VibeCanvasDropStreamEventType.jobProgress,
          jobId: jobId,
          fileNum: fileNum,
          finishedBytes: finishedBytes,
          speedBytesPerSec: speedBytesPerSec,
        );

  const VibeCanvasDropStreamEvent.jobDone({
    required int jobId,
    required int fileNum,
  }) : this._(
          type: VibeCanvasDropStreamEventType.jobDone,
          jobId: jobId,
          fileNum: fileNum,
        );

  const VibeCanvasDropStreamEvent.jobError({
    required int jobId,
    required int fileNum,
    required String error,
  }) : this._(
          type: VibeCanvasDropStreamEventType.jobError,
          jobId: jobId,
          fileNum: fileNum,
          error: error,
        );

  const VibeCanvasDropStreamEvent.overrideFileConfirm({
    required int jobId,
    required int fileNum,
    required String readPath,
    required bool isUpload,
    required bool isIdentical,
  }) : this._(
          type: VibeCanvasDropStreamEventType.overrideFileConfirm,
          jobId: jobId,
          fileNum: fileNum,
          readPath: readPath,
          isUpload: isUpload,
          isIdentical: isIdentical,
        );

  const VibeCanvasDropStreamEvent.msgbox({
    required String msgType,
    required String title,
    required String text,
  }) : this._(
          type: VibeCanvasDropStreamEventType.msgbox,
          msgType: msgType,
          title: title,
          text: text,
        );

  final VibeCanvasDropStreamEventType type;
  final String platform;
  final bool isLocal;
  final int dirId;
  final String dirPath;
  final int jobId;
  final int fileNum;
  final int finishedBytes;
  final double speedBytesPerSec;
  final String error;
  final String readPath;
  final bool isUpload;
  final bool isIdentical;
  final String msgType;
  final String title;
  final String text;
}

int _parseFlexibleInt(dynamic raw) {
  if (raw == null) return 0;
  if (raw is int) return raw;
  if (raw is double) return raw.round();
  final str = raw.toString().trim();
  final asInt = int.tryParse(str);
  if (asInt != null) return asInt;
  final asDouble = double.tryParse(str);
  return asDouble?.round() ?? 0;
}

double _parseFlexibleDouble(dynamic raw) {
  if (raw == null) return 0;
  if (raw is double) return raw;
  if (raw is int) return raw.toDouble();
  return double.tryParse(raw.toString().trim()) ?? 0;
}

/// Parses a raw `EventToUI_Event.field0` JSON payload emitted by Rust into a
/// typed [VibeCanvasDropStreamEvent], or `null` if irrelevant.
VibeCanvasDropStreamEvent? parseVibeCanvasDropRawEvent(String raw) {
  if (raw == 'close') {
    return const VibeCanvasDropStreamEvent.closed();
  }
  try {
    final decoded = jsonDecode(raw);
    if (decoded is! Map) return null;
    final name = decoded['name']?.toString() ?? '';
    switch (name) {
      case 'peer_info':
        return VibeCanvasDropStreamEvent.peerInfo(
          platform: decoded['platform']?.toString() ?? '',
        );
      case 'file_dir':
        final isLocal = decoded['is_local']?.toString() == 'true';
        final rawValue = decoded['value'];
        String dirPath = '';
        int dirId = 0;
        if (rawValue is String && rawValue.isNotEmpty) {
          final fd = jsonDecode(rawValue);
          if (fd is Map) {
            dirPath = fd['path']?.toString() ?? '';
            dirId = _parseFlexibleInt(fd['id']);
          }
        } else if (rawValue is Map) {
          dirPath = rawValue['path']?.toString() ?? '';
          dirId = _parseFlexibleInt(rawValue['id']);
        }
        return VibeCanvasDropStreamEvent.fileDir(
          isLocal: isLocal,
          dirId: dirId,
          dirPath: dirPath,
        );
      case 'job_progress':
        return VibeCanvasDropStreamEvent.jobProgress(
          jobId: _parseFlexibleInt(decoded['id']),
          fileNum: _parseFlexibleInt(decoded['file_num']),
          finishedBytes: _parseFlexibleInt(decoded['finished_size']),
          speedBytesPerSec: _parseFlexibleDouble(decoded['speed']),
        );
      case 'job_done':
        return VibeCanvasDropStreamEvent.jobDone(
          jobId: _parseFlexibleInt(decoded['id']),
          fileNum: _parseFlexibleInt(decoded['file_num']),
        );
      case 'job_error':
        return VibeCanvasDropStreamEvent.jobError(
          jobId: _parseFlexibleInt(decoded['id']),
          fileNum: _parseFlexibleInt(decoded['file_num']),
          error: decoded['err']?.toString() ?? '',
        );
      case 'override_file_confirm':
        final readPath = decoded['read_path']?.toString() ??
            decoded['file_name']?.toString() ??
            decoded['path']?.toString() ??
            '';
        return VibeCanvasDropStreamEvent.overrideFileConfirm(
          jobId: _parseFlexibleInt(decoded['id']),
          fileNum: _parseFlexibleInt(decoded['file_num']),
          readPath: readPath,
          isUpload: decoded['is_upload']?.toString() != 'false',
          isIdentical: decoded['is_identical']?.toString() == 'true',
        );
      case 'msgbox':
        return VibeCanvasDropStreamEvent.msgbox(
          msgType: decoded['type']?.toString() ?? '',
          title: decoded['title']?.toString() ?? '',
          text: decoded['text']?.toString() ?? '',
        );
      default:
        return null;
    }
  } catch (_) {
    return null;
  }
}

/// Abstract bridge for isolated drag-and-drop file upload sessions.
///
/// Implementations MUST run on a dedicated `isFileTransfer: true` [SessionID]
/// and NEVER touch the main desktop `FFI`, `dialogManager`, or shared `FileModel`.
abstract class VibeCanvasDropAdapter {
  String loadTargetSubdir();

  int nextJobId();

  Future<Stream<VibeCanvasDropStreamEvent>> startIsolatedFileSession({
    required UuidValue sessionId,
    required String peerId,
    required bool forceRelay,
    required String password,
    required bool isSharedPassword,
    required String? connToken,
    required String loginMethod,
  });

  Future<String> getSavedRemoteDir(UuidValue sessionId);

  Future<void> requestRemoteHomeDir(UuidValue sessionId);

  Future<void> sendFile({
    required UuidValue sessionId,
    required int jobId,
    required String localPath,
    required String remoteTargetPath,
    required bool isDir,
  });

  Future<void> confirmOverride({
    required UuidValue sessionId,
    required int jobId,
    required int fileNum,
    required bool override,
  });

  Future<void> cancelJob({
    required UuidValue sessionId,
    required int jobId,
  });

  Future<void> closeSession({required UuidValue sessionId});
}

/// Production FFI adapter backed directly by `bind.sessionAddSync` /
/// `bind.sessionStart` on an isolated `isFileTransfer: true` [SessionID].
class NativeVibeCanvasDropAdapter implements VibeCanvasDropAdapter {
  NativeVibeCanvasDropAdapter();

  int _fallbackJobId = 10000;

  @override
  String loadTargetSubdir() {
    try {
      final raw = bind.getLocalFlutterOption(k: kOptionVibeDropTargetSubdir);
      return sanitizeVibeDropTargetSubdir(raw);
    } catch (_) {
      return kVibeDefaultDropTargetSubdir;
    }
  }

  @override
  int nextJobId() {
    try {
      final raw = bind.mainGetCommonSync(key: 'transfer-job-id');
      final parsed = int.tryParse(raw.trim());
      if (parsed != null && parsed > 0) {
        return parsed;
      }
    } catch (e) {
      debugPrint('Fallback transfer job id for canvas drop: $e');
    }
    _fallbackJobId++;
    return _fallbackJobId;
  }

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
    final addRes = bind.sessionAddSync(
      sessionId: sessionId,
      id: peerId,
      isFileTransfer: true,
      isViewCamera: false,
      isPortForward: false,
      isRdp: false,
      isTerminal: false,
      switchUuid: '',
      forceRelay: forceRelay,
      password: password,
      isSharedPassword: isSharedPassword,
      connToken: connToken,
      loginMethod: loginMethod,
    );
    if (addRes.isNotEmpty) {
      throw StateError(addRes);
    }
    try {
      final Stream<EventToUI> rawStream =
          bind.sessionStart(sessionId: sessionId, id: peerId);
      final controller = StreamController<VibeCanvasDropStreamEvent>();
      late final StreamSubscription<EventToUI> sub;
      sub = rawStream.listen(
        (message) {
          if (controller.isClosed) return;
          if (message is EventToUI_Event) {
            final parsed = parseVibeCanvasDropRawEvent(message.field0);
            if (parsed != null) {
              controller.add(parsed);
            }
          }
        },
        onError: (Object err, StackTrace st) {
          if (!controller.isClosed) {
            controller.addError(err, st);
          }
        },
        onDone: () {
          if (!controller.isClosed) {
            controller.close();
          }
        },
      );
      controller.onCancel = () => sub.cancel();
      return controller.stream;
    } catch (_) {
      await closeSession(sessionId: sessionId);
      rethrow;
    }
  }

  @override
  Future<String> getSavedRemoteDir(UuidValue sessionId) async {
    try {
      return (await bind.sessionGetPeerOption(
        sessionId: sessionId,
        name: 'remote_dir',
      ))
          .trim();
    } catch (_) {
      return '';
    }
  }

  @override
  Future<void> requestRemoteHomeDir(UuidValue sessionId) {
    return bind.sessionReadRemoteDir(
      sessionId: sessionId,
      path: '',
      includeHidden: false,
    );
  }

  @override
  Future<void> sendFile({
    required UuidValue sessionId,
    required int jobId,
    required String localPath,
    required String remoteTargetPath,
    required bool isDir,
  }) {
    return bind.sessionSendFiles(
      sessionId: sessionId,
      actId: jobId,
      path: localPath,
      to: remoteTargetPath,
      fileNum: 0,
      includeHidden: true,
      isRemote: false,
      isDir: isDir,
    );
  }

  @override
  Future<void> confirmOverride({
    required UuidValue sessionId,
    required int jobId,
    required int fileNum,
    required bool override,
  }) {
    return bind.sessionSetConfirmOverrideFile(
      sessionId: sessionId,
      actId: jobId,
      fileNum: fileNum,
      needOverride: override,
      remember: false,
      isUpload: true,
    );
  }

  @override
  Future<void> cancelJob({
    required UuidValue sessionId,
    required int jobId,
  }) {
    return bind.sessionCancelJob(sessionId: sessionId, actId: jobId);
  }

  @override
  Future<void> closeSession({required UuidValue sessionId}) async {
    try {
      await bind.sessionClose(sessionId: sessionId);
    } catch (e) {
      debugPrint('Failed to close isolated canvas drop session: $e');
    }
  }
}

class _TrackedDropJob {
  _TrackedDropJob({
    required this.jobId,
    required this.item,
  });

  final int jobId;
  final VibeDroppedLocalItem item;
  int finishedBytes = 0;
  double speedBytesPerSec = 0;
  bool done = false;
  bool canceled = false;
  String? error;
}

/// Isolated drag-and-drop upload controller scoped to a single [RemotePage].
///
/// Opens and reuses a dedicated `isFileTransfer: true` session, uploads dropped
/// Finder files/folders to the remote target directory (`~/Desktop` by default),
/// exposes inline overwrite conflict controls without modal dialogs, and shuts
/// down automatically after idle timeout or page disposal.
class VibeCanvasDropController extends ChangeNotifier {
  VibeCanvasDropController({
    required this.peerId,
    this.forceRelay = false,
    this.password = '',
    this.isSharedPassword = false,
    this.connTokenProvider,
    this.loginMethodProvider,
    this.loginMethod = '',
    this.remoteIsWindowsHint = false,
    this.connectTimeout = const Duration(seconds: 15),
    this.autoDismissDelay = const Duration(seconds: 3),
    this.idleCloseDelay = const Duration(seconds: 60),
    this.onBatchCompleted,
    this.onErrorToast,
    VibeCanvasDropAdapter? adapter,
    List<VibeDroppedLocalItem> Function(List<String> paths)? pathInspector,
    UuidValue Function()? sessionIdFactory,
  })  : _adapter = adapter ?? NativeVibeCanvasDropAdapter(),
        _pathInspector = pathInspector ?? inspectVibeLocalDropPaths,
        _sessionIdFactory = sessionIdFactory ?? (() => const Uuid().v4obj()) {
    _remoteIsWindows = remoteIsWindowsHint;
    _state = VibeCanvasDropState(
      targetSubdir: _adapter.loadTargetSubdir(),
    );
  }

  final String peerId;
  final bool forceRelay;
  final String password;
  final bool isSharedPassword;
  final String? Function()? connTokenProvider;
  final String Function()? loginMethodProvider;
  final String loginMethod;
  final bool remoteIsWindowsHint;
  final Duration connectTimeout;
  final Duration autoDismissDelay;
  final Duration idleCloseDelay;
  final void Function(int uploadedCount, String targetSubdir)? onBatchCompleted;
  final void Function(String message)? onErrorToast;

  final VibeCanvasDropAdapter _adapter;
  final List<VibeDroppedLocalItem> Function(List<String> paths) _pathInspector;
  final UuidValue Function() _sessionIdFactory;

  VibeCanvasDropState _state = VibeCanvasDropState.idle;
  bool _disposed = false;
  bool _remoteIsWindows = false;
  UuidValue? _sessionId;
  StreamSubscription<VibeCanvasDropStreamEvent>? _streamSub;
  String? _remoteHomeDir;
  String _savedRemoteDir = '';
  bool _requestedExplicitHome = false;
  bool _connecting = false;

  final List<VibeDroppedLocalItem> _pendingItems = [];
  final Map<int, _TrackedDropJob> _jobs = {};
  final Queue<VibeDropConflictPrompt> _conflictQueue = Queue();

  Timer? _connectTimer;
  Timer? _autoDismissTimer;
  Timer? _idleCloseTimer;

  VibeCanvasDropState get state => _state;

  bool get isDisposed => _disposed;

  String get targetSubdir => _state.targetSubdir;

  void _emit(VibeCanvasDropState next) {
    _state = next;
    if (!_disposed) {
      notifyListeners();
    }
  }

  /// Inspects dropped filesystem paths and enqueues valid local files/folders.
  Future<void> enqueueLocalPaths(List<String> paths) async {
    if (_disposed) return;
    final items = _pathInspector(paths);
    if (items.isEmpty) {
      final msg = VibeL10n.current.canvasDropNoValidFiles;
      onErrorToast?.call(msg);
      return;
    }
    await enqueueLocalItems(items);
  }

  /// Enqueues already-validated local items for upload.
  Future<void> enqueueLocalItems(List<VibeDroppedLocalItem> items) async {
    if (_disposed || items.isEmpty) return;

    _autoDismissTimer?.cancel();
    _autoDismissTimer = null;
    _idleCloseTimer?.cancel();
    _idleCloseTimer = null;

    final targetSubdir = _adapter.loadTargetSubdir();
    if (_state.phase == VibeCanvasDropPhase.completed ||
        _state.phase == VibeCanvasDropPhase.error ||
        _state.phase == VibeCanvasDropPhase.idle) {
      _jobs.clear();
      _conflictQueue.clear();
    }

    _pendingItems.addAll(items);

    if (_sessionId != null && _remoteHomeDir != null && !_connecting) {
      _dispatchPendingItems(targetSubdir);
      return;
    }

    _emit(
      _state.copyWith(
        phase: VibeCanvasDropPhase.connecting,
        targetSubdir: targetSubdir,
        totalCount: _jobs.length + _pendingItems.length,
        currentFileName: items.first.name,
        clearConflict: true,
        clearErrorMessage: true,
      ),
    );

    if (_connecting || _sessionId != null) {
      return;
    }

    await _startIsolatedSession(targetSubdir);
  }

  Future<void> _startIsolatedSession(String targetSubdir) async {
    _connecting = true;
    final sid = _sessionIdFactory();
    _sessionId = sid;
    _remoteHomeDir = null;
    _savedRemoteDir = '';
    _requestedExplicitHome = false;

    _connectTimer?.cancel();
    _connectTimer = Timer(connectTimeout, () {
      if (_disposed || _remoteHomeDir != null || _sessionId != sid) return;
      unawaited(_failBatch(
        VibeL10n.current.canvasDropConnectTimeout,
        closeSession: true,
      ));
    });

    try {
      final resolvedLoginMethod = loginMethod.isNotEmpty
          ? loginMethod
          : (loginMethodProvider?.call() ?? '');
      final stream = await _adapter.startIsolatedFileSession(
        sessionId: sid,
        peerId: peerId,
        forceRelay: forceRelay,
        password: password,
        isSharedPassword: isSharedPassword,
        connToken: connTokenProvider?.call(),
        loginMethod: resolvedLoginMethod,
      );
      if (_disposed || _sessionId != sid) {
        await _adapter.closeSession(sessionId: sid);
        return;
      }
      _savedRemoteDir = await _adapter.getSavedRemoteDir(sid);
      if (_disposed || _sessionId != sid) {
        await _adapter.closeSession(sessionId: sid);
        return;
      }
      _streamSub = stream.listen(
        (event) => _handleStreamEvent(sid, event),
        onError: (Object err) {
          if (_disposed || _sessionId != sid) return;
          unawaited(_failBatch(
            err.toString(),
            closeSession: true,
          ));
        },
        onDone: () {
          if (_disposed || _sessionId != sid) return;
          _handleSessionClosed(sid);
        },
      );
    } catch (e) {
      if (_disposed || _sessionId != sid) return;
      await _failBatch(e.toString(), closeSession: true);
    }
  }

  void _handleStreamEvent(UuidValue sid, VibeCanvasDropStreamEvent event) {
    if (_disposed || _sessionId != sid) return;

    switch (event.type) {
      case VibeCanvasDropStreamEventType.peerInfo:
        if (event.platform.isNotEmpty) {
          _remoteIsWindows = event.platform == kPeerPlatformWindows;
        }
        break;

      case VibeCanvasDropStreamEventType.fileDir:
        if (event.isLocal || event.dirId != 0 || event.dirPath.isEmpty) {
          return;
        }
        if (_remoteHomeDir == null) {
          String trimTrailingSep(String p) {
            var s = p.trim();
            while (s.length > 1 && (s.endsWith('/') || s.endsWith('\\'))) {
              s = s.substring(0, s.length - 1);
            }
            return s;
          }

          if (!_requestedExplicitHome &&
              _savedRemoteDir.isNotEmpty &&
              trimTrailingSep(event.dirPath) ==
                  trimTrailingSep(_savedRemoteDir)) {
            _requestedExplicitHome = true;
            unawaited(
              _adapter.requestRemoteHomeDir(sid).catchError((Object e) {
                debugPrint('Failed to request remote home dir: $e');
              }),
            );
            return;
          }
          _connectTimer?.cancel();
          _connectTimer = null;
          _connecting = false;
          _remoteHomeDir = event.dirPath;
          _dispatchPendingItems(_state.targetSubdir);
        }
        break;

      case VibeCanvasDropStreamEventType.jobProgress:
        final job = _jobs[event.jobId];
        if (job == null || job.done || job.canceled) return;
        job.finishedBytes = event.finishedBytes;
        job.speedBytesPerSec = event.speedBytesPerSec;
        _refreshUploadingState(currentFileName: job.item.name);
        break;

      case VibeCanvasDropStreamEventType.jobDone:
        final job = _jobs[event.jobId];
        if (job == null || job.done || job.canceled) return;
        job.done = true;
        if (job.item.size > 0) {
          job.finishedBytes = job.item.size;
        }
        job.speedBytesPerSec = 0;
        _removeConflictsForJob(event.jobId);
        _evaluateBatchCompletion();
        break;

      case VibeCanvasDropStreamEventType.jobError:
        final job = _jobs[event.jobId];
        if (job == null || job.canceled) return;
        _removeConflictsForJob(event.jobId);
        if (event.error.trim().toLowerCase() == 'skipped') {
          job.done = true;
          if (job.item.size > 0) {
            job.finishedBytes = job.item.size;
          }
          job.speedBytesPerSec = 0;
          _evaluateBatchCompletion();
          return;
        }
        job.done = true;
        job.error = event.error.trim().isNotEmpty
            ? event.error.trim()
            : VibeL10n.current.canvasDropFailedTitle;
        job.speedBytesPerSec = 0;
        _evaluateBatchCompletion();
        break;

      case VibeCanvasDropStreamEventType.overrideFileConfirm:
        if (!event.isUpload) return;
        final job = _jobs[event.jobId];
        if (job == null || job.done || job.canceled) return;
        final fileName = event.readPath.trim().isNotEmpty
            ? _extractBasename(event.readPath)
            : job.item.name;
        final prompt = VibeDropConflictPrompt(
          jobId: event.jobId,
          fileName: fileName,
          fileNum: event.fileNum,
          isDir: job.item.isDirectory,
          isIdentical: event.isIdentical,
        );
        _conflictQueue.addLast(prompt);
        _refreshUploadingState(currentFileName: fileName);
        break;

      case VibeCanvasDropStreamEventType.msgbox:
        _handleMsgBoxEvent(sid, event);
        break;

      case VibeCanvasDropStreamEventType.closed:
        _handleSessionClosed(sid);
        break;
    }
  }

  void _handleMsgBoxEvent(UuidValue sid, VibeCanvasDropStreamEvent event) {
    final msgType = event.msgType.toLowerCase();
    if (msgType == 'input-password' ||
        msgType == 're-input-password' ||
        msgType == 'input-2fa') {
      unawaited(_failBatch(
        VibeL10n.current.canvasDropPasswordRequired,
        closeSession: true,
      ));
      return;
    }
    if (msgType.contains('error') ||
        event.title == 'Connection Error' ||
        msgType == 'custom-nocancel') {
      final message = event.text.trim().isNotEmpty
          ? event.text.trim()
          : VibeL10n.current.canvasDropFailedTitle;
      unawaited(_failBatch(message, closeSession: true));
    }
  }

  void _handleSessionClosed(UuidValue sid) {
    if (_sessionId != sid) return;
    _connectTimer?.cancel();
    _connectTimer = null;
    _streamSub = null;
    _sessionId = null;
    _remoteHomeDir = null;
    _connecting = false;

    final hasUnfinished = _pendingItems.isNotEmpty ||
        _jobs.values.any((j) => !j.done && !j.canceled);
    if (hasUnfinished) {
      unawaited(_failBatch(
        VibeL10n.current.canvasDropFailedTitle,
        closeSession: false,
      ));
    }
  }

  void _dispatchPendingItems(String targetSubdir) {
    final sid = _sessionId;
    final home = _remoteHomeDir;
    if (sid == null || home == null) return;
    if (_pendingItems.isEmpty) {
      _evaluateBatchCompletion();
      return;
    }

    final targetDir = resolveVibeDropTargetDir(
      home,
      targetSubdir,
      isWindows: _remoteIsWindows,
    );
    final itemsToSend = List<VibeDroppedLocalItem>.from(_pendingItems);
    _pendingItems.clear();

    for (final item in itemsToSend) {
      final jobId = _adapter.nextJobId();
      final job = _TrackedDropJob(jobId: jobId, item: item);
      _jobs[jobId] = job;
      final remoteChildPath = joinVibeRemoteChildPath(
        targetDir,
        item.name,
        isWindows: _remoteIsWindows,
      );
      unawaited(
        _adapter
            .sendFile(
          sessionId: sid,
          jobId: jobId,
          localPath: item.path,
          remoteTargetPath: remoteChildPath,
          isDir: item.isDirectory,
        )
            .catchError((Object err) {
          if (_disposed || _sessionId != sid) return;
          job.done = true;
          job.error = err.toString();
          _evaluateBatchCompletion();
        }),
      );
    }

    _refreshUploadingState(
      targetSubdir: targetSubdir,
      remoteTargetDir: targetDir,
      currentFileName: itemsToSend.first.name,
    );
  }

  void _refreshUploadingState({
    String? targetSubdir,
    String? remoteTargetDir,
    String? currentFileName,
  }) {
    final activeJobs = _jobs.values.where((j) => !j.canceled).toList();
    final totalCount = activeJobs.length + _pendingItems.length;
    final completedCount = activeJobs.where((j) => j.done).length;
    var totalBytes = 0;
    var finishedBytes = 0;
    double speed = 0;
    for (final job in activeJobs) {
      totalBytes += job.item.size;
      if (job.done && job.item.size > 0) {
        finishedBytes += job.item.size;
      } else {
        finishedBytes += job.finishedBytes;
      }
      if (!job.done) {
        speed += job.speedBytesPerSec;
      }
    }
    for (final pending in _pendingItems) {
      totalBytes += pending.size;
    }

    final headConflict =
        _conflictQueue.isNotEmpty ? _conflictQueue.first : null;
    final phase = headConflict != null
        ? VibeCanvasDropPhase.conflict
        : VibeCanvasDropPhase.uploading;

    _emit(
      _state.copyWith(
        phase: phase,
        targetSubdir: targetSubdir ?? _state.targetSubdir,
        remoteTargetDir: remoteTargetDir ?? _state.remoteTargetDir,
        totalCount: totalCount,
        completedCount: completedCount,
        currentFileName: currentFileName ?? _state.currentFileName,
        totalBytes: totalBytes,
        finishedBytes: finishedBytes,
        speedBytesPerSec: speed,
        conflict: headConflict,
        clearConflict: headConflict == null,
        clearErrorMessage: true,
      ),
    );
  }

  void _evaluateBatchCompletion() {
    if (_pendingItems.isNotEmpty) {
      _dispatchPendingItems(_state.targetSubdir);
      return;
    }
    final activeJobs = _jobs.values.where((j) => !j.canceled).toList();
    if (activeJobs.isEmpty) {
      _conflictQueue.clear();
      _emit(VibeCanvasDropState(targetSubdir: _state.targetSubdir));
      _scheduleIdleClose();
      return;
    }

    final stillRunning = activeJobs.any((j) => !j.done);
    if (stillRunning) {
      _refreshUploadingState();
      return;
    }

    final firstError = activeJobs
        .map((j) => j.error)
        .firstWhere((e) => e != null && e.isNotEmpty, orElse: () => null);
    if (firstError != null) {
      _conflictQueue.clear();
      _emit(
        _state.copyWith(
          phase: VibeCanvasDropPhase.error,
          speedBytesPerSec: 0,
          clearConflict: true,
          errorMessage: firstError,
        ),
      );
      onErrorToast?.call(firstError);
      _scheduleIdleClose();
      return;
    }

    final uploadedCount = activeJobs.length;
    final totalBytes =
        activeJobs.fold<int>(0, (sum, job) => sum + job.item.size);
    _conflictQueue.clear();
    _emit(
      _state.copyWith(
        phase: VibeCanvasDropPhase.completed,
        totalCount: uploadedCount,
        completedCount: uploadedCount,
        totalBytes: totalBytes,
        finishedBytes: totalBytes,
        speedBytesPerSec: 0,
        clearConflict: true,
        clearErrorMessage: true,
      ),
    );
    onBatchCompleted?.call(uploadedCount, _state.targetSubdir);
    _scheduleAutoDismiss();
    _scheduleIdleClose();
  }

  void _removeConflictsForJob(int jobId) {
    _conflictQueue.removeWhere((c) => c.jobId == jobId);
  }

  Future<void> _failBatch(
    String message, {
    required bool closeSession,
  }) async {
    _connectTimer?.cancel();
    _connectTimer = null;
    _connecting = false;
    _pendingItems.clear();
    _conflictQueue.clear();
    for (final job in _jobs.values) {
      if (!job.done) {
        job.done = true;
        job.error = message;
      }
    }
    if (closeSession) {
      await _teardownSession();
    }
    if (_disposed) return;
    _emit(
      _state.copyWith(
        phase: VibeCanvasDropPhase.error,
        speedBytesPerSec: 0,
        clearConflict: true,
        errorMessage: message,
      ),
    );
    onErrorToast?.call(message);
    if (!closeSession) {
      _scheduleIdleClose();
    }
  }

  /// Responds to the current inline overwrite conflict with Overwrite.
  Future<void> resolveConflictOverwrite() => _resolveConflict(override: true);

  /// Responds to the current inline overwrite conflict with Skip.
  Future<void> resolveConflictSkip() => _resolveConflict(override: false);

  Future<void> _resolveConflict({required bool override}) async {
    if (_disposed || _conflictQueue.isEmpty) return;
    final sid = _sessionId;
    if (sid == null) return;
    final prompt = _conflictQueue.removeFirst();
    _refreshUploadingState();
    try {
      await _adapter.confirmOverride(
        sessionId: sid,
        jobId: prompt.jobId,
        fileNum: prompt.fileNum,
        override: override,
      );
    } catch (e) {
      if (!_disposed) {
        await _failBatch(e.toString(), closeSession: false);
      }
    }
  }

  /// Cancels the conflicted transfer job without affecting other active items.
  Future<void> resolveConflictCancel() async {
    if (_disposed || _conflictQueue.isEmpty) return;
    final sid = _sessionId;
    final prompt = _conflictQueue.removeFirst();
    final job = _jobs[prompt.jobId];
    if (job != null) {
      job.canceled = true;
      job.done = true;
    }
    _removeConflictsForJob(prompt.jobId);
    if (sid != null) {
      try {
        await _adapter.cancelJob(sessionId: sid, jobId: prompt.jobId);
      } catch (e) {
        debugPrint('Failed to cancel conflicted drop job ${prompt.jobId}: $e');
      }
    }
    if (!_disposed) {
      _evaluateBatchCompletion();
    }
  }

  /// Cancels all in-flight and queued drop uploads and resets the pill to idle.
  Future<void> cancelAll() async {
    if (_disposed) return;
    _connectTimer?.cancel();
    _connectTimer = null;
    _autoDismissTimer?.cancel();
    _autoDismissTimer = null;

    final sid = _sessionId;
    final activeIds = _jobs.values
        .where((j) => !j.done && !j.canceled)
        .map((j) => j.jobId)
        .toList(growable: false);
    _pendingItems.clear();
    _conflictQueue.clear();
    _jobs.clear();

    if (sid != null) {
      for (final jobId in activeIds) {
        try {
          await _adapter.cancelJob(sessionId: sid, jobId: jobId);
        } catch (e) {
          debugPrint('Failed to cancel drop job $jobId: $e');
        }
      }
    }

    if (_connecting || _remoteHomeDir == null) {
      await _teardownSession();
    } else if (_sessionId != null) {
      _scheduleIdleClose();
    }

    if (!_disposed) {
      _emit(VibeCanvasDropState(targetSubdir: _state.targetSubdir));
    }
  }

  /// Dismisses a completed or error status pill immediately.
  void dismiss() {
    if (_disposed || _state.isActive) return;
    _autoDismissTimer?.cancel();
    _autoDismissTimer = null;
    _jobs.clear();
    _conflictQueue.clear();
    _emit(VibeCanvasDropState(targetSubdir: _state.targetSubdir));
  }

  void _scheduleAutoDismiss() {
    _autoDismissTimer?.cancel();
    _autoDismissTimer = Timer(autoDismissDelay, () {
      if (_disposed || _state.phase != VibeCanvasDropPhase.completed) return;
      _jobs.clear();
      _emit(VibeCanvasDropState(targetSubdir: _state.targetSubdir));
    });
  }

  void _scheduleIdleClose() {
    _idleCloseTimer?.cancel();
    if (_sessionId == null) return;
    _idleCloseTimer = Timer(idleCloseDelay, () {
      if (_disposed || _state.isActive) return;
      unawaited(_teardownSession());
    });
  }

  Future<void> _teardownSession() async {
    _connectTimer?.cancel();
    _connectTimer = null;
    _idleCloseTimer?.cancel();
    _idleCloseTimer = null;
    final sub = _streamSub;
    _streamSub = null;
    final sid = _sessionId;
    _sessionId = null;
    _remoteHomeDir = null;
    _savedRemoteDir = '';
    _requestedExplicitHome = false;
    _connecting = false;
    if (sub != null) {
      try {
        await sub.cancel();
      } catch (_) {}
    }
    if (sid != null) {
      await _adapter.closeSession(sessionId: sid);
    }
  }

  @override
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _connectTimer?.cancel();
    _connectTimer = null;
    _autoDismissTimer?.cancel();
    _autoDismissTimer = null;
    _idleCloseTimer?.cancel();
    _idleCloseTimer = null;
    final sub = _streamSub;
    _streamSub = null;
    final sid = _sessionId;
    _sessionId = null;
    if (sub != null) {
      unawaited(sub.cancel());
    }
    if (sid != null) {
      unawaited(_adapter.closeSession(sessionId: sid));
    }
    super.dispose();
  }
}
