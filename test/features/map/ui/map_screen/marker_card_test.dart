import 'dart:ui' as ui;

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:geo_social/core/engines/map_render/scene_marker.dart';
import 'package:geo_social/features/map/ui/map_screen/marker_card.dart';

/// A minimal, deterministic bitmap of exactly [width]x[height] physical
/// pixels -- independent of any real card composer, so a sizing assertion
/// here checks [MarkerCard]'s own arithmetic rather than a composer's.
Future<ui.Image> _imageOfSize(int width, int height) async {
  final recorder = ui.PictureRecorder();
  final canvas = ui.Canvas(recorder);
  canvas.drawRect(
    ui.Rect.fromLTWH(0, 0, width.toDouble(), height.toDouble()),
    ui.Paint()..color = const ui.Color(0xFFFFFFFF),
  );
  final picture = recorder.endRecording();
  return picture.toImage(width, height);
}

Widget _harness(Widget child) => Directionality(
  textDirection: TextDirection.ltr,
  child: Center(child: child),
);

void main() {
  group('MarkerCard form switching', () {
    testWidgets('a PhotoMarker renders the bitmap held under its own id', (
      tester,
    ) async {
      final image = await tester.runAsync(() => _imageOfSize(20, 20));
      await tester.pumpWidget(
        _harness(
          MarkerCard(
            id: 'a',
            form: const PhotoMarker(),
            previewImages: {'a': image!},
          ),
        ),
      );

      expect(find.byType(RawImage), findsOneWidget);
    });

    testWidgets('a TextMarker renders the bitmap held under its own id', (
      tester,
    ) async {
      final image = await tester.runAsync(() => _imageOfSize(20, 20));
      await tester.pumpWidget(
        _harness(
          MarkerCard(
            id: 'a',
            form: const TextMarker(),
            previewImages: {'a': image!},
          ),
        ),
      );

      expect(find.byType(RawImage), findsOneWidget);
    });

    testWidgets("another post's bitmap is never reachable from this card", (
      tester,
    ) async {
      final image = await tester.runAsync(() => _imageOfSize(20, 20));
      await tester.pumpWidget(
        _harness(
          MarkerCard(
            id: 'a',
            form: const PhotoMarker(),
            previewImages: {'b': image!},
          ),
        ),
      );

      expect(find.byType(RawImage), findsNothing);
    });

    testWidgets(
      'a photo card whose bytes have not landed yet renders nothing -- a '
      'normal transient, not an error',
      (tester) async {
        await tester.pumpWidget(
          _harness(
            const MarkerCard(
              id: 'a',
              form: PhotoMarker(),
              previewImages: {},
            ),
          ),
        );

        expect(find.byType(RawImage), findsNothing);
        expect(
          find.byWidgetPredicate(
            (w) => w.runtimeType.toString() == '_MarkerCardSkeleton',
          ),
          findsNothing,
        );
      },
    );

    testWidgets(
      'a text card whose bytes have not landed yet keeps the skeleton -- the '
      'card never blanks between skeleton and content',
      (tester) async {
        await tester.pumpWidget(
          _harness(
            const MarkerCard(id: 'a', form: TextMarker(), previewImages: {}),
          ),
        );

        expect(find.byType(RawImage), findsNothing);
        expect(
          find.byWidgetPredicate(
            (w) => w.runtimeType.toString() == '_MarkerCardSkeleton',
          ),
          findsOneWidget,
        );
      },
    );

    testWidgets(
      'a text bitmap keeps the skeleton painted beneath it once it lands',
      (tester) async {
        final image = await tester.runAsync(() => _imageOfSize(20, 20));
        await tester.pumpWidget(
          _harness(
            MarkerCard(
              id: 'a',
              form: const TextMarker(),
              previewImages: {'a': image!},
            ),
          ),
        );

        expect(find.byType(RawImage), findsOneWidget);
        expect(
          find.byWidgetPredicate(
            (w) => w.runtimeType.toString() == '_MarkerCardSkeleton',
          ),
          findsOneWidget,
        );
      },
    );
  });

  group('MarkerCard device-pixel-ratio sizing', () {
    testWidgets(
      'a bitmap composed at 3x physical pixels renders at its logical size',
      (tester) async {
        final image = await tester.runAsync(() => _imageOfSize(300, 150));

        await tester.pumpWidget(
          MediaQuery(
            data: const MediaQueryData(devicePixelRatio: 3.0),
            child: _harness(
              MarkerCard(
                id: 'a',
                form: const PhotoMarker(),
                previewImages: {'a': image!},
              ),
            ),
          ),
        );

        expect(tester.getSize(find.byType(RawImage)), const Size(100, 50));
      },
    );

    testWidgets(
      'the same bitmap at devicePixelRatio 1 renders at its physical size '
      '-- proving the size is computed, not a fixed constant',
      (tester) async {
        final image = await tester.runAsync(() => _imageOfSize(300, 150));

        await tester.pumpWidget(
          MediaQuery(
            data: const MediaQueryData(devicePixelRatio: 1.0),
            child: _harness(
              MarkerCard(
                id: 'a',
                form: const PhotoMarker(),
                previewImages: {'a': image!},
              ),
            ),
          ),
        );

        expect(tester.getSize(find.byType(RawImage)), const Size(300, 150));
      },
    );
  });

  group('MarkerCard.retained', () {
    testWidgets(
      'a PhotoMarker paints exactly the given image, never a previewImages '
      'lookup',
      (tester) async {
        final image = await tester.runAsync(() => _imageOfSize(20, 20));

        await tester.pumpWidget(
          _harness(
            MarkerCard.retained(
              id: 'a',
              form: const PhotoMarker(),
              image: image,
            ),
          ),
        );

        final raw = tester.widget<RawImage>(find.byType(RawImage));
        expect(raw.image, same(image));
      },
    );

    testWidgets(
      'a TextMarker paints the given image over the skeleton underlay, same '
      'as the live constructor does for a resolved slot',
      (tester) async {
        final image = await tester.runAsync(() => _imageOfSize(20, 20));

        await tester.pumpWidget(
          _harness(
            MarkerCard.retained(
              id: 'a',
              form: const TextMarker(),
              image: image,
            ),
          ),
        );

        expect(find.byType(RawImage), findsOneWidget);
        expect(
          find.byWidgetPredicate(
            (w) => w.runtimeType.toString() == '_MarkerCardSkeleton',
          ),
          findsOneWidget,
        );
      },
    );

    testWidgets(
      'null image renders the same as an unresolved live card would: nothing '
      'for a PhotoMarker, the skeleton alone for a TextMarker',
      (tester) async {
        await tester.pumpWidget(
          _harness(const MarkerCard.retained(id: 'a', form: PhotoMarker())),
        );
        expect(find.byType(RawImage), findsNothing);

        await tester.pumpWidget(
          _harness(const MarkerCard.retained(id: 'a', form: TextMarker())),
        );
        expect(find.byType(RawImage), findsNothing);
        expect(
          find.byWidgetPredicate(
            (w) => w.runtimeType.toString() == '_MarkerCardSkeleton',
          ),
          findsOneWidget,
        );
      },
    );
  });
}
