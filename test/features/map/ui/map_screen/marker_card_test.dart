import 'dart:async' show Completer;
import 'dart:typed_data' show Uint8List;
import 'dart:ui' as ui;

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:geo_social/core/engines/map_render/scene_marker.dart';
import 'package:geo_social/features/map/ui/map_screen/marker_card.dart';

/// A minimal, deterministic PNG of exactly [width]x[height] physical pixels
/// -- independent of any real card composer, so a sizing assertion here
/// checks [MarkerCard]'s own arithmetic rather than a composer's.
Future<Uint8List> _pngOfSize(int width, int height) async {
  final recorder = ui.PictureRecorder();
  final canvas = ui.Canvas(recorder);
  canvas.drawRect(
    ui.Rect.fromLTWH(0, 0, width.toDouble(), height.toDouble()),
    ui.Paint()..color = const ui.Color(0xFFFFFFFF),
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

Widget _harness(Widget child) => Directionality(
  textDirection: TextDirection.ltr,
  child: Center(child: child),
);

/// Pumps [child] and waits for its single [Image] descendant's real codec
/// decode to land before returning -- required for any assertion that reads
/// the decoded natural size, since that size isn't known until the codec
/// resolves.
///
/// The whole wait runs inside one [WidgetTester.runAsync] block: resolving
/// the image, listening for its completion, and the real (not fake-clock)
/// delay between poll pumps all have to share the real event loop, or the
/// listener's completion -- scheduled by the real engine -- never reaches a
/// microtask queue this test is still driving.
Future<void> _pumpAndDecode(WidgetTester tester, Widget child) async {
  await tester.runAsync(() async {
    await tester.pumpWidget(child);
    final image = tester.widget<Image>(find.byType(Image));
    final stream = image.image.resolve(const ImageConfiguration());
    final completer = Completer<void>();
    late final ImageStreamListener listener;
    listener = ImageStreamListener(
      (info, synchronousCall) {
        if (!completer.isCompleted) completer.complete();
      },
      onError: (error, stackTrace) {
        if (!completer.isCompleted) completer.completeError(error, stackTrace);
      },
    );
    stream.addListener(listener);
    for (var i = 0; i < 50 && !completer.isCompleted; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
      await tester.pump();
    }
    stream.removeListener(listener);
    await completer.future.timeout(Duration.zero);
  });
}

void main() {
  group('MarkerCard form switching', () {
    testWidgets('a PhotoMarker renders the bitmap held under its own id', (
      tester,
    ) async {
      final bytes = await tester.runAsync(() => _pngOfSize(20, 20));
      await tester.pumpWidget(
        _harness(
          MarkerCard(
            id: 'a',
            form: const PhotoMarker(0),
            previewImages: {'a': bytes!},
          ),
        ),
      );

      expect(find.byType(Image), findsOneWidget);
    });

    testWidgets('a TextMarker renders the bitmap held under its own id', (
      tester,
    ) async {
      final bytes = await tester.runAsync(() => _pngOfSize(20, 20));
      await tester.pumpWidget(
        _harness(
          MarkerCard(
            id: 'a',
            form: const TextMarker(2),
            previewImages: {'a': bytes!},
          ),
        ),
      );

      expect(find.byType(Image), findsOneWidget);
    });

    testWidgets("another post's bitmap is never reachable from this card", (
      tester,
    ) async {
      final bytes = await tester.runAsync(() => _pngOfSize(20, 20));
      await tester.pumpWidget(
        _harness(
          MarkerCard(
            id: 'a',
            form: const PhotoMarker(0),
            previewImages: {'b': bytes!},
          ),
        ),
      );

      expect(find.byType(Image), findsNothing);
    });

    testWidgets('an Image.memory bitmap sets gaplessPlayback', (tester) async {
      final bytes = await tester.runAsync(() => _pngOfSize(20, 20));
      await tester.pumpWidget(
        _harness(
          MarkerCard(
            id: 'a',
            form: const PhotoMarker(0),
            previewImages: {'a': bytes!},
          ),
        ),
      );

      expect(tester.widget<Image>(find.byType(Image)).gaplessPlayback, isTrue);
    });

    testWidgets(
      'a photo card whose bytes have not landed yet renders nothing -- a '
      'normal transient, not an error',
      (tester) async {
        await tester.pumpWidget(
          _harness(
            const MarkerCard(
              id: 'a',
              form: PhotoMarker(9),
              previewImages: {},
            ),
          ),
        );

        expect(find.byType(Image), findsNothing);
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
            const MarkerCard(id: 'a', form: TextMarker(4), previewImages: {}),
          ),
        );

        expect(find.byType(Image), findsNothing);
        expect(
          find.byWidgetPredicate(
            (w) => w.runtimeType.toString() == '_MarkerCardSkeleton',
          ),
          findsOneWidget,
        );
      },
    );

    testWidgets(
      'a text bitmap keeps the skeleton painted beneath it through decode',
      (tester) async {
        final bytes = await tester.runAsync(() => _pngOfSize(20, 20));
        // Plain pump, no decode wait: this is exactly the frames-long window
        // where the Image has no decoded frame to paint yet.
        await tester.pumpWidget(
          _harness(
            MarkerCard(
              id: 'a',
              form: const TextMarker(2),
              previewImages: {'a': bytes!},
            ),
          ),
        );

        expect(find.byType(Image), findsOneWidget);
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
        final bytes = await tester.runAsync(() => _pngOfSize(300, 150));

        await _pumpAndDecode(
          tester,
          MediaQuery(
            data: const MediaQueryData(devicePixelRatio: 3.0),
            child: _harness(
              MarkerCard(
                id: 'a',
                form: const PhotoMarker(0),
                previewImages: {'a': bytes!},
              ),
            ),
          ),
        );

        expect(tester.getSize(find.byType(Image)), const Size(100, 50));
      },
    );

    testWidgets(
      'the same bitmap at devicePixelRatio 1 renders at its physical size '
      '-- proving the size is computed, not a fixed constant',
      (tester) async {
        final bytes = await tester.runAsync(() => _pngOfSize(300, 150));

        await _pumpAndDecode(
          tester,
          MediaQuery(
            data: const MediaQueryData(devicePixelRatio: 1.0),
            child: _harness(
              MarkerCard(
                id: 'a',
                form: const PhotoMarker(0),
                previewImages: {'a': bytes!},
              ),
            ),
          ),
        );

        expect(tester.getSize(find.byType(Image)), const Size(300, 150));
      },
    );
  });

  group('MarkerCard.retained', () {
    testWidgets(
      'a PhotoMarker paints exactly the given bytes, never a previewImages '
      'lookup',
      (tester) async {
        final bytes = await tester.runAsync(() => _pngOfSize(20, 20));

        await tester.pumpWidget(
          _harness(
            MarkerCard.retained(
              id: 'a',
              form: const PhotoMarker(9),
              bytes: bytes,
            ),
          ),
        );

        final image = tester.widget<Image>(find.byType(Image));
        expect((image.image as MemoryImage).bytes, same(bytes));
      },
    );

    testWidgets(
      'a TextMarker paints the given bytes over the skeleton underlay, same '
      'as the live constructor does for a resolved slot',
      (tester) async {
        final bytes = await tester.runAsync(() => _pngOfSize(20, 20));

        await tester.pumpWidget(
          _harness(
            MarkerCard.retained(
              id: 'a',
              form: const TextMarker(9),
              bytes: bytes,
            ),
          ),
        );

        expect(find.byType(Image), findsOneWidget);
        expect(
          find.byWidgetPredicate(
            (w) => w.runtimeType.toString() == '_MarkerCardSkeleton',
          ),
          findsOneWidget,
        );
      },
    );

    testWidgets(
      'null bytes render the same as an unresolved live card would: nothing '
      'for a PhotoMarker, the skeleton alone for a TextMarker',
      (tester) async {
        await tester.pumpWidget(
          _harness(const MarkerCard.retained(id: 'a', form: PhotoMarker(9))),
        );
        expect(find.byType(Image), findsNothing);

        await tester.pumpWidget(
          _harness(const MarkerCard.retained(id: 'a', form: TextMarker(9))),
        );
        expect(find.byType(Image), findsNothing);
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
