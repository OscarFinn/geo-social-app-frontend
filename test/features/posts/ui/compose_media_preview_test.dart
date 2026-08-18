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
const double _slotHeight = 160;

/// Bounds the preview to a fixed box, matching how the compose panel gives it
/// a bounded height via a flex slot — the whole point of the "list already
/// does this" fix is that the preview no longer picks its own frame shape.
Future<void> _pump(WidgetTester tester, ImageProvider image) async {
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: Align(
          alignment: Alignment.topCenter,
          child: SizedBox(
            width: _slotWidth,
            height: _slotHeight,
            child: ComposeMediaPreview(image: image),
          ),
        ),
      ),
    ),
  );
  await tester.pump();
  await tester.pump();
}

void main() {
  group('ComposeMediaPreview', () {
    testWidgets('fills the bounded box its parent gives it, any aspect', (
      tester,
    ) async {
      await _pump(tester, await _photo(tester, width: 4000, height: 3000));
      expect(
        tester.getSize(find.byType(ComposeMediaPreview)),
        const Size(_slotWidth, _slotHeight),
      );
    });

    testWidgets('a portrait photo still fills the same bounded box', (
      tester,
    ) async {
      await _pump(tester, await _photo(tester, width: 3000, height: 4000));
      expect(
        tester.getSize(find.byType(ComposeMediaPreview)),
        const Size(_slotWidth, _slotHeight),
      );
    });

    testWidgets('shows the whole photo rather than cropping it', (
      tester,
    ) async {
      await _pump(tester, await _photo(tester, width: 3000, height: 4000));
      expect(tester.widget<Image>(find.byType(Image)).fit, BoxFit.contain);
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

    testWidgets('a broken image shows the fallback icon, not a crash', (
      tester,
    ) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SizedBox(
              width: _slotWidth,
              height: _slotHeight,
              child: ComposeMediaPreview(
                image: const AssetImage('does/not/exist.png'),
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.pump();
      expect(find.byIcon(Icons.broken_image_outlined), findsOneWidget);
    });
  });
}
