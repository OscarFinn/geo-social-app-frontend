import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:geo_social/features/map/ui/marker/cluster_preview_image.dart';

Future<Uint8List> _solidPng(int width, int height, ui.Color color) async {
  final recorder = ui.PictureRecorder();
  final canvas = ui.Canvas(recorder);
  canvas.drawRect(
    ui.Rect.fromLTWH(0, 0, width.toDouble(), height.toDouble()),
    ui.Paint()..color = color,
  );
  final picture = recorder.endRecording();
  final image = await picture.toImage(width, height);
  try {
    final data = await image.toByteData(format: ui.ImageByteFormat.png);
    return data!.buffer.asUint8List();
  } finally {
    image.dispose();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('decodes to the source bytes\' own pixel dimensions', (
    tester,
  ) async {
    await tester.runAsync(() async {
      final bytes = await _solidPng(60, 40, const ui.Color(0xFF3366CC));
      final image = await decodeMarkerPhoto(bytes);
      expect(image.width, 60);
      expect(image.height, 40);
    });
  });

  testWidgets('decoded pixels match the source', (tester) async {
    await tester.runAsync(() async {
      final bytes = await _solidPng(10, 10, const ui.Color(0xFF3366CC));
      final image = await decodeMarkerPhoto(bytes);
      final raw = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
      expect(raw!.getUint8(0), 0x33);
      expect(raw.getUint8(1), 0x66);
      expect(raw.getUint8(2), 0xCC);
    });
  });

  testWidgets('invalid bytes throw rather than decoding silently', (
    tester,
  ) async {
    await tester.runAsync(() async {
      await expectLater(
        decodeMarkerPhoto(Uint8List.fromList([1, 2, 3])),
        throwsException,
      );
    });
  });
}
