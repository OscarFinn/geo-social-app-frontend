/// Composes a cluster marker preview — a bordered frame filled with its
/// seed's content — into PNG bytes for registration as a MapLibre symbol
/// image.
library;

import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:geo_social/core/observability/settle_profile.dart';

/// Which content fills a preview's frame: the seed post's photo, the
/// opening of its body text, or neither yet — a flat placeholder standing
/// in for whichever form the seed will render as once its bytes arrive.
enum ClusterPreviewVariant { photo, text, loading }

/// Composes one cluster preview bitmap as PNG bytes: a bordered [size] frame
/// filled per [variant] — a cover-cropped [imageBytes], an ellipsised
/// [textSnippet], or a flat placeholder for [ClusterPreviewVariant.loading].
///
/// The bitmap is exactly [size]; the frame border is stroked inset by half
/// [borderWidthPx] so its outer edge lands on the bitmap's own edge rather
/// than past it. A MapLibre `iconAnchor: bottom` symbol pins the bitmap's
/// foot, so this must be wherever a caller separately computes the card's
/// own bottom edge, with no padding between them to account for.
///
/// Geometry never depends on [variant] or on whether [imageBytes]/
/// [textSnippet] are present — only the frame's interior fill does — so the
/// frame never resizes or moves when content lands. Missing bytes for a
/// [ClusterPreviewVariant.photo]/[ClusterPreviewVariant.text] frame degrade
/// to the same flat fill a loading frame uses, rather than failing.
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
  String? textSnippet,
  double borderWidthPx = 2.0,
  double textPaddingPx = 8.0,
  double textFontSizePx = 12.0,
  double textLineHeightMultiple = 1.2,
  int textMaxLines = 2,
  String? fontFamily,
  ui.Color frameBorderColor = const ui.Color(0xFFFFFFFF),
  ui.Color contentFillColor = const ui.Color(0xFFF2F2F2),
  ui.Color loadingFillColor = const ui.Color(0xFFD8D8D8),
  ui.Color textColor = const ui.Color(0xFF1A1A1A),
}) async {
  final width = (size.width * scale).ceil();
  final height = (size.height * scale).ceil();

  final recorder = ui.PictureRecorder();
  final canvas = ui.Canvas(
    recorder,
    ui.Rect.fromLTWH(0, 0, width.toDouble(), height.toDouble()),
  )..scale(scale);

  final frameRect = ui.Rect.fromLTWH(0, 0, size.width, size.height);

  canvas.drawRect(
    frameRect,
    ui.Paint()
      ..color = variant == ClusterPreviewVariant.loading
          ? loadingFillColor
          : contentFillColor,
  );

  ui.Image? contentImage;
  try {
    canvas.save();
    canvas.clipRect(frameRect);
    if (variant == ClusterPreviewVariant.photo && imageBytes != null) {
      contentImage = await _decode(imageBytes);
      _drawCover(canvas, contentImage, frameRect);
    } else if (variant == ClusterPreviewVariant.text && textSnippet != null) {
      _drawSnippet(
        canvas,
        textSnippet,
        frameRect,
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
      frameRect.deflate(borderWidthPx / 2),
      ui.Paint()
        ..style = ui.PaintingStyle.stroke
        ..strokeWidth = borderWidthPx
        ..color = frameBorderColor,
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
