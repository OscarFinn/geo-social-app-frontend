import 'dart:math' show Point, sqrt;
import 'dart:typed_data';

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
import 'package:geo_social/features/map/ui/map_screen/hulls_binding.dart';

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
/// smallest cluster that pushes a hull at all, and the only way a 1-vertex
/// ring still reaches the engine.
MarkerCluster _cluster(
  String id, {
  int count = 2,
  double spread = 0,
  List<({double lat, double lng})>? hull,
  ({double lat, double lng}) centroid = _kCentroid,
  double radiusMetres = 100,
}) => MarkerCluster(
  seed: _seed(id),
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

void main() {
  group('hullsFor — dispatch and ordering', () {
    test('ghosts come before live clusters, so live paints over them', () {
      final live = _cluster('live', count: 5, hull: _kTriangleHull);
      final ghost = _cluster('ghost', count: 5, hull: _kTriangleHull);
      final hulls = hullsFor(
        MapScene(clusters: [live], ghostClusters: [ghost]),
      );
      expect(hulls, hasLength(2));
      expect(hulls[0].style, kGhostHullStyle);
      expect(hulls[1].style, kLiveHullStyle);
    });

    test('rings carries the density band count for the member count', () {
      final c = _cluster('a', count: 1500, hull: _kTriangleHull);
      final hull = hullsFor(MapScene(clusters: [c])).single;
      expect(hull.rings, hullRingBandCount(1500).toDouble());
    });

    test('style indices: 0 for live, 1 for ghost, across every shape', () {
      final liveTriangle = _cluster('a', count: 5, hull: _kTriangleHull);
      final liveCircle = _cluster('b');
      final ghostTriangle = _cluster('c', count: 5, hull: _kTriangleHull);
      final ghostCircle = _cluster('d');
      final hulls = hullsFor(
        MapScene(
          clusters: [liveTriangle, liveCircle],
          ghostClusters: [ghostTriangle, ghostCircle],
        ),
      );
      expect(hulls[0].style, kGhostHullStyle);
      expect(hulls[1].style, kGhostHullStyle);
      expect(hulls[2].style, kLiveHullStyle);
      expect(hulls[3].style, kLiveHullStyle);
    });
  });

  group('single-member cluster — no hull', () {
    test('a lone live post pushes nothing', () {
      expect(hullsFor(MapScene(clusters: [_cluster('a', count: 1)])), isEmpty);
    });

    test('a lone ghost post pushes nothing either', () {
      expect(
        hullsFor(MapScene(ghostClusters: [_cluster('a', count: 1)])),
        isEmpty,
      );
    });

    test('the same geometry with a second member does push', () {
      final lone = _cluster('a', count: 1);
      final pair = _cluster('a', count: 2);
      expect(hullsFor(MapScene(clusters: [lone])), isEmpty);
      expect(hullsFor(MapScene(clusters: [pair])), hasLength(1));
    });

    test('lone posts drop out of a mixed scene, the rest keep their order', () {
      final hulls = hullsFor(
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
      expect(hulls, hasLength(2));
      expect(hulls[0].style, kGhostHullStyle);
      expect(hulls[1].style, kLiveHullStyle);
    });

    test('lastPush omits it, so no ground tap can resolve to it', () {
      final binding = HullsBinding();
      binding.apply(
        MapScene(
          clusters: [
            _cluster('lone', count: 1),
            _cluster('pair', count: 2),
          ],
        ),
        setHulls: (_) {},
        setHullStyles: (_) {},
      );
      expect(binding.lastPush.single.cluster.seed.id, 'pair');
    });
  });

  group('circle — 1-vertex hull', () {
    test('an exact circle at the centroid', () {
      final c = _cluster('a', spread: 500, radiusMetres: 10);
      final hull = hullsFor(MapScene(clusters: [c])).single;
      expect(hull.ring, Float64List.fromList([_kCentroid.lng, _kCentroid.lat]));
    });

    test('radius is the spread once it clears both level-frac and floor', () {
      final c = _cluster('a', spread: 500, radiusMetres: 10);
      final hull = hullsFor(MapScene(clusters: [c])).single;
      expect(hull.brushM, 500);
    });

    test('radius falls back to the level-aware catchment fraction at zero '
        'spread', () {
      final c = _cluster('a', spread: 0, radiusMetres: 100);
      final hull = hullsFor(MapScene(clusters: [c])).single;
      expect(hull.brushM, closeTo(kCircleLevelFrac * 100, 1e-9));
    });

    test('radius falls back to the absolute floor when even the level fraction '
        'is under it', () {
      final c = _cluster('a', spread: 0, radiusMetres: 1);
      final hull = hullsFor(MapScene(clusters: [c])).single;
      expect(hull.brushM, kClusterCircleRadiusFloorMetres);
    });

    test('a big member count keeps the circle — the shape follows the ring, '
        'not the count', () {
      final c = _cluster('a', count: 500, spread: 0, radiusMetres: 100);
      final hull = hullsFor(MapScene(clusters: [c])).single;
      expect(hull.ring, hasLength(2));
      expect(hull.brushM, closeTo(kCircleLevelFrac * 100, 1e-9));
    });
  });

  group('capsule — 2-vertex hull', () {
    const kPair = [(lat: 51.0, lng: -0.1), (lat: 51.0, lng: -0.099)];

    test('a 2-point ring along the pair, in the order carried', () {
      final c = _cluster('a', count: 2, hull: kPair, radiusMetres: 1);
      final hull = hullsFor(MapScene(clusters: [c])).single;
      expect(hull.ring, hasLength(4));
      expect(hull.ring[0], closeTo(kPair[0].lng, 1e-9));
      expect(hull.ring[1], closeTo(kPair[0].lat, 1e-9));
      expect(hull.ring[2], closeTo(kPair[1].lng, 1e-9));
      expect(hull.ring[3], closeTo(kPair[1].lat, 1e-9));
    });

    test('radius floors at the level-aware fraction when the true half-width '
        'is zero (both endpoints sit on their own axis)', () {
      final c = _cluster('a', count: 2, hull: kPair, radiusMetres: 100);
      final hull = hullsFor(MapScene(clusters: [c])).single;
      expect(hull.brushM, closeTo(kCapsuleLevelFrac * 100, 1e-9));
    });

    test('radius is never zero even at radiusMetres 0', () {
      final c = _cluster('a', count: 2, hull: kPair, radiusMetres: 0);
      final hull = hullsFor(MapScene(clusters: [c])).single;
      expect(hull.brushM, greaterThan(0));
    });
  });

  group('capsule — elongated >=3-vertex hull', () {
    // A 100x4 rectangle: width/diameter ~= 4/100.17, well under
    // kMinHullAspect (0.35) — an elongated sliver, not a polygon.
    const kSliver = [
      (lat: 51.0, lng: -0.1),
      (lat: 51.0, lng: -0.099),
      (lat: 51.00004, lng: -0.099),
      (lat: 51.00004, lng: -0.1),
    ];

    test('a 2-point ring along the diameter pair, not all 4 vertices', () {
      final c = _cluster('a', count: 4, hull: kSliver, radiusMetres: 1);
      final hull = hullsFor(MapScene(clusters: [c])).single;
      expect(hull.ring, hasLength(4)); // 2 points = 4 flat entries
    });

    test('radius is at least the true half-width', () {
      final c = _cluster('a', count: 4, hull: kSliver, radiusMetres: 1);
      final hull = hullsFor(MapScene(clusters: [c])).single;
      // True half-width ~= 2m (half of the 4m short side); level frac/floor
      // at radiusMetres 1 are both far smaller, so the true geometry wins.
      expect(hull.brushM, greaterThan(1.5));
    });
  });

  group('polygon — >=3-vertex, fat-enough hull', () {
    test('the true (uninflated) ring when its diameter already clears the '
        'extent floor', () {
      final c = _cluster('a', count: 3, hull: _kTriangleHull, radiusMetres: 1);
      final hull = hullsFor(MapScene(clusters: [c])).single;
      // A project/unproject round trip (for the polygon-inflation math)
      // introduces float noise below the geodetic precision anything cares
      // about — closeTo, not exact equality.
      const expected = [-0.1, 51.0, -0.1, 51.1, 0.0, 51.1];
      expect(hull.ring, hasLength(expected.length));
      for (var i = 0; i < expected.length; i++) {
        expect(hull.ring[i], closeTo(expected[i], 1e-9));
      }
      // Hull.insideFit pins these two -- structural, not a tunable to pin a
      // copy of.
      expect(hull.align, HullAlign.inside);
      expect(hull.fit, HullFit.adjusting);
    });

    test('brush is one pen per level: it follows the catchment, not the '
        'individual hull', () {
      const doubled = [
        (lat: 51.0, lng: -0.1),
        (lat: 51.2, lng: -0.1),
        (lat: 51.2, lng: 0.1),
      ];
      final small = hullsFor(
        MapScene(
          clusters: [
            _cluster('a', count: 3, hull: _kTriangleHull, radiusMetres: 50),
          ],
        ),
      ).single;
      final largeSameLevel = hullsFor(
        MapScene(
          clusters: [_cluster('a', count: 3, hull: doubled, radiusMetres: 50)],
        ),
      ).single;
      final deeperLevel = hullsFor(
        MapScene(
          clusters: [
            _cluster('a', count: 3, hull: _kTriangleHull, radiusMetres: 25),
          ],
        ),
      ).single;
      // Same level (same catchment) -> same pen, whatever the hull's size.
      expect(small.brushM, kHullBrushLevelFrac * 50);
      expect(largeSameLevel.brushM, small.brushM);
      // Halved catchment -> halved pen.
      expect(deeperLevel.brushM, closeTo(small.brushM / 2, 1e-9));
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
        radiusMetres: 100, // floor = 30, diameter ~1.41 -> scale ~21.2, capped
      );
      final hull = hullsFor(MapScene(clusters: [c])).single;

      expect(hull.brushM, kHullBrushLevelFrac * 100);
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
        radiusMetres: 1000, // floor = 300, diameter ~1.41 -> scale >> cap
      );
      final hull = hullsFor(MapScene(clusters: [c])).single;

      // Every ring vertex sits kMaxHullInflation times farther from the
      // centroid than its true position.
      for (var i = 0; i < square.length; i++) {
        final trueDist = _distanceMetres(_kCentroid, square[i]);
        final drawnDist = _distanceMetres(_kCentroid, (
          lat: hull.ring[i * 2 + 1],
          lng: hull.ring[i * 2],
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
      final hull = hullsFor(MapScene(clusters: [c])).single;
      final ring = [
        for (var i = 0; i < hull.ring.length; i += 2)
          Point<double>(hull.ring[i], hull.ring[i + 1]),
      ];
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

  group('defaultHullStyles', () {
    test('two entries: live default, ghost', () {
      expect(defaultHullStyles(), hasLength(2));
    });

    test(
      'entry 0 rim derives its hue from kMapLayerStyle.clusterHullRingOuterColor',
      () {
        final edge = defaultHullStyles()[0].edge;
        final source = kMapLayerStyle.clusterHullRingOuterColor;
        expect(edge.r, closeTo(source.r, 1e-6));
        expect(edge.g, closeTo(source.g, 1e-6));
        expect(edge.b, closeTo(source.b, 1e-6));
        expect(edge.a, closeTo(kHullEdgeAlpha, 1e-6));
      },
    );

    test(
      'entry 0 depths derive from kMapLayerStyle.clusterHullRingInnerColor, '
      'so the ramp walks outer to inner as the rings sample it',
      () {
        final interior = defaultHullStyles()[0].interior;
        final source = kMapLayerStyle.clusterHullRingInnerColor;
        expect(interior.r, closeTo(source.r, 1e-6));
        expect(interior.g, closeTo(source.g, 1e-6));
        expect(interior.b, closeTo(source.b, 1e-6));
        expect(interior.a, closeTo(kHullInteriorAlpha, 1e-6));
      },
    );

    test('entry 0 span carries kHullStyleSpan, not a copied literal', () {
      expect(defaultHullStyles()[0].span, kHullStyleSpan);
    });

    test('entry 1 derives its hue from kMapLayerStyle.ghostHullOutlineColor, '
        'dimmed by ghostCircleOpacity', () {
      final edge = defaultHullStyles()[1].edge;
      final source = kMapLayerStyle.ghostHullOutlineColor;
      expect(edge.r, closeTo(source.r, 1e-6));
      expect(edge.g, closeTo(source.g, 1e-6));
      expect(edge.b, closeTo(source.b, 1e-6));
      expect(edge.a, closeTo(kMapLayerStyle.ghostCircleOpacity, 1e-6));
    });
  });

  group('HullsBinding', () {
    test('a dimmed apply re-pushes the table with every alpha scaled', () {
      final binding = HullsBinding();
      final styleCalls = <List<HullStyle>>[];
      final scene = MapScene(
        clusters: [_cluster('a', count: 3, hull: _kTriangleHull)],
      );

      binding.apply(
        scene,
        setHulls: (_) {},
        setHullStyles: styleCalls.add,
      );
      binding.apply(
        scene,
        setHulls: (_) {},
        setHullStyles: styleCalls.add,
        opacity: kPlacementContentOpacity,
      );
      // Unchanged opacity must not re-push: every setHullStyles re-bakes the
      // engine's gradient ramp.
      binding.apply(
        scene,
        setHulls: (_) {},
        setHullStyles: styleCalls.add,
        opacity: kPlacementContentOpacity,
      );

      expect(styleCalls, hasLength(2));
      final full = styleCalls.first;
      final dimmed = styleCalls.last;
      for (var i = 0; i < full.length; i++) {
        expect(
          dimmed[i].edge.a,
          closeTo(full[i].edge.a * kPlacementContentOpacity, 1e-6),
        );
        expect(
          dimmed[i].interior.a,
          closeTo(full[i].interior.a * kPlacementContentOpacity, 1e-6),
        );
        // Hue is untouched — only the strength changes.
        expect(dimmed[i].edge.r, closeTo(full[i].edge.r, 1e-6));
      }
    });

    test('pushes the style table once, on the first apply only', () {
      final binding = HullsBinding();
      final styleCalls = <List<HullStyle>>[];

      binding.apply(
        MapScene(clusters: [_cluster('a', count: 3, hull: _kTriangleHull)]),
        setHulls: (_) {},
        setHullStyles: styleCalls.add,
      );
      binding.apply(
        MapScene(clusters: [_cluster('b', count: 3, hull: _kTriangleHull)]),
        setHulls: (_) {},
        setHullStyles: styleCalls.add,
      );

      expect(
        styleCalls,
        hasLength(1),
        reason: 'a fixed style table has nothing to change to',
      );
    });

    test('does not push hulls when the scene did not change', () {
      final binding = HullsBinding();
      final hullCalls = <List<Hull>>[];
      void apply(MapScene scene) =>
          binding.apply(scene, setHulls: hullCalls.add, setHullStyles: (_) {});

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

      expect(hullCalls, hasLength(1));
    });

    test('pushes again once the cluster geometry actually changes', () {
      final binding = HullsBinding();
      final hullCalls = <List<Hull>>[];
      void apply(MapScene scene) =>
          binding.apply(scene, setHulls: hullCalls.add, setHullStyles: (_) {});

      apply(
        MapScene(clusters: [_cluster('a', count: 3, hull: _kTriangleHull)]),
      );
      apply(
        MapScene(clusters: [_cluster('a', count: 99, hull: _kTriangleHull)]),
      );

      expect(hullCalls, hasLength(2));
    });

    test('an unrelated scene field changing alone does not push', () {
      final binding = HullsBinding();
      final hullCalls = <List<Hull>>[];
      void apply(MapScene scene) =>
          binding.apply(scene, setHulls: hullCalls.add, setHullStyles: (_) {});

      final cluster = _cluster('a', count: 3, hull: _kTriangleHull);
      apply(MapScene(clusters: [cluster], centerLat: 51.5));
      apply(MapScene(clusters: [cluster], centerLat: 52.0));

      expect(hullCalls, hasLength(1));
    });

    test(
      'lastPush refreshes on every apply, even when setHulls is skipped',
      () {
        final binding = HullsBinding();
        void apply(MapScene scene) =>
            binding.apply(scene, setHulls: (_) {}, setHullStyles: (_) {});

        final a = _cluster('a', count: 3, hull: _kTriangleHull);
        apply(MapScene(clusters: [a]));
        expect(binding.lastPush.single.cluster.seed.id, 'a');

        // A byte-identical hull from a differently-identified cluster: the
        // engine push is skipped, but a tap must still resolve against 'b'.
        final b = _cluster('b', count: 3, hull: _kTriangleHull);
        apply(MapScene(clusters: [b]));
        expect(binding.lastPush.single.cluster.seed.id, 'b');
      },
    );

    test('lastPush distinguishes ghost from live, in push order', () {
      final binding = HullsBinding();
      binding.apply(
        MapScene(
          clusters: [_cluster('live', count: 3, hull: _kTriangleHull)],
          ghostClusters: [_cluster('ghost', count: 3, hull: _kTriangleHull)],
        ),
        setHulls: (_) {},
        setHullStyles: (_) {},
      );
      expect(binding.lastPush, hasLength(2));
      expect(binding.lastPush[0].isGhost, isTrue);
      expect(binding.lastPush[1].isGhost, isFalse);
    });
  });
}
