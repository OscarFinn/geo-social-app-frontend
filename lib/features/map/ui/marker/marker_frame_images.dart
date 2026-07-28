/// Generates the static images a native cluster marker's frame is built
/// from: two recolourable SDF frames (photo, text) and their loading-state
/// skeleton counterparts. Nothing here touches a MapLibre controller —
/// registering the result via `addImage` is the caller's job. The
/// registration names themselves live in `core/engines/map_render/map_sources.dart`
/// (re-exported below) since feature builders in that engine package need to
/// reference them too.
///
/// Every dimension and colour comes from a [MarkerStyle]; nothing here holds
/// a tunable of its own.
library;

import 'dart:async';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:geo_social/core/engines/map_render/map_sources.dart'
    show
        kMarkerFramePhotoImage,
        kMarkerFrameTextImage,
        kMarkerFramePhotoSkeletonImage,
        kMarkerFrameTextSkeletonImage;
export 'package:geo_social/core/engines/map_render/map_sources.dart'
    show
        kMarkerFramePhotoImage,
        kMarkerFrameTextImage,
        kMarkerFramePhotoSkeletonImage,
        kMarkerFrameTextSkeletonImage;

import 'marker_style.dart';
import 'rounded_rect_sdf.dart';

// ── Pure geometry ────────────────────────────────────────────────────────

/// Rects for one skeleton text-line bar per entry in [widthFractions], inside
/// a frame of [size]: stacked top to bottom from [topPx] with [barGapPx]
/// between them, indented [leftPx] from the left edge and [rightPx] from the
/// right.
///
/// Every dimension is an explicit parameter rather than read off a style, so
/// a test can pin the values its assertion rests on and derive its probe
/// points from the result instead of hardcoding coordinates.
List<ui.Rect> computeSkeletonBarRects({
  required ui.Size size,
  required double leftPx,
  required double topPx,
  required double rightPx,
  required double barHeightPx,
  required double barGapPx,
  required List<double> widthFractions,
}) {
  final maxWidth = size.width - leftPx - rightPx;
  return [
    for (var i = 0; i < widthFractions.length; i++)
      ui.Rect.fromLTWH(
        leftPx,
        topPx + i * (barHeightPx + barGapPx),
        maxWidth * widthFractions[i],
        barHeightPx,
      ),
  ];
}

/// [style]'s skeleton bars for a frame of [size] — the arrangement the text
/// skeleton actually draws, so a caller checking placement doesn't restate
/// which style fields feed it.
List<ui.Rect> skeletonBarRectsFor(MarkerStyle style, ui.Size size) =>
    computeSkeletonBarRects(
      size: size,
      leftPx: style.skeletonBarLeftPx,
      topPx: style.skeletonBarPaddingPx,
      rightPx: style.skeletonBarPaddingPx,
      barHeightPx: style.skeletonBarHeightPx,
      barGapPx: style.skeletonBarGapPx,
      widthFractions: style.skeletonBarWidthFractions,
    );

/// The text form's frame shape at [size] — shared by every composer that
/// paints a plain (non-SDF) fill of it, so a corner-radius retune moves them
/// identically.
ui.RRect textFrameRRect(ui.Size size, MarkerStyle style) =>
    ui.RRect.fromRectAndRadius(
      ui.Rect.fromLTWH(0, 0, size.width, size.height),
      ui.Radius.circular(style.cornerRadiusPx),
    );

// ── Composition ──────────────────────────────────────────────────────────

/// Composes a recolourable rounded-rect frame as an SDF-encoded PNG: white
/// RGB throughout (a plain SDF image carries no colour of its own — only its
/// alpha channel is read, and colour comes from `icon-color` at render time)
/// with alpha holding [roundedRectSignedDistance] run through
/// [encodeSdfAlpha] at every pixel.
///
/// [scale] multiplies the output's pixel dimensions, matching
/// `composeClusterPreviewImage`'s own convention — `addImage` carries no
/// pixel-ratio metadata, so composing at the device pixel ratio keeps the
/// registered image crisp on high-density displays.
Future<Uint8List> composeMarkerFrameSdfImage({
  required ui.Size size,
  MarkerStyle style = kMarkerStyle,
  double scale = 1.0,
  double spreadPx = kDefaultSdfSpreadPx,
}) async {
  final width = (size.width * scale).ceil();
  final height = (size.height * scale).ceil();
  final pixelSize = ui.Size(width.toDouble(), height.toDouble());
  final scaledRadius = style.cornerRadiusPx * scale;
  final scaledSpread = spreadPx * scale;

  final pixels = Uint8List(width * height * 4);
  for (var y = 0; y < height; y++) {
    for (var x = 0; x < width; x++) {
      final distance = roundedRectSignedDistance(
        ui.Offset(x + 0.5, y + 0.5),
        pixelSize,
        scaledRadius,
      );
      final alpha = encodeSdfAlpha(distance, spreadPx: scaledSpread);
      final offset = (y * width + x) * 4;
      pixels[offset] = 255;
      pixels[offset + 1] = 255;
      pixels[offset + 2] = 255;
      pixels[offset + 3] = alpha;
    }
  }
  return _encodePng(await _decodeRgba(pixels, width, height));
}

/// Composes the photo form's loading-state frame: a grey gradient panel
/// carrying the skeleton avatar placeholder. Registered normally (not SDF —
/// the gradient needs more than one channel), so it never recolours.
Future<Uint8List> composePhotoSkeletonImage({
  required ui.Size size,
  MarkerStyle style = kMarkerStyle,
  double scale = 1.0,
}) async {
  final width = (size.width * scale).ceil();
  final height = (size.height * scale).ceil();
  final recorder = ui.PictureRecorder();
  final canvas = ui.Canvas(
    recorder,
    ui.Rect.fromLTWH(0, 0, width.toDouble(), height.toDouble()),
  )..scale(scale);

  final rrect = ui.RRect.fromRectAndRadius(
    ui.Rect.fromLTWH(0, 0, size.width, size.height),
    ui.Radius.circular(style.cornerRadiusPx),
  );
  canvas.drawRRect(
    rrect,
    ui.Paint()
      ..shader = ui.Gradient.linear(
        const ui.Offset(0, 0),
        ui.Offset(0, size.height),
        [style.skeletonGradientTopColor, style.skeletonGradientBottomColor],
      ),
  );
  _drawSkeletonAvatar(canvas, size, style);

  final picture = recorder.endRecording();
  final image = await picture.toImage(width, height);
  return _encodePng(image);
}

/// Composes the text form's loading-state frame: the same rounded-rect frame
/// carrying grey bars standing in for text lines, plus the skeleton avatar
/// placeholder. Registered normally (not SDF — it mixes the frame colour and
/// grey, more than one channel can carry).
Future<Uint8List> composeTextSkeletonImage({
  required ui.Size size,
  MarkerStyle style = kMarkerStyle,
  double scale = 1.0,
}) async {
  final width = (size.width * scale).ceil();
  final height = (size.height * scale).ceil();
  final recorder = ui.PictureRecorder();
  final canvas = ui.Canvas(
    recorder,
    ui.Rect.fromLTWH(0, 0, width.toDouble(), height.toDouble()),
  )..scale(scale);

  canvas.drawRRect(
    textFrameRRect(size, style),
    ui.Paint()..color = style.frameColor,
  );

  for (final bar in skeletonBarRectsFor(style, size)) {
    canvas.drawRRect(
      ui.RRect.fromRectAndRadius(bar, ui.Radius.circular(bar.height / 2)),
      ui.Paint()..color = style.skeletonBarColor,
    );
  }
  _drawSkeletonAvatar(canvas, size, style);

  final picture = recorder.endRecording();
  final image = await picture.toImage(width, height);
  return _encodePng(image);
}

void _drawSkeletonAvatar(ui.Canvas canvas, ui.Size size, MarkerStyle style) {
  final radius = style.skeletonAvatarDiameterPx / 2;
  final center = ui.Offset(
    style.skeletonAvatarInsetPx + radius,
    size.height - style.skeletonAvatarInsetPx - radius,
  );
  canvas.drawCircle(
    center,
    radius,
    ui.Paint()..color = style.skeletonAvatarColor,
  );
}

Future<ui.Image> _decodeRgba(Uint8List pixels, int width, int height) {
  final completer = Completer<ui.Image>();
  ui.decodeImageFromPixels(
    pixels,
    width,
    height,
    ui.PixelFormat.rgba8888,
    completer.complete,
  );
  return completer.future;
}

Future<Uint8List> _encodePng(ui.Image image) async {
  try {
    final byteData = await image.toByteData(format: ui.ImageByteFormat.png);
    return byteData!.buffer.asUint8List();
  } finally {
    image.dispose();
  }
}

// ── Bundling ─────────────────────────────────────────────────────────────

/// The four composed images this file produces, still unnamed and
/// unregistered — see [markerFrameImageList] for the registerable form.
typedef MarkerFrameImageSet = ({
  Uint8List photoFrame,
  Uint8List textFrame,
  Uint8List photoSkeleton,
  Uint8List textSkeleton,
});

/// One registerable marker-frame image: the [name] `addImage` registers it
/// under, its [bytes], and whether it should be registered as an SDF image
/// ([sdf]) — true for the two recolourable frames, false for the two
/// skeletons.
typedef MarkerFrameImage = ({String name, Uint8List bytes, bool sdf});

/// Composes all four marker frame images at [style]'s own frame sizes. The
/// only entry point a caller registering images at style load needs.
Future<MarkerFrameImageSet> composeMarkerFrameImages({
  MarkerStyle style = kMarkerStyle,
  double scale = 1.0,
}) async {
  final results = await Future.wait([
    composeMarkerFrameSdfImage(
      size: style.photoSize,
      style: style,
      scale: scale,
    ),
    composeMarkerFrameSdfImage(
      size: style.textSize,
      style: style,
      scale: scale,
    ),
    composePhotoSkeletonImage(
      size: style.photoSize,
      style: style,
      scale: scale,
    ),
    composeTextSkeletonImage(size: style.textSize, style: style, scale: scale),
  ]);
  return (
    photoFrame: results[0],
    textFrame: results[1],
    photoSkeleton: results[2],
    textSkeleton: results[3],
  );
}

/// [images] paired with each image's registration name and SDF flag — the
/// one place a caller needs both to drive a loop of `addImage` calls.
List<MarkerFrameImage> markerFrameImageList(MarkerFrameImageSet images) => [
  (name: kMarkerFramePhotoImage, bytes: images.photoFrame, sdf: true),
  (name: kMarkerFrameTextImage, bytes: images.textFrame, sdf: true),
  (
    name: kMarkerFramePhotoSkeletonImage,
    bytes: images.photoSkeleton,
    sdf: false,
  ),
  (name: kMarkerFrameTextSkeletonImage, bytes: images.textSkeleton, sdf: false),
];
