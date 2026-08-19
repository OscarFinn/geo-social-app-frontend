import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image_picker/image_picker.dart';

import 'package:geo_social/core/engines/map_render/scene_marker.dart';
import 'package:geo_social/features/map/ui/map_screen/compose_marker_preview.dart';
import 'package:geo_social/features/map/ui/map_screen/marker_card.dart';
import 'package:geo_social/features/map/ui/map_screen/marker_connector_path.dart'
    show cardFrameSizeFor;
import 'package:geo_social/features/map/ui/marker/marker_style.dart';

/// PNG-encoded bytes for a solid [width]x[height] bitmap -- real encoded
/// bytes, not a raw [ui.Image], so [ComposeMarkerPreview]'s own byte decode
/// is what's under test rather than a canned frame.
Future<Uint8List> _pngOfSize(int width, int height) async {
  final recorder = ui.PictureRecorder();
  final canvas = ui.Canvas(recorder);
  canvas.drawRect(
    ui.Rect.fromLTWH(0, 0, width.toDouble(), height.toDouble()),
    ui.Paint()..color = const ui.Color(0xFFFFFFFF),
  );
  final picture = recorder.endRecording();
  final image = await picture.toImage(width, height);
  final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
  return bytes!.buffer.asUint8List();
}

Widget _harness(
  Widget child, {
  Size size = const Size(400, 800),
  EdgeInsets padding = EdgeInsets.zero,
}) => MediaQuery(
  data: MediaQueryData(size: size, padding: padding),
  child: Directionality(
    textDirection: TextDirection.ltr,
    child: SizedBox(width: size.width, height: size.height, child: child),
  ),
);

/// Pumps in short real-time steps, inside [WidgetTester.runAsync], until a
/// [RawImage] appears or ten steps pass -- a decode's completion is a real
/// [Future] the fake test clock never advances on its own, so this is the
/// only reliable way to observe one landing.
Future<void> _pumpUntilDecoded(WidgetTester tester) => tester.runAsync(
  () async {
    for (var i = 0; i < 10; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 50));
      await tester.pump();
      if (find.byType(RawImage).evaluate().isNotEmpty) return;
    }
  },
);

/// The static ground point [ComposeMarkerPreview] should derive from [size]
/// and [insets] -- the inset-reduced viewport's centre. Mirrors the widget's
/// own formula so a test can assert against it without restating any number.
Offset _expectedGround(Size size, EdgeInsets insets) => Offset(
  insets.left + (size.width - insets.left - insets.right) / 2,
  insets.top + (size.height - insets.top - insets.bottom) / 2,
);

void main() {
  group('settle gating', () {
    testWidgets('renders nothing while unsettled', (tester) async {
      await tester.pumpWidget(
        _harness(
          ComposeMarkerPreview(
            insets: EdgeInsets.zero,
            settled: false,
            body: ValueNotifier<String>(''),
            hasPhoto: false,
          ),
        ),
      );

      expect(find.byType(MarkerCard), findsNothing);
    });

    testWidgets('renders once settled', (tester) async {
      await tester.pumpWidget(
        _harness(
          ComposeMarkerPreview(
            insets: EdgeInsets.zero,
            settled: true,
            body: ValueNotifier<String>(''),
            hasPhoto: false,
          ),
        ),
      );

      expect(find.byType(MarkerCard), findsOneWidget);
    });
  });

  group('static position', () {
    testWidgets(
      "the card centres directly above the inset-viewport's centre, floated "
      'by cardFloatPx',
      (tester) async {
        const size = Size(400, 800);
        const insets = EdgeInsets.only(top: 60, bottom: 240);
        await tester.pumpWidget(
          _harness(
            ComposeMarkerPreview(
              insets: insets,
              settled: true,
              body: ValueNotifier<String>(''),
              hasPhoto: false,
            ),
            size: size,
          ),
        );

        final ground = _expectedGround(size, insets);
        final cardSize = cardFrameSizeFor(const TextMarker());
        final topLeft = tester.getTopLeft(find.byType(MarkerCard));

        expect(topLeft.dx, closeTo(ground.dx - cardSize.width / 2, 0.01));
        expect(
          topLeft.dy,
          closeTo(ground.dy - kMarkerStyle.cardFloatPx - cardSize.height, 0.01),
        );
      },
    );

    testWidgets('moving the insets moves the card by the same delta', (
      tester,
    ) async {
      const size = Size(400, 800);
      await tester.pumpWidget(
        _harness(
          ComposeMarkerPreview(
            insets: const EdgeInsets.only(top: 60, bottom: 240),
            settled: true,
            body: ValueNotifier<String>(''),
            hasPhoto: false,
          ),
          size: size,
        ),
      );
      final before = tester.getTopLeft(find.byType(MarkerCard));

      await tester.pumpWidget(
        _harness(
          ComposeMarkerPreview(
            insets: const EdgeInsets.only(top: 60, bottom: 340),
            settled: true,
            body: ValueNotifier<String>(''),
            hasPhoto: false,
          ),
          size: size,
        ),
      );
      final after = tester.getTopLeft(find.byType(MarkerCard));

      // Ground point rises by half the bottom-inset delta; the card, floated
      // above it by a fixed amount, rises by exactly the same distance.
      expect(after.dy, closeTo(before.dy - 50, 0.01));
      expect(after.dx, closeTo(before.dx, 0.01));
    });
  });

  group('form switch', () {
    testWidgets('hasPhoto true renders the photo form at its own frame size', (
      tester,
    ) async {
      await tester.pumpWidget(
        _harness(
          ComposeMarkerPreview(
            insets: EdgeInsets.zero,
            settled: true,
            body: ValueNotifier<String>(''),
            hasPhoto: true,
          ),
        ),
      );

      final card = tester.widget<MarkerCard>(find.byType(MarkerCard));
      expect(card.form, const PhotoMarker());
      expect(
        tester.getSize(find.byType(MarkerCard)),
        cardFrameSizeFor(const PhotoMarker()),
      );
    });

    testWidgets('hasPhoto false renders the text form', (tester) async {
      await tester.pumpWidget(
        _harness(
          ComposeMarkerPreview(
            insets: EdgeInsets.zero,
            settled: true,
            body: ValueNotifier<String>(''),
            hasPhoto: false,
          ),
        ),
      );

      final card = tester.widget<MarkerCard>(find.byType(MarkerCard));
      expect(card.form, const TextMarker());
    });
  });

  group('listenable-driven caption', () {
    testWidgets('empty body shows the text skeleton, not empty content', (
      tester,
    ) async {
      await tester.pumpWidget(
        _harness(
          ComposeMarkerPreview(
            insets: EdgeInsets.zero,
            settled: true,
            body: ValueNotifier<String>(''),
            hasPhoto: false,
          ),
        ),
      );

      expect(find.byType(Text), findsNothing);
      expect(
        find.byType(FractionallySizedBox),
        findsNWidgets(kMarkerStyle.skeletonBarWidthFractions.length),
      );
    });

    testWidgets('whitespace-only body still shows the skeleton', (
      tester,
    ) async {
      await tester.pumpWidget(
        _harness(
          ComposeMarkerPreview(
            insets: EdgeInsets.zero,
            settled: true,
            body: ValueNotifier<String>('   '),
            hasPhoto: false,
          ),
        ),
      );

      expect(find.byType(Text), findsNothing);
    });

    testWidgets('typing updates the card live, off the same notifier', (
      tester,
    ) async {
      final body = ValueNotifier<String>('');
      await tester.pumpWidget(
        _harness(
          ComposeMarkerPreview(
            insets: EdgeInsets.zero,
            settled: true,
            body: body,
            hasPhoto: false,
          ),
        ),
      );
      expect(find.text('hello'), findsNothing);

      body.value = 'hello';
      await tester.pump();

      expect(find.text('hello'), findsOneWidget);
      expect(find.byType(FractionallySizedBox), findsNothing);
    });
  });

  group('photo decode', () {
    testWidgets('shows the skeleton until the local photo decodes, then '
        'the bitmap', (tester) async {
      final bytes = await tester.runAsync(() => _pngOfSize(20, 20));
      final file = XFile.fromData(bytes!, name: 'a.png');

      await tester.pumpWidget(
        _harness(
          ComposeMarkerPreview(
            insets: EdgeInsets.zero,
            settled: true,
            body: ValueNotifier<String>(''),
            hasPhoto: true,
            photoFile: file,
          ),
        ),
      );
      expect(find.byType(RawImage), findsNothing);

      await _pumpUntilDecoded(tester);

      expect(find.byType(RawImage), findsOneWidget);
    });

    testWidgets(
      'a photo swapped mid-decode never paints the superseded one',
      (tester) async {
        // Distinct aspect ratios, not sizes: both decode to the same target
        // width (near the card's own device pixels), so only their aspect
        // ratio survives as a signature of which source actually landed.
        final tall = await tester.runAsync(() => _pngOfSize(10, 40));
        final wide = await tester.runAsync(() => _pngOfSize(40, 10));

        await tester.pumpWidget(
          _harness(
            ComposeMarkerPreview(
              insets: EdgeInsets.zero,
              settled: true,
              body: ValueNotifier<String>(''),
              hasPhoto: true,
              photoFile: XFile.fromData(tall!, name: 'first.png'),
            ),
          ),
        );

        // Swap before the first decode has had a chance to land.
        await tester.pumpWidget(
          _harness(
            ComposeMarkerPreview(
              insets: EdgeInsets.zero,
              settled: true,
              body: ValueNotifier<String>(''),
              hasPhoto: true,
              photoFile: XFile.fromData(wide!, name: 'second.png'),
            ),
          ),
        );

        await _pumpUntilDecoded(tester);

        final raw = tester.widget<RawImage>(find.byType(RawImage));
        // The superseded (tall) decode would paint far taller than wide;
        // only the wide source's own proportions ever reach the screen.
        expect(raw.image!.width, greaterThan(raw.image!.height * 2));
      },
    );

    testWidgets('an edit-draft image resolves through the given provider', (
      tester,
    ) async {
      final bytes = await tester.runAsync(() => _pngOfSize(16, 16));
      final provider = MemoryImage(bytes!);

      await tester.pumpWidget(
        _harness(
          ComposeMarkerPreview(
            insets: EdgeInsets.zero,
            settled: true,
            body: ValueNotifier<String>(''),
            hasPhoto: true,
            photoProvider: provider,
          ),
        ),
      );
      expect(find.byType(RawImage), findsNothing);

      await _pumpUntilDecoded(tester);

      expect(find.byType(RawImage), findsOneWidget);
    });
  });
}
