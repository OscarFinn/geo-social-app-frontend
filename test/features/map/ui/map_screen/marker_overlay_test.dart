import 'dart:typed_data' show Float64List, Uint8List;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:geo_social/core/engines/map_render/scene_marker.dart';
import 'package:geo_social/features/map/ui/map_layer_style.dart';
import 'package:geo_social/features/map/ui/map_screen/marker_overlay.dart';
import 'package:geo_social/features/map/ui/map_screen/marker_overlay_model.dart';
import 'package:geo_social/features/map/ui/marker/marker_style.dart';

const _kSize = Size(400, 300);

MarkerOverlayModel _modelOf(List<String> ids) => MarkerOverlayModel(
  points: Float64List(ids.length * 2),
  entries: [
    for (var i = 0; i < ids.length; i++)
      MarkerEntry(
        id: ids[i],
        seedIdx: i,
        // Deliberately past the end of these fixtures' short (one-pair-per
        // -marker) projections buffers, so a centroid lookup always culls --
        // these fixtures exercise the dot layer alone.
        centroidIdx: ids.length + i,
        form: const PhotoMarker(0),
      ),
  ],
);

Widget _harness(MarkerOverlayModel model, ValueListenable<Float64List?> proj) =>
    MaterialApp(
      home: Center(
        child: SizedBox(
          width: _kSize.width,
          height: _kSize.height,
          child: MarkerOverlay(model: model, projections: proj),
        ),
      ),
    );

Widget _flowHarness(
  MarkerOverlayModel model,
  ValueListenable<Float64List?> proj,
  List<Widget> children,
) => Directionality(
  textDirection: TextDirection.ltr,
  child: SizedBox(
    width: _kSize.width,
    height: _kSize.height,
    child: Flow(
      delegate: MarkerFlowDelegate(model: model, projections: proj),
      clipBehavior: Clip.none,
      children: children,
    ),
  ),
);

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

void main() {
  group('visibleDotOffsets', () {
    test('one point in view becomes one offset, entry order preserved', () {
      final model = _modelOf(['a', 'b']);
      final projections = Float64List.fromList([10, 20, 30, 40]);

      final offsets = visibleDotOffsets(model, projections, _kSize);

      expect(offsets, [const Offset(10, 20), const Offset(30, 40)]);
    });

    test('a NaN pair (behind camera) is skipped', () {
      final model = _modelOf(['a', 'b']);
      final projections = Float64List.fromList([
        double.nan,
        double.nan,
        30,
        40,
      ]);

      final offsets = visibleDotOffsets(model, projections, _kSize);

      expect(offsets, [const Offset(30, 40)]);
    });

    test('a point past the cull margin is skipped', () {
      final model = _modelOf(['a']);
      final beyond = -kMarkerDotCullMarginPx - 1;
      final projections = Float64List.fromList([beyond, 0]);

      expect(visibleDotOffsets(model, projections, _kSize), isEmpty);
    });

    test('a point within the cull margin, off-canvas, is kept', () {
      final model = _modelOf(['a']);
      final justInside = -kMarkerDotCullMarginPx + 1;
      final projections = Float64List.fromList([justInside, 0]);

      expect(
        visibleDotOffsets(model, projections, _kSize),
        [Offset(justInside, 0)],
      );
    });

    test(
      'an entry whose index the projections buffer does not (yet) cover is '
      'skipped rather than throwing',
      () {
        final model = _modelOf(['a', 'b']);
        final projections = Float64List.fromList([10, 20]); // 'b' has no pair

        expect(visibleDotOffsets(model, projections, _kSize), [
          const Offset(10, 20),
        ]);
      },
    );
  });

  group('cardAnchorOffset', () {
    const entry = MarkerEntry(
      id: 'a',
      seedIdx: 0,
      centroidIdx: 1,
      form: PhotoMarker(0),
    );
    final bounds = Rect.fromLTWH(0, 0, _kSize.width, _kSize.height);

    test('the centroid pair in view becomes an anchor offset', () {
      final projections = Float64List.fromList([0, 0, 50, 60]);

      expect(cardAnchorOffset(entry, projections, bounds), const Offset(50, 60));
    });

    test('a NaN centroid pair (behind camera) yields null', () {
      final projections = Float64List.fromList([0, 0, double.nan, double.nan]);

      expect(cardAnchorOffset(entry, projections, bounds), isNull);
    });

    test(
      "a centroid index the projections buffer doesn't (yet) cover yields "
      'null rather than throwing',
      () {
        final projections = Float64List.fromList([0, 0]); // no centroid pair

        expect(cardAnchorOffset(entry, projections, bounds), isNull);
      },
    );

    test('a centroid outside bounds yields null', () {
      final projections = Float64List.fromList([0, 0, 1000, 1000]);

      expect(cardAnchorOffset(entry, projections, bounds), isNull);
    });

    test('a centroid inside bounds is kept', () {
      final projections = Float64List.fromList([0, 0, 10, 10]);

      expect(cardAnchorOffset(entry, projections, bounds), const Offset(10, 10));
    });
  });

  group('connectorAnchorsFor', () {
    const entry = MarkerEntry(
      id: 'a',
      seedIdx: 0,
      centroidIdx: 1,
      form: PhotoMarker(0),
    );
    final bounds = Rect.fromLTWH(0, 0, _kSize.width, _kSize.height);

    test(
      'both anchors derive from one projections buffer -- the float offset '
      'applied only to the card end',
      () {
        final projections = Float64List.fromList([10, 20, 100, 200]);

        final anchors = connectorAnchorsFor(entry, projections, bounds);

        expect(anchors, isNotNull);
        expect(
          anchors!.cardScreen,
          const Offset(100, 200 - kMarkerCardFloatPx),
        );
        expect(anchors.groundScreen, const Offset(10, 20));
      },
    );

    test('a NaN seed pair (behind camera) drops the whole connector', () {
      final projections = Float64List.fromList([
        double.nan,
        double.nan,
        100,
        200,
      ]);

      expect(connectorAnchorsFor(entry, projections, bounds), isNull);
    });

    test('a NaN centroid pair (behind camera) drops the whole connector', () {
      final projections = Float64List.fromList([
        10,
        20,
        double.nan,
        double.nan,
      ]);

      expect(connectorAnchorsFor(entry, projections, bounds), isNull);
    });

    test(
      'a centroid index the projections buffer does not (yet) cover drops '
      'the whole connector rather than throwing',
      () {
        final projections = Float64List.fromList([10, 20]); // no centroid pair

        expect(connectorAnchorsFor(entry, projections, bounds), isNull);
      },
    );

    test(
      'a seed index the projections buffer does not (yet) cover drops the '
      'whole connector rather than throwing',
      () {
        const farEntry = MarkerEntry(
          id: 'a',
          seedIdx: 5,
          centroidIdx: 1,
          form: PhotoMarker(0),
        );
        final projections = Float64List.fromList([0, 0, 100, 200]);

        expect(connectorAnchorsFor(farEntry, projections, bounds), isNull);
      },
    );

    test('both ends outside bounds cull the connector', () {
      final projections = Float64List.fromList([-1000, -1000, -1000, -1000]);

      expect(connectorAnchorsFor(entry, projections, bounds), isNull);
    });

    test('the card end alone inside bounds keeps the connector', () {
      final projections = Float64List.fromList([-1000, -1000, 100, 200]);

      final anchors = connectorAnchorsFor(entry, projections, bounds);

      expect(anchors, isNotNull);
      expect(
        anchors!.cardScreen,
        const Offset(100, 200 - kMarkerCardFloatPx),
      );
      expect(anchors.groundScreen, const Offset(-1000, -1000));
    });

    test('the dot end alone inside bounds keeps the connector', () {
      final projections = Float64List.fromList([10, 20, -1000, -1000]);

      final anchors = connectorAnchorsFor(entry, projections, bounds);

      expect(anchors, isNotNull);
      expect(anchors!.groundScreen, const Offset(10, 20));
    });
  });

  group('MarkerOverlay/MarkerGroundPainter widget behaviour', () {
    testWidgets('null projections paints nothing', (tester) async {
      final model = _modelOf(['a']);
      final projections = ValueNotifier<Float64List?>(null);
      addTearDown(projections.dispose);

      await tester.pumpWidget(_harness(model, projections));

      expect(find.byType(MarkerOverlay), paintsNothing);
    });

    testWidgets('paints a dot per entry at its projected offset', (
      tester,
    ) async {
      final model = _modelOf(['a', 'b']);
      final projections = ValueNotifier<Float64List?>(
        Float64List.fromList([50, 60, 120, 80]),
      );
      addTearDown(projections.dispose);

      await tester.pumpWidget(_harness(model, projections));

      expect(
        find.byType(MarkerOverlay),
        paints
          ..circle(
            x: 50,
            y: 60,
            radius: kMapLayerStyle.groundDotRadiusPx,
            color: kMapLayerStyle.groundDotColor,
          )
          ..circle(
            x: 120,
            y: 80,
            radius: kMapLayerStyle.groundDotRadiusPx,
            color: kMapLayerStyle.groundDotColor,
          ),
      );
    });

    testWidgets(
      'a later frame repaints from the same painter instance -- no widget '
      'rebuild on the frame-cadence path',
      (tester) async {
        final model = _modelOf(['a']);
        final projections = ValueNotifier<Float64List?>(
          Float64List.fromList([10, 10]),
        );
        addTearDown(projections.dispose);

        await tester.pumpWidget(_harness(model, projections));
        final painterBefore = tester
            .widget<CustomPaint>(
              find.descendant(
                of: find.byType(MarkerOverlay),
                matching: find.byType(CustomPaint),
              ),
            )
            .painter;

        projections.value = Float64List.fromList([200, 150]);
        await tester.pump();

        final painterAfter = tester
            .widget<CustomPaint>(
              find.descendant(
                of: find.byType(MarkerOverlay),
                matching: find.byType(CustomPaint),
              ),
            )
            .painter;

        // Same delegate object survived the value change: nothing above it
        // rebuilt, only CustomPaint's own repaint listener fired.
        expect(identical(painterBefore, painterAfter), isTrue);
        expect(
          find.byType(MarkerOverlay),
          paints
            ..circle(
              x: 200,
              y: 150,
              radius: kMapLayerStyle.groundDotRadiusPx,
              color: kMapLayerStyle.groundDotColor,
            ),
        );
      },
    );

    testWidgets(
      'paints a connector elbow stroke and its card-end pointer fill, plus '
      'the dot on top, for a straight-below routing',
      (tester) async {
        const entry = MarkerEntry(
          id: 'a',
          seedIdx: 0,
          centroidIdx: 1,
          form: TextMarker(1),
        );
        final model = MarkerOverlayModel(
          points: Float64List(4),
          entries: const [entry],
        );
        // Seed (dot) at (200,300); centroid such that cardScreen lands at
        // (200,50) -- aligned in x, so this routes as a single straight run.
        final projections = ValueNotifier<Float64List?>(
          Float64List.fromList([200, 300, 200, 50 + kMarkerCardFloatPx]),
        );
        addTearDown(projections.dispose);

        await tester.pumpWidget(_harness(model, projections));

        expect(
          find.byType(MarkerOverlay),
          paints
            ..path(
              color: kMarkerStyle.connectorColor,
              style: PaintingStyle.stroke,
              strokeWidth: kMarkerStyle.connectorStrokeWidthPx,
            )
            ..path(
              includes: const [Offset(200, 54)], // inside the pointer triangle
              color: kMarkerStyle.connectorColor,
              style: PaintingStyle.fill,
            )
            ..circle(
              x: 200,
              y: 300,
              radius: kMapLayerStyle.groundDotRadiusPx,
              color: kMapLayerStyle.groundDotColor,
            ),
        );
      },
    );

    testWidgets(
      'a dot-only fixture (short buffer, centroid always culled) draws no '
      'connector',
      (tester) async {
        final model = _modelOf(['a', 'b']);
        final projections = ValueNotifier<Float64List?>(
          Float64List.fromList([50, 60, 120, 80]),
        );
        addTearDown(projections.dispose);

        await tester.pumpWidget(_harness(model, projections));

        expect(
          find.byType(MarkerOverlay),
          isNot(paints..path(color: kMarkerStyle.connectorColor)),
        );
      },
    );

    testWidgets(
      'a connector and dot still paint when the card itself renders nothing '
      '(an unresolved slot, no preview bytes yet)',
      (tester) async {
        const entry = MarkerEntry(
          id: 'a',
          seedIdx: 0,
          centroidIdx: 1,
          form: PhotoMarker(0),
        );
        final model = MarkerOverlayModel(
          points: Float64List(4),
          entries: const [entry],
        );
        final projections = ValueNotifier<Float64List?>(
          Float64List.fromList([200, 300, 200, 50 + kMarkerCardFloatPx]),
        );
        addTearDown(projections.dispose);

        await tester.pumpWidget(_harness(model, projections));

        expect(
          find.byType(MarkerOverlay),
          paints
            ..path(color: kMarkerStyle.connectorColor, style: PaintingStyle.stroke)
            ..circle(x: 200, y: 300, radius: kMapLayerStyle.groundDotRadiusPx),
        );
      },
    );

    testWidgets(
      'a later frame repaints the connector from the same painter instance '
      '-- no widget rebuild on the frame-cadence path',
      (tester) async {
        const entry = MarkerEntry(
          id: 'a',
          seedIdx: 0,
          centroidIdx: 1,
          form: TextMarker(1),
        );
        final model = MarkerOverlayModel(
          points: Float64List(4),
          entries: const [entry],
        );
        final projections = ValueNotifier<Float64List?>(
          Float64List.fromList([10, 300, 10, 50 + kMarkerCardFloatPx]),
        );
        addTearDown(projections.dispose);

        await tester.pumpWidget(_harness(model, projections));
        final painterBefore = tester
            .widget<CustomPaint>(
              find.descendant(
                of: find.byType(MarkerOverlay),
                matching: find.byType(CustomPaint),
              ),
            )
            .painter;

        projections.value = Float64List.fromList([
          200,
          300,
          200,
          50 + kMarkerCardFloatPx,
        ]);
        await tester.pump();

        final painterAfter = tester
            .widget<CustomPaint>(
              find.descendant(
                of: find.byType(MarkerOverlay),
                matching: find.byType(CustomPaint),
              ),
            )
            .painter;

        expect(identical(painterBefore, painterAfter), isTrue);
        expect(
          find.byType(MarkerOverlay),
          paints
            ..path(color: kMarkerStyle.connectorColor, style: PaintingStyle.stroke)
            ..circle(x: 200, y: 300, radius: kMapLayerStyle.groundDotRadiusPx),
        );
      },
    );
  });

  group('MarkerFlowDelegate geometry', () {
    testWidgets(
      'a card centres horizontally above its centroid, lifted by the float '
      'offset -- not above its seed',
      (tester) async {
        const entry = MarkerEntry(
          id: 'a',
          seedIdx: 0,
          centroidIdx: 1,
          form: PhotoMarker(0),
        );
        final model = MarkerOverlayModel(points: Float64List(4), entries: const [entry]);
        final projections = ValueNotifier<Float64List?>(
          // Seed miles away; centroid the card must float above.
          Float64List.fromList([999, 999, 150, 120]),
        );
        addTearDown(projections.dispose);
        final key = UniqueKey();

        await tester.pumpWidget(
          _flowHarness(model, projections, [
            SizedBox(key: key, width: 40, height: 20),
          ]),
        );

        expect(
          tester.getTopLeft(find.byKey(key)),
          const Offset(150 - 20, 120 - 20 - kMarkerCardFloatPx),
        );
      },
    );

    testWidgets(
      'a card whose centroid anchor is outside canvas + cull margin is not '
      'painted',
      (tester) async {
        const entry = MarkerEntry(
          id: 'a',
          seedIdx: 0,
          centroidIdx: 1,
          form: PhotoMarker(0),
        );
        final model = MarkerOverlayModel(points: Float64List(4), entries: const [entry]);
        final beyond = -kMarkerCardCullMarginPx - 1;
        final projections = ValueNotifier<Float64List?>(
          Float64List.fromList([0, 0, beyond, 0]),
        );
        addTearDown(projections.dispose);

        await tester.pumpWidget(
          _flowHarness(model, projections, [
            Container(width: 40, height: 20, color: const Color(0xFFFF0000)),
          ]),
        );

        expect(
          find.byType(Flow),
          isNot(paints..rect(color: const Color(0xFFFF0000))),
        );
      },
    );

    testWidgets(
      'a centroid within the cull margin, off-canvas, still paints its card',
      (tester) async {
        const entry = MarkerEntry(
          id: 'a',
          seedIdx: 0,
          centroidIdx: 1,
          form: PhotoMarker(0),
        );
        final model = MarkerOverlayModel(points: Float64List(4), entries: const [entry]);
        final justInside = -kMarkerCardCullMarginPx + 1;
        final projections = ValueNotifier<Float64List?>(
          Float64List.fromList([0, 0, justInside, 0]),
        );
        addTearDown(projections.dispose);

        await tester.pumpWidget(
          _flowHarness(model, projections, [
            Container(width: 40, height: 20, color: const Color(0xFFFF0000)),
          ]),
        );

        expect(find.byType(Flow), paints..rect(color: const Color(0xFFFF0000)));
      },
    );

    testWidgets('null projections paints no cards', (tester) async {
      const entry = MarkerEntry(
        id: 'a',
        seedIdx: 0,
        centroidIdx: 1,
        form: PhotoMarker(0),
      );
      final model = MarkerOverlayModel(points: Float64List(4), entries: const [entry]);
      final projections = ValueNotifier<Float64List?>(null);
      addTearDown(projections.dispose);

      await tester.pumpWidget(
        _flowHarness(model, projections, [
          Container(width: 40, height: 20, color: const Color(0xFFFF0000)),
        ]),
      );

      expect(find.byType(Flow), paintsNothing);
    });

    testWidgets(
      'a later frame repaints the card layer from the same delegate -- no '
      'rebuild on the frame-cadence path',
      (tester) async {
        const entry = MarkerEntry(
          id: 'a',
          seedIdx: 0,
          centroidIdx: 1,
          form: PhotoMarker(0),
        );
        final model = MarkerOverlayModel(points: Float64List(4), entries: const [entry]);
        final projections = ValueNotifier<Float64List?>(
          Float64List.fromList([0, 0, 10, 10]),
        );
        addTearDown(projections.dispose);
        final key = UniqueKey();

        await tester.pumpWidget(
          _flowHarness(model, projections, [
            SizedBox(key: key, width: 40, height: 20),
          ]),
        );
        final delegateBefore = tester.widget<Flow>(find.byType(Flow)).delegate;

        projections.value = Float64List.fromList([0, 0, 200, 150]);
        await tester.pump();

        final delegateAfter = tester.widget<Flow>(find.byType(Flow)).delegate;

        expect(identical(delegateBefore, delegateAfter), isTrue);
        expect(
          tester.getTopLeft(find.byKey(key)),
          const Offset(200 - 20, 150 - 20 - kMarkerCardFloatPx),
        );
      },
    );
  });

  group('MarkerFlowDelegate.shouldRepaint/shouldRelayout', () {
    test('the same model and projections need neither repaint nor relayout', () {
      final model = MarkerOverlayModel(points: Float64List(0), entries: const []);
      final projections = ValueNotifier<Float64List?>(null);
      addTearDown(projections.dispose);
      final a = MarkerFlowDelegate(model: model, projections: projections);
      final b = MarkerFlowDelegate(model: model, projections: projections);

      expect(a.shouldRepaint(b), isFalse);
      expect(a.shouldRelayout(b), isFalse);
    });

    test('a new model instance forces both repaint and relayout', () {
      final projections = ValueNotifier<Float64List?>(null);
      addTearDown(projections.dispose);
      final a = MarkerFlowDelegate(
        model: MarkerOverlayModel(points: Float64List(0), entries: const []),
        projections: projections,
      );
      final b = MarkerFlowDelegate(
        model: MarkerOverlayModel(points: Float64List(0), entries: const []),
        projections: projections,
      );

      expect(a.shouldRepaint(b), isTrue);
      expect(a.shouldRelayout(b), isTrue);
    });

    test('a new projections listenable forces repaint but not relayout', () {
      final model = MarkerOverlayModel(points: Float64List(0), entries: const []);
      final p1 = ValueNotifier<Float64List?>(null);
      final p2 = ValueNotifier<Float64List?>(null);
      addTearDown(p1.dispose);
      addTearDown(p2.dispose);
      final a = MarkerFlowDelegate(model: model, projections: p1);
      final b = MarkerFlowDelegate(model: model, projections: p2);

      expect(a.shouldRepaint(b), isTrue);
      expect(a.shouldRelayout(b), isFalse);
    });
  });

  group('MarkerOverlay card wiring', () {
    testWidgets('mounts one Flow above the dot painter, one child per entry', (
      tester,
    ) async {
      final model = _modelOf(['a', 'b']);
      final projections = ValueNotifier<Float64List?>(null);
      addTearDown(projections.dispose);

      await tester.pumpWidget(_harness(model, projections));

      expect(
        find.descendant(
          of: find.byType(MarkerOverlay),
          matching: find.byType(Flow),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: find.byType(Flow),
          matching: find.byType(RepaintBoundary),
        ),
        findsNWidgets(2),
      );
    });

    testWidgets(
      "a PhotoMarker entry with its slot present renders that slot's bitmap "
      'inside its own card',
      (tester) async {
        final bytes = await tester.runAsync(() => _pngOfSize(20, 20));
        final model = MarkerOverlayModel(
          points: Float64List.fromList([0, 0, 50, 60]),
          entries: const [
            MarkerEntry(
              id: 'a',
              seedIdx: 0,
              centroidIdx: 1,
              form: PhotoMarker(3),
            ),
          ],
          previewImages: {3: bytes!},
        );
        final projections = ValueNotifier<Float64List?>(
          Float64List.fromList([0, 0, 50, 60]),
        );
        addTearDown(projections.dispose);

        await tester.pumpWidget(_harness(model, projections));

        expect(
          find.descendant(
            of: find.byKey(const ValueKey('a')),
            matching: find.byType(Image),
          ),
          findsOneWidget,
        );
      },
    );
  });
}
