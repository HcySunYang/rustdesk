import 'dart:io' show Platform;
import 'dart:typed_data';

import 'package:flutter_custom_cursor/cursor_manager.dart'
    as custom_cursor_manager;
import 'package:flutter_custom_cursor/flutter_custom_cursor.dart';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'package:flutter_hbb/common.dart' show isLinux;
import 'package:flutter_hbb/models/model.dart';
import 'package:image/image.dart' as img;

const List<int> _kPngSignature = [137, 80, 78, 71, 13, 10, 26, 10];

final Uint32List _kCrc32Table = _buildCrc32Table();

Uint32List _buildCrc32Table() {
  final table = Uint32List(256);
  for (var n = 0; n < 256; n++) {
    var c = n;
    for (var k = 0; k < 8; k++) {
      if ((c & 1) != 0) {
        c = 0xEDB88320 ^ (c >>> 1);
      } else {
        c = c >>> 1;
      }
    }
    table[n] = c;
  }
  return table;
}

int _crc32(List<int> bytes, int start, int length) {
  var crc = 0xFFFFFFFF;
  final end = start + length;
  for (var i = start; i < end; i++) {
    crc = _kCrc32Table[(crc ^ bytes[i]) & 0xFF] ^ (crc >>> 8);
  }
  return (crc ^ 0xFFFFFFFF) & 0xFFFFFFFF;
}

/// Injects an RFC 2083 `pHYs` chunk right after `IHDR` so macOS `NSImage`
/// decodes the cursor PNG at logical size `pixelWidth / pixelScale` (Retina).
///
/// Returns [pngBytes] untouched when `pixelScale <= 1.01` or input is not a
/// valid PNG. Any existing `pHYs` chunk is replaced cleanly.
Uint8List injectPngPhysChunk(Uint8List pngBytes, double pixelScale) {
  if (!pixelScale.isFinite || pixelScale <= 1.01) {
    return pngBytes;
  }
  if (pngBytes.length < 33) {
    return pngBytes;
  }
  for (var i = 0; i < _kPngSignature.length; i++) {
    if (pngBytes[i] != _kPngSignature[i]) {
      return pngBytes;
    }
  }

  final ppu = (72.0 * pixelScale / 0.0254).round();
  final physChunk = Uint8List(21);
  final physData = ByteData.view(physChunk.buffer);
  physData.setUint32(0, 9, Endian.big);
  // Chunk type: "pHYs"
  physChunk[4] = 0x70;
  physChunk[5] = 0x48;
  physChunk[6] = 0x59;
  physChunk[7] = 0x73;
  physData.setUint32(8, ppu, Endian.big);
  physData.setUint32(12, ppu, Endian.big);
  physChunk[16] = 1; // unit = meter
  final crc = _crc32(physChunk, 4, 13);
  physData.setUint32(17, crc, Endian.big);

  final out = BytesBuilder(copy: false);
  out.add(Uint8List.sublistView(pngBytes, 0, 8));

  final view = ByteData.sublistView(pngBytes);
  var offset = 8;
  var inserted = false;
  while (offset + 12 <= pngBytes.length) {
    final chunkLen = view.getUint32(offset, Endian.big);
    final chunkTotal = 12 + chunkLen;
    if (offset + chunkTotal > pngBytes.length) {
      return pngBytes;
    }
    final t0 = pngBytes[offset + 4];
    final t1 = pngBytes[offset + 5];
    final t2 = pngBytes[offset + 6];
    final t3 = pngBytes[offset + 7];
    final isIhdr = t0 == 0x49 && t1 == 0x48 && t2 == 0x44 && t3 == 0x52;
    final isPhys = t0 == 0x70 && t1 == 0x48 && t2 == 0x59 && t3 == 0x73;

    if (!isPhys) {
      out.add(Uint8List.sublistView(pngBytes, offset, offset + chunkTotal));
    }
    if (isIhdr && !inserted) {
      out.add(physChunk);
      inserted = true;
    }
    offset += chunkTotal;
  }

  if (!inserted || offset != pngBytes.length) {
    return pngBytes;
  }
  return out.takeBytes();
}

deleteCustomCursor(String key) =>
    custom_cursor_manager.CursorManager.instance.deleteCursor(key);
resetSystemCursor() {}

MouseCursor buildCursorOfCache(
  CursorModel cursor,
  double scale,
  CursorData? cache, {
  double backingScale = 1.0,
}) {
  if (cache == null) {
    return _shownCursor(cursor);
  } else {
    final useRetinaBacking = Platform.isMacOS && backingScale > 1.01;
    final effectiveBacking = useRetinaBacking ? backingScale : 1.0;
    final key = cursor.nativeKey(cache, scale, backingScale: effectiveBacking);
    if (!cursor.cachedKeys.contains(key)) {
      // data should be checked here, because it may be changed after `updateGetKey()`
      final data = cache.data;
      if (data == null) {
        cursor.restorePixels(cache.id);
        return _shownCursor(cursor);
      }
      // Square canvases avoid clipping or stray edge pixels on Linux.
      final width = isLinux && cache.rasterWidth < cache.rasterHeight
          ? cache.rasterHeight
          : cache.rasterWidth;
      final height = isLinux ? width : cache.rasterHeight;
      var buffer = width == cache.rasterWidth && height == cache.rasterHeight
          ? data
          : _padCursor(data, width);
      if (useRetinaBacking) {
        buffer = injectPngPhysChunk(buffer, backingScale);
      }
      final hotX = useRetinaBacking ? cache.hotx / backingScale : cache.hotx;
      final hotY = useRetinaBacking ? cache.hoty / backingScale : cache.hoty;
      debugPrint(
          "Register custom cursor with key $key ($hotX,$hotY)");
      // [Safety]
      // It's ok to call async registerCursor in current synchronous context,
      // because activating the cursor is also an async call and will always
      // be executed after this.
      custom_cursor_manager.CursorManager.instance
          .registerCursor(custom_cursor_manager.CursorData()
            ..name = key
            ..buffer = buffer
            ..width = width
            ..height = height
            ..hotX = hotX
            ..hotY = hotY);
      cursor.addKey(key);
      cursor.registered(cache, key);
    }
    cursor.shown(cache, key);
    return FlutterCustomMemoryImageCursor(key: key);
  }
}

// The last shape's cursor stays while the one in use is made, rather than the system one.
MouseCursor _shownCursor(CursorModel cursor) {
  final key = cursor.shownKey;
  return key == null
      ? MouseCursor.defer
      : FlutterCustomMemoryImageCursor(key: key);
}

Uint8List _padCursor(Uint8List data, int size) {
  final bitmap = img.decodePng(data);
  if (bitmap == null) {
    throw const FormatException('Invalid native cursor PNG');
  }
  final padded = img.copyExpandCanvas(bitmap,
      newWidth: size,
      newHeight: size,
      position: img.ExpandCanvasPosition.topLeft,
      toImage: img.Image(width: size, height: size, numChannels: 4));
  return Uint8List.fromList(img.encodePng(padded));
}
