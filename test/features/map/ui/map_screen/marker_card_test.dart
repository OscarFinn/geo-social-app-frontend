import 'dart:ui' as ui;

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:geo_social/core/engines/map_render/scene_marker.dart';
import 'package:geo_social/features/map/ui/map_screen/marker_card.dart';
import 'package:geo_social/features/map/ui/map_screen/marker_connector_path.dart'
    show cardFrameSizeFor;
import 'package:geo_social/features/map/ui/marker/marker_style.dart';

/// A minimal, deterministic bitmap of exactly [width]x[height] physical
/// pixels -- independent of any real photo decode, so a rendering assertion
/// here checks [MarkerCard]'s own layout rather than a decoder's.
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

BoxDecoration _decorationOf(WidgetTester tester, Finder finder) =>
    tester.widget<Container>(finder).decoration! as BoxDecoration;

void main() {
  group('MarkerCard sizing', () {
    testWidgets(
      "a resolved PhotoMarker renders at exactly cardFrameSizeFor's answer, "
      'regardless of the decoded bitmap\'s own pixel size',
      (tester) async {
        final image = await tester.runAsync(() => _imageOfSize(300, 40));
        await tester.pumpWidget(
          _harness(
            MarkerCard(
              id: 'a',
              form: const PhotoMarker(),
              photoImages: {'a': image!},
              cardBodies: const {},
            ),
          ),
        );

        expect(
          tester.getSize(find.byType(MarkerCard)),
          cardFrameSizeFor(const PhotoMarker()),
        );
      },
    );

    testWidgets('an unresolved PhotoMarker skeleton is the same size', (
      tester,
    ) async {
      await tester.pumpWidget(
        _harness(
          const MarkerCard(
            id: 'a',
            form: PhotoMarker(),
            photoImages: {},
            cardBodies: {},
          ),
        ),
      );

      expect(
        tester.getSize(find.byType(MarkerCard)),
        cardFrameSizeFor(const PhotoMarker()),
      );
    });

    testWidgets(
      "a resolved TextMarker renders at exactly cardFrameSizeFor's answer, "
      'even with a body far too long to fit',
      (tester) async {
        await tester.pumpWidget(
          _harness(
            MarkerCard(
              id: 'a',
              form: const TextMarker(),
              photoImages: const {},
              cardBodies: {
                'a':
                    'a very long body that will not possibly fit inside the '
                    'card frame at its authored size no matter how it wraps '
                    'or how many lines are allowed to render',
              },
            ),
          ),
        );

        expect(
          tester.getSize(find.byType(MarkerCard)),
          cardFrameSizeFor(const TextMarker()),
        );
      },
    );

    testWidgets('an unresolved TextMarker skeleton is the same size', (
      tester,
    ) async {
      await tester.pumpWidget(
        _harness(
          const MarkerCard(
            id: 'a',
            form: TextMarker(),
            photoImages: {},
            cardBodies: {},
          ),
        ),
      );

      expect(
        tester.getSize(find.byType(MarkerCard)),
        cardFrameSizeFor(const TextMarker()),
      );
    });
  });

  group('PhotoMarker content', () {
    testWidgets('renders the bitmap held under its own id', (tester) async {
      final image = await tester.runAsync(() => _imageOfSize(20, 20));
      await tester.pumpWidget(
        _harness(
          MarkerCard(
            id: 'a',
            form: const PhotoMarker(),
            photoImages: {'a': image!},
            cardBodies: const {},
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
            photoImages: {'b': image!},
            cardBodies: const {},
          ),
        ),
      );

      expect(find.byType(RawImage), findsNothing);
    });

    testWidgets(
      'a photo card whose bytes have not landed yet shows the skeleton, not '
      'the real image -- a content swap, not an image swap',
      (tester) async {
        await tester.pumpWidget(
          _harness(
            const MarkerCard(
              id: 'a',
              form: PhotoMarker(),
              photoImages: {},
              cardBodies: {},
            ),
          ),
        );

        expect(find.byType(RawImage), findsNothing);
        final gradients = tester
            .widgetList<DecoratedBox>(find.byType(DecoratedBox))
            .map((box) => box.decoration)
            .whereType<BoxDecoration>()
            .where((decoration) => decoration.gradient != null);
        expect(gradients, hasLength(1));
      },
    );

    testWidgets('square corners -- no ClipRRect, resolved and unresolved '
        'alike', (tester) async {
      final image = await tester.runAsync(() => _imageOfSize(20, 20));

      await tester.pumpWidget(
        _harness(
          const MarkerCard(
            id: 'a',
            form: PhotoMarker(),
            photoImages: {},
            cardBodies: {},
          ),
        ),
      );
      expect(find.byType(ClipRRect), findsNothing);
      final unresolvedRadius = _decorationOf(
        tester,
        find.byType(Container),
      ).borderRadius;

      await tester.pumpWidget(
        _harness(
          MarkerCard(
            id: 'a',
            form: const PhotoMarker(),
            photoImages: {'a': image!},
            cardBodies: const {},
          ),
        ),
      );
      expect(find.byType(ClipRRect), findsNothing);
      final resolvedRadius = _decorationOf(
        tester,
        find.byType(Container),
      ).borderRadius;

      expect(unresolvedRadius, isNull);
      expect(resolvedRadius, isNull);
    });

    testWidgets('carries the border tunables, resolved and unresolved alike', (
      tester,
    ) async {
      final image = await tester.runAsync(() => _imageOfSize(20, 20));
      final expectedBorder = Border.all(
        color: kMarkerStyle.photoFrameBorderColor,
        width: kMarkerStyle.photoFrameBorderWidthPx,
      );

      await tester.pumpWidget(
        _harness(
          const MarkerCard(
            id: 'a',
            form: PhotoMarker(),
            photoImages: {},
            cardBodies: {},
          ),
        ),
      );
      expect(
        _decorationOf(tester, find.byType(Container)).border,
        expectedBorder,
      );

      await tester.pumpWidget(
        _harness(
          MarkerCard(
            id: 'a',
            form: const PhotoMarker(),
            photoImages: {'a': image!},
            cardBodies: const {},
          ),
        ),
      );
      expect(
        _decorationOf(tester, find.byType(Container)).border,
        expectedBorder,
      );
    });

    testWidgets(
      "the border's own width never grows the card past cardFrameSizeFor's "
      'answer',
      (tester) async {
        final image = await tester.runAsync(() => _imageOfSize(20, 20));
        await tester.pumpWidget(
          _harness(
            MarkerCard(
              id: 'a',
              form: const PhotoMarker(),
              photoImages: {'a': image!},
              cardBodies: const {},
            ),
          ),
        );

        expect(
          tester.getSize(find.byType(Container)),
          cardFrameSizeFor(const PhotoMarker()),
        );
      },
    );
  });

  group('TextMarker content', () {
    testWidgets('renders the body held under its own id', (tester) async {
      await tester.pumpWidget(
        _harness(
          const MarkerCard(
            id: 'a',
            form: TextMarker(),
            photoImages: {},
            cardBodies: {'a': 'hello world'},
          ),
        ),
      );

      expect(find.text('hello world'), findsOneWidget);
    });

    testWidgets("another post's body is never reachable from this card", (
      tester,
    ) async {
      await tester.pumpWidget(
        _harness(
          const MarkerCard(
            id: 'a',
            form: TextMarker(),
            photoImages: {},
            cardBodies: {'b': 'hello world'},
          ),
        ),
      );

      expect(find.byType(Text), findsNothing);
    });

    testWidgets(
      'a body too long to fit truncates via maxLines/ellipsis, not a '
      'pre-broken string',
      (tester) async {
        const body =
            'one two three four five six seven eight nine ten eleven '
            'twelve thirteen fourteen';
        await tester.pumpWidget(
          _harness(
            const MarkerCard(
              id: 'a',
              form: TextMarker(),
              photoImages: {},
              cardBodies: {'a': body},
            ),
          ),
        );

        final text = tester.widget<Text>(find.text(body));
        expect(text.maxLines, kMarkerStyle.textMaxLines);
        expect(text.overflow, TextOverflow.ellipsis);
      },
    );

    testWidgets('square corners -- no ClipRRect, unlike the photo frame', (
      tester,
    ) async {
      await tester.pumpWidget(
        _harness(
          const MarkerCard(
            id: 'a',
            form: TextMarker(),
            photoImages: {},
            cardBodies: {'a': 'hi'},
          ),
        ),
      );

      expect(find.byType(ClipRRect), findsNothing);
      final decoration = _decorationOf(tester, find.byType(Container));
      expect(decoration.borderRadius, isNull);
    });

    testWidgets('carries the subtle border tunables', (tester) async {
      await tester.pumpWidget(
        _harness(
          const MarkerCard(
            id: 'a',
            form: TextMarker(),
            photoImages: {},
            cardBodies: {'a': 'hi'},
          ),
        ),
      );

      final decoration = _decorationOf(tester, find.byType(Container));
      expect(
        decoration.border,
        Border.all(
          color: kMarkerStyle.textFrameBorderColor,
          width: kMarkerStyle.textFrameBorderWidthPx,
        ),
      );
    });

    testWidgets(
      "the gutter reserves textGutterWidthPx before the body's own left edge",
      (tester) async {
        await tester.pumpWidget(
          _harness(
            const MarkerCard(
              id: 'a',
              form: TextMarker(),
              photoImages: {},
              cardBodies: {'a': 'hi'},
            ),
          ),
        );

        final cardLeft = tester.getTopLeft(find.byType(MarkerCard)).dx;
        final textLeft = tester.getTopLeft(find.text('hi')).dx;
        // Container also reserves the border's own stroke width so content
        // never paints under it -- on top of the gutter itself.
        expect(
          textLeft - cardLeft,
          kMarkerStyle.textGutterWidthPx + kMarkerStyle.textFrameBorderWidthPx,
        );
      },
    );

    testWidgets(
      'skeleton bars sit at the same left edge the gutter reserves for real '
      'text',
      (tester) async {
        await tester.pumpWidget(
          _harness(
            const MarkerCard(
              id: 'a',
              form: TextMarker(),
              photoImages: {},
              cardBodies: {},
            ),
          ),
        );

        final cardLeft = tester.getTopLeft(find.byType(MarkerCard)).dx;
        final barLeft = tester
            .getTopLeft(find.byType(FractionallySizedBox).first)
            .dx;
        expect(
          barLeft - cardLeft,
          kMarkerStyle.textGutterWidthPx + kMarkerStyle.textFrameBorderWidthPx,
        );
      },
    );

    testWidgets(
      'an unresolved slot shows one grey bar per skeletonBarWidthFractions '
      'entry, and no body text',
      (tester) async {
        await tester.pumpWidget(
          _harness(
            const MarkerCard(
              id: 'a',
              form: TextMarker(),
              photoImages: {},
              cardBodies: {},
            ),
          ),
        );

        expect(find.byType(Text), findsNothing);
        expect(
          find.byType(FractionallySizedBox),
          findsNWidgets(kMarkerStyle.skeletonBarWidthFractions.length),
        );
      },
    );

    testWidgets(
      'a resolved slot shows body text and no skeleton bars -- a content '
      'swap, not an image swap',
      (tester) async {
        await tester.pumpWidget(
          _harness(
            const MarkerCard(
              id: 'a',
              form: TextMarker(),
              photoImages: {},
              cardBodies: {'a': 'hello world'},
            ),
          ),
        );

        expect(find.text('hello world'), findsOneWidget);
        expect(find.byType(FractionallySizedBox), findsNothing);
      },
    );
  });

  group('skeleton -> content swap', () {
    testWidgets('a PhotoMarker swaps from skeleton to bitmap once its id '
        'lands in photoImages', (tester) async {
      final image = await tester.runAsync(() => _imageOfSize(20, 20));

      await tester.pumpWidget(
        _harness(
          const MarkerCard(
            id: 'a',
            form: PhotoMarker(),
            photoImages: {},
            cardBodies: {},
          ),
        ),
      );
      expect(find.byType(RawImage), findsNothing);

      await tester.pumpWidget(
        _harness(
          MarkerCard(
            id: 'a',
            form: const PhotoMarker(),
            photoImages: {'a': image!},
            cardBodies: const {},
          ),
        ),
      );
      expect(find.byType(RawImage), findsOneWidget);
    });

    testWidgets('a TextMarker swaps from skeleton bars to body text once its '
        'id lands in cardBodies', (tester) async {
      await tester.pumpWidget(
        _harness(
          const MarkerCard(
            id: 'a',
            form: TextMarker(),
            photoImages: {},
            cardBodies: {},
          ),
        ),
      );
      expect(find.byType(FractionallySizedBox), findsWidgets);
      expect(find.byType(Text), findsNothing);

      await tester.pumpWidget(
        _harness(
          const MarkerCard(
            id: 'a',
            form: TextMarker(),
            photoImages: {},
            cardBodies: {'a': 'hello world'},
          ),
        ),
      );
      expect(find.byType(FractionallySizedBox), findsNothing);
      expect(find.text('hello world'), findsOneWidget);
    });
  });

  group('MarkerCard.retained', () {
    testWidgets(
      'a PhotoMarker paints exactly the given image, never a photoImages '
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

    testWidgets('a TextMarker paints exactly the given body, never a '
        'cardBodies lookup', (tester) async {
      await tester.pumpWidget(
        _harness(
          const MarkerCard.retained(
            id: 'a',
            form: TextMarker(),
            body: 'retained body',
          ),
        ),
      );

      expect(find.text('retained body'), findsOneWidget);
    });

    testWidgets(
      'still renders its retained content once the live maps it never reads '
      'have moved on -- the source data dropping this id changes nothing',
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
        expect(find.byType(RawImage), findsOneWidget);

        // A live sibling card for the same id, with empty maps -- the "source
        // data dropped" case -- would render nothing; the retained card is
        // wholly unaffected because it never reads those maps.
        await tester.pumpWidget(
          _harness(
            MarkerCard.retained(
              id: 'a',
              form: const PhotoMarker(),
              image: image,
            ),
          ),
        );
        expect(find.byType(RawImage), findsOneWidget);
        final raw = tester.widget<RawImage>(find.byType(RawImage));
        expect(raw.image, same(image));
      },
    );

    testWidgets(
      'null content renders the same as an unresolved live card would: the '
      'skeleton for both forms',
      (tester) async {
        await tester.pumpWidget(
          _harness(const MarkerCard.retained(id: 'a', form: PhotoMarker())),
        );
        expect(find.byType(RawImage), findsNothing);

        await tester.pumpWidget(
          _harness(const MarkerCard.retained(id: 'a', form: TextMarker())),
        );
        expect(find.byType(Text), findsNothing);
        expect(
          find.byType(FractionallySizedBox),
          findsNWidgets(kMarkerStyle.skeletonBarWidthFractions.length),
        );
      },
    );
  });
}
