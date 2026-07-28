/// Composes a resolved text card — frame plus broken body — into one raster
/// PNG for the pooled preview-slot pipeline, the same path a photo card's
/// bitmap takes. SDF images and text glyphs each paint in their own GPU
/// pass, and depth sorting holds only within a pass — so a text card built
/// from an SDF frame and a `textField` can never sort against a photo
/// card's raster bitmap; a card that must depth-sort is a plain bitmap.
library;

import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/painting.dart'
    show TextDirection, TextPainter, TextSpan, TextStyle;

import 'marker_frame_images.dart' show textFrameRRect;
import 'marker_style.dart';

/// Composes [snippet] — already broken and ellipsised by
/// [MarkerStyle.breakBody] — onto [style]'s text frame.
///
/// The frame is the same rounded rect the SDF frame renders, filled directly
/// with [MarkerStyle.frameColor] rather than left to `icon-color` (a plain
/// bitmap carries its own colour). The body paints left-anchored at
/// [MarkerStyle.textInsetPx] from the frame's left edge and vertically
/// centred in it — the exact position the native `textField` occupied
/// (see [MarkerStyle.textOffsetEms]'s derivation: `text-anchor: left` plus
/// `icon-anchor: bottom` place the text block's left-middle there once both
/// offsets are combined against one shared point). [snippet] is drawn as
/// given, with no further wrapping or truncation — [MarkerStyle.breakBody]
/// already did that at this same font size/line height, so re-measuring here
/// would risk disagreeing with it.
///
/// [scale] multiplies the output's pixel dimensions, matching every other
/// card composer's convention — `addImage` carries no pixel-ratio metadata,
/// so composing at the device pixel ratio keeps the card crisp on
/// high-density displays.
Future<Uint8List> composeTextCardImage({
  required String snippet,
  MarkerStyle style = kMarkerStyle,
  double scale = 1.0,
  String? fontFamily,
}) async {
  final size = style.textSize;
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

  final painter = TextPainter(
    text: TextSpan(
      text: snippet,
      style: TextStyle(
        color: style.textColor,
        fontSize: style.textFontSizePx,
        height: style.textLineHeightMultiple,
        fontFamily: fontFamily,
      ),
    ),
    textDirection: TextDirection.ltr,
  )..layout();
  painter.paint(
    canvas,
    ui.Offset(style.textInsetPx, size.height / 2 - painter.height / 2),
  );

  final picture = recorder.endRecording();
  final image = await picture.toImage(width, height);
  try {
    final byteData = await image.toByteData(format: ui.ImageByteFormat.png);
    return byteData!.buffer.asUint8List();
  } finally {
    image.dispose();
  }
}
