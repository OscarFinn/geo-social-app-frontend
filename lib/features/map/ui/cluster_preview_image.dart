/// Composes a cluster marker preview — frame, content, avatar and riser —
/// into PNG bytes for registration as a MapLibre symbol image.
library;

import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:geo_social/core/observability/settle_profile.dart';

/// Which content fills a preview's frame: the seed post's photo, the
/// opening of its body text, or neither yet — a flat placeholder standing
/// in for whichever form the seed will render as once its bytes arrive.
enum ClusterPreviewVariant { photo, text, loading }

/// Structural placement for a preview bitmap — where every composition,
/// loading or loaded, draws its frame, avatar and riser. See
/// [computeClusterPreviewLayout].
typedef ClusterPreviewLayout = ({
  ui.Size canvasSize,
  ui.Rect frameRect,
  ui.Offset avatarCenter,
  double avatarRadius,
  ui.Rect riserRect,
});

/// Geometry for a preview of [size] (the frame's own dimensions — square for
/// the photo form, a wide rectangle for the text form), independent of
/// [ClusterPreviewVariant]: a loading composition and its loaded counterpart
/// at the same inputs share this layout exactly, only their content fill
/// differs.
///
/// The avatar sits at the frame's bottom-left corner, its centre pulled
/// [avatarOverlapFraction] of [avatarDiameterPx] outward along that corner
/// so it spills past both the left and bottom edges by the same amount; the
/// canvas is padded by that same amount on both the left and right, which
/// keeps the frame — and the riser descending from its bottom-centre — on
/// the canvas's horizontal centreline, where a MapLibre `iconAnchor: bottom`
/// symbol pins. [riserLengthPx] must be at least the avatar's vertical spill
/// (`avatarDiameterPx * avatarOverlapFraction`) or the avatar clips against
/// the canvas's bottom edge.
///
/// [bleedPx] widens the canvas padding past the avatar's geometric extent —
/// the avatar's left edge otherwise lands exactly on the canvas edge, so a
/// border stroke (drawn centred on that edge) clips to a flat side.
ClusterPreviewLayout computeClusterPreviewLayout({
  required ui.Size size,
  required double avatarDiameterPx,
  required double avatarOverlapFraction,
  required double riserLengthPx,
  required double riserWidthPx,
  double bleedPx = 0,
}) {
  final avatarRadius = avatarDiameterPx / 2;
  final overlapPx = avatarDiameterPx * avatarOverlapFraction;
  final inset = overlapPx + bleedPx;
  final frameRect = ui.Rect.fromLTWH(inset, 0, size.width, size.height);
  final canvasSize = ui.Size(
    size.width + 2 * inset,
    size.height + riserLengthPx,
  );
  final avatarCenter = ui.Offset(
    bleedPx + avatarRadius,
    frameRect.bottom - avatarRadius + overlapPx,
  );
  final riserRect = ui.Rect.fromCenter(
    center: ui.Offset(
      canvasSize.width / 2,
      frameRect.bottom + riserLengthPx / 2,
    ),
    width: riserWidthPx,
    height: riserLengthPx,
  );
  return (
    canvasSize: canvasSize,
    frameRect: frameRect,
    avatarCenter: avatarCenter,
    avatarRadius: avatarRadius,
    riserRect: riserRect,
  );
}

/// Composes one cluster preview bitmap as PNG bytes: a bordered [size] frame
/// filled per [variant] — a cover-cropped [imageBytes], an ellipsised
/// [textSnippet], or a flat placeholder for [ClusterPreviewVariant.loading]
/// — a circular avatar from [avatarBytes] spilling past the frame's
/// bottom-left corner, and a riser descending to the canvas's bottom-centre.
///
/// Geometry comes from [computeClusterPreviewLayout] and never depends on
/// [variant] or on whether [imageBytes]/[avatarBytes]/[textSnippet] are
/// present — only the frame's interior fill and the avatar circle's fill do
/// — so the frame never resizes or moves when content lands. Missing bytes
/// for a [ClusterPreviewVariant.photo]/[ClusterPreviewVariant.text] frame
/// degrade to the same flat fill a loading frame uses, rather than failing.
///
/// [scale] multiplies the output's pixel dimensions without touching the
/// logical geometry — every other dimension parameter stays in logical px.
/// MapLibre's `addImage` carries no pixel-ratio metadata, so registered
/// pixels render at device-pixel granularity; composing at the device pixel
/// ratio keeps a preview at its logical [size] on screen and crisp on
/// high-density displays.
Future<Uint8List> composeClusterPreviewImage({
  required ClusterPreviewVariant variant,
  required ui.Size size,
  double scale = 1.0,
  Uint8List? imageBytes,
  Uint8List? avatarBytes,
  String? textSnippet,
  double avatarDiameterPx = 28.0,
  double avatarOverlapFraction = 0.4,
  double riserLengthPx = 16.0,
  double riserWidthPx = 3.0,
  double borderWidthPx = 2.0,
  double avatarBorderWidthPx = 2.0,
  double textPaddingPx = 8.0,
  double textFontSizePx = 12.0,
  double textLineHeightMultiple = 1.2,
  int textMaxLines = 2,
  String? fontFamily,
  ui.Color frameBorderColor = const ui.Color(0xFFFFFFFF),
  ui.Color avatarBorderColor = const ui.Color(0xFFFFFFFF),
  ui.Color riserColor = const ui.Color(0xFFFFFFFF),
  ui.Color contentFillColor = const ui.Color(0xFFF2F2F2),
  ui.Color loadingFillColor = const ui.Color(0xFFD8D8D8),
  ui.Color textColor = const ui.Color(0xFF1A1A1A),
}) async {
  final layout = computeClusterPreviewLayout(
    size: size,
    avatarDiameterPx: avatarDiameterPx,
    avatarOverlapFraction: avatarOverlapFraction,
    riserLengthPx: riserLengthPx,
    riserWidthPx: riserWidthPx,
    bleedPx: avatarBorderWidthPx,
  );
  final width = (layout.canvasSize.width * scale).ceil();
  final height = (layout.canvasSize.height * scale).ceil();

  final recorder = ui.PictureRecorder();
  final canvas = ui.Canvas(
    recorder,
    ui.Rect.fromLTWH(0, 0, width.toDouble(), height.toDouble()),
  )..scale(scale);

  canvas.drawRect(layout.riserRect, ui.Paint()..color = riserColor);

  canvas.drawRect(
    layout.frameRect,
    ui.Paint()
      ..color = variant == ClusterPreviewVariant.loading
          ? loadingFillColor
          : contentFillColor,
  );

  ui.Image? contentImage;
  ui.Image? avatarImage;
  try {
    canvas.save();
    canvas.clipRect(layout.frameRect);
    if (variant == ClusterPreviewVariant.photo && imageBytes != null) {
      contentImage = await _decode(imageBytes);
      _drawCover(canvas, contentImage, layout.frameRect);
    } else if (variant == ClusterPreviewVariant.text && textSnippet != null) {
      _drawSnippet(
        canvas,
        textSnippet,
        layout.frameRect,
        paddingPx: textPaddingPx,
        fontSizePx: textFontSizePx,
        lineHeightMultiple: textLineHeightMultiple,
        maxLines: textMaxLines,
        fontFamily: fontFamily,
        color: textColor,
      );
    }
    canvas.restore();

    canvas.drawRect(
      layout.frameRect,
      ui.Paint()
        ..style = ui.PaintingStyle.stroke
        ..strokeWidth = borderWidthPx
        ..color = frameBorderColor,
    );

    final avatarCircle = ui.Rect.fromCircle(
      center: layout.avatarCenter,
      radius: layout.avatarRadius,
    );
    if (avatarBytes != null) {
      avatarImage = await _decode(avatarBytes);
      canvas.save();
      canvas.clipPath(ui.Path()..addOval(avatarCircle));
      _drawCover(canvas, avatarImage, avatarCircle);
      canvas.restore();
    } else {
      canvas.drawCircle(
        layout.avatarCenter,
        layout.avatarRadius,
        ui.Paint()..color = loadingFillColor,
      );
    }
    canvas.drawCircle(
      layout.avatarCenter,
      layout.avatarRadius,
      ui.Paint()
        ..style = ui.PaintingStyle.stroke
        ..strokeWidth = avatarBorderWidthPx
        ..color = avatarBorderColor,
    );

    final picture = recorder.endRecording();
    final image = await picture.toImage(width, height);
    try {
      if (!settleProfiler.enabled) {
        final byteData = await image.toByteData(format: ui.ImageByteFormat.png);
        return byteData!.buffer.asUint8List();
      }
      final stopwatch = Stopwatch()..start();
      final byteData = await image.toByteData(format: ui.ImageByteFormat.png);
      stopwatch.stop();
      settleProfiler.recordPngEncode(stopwatch.elapsedMicroseconds / 1000);
      return byteData!.buffer.asUint8List();
    } finally {
      image.dispose();
    }
  } finally {
    contentImage?.dispose();
    avatarImage?.dispose();
  }
}

Future<ui.Image> _decode(Uint8List bytes) async {
  final codec = await ui.instantiateImageCodec(bytes);
  final frame = await codec.getNextFrame();
  return frame.image;
}

/// Draws [image] into [dst], cropped to fill it edge to edge without
/// distortion — the wider axis is cropped, not letterboxed.
void _drawCover(ui.Canvas canvas, ui.Image image, ui.Rect dst) {
  final srcWidth = image.width.toDouble();
  final srcHeight = image.height.toDouble();
  final srcAspect = srcWidth / srcHeight;
  final dstAspect = dst.width / dst.height;
  final ui.Rect src;
  if (srcAspect > dstAspect) {
    final visibleWidth = srcHeight * dstAspect;
    src = ui.Rect.fromLTWH(
      (srcWidth - visibleWidth) / 2,
      0,
      visibleWidth,
      srcHeight,
    );
  } else {
    final visibleHeight = srcWidth / dstAspect;
    src = ui.Rect.fromLTWH(
      0,
      (srcHeight - visibleHeight) / 2,
      srcWidth,
      visibleHeight,
    );
  }
  canvas.drawImageRect(image, src, dst, ui.Paint());
}

void _drawSnippet(
  ui.Canvas canvas,
  String text,
  ui.Rect frame, {
  required double paddingPx,
  required double fontSizePx,
  required double lineHeightMultiple,
  required int maxLines,
  required String? fontFamily,
  required ui.Color color,
}) {
  final builder =
      ui.ParagraphBuilder(
          ui.ParagraphStyle(
            maxLines: maxLines,
            ellipsis: '…',
            fontSize: fontSizePx,
            height: lineHeightMultiple,
            fontFamily: fontFamily,
          ),
        )
        ..pushStyle(ui.TextStyle(color: color, fontFamily: fontFamily))
        ..addText(text);
  final paragraph = builder.build()
    ..layout(ui.ParagraphConstraints(width: frame.width - 2 * paddingPx));
  canvas.drawParagraph(
    paragraph,
    ui.Offset(frame.left + paddingPx, frame.top + paddingPx),
  );
}
