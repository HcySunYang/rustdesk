import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/widgets.dart';
import 'package:flutter_hbb/common/shared_state.dart';
import 'package:flutter_hbb/common/vibe_display_utils.dart';
import 'package:flutter_hbb/models/model.dart';
import 'package:provider/provider.dart';

/// Resolves the target minimum visual bounding-box size (`minBoxPt`, in logical
/// points) for the iOS / iPadOS remote cursor (`IOS-18` §3.7.1):
/// - External physical mouse/trackpad passthrough: locked to natural desktop
///   floor `18.0 pt`.
/// - iPad (`viewportShortestSide >= 600`): `small = 18`, `medium = 24`,
///   `large = 32`.
/// - iPhone (`viewportShortestSide < 600`): `small = 20`, `medium = 28`,
///   `large = 36`.
double resolveVibeIosCursorMinBoxPt({
  required VibeIosCursorSizePreset preset,
  required double viewportShortestSide,
  required bool isPeripheralPassthrough,
}) {
  if (isPeripheralPassthrough) {
    return 18.0;
  }
  final isTablet =
      viewportShortestSide.isFinite && viewportShortestSide >= 600.0;
  if (isTablet) {
    switch (preset) {
      case VibeIosCursorSizePreset.small:
        return 18.0;
      case VibeIosCursorSizePreset.medium:
        return 24.0;
      case VibeIosCursorSizePreset.large:
        return 32.0;
    }
  }
  switch (preset) {
    case VibeIosCursorSizePreset.small:
      return 20.0;
    case VibeIosCursorSizePreset.medium:
      return 28.0;
    case VibeIosCursorSizePreset.large:
      return 36.0;
  }
}

/// Pure, immutable output of [computeVibeIosCursorGeometry].
@immutable
class VibeIosCursorGeometry {
  const VibeIosCursorGeometry({
    required this.srcRect,
    required this.dstRect,
    required this.anchorX,
    required this.anchorY,
    required this.renderScale,
    required this.minBoxPt,
    required this.pixelScale,
    required this.logicalWidth,
    required this.logicalHeight,
    required this.hotxLogical,
    required this.hotyLogical,
  });

  final Rect srcRect;
  final Rect dstRect;
  final double anchorX;
  final double anchorY;
  final double renderScale;
  final double minBoxPt;
  final double pixelScale;
  final double logicalWidth;
  final double logicalHeight;
  final double hotxLogical;
  final double hotyLogical;

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is VibeIosCursorGeometry &&
        other.srcRect == srcRect &&
        other.dstRect == dstRect &&
        other.anchorX == anchorX &&
        other.anchorY == anchorY &&
        other.renderScale == renderScale &&
        other.minBoxPt == minBoxPt &&
        other.pixelScale == pixelScale &&
        other.logicalWidth == logicalWidth &&
        other.logicalHeight == logicalHeight &&
        other.hotxLogical == hotxLogical &&
        other.hotyLogical == hotyLogical;
  }

  @override
  int get hashCode => Object.hash(
        srcRect,
        dstRect,
        anchorX,
        anchorY,
        renderScale,
        minBoxPt,
        pixelScale,
        logicalWidth,
        logicalHeight,
        hotxLogical,
        hotyLogical,
      );
}

/// Computes zero-drift, sub-pixel remote cursor geometry for iOS / iPadOS
/// (`docs/viberemote/ios/remote-ux-v2-spec.md` §3.7.1).
///
/// Guarantees `0.00 pt` hotspot drift at every render magnification, peer
/// Retina `pixelScale`, and cursor shape (Arrow, I-Beam, Hand, Resize), while
/// clamping oversized custom cursors so they never bloat abnormally.
VibeIosCursorGeometry? computeVibeIosCursorGeometry({
  required double imageWidthPx,
  required double imageHeightPx,
  required double peerPixelScale,
  required double hotxRaw,
  required double hotyRaw,
  required double cursorX,
  required double cursorY,
  required double canvasX,
  required double canvasY,
  required double canvasScale,
  double adjustY = 0.0,
  required VibeIosCursorSizePreset preset,
  required double viewportShortestSide,
  required bool isPeripheralPassthrough,
}) {
  if (!imageWidthPx.isFinite ||
      !imageHeightPx.isFinite ||
      imageWidthPx <= 0.0 ||
      imageHeightPx <= 0.0 ||
      !canvasScale.isFinite ||
      canvasScale <= 0.0 ||
      !hotxRaw.isFinite ||
      !hotyRaw.isFinite ||
      !cursorX.isFinite ||
      !cursorY.isFinite ||
      !canvasX.isFinite ||
      !canvasY.isFinite ||
      !adjustY.isFinite) {
    return null;
  }

  final pixelScale =
      (peerPixelScale.isFinite && peerPixelScale > 1.01) ? peerPixelScale : 1.0;
  final logicalWidth = imageWidthPx / pixelScale;
  final logicalHeight = imageHeightPx / pixelScale;
  final hotxLogical = hotxRaw / pixelScale;
  final hotyLogical = hotyRaw / pixelScale;

  final maxDim = math.max(logicalWidth, logicalHeight);
  if (!maxDim.isFinite || maxDim <= 0.0) {
    return null;
  }

  final normDim = maxDim.clamp(16.0, 48.0).toDouble();
  final minBoxPt = resolveVibeIosCursorMinBoxPt(
    preset: preset,
    viewportShortestSide: viewportShortestSide,
    isPeripheralPassthrough: isPeripheralPassthrough,
  );
  final targetMinScale = minBoxPt / normDim;
  final maxRenderScale = math.max(minBoxPt * 1.6, 52.0) / maxDim;
  final effectiveMinScale = math.min(targetMinScale, maxRenderScale);
  final renderScale = math
      .max(canvasScale, effectiveMinScale)
      .clamp(effectiveMinScale, maxRenderScale)
      .toDouble();

  final anchorX = cursorX * canvasScale + canvasX;
  final anchorY = cursorY * canvasScale + canvasY + adjustY;
  final dstRect = Rect.fromLTWH(
    anchorX - hotxLogical * renderScale,
    anchorY - hotyLogical * renderScale,
    logicalWidth * renderScale,
    logicalHeight * renderScale,
  );
  final srcRect = Rect.fromLTWH(0.0, 0.0, imageWidthPx, imageHeightPx);

  return VibeIosCursorGeometry(
    srcRect: srcRect,
    dstRect: dstRect,
    anchorX: anchorX,
    anchorY: anchorY,
    renderScale: renderScale,
    minBoxPt: minBoxPt,
    pixelScale: pixelScale,
    logicalWidth: logicalWidth,
    logicalHeight: logicalHeight,
    hotxLogical: hotxLogical,
    hotyLogical: hotyLogical,
  );
}

/// High-precision sub-pixel cursor painter using `FilterQuality.high` and
/// anti-aliased `drawImageRect` so magnified 2× Retina macOS cursors stay crisp
/// with zero integer-truncation jitter.
class VibeIosCursorPainter extends CustomPainter {
  VibeIosCursorPainter({
    required this.image,
    required this.geometry,
  });

  final ui.Image image;
  final VibeIosCursorGeometry geometry;

  static final Paint _cursorPaint = Paint()
    ..filterQuality = FilterQuality.high
    ..isAntiAlias = true;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.drawImageRect(image, geometry.srcRect, geometry.dstRect, _cursorPaint);
  }

  @override
  bool shouldRepaint(covariant VibeIosCursorPainter oldDelegate) {
    return image != oldDelegate.image || geometry != oldDelegate.geometry;
  }
}

/// Independent iOS / iPadOS remote cursor overlay widget (`IOS-18` §3.7.1).
///
/// Replaces upstream `CursorPaint` inside `VibeIosRemotePage` without touching
/// legacy `remote_page.dart`. Applies uniformly in both `trackpad` and `direct`
/// modes and automatically converges to `18 pt` when external physical
/// mouse/trackpad passthrough is active. Zero `BackdropFilter`.
class VibeIosCursorPaint extends StatelessWidget {
  const VibeIosCursorPaint({
    super.key,
    required this.id,
    required this.sizePreset,
    this.isPeripheralPassthrough = false,
  });

  final String id;
  final VibeIosCursorSizePreset sizePreset;
  final bool isPeripheralPassthrough;

  static const Key customPaintKey = Key('vibe_ios_cursor_custom_paint');

  @override
  Widget build(BuildContext context) {
    final m = Provider.of<CursorModel>(context);
    final c = Provider.of<CanvasModel>(context);
    final ffiModel = Provider.of<FfiModel>(context);

    var image = m.image;
    var usingRemoteImage = image != null;
    double hotxRaw = m.hotx;
    double hotyRaw = m.hoty;

    if (image == null && preDefaultCursor.image != null) {
      image = preDefaultCursor.image;
      hotxRaw = preDefaultCursor.image!.width / 2.0;
      hotyRaw = preDefaultCursor.image!.height / 2.0;
    }

    var showRemoteCursor = false;
    try {
      showRemoteCursor = ShowRemoteCursorState.find(id).value;
    } catch (_) {
      showRemoteCursor = false;
    }

    if (preForbiddenCursor.image != null &&
        !ffiModel.viewOnly &&
        !ffiModel.keyboard &&
        !showRemoteCursor) {
      image = preForbiddenCursor.image;
      usingRemoteImage = false;
      hotxRaw = preForbiddenCursor.image!.width / 2.0;
      hotyRaw = preForbiddenCursor.image!.height / 2.0;
    }

    if (image == null) {
      return const Offstage();
    }

    final peerPixelScale =
        usingRemoteImage ? ffiModel.pi.cursorPixelScale : 1.0;
    final viewportShortestSide = MediaQuery.sizeOf(context).shortestSide;
    final geometry = computeVibeIosCursorGeometry(
      imageWidthPx: image.width.toDouble(),
      imageHeightPx: image.height.toDouble(),
      peerPixelScale: peerPixelScale,
      hotxRaw: hotxRaw,
      hotyRaw: hotyRaw,
      cursorX: m.x,
      cursorY: m.y,
      canvasX: c.x,
      canvasY: c.y,
      canvasScale: c.scale,
      adjustY: c.getAdjustY(),
      preset: sizePreset,
      viewportShortestSide: viewportShortestSide,
      isPeripheralPassthrough: isPeripheralPassthrough,
    );

    if (geometry == null) {
      return const Offstage();
    }

    return CustomPaint(
      key: customPaintKey,
      painter: VibeIosCursorPainter(
        image: image,
        geometry: geometry,
      ),
    );
  }
}
