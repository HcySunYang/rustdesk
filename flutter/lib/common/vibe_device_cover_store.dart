import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_hbb/common.dart';
import 'package:flutter_hbb/common/formatter/id_formatter.dart';
import 'package:flutter_hbb/common/vibe_auth_service.dart';
import 'package:flutter_hbb/common/vibe_devices_controller.dart';
import 'package:flutter_hbb/models/platform_model.dart';
import 'package:http/http.dart' as http;
import 'package:image/image.dart' as img;
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

const int kVibeCoverMaxWidth = 960;
const int kVibeCoverMaxHeight = 540;
const int kVibeCoverClientMaxBytes = 120 * 1024;
const int kVibeCoverServerMaxBytes = 128 * 1024;
const int kVibeCoverDefaultMemoryCapacity = 32;
const String kVibeCoverSubdirName = 'vibe_covers';
const String kVibeCoverMethodReadMacWallpaper = 'vibeReadDesktopWallpaperCover';

/// Outcome of an automatic macOS wallpaper cover sync attempt (L1).
enum VibeCoverAutoSyncOutcome {
  uploaded,
  skippedCustomPreserved,
  skippedUnchanged,
  skippedUnavailable,
  skippedUnauthenticated,
  failed,
}

/// Payload returned by macOS native `VibeMacCoverProvider.swift`.
@immutable
class VibeMacWallpaperPayload {
  const VibeMacWallpaperPayload({
    required this.coverHash,
    this.bytes,
    this.contentType = 'image/jpeg',
    this.width = 0,
    this.height = 0,
    this.fingerprint = '',
    this.unchanged = false,
  });

  final Uint8List? bytes;
  final String coverHash;
  final String contentType;
  final int width;
  final int height;
  final String fingerprint;
  final bool unchanged;

  static VibeMacWallpaperPayload? tryFromMethodChannel(dynamic raw) {
    if (raw is! Map) return null;
    final hash = (raw['coverHash'] ?? '').toString().trim().toLowerCase();
    if (hash.isEmpty) return null;
    final unchanged = raw['unchanged'] == true;
    final rawBytes = raw['bytes'];
    Uint8List? bytes;
    if (rawBytes is Uint8List) {
      bytes = rawBytes;
    } else if (rawBytes is List<int>) {
      bytes = Uint8List.fromList(rawBytes);
    }
    if (!unchanged && (bytes == null || bytes.isEmpty)) {
      return null;
    }
    final rawWidth = raw['width'];
    final rawHeight = raw['height'];
    return VibeMacWallpaperPayload(
      bytes: bytes,
      coverHash: hash,
      contentType: (raw['contentType'] ?? 'image/jpeg').toString().trim(),
      width: rawWidth is num ? rawWidth.toInt() : 0,
      height: rawHeight is num ? rawHeight.toInt() : 0,
      fingerprint: (raw['fingerprint'] ?? '').toString(),
      unchanged: unchanged,
    );
  }
}

/// Raw HTTP response wrapper for `GET /api/vr/devices/{device_id}/cover`.
@immutable
class VibeCoverFetchResponse {
  const VibeCoverFetchResponse({
    required this.statusCode,
    this.bytes,
    this.contentType = '',
    this.etag = '',
  });

  final int statusCode;
  final Uint8List? bytes;
  final String contentType;
  final String etag;
}

/// Structured result for `PUT /api/vr/devices/{device_id}/cover`.
@immutable
class VibeCoverUploadResult {
  const VibeCoverUploadResult({
    required this.ok,
    this.status = '',
    this.coverHash = '',
    this.coverSource = '',
    this.updatedAt = 0,
    this.statusCode = 0,
    this.errorCode = '',
  });

  final bool ok;
  final String status;
  final String coverHash;
  final String coverSource;
  final int updatedAt;
  final int statusCode;
  final String errorCode;

  bool get skippedCustomPreserved => status == 'skipped_custom_preserved';
}

/// Transport abstraction for `vr/api` device cover binary endpoints.
abstract class VibeCoverApiClient {
  Future<VibeCoverFetchResponse> fetchCover({
    required Uri baseUri,
    required String accessToken,
    required String deviceId,
    String? ifNoneMatch,
  });

  Future<VibeCoverUploadResult> uploadCover({
    required Uri baseUri,
    required String accessToken,
    required String deviceId,
    required Uint8List bytes,
    required String contentType,
    required String source,
  });

  Future<bool> deleteCover({
    required Uri baseUri,
    required String accessToken,
    required String deviceId,
  });
}

/// Production binary HTTP client backed by `package:http/http.dart`.
///
/// Uses Dart `http.Client` directly (instead of text-only Rust FFI HTTP proxy)
/// so binary JPEG/WebP/PNG payloads and `ETag` / `If-None-Match` 304 responses
/// round-trip losslessly.
class HttpVibeCoverApiClient implements VibeCoverApiClient {
  HttpVibeCoverApiClient({
    http.Client Function()? clientFactory,
    this.timeout = const Duration(seconds: 20),
  }) : _clientFactory = clientFactory ?? http.Client.new;

  final http.Client Function() _clientFactory;
  final Duration timeout;

  static Uri _coverUri(Uri baseUri, String deviceId, {String? source}) {
    final trimmed = baseUri.toString().replaceFirst(RegExp(r'/+$'), '');
    final encodedId = Uri.encodeComponent(deviceId);
    final query = (source != null && source.isNotEmpty)
        ? '?source=${Uri.encodeQueryComponent(source)}'
        : '';
    return Uri.parse('$trimmed/api/vr/devices/$encodedId/cover$query');
  }

  static String _normalizeEtag(String? raw) {
    if (raw == null) return '';
    var s = raw.trim();
    if (s.startsWith('W/') || s.startsWith('w/')) {
      s = s.substring(2).trim();
    }
    if (s.length >= 2 && s.startsWith('"') && s.endsWith('"')) {
      s = s.substring(1, s.length - 1);
    }
    return s.trim();
  }

  @override
  Future<VibeCoverFetchResponse> fetchCover({
    required Uri baseUri,
    required String accessToken,
    required String deviceId,
    String? ifNoneMatch,
  }) async {
    final client = _clientFactory();
    try {
      final headers = <String, String>{
        'Authorization': 'Bearer $accessToken',
      };
      final tag = _normalizeEtag(ifNoneMatch);
      if (tag.isNotEmpty) {
        headers['If-None-Match'] = '"$tag"';
      }
      final resp = await client
          .get(_coverUri(baseUri, deviceId), headers: headers)
          .timeout(timeout);
      return VibeCoverFetchResponse(
        statusCode: resp.statusCode,
        bytes: resp.statusCode == 200 ? resp.bodyBytes : null,
        contentType: (resp.headers['content-type'] ?? '').split(';').first.trim(),
        etag: _normalizeEtag(resp.headers['etag']),
      );
    } finally {
      client.close();
    }
  }

  @override
  Future<VibeCoverUploadResult> uploadCover({
    required Uri baseUri,
    required String accessToken,
    required String deviceId,
    required Uint8List bytes,
    required String contentType,
    required String source,
  }) async {
    final client = _clientFactory();
    try {
      final resp = await client
          .put(
            _coverUri(baseUri, deviceId, source: source),
            headers: <String, String>{
              'Authorization': 'Bearer $accessToken',
              'Content-Type': contentType,
            },
            body: bytes,
          )
          .timeout(timeout);

      Map<String, dynamic>? decoded;
      try {
        final raw = jsonDecode(utf8.decode(resp.bodyBytes));
        if (raw is Map<String, dynamic>) {
          decoded = raw;
        }
      } catch (_) {}

      if (resp.statusCode == 200 && decoded != null) {
        final rawUpdated = decoded['updated_at'];
        final updatedAt = rawUpdated is num
            ? rawUpdated.toInt()
            : int.tryParse(rawUpdated?.toString() ?? '') ?? 0;
        return VibeCoverUploadResult(
          ok: true,
          status: (decoded['status'] ?? 'ok').toString(),
          coverHash: (decoded['cover_hash'] ?? '').toString().trim(),
          coverSource: (decoded['cover_source'] ?? source).toString().trim(),
          updatedAt: updatedAt < 0 ? 0 : updatedAt,
          statusCode: 200,
        );
      }
      return VibeCoverUploadResult(
        ok: false,
        statusCode: resp.statusCode,
        errorCode:
            (decoded?['error_code'] ?? decoded?['code'] ?? '').toString(),
      );
    } finally {
      client.close();
    }
  }

  @override
  Future<bool> deleteCover({
    required Uri baseUri,
    required String accessToken,
    required String deviceId,
  }) async {
    final client = _clientFactory();
    try {
      final resp = await client
          .delete(
            _coverUri(baseUri, deviceId),
            headers: <String, String>{
              'Authorization': 'Bearer $accessToken',
            },
          )
          .timeout(timeout);
      return resp.statusCode == 200;
    } finally {
      client.close();
    }
  }
}

/// Pure Dart image validator & 16:9 `<= 960x540` JPEG processor for custom
/// user-uploaded covers (L2) shared across macOS and iOS / iPadOS.
class VibeDeviceCoverProcessor {
  const VibeDeviceCoverProcessor._();

  static const List<int> _primaryQualities = <int>[78, 68, 58, 48, 38, 28];
  static const List<int> _secondaryQualities = <int>[68, 52, 38];

  /// Validates JPEG / PNG / WebP magic bytes and bounded byte size.
  static bool isSupportedCoverImageBytes(
    Uint8List bytes, {
    int maxBytes = kVibeCoverServerMaxBytes,
  }) {
    if (bytes.isEmpty || bytes.length > maxBytes) return false;
    // JPEG
    if (bytes.length >= 3 &&
        bytes[0] == 0xFF &&
        bytes[1] == 0xD8 &&
        bytes[2] == 0xFF) {
      return true;
    }
    // PNG
    if (bytes.length >= 8 &&
        bytes[0] == 0x89 &&
        bytes[1] == 0x50 &&
        bytes[2] == 0x4E &&
        bytes[3] == 0x47 &&
        bytes[4] == 0x0D &&
        bytes[5] == 0x0A &&
        bytes[6] == 0x1A &&
        bytes[7] == 0x0A) {
      return true;
    }
    // WebP (RIFF....WEBP)
    if (bytes.length >= 12 &&
        bytes[0] == 0x52 &&
        bytes[1] == 0x49 &&
        bytes[2] == 0x46 &&
        bytes[3] == 0x46 &&
        bytes[8] == 0x57 &&
        bytes[9] == 0x45 &&
        bytes[10] == 0x42 &&
        bytes[11] == 0x50) {
      return true;
    }
    return false;
  }

  /// Decodes arbitrary image bytes, applies EXIF orientation, center-crops to
  /// `16:9`, resizes within `960x540`, and encodes to JPEG `<= 120 KB`.
  static Uint8List? processCustomCoverBytes(
    Uint8List rawBytes, {
    int maxWidth = kVibeCoverMaxWidth,
    int maxHeight = kVibeCoverMaxHeight,
    int maxBytes = kVibeCoverClientMaxBytes,
  }) {
    if (rawBytes.isEmpty) return null;
    img.Image? decoded;
    try {
      decoded = img.decodeImage(rawBytes);
    } catch (_) {
      return null;
    }
    if (decoded == null || decoded.width <= 0 || decoded.height <= 0) {
      return null;
    }

    final oriented = img.bakeOrientation(decoded);
    final srcW = oriented.width;
    final srcH = oriented.height;
    const targetAspect = 16.0 / 9.0;
    final srcAspect = srcW / srcH;

    int cropX = 0;
    int cropY = 0;
    int cropW = srcW;
    int cropH = srcH;
    if (srcAspect > targetAspect) {
      cropW = (srcH * targetAspect).floor().clamp(1, srcW);
      cropX = ((srcW - cropW) ~/ 2).clamp(0, srcW - cropW);
    } else if (srcAspect < targetAspect) {
      cropH = (srcW / targetAspect).floor().clamp(1, srcH);
      cropY = ((srcH - cropH) ~/ 2).clamp(0, srcH - cropH);
    }

    final cropped = (cropX == 0 &&
            cropY == 0 &&
            cropW == srcW &&
            cropH == srcH)
        ? oriented
        : img.copyCrop(
            oriented,
            x: cropX,
            y: cropY,
            width: cropW,
            height: cropH,
          );

    final targetW = cropped.width > maxWidth ? maxWidth : cropped.width;
    final targetH = cropped.height > maxHeight ? maxHeight : cropped.height;
    final resized = (targetW == cropped.width && targetH == cropped.height)
        ? cropped
        : img.copyResize(
            cropped,
            width: targetW,
            height: targetH,
            interpolation: img.Interpolation.linear,
          );

    for (final q in _primaryQualities) {
      final encoded = Uint8List.fromList(img.encodeJpg(resized, quality: q));
      if (encoded.isNotEmpty && encoded.length <= maxBytes) {
        return encoded;
      }
    }

    final fallbackW = resized.width > 768 ? 768 : resized.width;
    final fallbackH = resized.height > 432 ? 432 : resized.height;
    if (fallbackW < resized.width || fallbackH < resized.height) {
      final smaller = img.copyResize(
        resized,
        width: fallbackW,
        height: fallbackH,
        interpolation: img.Interpolation.linear,
      );
      for (final q in _secondaryQualities) {
        final encoded = Uint8List.fromList(img.encodeJpg(smaller, quality: q));
        if (encoded.isNotEmpty && encoded.length <= maxBytes) {
          return encoded;
        }
      }
    }

    return null;
  }
}

class _CoverMemoryEntry {
  const _CoverMemoryEntry({
    required this.coverHash,
    required this.bytes,
  });

  final String coverHash;
  final Uint8List bytes;
}

typedef VibeMacWallpaperReader = Future<VibeMacWallpaperPayload?> Function({
  String? lastUploadedHash,
});
typedef VibeCoverDirectoryProvider = Future<Directory?> Function();
typedef VibeCustomCoverProcessor = Future<Uint8List?> Function(
  Uint8List rawBytes,
);

/// Shared macOS + iOS device cover cache, auto wallpaper sync scheduler, and
/// custom upload/delete manager (`PG-1`).
///
/// Cache layout:
/// - In-memory bounded LRU map (default 32 entries)
/// - Disk cache under `<appSupportDir>/vibe_covers/<device_id>_<hash8>.jpg`
class VibeDeviceCoverStore extends ChangeNotifier {
  VibeDeviceCoverStore({
    VibeCoverApiClient? apiClient,
    VibeCoverDirectoryProvider? coverDirectoryProvider,
    Future<String> Function()? resolveBaseUrl,
    String Function()? resolveAccessToken,
    bool Function()? getIsLoggedIn,
    Future<String> Function()? resolveLocalDeviceId,
    VibeMacWallpaperReader? macWallpaperReader,
    VibeCustomCoverProcessor? customImageProcessor,
    DateTime Function()? now,
    this.memoryCapacity = kVibeCoverDefaultMemoryCapacity,
    this.failureRetryBackoff = const Duration(seconds: 30),
    this.autoSyncRetryDelays = const <Duration>[
      Duration(seconds: 3),
      Duration(seconds: 10),
      Duration(seconds: 30),
    ],
  })  : _apiClient = apiClient ?? HttpVibeCoverApiClient(),
        _coverDirectoryProvider =
            coverDirectoryProvider ?? _defaultCoverDirectory,
        _resolveBaseUrl = resolveBaseUrl ?? _emptyAsyncString,
        _resolveAccessToken = resolveAccessToken ?? _emptyString,
        _getIsLoggedIn = getIsLoggedIn ?? _alwaysFalse,
        _resolveLocalDeviceId = resolveLocalDeviceId ?? _emptyAsyncString,
        _macWallpaperReader = macWallpaperReader,
        _customImageProcessor =
            customImageProcessor ?? _defaultCustomImageProcessor,
        _now = now ?? DateTime.now;

  /// Production singleton-friendly store wired to `VibeAuthService`, `gFFI`,
  /// `bind`, `path_provider`, and macOS `viberemote/host` `MethodChannel`.
  factory VibeDeviceCoverStore.live({
    VibeCoverApiClient? apiClient,
    VibeCoverDirectoryProvider? coverDirectoryProvider,
  }) {
    return VibeDeviceCoverStore(
      apiClient: apiClient,
      coverDirectoryProvider: coverDirectoryProvider,
      resolveBaseUrl: VibeAuthService.resolveLiveApiBaseUrl,
      resolveAccessToken: () =>
          bind.mainGetLocalOption(key: 'access_token').trim(),
      // On cold launch, `access_token` is already persisted synchronously on
      // disk while `gFFI.userModel.isLogin` waits on async `/api/currentUser`.
      // Checking both avoids a 5-minute startup upload race while still
      // immediately becoming false on logout/401 (when `access_token` is
      // cleared to '').
      getIsLoggedIn: () =>
          gFFI.userModel.isLogin ||
          bind.mainGetLocalOption(key: 'access_token').trim().isNotEmpty,
      resolveLocalDeviceId: () async {
        final fromModel = trimID(gFFI.serverModel.serverId.text);
        if (fromModel.isNotEmpty) return fromModel;
        try {
          return trimID(await bind.mainGetMyId());
        } catch (_) {
          return '';
        }
      },
      macWallpaperReader: _readMacWallpaperFromHostChannel,
    );
  }

  static const MethodChannel _macHostChannel = MethodChannel('viberemote/host');

  static Future<String> _emptyAsyncString() async => '';
  static String _emptyString() => '';
  static bool _alwaysFalse() => false;

  static Future<Directory?> _defaultCoverDirectory() async {
    try {
      final support = await getApplicationSupportDirectory();
      final dir = Directory(p.join(support.path, kVibeCoverSubdirName));
      if (!await dir.exists()) {
        await dir.create(recursive: true);
      }
      return dir;
    } catch (_) {
      return null;
    }
  }

  static Future<Uint8List?> _defaultCustomImageProcessor(
    Uint8List rawBytes,
  ) async {
    return compute(VibeDeviceCoverProcessor.processCustomCoverBytes, rawBytes);
  }

  static Future<VibeMacWallpaperPayload?> _readMacWallpaperFromHostChannel({
    String? lastUploadedHash,
  }) async {
    if (kIsWeb || !Platform.isMacOS) return null;
    try {
      final raw = await _macHostChannel.invokeMethod<dynamic>(
        kVibeCoverMethodReadMacWallpaper,
        <String, dynamic>{
          if (lastUploadedHash != null && lastUploadedHash.isNotEmpty)
            'lastUploadedHash': lastUploadedHash,
        },
      );
      return VibeMacWallpaperPayload.tryFromMethodChannel(raw);
    } on MissingPluginException {
      return null;
    } catch (_) {
      return null;
    }
  }

  /// Builds the canonical disk cache filename `<device_id>_<hash8>.jpg`.
  static String buildCoverFileName(String deviceId, String coverHash) {
    final safeId = _sanitizeDeviceId(deviceId);
    final safeHash = _shortHash8(coverHash);
    return '${safeId}_$safeHash.jpg';
  }

  /// Reads the latest cached cover bytes for [deviceId] directly from the
  /// shared disk cache (`<appSupportDir>/vibe_covers/<device_id>_*.jpg`).
  ///
  /// Designed for multi-window subwindows (such as macOS `RemotePage`) that run
  /// in a separate Dart isolate and want instant blurred cover transitions on
  /// connect without network round-trips.
  static Future<Uint8List?> readCachedCoverBytesFromDisk(
    String deviceId, {
    VibeCoverDirectoryProvider? coverDirectoryProvider,
  }) async {
    final safeId = _sanitizeDeviceId(deviceId);
    if (safeId.isEmpty) return null;
    final dir = await (coverDirectoryProvider ?? _defaultCoverDirectory)();
    if (dir == null) return null;
    final prefix = '${safeId}_';
    try {
      if (!await dir.exists()) return null;
      final candidates = <File>[];
      await for (final entity in dir.list(followLinks: false)) {
        if (entity is! File) continue;
        final name = p.basename(entity.path);
        if (name.startsWith(prefix) && name.endsWith('.jpg')) {
          candidates.add(entity);
        }
      }
      if (candidates.isEmpty) return null;
      candidates.sort((a, b) {
        final ma = a.statSync().modified;
        final mb = b.statSync().modified;
        return mb.compareTo(ma);
      });
      for (final file in candidates) {
        final bytes = await file.readAsBytes();
        if (VibeDeviceCoverProcessor.isSupportedCoverImageBytes(bytes)) {
          return bytes;
        }
      }
    } catch (_) {}
    return null;
  }

  static String _sanitizeDeviceId(String raw) {
    final trimmed = trimID(raw);
    return trimmed.replaceAll(RegExp(r'[^A-Za-z0-9_-]'), '');
  }

  static String _shortHash8(String raw) {
    final hex = raw.trim().toLowerCase().replaceAll(RegExp(r'[^0-9a-f]'), '');
    if (hex.isEmpty) return '00000000';
    return hex.length >= 8 ? hex.substring(0, 8) : hex;
  }

  final VibeCoverApiClient _apiClient;
  final VibeCoverDirectoryProvider _coverDirectoryProvider;
  final Future<String> Function() _resolveBaseUrl;
  final String Function() _resolveAccessToken;
  final bool Function() _getIsLoggedIn;
  final Future<String> Function() _resolveLocalDeviceId;
  final VibeMacWallpaperReader? _macWallpaperReader;
  final VibeCustomCoverProcessor _customImageProcessor;
  final DateTime Function() _now;
  final int memoryCapacity;
  final Duration failureRetryBackoff;
  final List<Duration> autoSyncRetryDelays;

  final LinkedHashMap<String, _CoverMemoryEntry> _memoryCache =
      LinkedHashMap<String, _CoverMemoryEntry>();
  final Map<String, Future<Uint8List?>> _inFlightFetches =
      <String, Future<Uint8List?>>{};
  final Map<String, DateTime> _failedFetchUntil = <String, DateTime>{};
  final Map<String, int> _deviceEpochs = <String, int>{};
  final Map<String, String> _deviceTargetHashes = <String, String>{};

  Future<Directory?>? _resolvedDirFuture;
  Directory? _resolvedDir;
  Future<VibeCoverAutoSyncOutcome>? _inFlightAutoSync;
  Timer? _autoSyncTimer;
  Timer? _autoSyncRetryTimer;
  int _autoSyncRetryAttempt = 0;
  String _lastAutoUploadedHash = '';
  String _cachedLocalDeviceId = '';
  int _storeEpoch = 0;
  int _tempFileSeq = 0;
  bool _disposed = false;

  int get memoryEntryCount => _memoryCache.length;
  String get lastAutoUploadedHash => _lastAutoUploadedHash;

  int _currentDeviceEpoch(String safeId) => _deviceEpochs[safeId] ?? 0;

  int _bumpDeviceEpoch(String safeId) {
    final next = (_deviceEpochs[safeId] ?? 0) + 1;
    _deviceEpochs[safeId] = next;
    return next;
  }

  bool _isEpochCurrent(String safeId, int storeEpoch, int deviceEpoch) {
    return !_disposed &&
        _storeEpoch == storeEpoch &&
        _currentDeviceEpoch(safeId) == deviceEpoch;
  }

  Future<String> _resolveCachedLocalDeviceId() async {
    if (_cachedLocalDeviceId.isNotEmpty) return _cachedLocalDeviceId;
    try {
      final resolved = _sanitizeDeviceId(await _resolveLocalDeviceId());
      if (resolved.isNotEmpty && !_disposed) {
        _cachedLocalDeviceId = resolved;
      }
      return resolved;
    } catch (_) {
      return '';
    }
  }

  Future<void> _resetAutoHashIfLocalDevice(
    String safeId, {
    required int storeEpoch,
    required bool triggerSyncIfActive,
  }) async {
    if (_disposed || _storeEpoch != storeEpoch || _lastAutoUploadedHash.isEmpty) {
      return;
    }
    final localId = await _resolveCachedLocalDeviceId();
    if (_disposed || _storeEpoch != storeEpoch) return;
    if (localId.isNotEmpty && localId == safeId && _lastAutoUploadedHash.isNotEmpty) {
      _lastAutoUploadedHash = '';
      if (triggerSyncIfActive && _autoSyncTimer != null) {
        unawaited(syncLocalMacWallpaperCover());
      }
    }
  }

  /// Synchronous in-memory LRU lookup.
  ///
  /// - Returns `null` immediately when [expectedCoverHash] is explicitly empty
  ///   so cleared covers fall back straight to L3.
  /// - When [allowStale] is `true`, returns the device's previous cached bytes
  ///   while a newer hash is being fetched or when offline.
  Uint8List? peekCachedBytes(
    String deviceId, {
    String? expectedCoverHash,
    bool allowStale = true,
  }) {
    final safeId = _sanitizeDeviceId(deviceId);
    if (safeId.isEmpty) return null;
    if (expectedCoverHash != null && expectedCoverHash.trim().isEmpty) {
      return null;
    }
    final entry = _memoryCache.remove(safeId);
    if (entry == null) return null;
    // Touch LRU: re-insert at most-recently-used tail.
    _memoryCache[safeId] = entry;
    if (expectedCoverHash != null &&
        expectedCoverHash.trim().isNotEmpty &&
        entry.coverHash != expectedCoverHash.trim().toLowerCase() &&
        !allowStale) {
      return null;
    }
    return entry.bytes;
  }

  String? peekCachedHash(String deviceId) {
    final safeId = _sanitizeDeviceId(deviceId);
    if (safeId.isEmpty) return null;
    return _memoryCache[safeId]?.coverHash;
  }

  void _putMemory(String safeId, String coverHash, Uint8List bytes) {
    if (safeId.isEmpty || bytes.isEmpty || memoryCapacity <= 0) return;
    _memoryCache.remove(safeId);
    _memoryCache[safeId] = _CoverMemoryEntry(
      coverHash: coverHash.trim().toLowerCase(),
      bytes: bytes,
    );
    while (_memoryCache.length > memoryCapacity) {
      _memoryCache.remove(_memoryCache.keys.first);
    }
  }

  Future<Directory?> _getCoverDir() {
    _resolvedDirFuture ??= () async {
      try {
        final dir = await _coverDirectoryProvider();
        if (dir != null && !await dir.exists()) {
          await dir.create(recursive: true);
        }
        _resolvedDir = dir;
        return dir;
      } catch (_) {
        return null;
      }
    }();
    return _resolvedDirFuture!;
  }

  /// Resolves a device's cover bytes via Memory LRU -> Disk Cache -> Network
  /// (`GET /api/vr/devices/{id}/cover` with `ETag` / `If-None-Match`).
  ///
  /// - If [coverHash] is empty, evicts cached state, resets local L1 auto-sync
  ///   dedup hash if targeting the local Mac, and returns `null` (L3).
  /// - On offline/network failure, gracefully degrades to the last cached cover
  ///   (memory or disk) if present, otherwise returns `null` (L3).
  Future<Uint8List?> ensureCover({
    required String deviceId,
    required String coverHash,
  }) async {
    if (_disposed) return null;
    final safeId = _sanitizeDeviceId(deviceId);
    if (safeId.isEmpty) return null;

    final normalizedHash = coverHash.trim().toLowerCase();
    if (normalizedHash.isEmpty) {
      final storeEpoch = _storeEpoch;
      final hadNonEmptyTarget = (_deviceTargetHashes[safeId] ?? '').isNotEmpty;
      final hadMemoryEntry = _memoryCache.containsKey(safeId);
      final hasInFlightFetch =
          _inFlightFetches.keys.any((k) => k.startsWith('$safeId:'));
      final needsEviction =
          hadNonEmptyTarget || hadMemoryEntry || hasInFlightFetch;
      final wasUnseen = !_deviceTargetHashes.containsKey(safeId);

      _deviceTargetHashes[safeId] = '';

      if (needsEviction) {
        final deviceEpoch = _bumpDeviceEpoch(safeId);
        final hadEntry = _memoryCache.remove(safeId) != null;
        _failedFetchUntil.removeWhere((k, _) => k.startsWith('$safeId:'));
        if (hadEntry && !_disposed) {
          notifyListeners();
        }
        await _deleteDiskFilesForDevice(
          safeId,
          storeEpoch: storeEpoch,
          deviceEpoch: deviceEpoch,
        );
      } else if (wasUnseen) {
        final deviceEpoch = _currentDeviceEpoch(safeId);
        await _deleteDiskFilesForDevice(
          safeId,
          storeEpoch: storeEpoch,
          deviceEpoch: deviceEpoch,
        );
      }

      await _resetAutoHashIfLocalDevice(
        safeId,
        storeEpoch: storeEpoch,
        triggerSyncIfActive: true,
      );
      return null;
    }

    if (_deviceTargetHashes[safeId] != normalizedHash) {
      _deviceTargetHashes[safeId] = normalizedHash;
      _bumpDeviceEpoch(safeId);
    }

    final storeEpoch = _storeEpoch;
    final deviceEpoch = _currentDeviceEpoch(safeId);

    // 1. Exact in-memory LRU hit.
    final memHit = _memoryCache[safeId];
    if (memHit != null && memHit.coverHash == normalizedHash) {
      _memoryCache.remove(safeId);
      _memoryCache[safeId] = memHit;
      return memHit.bytes;
    }

    final backoffKey = '$safeId:$normalizedHash';
    final flightKey = '$safeId:$normalizedHash:$storeEpoch:$deviceEpoch';
    final inFlight = _inFlightFetches[flightKey];
    if (inFlight != null) {
      return inFlight;
    }

    final future = _resolveDiskOrNetwork(
      safeId: safeId,
      normalizedHash: normalizedHash,
      backoffKey: backoffKey,
      storeEpoch: storeEpoch,
      deviceEpoch: deviceEpoch,
    );
    _inFlightFetches[flightKey] = future;
    future.whenComplete(() {
      if (identical(_inFlightFetches[flightKey], future)) {
        _inFlightFetches.remove(flightKey);
      }
    });
    return future;
  }

  Future<Uint8List?> _resolveDiskOrNetwork({
    required String safeId,
    required String normalizedHash,
    required String backoffKey,
    required int storeEpoch,
    required int deviceEpoch,
  }) async {
    // 2. Exact disk cache hit (<appSupportDir>/vibe_covers/<id>_<hash8>.jpg).
    final diskBytes = await _readExactDiskCover(safeId, normalizedHash);
    if (!_isEpochCurrent(safeId, storeEpoch, deviceEpoch)) return null;
    if (diskBytes != null) {
      _putMemory(safeId, normalizedHash, diskBytes);
      _failedFetchUntil.remove(backoffKey);
      notifyListeners();
      return diskBytes;
    }

    // Backoff check after recent transient fetch failure.
    final blockedUntil = _failedFetchUntil[backoffKey];
    if (blockedUntil != null && _now().isBefore(blockedUntil)) {
      return await _fallbackStaleCover(
        safeId,
        storeEpoch: storeEpoch,
        deviceEpoch: deviceEpoch,
      );
    }

    // 3. Network fetch (requires authenticated session + configured API URL).
    if (!_getIsLoggedIn()) {
      return await _fallbackStaleCover(
        safeId,
        storeEpoch: storeEpoch,
        deviceEpoch: deviceEpoch,
      );
    }
    final token = _resolveAccessToken().trim();
    if (token.isEmpty) {
      return await _fallbackStaleCover(
        safeId,
        storeEpoch: storeEpoch,
        deviceEpoch: deviceEpoch,
      );
    }
    final baseStr = (await _resolveBaseUrl()).trim();
    final baseUri = baseStr.isNotEmpty ? Uri.tryParse(baseStr) : null;
    if (!_isEpochCurrent(safeId, storeEpoch, deviceEpoch)) return null;
    if (baseUri == null) {
      return await _fallbackStaleCover(
        safeId,
        storeEpoch: storeEpoch,
        deviceEpoch: deviceEpoch,
      );
    }

    final prevEntry = _memoryCache[safeId];
    try {
      final resp = await _apiClient.fetchCover(
        baseUri: baseUri,
        accessToken: token,
        deviceId: safeId,
        ifNoneMatch: prevEntry?.coverHash,
      );
      if (!_isEpochCurrent(safeId, storeEpoch, deviceEpoch)) return null;

      if (resp.statusCode == 200 &&
          resp.bytes != null &&
          VibeDeviceCoverProcessor.isSupportedCoverImageBytes(resp.bytes!)) {
        final effectiveHash =
            resp.etag.isNotEmpty ? resp.etag.toLowerCase() : normalizedHash;
        final written = await _writeDiskCover(
          safeId,
          effectiveHash,
          resp.bytes!,
          storeEpoch: storeEpoch,
          deviceEpoch: deviceEpoch,
        );
        if (!written || !_isEpochCurrent(safeId, storeEpoch, deviceEpoch)) {
          return null;
        }
        _putMemory(safeId, effectiveHash, resp.bytes!);
        _failedFetchUntil.remove(backoffKey);
        notifyListeners();
        return resp.bytes!;
      }

      if (resp.statusCode == 304 && prevEntry != null) {
        _putMemory(safeId, normalizedHash, prevEntry.bytes);
        _failedFetchUntil.remove(backoffKey);
        return prevEntry.bytes;
      }

      if (resp.statusCode == 404) {
        final removed = _memoryCache.remove(safeId) != null;
        await _deleteDiskFilesForDevice(
          safeId,
          storeEpoch: storeEpoch,
          deviceEpoch: deviceEpoch,
        );
        if (!_isEpochCurrent(safeId, storeEpoch, deviceEpoch)) return null;
        _failedFetchUntil[backoffKey] = _now().add(failureRetryBackoff);
        await _resetAutoHashIfLocalDevice(
          safeId,
          storeEpoch: storeEpoch,
          triggerSyncIfActive: false,
        );
        if (removed && _isEpochCurrent(safeId, storeEpoch, deviceEpoch)) {
          notifyListeners();
        }
        return null;
      }

      // 401/403/5xx -> apply backoff and degrade gracefully to last cached cover.
      _failedFetchUntil[backoffKey] = _now().add(failureRetryBackoff);
      return await _fallbackStaleCover(
        safeId,
        storeEpoch: storeEpoch,
        deviceEpoch: deviceEpoch,
      );
    } catch (_) {
      if (!_isEpochCurrent(safeId, storeEpoch, deviceEpoch)) return null;
      _failedFetchUntil[backoffKey] = _now().add(failureRetryBackoff);
      return await _fallbackStaleCover(
        safeId,
        storeEpoch: storeEpoch,
        deviceEpoch: deviceEpoch,
      );
    }
  }

  Future<Uint8List?> _fallbackStaleCover(
    String safeId, {
    required int storeEpoch,
    required int deviceEpoch,
  }) async {
    if (!_isEpochCurrent(safeId, storeEpoch, deviceEpoch)) return null;
    final mem = _memoryCache[safeId];
    if (mem != null) return mem.bytes;
    final diskStale = await _readLatestStaleDiskCover(safeId);
    if (!_isEpochCurrent(safeId, storeEpoch, deviceEpoch)) return null;
    if (diskStale != null) {
      _putMemory(safeId, diskStale.$1, diskStale.$2);
      notifyListeners();
      return diskStale.$2;
    }
    return null;
  }

  Future<Uint8List?> _readExactDiskCover(
    String safeId,
    String normalizedHash,
  ) async {
    final dir = await _getCoverDir();
    if (dir == null) return null;
    final file = File(p.join(dir.path, buildCoverFileName(safeId, normalizedHash)));
    try {
      if (!await file.exists()) return null;
      final bytes = await file.readAsBytes();
      if (!VibeDeviceCoverProcessor.isSupportedCoverImageBytes(bytes)) {
        return null;
      }
      return bytes;
    } catch (_) {
      return null;
    }
  }

  Future<(String, Uint8List)?> _readLatestStaleDiskCover(String safeId) async {
    final dir = await _getCoverDir();
    if (dir == null) return null;
    final prefix = '${safeId}_';
    try {
      if (!await dir.exists()) return null;
      final candidates = <File>[];
      await for (final entity in dir.list(followLinks: false)) {
        if (entity is! File) continue;
        final name = p.basename(entity.path);
        if (name.startsWith(prefix) && name.endsWith('.jpg')) {
          candidates.add(entity);
        }
      }
      if (candidates.isEmpty) return null;
      candidates.sort((a, b) {
        final ma = a.statSync().modified;
        final mb = b.statSync().modified;
        return mb.compareTo(ma);
      });
      for (final file in candidates) {
        final bytes = await file.readAsBytes();
        if (VibeDeviceCoverProcessor.isSupportedCoverImageBytes(bytes)) {
          final base = p.basenameWithoutExtension(file.path);
          final hashPart = base.substring(prefix.length);
          return (hashPart, bytes);
        }
      }
    } catch (_) {}
    return null;
  }

  Future<bool> _writeDiskCover(
    String safeId,
    String normalizedHash,
    Uint8List bytes, {
    required int storeEpoch,
    required int deviceEpoch,
  }) async {
    if (!_isEpochCurrent(safeId, storeEpoch, deviceEpoch)) return false;
    final dir = await _getCoverDir();
    if (!_isEpochCurrent(safeId, storeEpoch, deviceEpoch)) return false;
    if (dir == null) return true;
    final targetName = buildCoverFileName(safeId, normalizedHash);
    final targetPath = p.join(dir.path, targetName);
    final tempPath = '$targetPath.tmp.${++_tempFileSeq}';
    final tmpFile = File(tempPath);
    try {
      await tmpFile.writeAsBytes(bytes, flush: true);
      if (!_isEpochCurrent(safeId, storeEpoch, deviceEpoch)) {
        try {
          if (await tmpFile.exists()) {
            await tmpFile.delete();
          }
        } catch (_) {}
        return false;
      }
      await tmpFile.rename(targetPath);
      if (!_isEpochCurrent(safeId, storeEpoch, deviceEpoch)) {
        return false;
      }
      await _deleteDiskFilesForDevice(
        safeId,
        keepFileName: targetName,
        storeEpoch: storeEpoch,
        deviceEpoch: deviceEpoch,
      );
      return _isEpochCurrent(safeId, storeEpoch, deviceEpoch);
    } catch (_) {
      try {
        if (await tmpFile.exists()) {
          await tmpFile.delete();
        }
      } catch (_) {}
      return _isEpochCurrent(safeId, storeEpoch, deviceEpoch);
    }
  }

  Future<void> _deleteDiskFilesForDevice(
    String safeId, {
    String? keepFileName,
    required int storeEpoch,
    required int deviceEpoch,
  }) async {
    if (!_isEpochCurrent(safeId, storeEpoch, deviceEpoch)) return;
    final dir = await _getCoverDir();
    if (dir == null || !_isEpochCurrent(safeId, storeEpoch, deviceEpoch)) {
      return;
    }
    final prefix = '${safeId}_';
    try {
      if (!await dir.exists()) return;
      await for (final entity in dir.list(followLinks: false)) {
        if (!_isEpochCurrent(safeId, storeEpoch, deviceEpoch)) return;
        if (entity is! File) continue;
        final name = p.basename(entity.path);
        if (name == keepFileName) continue;
        if (name.startsWith(prefix) &&
            (name.endsWith('.jpg') || name.contains('.jpg.tmp'))) {
          try {
            await entity.delete();
          } catch (_) {}
        }
      }
    } catch (_) {}
  }

  /// Reconciles cached covers against the latest `/api/vr/devices` metadata.
  Future<void> syncFromDevices(Iterable<VibeDeviceItem> devices) async {
    if (_disposed) return;
    final list = devices.toList(growable: false);
    const batchSize = 4;
    for (var i = 0; i < list.length; i += batchSize) {
      if (_disposed) return;
      final end = (i + batchSize) < list.length ? (i + batchSize) : list.length;
      final slice = list.sublist(i, end);
      await Future.wait(
        slice.map((d) => ensureCover(deviceId: d.id, coverHash: d.coverHash)),
      );
    }
  }

  /// Starts periodic L1 macOS wallpaper cover sync (safe no-op on non-macOS).
  ///
  /// When the initial attempt fails transiently or starts before auth /
  /// `serverId` finishes initializing, schedules bounded fast retries
  /// ([autoSyncRetryDelays]) so the cover uploads within seconds rather than
  /// waiting the full 5-minute periodic interval.
  void startAutoWallpaperSync({
    Duration interval = const Duration(minutes: 5),
  }) {
    if (_disposed) return;
    _autoSyncTimer?.cancel();
    _autoSyncRetryTimer?.cancel();
    _autoSyncRetryTimer = null;
    _autoSyncRetryAttempt = 0;
    _autoSyncTimer = Timer.periodic(interval, (_) {
      if (!_disposed) {
        unawaited(_triggerManagedAutoWallpaperSync());
      }
    });
    unawaited(_triggerManagedAutoWallpaperSync());
  }

  void stopAutoWallpaperSync() {
    _autoSyncTimer?.cancel();
    _autoSyncTimer = null;
    _autoSyncRetryTimer?.cancel();
    _autoSyncRetryTimer = null;
    _autoSyncRetryAttempt = 0;
  }

  Future<VibeCoverAutoSyncOutcome> _triggerManagedAutoWallpaperSync() async {
    final outcome = await syncLocalMacWallpaperCover();
    if (_disposed || _autoSyncTimer == null) {
      return outcome;
    }
    if (outcome == VibeCoverAutoSyncOutcome.uploaded ||
        outcome == VibeCoverAutoSyncOutcome.skippedUnchanged ||
        outcome == VibeCoverAutoSyncOutcome.skippedCustomPreserved) {
      _autoSyncRetryTimer?.cancel();
      _autoSyncRetryTimer = null;
      _autoSyncRetryAttempt = 0;
      return outcome;
    }
    if ((outcome == VibeCoverAutoSyncOutcome.skippedUnauthenticated ||
            outcome == VibeCoverAutoSyncOutcome.failed) &&
        _lastAutoUploadedHash.isEmpty &&
        _autoSyncRetryTimer == null &&
        _autoSyncRetryAttempt < autoSyncRetryDelays.length) {
      final delay = autoSyncRetryDelays[_autoSyncRetryAttempt++];
      _autoSyncRetryTimer = Timer(delay, () {
        _autoSyncRetryTimer = null;
        if (!_disposed && _autoSyncTimer != null) {
          unawaited(_triggerManagedAutoWallpaperSync());
        }
      });
    }
    return outcome;
  }

  /// Reads the local macOS wallpaper via `VibeMacCoverProvider` and uploads to
  /// `PUT /api/vr/devices/{device_id}/cover?source=auto` only when changed.
  Future<VibeCoverAutoSyncOutcome> syncLocalMacWallpaperCover({
    String? deviceId,
    bool force = false,
  }) {
    if (_disposed) return Future.value(VibeCoverAutoSyncOutcome.failed);
    final existing = _inFlightAutoSync;
    if (existing != null && !force) return existing;
    final future = _runAutoWallpaperSync(deviceId: deviceId, force: force);
    _inFlightAutoSync = future;
    future.whenComplete(() {
      if (identical(_inFlightAutoSync, future)) {
        _inFlightAutoSync = null;
      }
    });
    return future;
  }

  Future<VibeCoverAutoSyncOutcome> _runAutoWallpaperSync({
    String? deviceId,
    required bool force,
  }) async {
    final startStoreEpoch = _storeEpoch;
    final reader = _macWallpaperReader;
    if (reader == null) {
      return VibeCoverAutoSyncOutcome.skippedUnavailable;
    }
    if (!_getIsLoggedIn()) {
      return VibeCoverAutoSyncOutcome.skippedUnauthenticated;
    }
    final token = _resolveAccessToken().trim();
    if (token.isEmpty) {
      return VibeCoverAutoSyncOutcome.skippedUnauthenticated;
    }
    final resolvedId = _sanitizeDeviceId(
      (deviceId != null && deviceId.trim().isNotEmpty)
          ? deviceId
          : await _resolveCachedLocalDeviceId(),
    );
    if (_disposed || _storeEpoch != startStoreEpoch) {
      return VibeCoverAutoSyncOutcome.failed;
    }
    if (resolvedId.isEmpty) {
      return VibeCoverAutoSyncOutcome.skippedUnauthenticated;
    }
    final startDeviceEpoch = _currentDeviceEpoch(resolvedId);

    final baseStr = (await _resolveBaseUrl()).trim();
    final baseUri = baseStr.isNotEmpty ? Uri.tryParse(baseStr) : null;
    if (!_isEpochCurrent(resolvedId, startStoreEpoch, startDeviceEpoch)) {
      return VibeCoverAutoSyncOutcome.failed;
    }
    if (baseUri == null) {
      return VibeCoverAutoSyncOutcome.skippedUnauthenticated;
    }

    VibeMacWallpaperPayload? payload;
    try {
      payload = await reader(
        lastUploadedHash: (force || _lastAutoUploadedHash.isEmpty)
            ? null
            : _lastAutoUploadedHash,
      );
    } catch (_) {
      return VibeCoverAutoSyncOutcome.skippedUnavailable;
    }
    if (!_isEpochCurrent(resolvedId, startStoreEpoch, startDeviceEpoch)) {
      return VibeCoverAutoSyncOutcome.failed;
    }
    if (payload == null) {
      return VibeCoverAutoSyncOutcome.skippedUnavailable;
    }

    if (payload.unchanged ||
        (!force &&
            _lastAutoUploadedHash.isNotEmpty &&
            payload.coverHash == _lastAutoUploadedHash)) {
      _autoSyncRetryTimer?.cancel();
      _autoSyncRetryTimer = null;
      _autoSyncRetryAttempt = 0;
      return VibeCoverAutoSyncOutcome.skippedUnchanged;
    }

    final bytes = payload.bytes;
    if (bytes == null ||
        !VibeDeviceCoverProcessor.isSupportedCoverImageBytes(
          bytes,
          maxBytes: kVibeCoverServerMaxBytes,
        )) {
      return VibeCoverAutoSyncOutcome.skippedUnavailable;
    }

    try {
      final result = await _apiClient.uploadCover(
        baseUri: baseUri,
        accessToken: token,
        deviceId: resolvedId,
        bytes: bytes,
        contentType:
            payload.contentType.isNotEmpty ? payload.contentType : 'image/jpeg',
        source: 'auto',
      );
      if (!_isEpochCurrent(resolvedId, startStoreEpoch, startDeviceEpoch)) {
        return VibeCoverAutoSyncOutcome.failed;
      }
      if (!result.ok) {
        return VibeCoverAutoSyncOutcome.failed;
      }

      if (result.skippedCustomPreserved) {
        _lastAutoUploadedHash = payload.coverHash;
        _autoSyncRetryTimer?.cancel();
        _autoSyncRetryTimer = null;
        _autoSyncRetryAttempt = 0;
        return VibeCoverAutoSyncOutcome.skippedCustomPreserved;
      }

      final effectiveHash = result.coverHash.isNotEmpty
          ? result.coverHash.toLowerCase()
          : payload.coverHash;
      final writeEpoch = _bumpDeviceEpoch(resolvedId);
      _deviceTargetHashes[resolvedId] = effectiveHash;
      _lastAutoUploadedHash = effectiveHash;
      _autoSyncRetryTimer?.cancel();
      _autoSyncRetryTimer = null;
      _autoSyncRetryAttempt = 0;
      _putMemory(resolvedId, effectiveHash, bytes);
      notifyListeners();
      await _writeDiskCover(
        resolvedId,
        effectiveHash,
        bytes,
        storeEpoch: startStoreEpoch,
        deviceEpoch: writeEpoch,
      );
      return VibeCoverAutoSyncOutcome.uploaded;
    } catch (_) {
      return VibeCoverAutoSyncOutcome.failed;
    }
  }

  /// Crops, compresses (`<= 960x540`, `<= 120 KB` JPEG), and uploads a user's
  /// custom cover (`source=custom`, L2), immediately updating local cache.
  Future<VibeCoverUploadResult> uploadCustomCover({
    required String deviceId,
    required Uint8List rawImageBytes,
  }) async {
    if (_disposed) {
      return const VibeCoverUploadResult(ok: false, errorCode: 'DISPOSED');
    }
    final startStoreEpoch = _storeEpoch;
    final safeId = _sanitizeDeviceId(deviceId);
    if (safeId.isEmpty) {
      return const VibeCoverUploadResult(
        ok: false,
        statusCode: 400,
        errorCode: 'INVALID_DEVICE_ID',
      );
    }
    if (!_getIsLoggedIn() || _resolveAccessToken().trim().isEmpty) {
      return const VibeCoverUploadResult(
        ok: false,
        statusCode: 401,
        errorCode: 'UNAUTHORIZED',
      );
    }
    final baseStr = (await _resolveBaseUrl()).trim();
    final baseUri = baseStr.isNotEmpty ? Uri.tryParse(baseStr) : null;
    if (_disposed || _storeEpoch != startStoreEpoch) {
      return const VibeCoverUploadResult(ok: false, errorCode: 'STALE_SESSION');
    }
    if (baseUri == null) {
      return const VibeCoverUploadResult(
        ok: false,
        errorCode: 'API_NOT_CONFIGURED',
      );
    }

    final processed = await _customImageProcessor(rawImageBytes);
    if (_disposed || _storeEpoch != startStoreEpoch) {
      return const VibeCoverUploadResult(ok: false, errorCode: 'STALE_SESSION');
    }
    if (processed == null ||
        !VibeDeviceCoverProcessor.isSupportedCoverImageBytes(
          processed,
          maxBytes: kVibeCoverServerMaxBytes,
        )) {
      return const VibeCoverUploadResult(
        ok: false,
        statusCode: 400,
        errorCode: 'INVALID_COVER_IMAGE',
      );
    }

    try {
      final result = await _apiClient.uploadCover(
        baseUri: baseUri,
        accessToken: _resolveAccessToken().trim(),
        deviceId: safeId,
        bytes: processed,
        contentType: 'image/jpeg',
        source: 'custom',
      );
      if (_disposed || _storeEpoch != startStoreEpoch) return result;
      if (result.ok && result.coverHash.isNotEmpty) {
        final hash = result.coverHash.toLowerCase();
        final deviceEpoch = _bumpDeviceEpoch(safeId);
        _deviceTargetHashes[safeId] = hash;
        _putMemory(safeId, hash, processed);
        _failedFetchUntil.removeWhere((k, _) => k.startsWith('$safeId:'));
        notifyListeners();
        await _writeDiskCover(
          safeId,
          hash,
          processed,
          storeEpoch: startStoreEpoch,
          deviceEpoch: deviceEpoch,
        );
      }
      return result;
    } catch (_) {
      return const VibeCoverUploadResult(
        ok: false,
        errorCode: 'NETWORK_ERROR',
      );
    }
  }

  /// Clears a device's custom/auto cover on the server (`DELETE`) and evicts
  /// local memory & disk cache so it falls back to L3 until re-synced.
  Future<bool> deleteCustomCover({required String deviceId}) async {
    if (_disposed) return false;
    final startStoreEpoch = _storeEpoch;
    final safeId = _sanitizeDeviceId(deviceId);
    if (safeId.isEmpty) return false;
    if (!_getIsLoggedIn()) return false;
    final token = _resolveAccessToken().trim();
    if (token.isEmpty) return false;
    final baseStr = (await _resolveBaseUrl()).trim();
    final baseUri = baseStr.isNotEmpty ? Uri.tryParse(baseStr) : null;
    if (_disposed || _storeEpoch != startStoreEpoch) return false;
    if (baseUri == null) return false;

    try {
      final ok = await _apiClient.deleteCover(
        baseUri: baseUri,
        accessToken: token,
        deviceId: safeId,
      );
      if (!ok || _disposed || _storeEpoch != startStoreEpoch) return ok;

      final deviceEpoch = _bumpDeviceEpoch(safeId);
      _deviceTargetHashes[safeId] = '';
      _memoryCache.remove(safeId);
      _failedFetchUntil.removeWhere((k, _) => k.startsWith('$safeId:'));
      notifyListeners();
      await _deleteDiskFilesForDevice(
        safeId,
        storeEpoch: startStoreEpoch,
        deviceEpoch: deviceEpoch,
      );
      await _resetAutoHashIfLocalDevice(
        safeId,
        storeEpoch: startStoreEpoch,
        triggerSyncIfActive: false,
      );
      return true;
    } catch (_) {
      return false;
    }
  }

  /// Clears in-memory cache (and optionally disk cache, e.g. on sign-out).
  Future<void> clearAll({bool clearDisk = false}) async {
    final myStoreEpoch = ++_storeEpoch;
    _deviceEpochs.clear();
    _deviceTargetHashes.clear();
    _memoryCache.clear();
    _inFlightFetches.clear();
    _failedFetchUntil.clear();
    _autoSyncRetryTimer?.cancel();
    _autoSyncRetryTimer = null;
    _autoSyncRetryAttempt = 0;
    _lastAutoUploadedHash = '';
    _cachedLocalDeviceId = '';
    if (!_disposed) {
      notifyListeners();
    }
    if (clearDisk) {
      final cachedDir = _resolvedDir;
      if (cachedDir != null) {
        // Atomically purge already-resolved cover directory synchronously so
        // concurrent post-switch fetches/writes can never race with stale
        // asynchronous directory deletions.
        _deleteAllFilesInDirSync(cachedDir);
      } else {
        final dir = await _getCoverDir();
        if (dir != null && !_disposed && _storeEpoch == myStoreEpoch) {
          _deleteAllFilesInDirSync(dir);
        }
      }
    }
  }

  static void _deleteAllFilesInDirSync(Directory dir) {
    try {
      if (!dir.existsSync()) return;
      for (final entity in dir.listSync(followLinks: false)) {
        if (entity is File) {
          try {
            entity.deleteSync();
          } catch (_) {}
        }
      }
    } catch (_) {}
  }

  @override
  void dispose() {
    _disposed = true;
    _storeEpoch++;
    _autoSyncTimer?.cancel();
    _autoSyncTimer = null;
    _autoSyncRetryTimer?.cancel();
    _autoSyncRetryTimer = null;
    _autoSyncRetryAttempt = 0;
    _deviceEpochs.clear();
    _deviceTargetHashes.clear();
    _memoryCache.clear();
    _inFlightFetches.clear();
    _failedFetchUntil.clear();
    super.dispose();
  }
}

/// L3 built-in Pure Apple Liquid Glass fallback cover (zero purple, zero
/// `BackdropFilter`, zero broken image states).
///
/// - Light: Titanium-pearl frosted glass (`#F3F5F9 -> #E6EAF1 -> #D9DFE9`)
/// - Dark: Deep-space obsidian frosted glass (`#1E222B -> #14171F -> #0D0F15`)
class VibeDefaultDeviceCover extends StatelessWidget {
  const VibeDefaultDeviceCover({
    super.key,
    this.isDark,
  });

  final bool? isDark;

  @override
  Widget build(BuildContext context) {
    final dark = isDark ?? (Theme.of(context).brightness == Brightness.dark);
    final colors = dark
        ? const <Color>[
            Color(0xFF1E222B),
            Color(0xFF14171F),
            Color(0xFF0D0F15),
          ]
        : const <Color>[
            Color(0xFFF3F5F9),
            Color(0xFFE6EAF1),
            Color(0xFFD9DFE9),
          ];

    return RepaintBoundary(
      child: DecoratedBox(
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: colors,
            stops: const <double>[0.0, 0.54, 1.0],
          ),
        ),
        child: CustomPaint(
          painter: _LiquidGlassCoverSheenPainter(isDark: dark),
          child: const SizedBox.expand(),
        ),
      ),
    );
  }
}

class _LiquidGlassCoverSheenPainter extends CustomPainter {
  const _LiquidGlassCoverSheenPainter({required this.isDark});

  final bool isDark;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;

    // Soft upper-left pearl/crystal light bloom
    final primaryBloom = Paint()
      ..shader = ui.Gradient.radial(
        Offset(size.width * 0.24, size.height * 0.18),
        size.longestSide * 0.65,
        isDark
            ? const <Color>[Color(0x20FFFFFF), Color(0x00FFFFFF)]
            : const <Color>[Color(0xB8FFFFFF), Color(0x00FFFFFF)],
      );
    canvas.drawRect(Offset.zero & size, primaryBloom);

    // Subtle lower-right depth glass refraction
    final secondaryBloom = Paint()
      ..shader = ui.Gradient.radial(
        Offset(size.width * 0.82, size.height * 0.88),
        size.longestSide * 0.55,
        isDark
            ? const <Color>[Color(0x14E5E7EB), Color(0x00000000)]
            : const <Color>[Color(0x1A111318), Color(0x00111318)],
      );
    canvas.drawRect(Offset.zero & size, secondaryBloom);

    // Delicate diagonal specular refraction band
    final specular = Paint()
      ..shader = ui.Gradient.linear(
        Offset(size.width * 0.12, 0),
        Offset(size.width * 0.72, size.height),
        isDark
            ? const <Color>[
                Color(0x00FFFFFF),
                Color(0x0FFFFFFF),
                Color(0x00FFFFFF),
              ]
            : const <Color>[
                Color(0x00FFFFFF),
                Color(0x52FFFFFF),
                Color(0x00FFFFFF),
              ],
        const <double>[0.22, 0.50, 0.78],
      );
    canvas.drawRect(Offset.zero & size, specular);
  }

  @override
  bool shouldRepaint(covariant _LiquidGlassCoverSheenPainter oldDelegate) {
    return oldDelegate.isDark != isDark;
  }
}

/// Reusable cover renderer backed by [VibeDeviceCoverStore] with automatic L3
/// fallback, optional `45%` offline frosted dim veil, and optional static image
/// blur (`ImageFiltered`, never per-frame `BackdropFilter`) for connection
/// transition backgrounds.
class VibeDeviceCoverView extends StatefulWidget {
  static const Key offlineDimVeilKey = Key('vibe_device_cover_offline_veil');

  const VibeDeviceCoverView({
    super.key,
    required this.store,
    required this.deviceId,
    required this.coverHash,
    this.isDark,
    this.offline = false,
    this.blurSigma = 0.0,
    this.fit = BoxFit.cover,
    this.borderRadius,
  });

  final VibeDeviceCoverStore store;
  final String deviceId;
  final String coverHash;
  final bool? isDark;
  final bool offline;
  final double blurSigma;
  final BoxFit fit;
  final BorderRadius? borderRadius;

  @override
  State<VibeDeviceCoverView> createState() => _VibeDeviceCoverViewState();
}

class _VibeDeviceCoverViewState extends State<VibeDeviceCoverView> {
  @override
  void initState() {
    super.initState();
    _scheduleEnsure();
  }

  @override
  void didUpdateWidget(covariant VibeDeviceCoverView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.store != widget.store ||
        oldWidget.deviceId != widget.deviceId ||
        oldWidget.coverHash != widget.coverHash) {
      _scheduleEnsure();
    }
  }

  void _scheduleEnsure() {
    final store = widget.store;
    final deviceId = widget.deviceId;
    final coverHash = widget.coverHash;
    scheduleMicrotask(() {
      if (!mounted) return;
      unawaited(store.ensureCover(deviceId: deviceId, coverHash: coverHash));
    });
  }

  @override
  Widget build(BuildContext context) {
    final dark =
        widget.isDark ?? (Theme.of(context).brightness == Brightness.dark);

    Widget content = AnimatedBuilder(
      animation: widget.store,
      builder: (context, _) {
        final bytes = widget.store.peekCachedBytes(
          widget.deviceId,
          expectedCoverHash: widget.coverHash,
          allowStale: true,
        );
        final fallback = VibeDefaultDeviceCover(isDark: dark);
        Widget cover;
        if (bytes == null || bytes.isEmpty) {
          cover = fallback;
        } else {
          cover = Image.memory(
            bytes,
            fit: widget.fit,
            width: double.infinity,
            height: double.infinity,
            gaplessPlayback: true,
            filterQuality: FilterQuality.medium,
            errorBuilder: (_, __, ___) => fallback,
          );

          if (widget.blurSigma > 0.0) {
            cover = ImageFiltered(
              imageFilter: ui.ImageFilter.blur(
                sigmaX: widget.blurSigma,
                sigmaY: widget.blurSigma,
                tileMode: TileMode.clamp,
              ),
              child: cover,
            );
          }
        }

        if (widget.offline) {
          cover = Stack(
            fit: StackFit.expand,
            children: <Widget>[
              cover,
              ColoredBox(
                key: VibeDeviceCoverView.offlineDimVeilKey,
                color: dark
                    ? const Color(0x730F1117)
                    : const Color(0x73F6F7FB),
              ),
            ],
          );
        }

        return cover;
      },
    );

    if (widget.borderRadius != null) {
      content = ClipRRect(
        borderRadius: widget.borderRadius!,
        child: content,
      );
    }

    return content;
  }
}
