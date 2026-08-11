import 'package:flutter_test/flutter_test.dart';
import 'package:geo_social/core/engines/clustering/marker_cluster.dart';
import 'package:geo_social/core/engines/clustering/zoom_radius.dart';
import 'package:geo_social/core/engines/map_render/camera_projection.dart';
import 'package:geo_social/core/engines/map_render/radius_expression.dart';
import 'package:geo_social/core/models/near_point.dart';
import 'package:geo_social/core/models/post_type.dart';
import 'package:geo_social/core/models/visibility.dart';
import 'package:geo_social/features/map/ui/map_screen/map_hit_test.dart';

const _kCentroid = (lat: 51.5, lng: -0.1);

// A small triangle straddling _kCentroid, its area centroid close enough to
// _kCentroid that hand-picking the fixture's own `centroid` field to match
// exactly (rather than the polygon's true area centroid) is a faithful
// stand-in for a real cluster. Vertex order is CCW (north, southwest,
// southeast) — the winding `convexHull` always produces and the hit test
// assumes.
const _kTriangleHull = [
  (lat: 51.501, lng: -0.1), // north
  (lat: 51.4995, lng: -0.1005), // southwest
  (lat: 51.4995, lng: -0.0995), // southeast
];

NearPoint _seed(String id) => NearPoint(
  id: id,
  lat: _kCentroid.lat,
  lng: _kCentroid.lng,
  score: 0,
  publishedAt: DateTime.utc(2026, 1, 1),
  visibility: Visibility.public,
  isFriend: false,
  isOwn: false,
  postType: PostType.textOnly,
);

MarkerCluster _cluster(
  String id, {
  List<({double lat, double lng})> hull = const [],
  ({double lat, double lng}) centroid = _kCentroid,
  double hullScale = 1.0,
  double spread = 0,
}) => MarkerCluster(
  seed: _seed(id),
  count: hull.isEmpty ? 1 : 5,
  radiusMetres: 100,
  spread: spread,
  memberIds: [id],
  hull: hull,
  centroid: centroid,
  hullScale: hullScale,
);

/// Top-down projection centred exactly on [_kCentroid], so a cluster whose
/// centroid is also [_kCentroid] always projects to the viewport's centre —
/// screen-space offsets in a circle test are then just the tap's own
/// distance from that centre.
CameraProjection _projectionAt(double zoom) => CameraProjection(
  targetLat: _kCentroid.lat,
  targetLng: _kCentroid.lng,
  zoom: zoom,
  bearingDegrees: 0,
  tiltDegrees: 0,
  viewportWidth: 400,
  viewportHeight: 800,
);

void main() {
  group('hull hit-testing', () {
    test('a tap inside the true hull hits, unscaled', () {
      final c = _cluster('a', hull: _kTriangleHull);
      final hit = hitTestMapTap(
        tapLat: _kCentroid.lat,
        tapLng: _kCentroid.lng,
        tapScreen: (sx: 0, sy: 0),
        projection: _projectionAt(kMinZoom),
        centerLat: _kCentroid.lat,
        liveClusters: [c],
        ghostClusters: const [],
      );
      expect(hit, isA<LiveClusterHit>());
      expect((hit as LiveClusterHit).cluster.seed.id, 'a');
    });

    test(
      'a tap past the true hull but inside the display-inflated ring hits',
      () {
        // Along the ray from the centroid to the north vertex (0.001° past
        // it), at 1.5x that distance — outside the true triangle but inside
        // its hullScale-2.0 inflation, which is exactly what
        // feature_builders.dart draws and taps must land on.
        final c = _cluster('a', hull: _kTriangleHull, hullScale: 2.0);
        final tapLat = _kCentroid.lat + 0.0015;
        final missAtTrueScale = hitTestMapTap(
          tapLat: tapLat,
          tapLng: _kCentroid.lng,
          tapScreen: (sx: 0, sy: 0),
          projection: _projectionAt(kMinZoom),
          centerLat: _kCentroid.lat,
          liveClusters: [_cluster('a', hull: _kTriangleHull, hullScale: 1.0)],
          ghostClusters: const [],
        );
        expect(
          missAtTrueScale,
          isA<NoMapHit>(),
          reason: 'sanity check: this point must sit outside the true ring',
        );

        final hit = hitTestMapTap(
          tapLat: tapLat,
          tapLng: _kCentroid.lng,
          tapScreen: (sx: 0, sy: 0),
          projection: _projectionAt(kMinZoom),
          centerLat: _kCentroid.lat,
          liveClusters: [c],
          ghostClusters: const [],
        );
        expect(hit, isA<LiveClusterHit>());
      },
    );

    test('a tap outside even the inflated ring misses', () {
      final c = _cluster('a', hull: _kTriangleHull, hullScale: 2.0);
      final hit = hitTestMapTap(
        tapLat: _kCentroid.lat + 0.01,
        tapLng: _kCentroid.lng,
        tapScreen: (sx: 0, sy: 0),
        projection: _projectionAt(kMinZoom),
        centerLat: _kCentroid.lat,
        liveClusters: [c],
        ghostClusters: const [],
      );
      expect(hit, isA<NoMapHit>());
    });
  });

  group('catchment-circle hit-testing', () {
    const spread = 40.0;

    double radiusAt(double coeff) {
      final coverPx = coverPxFromMetres(spread, _kCentroid.lat);
      final r = coeff * coverPx;
      return r < kClusterMinRadiusPx ? kClusterMinRadiusPx : r;
    }

    test('at kMinZoom, a tap just inside the coeffMin radius hits', () {
      final r = radiusAt(kCoverCoeffMin);
      final c = _cluster('a', spread: spread);
      final hit = hitTestMapTap(
        tapLat: _kCentroid.lat,
        tapLng: _kCentroid.lng,
        tapScreen: (sx: 200 + r - 1, sy: 400),
        projection: _projectionAt(kMinZoom),
        centerLat: _kCentroid.lat,
        liveClusters: [c],
        ghostClusters: const [],
      );
      expect(hit, isA<LiveClusterHit>());
    });

    test('at kMinZoom, a tap just past the coeffMin radius misses', () {
      final r = radiusAt(kCoverCoeffMin);
      final c = _cluster('a', spread: spread);
      final hit = hitTestMapTap(
        tapLat: _kCentroid.lat,
        tapLng: _kCentroid.lng,
        tapScreen: (sx: 200 + r + 1, sy: 400),
        projection: _projectionAt(kMinZoom),
        centerLat: _kCentroid.lat,
        liveClusters: [c],
        ghostClusters: const [],
      );
      expect(hit, isA<NoMapHit>());
    });

    test('at kMaxZoom the same cell draws (and hit-tests) a much larger '
        'radius, past where the kMinZoom radius would have missed', () {
      final rMin = radiusAt(kCoverCoeffMin);
      final rMax = radiusAt(kCoverCoeffMax);
      expect(rMax, greaterThan(rMin * 10)); // sanity: genuinely different
      final c = _cluster('a', spread: spread);
      final hit = hitTestMapTap(
        tapLat: _kCentroid.lat,
        tapLng: _kCentroid.lng,
        tapScreen: (sx: 200 + rMin + 1, sy: 400),
        projection: _projectionAt(kMaxZoom),
        centerLat: _kCentroid.lat,
        liveClusters: [c],
        ghostClusters: const [],
      );
      expect(hit, isA<LiveClusterHit>());
    });
  });

  group('priority', () {
    test('a tap on a ghost sitting under a live cell picks the live one', () {
      final live = _cluster('live', hull: _kTriangleHull);
      final ghost = _cluster('ghost', hull: _kTriangleHull);
      final hit = hitTestMapTap(
        tapLat: _kCentroid.lat,
        tapLng: _kCentroid.lng,
        tapScreen: (sx: 0, sy: 0),
        projection: _projectionAt(kMinZoom),
        centerLat: _kCentroid.lat,
        liveClusters: [live],
        ghostClusters: [ghost],
      );
      expect(hit, isA<LiveClusterHit>());
      expect((hit as LiveClusterHit).cluster.seed.id, 'live');
    });

    test('a bare-map tap with nothing under it misses entirely', () {
      final hit = hitTestMapTap(
        tapLat: 0,
        tapLng: 0,
        tapScreen: (sx: 0, sy: 0),
        projection: _projectionAt(kMinZoom),
        centerLat: _kCentroid.lat,
        liveClusters: const [],
        ghostClusters: const [],
      );
      expect(hit, isA<NoMapHit>());
    });

    test('within one list, a later overlapping entry wins over an earlier '
        'one — the renderer draw-order convention', () {
      final under = _cluster('under', hull: _kTriangleHull);
      final over = _cluster('over', hull: _kTriangleHull);
      final hit = hitTestMapTap(
        tapLat: _kCentroid.lat,
        tapLng: _kCentroid.lng,
        tapScreen: (sx: 0, sy: 0),
        projection: _projectionAt(kMinZoom),
        centerLat: _kCentroid.lat,
        liveClusters: [under, over],
        ghostClusters: const [],
      );
      expect((hit as LiveClusterHit).cluster.seed.id, 'over');
    });
  });

  group('purity — no id ever goes stale between calls', () {
    test('the same tap against a later, wholly different cluster list resolves '
        'against that list, not whatever an earlier call saw', () {
      final a = _cluster('a', hull: _kTriangleHull);
      final b = _cluster('b', hull: _kTriangleHull);

      final first = hitTestMapTap(
        tapLat: _kCentroid.lat,
        tapLng: _kCentroid.lng,
        tapScreen: (sx: 0, sy: 0),
        projection: _projectionAt(kMinZoom),
        centerLat: _kCentroid.lat,
        liveClusters: [a],
        ghostClusters: const [],
      );
      expect((first as LiveClusterHit).cluster.seed.id, 'a');

      // 'a' is gone — as it would be after a recluster race — replaced by
      // 'b' occupying the same ground. The same tap must resolve fresh.
      final second = hitTestMapTap(
        tapLat: _kCentroid.lat,
        tapLng: _kCentroid.lng,
        tapScreen: (sx: 0, sy: 0),
        projection: _projectionAt(kMinZoom),
        centerLat: _kCentroid.lat,
        liveClusters: [b],
        ghostClusters: const [],
      );
      expect((second as LiveClusterHit).cluster.seed.id, 'b');
    });
  });
}
