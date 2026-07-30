import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:geo_social/core/engines/clustering/marker_cluster.dart';
import 'package:geo_social/core/engines/mercator.dart';
import 'package:geo_social/core/engines/map_render/view_quad.dart';
import 'package:geo_social/core/engines/map_render/viewport_cull.dart';
import 'package:geo_social/core/models/near_point.dart';
import 'package:geo_social/core/models/post_type.dart';
import 'package:geo_social/core/models/visibility.dart';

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

MarkerCluster _cluster(
  String id, {
  ({double lat, double lng}) centroid = const (lat: 0.0, lng: 0.0),
  double radiusMetres = 100,
}) => MarkerCluster(
  seed: _seed(id),
  count: 1,
  radiusMetres: radiusMetres,
  spread: 0,
  memberIds: [id],
  hull: const [],
  centroid: centroid,
);

void main() {
  group('padBounds', () {
    test('expands each side by half the span at fraction 0.5', () {
      const b = (minLat: 10.0, maxLat: 20.0, minLng: 100.0, maxLng: 110.0);
      final padded = padBounds(b, 0.5);
      expect(padded.minLat, 5.0);
      expect(padded.maxLat, 25.0);
      expect(padded.minLng, 95.0);
      expect(padded.maxLng, 115.0);
    });

    test('fraction 0 is a no-op', () {
      const b = (minLat: 10.0, maxLat: 20.0, minLng: 100.0, maxLng: 110.0);
      final padded = padBounds(b, 0);
      expect(padded, b);
    });
  });

  group('cullClustersToBounds', () {
    const b = (minLat: 0.0, maxLat: 10.0, minLng: 0.0, maxLng: 10.0);

    test('keeps clusters inside, drops clusters outside', () {
      final inside = _cluster('in', centroid: const (lat: 5.0, lng: 5.0));
      final outside = _cluster('out', centroid: const (lat: 50.0, lng: 50.0));
      final result = cullClustersToBounds([inside, outside], b);
      expect(result.map((c) => c.seed.id), ['in']);
    });

    test('keeps a centroid exactly on the boundary', () {
      final onMin = _cluster('onMin', centroid: const (lat: 0.0, lng: 0.0));
      final onMax = _cluster('onMax', centroid: const (lat: 10.0, lng: 10.0));
      final result = cullClustersToBounds([onMin, onMax], b);
      expect(result.map((c) => c.seed.id), ['onMin', 'onMax']);
    });

    test('preserves input order', () {
      final a = _cluster('a', centroid: const (lat: 1.0, lng: 1.0));
      final b2 = _cluster('b', centroid: const (lat: 2.0, lng: 2.0));
      final c = _cluster('c', centroid: const (lat: 3.0, lng: 3.0));
      final result = cullClustersToBounds([c, a, b2], b);
      expect(result.map((cl) => cl.seed.id), ['c', 'a', 'b']);
    });

    test('empty cluster list does not throw', () {
      expect(cullClustersToBounds(const [], b), isEmpty);
    });

    test('a degenerate (min == max) box does not throw', () {
      const degenerate = (minLat: 5.0, maxLat: 5.0, minLng: 5.0, maxLng: 5.0);
      final onPoint = _cluster('on', centroid: const (lat: 5.0, lng: 5.0));
      final off = _cluster('off', centroid: const (lat: 5.0001, lng: 5.0));
      final result = cullClustersToBounds([onPoint, off], degenerate);
      expect(result.map((c) => c.seed.id), ['on']);
    });
  });

  group('cameraVelocity', () {
    test('derives pan vector and zoom rate from known endpoint deltas', () {
      final window = [
        (lat: 10.0, lng: 20.0, zoom: 14.0, timestampMs: 0),
        (lat: 10.01, lng: 20.02, zoom: 14.5, timestampMs: 100),
      ];
      final motion = cameraVelocity(window);
      expect(motion.panLatPerSec, closeTo(0.1, 1e-9));
      expect(motion.panLngPerSec, closeTo(0.2, 1e-9));
      expect(motion.zoomPerSec, closeTo(5.0, 1e-9));
    });

    test('ignores jittery intermediate samples — endpoints only', () {
      final window = [
        (lat: 10.0, lng: 20.0, zoom: 14.0, timestampMs: 0),
        (lat: 9.5, lng: 25.0, zoom: 20.0, timestampMs: 30),
        (lat: 11.0, lng: 18.0, zoom: 10.0, timestampMs: 70),
        (lat: 10.01, lng: 20.02, zoom: 14.5, timestampMs: 100),
      ];
      final motion = cameraVelocity(window);
      expect(motion.panLatPerSec, closeTo(0.1, 1e-9));
      expect(motion.panLngPerSec, closeTo(0.2, 1e-9));
      expect(motion.zoomPerSec, closeTo(5.0, 1e-9));
    });

    test('an empty window returns zero motion', () {
      final motion = cameraVelocity(const []);
      expect(motion.panLatPerSec, 0.0);
      expect(motion.panLngPerSec, 0.0);
      expect(motion.zoomPerSec, 0.0);
    });

    test('a single-sample window returns zero motion', () {
      final motion = cameraVelocity([
        (lat: 10.0, lng: 20.0, zoom: 14.0, timestampMs: 0),
      ]);
      expect(motion.panLatPerSec, 0.0);
      expect(motion.panLngPerSec, 0.0);
      expect(motion.zoomPerSec, 0.0);
    });

    test('a zero-dt window returns zero motion, no divide-by-zero', () {
      final motion = cameraVelocity([
        (lat: 10.0, lng: 20.0, zoom: 14.0, timestampMs: 50),
        (lat: 12.0, lng: 25.0, zoom: 16.0, timestampMs: 50),
      ]);
      expect(motion.panLatPerSec, 0.0);
      expect(motion.panLngPerSec, 0.0);
      expect(motion.zoomPerSec, 0.0);
    });
  });

  group('approximateLiveBounds', () {
    const lastRegion = (
      minLat: 10.0,
      maxLat: 20.0,
      minLng: 100.0,
      maxLng: 110.0,
    );

    test('pan-only recentres the box unchanged in size', () {
      final live = approximateLiveBounds(lastRegion, 14.0, (
        lat: 50.0,
        lng: 200.0,
      ), 14.0);
      expect(live.minLat, closeTo(45.0, 1e-9));
      expect(live.maxLat, closeTo(55.0, 1e-9));
      expect(live.minLng, closeTo(195.0, 1e-9));
      expect(live.maxLng, closeTo(205.0, 1e-9));
    });

    test('a zoom delta scales the span by 2^Δzoom about the target', () {
      final live = approximateLiveBounds(lastRegion, 14.0, (
        lat: 15.0,
        lng: 105.0,
      ), 15.0);
      expect(live.minLat, closeTo(12.5, 1e-9));
      expect(live.maxLat, closeTo(17.5, 1e-9));
      expect(live.minLng, closeTo(102.5, 1e-9));
      expect(live.maxLng, closeTo(107.5, 1e-9));
    });

    test('combined pan+zoom composes recentre and scale', () {
      final live = approximateLiveBounds(lastRegion, 14.0, (
        lat: 50.0,
        lng: 200.0,
      ), 13.0);
      expect(live.minLat, closeTo(40.0, 1e-9));
      expect(live.maxLat, closeTo(60.0, 1e-9));
      expect(live.minLng, closeTo(190.0, 1e-9));
      expect(live.maxLng, closeTo(210.0, 1e-9));
    });
  });

  group('extrapolateBounds', () {
    const bounds = (minLat: 10.0, maxLat: 20.0, minLng: 100.0, maxLng: 110.0);

    test('pan translates the box the right way', () {
      const motion = (panLatPerSec: 1.0, panLngPerSec: 2.0, zoomPerSec: 0.0);
      final projected = extrapolateBounds(bounds, motion, 2.0, 100.0);
      expect(projected.minLat, closeTo(12.0, 1e-9));
      expect(projected.maxLat, closeTo(22.0, 1e-9));
      expect(projected.minLng, closeTo(104.0, 1e-9));
      expect(projected.maxLng, closeTo(114.0, 1e-9));
    });

    test('zoom-out (negative zoom rate) grows the box', () {
      const motion = (panLatPerSec: 0.0, panLngPerSec: 0.0, zoomPerSec: -1.0);
      final projected = extrapolateBounds(bounds, motion, 1.0, 100.0);
      expect(projected.minLat, closeTo(5.0, 1e-9));
      expect(projected.maxLat, closeTo(25.0, 1e-9));
      expect(projected.minLng, closeTo(95.0, 1e-9));
      expect(projected.maxLng, closeTo(115.0, 1e-9));
    });

    test('zoom-in (positive zoom rate) shrinks toward a no-op', () {
      const motion = (panLatPerSec: 0.0, panLngPerSec: 0.0, zoomPerSec: 1.0);
      final projected = extrapolateBounds(bounds, motion, 1.0, 100.0);
      expect(projected.minLat, closeTo(12.5, 1e-9));
      expect(projected.maxLat, closeTo(17.5, 1e-9));
      expect(projected.minLng, closeTo(102.5, 1e-9));
      expect(projected.maxLng, closeTo(107.5, 1e-9));
    });

    test('a hard zoom-out clamps at the area cap', () {
      const motion = (panLatPerSec: 0.0, panLngPerSec: 0.0, zoomPerSec: -10.0);
      // Uncapped this would scale the span by 2^10 = 1024x; area factor 4.0
      // caps the *linear* scale at sqrt(4.0) = 2x per side.
      final projected = extrapolateBounds(bounds, motion, 1.0, 4.0);
      expect(projected.minLat, closeTo(5.0, 1e-9));
      expect(projected.maxLat, closeTo(25.0, 1e-9));
      expect(projected.minLng, closeTo(95.0, 1e-9));
      expect(projected.maxLng, closeTo(115.0, 1e-9));
    });
  });

  group('unionBounds', () {
    test('covers the extent of both boxes', () {
      const a = (minLat: 0.0, maxLat: 10.0, minLng: 0.0, maxLng: 10.0);
      const b = (minLat: 5.0, maxLat: 15.0, minLng: -5.0, maxLng: 8.0);
      final u = unionBounds(a, b);
      expect(u.minLat, 0.0);
      expect(u.maxLat, 15.0);
      expect(u.minLng, -5.0);
      expect(u.maxLng, 10.0);
    });

    test('a box union with itself is a no-op', () {
      const a = (minLat: 0.0, maxLat: 10.0, minLng: 0.0, maxLng: 10.0);
      expect(unionBounds(a, a), a);
    });
  });

  group('boundsContains', () {
    const outer = (minLat: 0.0, maxLat: 10.0, minLng: 0.0, maxLng: 10.0);

    test('true when inner is strictly inside', () {
      const inner = (minLat: 2.0, maxLat: 8.0, minLng: 2.0, maxLng: 8.0);
      expect(boundsContains(outer, inner), isTrue);
    });

    test('true when inner exactly matches outer — boundary inclusive', () {
      expect(boundsContains(outer, outer), isTrue);
    });

    test('false when inner exceeds outer on any single side', () {
      const exceedsMinLat = (
        minLat: -1.0,
        maxLat: 8.0,
        minLng: 2.0,
        maxLng: 8.0,
      );
      const exceedsMaxLng = (
        minLat: 2.0,
        maxLat: 8.0,
        minLng: 2.0,
        maxLng: 11.0,
      );
      expect(boundsContains(outer, exceedsMinLat), isFalse);
      expect(boundsContains(outer, exceedsMaxLng), isFalse);
    });
  });

  group('partitionClustersByQuad', () {
    final quad = _quadForLatLngBox(
      minLat: 0,
      maxLat: 10,
      minLng: 0,
      maxLng: 10,
    );

    test('splits on the centroid, keeping input order within each side', () {
      final result = partitionClustersByQuad([
        _cluster('in-1', centroid: (lat: 1.0, lng: 1.0)),
        _cluster('out-1', centroid: (lat: 50.0, lng: 50.0)),
        _cluster('in-2', centroid: (lat: 9.0, lng: 9.0)),
        _cluster('out-2', centroid: (lat: -5.0, lng: 5.0)),
      ], quad);

      expect([for (final c in result.inside) c.seed.id], ['in-1', 'in-2']);
      expect([for (final c in result.outside) c.seed.id], ['out-1', 'out-2']);
    });

    test('an empty input yields two empty sides', () {
      final result = partitionClustersByQuad(const [], quad);

      expect(result.inside, isEmpty);
      expect(result.outside, isEmpty);
    });

    test('a rotated quad rejects a centroid its bounding box would keep', () {
      // The measurement the debug readout exists to take: the box admits
      // ground the camera cannot see, and the quad does not.
      final rotated = _rotatedQuad(quad, radians: pi / 4);
      final boxCorner = (
        lat: latDegFromMercatorYFraction(rotated.map((p) => p.my).reduce(max)),
        lng: lngDegFromMercatorXFraction(rotated.map((p) => p.mx).reduce(min)),
      );

      final result = partitionClustersByQuad([
        _cluster('corner', centroid: boxCorner),
      ], rotated);

      expect(result.inside, isEmpty);
      expect([for (final c in result.outside) c.seed.id], ['corner']);
    });
  });

  group('cullClustersForScene', () {
    final quad = _quadForLatLngBox(
      minLat: 0,
      maxLat: 10,
      minLng: 0,
      maxLng: 10,
    );
    const bounds = (minLat: 0.0, maxLat: 10.0, minLng: 0.0, maxLng: 10.0);
    // Tilt pinned at the cap throughout this group: none of these cases are
    // about the far-edge ramp (that's view_quad_test.dart's job), so max
    // tilt reproduces the near-only construction these expectations were
    // written against.
    const tiltDegrees = 60.0;
    const maxTiltDegrees = 60.0;

    test('null viewport and null quad: every cluster passes through '
        '(pre-first-idle startup)', () {
      final clusters = [
        _cluster('a', centroid: const (lat: 5.0, lng: 5.0)),
        _cluster('b', centroid: const (lat: 500.0, lng: 500.0)),
      ];

      final result = cullClustersForScene(
        clusters,
        viewportBounds: null,
        quad: null,
        tiltDegrees: tiltDegrees,
        maxTiltDegrees: maxTiltDegrees,
      );

      expect(result.map((c) => c.seed.id), ['a', 'b']);
    });

    test('null quad: behaves exactly like the plain AABB cull — today\'s '
        'startup behaviour before the first settle publishes a quad', () {
      final clusters = [
        _cluster('in', centroid: const (lat: 5.0, lng: 5.0)),
        _cluster('out', centroid: const (lat: 50.0, lng: 50.0)),
      ];

      final result = cullClustersForScene(
        clusters,
        viewportBounds: bounds,
        quad: null,
        tiltDegrees: tiltDegrees,
        maxTiltDegrees: maxTiltDegrees,
      );

      expect(result.map((c) => c.seed.id), ['in']);
    });

    test('a rotated quad rejects a centroid the AABB broad-phase alone '
        'would keep', () {
      final rotated = _rotatedQuad(quad, radians: pi / 4);
      final boxCorner = (
        lat: latDegFromMercatorYFraction(rotated.map((p) => p.my).reduce(max)),
        lng: lngDegFromMercatorXFraction(rotated.map((p) => p.mx).reduce(min)),
      );

      final result = cullClustersForScene(
        [_cluster('corner', centroid: boxCorner)],
        viewportBounds: bounds,
        quad: rotated,
        paddingFactor: 1.0,
        tiltDegrees: tiltDegrees,
        maxTiltDegrees: maxTiltDegrees,
      );

      expect(result, isEmpty);
    });

    test('the AABB broad-phase still rejects ground the quad refine would '
        'admit — a tight viewport bites even when the quad is generous', () {
      final clusters = [
        _cluster('farOut', centroid: const (lat: 500.0, lng: 500.0)),
      ];

      final result = cullClustersForScene(
        clusters,
        viewportBounds: bounds,
        quad: quad,
        paddingFactor: 100.0,
        tiltDegrees: tiltDegrees,
        maxTiltDegrees: maxTiltDegrees,
      );

      expect(result, isEmpty);
    });

    test('behind-near-edge ground within the padded quad is admitted once '
        'the padding factor covers it', () {
      // The padded quad's own near-edge midpoint at factor 3.0 — a point
      // guaranteed on the boundary of that padding (so admitted there,
      // boundary-inclusive) and, since the translation moves it strictly
      // past the raw near edge, guaranteed outside the unpadded quad.
      final paddedFar = paddedCandidacyQuad(
        quad,
        factor: 3.0,
        tiltDegrees: tiltDegrees,
        maxTiltDegrees: maxTiltDegrees,
      );
      final behindNear = (
        mx: (paddedFar[2].mx + paddedFar[3].mx) / 2,
        my: (paddedFar[2].my + paddedFar[3].my) / 2,
      );
      final behindNearLatLng = (
        lat: latDegFromMercatorYFraction(behindNear.my),
        lng: lngDegFromMercatorXFraction(behindNear.mx),
      );
      // A viewport generous enough that the broad-phase alone doesn't bite —
      // isolates the padded-quad refine as the thing under test.
      const generousBounds = (
        minLat: -50.0,
        maxLat: 50.0,
        minLng: -50.0,
        maxLng: 50.0,
      );

      final excluded = cullClustersForScene(
        [_cluster('behind', centroid: behindNearLatLng)],
        viewportBounds: generousBounds,
        quad: quad,
        paddingFactor: 1.0,
        tiltDegrees: tiltDegrees,
        maxTiltDegrees: maxTiltDegrees,
      );
      final admitted = cullClustersForScene(
        [_cluster('behind', centroid: behindNearLatLng)],
        viewportBounds: generousBounds,
        quad: quad,
        paddingFactor: 3.0,
        tiltDegrees: tiltDegrees,
        maxTiltDegrees: maxTiltDegrees,
      );

      expect(excluded, isEmpty, reason: 'unpadded: behind the near edge');
      expect(admitted.map((c) => c.seed.id), [
        'behind',
      ], reason: 'padded: within the backward pad');
    });
  });

  group('cullClustersForScene — cluster extent (radius), not bare centroid', () {
    final quad = _quadForLatLngBox(
      minLat: 0,
      maxLat: 10,
      minLng: 0,
      maxLng: 10,
    );
    // Matches the quad exactly — no manual generosity here, so the broad
    // phase's own radius expansion is what's under test in the last case
    // below.
    const tightBounds = (minLat: 0.0, maxLat: 10.0, minLng: 0.0, maxLng: 10.0);
    const tiltDegrees = 60.0;
    const maxTiltDegrees = 60.0;

    // A centroid a known mercator-fraction gap south of the quad's south
    // edge (lat 0), at the edge's own longitude midpoint — so the nearest
    // point on the quad is on that edge, not a corner, and the point-to-edge
    // distance equals `gap` exactly.
    const gap = 2.5e-6; // ~100m at this latitude
    final southEdgeMy = mercatorYFraction(0);
    final centroidMx = mercatorXFraction(5.0);
    final centroidLat = latDegFromMercatorYFraction(southEdgeMy + gap);
    final centroidLng = lngDegFromMercatorXFraction(centroidMx);
    final centroid = (lat: centroidLat, lng: centroidLng);

    // Radius metres that convert back to an exact multiple of `gap` at the
    // centroid's own latitude — the same conversion the refine itself
    // performs, so the multiple alone (not any unit juggling) decides
    // admit/exclude.
    double radiusMetresForGapMultiple(double multiple) {
      final cosLat = cos(centroidLat * pi / 180);
      return gap * multiple * 40075016.686 * cosLat;
    }

    final reachingRadius = radiusMetresForGapMultiple(1.5);
    final shortRadius = radiusMetresForGapMultiple(0.5);

    // Generous enough that the broad phase never bites — isolates the
    // refine's circle test as the only thing deciding admit/exclude.
    const generousBounds = (
      minLat: -50.0,
      maxLat: 50.0,
      minLng: -50.0,
      maxLng: 50.0,
    );

    test('a centroid outside the padded quad, whose radius reaches the '
        'quad, is admitted', () {
      final result = cullClustersForScene(
        [
          _cluster(
            'reaching',
            centroid: centroid,
            radiusMetres: reachingRadius,
          ),
        ],
        viewportBounds: generousBounds,
        quad: quad,
        paddingFactor: 1.0,
        tiltDegrees: tiltDegrees,
        maxTiltDegrees: maxTiltDegrees,
      );

      expect(result.map((c) => c.seed.id), ['reaching']);
    });

    test('a centroid outside the padded quad, whose radius falls short of '
        'the quad, stays excluded', () {
      final result = cullClustersForScene(
        [_cluster('short', centroid: centroid, radiusMetres: shortRadius)],
        viewportBounds: generousBounds,
        quad: quad,
        paddingFactor: 1.0,
        tiltDegrees: tiltDegrees,
        maxTiltDegrees: maxTiltDegrees,
      );

      expect(result, isEmpty);
    });

    test('the radius-expanded broad phase does not pre-reject the '
        'admissible cluster, even against a tight viewport matching the '
        'quad exactly', () {
      final result = cullClustersForScene(
        [
          _cluster(
            'reaching',
            centroid: centroid,
            radiusMetres: reachingRadius,
          ),
          _cluster('short', centroid: centroid, radiusMetres: shortRadius),
        ],
        viewportBounds: tightBounds,
        quad: quad,
        paddingFactor: 1.0,
        tiltDegrees: tiltDegrees,
        maxTiltDegrees: maxTiltDegrees,
      );

      expect(result.map((c) => c.seed.id), ['reaching']);
    });
  });
}

/// The four mercator corners of a lat/lng box, perimeter order (NW, NE, SE,
/// SW) — Mercator y increases southward, so the box's maxLat is its smallest
/// `my`.
List<GroundPoint> _quadForLatLngBox({
  required double minLat,
  required double maxLat,
  required double minLng,
  required double maxLng,
}) => [
  (mx: mercatorXFraction(minLng), my: mercatorYFraction(maxLat)),
  (mx: mercatorXFraction(maxLng), my: mercatorYFraction(maxLat)),
  (mx: mercatorXFraction(maxLng), my: mercatorYFraction(minLat)),
  (mx: mercatorXFraction(minLng), my: mercatorYFraction(minLat)),
];

/// [quad] turned about its own centre, so its bounding box grows past it —
/// the bearing case, without needing a camera to produce it.
List<GroundPoint> _rotatedQuad(
  List<GroundPoint> quad, {
  required double radians,
}) {
  final cx = quad.map((p) => p.mx).reduce((a, b) => a + b) / quad.length;
  final cy = quad.map((p) => p.my).reduce((a, b) => a + b) / quad.length;
  return [
    for (final p in quad)
      (
        mx: cx + (p.mx - cx) * cos(radians) - (p.my - cy) * sin(radians),
        my: cy + (p.mx - cx) * sin(radians) + (p.my - cy) * cos(radians),
      ),
  ];
}
