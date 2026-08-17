/// Decodes a photo card's source bytes into the bitmap [MarkerCard] paints
/// inside its own widget-drawn frame -- cropping and the border are the
/// card widget's job; this step is decode only.
library;

import 'dart:typed_data';
import 'dart:ui' as ui;

Future<ui.Image> decodeMarkerPhoto(Uint8List bytes) async {
  final codec = await ui.instantiateImageCodec(bytes);
  final frame = await codec.getNextFrame();
  return frame.image;
}
