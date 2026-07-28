import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:geo_social/features/map/ui/marker/connector_elbow.dart';
import 'package:geo_social/features/map/ui/marker/marker_style.dart';

/// A stand-in for the camera's own inverse projection: linear, so an emitted
/// coordinate reads back as the screen position it was taken from and the
/// assertions stay about placement rather than about Mercator.
({double lat, double lng})? _fakeUnproject(double sx, double sy) =>
    (lat: -sy / 100.0, lng: sx / 100.0);

/// A pitch-free stand-in: the renderer scales point symbols by their depth, and
/// at zero pitch every symbol shares one depth so the factor is exactly 1.
double _noPerspectiveScale(double sy) => 1.0;

/// [v] turned [turns] quarter-circles clockwise, mirroring what the renderer
/// does to a rotated icon's offset — so a test can undo it and check the screen
/// vector that survives.
ui.Offset _turnClockwise(ui.Offset v, int turns) => switch (turns % 4) {
  0 => v,
  1 => ui.Offset(-v.dy, v.dx),
  2 => ui.Offset(-v.dx, -v.dy),
  _ => ui.Offset(v.dy, -v.dx),
};

ui.Offset _screenOf(Map<String, dynamic> feature) {
  final coords = feature['geometry']['coordinates'] as List;
  return ui.Offset(
    (coords[0] as double) * 100.0,
    -(coords[1] as double) * 100.0,
  );
}

void main() {
  // A short bucket ladder and two turn radii, pinned so the counts below state
  // library sizes rather than inheriting whatever the design currently ships.
  const style = MarkerStyle(
    cornerRadiusPx: 8,
    connectorStrokeWidthPx: 4,
    connectorCornerRadiusPx: 10,
    connectorTightCornerRadiusPx: 4,
    connectorAlignmentEpsilonPx: 2,
    connectorCornerClearancePx: 2,
    connectorMinRunPx: 4,
    connectorRunBucketPx: 8.0,
    connectorMaxRunPx: 32.0,
  );

  // The same values with a ladder long enough that the runs below each come
  // from a single strip, so the feature counts state the shape rather than how
  // many strips it took to reach.
  const emitStyle = MarkerStyle(
    cornerRadiusPx: 8,
    connectorStrokeWidthPx: 4,
    connectorCornerRadiusPx: 10,
    connectorTightCornerRadiusPx: 4,
    connectorAlignmentEpsilonPx: 2,
    connectorCornerClearancePx: 2,
    connectorMinRunPx: 4,
    connectorRunBucketPx: 8.0,
    connectorMaxRunPx: 320.0,
  );

  const frameSize = ui.Size(80, 60);

  group('image names', () {
    test('runs name their bucket, so equal-length runs share an image', () {
      expect(connectorRunImageName(48), 'connector-run-48');
      expect(connectorRunImageName(48), connectorRunImageName(48));
    });

    test('corners name their radius, one image per rung of the ladder', () {
      expect(connectorCornerImageName(10), 'connector-corner-10');
      expect(connectorCornerImageName(4), isNot(connectorCornerImageName(10)));
    });
  });

  group('run quantisation', () {
    test('rounds up onto the ladder, never down', () {
      // Rounding up spills the excess into a corner arc or under the card,
      // where a solid strip of the same colour is invisible; rounding down
      // would leave a visible gap at a turn.
      expect(quantiseRunLength(9, bucketsPx: style.connectorRunBucketsPx), 16);
      expect(quantiseRunLength(16, bucketsPx: style.connectorRunBucketsPx), 16);
    });

    test('never resolves to a zero-length strip', () {
      expect(
        quantiseRunLength(0, bucketsPx: style.connectorRunBucketsPx),
        style.connectorRunBucketsPx.first,
      );
    });

    test('is graded finely enough that the overshoot cannot be seen', () {
      // The strip is centred on its run, so the excess shows half at each end
      // — past the ground point at one, into the corner arc at the other. Two
      // pixels of granularity puts that under a logical pixel either side.
      expect(kMarkerStyle.connectorRunBucketPx, lessThanOrEqualTo(2.0));
      final buckets = kMarkerStyle.connectorRunBucketsPx;
      for (var i = 1; i < buckets.length; i++) {
        expect(
          buckets[i] - buckets[i - 1],
          closeTo(kMarkerStyle.connectorRunBucketPx, 1e-9),
          reason: 'the ladder must be uniform, so error does not grow with run',
        );
      }
      expect(buckets.last, kMarkerStyle.connectorMaxRunPx);
    });
  });

  group('the registerable set', () {
    test('is one corner per radius, the pointer, and a strip per bucket', () {
      final names = connectorImageNames(style: style);
      expect(names, contains(connectorCornerImageName(10)));
      expect(names, contains(connectorCornerImageName(4)));
      expect(names, contains(kConnectorTriangleImage));
      expect(names.where((n) => n.startsWith('connector-run-')), [
        'connector-run-8',
        'connector-run-16',
        'connector-run-24',
        'connector-run-32',
      ]);
    });

    test('the shipped library stays within its resident memory budget', () {
      // Registered images are never freed, so the library is resident for the
      // session and its cost is the real constraint on how finely runs can be
      // graded. Strips are the whole of it; the corners and pointer are noise.
      const pixelRatio = 3.0;
      final bytes = kMarkerStyle.connectorRunBucketsPx.fold<double>(
        0,
        (total, length) =>
            total +
            (kMarkerStyle.connectorStrokeWidthPx * pixelRatio).ceilToDouble() *
                (length * pixelRatio).ceilToDouble() *
                4,
      );
      expect(bytes, lessThan(4 * 1024 * 1024));
    });

    test('the composed set registers exactly the names features ask for', () {
      // A strip registered under a name nothing references draws nothing, and
      // does it silently.
      TestWidgetsFlutterBinding.ensureInitialized();
      return expectLater(
        composeConnectorImageSet(
          style: style,
        ).then((set) => set.map((i) => i.name).toList()),
        completion(connectorImageNames(style: style)),
      );
    });
  });

  group('a run longer than the longest strip', () {
    // Nothing bounds how long a connector can be, so the library's longest
    // strip cannot bound it either. A long run is laid from several strips
    // butted end to end — solid rectangles of one colour, so the joins do not
    // show. The alternative is a run that silently draws short.
    final features = connectorFeatures(
      seedId: 'seed-1',
      groundScreen: (sx: 160, sy: 700),
      cardScreen: (sx: 160, sy: 280),
      cardAnchorLat: 51.6,
      cardAnchorLng: -0.13,
      frameSize: frameSize,
      sortKey: 400,
      unproject: _fakeUnproject,
      symbolPerspectiveScale: _noPerspectiveScale,
      // Longest strip is 32px against a 420px drop.
      style: style,
    );

    test('is drawn from several strips rather than falling short', () {
      final runs = features
          .where(
            (f) => (f['properties']['iconImage'] as String).startsWith(
              'connector-run-',
            ),
          )
          .toList();
      expect(runs.length, greaterThan(1));
    });

    test('the strips together span the whole run', () {
      final lengths = [
        for (final f in features)
          if ((f['properties']['iconImage'] as String).startsWith(
            'connector-run-',
          ))
            double.parse(
              (f['properties']['iconImage'] as String).split('-').last,
            ),
      ];
      // Straight down from the card's bottom edge to the ground point.
      expect(lengths.reduce((a, b) => a + b), greaterThanOrEqualTo(420.0));
    });

    test('every strip names an image the library actually registers', () {
      final registered = connectorImageNames(style: style).toSet();
      for (final f in features) {
        expect(registered, contains(f['properties']['iconImage']));
      }
    });
  });

  group('features', () {
    // Card rect left 120, right 200, top 220, bottom 280. The ground point lies
    // beyond both the bottom and the left edge; the bottom attachment is the
    // closer of the two and leaves room for the full stepped shape.
    final features = connectorFeatures(
      seedId: 'seed-1',
      groundScreen: (sx: 100, sy: 400),
      cardScreen: (sx: 160, sy: 280),
      cardAnchorLat: 51.6,
      cardAnchorLng: -0.13,
      frameSize: frameSize,
      sortKey: 400,
      unproject: _fakeUnproject,
      symbolPerspectiveScale: _noPerspectiveScale,
      style: emitStyle,
    );

    test('one feature per drawn piece', () {
      // Three runs and two corners for the step, plus the pointer.
      expect(features, hasLength(6));
    });

    test('the pointer rides on the card\'s own coordinate', () {
      // Not its own coordinate, unlike every other piece. Sharing the card's
      // anchor is what makes the renderer scale its offset by the same depth
      // ratio it scales the card by, so it stays on the edge.
      expect(
        features.first['properties']['iconImage'],
        kConnectorTriangleImage,
      );
      expect(features.first['geometry']['coordinates'], [-0.13, 51.6]);
    });

    test('the pointer offset is in the card\'s composed pixels', () {
      // Card rect left 120, right 200, bottom 280; the usable bottom span is
      // x 130..190, so the dot at x 100 clamps the attachment to 130 — thirty
      // left of the card's centre. The y component is the protrusion, measured
      // down from the foot, which the layer's own translate then lifts.
      expect(features.first['properties']['iconOffset'], [-30.0, 4.0]);
    });

    test('a side pointer has its offset turned back by its own rotation', () {
      // A dot out to the right attaches to the right edge, where the image is
      // rotated 270 degrees. Left as a screen vector the renderer would rotate
      // it a quarter turn and land the pointer inside the card, behind it.
      final side = connectorFeatures(
        seedId: 'seed-1',
        groundScreen: (sx: 400, sy: 250),
        cardScreen: (sx: 160, sy: 280),
        cardAnchorLat: 51.6,
        cardAnchorLng: -0.13,
        frameSize: frameSize,
        sortKey: 400,
        unproject: _fakeUnproject,
        symbolPerspectiveScale: _noPerspectiveScale,
        style: emitStyle,
      );
      expect(side.first['properties']['iconRotate'], 270);
      final offset = (side.first['properties']['iconOffset'] as List)
          .cast<double>();
      // Turning it back by 270 degrees must restore the screen vector: the
      // attachment is on the right edge, 40 right of centre, plus a protrusion.
      final restored = _turnClockwise(ui.Offset(offset[0], offset[1]), 3);
      expect(restored.dx, closeTo(44, 0.001));
    });

    test('only the pointer carries an icon offset', () {
      // An offset is scaled by the renderer under pitch, which is exactly what
      // the pointer wants and exactly what every other piece must avoid — they
      // name their own coordinate instead so there is nothing to scale.
      for (final f in features.skip(1)) {
        expect(f['properties'].containsKey('iconOffset'), isFalse);
      }
    });

    test('every piece names a coordinate of its own', () {
      final coords = {
        for (final f in features) f['geometry']['coordinates'].toString(),
      };
      expect(coords, hasLength(features.length));
    });

    test('the last strip reaches the ground point exactly', () {
      // A coordinate names a piece's centre, so the end is half the *drawn*
      // length away — and the drawn length is what the image name states, not
      // the true run, since the rounding excess is pushed off the hidden end.
      final last = features.last;
      final drawn = double.parse(
        (last['properties']['iconImage'] as String).split('-').last,
      );
      expect(_screenOf(last).dy + drawn / 2, closeTo(400, 0.001));
    });

    test("every piece carries the marker's sort key, so they draw as one", () {
      for (final f in features) {
        expect(f['properties']['sortKey'], 400);
      }
    });

    test('every piece carries the seed id, so culling groups them', () {
      // Sort key orders; it cannot identify, since two markers at the same
      // screen depth would share one.
      for (final f in features) {
        expect(f['properties']['seedId'], 'seed-1');
      }
    });

    test('runs reference a bucketed strip and corners their radius', () {
      final images = [
        for (final f in features) f['properties']['iconImage'] as String,
      ];
      expect(
        images.where((i) => i.startsWith('connector-corner-')),
        hasLength(2),
      );
      expect(images.where((i) => i.startsWith('connector-run-')), hasLength(3));
    });

    test('the horizontal run is the strip turned a quarter turn', () {
      final rotations = [
        for (final f in features)
          if ((f['properties']['iconImage'] as String).startsWith(
            'connector-run-',
          ))
            f['properties']['iconRotate'],
      ];
      expect(rotations.where((r) => r == 90), hasLength(1));
      expect(rotations.where((r) => r == 0), hasLength(2));
    });

    test('no run ever references a zero-length strip', () {
      for (final f in features) {
        expect(f['properties']['iconImage'], isNot('connector-run-0'));
      }
    });

    test('a square-on ground point emits the pointer and one run', () {
      final straight = connectorFeatures(
        seedId: 'seed-1',
        groundScreen: (sx: 100, sy: 400),
        cardScreen: (sx: 101, sy: 280),
        cardAnchorLat: 51.6,
        cardAnchorLng: -0.13,
        frameSize: frameSize,
        sortKey: 400,
        unproject: _fakeUnproject,
        symbolPerspectiveScale: _noPerspectiveScale,
        style: emitStyle,
      );
      expect(straight, hasLength(2));
      expect(
        straight.last['properties']['iconImage'],
        startsWith('connector-run-'),
      );
    });

    test('a card over its own ground point emits nothing', () {
      expect(
        connectorFeatures(
          seedId: 'seed-1',
          groundScreen: (sx: 160, sy: 250),
          cardScreen: (sx: 160, sy: 280),
          cardAnchorLat: 51.6,
          cardAnchorLng: -0.13,
          frameSize: frameSize,
          sortKey: 400,
          unproject: _fakeUnproject,
          symbolPerspectiveScale: _noPerspectiveScale,
          style: emitStyle,
        ),
        isEmpty,
      );
    });
  });

  group('emission divisor', () {
    // The renderer re-scales the pointer's stored offset by its own depth
    // ratio on one platform (iOS) and draws it 1:1 on the other (Android) —
    // measured, connector-arrow-offset-spec.md §3. [emissionDivisor] is
    // whichever of those the caller states, and the drawn point (the emitted
    // offset, turned back by its own rotation, then re-scaled by the same
    // factor the divisor claims to cancel) must land on the geometry's own
    // screen-pixel vector regardless of which divisor produced it.
    const cardScale = 1.4;
    double fixedScale(double sy) => cardScale;
    const card = ui.Offset(160, 280);
    const cardScreen = (sx: 160.0, sy: 280.0);

    final edges = <String, ({ui.Offset ground, double rotationDegrees})>{
      'bottom': (ground: const ui.Offset(150, 400), rotationDegrees: 0.0),
      'top': (ground: const ui.Offset(150, 100), rotationDegrees: 180.0),
      'left': (ground: const ui.Offset(50, 230), rotationDegrees: 90.0),
      'right': (ground: const ui.Offset(300, 230), rotationDegrees: 270.0),
    };

    for (final entry in edges.entries) {
      test(
        'the ${entry.key} edge draws at the same point under both divisors',
        () {
          final ground = entry.value.ground;
          final raw = decomposeConnectorElbow(
            groundScreen: ground,
            cardScreen: card,
            frameSize: frameSize,
            cardScale: cardScale,
            style: emitStyle,
          );
          final pointer = raw.first;
          expect(pointer.part, ConnectorPart.trianglePointer);
          expect(pointer.rotationDegrees, entry.value.rotationDegrees);

          final emitted = <double, ui.Offset>{};
          for (final divisor in [cardScale, 1.0]) {
            final features = connectorFeatures(
              seedId: 'seed-1',
              groundScreen: (sx: ground.dx, sy: ground.dy),
              cardScreen: cardScreen,
              cardAnchorLat: 51.6,
              cardAnchorLng: -0.13,
              frameSize: frameSize,
              sortKey: 400,
              unproject: _fakeUnproject,
              symbolPerspectiveScale: fixedScale,
              emissionDivisor: divisor,
              style: emitStyle,
            );
            final offset = (features.first['properties']['iconOffset'] as List)
                .cast<double>();
            emitted[divisor] = ui.Offset(offset[0], offset[1]);

            // Reconstructs what the renderer actually draws: turn the
            // emitted offset back into screen space, then apply the same
            // factor `divisor` was chosen to cancel.
            final turns = (pointer.rotationDegrees / 90).round() % 4;
            final drawn = _turnClockwise(emitted[divisor]!, turns) * divisor;
            expect(
              drawn.dx,
              closeTo(pointer.centreOffset.dx, 0.001),
              reason: '${entry.key} edge, divisor $divisor',
            );
            expect(
              drawn.dy,
              closeTo(pointer.centreOffset.dy, 0.001),
              reason: '${entry.key} edge, divisor $divisor',
            );
          }

          // Same geometry, different divisor — the emitted value itself
          // must differ, or nothing was actually cancelling the platform's
          // own scaling.
          expect(emitted[cardScale], isNot(emitted[1.0]));
        },
      );
    }
  });
}
