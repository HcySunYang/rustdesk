import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_hbb/common/vibe_device_cover_store.dart';
import 'package:flutter_hbb/common/vibe_devices_controller.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:path/path.dart' as p;

Uint8List _makeValidJpeg({int width = 32, int height = 18, int r = 40, int g = 80, int b = 120}) {
  final image = img.Image(width: width, height: height);
  for (var y = 0; y < height; y++) {
    for (var x = 0; x < width; x++) {
      image.setPixelRgb(
        x,
        y,
        (r + x) % 256,
        (g + y) % 256,
        (b + x + y) % 256,
      );
    }
  }
  return Uint8List.fromList(img.encodeJpg(image, quality: 80));
}

Uint8List _makeValidPng({int width = 1200, int height = 900}) {
  final image = img.Image(width: width, height: height);
  for (var y = 0; y < height; y++) {
    for (var x = 0; x < width; x++) {
      image.setPixelRgb(x, y, (x * 3) % 256, (y * 5) % 256, 180);
    }
  }
  return Uint8List.fromList(img.encodePng(image));
}

class _FakeCoverApiClient implements VibeCoverApiClient {
  int fetchCalls = 0;
  int uploadCalls = 0;
  int deleteCalls = 0;
  String? lastIfNoneMatch;
  String? lastUploadSource;
  Uint8List? lastUploadedBytes;

  Future<VibeCoverFetchResponse> Function({
    required Uri baseUri,
    required String accessToken,
    required String deviceId,
    String? ifNoneMatch,
  })? onFetch;

  Future<VibeCoverUploadResult> Function({
    required Uri baseUri,
    required String accessToken,
    required String deviceId,
    required Uint8List bytes,
    required String contentType,
    required String source,
  })? onUpload;

  Future<bool> Function({
    required Uri baseUri,
    required String accessToken,
    required String deviceId,
  })? onDelete;

  @override
  Future<VibeCoverFetchResponse> fetchCover({
    required Uri baseUri,
    required String accessToken,
    required String deviceId,
    String? ifNoneMatch,
  }) async {
    fetchCalls++;
    lastIfNoneMatch = ifNoneMatch;
    if (onFetch != null) {
      return onFetch!(
        baseUri: baseUri,
        accessToken: accessToken,
        deviceId: deviceId,
        ifNoneMatch: ifNoneMatch,
      );
    }
    return const VibeCoverFetchResponse(statusCode: 404);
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
    uploadCalls++;
    lastUploadSource = source;
    lastUploadedBytes = bytes;
    if (onUpload != null) {
      return onUpload!(
        baseUri: baseUri,
        accessToken: accessToken,
        deviceId: deviceId,
        bytes: bytes,
        contentType: contentType,
        source: source,
      );
    }
    return VibeCoverUploadResult(
      ok: true,
      status: 'ok',
      coverHash: 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa',
      coverSource: source,
      updatedAt: 1767225600,
      statusCode: 200,
    );
  }

  @override
  Future<bool> deleteCover({
    required Uri baseUri,
    required String accessToken,
    required String deviceId,
  }) async {
    deleteCalls++;
    if (onDelete != null) {
      return onDelete!(
        baseUri: baseUri,
        accessToken: accessToken,
        deviceId: deviceId,
      );
    }
    return true;
  }
}

void main() {
  group('VibeDevicesController cover metadata integration', () {
    test('parses and preserves cover metadata even when device is offline', () {
      final body = jsonEncode({
        'devices': [
          {
            'id': '111222333',
            'bound': true,
            'in_address_book': true,
            'online': false,
            'hostname': 'Studio-Mac',
            'cover_hash': 'abcdef1234567890abcdef1234567890',
            'cover_source': 'custom',
            'cover_updated_at': 1767225600,
          },
          {
            'id': '444555666',
            'bound': true,
            'in_address_book': false,
            'online': true,
            'hostname': 'Air-Mac',
            'cover_hash': '',
            'cover_source': '',
            'cover_updated_at': 0,
          },
        ],
        'ttl_seconds': 90,
        'server_time': 1767225700,
      });

      final parsed = VrDevicesResponse.tryParseJson(body);
      expect(parsed, isNotNull);
      expect(parsed!.devices.length, 2);

      final merged = VibeDevicesMerger.merge(
        vrApiDevices: parsed.devices,
        abPeers: const [],
        favPeers: const [],
        recentPeers: const [],
        myId: '999999999',
        wssEnabled: true,
        vrApiActive: true,
        hbbsOnlineIds: const {},
        hbbsOfflineIds: const {},
      );

      final studio = merged.firstWhere((d) => d.id == '111222333');
      expect(studio.online, isFalse);
      expect(studio.coverHash, 'abcdef1234567890abcdef1234567890');
      expect(studio.coverSource, 'custom');
      expect(studio.coverUpdatedAt, 1767225600);
      expect(studio.hasCover, isTrue);
      expect(studio.hasCustomCover, isTrue);

      final air = merged.firstWhere((d) => d.id == '444555666');
      expect(air.online, isTrue);
      expect(air.hasCover, isFalse);
      expect(air.hasCustomCover, isFalse);
    });
  });

  group('VibeDeviceCoverProcessor', () {
    test('validates JPEG, PNG, WebP magic bytes and rejects invalid payloads', () {
      expect(
        VibeDeviceCoverProcessor.isSupportedCoverImageBytes(_makeValidJpeg()),
        isTrue,
      );
      expect(
        VibeDeviceCoverProcessor.isSupportedCoverImageBytes(
          Uint8List.fromList([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x00]),
        ),
        isTrue,
      );
      expect(
        VibeDeviceCoverProcessor.isSupportedCoverImageBytes(
          Uint8List.fromList(utf8.encode('RIFF1234WEBPxxxx')),
        ),
        isTrue,
      );
      expect(
        VibeDeviceCoverProcessor.isSupportedCoverImageBytes(Uint8List(0)),
        isFalse,
      );
      expect(
        VibeDeviceCoverProcessor.isSupportedCoverImageBytes(
          Uint8List.fromList(utf8.encode('<svg></svg>')),
        ),
        isFalse,
      );
    });

    test('center-crops 4:3 input to 16:9 within 960x540 and <= 120KB JPEG', () {
      final rawPng = _makeValidPng(width: 1200, height: 900);
      final processed = VibeDeviceCoverProcessor.processCustomCoverBytes(rawPng);
      expect(processed, isNotNull);
      expect(
        VibeDeviceCoverProcessor.isSupportedCoverImageBytes(
          processed!,
          maxBytes: kVibeCoverClientMaxBytes,
        ),
        isTrue,
      );
      final decoded = img.decodeJpg(processed);
      expect(decoded, isNotNull);
      expect(decoded!.width, 960);
      expect(decoded.height, 540);
    });

    test('returns null for undecodable corrupt bytes', () {
      final corrupt = Uint8List.fromList([1, 2, 3, 4, 5, 6, 7, 8]);
      expect(VibeDeviceCoverProcessor.processCustomCoverBytes(corrupt), isNull);
    });
  });

  group('VibeDeviceCoverStore caching, hash refresh, offline & custom override', () {
    late Directory tempDir;
    late _FakeCoverApiClient api;
    late DateTime fakeNow;

    VibeDeviceCoverStore createStore({
      int memoryCapacity = 32,
      bool loggedIn = true,
      VibeMacWallpaperReader? macReader,
    }) {
      return VibeDeviceCoverStore(
        apiClient: api,
        coverDirectoryProvider: () async => tempDir,
        resolveBaseUrl: () async => 'https://example.invalid',
        resolveAccessToken: () => 'test-bearer-token',
        getIsLoggedIn: () => loggedIn,
        resolveLocalDeviceId: () async => '111222333',
        macWallpaperReader: macReader,
        customImageProcessor: (raw) async =>
            VibeDeviceCoverProcessor.processCustomCoverBytes(raw),
        now: () => fakeNow,
        memoryCapacity: memoryCapacity,
      );
    }

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp('vibe_cover_store_test_');
      api = _FakeCoverApiClient();
      fakeNow = DateTime.utc(2027, 1, 1, 12, 0, 0);
    });

    tearDown(() async {
      if (await tempDir.exists()) {
        await tempDir.delete(recursive: true);
      }
    });

    test('disk cache hit avoids network and populates memory LRU', () async {
      const hash1 = '11223344556677889900aabbccddeeff';
      final jpgBytes = _makeValidJpeg(r: 10, g: 20, b: 30);
      final cachedFile = File(
        p.join(tempDir.path, VibeDeviceCoverStore.buildCoverFileName('100200300', hash1)),
      );
      await cachedFile.writeAsBytes(jpgBytes);

      final store = createStore();
      addTearDown(store.dispose);

      final resolved1 = await store.ensureCover(deviceId: '100200300', coverHash: hash1);
      expect(resolved1, equals(jpgBytes));
      expect(api.fetchCalls, 0);
      expect(store.peekCachedBytes('100200300', expectedCoverHash: hash1), equals(jpgBytes));

      // Second lookup hits memory LRU directly with zero extra calls.
      final resolved2 = await store.ensureCover(deviceId: '100200300', coverHash: hash1);
      expect(resolved2, equals(jpgBytes));
      expect(api.fetchCalls, 0);
    });

    test('hash change fetches new cover, writes new disk file, and deletes stale file', () async {
      const hash1 = 'aaaa1111bbbb2222cccc3333dddd4444';
      const hash2 = 'ffff9999eeee8888dddd7777cccc6666';
      final jpg1 = _makeValidJpeg(r: 10, g: 10, b: 10);
      final jpg2 = _makeValidJpeg(r: 200, g: 150, b: 90);

      final file1 = File(p.join(tempDir.path, '100200300_aaaa1111.jpg'));
      final file2 = File(p.join(tempDir.path, '100200300_ffff9999.jpg'));
      await file1.writeAsBytes(jpg1);

      api.onFetch = ({
        required baseUri,
        required accessToken,
        required deviceId,
        ifNoneMatch,
      }) async {
        return VibeCoverFetchResponse(
          statusCode: 200,
          bytes: jpg2,
          contentType: 'image/jpeg',
          etag: hash2,
        );
      };

      final store = createStore();
      addTearDown(store.dispose);

      // Load hash1 from disk first
      expect(await store.ensureCover(deviceId: '100200300', coverHash: hash1), equals(jpg1));
      expect(api.fetchCalls, 0);

      // Refresh with hash2 -> fetches from server, writes file2, cleans up file1
      final resolved2 = await store.ensureCover(deviceId: '100200300', coverHash: hash2);
      expect(resolved2, equals(jpg2));
      expect(api.fetchCalls, 1);
      expect(api.lastIfNoneMatch, hash1);
      expect(await file2.exists(), isTrue);
      expect(await file1.exists(), isFalse);
    });

    test('offline network failure degrades to last cached cover or L3 null', () async {
      const hash1 = '12345678abcdef0012345678abcdef00';
      const hash2 = '87654321abcdef0087654321abcdef00';
      final jpg1 = _makeValidJpeg(r: 50, g: 60, b: 70);
      final file1 = File(p.join(tempDir.path, '200300400_12345678.jpg'));
      await file1.writeAsBytes(jpg1);

      api.onFetch = ({
        required baseUri,
        required accessToken,
        required deviceId,
        ifNoneMatch,
      }) async {
        throw const SocketException('offline');
      };

      final store = createStore();
      addTearDown(store.dispose);

      // Device with prior disk cover degrades cleanly to last cached cover when offline
      final degraded = await store.ensureCover(deviceId: '200300400', coverHash: hash2);
      expect(degraded, equals(jpg1));
      expect(api.fetchCalls, 1);

      // Immediate retry stays within failure backoff (does not hammer offline network)
      final degradedAgain = await store.ensureCover(deviceId: '200300400', coverHash: hash2);
      expect(degradedAgain, equals(jpg1));
      expect(api.fetchCalls, 1);

      // Device with no cached cover at all falls back cleanly to null (L3)
      final noCache = await store.ensureCover(deviceId: '500600700', coverHash: hash1);
      expect(noCache, isNull);
    });

    test('empty coverHash and 404 immediately evict cache and fall back to L3', () async {
      const hash1 = 'deadbeef12345678deadbeef12345678';
      final jpg1 = _makeValidJpeg();
      final file1 = File(p.join(tempDir.path, '300400500_deadbeef.jpg'));
      await file1.writeAsBytes(jpg1);

      final store = createStore();
      addTearDown(store.dispose);

      expect(await store.ensureCover(deviceId: '300400500', coverHash: hash1), equals(jpg1));
      expect(await store.ensureCover(deviceId: '300400500', coverHash: ''), isNull);
      expect(store.peekCachedBytes('300400500'), isNull);
      expect(await file1.exists(), isFalse);

      // 404 clears stale memory/disk cover
      await file1.writeAsBytes(jpg1);
      expect(await store.ensureCover(deviceId: '300400500', coverHash: hash1), equals(jpg1));
      api.onFetch = ({
        required baseUri,
        required accessToken,
        required deviceId,
        ifNoneMatch,
      }) async =>
          const VibeCoverFetchResponse(statusCode: 404);
      expect(
        await store.ensureCover(
          deviceId: '300400500',
          coverHash: 'cafebabe12345678cafebabe12345678',
        ),
        isNull,
      );
      expect(store.peekCachedBytes('300400500'), isNull);
      expect(await file1.exists(), isFalse);
    });

    test('memory LRU evicts least recently used entries beyond capacity', () async {
      final store = createStore(memoryCapacity: 2);
      addTearDown(store.dispose);

      final jpgA = _makeValidJpeg(r: 10);
      final jpgB = _makeValidJpeg(r: 100);
      final jpgC = _makeValidJpeg(r: 200);
      await File(p.join(tempDir.path, '111_aaaa0001.jpg')).writeAsBytes(jpgA);
      await File(p.join(tempDir.path, '222_bbbb0002.jpg')).writeAsBytes(jpgB);
      await File(p.join(tempDir.path, '333_cccc0003.jpg')).writeAsBytes(jpgC);

      await store.ensureCover(deviceId: '111', coverHash: 'aaaa0001');
      await store.ensureCover(deviceId: '222', coverHash: 'bbbb0002');
      // Touch 111 so 222 becomes least recently used
      expect(store.peekCachedBytes('111'), equals(jpgA));
      await store.ensureCover(deviceId: '333', coverHash: 'cccc0003');

      expect(store.memoryEntryCount, 2);
      expect(store.peekCachedBytes('111'), equals(jpgA));
      expect(store.peekCachedBytes('333'), equals(jpgC));
      expect(store.peekCachedBytes('222'), isNull);
    });

    test('auto macOS wallpaper sync deduplicates, respects custom preservation, and degrades silently', () async {
      final wallJpg = _makeValidJpeg(r: 80, g: 120, b: 160);
      const wallHash = 'a1b2c3d4e5f60708a1b2c3d4e5f60708';
      VibeMacWallpaperPayload? nextPayload = VibeMacWallpaperPayload(
        bytes: wallJpg,
        coverHash: wallHash,
        width: 960,
        height: 540,
      );

      api.onUpload = ({
        required baseUri,
        required accessToken,
        required deviceId,
        required bytes,
        required contentType,
        required source,
      }) async {
        return VibeCoverUploadResult(
          ok: true,
          status: 'ok',
          coverHash: wallHash,
          coverSource: source,
          updatedAt: 1767225600,
          statusCode: 200,
        );
      };

      final store = createStore(
        macReader: ({String? lastUploadedHash}) async {
          final current = nextPayload;
          if (current == null) return null;
          if (lastUploadedHash == current.coverHash) {
            return VibeMacWallpaperPayload(
              coverHash: current.coverHash,
              unchanged: true,
            );
          }
          return current;
        },
      );
      addTearDown(store.dispose);

      // 1) First auto sync uploads and caches locally
      final r1 = await store.syncLocalMacWallpaperCover();
      expect(r1, VibeCoverAutoSyncOutcome.uploaded);
      expect(api.uploadCalls, 1);
      expect(api.lastUploadSource, 'auto');
      expect(store.peekCachedBytes('111222333', expectedCoverHash: wallHash), equals(wallJpg));

      // 2) Second auto sync sees unchanged hash -> skips upload
      final r2 = await store.syncLocalMacWallpaperCover();
      expect(r2, VibeCoverAutoSyncOutcome.skippedUnchanged);
      expect(api.uploadCalls, 1);

      // 3) Server preserves existing custom cover -> auto does NOT clobber cache
      final customJpg = _makeValidJpeg(r: 250, g: 40, b: 40);
      const customHash = '99887766554433221100998877665544';
      await File(p.join(tempDir.path, '111222333_99887766.jpg')).writeAsBytes(customJpg);
      await store.ensureCover(deviceId: '111222333', coverHash: customHash);

      const wallHash2 = 'b2c3d4e5f6070809b2c3d4e5f6070809';
      nextPayload = VibeMacWallpaperPayload(
        bytes: wallJpg,
        coverHash: wallHash2,
        width: 960,
        height: 540,
      );
      api.onUpload = ({
        required baseUri,
        required accessToken,
        required deviceId,
        required bytes,
        required contentType,
        required source,
      }) async {
        return const VibeCoverUploadResult(
          ok: true,
          status: 'skipped_custom_preserved',
          coverHash: customHash,
          coverSource: 'custom',
          statusCode: 200,
        );
      };
      final r3 = await store.syncLocalMacWallpaperCover();
      expect(r3, VibeCoverAutoSyncOutcome.skippedCustomPreserved);
      expect(store.peekCachedBytes('111222333', expectedCoverHash: customHash), equals(customJpg));

      // 4) Unreadable wallpaper returns null -> silently skippedUnavailable
      nextPayload = null;
      final r4 = await store.syncLocalMacWallpaperCover(force: true);
      expect(r4, VibeCoverAutoSyncOutcome.skippedUnavailable);
    });

    test('custom cover upload processes image, caches immediately, and delete restores L3', () async {
      const customHash = 'c0ffee1234567890c0ffee1234567890';
      api.onUpload = ({
        required baseUri,
        required accessToken,
        required deviceId,
        required bytes,
        required contentType,
        required source,
      }) async {
        expect(source, 'custom');
        expect(contentType, 'image/jpeg');
        expect(bytes.length, lessThanOrEqualTo(kVibeCoverClientMaxBytes));
        return const VibeCoverUploadResult(
          ok: true,
          status: 'ok',
          coverHash: customHash,
          coverSource: 'custom',
          updatedAt: 1767225800,
          statusCode: 200,
        );
      };

      final store = createStore();
      addTearDown(store.dispose);

      // Invalid image rejected locally before API call
      final bad = await store.uploadCustomCover(
        deviceId: '111222333',
        rawImageBytes: Uint8List.fromList([0, 1, 2, 3]),
      );
      expect(bad.ok, isFalse);
      expect(api.uploadCalls, 0);

      // Valid PNG cropped & uploaded as JPEG
      final rawPng = _makeValidPng(width: 640, height: 480);
      final ok = await store.uploadCustomCover(
        deviceId: '111222333',
        rawImageBytes: rawPng,
      );
      expect(ok.ok, isTrue);
      expect(ok.coverHash, customHash);
      expect(api.uploadCalls, 1);
      expect(store.peekCachedBytes('111222333', expectedCoverHash: customHash), isNotNull);
      expect(
        await File(p.join(tempDir.path, '111222333_c0ffee12.jpg')).exists(),
        isTrue,
      );

      // Delete custom cover evicts both memory and disk cache
      final deleted = await store.deleteCustomCover(deviceId: '111222333');
      expect(deleted, isTrue);
      expect(api.deleteCalls, 1);
      expect(store.peekCachedBytes('111222333'), isNull);
      expect(
        await File(p.join(tempDir.path, '111222333_c0ffee12.jpg')).exists(),
        isFalse,
      );
    });

    test('P1-2 regression: remote DELETE observed via syncFromDevices resets auto dedup hash so L1 wallpaper recovers', () async {
      final wallJpg = _makeValidJpeg(r: 30, g: 140, b: 200);
      const wallHash = 'f1e2d3c4b5a69788f1e2d3c4b5a69788';
      var serverHasCustom = true;

      api.onUpload = ({
        required baseUri,
        required accessToken,
        required deviceId,
        required bytes,
        required contentType,
        required source,
      }) async {
        if (serverHasCustom && source == 'auto') {
          return const VibeCoverUploadResult(
            ok: true,
            status: 'skipped_custom_preserved',
            coverHash: '99998888777766665555444433332222',
            coverSource: 'custom',
            statusCode: 200,
          );
        }
        return const VibeCoverUploadResult(
          ok: true,
          status: 'ok',
          coverHash: wallHash,
          coverSource: 'auto',
          updatedAt: 1767226000,
          statusCode: 200,
        );
      };

      final store = createStore(
        macReader: ({String? lastUploadedHash}) async {
          if (lastUploadedHash == wallHash) {
            return const VibeMacWallpaperPayload(
              coverHash: wallHash,
              unchanged: true,
            );
          }
          return VibeMacWallpaperPayload(
            bytes: wallJpg,
            coverHash: wallHash,
            width: 960,
            height: 540,
          );
        },
      );
      addTearDown(store.dispose);

      // 1) Initial auto sync hits skipped_custom_preserved and records W1
      expect(
        await store.syncLocalMacWallpaperCover(),
        VibeCoverAutoSyncOutcome.skippedCustomPreserved,
      );
      expect(store.lastAutoUploadedHash, wallHash);
      expect(
        await store.syncLocalMacWallpaperCover(),
        VibeCoverAutoSyncOutcome.skippedUnchanged,
      );

      // 2) Remote client (e.g. iPhone) deletes the custom cover -> server reports coverHash: ''
      serverHasCustom = false;
      await store.syncFromDevices(const [
        VibeDeviceItem(id: '111222333', coverHash: '', coverSource: ''),
      ]);
      expect(store.lastAutoUploadedHash, '');

      // 3) Next auto wallpaper sync MUST re-upload W1 and recover L1 cover
      expect(
        await store.syncLocalMacWallpaperCover(),
        VibeCoverAutoSyncOutcome.uploaded,
      );
      expect(store.lastAutoUploadedHash, wallHash);
      expect(
        store.peekCachedBytes('111222333', expectedCoverHash: wallHash),
        equals(wallJpg),
      );

      // 4) Remote DELETE after an uploaded auto cover also resets and allows re-upload
      await store.syncFromDevices(const [
        VibeDeviceItem(id: '111222333', coverHash: '', coverSource: ''),
      ]);
      expect(store.lastAutoUploadedHash, '');
      expect(
        await store.syncLocalMacWallpaperCover(),
        VibeCoverAutoSyncOutcome.uploaded,
      );
    });

    test('P1-3 regression: epoch fencing blocks stale in-flight fetches & auto-sync across clearAll, delete, and custom upload', () async {
      const hashOld = '11111111aaaaaaaa11111111aaaaaaaa';
      const hashNew = '22222222bbbbbbbb22222222bbbbbbbb';
      final jpgOld = _makeValidJpeg(r: 20, g: 30, b: 40);

      // Case A: In-flight fetch crosses clearAll(clearDisk: true)
      final completerA = Completer<VibeCoverFetchResponse>();
      api.onFetch = ({
        required baseUri,
        required accessToken,
        required deviceId,
        ifNoneMatch,
      }) =>
          completerA.future;

      final storeA = createStore();
      addTearDown(storeA.dispose);

      final fetchFutureA = storeA.ensureCover(deviceId: '100200300', coverHash: hashOld);
      await Future<void>.delayed(Duration.zero);
      await storeA.clearAll(clearDisk: true);
      completerA.complete(
        VibeCoverFetchResponse(
          statusCode: 200,
          bytes: jpgOld,
          contentType: 'image/jpeg',
          etag: hashOld,
        ),
      );
      expect(await fetchFutureA, isNull);
      expect(storeA.peekCachedBytes('100200300'), isNull);
      expect(await tempDir.list().toList(), isEmpty);

      // Case B: In-flight fetch crosses deleteCustomCover
      final completerB = Completer<VibeCoverFetchResponse>();
      api.onFetch = ({
        required baseUri,
        required accessToken,
        required deviceId,
        ifNoneMatch,
      }) =>
          completerB.future;

      final fetchFutureB = storeA.ensureCover(deviceId: '100200300', coverHash: hashOld);
      await Future<void>.delayed(Duration.zero);
      expect(await storeA.deleteCustomCover(deviceId: '100200300'), isTrue);
      completerB.complete(
        VibeCoverFetchResponse(
          statusCode: 200,
          bytes: jpgOld,
          contentType: 'image/jpeg',
          etag: hashOld,
        ),
      );
      expect(await fetchFutureB, isNull);
      expect(storeA.peekCachedBytes('100200300'), isNull);
      expect(await tempDir.list().toList(), isEmpty);

      // Case C: In-flight fetch for hashOld crosses uploadCustomCover producing hashNew
      final completerC = Completer<VibeCoverFetchResponse>();
      api.onFetch = ({
        required baseUri,
        required accessToken,
        required deviceId,
        ifNoneMatch,
      }) =>
          completerC.future;
      api.onUpload = ({
        required baseUri,
        required accessToken,
        required deviceId,
        required bytes,
        required contentType,
        required source,
      }) async =>
          const VibeCoverUploadResult(
            ok: true,
            status: 'ok',
            coverHash: hashNew,
            coverSource: 'custom',
            updatedAt: 1767226100,
            statusCode: 200,
          );

      final fetchFutureC = storeA.ensureCover(deviceId: '100200300', coverHash: hashOld);
      await Future<void>.delayed(Duration.zero);
      final uploadRes = await storeA.uploadCustomCover(
        deviceId: '100200300',
        rawImageBytes: _makeValidPng(width: 320, height: 180),
      );
      expect(uploadRes.ok, isTrue);

      completerC.complete(
        VibeCoverFetchResponse(
          statusCode: 200,
          bytes: jpgOld,
          contentType: 'image/jpeg',
          etag: hashOld,
        ),
      );
      expect(await fetchFutureC, isNull);
      expect(storeA.peekCachedHash('100200300'), hashNew);
      expect(
        await File(p.join(tempDir.path, '100200300_22222222.jpg')).exists(),
        isTrue,
      );
      expect(
        await File(p.join(tempDir.path, '100200300_11111111.jpg')).exists(),
        isFalse,
      );

      // Case D: In-flight auto wallpaper sync crosses clearAll(clearDisk: true)
      final completerD = Completer<VibeCoverUploadResult>();
      api.onUpload = ({
        required baseUri,
        required accessToken,
        required deviceId,
        required bytes,
        required contentType,
        required source,
      }) =>
          completerD.future;

      final storeD = createStore(
        macReader: ({String? lastUploadedHash}) async => VibeMacWallpaperPayload(
          bytes: jpgOld,
          coverHash: hashOld,
          width: 960,
          height: 540,
        ),
      );
      addTearDown(storeD.dispose);

      final autoSyncFuture = storeD.syncLocalMacWallpaperCover();
      await Future<void>.delayed(Duration.zero);
      await storeD.clearAll(clearDisk: true);
      completerD.complete(
        const VibeCoverUploadResult(
          ok: true,
          status: 'ok',
          coverHash: hashOld,
          coverSource: 'auto',
          updatedAt: 1767226200,
          statusCode: 200,
        ),
      );
      expect(await autoSyncFuture, VibeCoverAutoSyncOutcome.failed);
      expect(storeD.lastAutoUploadedHash, '');
      expect(storeD.peekCachedBytes('111222333'), isNull);
      expect(await tempDir.list().toList(), isEmpty);
    });

    test('Round-2 P1 regression: cold-start and remote-DELETE recovery auto-sync survive concurrent empty coverHash observations', () async {
      final wallJpg = _makeValidJpeg(r: 90, g: 130, b: 170);
      const wallHash = 'aabbccdd11223344aabbccdd11223344';

      // Case 1: Cold-start syncLocalMacWallpaperCover overlaps with concurrent
      // syncFromDevices([localId, coverHash: '']) during both reader() and uploadCover()
      final readerCompleter = Completer<VibeMacWallpaperPayload?>();
      final uploadCompleter = Completer<VibeCoverUploadResult>();
      api.onUpload = ({
        required baseUri,
        required accessToken,
        required deviceId,
        required bytes,
        required contentType,
        required source,
      }) =>
          uploadCompleter.future;

      final coldStore = createStore(
        macReader: ({String? lastUploadedHash}) => readerCompleter.future,
      );
      addTearDown(coldStore.dispose);

      final coldSyncFuture = coldStore.syncLocalMacWallpaperCover();
      await Future<void>.delayed(Duration.zero);

      // Concurrent first poll with coverHash: '' while reader() is in flight
      await coldStore.syncFromDevices(const [
        VibeDeviceItem(id: '111222333', coverHash: '', coverSource: ''),
      ]);
      readerCompleter.complete(
        VibeMacWallpaperPayload(
          bytes: wallJpg,
          coverHash: wallHash,
          width: 960,
          height: 540,
        ),
      );
      await Future<void>.delayed(Duration.zero);

      // Second concurrent empty observation while uploadCover() is in flight
      await coldStore.ensureCover(deviceId: '111222333', coverHash: '');
      uploadCompleter.complete(
        const VibeCoverUploadResult(
          ok: true,
          status: 'ok',
          coverHash: wallHash,
          coverSource: 'auto',
          updatedAt: 1767226300,
          statusCode: 200,
        ),
      );

      expect(await coldSyncFuture, VibeCoverAutoSyncOutcome.uploaded);
      expect(coldStore.lastAutoUploadedHash, wallHash);
      expect(
        coldStore.peekCachedBytes('111222333', expectedCoverHash: wallHash),
        equals(wallJpg),
      );
      expect(
        await File(p.join(tempDir.path, '111222333_aabbccdd.jpg')).exists(),
        isTrue,
      );

      // Case 2: Remote DELETE triggers recovery upload when periodic sync is active;
      // overlapping empty coverHash poll MUST NOT abort the recovery upload.
      final recoveryUploadCompleter = Completer<VibeCoverUploadResult>();
      var uploadRound = 0;
      api.onUpload = ({
        required baseUri,
        required accessToken,
        required deviceId,
        required bytes,
        required contentType,
        required source,
      }) {
        uploadRound++;
        if (uploadRound == 1) {
          return Future.value(
            const VibeCoverUploadResult(
              ok: true,
              status: 'skipped_custom_preserved',
              coverHash: 'eeeeffff00001111eeeeffff00001111',
              coverSource: 'custom',
              statusCode: 200,
            ),
          );
        }
        return recoveryUploadCompleter.future;
      };

      final recoveryStore = createStore(
        macReader: ({String? lastUploadedHash}) async {
          if (lastUploadedHash == wallHash) {
            return const VibeMacWallpaperPayload(
              coverHash: wallHash,
              unchanged: true,
            );
          }
          return VibeMacWallpaperPayload(
            bytes: wallJpg,
            coverHash: wallHash,
            width: 960,
            height: 540,
          );
        },
      );
      addTearDown(recoveryStore.dispose);

      // Start periodic auto-sync -> first upload hits skipped_custom_preserved
      recoveryStore.startAutoWallpaperSync(interval: const Duration(hours: 1));
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(uploadRound, 1);
      expect(recoveryStore.lastAutoUploadedHash, wallHash);

      // Remote DELETE observed -> clears dedup hash and automatically triggers recovery upload #2
      await recoveryStore.syncFromDevices(const [
        VibeDeviceItem(id: '111222333', coverHash: '', coverSource: ''),
      ]);
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(uploadRound, 2);

      // Overlapping empty coverHash poll while recovery upload #2 is still in flight
      await recoveryStore.syncFromDevices(const [
        VibeDeviceItem(id: '111222333', coverHash: '', coverSource: ''),
      ]);

      recoveryUploadCompleter.complete(
        const VibeCoverUploadResult(
          ok: true,
          status: 'ok',
          coverHash: wallHash,
          coverSource: 'auto',
          updatedAt: 1767226400,
          statusCode: 200,
        ),
      );
      await Future<void>.delayed(const Duration(milliseconds: 20));

      expect(recoveryStore.lastAutoUploadedHash, wallHash);
      expect(
        recoveryStore.peekCachedBytes('111222333', expectedCoverHash: wallHash),
        equals(wallJpg),
      );
    });

    test('startup fast retry uploads immediately after delayed auth/serverId instead of waiting 5 minutes', () async {
      final wallJpg = _makeValidJpeg(r: 60, g: 160, b: 120);
      const wallHash = '0123456789abcdef0123456789abcdef';
      var loggedInNow = false;
      var localIdNow = '';
      var uploadCount = 0;

      api.onUpload = ({
        required baseUri,
        required accessToken,
        required deviceId,
        required bytes,
        required contentType,
        required source,
      }) async {
        uploadCount++;
        return const VibeCoverUploadResult(
          ok: true,
          status: 'ok',
          coverHash: wallHash,
          coverSource: 'auto',
          updatedAt: 1767226500,
          statusCode: 200,
        );
      };

      final store = VibeDeviceCoverStore(
        apiClient: api,
        coverDirectoryProvider: () async => tempDir,
        resolveBaseUrl: () async => 'https://vr.example.com:9443',
        resolveAccessToken: () => loggedInNow ? 'tok-startup' : '',
        getIsLoggedIn: () => loggedInNow,
        resolveLocalDeviceId: () async => localIdNow,
        autoSyncRetryDelays: const <Duration>[
          Duration(milliseconds: 25),
          Duration(milliseconds: 50),
          Duration(milliseconds: 100),
        ],
        macWallpaperReader: ({String? lastUploadedHash}) async =>
            VibeMacWallpaperPayload(
          bytes: wallJpg,
          coverHash: wallHash,
          width: 960,
          height: 540,
        ),
      );
      addTearDown(store.dispose);

      // t=0: Auth & serverId are still initializing -> initial attempt skips
      store.startAutoWallpaperSync(interval: const Duration(hours: 1));
      await Future<void>.delayed(const Duration(milliseconds: 10));
      expect(uploadCount, 0);

      // Auth & serverId become ready before first fast retry fires
      loggedInNow = true;
      localIdNow = '111222333';
      await Future<void>.delayed(const Duration(milliseconds: 60));

      expect(uploadCount, 1);
      expect(store.lastAutoUploadedHash, wallHash);
      expect(
        store.peekCachedBytes('111222333', expectedCoverHash: wallHash),
        equals(wallJpg),
      );

      // Further retry slots must not re-fire once upload succeeded
      await Future<void>.delayed(const Duration(milliseconds: 120));
      expect(uploadCount, 1);

      // stopAutoWallpaperSync / dispose cleanly cancels pending fast retries
      store.stopAutoWallpaperSync();
    });
  });

  group('VibeDeviceCoverView & VibeDefaultDeviceCover widgets', () {
    testWidgets('renders L3 default cover without BackdropFilter and updates when bytes arrive', (
      tester,
    ) async {
      final jpgBytes = _makeValidJpeg(width: 32, height: 18);
      const hash1 = 'abcd1234abcd1234abcd1234abcd1234';
      final api = _FakeCoverApiClient()
        ..onFetch = ({
          required baseUri,
          required accessToken,
          required deviceId,
          ifNoneMatch,
        }) async =>
            VibeCoverFetchResponse(
              statusCode: 200,
              bytes: jpgBytes,
              contentType: 'image/jpeg',
              etag: hash1,
            );

      final store = VibeDeviceCoverStore(
        apiClient: api,
        coverDirectoryProvider: () async => null,
        resolveBaseUrl: () async => 'https://example.invalid',
        resolveAccessToken: () => 'tok',
        getIsLoggedIn: () => true,
      );
      addTearDown(store.dispose);

      // 1) Empty coverHash renders L3 VibeDefaultDeviceCover with zero BackdropFilter
      await tester.pumpWidget(
        MaterialApp(
          home: SizedBox(
            width: 320,
            height: 180,
            child: VibeDeviceCoverView(
              store: store,
              deviceId: '777888999',
              coverHash: '',
              isDark: true,
            ),
          ),
        ),
      );
      await tester.pump();
      expect(find.byType(VibeDefaultDeviceCover), findsOneWidget);
      expect(find.byType(BackdropFilter), findsNothing);

      // 2) Valid coverHash triggers fetch and renders Image with offline dim veil
      await tester.pumpWidget(
        MaterialApp(
          home: SizedBox(
            width: 320,
            height: 180,
            child: VibeDeviceCoverView(
              store: store,
              deviceId: '777888999',
              coverHash: hash1,
              isDark: false,
              offline: true,
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.pump();
      expect(find.byType(Image), findsOneWidget);
      expect(find.byType(BackdropFilter), findsNothing);
    });

    test('readCachedCoverBytesFromDisk loads latest cached cover for subwindows',
        () async {
      final dir = await Directory.systemTemp.createTemp('vibe_cover_disk_test_');
      addTearDown(() async {
        if (await dir.exists()) {
          await dir.delete(recursive: true);
        }
      });
      final jpg = _makeValidJpeg();
      final f1 = File(p.join(dir.path, '555666777_aaaaaaaa.jpg'));
      await f1.writeAsBytes(jpg, flush: true);

      final loaded = await VibeDeviceCoverStore.readCachedCoverBytesFromDisk(
        '555 666 777',
        coverDirectoryProvider: () async => dir,
      );
      expect(loaded, isNotNull);
      expect(loaded, equals(jpg));

      final missing = await VibeDeviceCoverStore.readCachedCoverBytesFromDisk(
        '999000111',
        coverDirectoryProvider: () async => dir,
      );
      expect(missing, isNull);
    });

    testWidgets(
      'PG-3 R3 regression: VibeDeviceCoverView applies 45% offline dim veil even on L3 fallback with empty coverHash',
      (tester) async {
        final store = VibeDeviceCoverStore(
          apiClient: _FakeCoverApiClient(),
          coverDirectoryProvider: () async => null,
          resolveBaseUrl: () async => '',
          resolveAccessToken: () => '',
          getIsLoggedIn: () => false,
          resolveLocalDeviceId: () async => '111222333',
        );
        addTearDown(store.dispose);

        await tester.pumpWidget(
          MaterialApp(
            home: SizedBox(
              width: 320,
              height: 200,
              child: VibeDeviceCoverView(
                store: store,
                deviceId: '999888777',
                coverHash: '',
                offline: true,
                isDark: false,
              ),
            ),
          ),
        );
        await tester.pump();
        expect(find.byType(VibeDefaultDeviceCover), findsOneWidget);
        expect(
          find.byKey(VibeDeviceCoverView.offlineDimVeilKey),
          findsOneWidget,
        );

        await tester.pumpWidget(
          MaterialApp(
            home: SizedBox(
              width: 320,
              height: 200,
              child: VibeDeviceCoverView(
                store: store,
                deviceId: '999888777',
                coverHash: '',
                offline: false,
                isDark: false,
              ),
            ),
          ),
        );
        await tester.pump();
        expect(find.byType(VibeDefaultDeviceCover), findsOneWidget);
        expect(
          find.byKey(VibeDeviceCoverView.offlineDimVeilKey),
          findsNothing,
        );
      },
    );
  });
}
