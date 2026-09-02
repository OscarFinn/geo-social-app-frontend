import 'dart:math' show Point, cos, pi, sin, sqrt;

import 'package:flutter_test/flutter_test.dart';
import 'package:map_patina/map_patina.dart';

import 'package:geo_social/core/engines/clustering/marker_cluster.dart';
import 'package:geo_social/core/engines/clustering/projection.dart';
import 'package:geo_social/core/engines/map_render/hull_rings.dart';
import 'package:geo_social/core/engines/map_render/map_scene.dart';
import 'package:geo_social/core/models/near_point.dart';
import 'package:geo_social/core/models/post_type.dart';
import 'package:geo_social/core/models/visibility.dart';
import 'package:geo_social/features/map/map_director_provider.dart';
import 'package:geo_social/features/map/ui/map_layer_style.dart';
import 'package:geo_social/features/map/ui/map_screen/shapes_binding.dart';

NearPoint _seed(String id) => NearPoint(
  id: id,
  lat: 51.5,
  lng: -0.1,
  score: 0,
  publishedAt: DateTime.utc(2026, 1, 1),
  visibility: Visibility.public,
  isFriend: false,
  isOwn: false,
  postType: PostType.textOnly,
);

// A fat, roughly-square triangle — clears kMinHullAspect comfortably, so it
// always classifies as a polygon regardless of radiusMetres.
const _kTriangleHull = [
  (lat: 51.0, lng: -0.1),
  (lat: 51.1, lng: -0.1),
  (lat: 51.1, lng: 0.0),
];

const _kCentroid = (lat: 52.0, lng: -0.2);

/// Defaults to a co-located pair — two members on one coordinate. That is the
/// smallest cluster that pushes a shape at all, and the only way a 1-point
/// ring still reaches the engine.
MarkerCluster _cluster(
  String id, {
  int count = 2,
  double spread = 0,
  List<({double lat, double lng})>? hull,
  ({double lat, double lng}) centroid = _kCentroid,
  double radiusMetres = 100,
}) => MarkerCluster(
  leader: _seed(id),
  count: count,
  radiusMetres: radiusMetres,
  spread: spread,
  memberIds: List.filled(count, id),
  hull: hull ?? [centroid],
  centroid: centroid,
);

double _distanceMetres(
  ({double lat, double lng}) a,
  ({double lat, double lng}) b,
) {
  final proj = LocalProjection(a.lat, a.lng);
  final p = proj.project(b.lat, b.lng);
  return sqrt(p.x * p.x + p.y * p.y);
}

/// The one gradient fill in a live cluster's stack.
GradientFill _gradient(MapShape shape) =>
    shape.style.fills.single as GradientFill;

void main() {
  group('shapesFor — dispatch and ordering', () {
    test('ghosts come before live clusters, so live paints over them', () {
      final live = _cluster('live', count: 5, hull: _kTriangleHull);
      final ghost = _cluster('ghost', count: 5, hull: _kTriangleHull);
      final pushes = shapePushesFor(
        MapScene(clusters: [live], ghostClusters: [ghost]),
      );
      expect(pushes, hasLength(2));
      expect(pushes[0].isGhost, isTrue);
      expect(pushes[1].isGhost, isFalse);
    });

    test('ring strokes carry the density band count for the member count', () {
      final c = _cluster('a', count: 1500, hull: _kTriangleHull);
      final shape = shapesFor(MapScene(clusters: [c])).single;
      // One rim stroke plus one stroke per band.
      expect(shape.style.strokes, hasLength(1 + hullRingBandCount(1500)));
    });

    test('live stacks paint a fill, ghost stacks are a bare outline, across '
        'every shape', () {
      final liveTriangle = _cluster('a', count: 5, hull: _kTriangleHull);
      final liveCircle = _cluster('b');
      final ghostTriangle = _cluster('c', count: 5, hull: _kTriangleHull);
      final ghostCircle = _cluster('d');
      final shapes = shapesFor(
        MapScene(
          clusters: [liveTriangle, liveCircle],
          ghostClusters: [ghostTriangle, ghostCircle],
        ),
      );
      expect(shapes[0].style.fills, isEmpty);
      expect(shapes[1].style.fills, isEmpty);
      expect(shapes[2].style.fills, hasLength(1));
      expect(shapes[3].style.fills, hasLength(1));
    });
  });

  group('single-member cluster — no shape', () {
    test('a lone live post pushes nothing', () {
      expect(shapesFor(MapScene(clusters: [_cluster('a', count: 1)])), isEmpty);
    });

    test('a lone ghost post pushes nothing either', () {
      expect(
        shapesFor(MapScene(ghostClusters: [_cluster('a', count: 1)])),
        isEmpty,
      );
    });

    test('the same geometry with a second member does push', () {
      final lone = _cluster('a', count: 1);
      final pair = _cluster('a', count: 2);
      expect(shapesFor(MapScene(clusters: [lone])), isEmpty);
      expect(shapesFor(MapScene(clusters: [pair])), hasLength(1));
    });

    test('lone posts drop out of a mixed scene, the rest keep their order', () {
      final pushes = shapePushesFor(
        MapScene(
          clusters: [
            _cluster('lone', count: 1),
            _cluster('live', count: 5, hull: _kTriangleHull),
          ],
          ghostClusters: [
            _cluster('lone-ghost', count: 1),
            _cluster('ghost', count: 5, hull: _kTriangleHull),
          ],
        ),
      );
      expect(pushes, hasLength(2));
      expect(pushes[0].cluster.leader.id, 'ghost');
      expect(pushes[1].cluster.leader.id, 'live');
    });

    test('lastPush omits it, so no ground tap can resolve to it', () {
      final binding = ShapesBinding();
      binding.apply(
        MapScene(
          clusters: [_cluster('lone', count: 1), _cluster('pair', count: 2)],
        ),
        setShapes: (_) {},
      );
      expect(binding.lastPush.single.cluster.leader.id, 'pair');
    });
  });

  group('circle — 1-vertex hull', () {
    test('an exact circle at the centroid', () {
      final c = _cluster('a', spread: 500, radiusMetres: 10);
      final shape = shapesFor(MapScene(clusters: [c])).single;
      expect(shape.points, [LngLat(_kCentroid.lng, _kCentroid.lat)]);
    });

    test('radius is the spread once it clears both level-frac and floor', () {
      final c = _cluster('a', spread: 500, radiusMetres: 10);
      final shape = shapesFor(MapScene(clusters: [c])).single;
      expect(shape.brush, const Length.metres(500));
    });

    test('radius falls back to the level-aware catchment fraction at zero '
        'spread', () {
      final c = _cluster('a', spread: 0, radiusMetres: 100);
      final shape = shapesFor(MapScene(clusters: [c])).single;
      expect(shape.brush.value, closeTo(kCircleLevelFrac * 100, 1e-9));
      expect(shape.brush.unit, LengthUnit.metres);
    });

    test('radius falls back to the absolute floor when even the level fraction '
        'is under it', () {
      final c = _cluster('a', spread: 0, radiusMetres: 1);
      final shape = shapesFor(MapScene(clusters: [c])).single;
      expect(shape.brush.value, kClusterCircleRadiusFloorMetres);
    });

    test('a big member count keeps the circle — the shape follows the ring, '
        'not the count', () {
      final c = _cluster('a', count: 500, spread: 0, radiusMetres: 100);
      final shape = shapesFor(MapScene(clusters: [c])).single;
      expect(shape.points, hasLength(1));
      expect(shape.brush.value, closeTo(kCircleLevelFrac * 100, 1e-9));
    });
  });

  group('capsule — 2-vertex hull', () {
    const kPair = [(lat: 51.0, lng: -0.1), (lat: 51.0, lng: -0.099)];

    test('a 2-point ring along the pair, in the order carried', () {
      final c = _cluster('a', count: 2, hull: kPair, radiusMetres: 1);
      final shape = shapesFor(MapScene(clusters: [c])).single;
      expect(shape.points, hasLength(2));
      expect(shape.points[0].lng, closeTo(kPair[0].lng, 1e-9));
      expect(shape.points[0].lat, closeTo(kPair[0].lat, 1e-9));
      expect(shape.points[1].lng, closeTo(kPair[1].lng, 1e-9));
      expect(shape.points[1].lat, closeTo(kPair[1].lat, 1e-9));
    });

    test('radius floors at the level-aware fraction when the true half-width '
        'is zero (both endpoints sit on their own axis)', () {
      final c = _cluster('a', count: 2, hull: kPair, radiusMetres: 100);
      final shape = shapesFor(MapScene(clusters: [c])).single;
      expect(shape.brush.value, closeTo(kCapsuleLevelFrac * 100, 1e-9));
    });

    test('radius is never zero even at radiusMetres 0', () {
      final c = _cluster('a', count: 2, hull: kPair, radiusMetres: 0);
      final shape = shapesFor(MapScene(clusters: [c])).single;
      expect(shape.brush.value, greaterThan(0));
    });
  });

  group('capsule — elongated >=3-vertex hull', () {
    // A 100x4 rectangle: width/diameter well under kMinHullAspect — an
    // elongated sliver, not a polygon.
    const kSliver = [
      (lat: 51.0, lng: -0.1),
      (lat: 51.0, lng: -0.099),
      (lat: 51.00004, lng: -0.099),
      (lat: 51.00004, lng: -0.1),
    ];

    test('a 2-point ring along the diameter pair, not all 4 vertices', () {
      final c = _cluster('a', count: 4, hull: kSliver, radiusMetres: 1);
      final shape = shapesFor(MapScene(clusters: [c])).single;
      expect(shape.points, hasLength(2));
    });

    test('radius is at least the true half-width', () {
      final c = _cluster('a', count: 4, hull: kSliver, radiusMetres: 1);
      final shape = shapesFor(MapScene(clusters: [c])).single;
      // True half-width ~= 2m (half of the 4m short side); level frac/floor
      // at radiusMetres 1 are both far smaller, so the true geometry wins.
      expect(shape.brush.value, greaterThan(1.5));
    });
  });

  group('polygon — >=3-vertex, fat-enough hull', () {
    test('the true (uninflated) ring when its diameter already clears the '
        'extent floor', () {
      final c = _cluster('a', count: 3, hull: _kTriangleHull, radiusMetres: 1);
      final shape = shapesFor(MapScene(clusters: [c])).single;
      // A project/unproject round trip (for the polygon-inflation math)
      // introduces float noise below the geodetic precision anything cares
      // about — closeTo, not exact equality.
      const expected = [(-0.1, 51.0), (-0.1, 51.1), (0.0, 51.1)];
      expect(shape.points, hasLength(expected.length));
      for (var i = 0; i < expected.length; i++) {
        expect(shape.points[i].lng, closeTo(expected[i].$1, 1e-9));
        expect(shape.points[i].lat, closeTo(expected[i].$2, 1e-9));
      }
      // The morphology a polygon is pinned to -- structural, not a tunable
      // to pin a copy of.
      expect(shape.align, ShapeAlign.inside);
      expect(shape.fit, ShapeFit.adjusting);
    });

    test('brush is one pen per level: it follows the catchment, not the '
        'individual hull', () {
      const doubled = [
        (lat: 51.0, lng: -0.1),
        (lat: 51.2, lng: -0.1),
        (lat: 51.2, lng: 0.1),
      ];
      final small = shapesFor(
        MapScene(
          clusters: [
            _cluster('a', count: 3, hull: _kTriangleHull, radiusMetres: 50),
          ],
        ),
      ).single;
      final largeSameLevel = shapesFor(
        MapScene(
          clusters: [_cluster('a', count: 3, hull: doubled, radiusMetres: 50)],
        ),
      ).single;
      final deeperLevel = shapesFor(
        MapScene(
          clusters: [
            _cluster('a', count: 3, hull: _kTriangleHull, radiusMetres: 25),
          ],
        ),
      ).single;
      // Same level (same catchment) -> same pen, whatever the hull's size.
      expect(small.brush.value, kHullBrushLevelFrac * 50);
      expect(largeSameLevel.brush, small.brush);
      // Halved catchment -> halved pen.
      expect(deeperLevel.brush.value, closeTo(small.brush.value / 2, 1e-9));
    });

    test('a tiny hull still gets its level pen — the app never shrinks the '
        'brush to fit the shape; the engine self-clamps instead', () {
      // A tiny 1x1 square, radiusMetres large enough that the extent floor
      // drives inflation.
      final proj = LocalProjection(_kCentroid.lat, _kCentroid.lng);
      ({double lat, double lng}) offset(double x, double y) {
        final ll = proj.unproject(x, y);
        return (lat: ll.lat, lng: ll.lng);
      }

      final square = [offset(0, 0), offset(1, 0), offset(1, 1), offset(0, 1)];
      final c = _cluster(
        'a',
        count: 4,
        hull: square,
        centroid: _kCentroid,
        radiusMetres: 100,
      );
      final shape = shapesFor(MapScene(clusters: [c])).single;

      expect(shape.brush.value, kHullBrushLevelFrac * 100);
    });

    test('a hull below the extent floor is inflated about the centroid, '
        'capped at kMaxHullInflation', () {
      // A tiny but fat (~1m) square around the centroid; radiusMetres is
      // large enough that the required inflation would exceed the cap.
      final proj = LocalProjection(_kCentroid.lat, _kCentroid.lng);
      ({double lat, double lng}) offset(double x, double y) {
        final ll = proj.unproject(x, y);
        return (lat: ll.lat, lng: ll.lng);
      }

      final square = [
        offset(-0.5, -0.5),
        offset(0.5, -0.5),
        offset(0.5, 0.5),
        offset(-0.5, 0.5),
      ];
      final c = _cluster(
        'a',
        count: 4,
        hull: square,
        centroid: _kCentroid,
        radiusMetres: 1000,
      );
      final shape = shapesFor(MapScene(clusters: [c])).single;

      // Every ring vertex sits kMaxHullInflation times farther from the
      // centroid than its true position.
      expect(shape.points, hasLength(square.length));
      for (var i = 0; i < square.length; i++) {
        final trueDist = _distanceMetres(_kCentroid, square[i]);
        final drawnDist = _distanceMetres(_kCentroid, (
          lat: shape.points[i].lat,
          lng: shape.points[i].lng,
        ));
        expect(
          drawnDist / trueDist,
          closeTo(kMaxHullInflation, 0.05),
          reason: 'vertex $i',
        );
      }
    });

    test('convexity survives inflation (CCW winding, every turn a left '
        'turn)', () {
      final proj = LocalProjection(_kCentroid.lat, _kCentroid.lng);
      ({double lat, double lng}) offset(double x, double y) {
        final ll = proj.unproject(x, y);
        return (lat: ll.lat, lng: ll.lng);
      }

      final square = [
        offset(-0.5, -0.5),
        offset(0.5, -0.5),
        offset(0.5, 0.5),
        offset(-0.5, 0.5),
      ];
      final c = _cluster(
        'a',
        count: 4,
        hull: square,
        centroid: _kCentroid,
        radiusMetres: 1000,
      );
      final shape = shapesFor(MapScene(clusters: [c])).single;
      final ring = [for (final p in shape.points) Point<double>(p.lng, p.lat)];
      for (var i = 0; i < ring.length; i++) {
        final a = ring[i];
        final b = ring[(i + 1) % ring.length];
        final cNext = ring[(i + 2) % ring.length];
        final cross =
            (b.x - a.x) * (cNext.y - a.y) - (b.y - a.y) * (cNext.x - a.x);
        expect(cross, greaterThan(0), reason: 'turn at vertex $i');
      }
    });
  });

  group('ring preprocessing', () {
    /// A regular polygon of [n] points on a unit-metre circle of [radius].
    List<Point<double>> circle(int n, {double radius = 100}) => [
      for (var i = 0; i < n; i++)
        Point<double>(
          radius * cos(2 * pi * i / n),
          radius * sin(2 * pi * i / n),
        ),
    ];

    test('a vertex sitting on the line between its neighbours drops', () {
      const diameter = 100.0;
      final ring = <Point<double>>[
        const Point(0, 0),
        const Point(50, 0),
        const Point(100, 0),
        const Point(50, 50),
      ];
      final kept = dropNearCollinear(ring, diameter: diameter);
      expect(kept, hasLength(3));
      expect(kept.contains(const Point<double>(50, 0)), isFalse);
    });

    test('a vertex just inside the epsilon offset drops, one just outside '
        'stays', () {
      const diameter = 100.0;
      final inside = kShapeCollinearFrac * diameter * 0.5;
      final outside = kShapeCollinearFrac * diameter * 2;
      List<Point<double>> ringWith(double bulge) => [
        const Point(0, 0),
        Point(50, bulge),
        const Point(100, 0),
        const Point(50, -50),
      ];
      expect(
        dropNearCollinear(ringWith(inside), diameter: diameter),
        hasLength(3),
      );
      expect(
        dropNearCollinear(ringWith(outside), diameter: diameter),
        hasLength(4),
      );
    });

    test('a triangle survives whatever the epsilon — three points is the '
        'floor', () {
      final ring = <Point<double>>[
        const Point(0, 0),
        const Point(1e-9, 0),
        const Point(0, 1e-9),
      ];
      expect(dropNearCollinear(ring, diameter: 100), hasLength(3));
    });

    test('a ring over the cap comes back at the cap', () {
      final ring = circle(kShapeMaxRingPoints + 20);
      expect(capRing(ring), hasLength(kShapeMaxRingPoints));
    });

    test('a ring at or under the cap is handed back untouched', () {
      final ring = circle(kShapeMaxRingPoints);
      expect(identical(capRing(ring), ring), isTrue);
    });

    test('the capped ring keeps the vertices that carry the area: a big '
        'square with a crowd of near-collinear points between its corners '
        'keeps the corners', () {
      final ring = <Point<double>>[
        const Point(0, 0),
        for (var i = 1; i <= kShapeMaxRingPoints; i++)
          Point(1000 * i / (kShapeMaxRingPoints + 1), 0.001 * i),
        const Point(1000, 0),
        const Point(1000, 1000),
        const Point(0, 1000),
      ];
      final capped = capRing(ring);
      expect(capped, hasLength(kShapeMaxRingPoints));
      for (final corner in [
        const Point<double>(0, 0),
        const Point<double>(1000, 0),
        const Point<double>(1000, 1000),
        const Point<double>(0, 1000),
      ]) {
        expect(capped.contains(corner), isTrue, reason: '$corner');
      }
    });

    test('a pushed polygon never exceeds the engine cap', () {
      final proj = LocalProjection(_kCentroid.lat, _kCentroid.lng);
      final ring = [
        for (var i = 0; i < kShapeMaxRingPoints * 2; i++)
          () {
            final angle = 2 * pi * i / (kShapeMaxRingPoints * 2);
            final ll = proj.unproject(500 * cos(angle), 500 * sin(angle));
            return (lat: ll.lat, lng: ll.lng);
          }(),
      ];
      final c = _cluster(
        'a',
        count: 200,
        hull: ring,
        centroid: _kCentroid,
        radiusMetres: 1000,
      );
      final shape = shapesFor(MapScene(clusters: [c])).single;
      expect(shape.points.length, lessThanOrEqualTo(kShapeMaxRingPoints));
    });
  });

  group('style stacks', () {
    test('the rim stroke takes its band colour and the tunable width', () {
      final c = _cluster('a', count: 5, hull: _kTriangleHull);
      final shape = shapesFor(MapScene(clusters: [c])).single;
      final rim = shape.style.strokes.first;
      expect(rim.width, const Length.pixels(kClusterRimStrokeWidthPx));
      expect(rim.color, kMapLayerStyle.clusterRimColorForBand(1));
      expect(rim.offset, 0.0);
      expect(rim.align, StrokeAlign.inside);
    });

    test('a deeper count band reads a deeper entry of the rim colour list', () {
      final shallow = _cluster('a', count: 5, hull: _kTriangleHull);
      final deep = _cluster('b', count: 5000, hull: _kTriangleHull);
      final shapes = shapesFor(MapScene(clusters: [shallow, deep]));
      expect(
        shapes[0].style.strokes.first.color,
        kMapLayerStyle.clusterRimColorForBand(hullRingBandCount(5)),
      );
      expect(
        shapes[1].style.strokes.first.color,
        kMapLayerStyle.clusterRimColorForBand(hullRingBandCount(5000)),
      );
    });

    test('rings sit at equal depth fractions, k / (rings + 1)', () {
      final c = _cluster('a', count: 1500, hull: _kTriangleHull);
      final shape = shapesFor(MapScene(clusters: [c])).single;
      final rings = shape.style.strokes.skip(1).toList();
      expect(rings, hasLength(hullRingBandCount(1500)));
      for (var k = 1; k <= rings.length; k++) {
        expect(rings[k - 1].offset, closeTo(k / (rings.length + 1), 1e-9));
        expect(
          rings[k - 1].width,
          const Length.pixels(kClusterRingStrokeWidthPx),
        );
        expect(rings[k - 1].align, StrokeAlign.centre);
        expect(rings[k - 1].color.a, closeTo(kClusterRingAlpha, 1e-6));
      }
    });

    test('ring strokes carry the rim hue, only the alpha differs', () {
      final c = _cluster('a', count: 5, hull: _kTriangleHull);
      final shape = shapesFor(MapScene(clusters: [c])).single;
      final rim = shape.style.strokes.first.color;
      final ring = shape.style.strokes[1].color;
      expect(ring.r, closeTo(rim.r, 1e-6));
      expect(ring.g, closeTo(rim.g, 1e-6));
      expect(ring.b, closeTo(rim.b, 1e-6));
    });

    test('the fill runs from the rim colour to the interior colour, at the '
        'tunable alphas and span', () {
      final c = _cluster('a', count: 5, hull: _kTriangleHull);
      final shape = shapesFor(MapScene(clusters: [c])).single;
      final fill = _gradient(shape);
      final rim = shape.style.strokes.first.color;
      expect(fill.edge.r, closeTo(rim.r, 1e-6));
      expect(fill.edge.g, closeTo(rim.g, 1e-6));
      expect(fill.edge.b, closeTo(rim.b, 1e-6));
      expect(fill.edge.a, closeTo(kClusterFillEdgeAlpha, 1e-6));

      final interior = kMapLayerStyle.clusterHullRingInnerColor;
      expect(fill.interior.r, closeTo(interior.r, 1e-6));
      expect(fill.interior.g, closeTo(interior.g, 1e-6));
      expect(fill.interior.b, closeTo(interior.b, 1e-6));
      expect(fill.interior.a, closeTo(kClusterFillInteriorAlpha, 1e-6));

      expect(fill.span, kClusterFillSpan);
      expect(fill.curve, GradientCurve.linear);
      expect(fill.hue, GradientHue.shortest);
    });

    test('a ghost is a bare outline: no fill, no rings, the ghost colour at '
        'its own alpha', () {
      final c = _cluster('a', count: 1500, hull: _kTriangleHull);
      final shape = shapesFor(MapScene(ghostClusters: [c])).single;
      expect(shape.style.fills, isEmpty);
      expect(shape.style.strokes, hasLength(1));
      final rim = shape.style.strokes.single;
      final source = kMapLayerStyle.ghostHullOutlineColor;
      expect(rim.color.r, closeTo(source.r, 1e-6));
      expect(rim.color.g, closeTo(source.g, 1e-6));
      expect(rim.color.b, closeTo(source.b, 1e-6));
      expect(rim.color.a, closeTo(kMapLayerStyle.ghostCircleOpacity, 1e-6));
      expect(rim.width, const Length.pixels(kGhostRimStrokeWidthPx));
    });

    test('two clusters in the same count band carry equal stacks, so one row '
        'serves both', () {
      final a = _cluster('a', count: 5, hull: _kTriangleHull);
      final b = _cluster('b', count: 9, hull: _kTriangleHull);
      final shapes = shapesFor(MapScene(clusters: [a, b]));
      expect(shapes[0].style, shapes[1].style);
    });

    test('clusters in different count bands carry different stacks', () {
      final a = _cluster('a', count: 5, hull: _kTriangleHull);
      final b = _cluster('b', count: 500, hull: _kTriangleHull);
      final shapes = shapesFor(MapScene(clusters: [a, b]));
      expect(shapes[0].style == shapes[1].style, isFalse);
    });
  });

  group('ShapesBinding', () {
    test('opacity rides the shape, leaving the stack alone', () {
      final scene = MapScene(
        clusters: [_cluster('a', count: 3, hull: _kTriangleHull)],
      );
      final full = shapesFor(scene).single;
      final dimmed = shapesFor(scene, opacity: kPlacementContentOpacity).single;
      expect(full.alpha, 1.0);
      expect(dimmed.alpha, kPlacementContentOpacity);
      expect(dimmed.style, full.style);
    });

    test('an opacity change re-pushes, an unchanged one does not', () {
      final binding = ShapesBinding();
      final calls = <List<MapShape>>[];
      final scene = MapScene(
        clusters: [_cluster('a', count: 3, hull: _kTriangleHull)],
      );

      binding.apply(scene, setShapes: calls.add);
      binding.apply(
        scene,
        setShapes: calls.add,
        opacity: kPlacementContentOpacity,
      );
      binding.apply(
        scene,
        setShapes: calls.add,
        opacity: kPlacementContentOpacity,
      );

      expect(calls, hasLength(2));
      expect(calls.first.single.alpha, 1.0);
      expect(calls.last.single.alpha, kPlacementContentOpacity);
    });

    test('does not push when the scene did not change', () {
      final binding = ShapesBinding();
      final calls = <List<MapShape>>[];
      void apply(MapScene scene) => binding.apply(scene, setShapes: calls.add);

      final scene = MapScene(
        clusters: [_cluster('a', count: 3, hull: _kTriangleHull)],
      );
      apply(scene);
      apply(scene); // same instance
      // A structurally-equal but distinct MapScene/cluster instance —
      // dedupe must key on content, not identity.
      apply(
        MapScene(clusters: [_cluster('a', count: 3, hull: _kTriangleHull)]),
      );

      expect(calls, hasLength(1));
    });

    test('pushes again once the cluster geometry actually changes', () {
      final binding = ShapesBinding();
      final calls = <List<MapShape>>[];
      void apply(MapScene scene) => binding.apply(scene, setShapes: calls.add);

      apply(
        MapScene(clusters: [_cluster('a', count: 3, hull: _kTriangleHull)]),
      );
      apply(
        MapScene(clusters: [_cluster('a', count: 99, hull: _kTriangleHull)]),
      );

      expect(calls, hasLength(2));
    });

    test('an unrelated scene field changing alone does not push', () {
      final binding = ShapesBinding();
      final calls = <List<MapShape>>[];
      void apply(MapScene scene) => binding.apply(scene, setShapes: calls.add);

      final cluster = _cluster('a', count: 3, hull: _kTriangleHull);
      apply(MapScene(clusters: [cluster], centerLat: 51.5));
      apply(MapScene(clusters: [cluster], centerLat: 52.0));

      expect(calls, hasLength(1));
    });

    test(
      'lastPush refreshes on every apply, even when the push is skipped',
      () {
        final binding = ShapesBinding();
        void apply(MapScene scene) => binding.apply(scene, setShapes: (_) {});

        final a = _cluster('a', count: 3, hull: _kTriangleHull);
        apply(MapScene(clusters: [a]));
        expect(binding.lastPush.single.cluster.leader.id, 'a');

        // An identical shape from a differently-identified cluster: the engine
        // push is skipped, but a tap must still resolve against 'b'.
        final b = _cluster('b', count: 3, hull: _kTriangleHull);
        apply(MapScene(clusters: [b]));
        expect(binding.lastPush.single.cluster.leader.id, 'b');
      },
    );

    test('lastPush distinguishes ghost from live, in push order', () {
      final binding = ShapesBinding();
      binding.apply(
        MapScene(
          clusters: [_cluster('live', count: 3, hull: _kTriangleHull)],
          ghostClusters: [_cluster('ghost', count: 3, hull: _kTriangleHull)],
        ),
        setShapes: (_) {},
      );
      expect(binding.lastPush, hasLength(2));
      expect(binding.lastPush[0].isGhost, isTrue);
      expect(binding.lastPush[1].isGhost, isFalse);
    });
  });
}
