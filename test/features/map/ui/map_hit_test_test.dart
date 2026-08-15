import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:map_patina/map_patina.dart';

import 'package:geo_social/core/engines/clustering/marker_cluster.dart';
import 'package:geo_social/core/engines/clustering/projection.dart'
    show LocalProjection;
import 'package:geo_social/core/models/near_point.dart';
import 'package:geo_social/core/models/post_type.dart';
import 'package:geo_social/core/models/visibility.dart';
import 'package:geo_social/features/map/ui/map_screen/hulls_binding.dart'
    show HullPush;
import 'package:geo_social/features/map/ui/map_screen/map_hit_test.dart';

const _kCentroid = (lat: 51.5, lng: -0.1);

// A small triangle straddling _kCentroid. Vertex order is CCW (north,
// southwest, southeast) — the winding `convexHull` always produces and the
// hit test assumes.
const _kTriangleRing = [
  -0.1, 51.501, // north (lng, lat)
  -0.1005, 51.4995, // southwest
  -0.0995, 51.4995, // southeast
];

/// The same triangle scaled 2x about _kCentroid — what a display-inflated
/// polygon push looks like; the hit test only ever sees the ring it's
/// handed; it never re-derives or re-scales one.
const _kInflatedTriangleRing = [-0.1, 51.502, -0.101, 51.499, -0.099, 51.499];

/// An axis-aligned square straddling _kCentroid, CCW. Its east edge sits at
/// a fixed lng, straight (no corner nearby) — the containment test below
/// measures perpendicular distance off it.
final _kSquareEdgeLng = _kCentroid.lng + 0.001;
final _kSquareRing = [
  _kCentroid.lng - 0.001, _kCentroid.lat - 0.001, // sw (lng, lat)
  _kSquareEdgeLng, _kCentroid.lat - 0.001, // se
  _kSquareEdgeLng, _kCentroid.lat + 0.001, // ne
  _kCentroid.lng - 0.001, _kCentroid.lat + 0.001, // nw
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

MarkerCluster _cluster(String id) => MarkerCluster(
  seed: _seed(id),
  count: 1,
  radiusMetres: 100,
  spread: 0,
  memberIds: [id],
  hull: [_kCentroid],
  centroid: _kCentroid,
);

HullPush _push(String id, Hull hull, {bool isGhost = false}) =>
    (cluster: _cluster(id), hull: hull, isGhost: isGhost);

/// A point [metres] due north of [_kCentroid] — far enough south of the
/// pole, and small enough a distance, that the flat equirectangular
/// approximation the hit test itself uses is effectively exact, so a tap
/// built this way lands within a fraction of a metre of the target radius.
double _latMetresNorth(double metres) =>
    _kCentroid.lat + metres / 111320.0; // ~metres per degree of latitude

/// A point [metres] due east of ([lat], [lng]), projected exactly via
/// [LocalProjection] — used for the containment test, whose fixture
/// (_kSquareRing) sits off the equator far enough that [_latMetresNorth]'s
/// fixed-degree approximation wouldn't hold for a longitude offset.
({double lat, double lng}) _pointMetresEast(
  double metres, {
  required double lat,
  required double lng,
}) => LocalProjection(lat, lng).unproject(metres, 0);

void main() {
  group('polygon hit-testing (K >= 3)', () {
    Hull triangle(List<double> ring) =>
        Hull(ring: Float64List.fromList(ring), rings: 1, style: 0);

    test('a tap inside the ring hits', () {
      final push = _push('a', triangle(_kTriangleRing));
      final hit = hitTestMapTap(
        tapLat: _kCentroid.lat,
        tapLng: _kCentroid.lng,
        pushed: [push],
      );
      expect(hit, isA<LiveClusterHit>());
      expect((hit as LiveClusterHit).cluster.seed.id, 'a');
    });

    test('a tap past the true ring but inside a pushed, already-inflated ring '
        'hits — the tap test never re-derives or re-scales a ring itself', () {
      final tapLat = _kCentroid.lat + 0.0015;
      final missAtTrueRing = hitTestMapTap(
        tapLat: tapLat,
        tapLng: _kCentroid.lng,
        pushed: [_push('a', triangle(_kTriangleRing))],
      );
      expect(
        missAtTrueRing,
        isA<NoMapHit>(),
        reason: 'sanity check: this point must sit outside the true ring',
      );

      final hit = hitTestMapTap(
        tapLat: tapLat,
        tapLng: _kCentroid.lng,
        pushed: [_push('a', triangle(_kInflatedTriangleRing))],
      );
      expect(hit, isA<LiveClusterHit>());
    });

    test('a tap outside even the inflated ring misses', () {
      final hit = hitTestMapTap(
        tapLat: _kCentroid.lat + 0.01,
        tapLng: _kCentroid.lng,
        pushed: [_push('a', triangle(_kInflatedTriangleRing))],
      );
      expect(hit, isA<NoMapHit>());
    });
  });

  group('polygon hit-testing containment (K >= 3)', () {
    // The engine's inside-align, adjusting-fit brush never draws outside the
    // ring at spread 1.0 (the containment guarantee) -- so a tap just past a
    // straight edge misses even where the old overshoot pad would have
    // caught it, and a tap just inside the same edge hits, with no radius
    // pad at all.
    test('a tap just outside a ring edge misses; just inside the same edge '
        'hits', () {
      final hull = Hull(
        ring: Float64List.fromList(_kSquareRing),
        rings: 1,
        style: 0,
      );
      final justInside = _pointMetresEast(
        -1,
        lat: _kCentroid.lat,
        lng: _kSquareEdgeLng,
      );
      final justOutside = _pointMetresEast(
        1,
        lat: _kCentroid.lat,
        lng: _kSquareEdgeLng,
      );

      expect(
        hitTestMapTap(
          tapLat: justInside.lat,
          tapLng: justInside.lng,
          pushed: [_push('a', hull)],
        ),
        isA<LiveClusterHit>(),
      );
      expect(
        hitTestMapTap(
          tapLat: justOutside.lat,
          tapLng: justOutside.lng,
          pushed: [_push('a', hull)],
        ),
        isA<NoMapHit>(),
      );
    });
  });

  group('circle hit-testing (K == 1)', () {
    Hull circle(double radiusM) =>
        Hull.circle(_kCentroid.lng, _kCentroid.lat, radiusM, rings: 1);

    test('a tap just inside the radius hits', () {
      const radius = 40.0;
      final tapLat = _latMetresNorth(radius - 1);
      final hit = hitTestMapTap(
        tapLat: tapLat,
        tapLng: _kCentroid.lng,
        pushed: [_push('a', circle(radius))],
      );
      expect(hit, isA<LiveClusterHit>());
    });

    test('a tap just past the radius misses', () {
      const radius = 40.0;
      final tapLat = _latMetresNorth(radius + 1);
      final hit = hitTestMapTap(
        tapLat: tapLat,
        tapLng: _kCentroid.lng,
        pushed: [_push('a', circle(radius))],
      );
      expect(hit, isA<NoMapHit>());
    });

    test('the hit radius equals exactly what was pushed — no slop', () {
      const radius = 250.0;
      final justInside = _latMetresNorth(radius - 0.5);
      final justOutside = _latMetresNorth(radius + 0.5);
      expect(
        hitTestMapTap(
          tapLat: justInside,
          tapLng: _kCentroid.lng,
          pushed: [_push('a', circle(radius))],
        ),
        isA<LiveClusterHit>(),
      );
      expect(
        hitTestMapTap(
          tapLat: justOutside,
          tapLng: _kCentroid.lng,
          pushed: [_push('a', circle(radius))],
        ),
        isA<NoMapHit>(),
      );
    });
  });

  group('capsule hit-testing (K == 2)', () {
    // A short east-west segment through _kCentroid.
    Hull capsule(double radiusM) => Hull(
      ring: Float64List.fromList([
        _kCentroid.lng - 0.001,
        _kCentroid.lat,
        _kCentroid.lng + 0.001,
        _kCentroid.lat,
      ]),
      rings: 1,
      style: 0,
      brushM: radiusM,
    );

    test('a tap on the segment interior, within radius, hits', () {
      final hit = hitTestMapTap(
        tapLat: _kCentroid.lat,
        tapLng: _kCentroid.lng,
        pushed: [_push('a', capsule(10))],
      );
      expect(hit, isA<LiveClusterHit>());
    });

    test('a tap beyond the segment interior but within a rounded end cap '
        'still hits — distance-to-segment, not distance-to-line', () {
      // Due north of the segment's east endpoint, inside the cap radius.
      final endLng = _kCentroid.lng + 0.001;
      final hit = hitTestMapTap(
        tapLat: _latMetresNorth(8),
        tapLng: endLng,
        pushed: [_push('a', capsule(10))],
      );
      expect(hit, isA<LiveClusterHit>());
    });

    test('a tap perpendicular to the segment but past its radius misses', () {
      final hit = hitTestMapTap(
        tapLat: _latMetresNorth(15),
        tapLng: _kCentroid.lng,
        pushed: [_push('a', capsule(10))],
      );
      expect(hit, isA<NoMapHit>());
    });
  });

  group('priority', () {
    Hull triangle() =>
        Hull(ring: Float64List.fromList(_kTriangleRing), rings: 1, style: 0);

    test('a tap on a ghost sitting under a live cell picks the live one', () {
      final hit = hitTestMapTap(
        tapLat: _kCentroid.lat,
        tapLng: _kCentroid.lng,
        pushed: [
          _push('ghost', triangle(), isGhost: true),
          _push('live', triangle()),
        ],
      );
      expect(hit, isA<LiveClusterHit>());
      expect((hit as LiveClusterHit).cluster.seed.id, 'live');
    });

    test('a bare-map tap with nothing under it misses entirely', () {
      final hit = hitTestMapTap(tapLat: 0, tapLng: 0, pushed: const []);
      expect(hit, isA<NoMapHit>());
    });

    test('within one ghost/live tier, a later overlapping entry wins over '
        'an earlier one — the push-order (painter\'s order) convention', () {
      final hit = hitTestMapTap(
        tapLat: _kCentroid.lat,
        tapLng: _kCentroid.lng,
        pushed: [_push('under', triangle()), _push('over', triangle())],
      );
      expect((hit as LiveClusterHit).cluster.seed.id, 'over');
    });

    test('ghost priority is independent of push order: a live entry pushed '
        'before a ghost still wins', () {
      final hit = hitTestMapTap(
        tapLat: _kCentroid.lat,
        tapLng: _kCentroid.lng,
        pushed: [
          _push('live', triangle()),
          _push('ghost', triangle(), isGhost: true),
        ],
      );
      expect(hit, isA<LiveClusterHit>());
      expect((hit as LiveClusterHit).cluster.seed.id, 'live');
    });
  });

  group('purity — no id ever goes stale between calls', () {
    test('the same tap against a later, wholly different pushed list '
        'resolves against that list, not whatever an earlier call saw', () {
      final triangle = Hull(
        ring: Float64List.fromList(_kTriangleRing),
        rings: 1,
        style: 0,
      );

      final first = hitTestMapTap(
        tapLat: _kCentroid.lat,
        tapLng: _kCentroid.lng,
        pushed: [_push('a', triangle)],
      );
      expect((first as LiveClusterHit).cluster.seed.id, 'a');

      // 'a' is gone — as it would be after a recluster race — replaced by
      // 'b' occupying the same ground. The same tap must resolve fresh.
      final second = hitTestMapTap(
        tapLat: _kCentroid.lat,
        tapLng: _kCentroid.lng,
        pushed: [_push('b', triangle)],
      );
      expect((second as LiveClusterHit).cluster.seed.id, 'b');
    });
  });
}
