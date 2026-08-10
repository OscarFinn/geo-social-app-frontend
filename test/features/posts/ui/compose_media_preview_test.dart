import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:geo_social/features/posts/ui/compose_media_preview.dart';

/// Serves an already-decoded image, so a test can state the exact shape of the
/// photo it is previewing.
class _StaticImage extends ImageProvider<_StaticImage> {
  _StaticImage(this.image);

  final ui.Image image;

  @override
  Future<_StaticImage> obtainKey(ImageConfiguration configuration) =>
      SynchronousFuture<_StaticImage>(this);

  @override
  ImageStreamCompleter loadImage(
    _StaticImage key,
    ImageDecoderCallback decode,
  ) => OneFrameImageStreamCompleter(
    SynchronousFuture<ImageInfo>(ImageInfo(image: image.clone())),
  );
}

/// A photo [width] x [height] px, decoded before the pump so the provider can
/// serve it synchronously. Decoding is real async work the fake-async test
/// zone never advances, so it has to run through [WidgetTester.runAsync].
Future<ImageProvider> _photo(
  WidgetTester tester, {
  required int width,
  required int height,
}) async => _StaticImage(
  (await tester.runAsync(() => createTestImage(width: width, height: height)))!,
);

const double _slotWidth = 300;

Future<void> _pump(WidgetTester tester, ImageProvider image) async {
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: ListView(
          children: [
            Align(
              alignment: Alignment.topCenter,
              child: SizedBox(
                width: _slotWidth,
                child: ComposeMediaPreview(image: image),
              ),
            ),
          ],
        ),
      ),
    ),
  );
  // The provider resolves a frame later; the ratio can only be chosen once the
  // photo's own dimensions are known.
  await tester.pump();
  await tester.pump();
}

Size _previewSize(WidgetTester tester) =>
    tester.getSize(find.byType(ComposeMediaPreview));

void main() {
  group('ComposeMediaPreview', () {
    testWidgets('a landscape photo is framed 4:3', (tester) async {
      await _pump(tester, await _photo(tester, width: 4000, height: 3000));

      final size = _previewSize(tester);
      expect(size.width / size.height, closeTo(4 / 3, 0.001));
      expect(size.height, closeTo(_slotWidth * 3 / 4, 0.001));
    });

    testWidgets('a portrait photo is framed 3:4, not cropped to landscape', (
      tester,
    ) async {
      await _pump(tester, await _photo(tester, width: 3000, height: 4000));

      final size = _previewSize(tester);
      expect(size.width / size.height, closeTo(3 / 4, 0.001));
      expect(size.height, closeTo(_slotWidth * 4 / 3, 0.001));
    });

    testWidgets('a panorama crops to the landscape frame', (tester) async {
      await _pump(tester, await _photo(tester, width: 4000, height: 1000));

      expect(
        _previewSize(tester).width / _previewSize(tester).height,
        closeTo(4 / 3, 0.001),
      );
    });

    testWidgets('a very tall photo crops to the portrait frame', (
      tester,
    ) async {
      await _pump(tester, await _photo(tester, width: 1080, height: 1920));

      expect(
        _previewSize(tester).width / _previewSize(tester).height,
        closeTo(3 / 4, 0.001),
      );
    });

    testWidgets('a square photo takes the landscape frame', (tester) async {
      await _pump(tester, await _photo(tester, width: 2000, height: 2000));

      expect(
        _previewSize(tester).width / _previewSize(tester).height,
        closeTo(4 / 3, 0.001),
      );
    });

    testWidgets('holds a 4:3 frame before the photo resolves', (tester) async {
      final portrait = await _photo(tester, width: 3000, height: 4000);
      // One pump only: the frame's own dimensions have not been applied yet.
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ListView(
              children: [
                Align(
                  alignment: Alignment.topCenter,
                  child: SizedBox(
                    width: _slotWidth,
                    child: ComposeMediaPreview(image: portrait),
                  ),
                ),
              ],
            ),
          ),
        ),
      );

      expect(
        _previewSize(tester).width / _previewSize(tester).height,
        closeTo(4 / 3, 0.001),
      );
      await tester.pump();
      await tester.pump();
    });

    testWidgets('fills its frame rather than letterboxing', (tester) async {
      await _pump(tester, await _photo(tester, width: 3000, height: 4000));

      expect(tester.widget<Image>(find.byType(Image)).fit, BoxFit.cover);
    });

    testWidgets('decodes to the display size, not the photo\'s full size', (
      tester,
    ) async {
      await _pump(tester, await _photo(tester, width: 4000, height: 3000));

      expect(
        tester.widget<Image>(find.byType(Image)).image,
        isA<ResizeImage>(),
      );
    });
  });
}
