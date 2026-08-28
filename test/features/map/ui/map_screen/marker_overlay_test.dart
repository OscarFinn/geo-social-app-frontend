import 'dart:math' as math;
import 'dart:typed_data' show Float64List;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:map_patina/map_patina.dart'
    show MapPose, MapView, MapViewQuad, MarkerProjection;

import 'package:geo_social/core/engines/map_render/scene_marker.dart';
import 'package:geo_social/core/engines/map_render/view_quad.dart'
    show GroundToScreen;
import 'package:geo_social/core/engines/mercator.dart';
import 'package:geo_social/core/observability/settle_profile.dart';
import 'package:geo_social/features/map/ui/map_layer_style.dart';
import 'package:geo_social/features/map/ui/map_screen/marker_card.dart';
import 'package:geo_social/features/map/ui/map_screen/marker_connector_path.dart'
    show cardFrameSizeFor;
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
        postId: ids[i],
        seedIdx: i,
        // Deliberately past the end of these fixtures' short (one-pair-per
        // -marker) projections buffers, so a centroid lookup always culls --
        // these fixtures exercise the dot layer alone.
        centroidIdx: ids.length + i,
        form: const PhotoMarker(),
      ),
  ],
);

Widget _harness(
  MarkerOverlayModel model,
  ValueListenable<MarkerProjection?> proj, {
  MarkerCardRegistry? cardRegistry,
  LiveCameraReader? liveCamera,
}) => MaterialApp(
  home: Center(
    child: SizedBox(
      width: _kSize.width,
      height: _kSize.height,
      child: MarkerOverlay(
        model: model,
        projections: proj,
        liveCamera: liveCamera,
        cardRegistry: cardRegistry,
      ),
    ),
  ),
);

/// A model whose points carry real ground coordinates — every marker's seed
/// and centroid alike at [lat]/[lng] — so a [LeavingMarker] taken off it has
/// something a live camera can reproject. [_modelOf]'s all-zero buffer cannot
/// stand in: (0, 0) is a real position off the coast of Africa, and its
/// centroid indices deliberately address past the buffer's end.
MarkerOverlayModel _groundModel(
  List<String> ids, {
  double lat = 51.5,
  double lng = -0.1,
}) {
  final points = Float64List(ids.length * 4);
  final entries = <MarkerEntry>[];
  for (var i = 0; i < ids.length; i++) {
    final seedIdx = i * 2;
    final centroidIdx = seedIdx + 1;
    points[seedIdx * 2] = lng;
    points[seedIdx * 2 + 1] = lat;
    points[centroidIdx * 2] = lng;
    points[centroidIdx * 2 + 1] = lat;
    entries.add(
      MarkerEntry(
        id: ids[i],
        postId: ids[i],
        seedIdx: seedIdx,
        centroidIdx: centroidIdx,
        form: const PhotoMarker(),
      ),
    );
  }
  return MarkerOverlayModel(points: points, entries: entries);
}

/// A coherent publish for [model]: [positions] paired with [model]'s own
/// points list as the identity token, exactly as `MapPatinaState` pairs a
/// tick's projected positions with the [MarkerOverlayModel.points] list they
/// were computed from. Every `_harness`-driven test publishes through this
/// (never a bare [Float64List]) so the overlay's own token check passes.
MarkerProjection _coherent(MarkerOverlayModel model, List<double> positions) =>
    MarkerProjection(Float64List.fromList(positions), model.points);

Widget _flowHarness(
  MarkerOverlayModel model,
  ValueListenable<Float64List?> proj,
  List<Widget> children, {
  MarkerCardRegistry? cardRegistry,
  List<LeavingMarker> leaving = const [],
  Map<String, Duration> joinStarts = const {},
  Duration Function()? now,
}) => Directionality(
  textDirection: TextDirection.ltr,
  child: SizedBox(
    width: _kSize.width,
    height: _kSize.height,
    child: Flow(
      delegate: MarkerFlowDelegate(
        model: model,
        projections: proj,
        leaving: leaving,
        joinStarts: joinStarts,
        now: now ?? () => Duration.zero,
        cardRegistry: cardRegistry,
      ),
      clipBehavior: Clip.none,
      children: children,
    ),
  ),
);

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

      expect(visibleDotOffsets(model, projections, _kSize), [
        Offset(justInside, 0),
      ]);
    });

    test('an entry whose index the projections buffer does not (yet) cover is '
        'skipped rather than throwing', () {
      final model = _modelOf(['a', 'b']);
      final projections = Float64List.fromList([10, 20]); // 'b' has no pair

      expect(visibleDotOffsets(model, projections, _kSize), [
        const Offset(10, 20),
      ]);
    });
  });

  group('cardAnchorOffset', () {
    const entry = MarkerEntry(
      id: 'a',
      postId: 'a',
      seedIdx: 0,
      centroidIdx: 1,
      form: PhotoMarker(),
    );
    final bounds = Rect.fromLTWH(0, 0, _kSize.width, _kSize.height);

    test('the centroid pair in view becomes an anchor offset', () {
      final projections = Float64List.fromList([0, 0, 50, 60]);

      expect(
        cardAnchorOffset(entry, projections, bounds),
        const Offset(50, 60),
      );
    });

    test('a NaN centroid pair (behind camera) yields null', () {
      final projections = Float64List.fromList([0, 0, double.nan, double.nan]);

      expect(cardAnchorOffset(entry, projections, bounds), isNull);
    });

    test("a centroid index the projections buffer doesn't (yet) cover yields "
        'null rather than throwing', () {
      final projections = Float64List.fromList([0, 0]); // no centroid pair

      expect(cardAnchorOffset(entry, projections, bounds), isNull);
    });

    test('a centroid outside bounds yields null', () {
      final projections = Float64List.fromList([0, 0, 1000, 1000]);

      expect(cardAnchorOffset(entry, projections, bounds), isNull);
    });

    test('a centroid inside bounds is kept', () {
      final projections = Float64List.fromList([0, 0, 10, 10]);

      expect(
        cardAnchorOffset(entry, projections, bounds),
        const Offset(10, 10),
      );
    });
  });

  group('connectorAnchorsFor', () {
    const entry = MarkerEntry(
      id: 'a',
      postId: 'a',
      seedIdx: 0,
      centroidIdx: 1,
      form: PhotoMarker(),
    );
    final bounds = Rect.fromLTWH(0, 0, _kSize.width, _kSize.height);

    test('both anchors derive from one projections buffer -- the float offset '
        'applied only to the card end', () {
      final projections = Float64List.fromList([10, 20, 100, 200]);

      final anchors = connectorAnchorsFor(entry, projections, bounds);

      expect(anchors, isNotNull);
      expect(anchors!.cardScreen, const Offset(100, 200 - kMarkerCardFloatPx));
      expect(anchors.groundScreen, const Offset(10, 20));
    });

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

    test('a centroid index the projections buffer does not (yet) cover drops '
        'the whole connector rather than throwing', () {
      final projections = Float64List.fromList([10, 20]); // no centroid pair

      expect(connectorAnchorsFor(entry, projections, bounds), isNull);
    });

    test('a seed index the projections buffer does not (yet) cover drops the '
        'whole connector rather than throwing', () {
      const farEntry = MarkerEntry(
        id: 'a',
        postId: 'a',
        seedIdx: 5,
        centroidIdx: 1,
        form: PhotoMarker(),
      );
      final projections = Float64List.fromList([0, 0, 100, 200]);

      expect(connectorAnchorsFor(farEntry, projections, bounds), isNull);
    });

    test('both ends outside bounds cull the connector', () {
      final projections = Float64List.fromList([-1000, -1000, -1000, -1000]);

      expect(connectorAnchorsFor(entry, projections, bounds), isNull);
    });

    test('the card end alone inside bounds keeps the connector', () {
      final projections = Float64List.fromList([-1000, -1000, 100, 200]);

      final anchors = connectorAnchorsFor(entry, projections, bounds);

      expect(anchors, isNotNull);
      expect(anchors!.cardScreen, const Offset(100, 200 - kMarkerCardFloatPx));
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
      final projections = ValueNotifier<MarkerProjection?>(null);
      addTearDown(projections.dispose);

      await tester.pumpWidget(_harness(model, projections));

      expect(find.byType(MarkerOverlay), paintsNothing);
    });

    testWidgets('paints a dot per entry at its projected offset', (
      tester,
    ) async {
      final model = _modelOf(['a', 'b']);
      final projections = ValueNotifier<MarkerProjection?>(
        _coherent(model, [50, 60, 120, 80]),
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
        final projections = ValueNotifier<MarkerProjection?>(
          _coherent(model, [10, 10]),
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

        projections.value = _coherent(model, [200, 150]);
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
          paints..circle(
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
          postId: 'a',
          seedIdx: 0,
          centroidIdx: 1,
          form: TextMarker(),
        );
        final model = MarkerOverlayModel(
          points: Float64List(4),
          entries: const [entry],
        );
        // Seed (dot) at (200,300); centroid such that cardScreen lands at
        // (200,150) -- aligned in x, so this routes as a single straight
        // run. Held well clear of the canvas edges so the priority window
        // doesn't dim it -- that's a different test's concern.
        final projections = ValueNotifier<MarkerProjection?>(
          _coherent(model, [200, 300, 200, 150 + kMarkerCardFloatPx]),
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
              includes: const [Offset(200, 154)], // inside the pointer triangle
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
        final projections = ValueNotifier<MarkerProjection?>(
          _coherent(model, [50, 60, 120, 80]),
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
          postId: 'a',
          seedIdx: 0,
          centroidIdx: 1,
          form: PhotoMarker(),
        );
        final model = MarkerOverlayModel(
          points: Float64List(4),
          entries: const [entry],
        );
        final projections = ValueNotifier<MarkerProjection?>(
          _coherent(model, [200, 300, 200, 150 + kMarkerCardFloatPx]),
        );
        addTearDown(projections.dispose);

        await tester.pumpWidget(_harness(model, projections));

        expect(
          find.byType(MarkerOverlay),
          paints
            ..path(
              color: kMarkerStyle.connectorColor,
              style: PaintingStyle.stroke,
            )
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
          postId: 'a',
          seedIdx: 0,
          centroidIdx: 1,
          form: TextMarker(),
        );
        final model = MarkerOverlayModel(
          points: Float64List(4),
          entries: const [entry],
        );
        final projections = ValueNotifier<MarkerProjection?>(
          _coherent(model, [10, 300, 10, 150 + kMarkerCardFloatPx]),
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

        projections.value = _coherent(model, [
          200,
          300,
          200,
          150 + kMarkerCardFloatPx,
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
            ..path(
              color: kMarkerStyle.connectorColor,
              style: PaintingStyle.stroke,
            )
            ..circle(x: 200, y: 300, radius: kMapLayerStyle.groundDotRadiusPx),
        );
      },
    );
  });

  group('MarkerOverlay content-cadence model reuse', () {
    testWidgets('a new model with the same points buffer and a changed form is '
        'adopted without a new projections publish, and fires no join/leave '
        'fades', (tester) async {
      final points = Float64List.fromList([0, 0, 50, 60]);
      const entry = MarkerEntry(
        id: 'a',
        postId: 'a',
        seedIdx: 0,
        centroidIdx: 1,
        form: PhotoMarker(),
      );
      final model1 = MarkerOverlayModel(points: points, entries: const [entry]);
      // Both anchors held well clear of the priority window's edges so its
      // fade never dims this test's assertion -- that ramp is a different
      // test's concern.
      final projections = ValueNotifier<MarkerProjection?>(
        _coherent(model1, [200, 250, 200, 200]),
      );
      addTearDown(projections.dispose);

      await tester.pumpWidget(_harness(model1, projections));

      const flippedEntry = MarkerEntry(
        id: 'a',
        postId: 'a',
        seedIdx: 0,
        centroidIdx: 1,
        form: TextMarker(),
      );
      // Same points object as model1 -- the reuse case under test -- so no
      // fresh projections publish is needed for the overlay to adopt it.
      final model2 = MarkerOverlayModel(
        points: points,
        entries: const [flippedEntry],
      );

      await tester.pumpWidget(_harness(model2, projections));

      expect(
        tester
            .widget<MarkerCard>(
              find.descendant(
                of: find.byKey(const ValueKey('a')),
                matching: find.byType(MarkerCard),
              ),
            )
            .form,
        const TextMarker(),
      );
      expect(
        find.byType(MarkerOverlay),
        paints..circle(
          x: 200,
          y: 250,
          radius: kMapLayerStyle.groundDotRadiusPx,
          color: kMapLayerStyle.groundDotColor,
        ),
      );
      // No join/leave fade tracked for id 'a' (present before and after):
      // the fade driver never activates, so nothing is left scheduling
      // frames once this settles.
      await tester.pumpAndSettle();
      expect(tester.binding.hasScheduledFrame, isFalse);
    });
  });

  group('MarkerOverlay hold-last-coherent-pair (MarkerProjection token)', () {
    testWidgets('a mismatched-token publish leaves the previous coherent frame '
        'painted, not blanked and not mispainted at the new positions', (
      tester,
    ) async {
      final model = _modelOf(['a']);
      final projections = ValueNotifier<MarkerProjection?>(
        _coherent(model, [50, 60]),
      );
      addTearDown(projections.dispose);

      await tester.pumpWidget(_harness(model, projections));
      expect(
        find.byType(MarkerOverlay),
        paints..circle(
          x: 50,
          y: 60,
          radius: kMapLayerStyle.groundDotRadiusPx,
          color: kMapLayerStyle.groundDotColor,
        ),
      );

      // A publish whose source is some other list entirely -- never
      // `model.points` -- simulates the engine still catching up to a
      // content change elsewhere; positions this different must never
      // reach the painter.
      projections.value = MarkerProjection(
        Float64List.fromList([999, 999]),
        Float64List(2),
      );
      await tester.pump();

      expect(
        find.byType(MarkerOverlay),
        paints..circle(
          x: 50,
          y: 60,
          radius: kMapLayerStyle.groundDotRadiusPx,
          color: kMapLayerStyle.groundDotColor,
        ),
      );
    });

    testWidgets(
      'a subsequent matching publish repaints at the fresh positions',
      (tester) async {
        final model = _modelOf(['a']);
        final projections = ValueNotifier<MarkerProjection?>(
          _coherent(model, [50, 60]),
        );
        addTearDown(projections.dispose);

        await tester.pumpWidget(_harness(model, projections));

        projections.value = MarkerProjection(
          Float64List.fromList([999, 999]),
          Float64List(2),
        );
        await tester.pump();

        projections.value = _coherent(model, [70, 80]);
        await tester.pump();

        expect(
          find.byType(MarkerOverlay),
          paints..circle(
            x: 70,
            y: 80,
            radius: kMapLayerStyle.groundDotRadiusPx,
            color: kMapLayerStyle.groundDotColor,
          ),
        );
      },
    );

    testWidgets(
      'a publish for the model still on screen keeps it tracking the camera '
      'while a newer model waits for its own publish',
      (tester) async {
        final onScreen = _modelOf(['a']);
        final projections = ValueNotifier<MarkerProjection?>(
          _coherent(onScreen, [50, 60]),
        );
        addTearDown(projections.dispose);

        await tester.pumpWidget(_harness(onScreen, projections));

        // A newer model arrives, but every publish still in flight was
        // projected from the one already painted.
        await tester.pumpWidget(_harness(_modelOf(['a', 'b']), projections));
        projections.value = _coherent(onScreen, [70, 80]);
        await tester.pump();

        expect(
          find.byType(MarkerOverlay),
          paints..circle(
            x: 70,
            y: 80,
            radius: kMapLayerStyle.groundDotRadiusPx,
            color: kMapLayerStyle.groundDotColor,
          ),
        );
        // Still the one-marker model: tracking the camera is not the same as
        // stepping forward, which only a publish of its own may do.
        expect(
          find.byType(MarkerOverlay),
          paintsExactlyCountTimes(#drawCircle, 1),
        );
      },
    );

    testWidgets('a publish matching the incoming model records a stepped '
        'pairing', (tester) async {
      final original = settleProfiler;
      settleProfiler = SettleProfiler(enabled: true);
      addTearDown(() => settleProfiler = original);

      final model = _modelOf(['a']);
      final projections = ValueNotifier<MarkerProjection?>(
        _coherent(model, [50, 60]),
      );
      addTearDown(projections.dispose);

      await tester.pumpWidget(_harness(model, projections));

      final record = settleProfiler.records.single;
      expect(record.pairingStepped, 1);
      expect(record.pairingTracked, 0);
      expect(record.pairingDropped, 0);
    });

    testWidgets('a publish matching only the model still on screen records a '
        'tracked pairing', (tester) async {
      final original = settleProfiler;
      settleProfiler = SettleProfiler(enabled: true);
      addTearDown(() => settleProfiler = original);

      final onScreen = _modelOf(['a']);
      final projections = ValueNotifier<MarkerProjection?>(
        _coherent(onScreen, [50, 60]),
      );
      addTearDown(projections.dispose);

      await tester.pumpWidget(_harness(onScreen, projections));
      // The mount's own pairing is not what this asserts on.
      settleProfiler.reset();

      await tester.pumpWidget(_harness(_modelOf(['a', 'b']), projections));

      final record = settleProfiler.records.single;
      expect(record.pairingTracked, 1);
      expect(record.pairingStepped, 0);
      expect(record.pairingDropped, 0);
    });

    testWidgets('a publish matching neither model records a dropped pairing', (
      tester,
    ) async {
      final original = settleProfiler;
      settleProfiler = SettleProfiler(enabled: true);
      addTearDown(() => settleProfiler = original);

      final model = _modelOf(['a']);
      final projections = ValueNotifier<MarkerProjection?>(
        _coherent(model, [50, 60]),
      );
      addTearDown(projections.dispose);

      await tester.pumpWidget(_harness(model, projections));
      settleProfiler.reset();

      projections.value = MarkerProjection(
        Float64List.fromList([999, 999]),
        Float64List(2),
      );
      await tester.pump();

      final record = settleProfiler.records.single;
      expect(record.pairingDropped, 1);
      expect(record.pairingStepped, 0);
      expect(record.pairingTracked, 0);
    });
  });

  group('MarkerOverlay null publish (place nothing)', () {
    /// A model with no markers at all — what the app hands down once its
    /// scene has emptied, and what makes the engine's null mean "place
    /// nothing" rather than "nothing to pair with".
    MarkerOverlayModel emptyModel() =>
        MarkerOverlayModel(points: Float64List(0), entries: const []);

    testWidgets('a null publish for an emptied marker list steps the painted '
        'model to empty and fades its markers out', (tester) async {
      final model = _modelOf(['a']);
      final projections = ValueNotifier<MarkerProjection?>(
        _coherent(model, [50, 60]),
      );
      addTearDown(projections.dispose);

      await tester.pumpWidget(_harness(model, projections));
      expect(
        find.byType(MarkerOverlay),
        paints..circle(
          x: 50,
          y: 60,
          radius: kMapLayerStyle.groundDotRadiusPx,
          color: kMapLayerStyle.groundDotColor,
        ),
      );

      projections.value = null;
      await tester.pumpWidget(_harness(emptyModel(), projections));

      // The marker has left the painted model but its fade has only just
      // begun, so it is still drawn -- at full opacity, from the offsets it
      // froze (this fixture has no live camera to reproject it through).
      expect(find.byKey(const ValueKey(('leaving', 'a'))), findsOneWidget);
      expect(
        find.byType(MarkerOverlay),
        paints..circle(
          x: 50,
          y: 60,
          radius: kMapLayerStyle.groundDotRadiusPx,
          color: kMapLayerStyle.groundDotColor,
        ),
      );

      await tester.pump(kMarkerAppearanceFadeDuration);
      await tester.pump();

      expect(find.byKey(const ValueKey(('leaving', 'a'))), findsNothing);
      expect(
        find.byType(MarkerOverlay),
        paintsExactlyCountTimes(#drawCircle, 0),
      );
    });

    testWidgets('a null publish while the marker list still stands is held, '
        'not read as a clear', (tester) async {
      final model = _modelOf(['a']);
      final projections = ValueNotifier<MarkerProjection?>(
        _coherent(model, [50, 60]),
      );
      addTearDown(projections.dispose);

      await tester.pumpWidget(_harness(model, projections));

      // The engine's delay slot had nothing from last tick to pair with (or
      // it has just been recreated): the markers are still there, so this
      // says nothing about content.
      projections.value = null;
      await tester.pump();

      expect(find.byKey(const ValueKey('a')), findsOneWidget);
      expect(find.byKey(const ValueKey(('leaving', 'a'))), findsNothing);
      expect(
        find.byType(MarkerOverlay),
        paints..circle(
          x: 50,
          y: 60,
          radius: kMapLayerStyle.groundDotRadiusPx,
          color: kMapLayerStyle.groundDotColor,
        ),
      );
    });

    testWidgets('an unpairable publish holds the marker live where an emptied '
        'list plus a null moves it into the leave fade', (tester) async {
      final model = _modelOf(['a']);
      final projections = ValueNotifier<MarkerProjection?>(
        _coherent(model, [50, 60]),
      );
      addTearDown(projections.dispose);

      await tester.pumpWidget(_harness(model, projections));

      // Positions for a points list this overlay never adopted -- the
      // structural one-tick staleness the frame-sync lock holds through.
      projections.value = MarkerProjection(
        Float64List.fromList([999, 999]),
        Float64List(2),
      );
      await tester.pump();

      expect(find.byKey(const ValueKey('a')), findsOneWidget);
      expect(find.byKey(const ValueKey(('leaving', 'a'))), findsNothing);

      projections.value = null;
      await tester.pumpWidget(_harness(emptyModel(), projections));

      expect(find.byKey(const ValueKey('a')), findsNothing);
      expect(find.byKey(const ValueKey(('leaving', 'a'))), findsOneWidget);
    });

    testWidgets('a null publish before anything has ever paired is a no-op', (
      tester,
    ) async {
      final projections = ValueNotifier<MarkerProjection?>(null);
      addTearDown(projections.dispose);

      // Mounting with a model but no coherent publish yet: nothing is on
      // screen, so nothing may be stamped as leaving either.
      await tester.pumpWidget(_harness(_modelOf(['a']), projections));

      expect(find.byKey(const ValueKey('a')), findsOneWidget);
      expect(find.byKey(const ValueKey(('leaving', 'a'))), findsNothing);
    });
  });

  group('MarkerOverlay leaving-marker ground tracking', () {
    const lat = 51.5;
    const lng = -0.1;
    const restPose = MapPose(
      lng: lng,
      lat: lat,
      zoom: 16,
      bearing: 0,
      pitch: 0,
    );

    /// The full-viewport ground quad a flat (pitch 0, bearing 0) camera at
    /// [pose]'s own target/zoom would publish -- a plain axis-aligned
    /// mercator box, scaled the same way the renderer's own world pixels are
    /// (`512 * 2^zoom`). Every pose this group drives stays flat, so this is
    /// exact rather than an approximation.
    MapViewQuad flatQuadFor(MapPose pose, Size size) {
      final worldSize = 512.0 * math.pow(2.0, pose.zoom);
      final halfWidthFraction = (size.width / 2) / worldSize;
      final halfHeightFraction = (size.height / 2) / worldSize;
      final mx = mercatorXFraction(pose.lng);
      final my = mercatorYFraction(pose.lat);
      ({double lat, double lng}) at(double dmx, double dmy) => (
        lat: latDegFromMercatorYFraction(my + dmy),
        lng: lngDegFromMercatorXFraction(mx + dmx),
      );
      final topLeft = at(-halfWidthFraction, -halfHeightFraction);
      final topRight = at(halfWidthFraction, -halfHeightFraction);
      final bottomLeft = at(-halfWidthFraction, halfHeightFraction);
      final bottomRight = at(halfWidthFraction, halfHeightFraction);
      return MapViewQuad(
        topLeftLng: topLeft.lng,
        topLeftLat: topLeft.lat,
        topRightLng: topRight.lng,
        topRightLat: topRight.lat,
        bottomLeftLng: bottomLeft.lng,
        bottomLeftLat: bottomLeft.lat,
        bottomRightLng: bottomRight.lng,
        bottomRightLat: bottomRight.lat,
      );
    }

    /// Mounts [before], then replaces it with an empty model so its single
    /// marker moves into the leave fade, and answers the rect that marker's
    /// card painted at. [camera] is re-read every paint, so a test can move it
    /// between pumps.
    Future<Rect> leavingCardRect(
      WidgetTester tester,
      MarkerCardRegistry registry,
      ValueNotifier<MarkerProjection?> projections,
      LiveCameraReader? camera,
    ) async {
      final before = _groundModel(['a'], lat: lat, lng: lng);
      projections.value = _coherent(before, [200, 200, 200, 200]);
      await tester.pumpWidget(
        _harness(
          before,
          projections,
          cardRegistry: registry,
          liveCamera: camera,
        ),
      );

      final after = MarkerOverlayModel(
        points: Float64List(0),
        entries: const [],
      );
      projections.value = _coherent(after, const []);
      await tester.pumpWidget(
        _harness(
          after,
          projections,
          cardRegistry: registry,
          liveCamera: camera,
        ),
      );
      return registry.painted.single.rect;
    }

    testWidgets('a fading card tracks a camera move instead of holding the '
        'offsets it froze', (tester) async {
      var pose = restPose;
      final registry = MarkerCardRegistry();
      final projections = ValueNotifier<MarkerProjection?>(null);
      addTearDown(projections.dispose);

      final atRest = await leavingCardRect(
        tester,
        registry,
        projections,
        () => MapView(pose, flatQuadFor(pose, _kSize)),
      );

      // The camera pans east; the marker's own ground position has not moved,
      // so its card must travel west across the screen with the ground.
      pose = const MapPose(
        lng: lng + 0.002,
        lat: lat,
        zoom: 16,
        bearing: 0,
        pitch: 0,
      );
      await tester.pump(kMarkerAppearanceFadeDuration ~/ 4);

      final moved = registry.painted.single.rect;
      expect(moved.left, lessThan(atRest.left));
      expect(moved.top, closeTo(atRest.top, 0.01));
    });

    testWidgets('a fading card with no live camera stays at the offsets it '
        'froze', (tester) async {
      final registry = MarkerCardRegistry();
      final projections = ValueNotifier<MarkerProjection?>(null);
      addTearDown(projections.dispose);

      final atRest = await leavingCardRect(tester, registry, projections, null);

      await tester.pump(kMarkerAppearanceFadeDuration ~/ 4);

      expect(registry.painted.single.rect, atRest);
    });
  });

  group('MarkerFlowDelegate geometry', () {
    testWidgets(
      'a card centres horizontally above its centroid, lifted by the float '
      'offset -- not above its seed',
      (tester) async {
        const entry = MarkerEntry(
          id: 'a',
          postId: 'a',
          seedIdx: 0,
          centroidIdx: 1,
          form: PhotoMarker(),
        );
        final model = MarkerOverlayModel(
          points: Float64List(4),
          entries: const [entry],
        );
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
          postId: 'a',
          seedIdx: 0,
          centroidIdx: 1,
          form: PhotoMarker(),
        );
        final model = MarkerOverlayModel(
          points: Float64List(4),
          entries: const [entry],
        );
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
          postId: 'a',
          seedIdx: 0,
          centroidIdx: 1,
          form: PhotoMarker(),
        );
        final model = MarkerOverlayModel(
          points: Float64List(4),
          entries: const [entry],
        );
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
        postId: 'a',
        seedIdx: 0,
        centroidIdx: 1,
        form: PhotoMarker(),
      );
      final model = MarkerOverlayModel(
        points: Float64List(4),
        entries: const [entry],
      );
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
          postId: 'a',
          seedIdx: 0,
          centroidIdx: 1,
          form: PhotoMarker(),
        );
        final model = MarkerOverlayModel(
          points: Float64List(4),
          entries: const [entry],
        );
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

  group('MarkerFlowDelegate card-rect publish', () {
    const form = TextMarker();
    final frame = cardFrameSizeFor(form);

    MarkerEntry entryAt(String id, int pairIndex, {String? postId}) =>
        MarkerEntry(
          id: id,
          postId: postId ?? id,
          seedIdx: pairIndex * 2,
          centroidIdx: pairIndex * 2 + 1,
          form: form,
        );

    /// A child sized exactly as the real card for [form] is, so a published
    /// rect's size is the tunable's and never this fixture's own number.
    Widget cardChild({Key? key, Color? color}) => Container(
      key: key,
      width: frame.width,
      height: frame.height,
      color: color,
    );

    /// The rect a card anchored at [anchor] draws at — the delegate's own
    /// placement rule, restated once here so each expectation derives from it.
    Rect rectAt(Offset anchor) => Rect.fromLTWH(
      anchor.dx - frame.width / 2,
      anchor.dy - frame.height - kMarkerCardFloatPx,
      frame.width,
      frame.height,
    );

    testWidgets(
      'a painted card publishes the exact rect it drew at, the cluster it '
      'stands for and the post it previews',
      (tester) async {
        final registry = MarkerCardRegistry();
        final model = MarkerOverlayModel(
          points: Float64List(4),
          entries: [entryAt('a', 0, postId: 'leader')],
        );
        const anchor = Offset(150, 200);
        final projections = ValueNotifier<Float64List?>(
          Float64List.fromList([0, 0, anchor.dx, anchor.dy]),
        );
        addTearDown(projections.dispose);
        final key = UniqueKey();

        await tester.pumpWidget(
          _flowHarness(model, projections, [
            cardChild(key: key),
          ], cardRegistry: registry),
        );

        final card = registry.painted.single;
        expect(card.clusterId, 'a');
        expect(card.postId, 'leader');
        expect(card.paintOrder, 0);
        expect(card.rect, rectAt(anchor));
        // The published rect is the drawn one, read back off the tree rather
        // than recomputed from the same formula.
        expect(tester.getTopLeft(find.byKey(key)), card.rect.topLeft);
        expect(tester.getBottomRight(find.byKey(key)), card.rect.bottomRight);
      },
    );

    testWidgets(
      'publish order is paint order: the card lowest on screen, which paints '
      'on top, is published last',
      (tester) async {
        final registry = MarkerCardRegistry();
        final model = MarkerOverlayModel(
          points: Float64List(8),
          entries: [entryAt('high', 0), entryAt('low', 1)],
        );
        final projections = ValueNotifier<Float64List?>(
          Float64List.fromList([0, 0, 100, 120, 0, 0, 300, 260]),
        );
        addTearDown(projections.dispose);

        await tester.pumpWidget(
          _flowHarness(model, projections, [
            cardChild(),
            cardChild(),
          ], cardRegistry: registry),
        );

        expect(registry.painted.map((c) => c.clusterId), ['high', 'low']);
        expect(registry.painted.map((c) => c.paintOrder), [0, 1]);
      },
    );

    testWidgets('a card culled past the anchor margin is not published', (
      tester,
    ) async {
      final registry = MarkerCardRegistry();
      final model = MarkerOverlayModel(
        points: Float64List(4),
        entries: [entryAt('a', 0)],
      );
      final beyond = -kMarkerCardCullMarginPx - 1;
      final projections = ValueNotifier<Float64List?>(
        Float64List.fromList([0, 0, beyond, 0]),
      );
      addTearDown(projections.dispose);

      await tester.pumpWidget(
        _flowHarness(model, projections, [cardChild()], cardRegistry: registry),
      );

      expect(registry.painted, isEmpty);
    });

    testWidgets(
      'a card the priority window has dimmed to its floor is still published '
      '— dimmed is visible, and visible is tappable',
      (tester) async {
        final registry = MarkerCardRegistry();
        final model = MarkerOverlayModel(
          points: Float64List(4),
          entries: [entryAt('a', 0)],
        );
        // High enough that the frame overhangs the window by more than the
        // whole falloff, which is exactly where the ramp reaches its floor.
        const anchor = Offset(200, 0);
        expect(
          priorityOpacityFor(form, anchor, _kSize),
          kMarkerFadeFloorOpacity,
          reason:
              'fixture must sit at the floor for this test to mean '
              'anything',
        );
        final projections = ValueNotifier<Float64List?>(
          Float64List.fromList([0, 0, anchor.dx, anchor.dy]),
        );
        addTearDown(projections.dispose);

        await tester.pumpWidget(
          _flowHarness(model, projections, [
            cardChild(),
          ], cardRegistry: registry),
        );

        expect(registry.painted.single.rect, rectAt(anchor));
      },
    );

    testWidgets(
      'a leaving card faded to nothing is neither painted nor published, '
      'while the live card beside it is both',
      (tester) async {
        final registry = MarkerCardRegistry();
        final model = MarkerOverlayModel(
          points: Float64List(4),
          entries: [entryAt('live', 0)],
        );
        const liveAnchor = Offset(120, 200);
        final leaving = [
          LeavingMarker(
            entry: entryAt('gone', 1),
            cardAnchor: const Offset(300, 200),
            seedAnchor: const Offset(300, 260),
            image: null,
            body: null,
            // Started a full fade duration before `now`, so its appearance
            // opacity has reached zero.
            start: Duration.zero,
          ),
        ];
        final projections = ValueNotifier<Float64List?>(
          Float64List.fromList([0, 0, liveAnchor.dx, liveAnchor.dy]),
        );
        addTearDown(projections.dispose);
        const goneColor = Color(0xFFFF0000);

        await tester.pumpWidget(
          _flowHarness(
            model,
            projections,
            [cardChild(), cardChild(color: goneColor)],
            cardRegistry: registry,
            leaving: leaving,
            now: () => kMarkerAppearanceFadeDuration,
          ),
        );

        expect(registry.painted.map((c) => c.clusterId), ['live']);
        expect(find.byType(Flow), isNot(paints..rect(color: goneColor)));
      },
    );

    testWidgets('a still-visible leaving card is published under its own '
        'retained post id', (tester) async {
      final registry = MarkerCardRegistry();
      final model = MarkerOverlayModel(
        points: Float64List(4),
        entries: const [],
      );
      const anchor = Offset(200, 200);
      final leaving = [
        LeavingMarker(
          entry: entryAt('gone', 0, postId: 'leader'),
          cardAnchor: anchor,
          seedAnchor: const Offset(200, 260),
          image: null,
          body: null,
          start: Duration.zero,
        ),
      ];
      final projections = ValueNotifier<Float64List?>(Float64List(4));
      addTearDown(projections.dispose);

      await tester.pumpWidget(
        _flowHarness(
          model,
          projections,
          [cardChild()],
          cardRegistry: registry,
          leaving: leaving,
          now: () => kMarkerAppearanceFadeDuration ~/ 2,
        ),
      );

      final card = registry.painted.single;
      expect(card.clusterId, 'gone');
      expect(card.postId, 'leader');
      expect(card.rect, rectAt(anchor));
    });

    testWidgets('a tick with no projections publishes nothing', (tester) async {
      final registry = MarkerCardRegistry();
      final model = MarkerOverlayModel(
        points: Float64List(4),
        entries: [entryAt('a', 0)],
      );
      final projections = ValueNotifier<Float64List?>(
        Float64List.fromList([0, 0, 150, 200]),
      );
      addTearDown(projections.dispose);

      await tester.pumpWidget(
        _flowHarness(model, projections, [cardChild()], cardRegistry: registry),
      );
      expect(registry.painted, hasLength(1));

      projections.value = null;
      await tester.pump();

      expect(registry.painted, isEmpty);
    });

    testWidgets('an overlay leaving the tree stops answering for its cards', (
      tester,
    ) async {
      final registry = MarkerCardRegistry();
      final model = MarkerOverlayModel(
        points: Float64List(4),
        entries: [entryAt('a', 0)],
      );
      final projections = ValueNotifier<MarkerProjection?>(
        _coherent(
          MarkerOverlayModel(
            points: Float64List(4),
            entries: [entryAt('a', 0)],
          ),
          [0, 0, 150, 200],
        ),
      );
      addTearDown(projections.dispose);

      await tester.pumpWidget(
        _harness(model, projections, cardRegistry: registry),
      );
      // Same points buffer identity as the publish above, so the overlay
      // adopts it and actually paints.
      projections.value = _coherent(model, [0, 0, 150, 200]);
      await tester.pump();
      expect(registry.painted, hasLength(1));

      await tester.pumpWidget(const SizedBox.shrink());

      expect(registry.painted, isEmpty);
    });
  });

  group('MarkerFlowDelegate.shouldRepaint/shouldRelayout', () {
    test(
      'the same model and projections need neither repaint nor relayout',
      () {
        final model = MarkerOverlayModel(
          points: Float64List(0),
          entries: const [],
        );
        final projections = ValueNotifier<Float64List?>(null);
        addTearDown(projections.dispose);
        final a = MarkerFlowDelegate(model: model, projections: projections);
        final b = MarkerFlowDelegate(model: model, projections: projections);

        expect(a.shouldRepaint(b), isFalse);
        expect(a.shouldRelayout(b), isFalse);
      },
    );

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
      final model = MarkerOverlayModel(
        points: Float64List(0),
        entries: const [],
      );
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
      final projections = ValueNotifier<MarkerProjection?>(null);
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
      'an entry whose bytes are present renders them inside its own card',
      (tester) async {
        final image = await tester.runAsync(() => _imageOfSize(20, 20));
        final model = MarkerOverlayModel(
          points: Float64List.fromList([0, 0, 50, 60]),
          entries: const [
            MarkerEntry(
              id: 'a',
              postId: 'a',
              seedIdx: 0,
              centroidIdx: 1,
              form: PhotoMarker(),
            ),
          ],
          photoImages: {'a': image!},
        );
        final projections = ValueNotifier<MarkerProjection?>(
          _coherent(model, [0, 0, 50, 60]),
        );
        addTearDown(projections.dispose);

        await tester.pumpWidget(_harness(model, projections));

        expect(
          find.descendant(
            of: find.byKey(const ValueKey('a')),
            matching: find.byType(RawImage),
          ),
          findsOneWidget,
        );
      },
    );
  });

  group('orderedPaintEntries depth order', () {
    MarkerEntry entryAt(String id, int pairIndex) => MarkerEntry(
      id: id,
      postId: id,
      seedIdx: pairIndex * 2,
      centroidIdx: pairIndex * 2 + 1,
      form: const PhotoMarker(),
    );

    test('ascending card-anchor screen-y -- lowest on screen paints last', () {
      final model = MarkerOverlayModel(
        points: Float64List(0),
        entries: [entryAt('a', 0), entryAt('b', 1), entryAt('c', 2)],
      );
      // Centroid y: a=300 (lowest on screen), b=100, c=200.
      final projections = Float64List.fromList([
        0, 0, 0, 300, // a: seed, centroid
        0, 0, 0, 100, // b
        0, 0, 0, 200, // c
      ]);

      final order = orderedPaintEntries(
        model,
        const [],
        projections,
        const {},
        Duration.zero,
      );

      expect(order.map((e) => e.id), ['b', 'c', 'a']);
    });

    test('a crossing mid-rotation swaps paint order', () {
      final model = MarkerOverlayModel(
        points: Float64List(0),
        entries: [entryAt('a', 0), entryAt('b', 1)],
      );
      final tick1 = Float64List.fromList([0, 0, 0, 100, 0, 0, 0, 300]);
      final tick2 = Float64List.fromList([0, 0, 0, 300, 0, 0, 0, 100]);

      final order1 = orderedPaintEntries(
        model,
        const [],
        tick1,
        const {},
        Duration.zero,
      );
      final order2 = orderedPaintEntries(
        model,
        const [],
        tick2,
        const {},
        Duration.zero,
      );

      expect(order1.map((e) => e.id), ['a', 'b']);
      expect(order2.map((e) => e.id), ['b', 'a']);
    });

    test('equal-y pairs keep insertion order rather than flapping', () {
      final model = MarkerOverlayModel(
        points: Float64List(0),
        entries: [entryAt('a', 0), entryAt('b', 1), entryAt('c', 2)],
      );
      final projections = Float64List.fromList([
        0,
        0,
        0,
        150,
        0,
        0,
        0,
        150,
        0,
        0,
        0,
        150,
      ]);

      final order = orderedPaintEntries(
        model,
        const [],
        projections,
        const {},
        Duration.zero,
      );

      expect(order.map((e) => e.id), ['a', 'b', 'c']);
    });

    test('an entry whose centroid never resolved this tick sorts last, since '
        'it never actually paints', () {
      final model = MarkerOverlayModel(
        points: Float64List(0),
        entries: [entryAt('a', 0), entryAt('b', 1)],
      );
      // 'b's centroid pair is past the end of this buffer.
      final projections = Float64List.fromList([0, 0, 0, 50]);

      final order = orderedPaintEntries(
        model,
        const [],
        projections,
        const {},
        Duration.zero,
      );

      expect(order.map((e) => e.id), ['a', 'b']);
      expect(order.last.cardAnchor, isNull);
    });

    test("childIndex addresses a live entry's own position in model.entries, "
        'independent of paint order', () {
      final model = MarkerOverlayModel(
        points: Float64List(0),
        entries: [entryAt('a', 0), entryAt('b', 1)],
      );
      final projections = Float64List.fromList([0, 0, 0, 300, 0, 0, 0, 100]);

      final order = orderedPaintEntries(
        model,
        const [],
        projections,
        const {},
        Duration.zero,
      );

      expect(order.firstWhere((e) => e.id == 'a').childIndex, 0);
      expect(order.firstWhere((e) => e.id == 'b').childIndex, 1);
    });

    test('appearanceOpacity is 1.0 for every entry when nothing is tracked as '
        'joining', () {
      final model = MarkerOverlayModel(
        points: Float64List(0),
        entries: [entryAt('a', 0)],
      );
      final projections = Float64List.fromList([0, 0, 0, 150]);

      final order = orderedPaintEntries(
        model,
        const [],
        projections,
        const {},
        Duration.zero,
      );

      expect(order.single.appearanceOpacity, 1.0);
    });

    test(
      "a tracked join id's appearanceOpacity comes from joinAppearanceOpacity",
      () {
        final model = MarkerOverlayModel(
          points: Float64List(0),
          entries: [entryAt('a', 0)],
        );
        final projections = Float64List.fromList([0, 0, 0, 150]);
        const start = Duration.zero;
        const now = Duration(milliseconds: 100);

        final order = orderedPaintEntries(model, const [], projections, {
          'a': start,
        }, now);

        expect(
          order.single.appearanceOpacity,
          joinAppearanceOpacity(start, now),
        );
      },
    );
  });

  group('priorityOpacityFor', () {
    const screenSize = Size(400, 1000);

    test('a null anchor (never resolved this tick) earns full opacity', () {
      expect(priorityOpacityFor(const PhotoMarker(), null, screenSize), 1.0);
    });

    test('zero overhang -- the frame sits fully inside the window -- earns '
        'full opacity', () {
      expect(
        priorityOpacityFor(
          const PhotoMarker(),
          const Offset(200, 300),
          screenSize,
        ),
        1.0,
      );
    });

    test(
      'partial overhang ramps linearly, pinned against a hand-computed value',
      () {
        // Frame top = 137 - 80 - 32 = 25; window top = 1000*0.1 = 100; overhang
        // = 75; falloff = 1000*0.15 = 150; opacity = 1 - 0.85*(75/150) = 0.575.
        expect(
          priorityOpacityFor(
            const PhotoMarker(),
            const Offset(200, 137),
            screenSize,
          ),
          closeTo(0.575, 1e-9),
        );
      },
    );

    test('overhang at or past the falloff distance floors at the tunable', () {
      // Frame top = 12 - 80 - 32 = -100; overhang = 100 - (-100) = 200 >= 150.
      expect(
        priorityOpacityFor(
          const PhotoMarker(),
          const Offset(200, 12),
          screenSize,
        ),
        kMarkerFadeFloorOpacity,
      );
    });

    test('opacity changes continuously (no jump) as the anchor drifts', () {
      final a = priorityOpacityFor(
        const PhotoMarker(),
        const Offset(200, 137),
        screenSize,
      );
      final b = priorityOpacityFor(
        const PhotoMarker(),
        const Offset(200, 127),
        screenSize,
      );

      // 10px further overhang -> 0.85 * (10/150) less opacity.
      expect(a - b, closeTo(0.85 * (10 / 150), 1e-9));
    });

    test('bypass earns full opacity regardless of overhang', () {
      expect(
        priorityOpacityFor(
          const PhotoMarker(),
          const Offset(200, 12),
          screenSize,
          bypass: true,
        ),
        1.0,
      );
    });
  });

  group('orderedPaintEntries focalId', () {
    MarkerEntry entryAt(String id, int pairIndex) => MarkerEntry(
      id: id,
      postId: id,
      seedIdx: pairIndex * 2,
      centroidIdx: pairIndex * 2 + 1,
      form: const PhotoMarker(),
    );

    // Screen-y: a=300 (naturally paints last/on top already), b=100
    // (naturally paints first/under), c=200 (middle) — natural order is
    // [b, c, a].
    final model = MarkerOverlayModel(
      points: Float64List(0),
      entries: [entryAt('a', 0), entryAt('b', 1), entryAt('c', 2)],
    );
    final projections = Float64List.fromList([
      0, 0, 0, 300, // a
      0, 0, 0, 100, // b
      0, 0, 0, 200, // c
    ]);
    List<String> orderIds({String? focalId}) => orderedPaintEntries(
      model,
      const [],
      projections,
      const {},
      Duration.zero,
      focalId: focalId,
    ).map((e) => e.id).toList();

    test('a null focalId is plain y-order', () {
      expect(orderIds(), ['b', 'c', 'a']);
    });

    test('the focal entry sorts last (paints on top) even though it would '
        'naturally paint under both its neighbours', () {
      expect(orderIds(focalId: 'b'), ['c', 'a', 'b']);
    });

    test('a focalId matching nothing this tick is a no-op', () {
      expect(orderIds(focalId: 'nope'), ['b', 'c', 'a']);
    });

    test('the elevation restores to plain y-order once focalId goes null '
        'again', () {
      expect(orderIds(focalId: 'b'), ['c', 'a', 'b']);
      expect(orderIds(), ['b', 'c', 'a']);
    });
  });

  group('joinAppearanceOpacity', () {
    test('a null start (not tracked as joining) is always fully opaque', () {
      expect(joinAppearanceOpacity(null, Duration.zero), 1.0);
      expect(joinAppearanceOpacity(null, const Duration(days: 1)), 1.0);
    });

    test('opacity is zero the instant start is recorded', () {
      const start = Duration(seconds: 5);
      expect(joinAppearanceOpacity(start, start), 0.0);
    });

    test('opacity reaches 1.0 once the fade duration has fully elapsed', () {
      const start = Duration.zero;
      expect(joinAppearanceOpacity(start, kMarkerAppearanceFadeDuration), 1.0);
      expect(
        joinAppearanceOpacity(start, kMarkerAppearanceFadeDuration * 2),
        1.0,
      );
    });

    test('mid-fade opacity follows the ease-out curve', () {
      const start = Duration.zero;
      final half = kMarkerAppearanceFadeDuration ~/ 2;

      expect(joinAppearanceOpacity(start, half), Curves.easeOut.transform(0.5));
    });

    test('now before start clamps to zero rather than going negative', () {
      const start = Duration(seconds: 10);

      expect(
        joinAppearanceOpacity(start, start - const Duration(milliseconds: 1)),
        0.0,
      );
    });
  });

  group('leaveAppearanceOpacity', () {
    test('opacity is 1.0 the instant start (the leave tick) is recorded', () {
      const start = Duration(seconds: 5);
      expect(leaveAppearanceOpacity(start, start), 1.0);
    });

    test('opacity reaches 0.0 once the fade duration has fully elapsed', () {
      const start = Duration.zero;
      expect(leaveAppearanceOpacity(start, kMarkerAppearanceFadeDuration), 0.0);
      expect(
        leaveAppearanceOpacity(start, kMarkerAppearanceFadeDuration * 2),
        0.0,
      );
    });

    test('mid-fade opacity follows the ease-in curve', () {
      const start = Duration.zero;
      final half = kMarkerAppearanceFadeDuration ~/ 2;

      expect(
        leaveAppearanceOpacity(start, half),
        1.0 - Curves.easeIn.transform(0.5),
      );
    });
  });

  group('MarkerGroundPainter depth order (widget-level)', () {
    testWidgets(
      'paints the marker with the larger card-anchor y last, on top of the '
      'other, and swaps when a later tick crosses them',
      (tester) async {
        final model = MarkerOverlayModel(
          points: Float64List(0),
          entries: const [
            MarkerEntry(
              id: 'a',
              postId: 'a',
              seedIdx: 0,
              centroidIdx: 1,
              form: PhotoMarker(),
            ),
            MarkerEntry(
              id: 'b',
              postId: 'b',
              seedIdx: 2,
              centroidIdx: 3,
              form: PhotoMarker(),
            ),
          ],
        );
        // Centroids held well clear of the priority window's edges (both
        // within [142, 287] for an 80x80 frame on a 300-tall canvas) so
        // opacity stays 1.0 -- depth order is this test's only concern.
        final projections = ValueNotifier<MarkerProjection?>(
          _coherent(model, [50, 290, 50, 200, 350, 290, 350, 250]),
        );
        addTearDown(projections.dispose);

        await tester.pumpWidget(_harness(model, projections));

        expect(
          find.byType(MarkerOverlay),
          paints
            ..circle(x: 50, y: 290, radius: kMapLayerStyle.groundDotRadiusPx)
            ..circle(x: 350, y: 290, radius: kMapLayerStyle.groundDotRadiusPx),
        );

        // Swap centroid y's -- b now nearer than a.
        projections.value = _coherent(model, [
          50,
          290,
          50,
          260,
          350,
          290,
          350,
          180,
        ]);
        await tester.pump();

        expect(
          find.byType(MarkerOverlay),
          paints
            ..circle(x: 350, y: 290, radius: kMapLayerStyle.groundDotRadiusPx)
            ..circle(x: 50, y: 290, radius: kMapLayerStyle.groundDotRadiusPx),
        );
      },
    );
  });

  group('MarkerOverlay appearance fade', () {
    testWidgets(
      'a newly joined marker fades its dot in from zero opacity, reaching '
      'full opacity once the appearance duration elapses',
      (tester) async {
        final projections = ValueNotifier<MarkerProjection?>(null);
        addTearDown(projections.dispose);
        final before = MarkerOverlayModel(
          points: Float64List(4),
          entries: const [],
        );
        await tester.pumpWidget(_harness(before, projections));

        const entry = MarkerEntry(
          id: 'a',
          postId: 'a',
          seedIdx: 0,
          centroidIdx: 1,
          form: PhotoMarker(),
        );
        final after = MarkerOverlayModel(
          points: Float64List(4),
          entries: const [entry],
        );
        projections.value = _coherent(after, [200, 280, 200, 200]);
        await tester.pumpWidget(_harness(after, projections));

        expect(
          find.byType(MarkerOverlay),
          paints..circle(
            x: 200,
            y: 280,
            radius: kMapLayerStyle.groundDotRadiusPx,
            color: kMapLayerStyle.groundDotColor.withValues(alpha: 0),
          ),
        );

        await tester.pump(kMarkerAppearanceFadeDuration);

        expect(
          find.byType(MarkerOverlay),
          paints..circle(
            x: 200,
            y: 280,
            radius: kMapLayerStyle.groundDotRadiusPx,
            color: kMapLayerStyle.groundDotColor,
          ),
        );
      },
    );

    testWidgets(
      'a leaving marker keeps painting its retained bitmap reference, '
      'unaffected by the live map moving on to a different marker, '
      'then drops once its fade completes',
      (tester) async {
        final imageOld = await tester.runAsync(() => _imageOfSize(20, 20));
        final imageNew = await tester.runAsync(() => _imageOfSize(24, 24));
        final projections = ValueNotifier<MarkerProjection?>(null);
        addTearDown(projections.dispose);

        const leavingEntry = MarkerEntry(
          id: 'a',
          postId: 'a',
          seedIdx: 0,
          centroidIdx: 1,
          form: PhotoMarker(),
        );
        final before = MarkerOverlayModel(
          points: Float64List(4),
          entries: const [leavingEntry],
          photoImages: {'a': imageOld!},
        );
        projections.value = _coherent(before, [200, 280, 200, 200]);
        await tester.pumpWidget(_harness(before, projections));

        // 'a' leaves and its bytes go with it; 'b' joins carrying its own --
        // exactly the handover a still-fading leave must survive.
        const joiningEntry = MarkerEntry(
          id: 'b',
          postId: 'b',
          seedIdx: 0,
          centroidIdx: 1,
          form: PhotoMarker(),
        );
        final after = MarkerOverlayModel(
          points: Float64List(4),
          entries: const [joiningEntry],
          photoImages: {'b': imageNew!},
        );
        projections.value = _coherent(after, [200, 280, 200, 200]);
        await tester.pumpWidget(_harness(after, projections));

        final leavingImage = tester.widget<RawImage>(
          find.descendant(
            of: find.byKey(const ValueKey(('leaving', 'a'))),
            matching: find.byType(RawImage),
          ),
        );
        expect(leavingImage.image, same(imageOld));

        await tester.pump(kMarkerAppearanceFadeDuration);
        await tester.pump();

        expect(find.byKey(const ValueKey(('leaving', 'a'))), findsNothing);
      },
    );

    testWidgets(
      'a leaving TextMarker keeps painting its retained body, unaffected by '
      'the live map dropping it from cardBodies entirely',
      (tester) async {
        final projections = ValueNotifier<MarkerProjection?>(null);
        addTearDown(projections.dispose);

        const leavingEntry = MarkerEntry(
          id: 'a',
          postId: 'a',
          seedIdx: 0,
          centroidIdx: 1,
          form: TextMarker(),
        );
        final before = MarkerOverlayModel(
          points: Float64List(4),
          entries: const [leavingEntry],
          cardBodies: const {'a': 'old body'},
        );
        projections.value = _coherent(before, [200, 280, 200, 200]);
        await tester.pumpWidget(_harness(before, projections));

        // 'a' leaves and its body goes with it -- the model's own map no
        // longer carries the id at all, exactly as a real selection change
        // would drop it once the post leaves the point set.
        const joiningEntry = MarkerEntry(
          id: 'b',
          postId: 'b',
          seedIdx: 0,
          centroidIdx: 1,
          form: TextMarker(),
        );
        final after = MarkerOverlayModel(
          points: Float64List(4),
          entries: const [joiningEntry],
          cardBodies: const {'b': 'new body'},
        );
        projections.value = _coherent(after, [200, 280, 200, 200]);
        await tester.pumpWidget(_harness(after, projections));

        expect(
          find.descendant(
            of: find.byKey(const ValueKey(('leaving', 'a'))),
            matching: find.text('old body'),
          ),
          findsOneWidget,
        );

        await tester.pump(kMarkerAppearanceFadeDuration);
        await tester.pump();

        expect(find.byKey(const ValueKey(('leaving', 'a'))), findsNothing);
      },
    );

    testWidgets(
      'the fade driver settles and stops requesting frames once every fade '
      'completes',
      (tester) async {
        final projections = ValueNotifier<MarkerProjection?>(null);
        addTearDown(projections.dispose);
        final before = MarkerOverlayModel(
          points: Float64List(4),
          entries: const [],
        );
        await tester.pumpWidget(_harness(before, projections));

        const entry = MarkerEntry(
          id: 'a',
          postId: 'a',
          seedIdx: 0,
          centroidIdx: 1,
          form: PhotoMarker(),
        );
        final after = MarkerOverlayModel(
          points: Float64List(4),
          entries: const [entry],
        );
        projections.value = _coherent(after, [0, 0, 100, 100]);
        await tester.pumpWidget(_harness(after, projections));

        await tester.pumpAndSettle();

        expect(tester.binding.hasScheduledFrame, isFalse);
      },
    );

    testWidgets(
      'combined opacity -- appearance times priority -- reaches the ground '
      'painter for a marker fading in near a dimmed edge',
      (tester) async {
        final projections = ValueNotifier<MarkerProjection?>(null);
        addTearDown(projections.dispose);
        final before = MarkerOverlayModel(
          points: Float64List(4),
          entries: const [],
        );
        await tester.pumpWidget(_harness(before, projections));

        const entry = MarkerEntry(
          id: 'a',
          postId: 'a',
          seedIdx: 0,
          centroidIdx: 1,
          form: TextMarker(),
        );
        final after = MarkerOverlayModel(
          points: Float64List(4),
          entries: const [entry],
        );
        projections.value = _coherent(after, [200, 300, 200, 82]);
        await tester.pumpWidget(_harness(after, projections));

        await tester.pump(kMarkerAppearanceFadeDuration ~/ 2);

        final appearance = Curves.easeOut.transform(0.5);
        final priority = priorityOpacityFor(
          entry.form,
          const Offset(200, 82),
          _kSize,
        );
        final expected = appearance * priority;

        expect(
          find.byType(MarkerOverlay),
          paints..circle(
            x: 200,
            y: 300,
            radius: kMapLayerStyle.groundDotRadiusPx,
            color: kMapLayerStyle.groundDotColor.withValues(
              alpha: kMapLayerStyle.groundDotColor.a * expected,
            ),
          ),
        );
      },
    );
  });

  group('MarkerOverlay fade driver reuse across activations', () {
    testWidgets(
      'the fade driver survives repeated activate/settle cycles -- a second '
      'join or leave after an earlier one has fully settled must not throw',
      (tester) async {
        // Disposed explicitly at the end of the test body, not via
        // addTearDown -- the end-of-test invariant check for a leaked
        // SemanticsHandle runs before addTearDown callbacks fire.
        final semantics = tester.ensureSemantics();

        final projections = ValueNotifier<MarkerProjection?>(null);
        addTearDown(projections.dispose);

        const a = MarkerEntry(
          id: 'a',
          postId: 'a',
          seedIdx: 0,
          centroidIdx: 1,
          form: PhotoMarker(),
        );
        const b = MarkerEntry(
          id: 'b',
          postId: 'b',
          seedIdx: 0,
          centroidIdx: 1,
          form: PhotoMarker(),
        );
        const c = MarkerEntry(
          id: 'c',
          postId: 'c',
          seedIdx: 0,
          centroidIdx: 1,
          form: PhotoMarker(),
        );

        final empty = MarkerOverlayModel(
          points: Float64List(4),
          entries: const [],
        );
        final withA = MarkerOverlayModel(
          points: Float64List(4),
          entries: const [a],
        );
        final withB = MarkerOverlayModel(
          points: Float64List(4),
          entries: const [b],
        );
        final withC = MarkerOverlayModel(
          points: Float64List(4),
          entries: const [c],
        );

        // Cycle 1: 'a' joins (first ticker activation), then settles fully.
        await tester.pumpWidget(_harness(empty, projections));
        projections.value = _coherent(withA, [200, 280, 200, 200]);
        await tester.pumpWidget(_harness(withA, projections));
        expect(tester.takeException(), isNull);
        await tester.pump(kMarkerAppearanceFadeDuration);
        await tester.pump();
        expect(tester.takeException(), isNull);
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);

        // Cycle 2: 'a' leaves and 'b' joins in the same model swap (second
        // ticker activation) -- this is the reactivation that throws under
        // the per-activation-createTicker bug.
        projections.value = _coherent(withB, [200, 280, 200, 200]);
        await tester.pumpWidget(_harness(withB, projections));
        expect(tester.takeException(), isNull);
        await tester.pump(kMarkerAppearanceFadeDuration);
        await tester.pump();
        expect(tester.takeException(), isNull);
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);

        // Cycle 3: once more, to prove this isn't merely a one-time-reuse
        // fix (i.e. a third activation is exercised too, not just a second).
        projections.value = _coherent(withC, [200, 280, 200, 200]);
        await tester.pumpWidget(_harness(withC, projections));
        expect(tester.takeException(), isNull);
        await tester.pump(kMarkerAppearanceFadeDuration);
        await tester.pump();
        expect(tester.takeException(), isNull);
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);

        semantics.dispose();
      },
    );
  });

  group('worstParityPx', () {
    const lat = 51.5;
    const lng = -0.1;

    /// A flat camera's own ground quad over [_kSize], and the solver fitted
    /// to it — the same pair the overlay builds each paint.
    GroundToScreen solverAt(double zoom) {
      final worldSize = 512.0 * math.pow(2.0, zoom);
      final halfW = (_kSize.width / 2) / worldSize;
      final halfH = (_kSize.height / 2) / worldSize;
      final mx = mercatorXFraction(lng);
      final my = mercatorYFraction(lat);
      return GroundToScreen.fromViewQuad(
        [
          (mx: mx - halfW, my: my - halfH),
          (mx: mx + halfW, my: my - halfH),
          (mx: mx - halfW, my: my + halfH),
          (mx: mx + halfW, my: my + halfH),
        ],
        width: _kSize.width,
        height: _kSize.height,
      )!;
    }

    /// [model]'s own ground points projected through [solver], laid out as
    /// the engine's positions buffer — one (x, y) pair per point index.
    Float64List engineBufferFor(
      MarkerOverlayModel model,
      GroundToScreen solver, {
      double offsetPx = 0,
    }) {
      final out = Float64List(model.points.length);
      for (var i = 0; i * 2 + 1 < model.points.length; i++) {
        final point = solver.project(
          mercatorXFraction(model.points[i * 2]),
          mercatorYFraction(model.points[i * 2 + 1]),
        )!;
        out[i * 2] = point.sx + offsetPx;
        out[i * 2 + 1] = point.sy;
      }
      return out;
    }

    test('is zero when the engine and the solver agree', () {
      final model = _groundModel(['a', 'b'], lat: lat, lng: lng);
      final solver = solverAt(16);

      expect(
        worstParityPx(model, engineBufferFor(model, solver), solver),
        lessThan(0.001),
      );
    });

    test('reports the gap when the engine positions are displaced', () {
      const displacementPx = 3.5;
      final model = _groundModel(['a', 'b'], lat: lat, lng: lng);
      final solver = solverAt(16);

      expect(
        worstParityPx(
          model,
          engineBufferFor(model, solver, offsetPx: displacementPx),
          solver,
        ),
        closeTo(displacementPx, 0.001),
      );
    });

    test('samples at most kParitySampleMarkers entries', () {
      final ids = [
        for (var i = 0; i < kParitySampleMarkers * 4; i++) 'seed-$i',
      ];
      final model = _groundModel(ids, lat: lat, lng: lng);
      final solver = solverAt(16);
      final engine = engineBufferFor(model, solver);
      // Displace an entry the stride steps straight over: a sampler that
      // walked every entry would find it, and one that samples cannot.
      engine[model.entries[1].centroidIdx * 2] += 50;

      expect(worstParityPx(model, engine, solver), lessThan(0.001));
    });

    test('answers zero for a model with no markers', () {
      expect(
        worstParityPx(MarkerOverlayModel.empty, Float64List(0), solverAt(16)),
        0,
      );
    });
  });
}
