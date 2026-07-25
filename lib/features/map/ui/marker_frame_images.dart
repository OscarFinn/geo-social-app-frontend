/// Generates and names the static images a native cluster marker's frame is
/// built from: two recolourable SDF frames (photo, text) and their
/// loading-state skeleton counterparts. Nothing here touches a MapLibre
/// controller — registering the result via `addImage` is the caller's job —
/// and nothing here is wired to a symbol layer; producing bytes a later lot
/// can reference by name is the whole of it.
library;

import 'dart:async';
import 'dart:typed_data';
import 'dart:ui' as ui;

import '../cluster_preview_images_provider.dart'
    show kDefaultPhotoPreviewSize, kDefaultTextPreviewSize;
import 'rounded_rect_sdf.dart';

// ── Registration names ──────────────────────────────────────────────────────

/// `addImage` name for the recolourable photo-form frame.
const kMarkerFramePhotoImage = 'marker-frame-photo';

/// `addImage` name for the recolourable text-form frame.
const kMarkerFrameTextImage = 'marker-frame-text';

/// `addImage` name for the photo form's loading-state frame.
const kMarkerFramePhotoSkeletonImage = 'marker-frame-photo-skeleton';

/// `addImage` name for the text form's loading-state frame.
const kMarkerFrameTextSkeletonImage = 'marker-frame-text-skeleton';

// ── Tunables ─────────────────────────────────────────────────────────────

/// Corner radius shared by every marker frame form and its skeleton. Tunable.
const kMarkerFrameCornerRadiusPx = 16.0;

/// Photo skeleton panel gradient — top and bottom stops. Tunable.
const kSkeletonGradientTopColor = ui.Color(0xFFE6E6E6);
const kSkeletonGradientBottomColor = ui.Color(0xFFCCCCCC);

/// Text skeleton's line-placeholder bar fill. Tunable.
const kSkeletonBarColor = ui.Color(0xFFCCCCCC);

/// Skeleton avatar placeholder fill — distinct from the bar/gradient greys so
/// the real avatar's arrival over it (a later lot) is visibly a hand-off, not
/// a colour-matched blend. Tunable.
const kSkeletonAvatarColor = ui.Color(0xFFB8B8B8);

/// Skeleton avatar placeholder diameter. Tunable, independent of the real
/// avatar's own geometry (`cluster_preview_image.dart`'s `avatarDiameterPx`)
/// — the two aren't wired together yet.
const kSkeletonAvatarDiameterPx = 28.0;

/// Skeleton avatar placeholder's inset from the frame's bottom-left corner.
/// Unlike the composed marker this replaces, the placeholder sits fully
/// inside the frame's own canvas rather than spilling past it — the spill
/// only matters once a separate avatar layer is positioned against this
/// frame, which is a later lot. Tunable.
const kSkeletonAvatarInsetPx = 4.0;

/// Text skeleton bar geometry — top/right inset, height, and the gap between
/// stacked bars. Tunable.
const kSkeletonBarPaddingPx = 8.0;
const kSkeletonBarHeightPx = 8.0;
const kSkeletonBarGapPx = 6.0;

/// Width of each stacked bar as a fraction of the space available to it, one
/// entry per line — a shorter final bar reads as a ragged last line rather
/// than a block of solid colour. Tunable.
const kSkeletonBarWidthFractions = [1.0, 0.6];

/// Left inset for the text skeleton's bars, clearing the avatar placeholder's
/// own column at its current geometry ([kSkeletonAvatarDiameterPx] +
/// [kSkeletonAvatarInsetPx]) plus a small gap — retuning the avatar's size or
/// inset without revisiting this can reintroduce overlap. Tunable.
const kSkeletonBarLeftPx = 40.0;

// ── Pure geometry ────────────────────────────────────────────────────────

/// Rects for one skeleton text-line bar per entry in [widthFractions], inside
/// a frame of [size]: stacked top to bottom from [topPx] with [barGapPx]
/// between them, indented [leftPx] from the left edge (clearing the skeleton
/// avatar's own column) and [rightPx] from the right.
List<ui.Rect> computeSkeletonBarRects({
  required ui.Size size,
  required double leftPx,
  double topPx = kSkeletonBarPaddingPx,
  double rightPx = kSkeletonBarPaddingPx,
  double barHeightPx = kSkeletonBarHeightPx,
  double barGapPx = kSkeletonBarGapPx,
  List<double> widthFractions = kSkeletonBarWidthFractions,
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
  double scale = 1.0,
  double cornerRadius = kMarkerFrameCornerRadiusPx,
  double spreadPx = kDefaultSdfSpreadPx,
}) async {
  final width = (size.width * scale).ceil();
  final height = (size.height * scale).ceil();
  final pixelSize = ui.Size(width.toDouble(), height.toDouble());
  final scaledRadius = cornerRadius * scale;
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
  double scale = 1.0,
  double cornerRadius = kMarkerFrameCornerRadiusPx,
  ui.Color gradientTopColor = kSkeletonGradientTopColor,
  ui.Color gradientBottomColor = kSkeletonGradientBottomColor,
  double avatarDiameterPx = kSkeletonAvatarDiameterPx,
  double avatarInsetPx = kSkeletonAvatarInsetPx,
  ui.Color avatarColor = kSkeletonAvatarColor,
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
    ui.Radius.circular(cornerRadius),
  );
  canvas.drawRRect(
    rrect,
    ui.Paint()
      ..shader = ui.Gradient.linear(
        const ui.Offset(0, 0),
        ui.Offset(0, size.height),
        [gradientTopColor, gradientBottomColor],
      ),
  );
  _drawSkeletonAvatar(
    canvas,
    size,
    diameterPx: avatarDiameterPx,
    insetPx: avatarInsetPx,
    color: avatarColor,
  );

  final picture = recorder.endRecording();
  final image = await picture.toImage(width, height);
  return _encodePng(image);
}

/// Composes the text form's loading-state frame: the same white rounded-rect
/// frame carrying grey bars standing in for text lines, plus the skeleton
/// avatar placeholder. Registered normally (not SDF — it mixes white and
/// grey, more than one channel can carry).
Future<Uint8List> composeTextSkeletonImage({
  required ui.Size size,
  double scale = 1.0,
  double cornerRadius = kMarkerFrameCornerRadiusPx,
  ui.Color frameColor = const ui.Color(0xFFFFFFFF),
  ui.Color barColor = kSkeletonBarColor,
  double barLeftPx = kSkeletonBarLeftPx,
  double avatarDiameterPx = kSkeletonAvatarDiameterPx,
  double avatarInsetPx = kSkeletonAvatarInsetPx,
  ui.Color avatarColor = kSkeletonAvatarColor,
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
    ui.Radius.circular(cornerRadius),
  );
  canvas.drawRRect(rrect, ui.Paint()..color = frameColor);

  for (final bar in computeSkeletonBarRects(size: size, leftPx: barLeftPx)) {
    canvas.drawRRect(
      ui.RRect.fromRectAndRadius(bar, ui.Radius.circular(bar.height / 2)),
      ui.Paint()..color = barColor,
    );
  }
  _drawSkeletonAvatar(
    canvas,
    size,
    diameterPx: avatarDiameterPx,
    insetPx: avatarInsetPx,
    color: avatarColor,
  );

  final picture = recorder.endRecording();
  final image = await picture.toImage(width, height);
  return _encodePng(image);
}

void _drawSkeletonAvatar(
  ui.Canvas canvas,
  ui.Size size, {
  required double diameterPx,
  required double insetPx,
  required ui.Color color,
}) {
  final radius = diameterPx / 2;
  final center = ui.Offset(insetPx + radius, size.height - insetPx - radius);
  canvas.drawCircle(center, radius, ui.Paint()..color = color);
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

/// Composes all four marker frame images at [photoSize]/[textSize] and
/// [scale]. The only entry point a caller registering images at style load
/// needs.
Future<MarkerFrameImageSet> composeMarkerFrameImages({
  ui.Size photoSize = kDefaultPhotoPreviewSize,
  ui.Size textSize = kDefaultTextPreviewSize,
  double scale = 1.0,
}) async {
  final results = await Future.wait([
    composeMarkerFrameSdfImage(size: photoSize, scale: scale),
    composeMarkerFrameSdfImage(size: textSize, scale: scale),
    composePhotoSkeletonImage(size: photoSize, scale: scale),
    composeTextSkeletonImage(size: textSize, scale: scale),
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
