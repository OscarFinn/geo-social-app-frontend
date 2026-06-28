import 'dart:typed_data';

import 'package:flutter_image_compress/flutter_image_compress.dart';

/// Resizes [filePath] so its longest edge is at most 2048 px, encodes to WebP,
/// and returns the compressed bytes ready for upload.
Future<Uint8List> resizeForUpload(String filePath) async {
  final bytes = await FlutterImageCompress.compressWithFile(
    filePath,
    minWidth: 2048,
    minHeight: 2048,
    quality: 88,
    format: CompressFormat.webp,
  );
  if (bytes == null) throw Exception('Image compression failed: $filePath');
  return bytes;
}
