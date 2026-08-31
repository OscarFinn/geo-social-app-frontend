import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:geo_social/core/engines/clustering/cluster_rows.dart';
import 'package:geo_social/core/engines/clustering/convex_hull.dart';
import 'package:geo_social/core/engines/clustering/near_point_clusterer.dart';
import 'package:geo_social/core/engines/clustering/marker_cluster.dart';
import 'package:geo_social/core/engines/clustering/projection.dart';
import 'package:geo_social/core/engines/clustering/zoom_radius.dart';
import 'package:geo_social/core/models/near_point_columns.dart';

import '../../../support/synthetic_near_points.dart';

// All fixtures are placed relative to this centre, and the clusterer is given
// the same centre, so a point built at (east, north) metres projects back to
// ~(east, north) and the tests below can reason in plain metres.
const _baseLat = 51.5;
const _baseLng = -0.12;
final double _mPerDegLat = 6378137.0 * pi / 180;
final double _mPerDegLng = _mPerDegLat * cos(_baseLat * pi / 180);

typedef _Row = ({
  String id,
  double lat,
  double lng,
  int score,
  int publishedAtUnix,
});

_Row _pt(
  String id, {
  required double east,
  required double north,
  int score = 0,
  DateTime? published,
}) {
  return (
    id: id,
    lat: _baseLat + north / _mPerDegLat,
    lng: _baseLng + east / _mPerDegLng,
    score: score,
    publishedAtUnix:
        (published ?? DateTime(2026, 1, 1)).millisecondsSinceEpoch ~/ 1000,
  );
}

/// Builds a [NearPointColumns] from test rows; every row is public,
/// not-friend, not-own, text-only (all-zero flags) — irrelevant to these
/// geometry/ranking tests.
NearPointColumns _columns(List<_Row> rows) {
  final n = rows.length;
  final ids = [for (final r in rows) r.id];
  final lats = Float64List.fromList([for (final r in rows) r.lat]);
  final lngs = Float64List.fromList([for (final r in rows) r.lng]);
  final scores = Int32List.fromList([for (final r in rows) r.score]);
  final published = Int64List.fromList([
    for (final r in rows) r.publishedAtUnix,
  ]);
  return NearPointColumns(
    ids: ids,
    lats: lats,
    lngs: lngs,
    scores: scores,
    publishedAtTimestamps: published,
    flags: Uint8List(n),
  );
}

List<MarkerCluster> _cluster(
  List<_Row> points, {
  required double radiusMetres,
  ClusterSort sort = ClusterSort.score,
}) {
  return clusterPoints(
    points: _columns(points),
    centerLat: _baseLat,
    centerLng: _baseLng,
    radiusMetres: radiusMetres,
    sort: sort,
  );
}

MarkerCluster _seededBy(List<MarkerCluster> clusters, String id) =>
    clusters.firstWhere((c) => c.leader.id == id);

/// The ascending-(x, y, row-index) order `assignToNearestSite` requires as
/// its `sweepOrder` argument, derived from [coords] itself rather than
/// hand-arranged.
Int32List _sweepOrderOf(Float64List coords) {
  final n = coords.length ~/ 2;
  final order = List<int>.generate(n, (i) => i)
    ..sort((a, b) {
      final byX = coords[2 * a].compareTo(coords[2 * b]);
      if (byX != 0) return byX;
      final byY = coords[2 * a + 1].compareTo(coords[2 * b + 1]);
      if (byY != 0) return byY;
      return a.compareTo(b);
    });
  return Int32List.fromList(order);
}

/// True when every consecutive vertex triple in [ring] is a strict left turn
/// — a convex polygon in CCW order with no collinear or duplicate vertices,
/// which is exactly what `convexHull` guarantees for a real (≥3-vertex) hull.
bool _isConvexCcw(List<Point<double>> ring) {
  for (var i = 0; i < ring.length; i++) {
    final a = ring[i];
    final b = ring[(i + 1) % ring.length];
    final c = ring[(i + 2) % ring.length];
    final cross = (b.x - a.x) * (c.y - a.y) - (b.y - a.y) * (c.x - a.x);
    if (cross <= 0) return false;
  }
  return true;
}

/// True when [p] lies inside or exactly on the boundary of the convex, CCW
/// polygon [hull] — small epsilon to absorb the lat/lng round-trip's float
/// error.
bool _insideOrOnConvexHull(Point<double> p, List<Point<double>> hull) {
  for (var i = 0; i < hull.length; i++) {
    final a = hull[i];
    final b = hull[(i + 1) % hull.length];
    final cross = (b.x - a.x) * (p.y - a.y) - (b.y - a.y) * (p.x - a.x);
    if (cross < -1e-6) return false;
  }
  return true;
}

/// True when [p] lies strictly inside the convex, CCW polygon [hull] — on
/// the boundary or outside both return false.
bool _strictlyInsideConvexHull(Point<double> p, List<Point<double>> hull) {
  for (var i = 0; i < hull.length; i++) {
    final a = hull[i];
    final b = hull[(i + 1) % hull.length];
    final cross = (b.x - a.x) * (p.y - a.y) - (b.y - a.y) * (p.x - a.x);
    if (cross <= 0) return false;
  }
  return true;
}

/// A 100×4 rectangle (site 'a' plus 3 absorbed corners) — aspect ratio
/// (width/diameter, measured off the diagonal per the gate's own
/// definition) is ~0.08, low enough to sit below a restrictive threshold
/// and above a permissive one.
List<_Row> _sliverQuadFixture() => [
  _pt('a', east: 0, north: 0, score: 100),
  _pt('b', east: 100, north: 0, score: 1),
  _pt('c', east: 100, north: 4, score: 1),
  _pt('d', east: 0, north: 4, score: 1),
];

void main() {
  group('clusterPoints — behaviour', () {
    test(
      'the highest-ranked post seeds and claims unclaimed points within R',
      () {
        final points = [
          _pt('a', east: 0, north: 0, score: 10),
          _pt('b', east: 20, north: 0, score: 1),
          _pt('c', east: 0, north: 20, score: 1),
        ];
        final clusters = _cluster(points, radiusMetres: 50);
        expect(clusters, hasLength(1));
        expect(clusters.single.leader.id, 'a');
        expect(clusters.single.count, 3);
        expect(clusters.single.memberIds, ['a', 'b', 'c']);
      },
    );

    test('a contested point goes to the higher-ranked seed', () {
      // p sits within R of both a (score 10) and b (score 5).
      final points = [
        _pt('a', east: 0, north: 0, score: 10),
        _pt('b', east: 80, north: 0, score: 5),
        _pt('p', east: 40, north: 0, score: 1),
      ];
      final clusters = _cluster(points, radiusMetres: 50);
      expect(_seededBy(clusters, 'a').memberIds, contains('p'));
      expect(_seededBy(clusters, 'b').memberIds, isNot(contains('p')));
    });

    test(
      'a point nearer to a second site is reassigned to it under nearest-site membership',
      () {
        // Site sweep still claims p for a first (45m, within R of a, and b
        // is 60m from a — out of range — so b seeds separately). But p sits
        // only 15m from b: nearest-site membership reassigns it there,
        // regardless of which site's sweep turn reached it first.
        final points = [
          _pt('a', east: 0, north: 0, score: 10),
          _pt('b', east: 60, north: 0, score: 5),
          _pt('p', east: 45, north: 0, score: 1),
        ];
        final clusters = _cluster(points, radiusMetres: 50);
        expect(_seededBy(clusters, 'a').memberIds, ['a']);
        expect(_seededBy(clusters, 'b').memberIds, ['b', 'p']);
      },
    );

    test('equal scores → the more-recent published_at seeds first', () {
      final points = [
        _pt(
          'old',
          east: 0,
          north: 0,
          score: 5,
          published: DateTime(2026, 1, 1),
        ),
        _pt(
          'new',
          east: 20,
          north: 0,
          score: 5,
          published: DateTime(2026, 3, 1),
        ),
      ];
      final clusters = _cluster(points, radiusMetres: 50);
      expect(clusters.single.leader.id, 'new');
    });

    test('score vs new restructures membership, not just order', () {
      // Line of three, 40 m apart, R = 50 (only adjacent points reach).
      // Score sort: middle 'm' (score 9) seeds, grabs both ends → 1 cluster.
      // New sort: 'l' (newest) seeds + grabs 'm'; 'r' then stands alone → 2.
      final points = [
        _pt('l', east: 0, north: 0, score: 1, published: DateTime(2026, 5, 1)),
        _pt('m', east: 40, north: 0, score: 9, published: DateTime(2026, 1, 1)),
        _pt('r', east: 80, north: 0, score: 1, published: DateTime(2026, 3, 1)),
      ];
      final byScore = _cluster(
        points,
        radiusMetres: 50,
        sort: ClusterSort.score,
      );
      expect(byScore, hasLength(1));
      expect(byScore.single.leader.id, 'm');

      final byNew = _cluster(
        points,
        radiusMetres: 50,
        sort: ClusterSort.recency,
      );
      expect(byNew, hasLength(2));
      expect(_seededBy(byNew, 'l').memberIds, ['l', 'm']);
      expect(_seededBy(byNew, 'r').count, 1);
    });

    test('an isolated point is a standalone marker with count 1', () {
      final points = [
        _pt('a', east: 0, north: 0, score: 5),
        _pt('far', east: 1000, north: 0, score: 5),
      ];
      final clusters = _cluster(points, radiusMetres: 50);
      expect(clusters, hasLength(2));
      expect(_seededBy(clusters, 'far').count, 1);
      expect(_seededBy(clusters, 'far').spread, 0);
    });

    test('a larger radius merges what a smaller one separates', () {
      final points = [
        _pt('a', east: 0, north: 0, score: 10),
        _pt('b', east: 80, north: 0, score: 1),
      ];
      expect(_cluster(points, radiusMetres: 50), hasLength(2));
      expect(_cluster(points, radiusMetres: 100), hasLength(1));
    });
  });

  group('clusterPoints — edge cases', () {
    test('empty input → no clusters', () {
      expect(_cluster(const [], radiusMetres: 50), isEmpty);
    });

    test('single point → one standalone cluster', () {
      final clusters = _cluster([
        _pt('a', east: 0, north: 0),
      ], radiusMetres: 50);
      expect(clusters, hasLength(1));
      expect(clusters.single.count, 1);
    });

    test('every cluster carries the radius it was built with', () {
      final points = [
        _pt('a', east: 0, north: 0, score: 10),
        _pt('b', east: 2000, north: 0, score: 5), // far enough to seed its own
      ];
      final clusters = _cluster(points, radiusMetres: 50);
      expect(clusters, hasLength(2));
      for (final c in clusters) {
        expect(c.radiusMetres, 50);
      }
    });

    test('two coincident points → one cluster of two with zero spread', () {
      final points = [
        _pt('a', east: 10, north: 10, score: 5),
        _pt('b', east: 10, north: 10, score: 1),
      ];
      final clusters = _cluster(points, radiusMetres: 50);
      expect(clusters, hasLength(1));
      expect(clusters.single.count, 2);
      expect(clusters.single.spread, closeTo(0, 1e-6));
    });

    test('a point at the radius boundary is absorbed', () {
      // Exact-boundary inclusivity (distance == R) is proven with integer
      // coords in kd_tree_test; here the lat/lng→metre round-trip carries
      // sub-micron float error, so the point sits 1cm inside R to assert the
      // behaviour without a floating-point knife-edge.
      final points = [
        _pt('a', east: 0, north: 0, score: 10),
        _pt('edge', east: 49.99, north: 0, score: 1),
      ];
      final clusters = _cluster(points, radiusMetres: 50);
      expect(clusters, hasLength(1));
      expect(clusters.single.count, 2);
    });

    test(
      'chain A–B–C: C past R of A seeds its own cluster (no chained absorption)',
      () {
        // A–B = 40, B–C = 40, A–C = 80, R = 50. A grabs B; C is 80 from A so not
        // pulled in via B. C must stand alone.
        final points = [
          _pt('a', east: 0, north: 0, score: 10),
          _pt('b', east: 40, north: 0, score: 5),
          _pt('c', east: 80, north: 0, score: 1),
        ];
        final clusters = _cluster(points, radiusMetres: 50);
        expect(_seededBy(clusters, 'a').memberIds, ['a', 'b']);
        expect(_seededBy(clusters, 'c').count, 1);
      },
    );

    test('all points within R of the top seed → one cluster', () {
      final points = [
        _pt('a', east: 0, north: 0, score: 10),
        for (var i = 1; i <= 5; i++)
          _pt('p$i', east: i * 5.0, north: 0, score: 1),
      ];
      final clusters = _cluster(points, radiusMetres: 50);
      expect(clusters, hasLength(1));
      expect(clusters.single.count, 6);
    });
  });

  group('clusterPoints — invariants on random input', () {
    test('output satisfies every clustering invariant', () {
      final rng = Random(7);
      final proj = LocalProjection(_baseLat, _baseLng);

      double distById(String a, String b, List<_Row> pts) {
        final pa = pts.firstWhere((p) => p.id == a);
        final pb = pts.firstWhere((p) => p.id == b);
        final ea = proj.project(pa.lat, pa.lng);
        final eb = proj.project(pb.lat, pb.lng);
        return sqrt(pow(ea.x - eb.x, 2) + pow(ea.y - eb.y, 2));
      }

      for (var trial = 0; trial < 30; trial++) {
        final n = rng.nextInt(60);
        final points = List<_Row>.generate(
          n,
          (i) => _pt(
            'p$i',
            east: rng.nextDouble() * 600 - 300,
            north: rng.nextDouble() * 600 - 300,
            score: rng.nextInt(10),
          ),
        );
        const r = 80.0;
        final clusters = _cluster(
          points,
          radiusMetres: r,
          sort: ClusterSort.score,
        );

        // Every point belongs to exactly one cluster.
        final claimed = clusters.expand((c) => c.memberIds).toList();
        expect(claimed.toSet(), points.map((p) => p.id).toSet());
        expect(
          claimed.length,
          points.length,
          reason: 'no point in two clusters',
        );

        for (final c in clusters) {
          // The seed is the cell's leader: a member, and listed first
          // (lowest-rank member — see the dedicated no-inversion tests
          // below for the general property).
          expect(c.memberIds, contains(c.leader.id));
          expect(c.memberIds.first, c.leader.id);
          expect(c.count, c.memberIds.length);

          // Spread is the farthest member distance from the leader.
          final maxMember = c.memberIds
              .map((m) => distById(c.leader.id, m, points))
              .fold<double>(0, max);
          expect(c.spread, closeTo(maxMember, 1e-6));
        }

        // Not asserted here: "every member within R of its seed" and "no two
        // seeds within R of each other" are properties of the *site*,
        // guaranteed by the separation/coverage sweep and pinned in the
        // `selectSites` and site-relative-bounds groups below. A cell's leader
        // is not its site, so neither bound holds against `c.leader`.
      }
    });
  });

  group('selectSites', () {
    test('pins the exact site set for a hand-built fixture', () {
      // a claims p (40m, within 50m R); b sits 80m from a — out of reach — and
      // is unclaimed when its turn comes, so it seeds separately. This is the
      // exact site set the pre-split single-loop clusterer produced for this
      // fixture.
      final points = [
        _pt('a', east: 0, north: 0, score: 10),
        _pt('b', east: 80, north: 0, score: 5),
        _pt('p', east: 40, north: 0, score: 1),
      ];
      final cols = _columns(points);
      final index = buildClusterIndex(cols, _baseLat, _baseLng);
      final order = buildRankOrder(cols, ClusterSort.score);
      final sites = selectSites(
        index: index,
        rankOrder: order,
        radiusMetres: 50,
      ).siteRows;
      expect([for (final i in sites) cols.ids[i]], ['a', 'b']);
    });

    test('chain fixture: no chained absorption in the site sweep either', () {
      final points = [
        _pt('a', east: 0, north: 0, score: 10),
        _pt('b', east: 40, north: 0, score: 5),
        _pt('c', east: 80, north: 0, score: 1),
      ];
      final cols = _columns(points);
      final index = buildClusterIndex(cols, _baseLat, _baseLng);
      final order = buildRankOrder(cols, ClusterSort.score);
      final sites = selectSites(
        index: index,
        rankOrder: order,
        radiusMetres: 50,
      ).siteRows;
      expect([for (final i in sites) cols.ids[i]], ['a', 'c']);
    });

    test('respects scope: out-of-scope points can neither seed nor be '
        'claimed', () {
      final points = [
        _pt('a', east: 0, north: 0, score: 5),
        _pt('out', east: 10, north: 0, score: 100),
        _pt('c', east: 10, north: 10, score: 1),
      ];
      final cols = _columns(points);
      final index = buildClusterIndex(cols, _baseLat, _baseLng);
      final order = buildRankOrder(cols, ClusterSort.score);
      final aIdx = points.indexWhere((p) => p.id == 'a');
      final cIdx = points.indexWhere((p) => p.id == 'c');
      final sites = selectSites(
        index: index,
        rankOrder: order,
        radiusMetres: 50,
        scope: [aIdx, cIdx],
      ).siteRows;
      expect([for (final i in sites) cols.ids[i]], ['a']);
    });

    test('a site records the distance to the farthest point it claimed', () {
      // 'a' claims 'near' (20m) and 'far' (45m) within its 50m R; 'lone'
      // sits well past everything and claims nothing but itself.
      final points = [
        _pt('a', east: 0, north: 0, score: 10),
        _pt('near', east: 20, north: 0, score: 3),
        _pt('far', east: 45, north: 0, score: 1),
        _pt('lone', east: 900, north: 0, score: 5),
      ];
      final cols = _columns(points);
      final index = buildClusterIndex(cols, _baseLat, _baseLng);
      final order = buildRankOrder(cols, ClusterSort.score);
      final selection = selectSites(
        index: index,
        rankOrder: order,
        radiusMetres: 50,
      );

      expect([for (final i in selection.siteRows) cols.ids[i]], ['a', 'lone']);
      expect(selection.claimSpreads[0], closeTo(45, 1e-6));
      expect(selection.claimSpreads[1], 0);
    });

    test('claim spreads match a brute-force replay of the same sweep, and '
        'never exceed the radius, across randomised trials', () {
      final rng = Random(63);
      for (var trial = 0; trial < 20; trial++) {
        final n = rng.nextInt(70) + 1;
        final points = List<_Row>.generate(
          n,
          (i) => _pt(
            'p$i',
            east: rng.nextDouble() * 400 - 200,
            north: rng.nextDouble() * 400 - 200,
            score: rng.nextInt(4),
          ),
        );
        final cols = _columns(points);
        final index = buildClusterIndex(cols, _baseLat, _baseLng);
        final order = buildRankOrder(cols, ClusterSort.score);
        const r = 70.0;
        final selection = selectSites(
          index: index,
          rankOrder: order,
          radiusMetres: r,
        );

        // Same sweep, no kd-tree: highest-ranked unclaimed point seeds and
        // takes every unclaimed point within R, farthest one recorded.
        final claimed = List<bool>.filled(n, false);
        final expectedSites = <int>[];
        final expectedSpreads = <double>[];
        for (final seed in order.order) {
          if (claimed[seed]) continue;
          final sx = index.coords[2 * seed];
          final sy = index.coords[2 * seed + 1];
          var maxSq = 0.0;
          for (var p = 0; p < n; p++) {
            if (claimed[p]) continue;
            final dx = index.coords[2 * p] - sx;
            final dy = index.coords[2 * p + 1] - sy;
            final dSq = dx * dx + dy * dy;
            if (dSq > r * r) continue;
            claimed[p] = true;
            if (dSq > maxSq) maxSq = dSq;
          }
          expectedSites.add(seed);
          expectedSpreads.add(maxSq == 0 ? 0 : sqrt(maxSq));
        }

        expect(selection.siteRows, expectedSites, reason: 'trial $trial sites');
        expect(
          selection.claimSpreads,
          expectedSpreads,
          reason: 'trial $trial claim spreads',
        );
        for (final s in selection.claimSpreads) {
          expect(s, lessThanOrEqualTo(r + 1e-9));
        }
      }
    });

    test('sites are pairwise more than R apart, across randomised trials', () {
      final rng = Random(3);
      for (var trial = 0; trial < 30; trial++) {
        final n = rng.nextInt(60);
        final points = List<_Row>.generate(
          n,
          (i) => _pt(
            'p$i',
            east: rng.nextDouble() * 600 - 300,
            north: rng.nextDouble() * 600 - 300,
            score: rng.nextInt(10),
          ),
        );
        final cols = _columns(points);
        const r = 80.0;
        final index = buildClusterIndex(cols, _baseLat, _baseLng);
        final order = buildRankOrder(cols, ClusterSort.score);
        final sites = selectSites(
          index: index,
          rankOrder: order,
          radiusMetres: r,
        ).siteRows;
        for (var i = 0; i < sites.length; i++) {
          for (var j = i + 1; j < sites.length; j++) {
            final dx = index.coords[2 * sites[i]] - index.coords[2 * sites[j]];
            final dy =
                index.coords[2 * sites[i] + 1] - index.coords[2 * sites[j] + 1];
            expect(
              sqrt(dx * dx + dy * dy),
              greaterThan(r - 1e-6),
              reason: 'sites ${sites[i]} and ${sites[j]} too close',
            );
          }
        }
      }
    });
  });

  group('A/B/C/D worked example', () {
    test(
      'nearest-site membership splits {A} and {B, C, D}, second cell led by B',
      () {
        final points = [
          _pt('A', east: 0, north: 0, score: 50),
          _pt('D', east: 30, north: 0, score: 10),
          _pt('B', east: 40, north: 0, score: 40),
          _pt('C', east: 50, north: 0, score: 30),
        ];
        final clusters = _cluster(points, radiusMetres: 45);

        expect(clusters, hasLength(2));
        expect(clusters.map((c) => c.leader.id).toList(), ['A', 'B']);
        expect(_seededBy(clusters, 'A').memberIds, ['A']);
        expect(_seededBy(clusters, 'A').count, 1);
        // B outranks C and D (its co-members) and outranks the site C too —
        // B, not C, is the marker for this cell.
        expect(_seededBy(clusters, 'B').memberIds, ['B', 'C', 'D']);
        expect(_seededBy(clusters, 'B').count, 3);
      },
    );
  });

  group('leader — no-inversion property', () {
    test('leader is the min-rank member of every emitted cell, even when a '
        'non-site member outranks its site', () {
      // Site sweep: Z (rank 0) claims Y (40m, within 45m R); X (50m from
      // Z) is out of Z's reach and seeds separately. Sites = {Z, X}.
      // Nearest-site: Y is 40m from Z but only 10m from X, so it lands in
      // X's cell — where its score (60) outranks X's (50). The leader
      // must be Y, not the site X.
      final points = [
        _pt('Z', east: 0, north: 0, score: 100),
        _pt('Y', east: 40, north: 0, score: 60),
        _pt('X', east: 50, north: 0, score: 50),
      ];
      final clusters = _cluster(points, radiusMetres: 45);

      expect(clusters, hasLength(2));
      expect(_seededBy(clusters, 'Z').memberIds, ['Z']);
      final xCell = clusters.firstWhere((c) => c.memberIds.contains('X'));
      expect(xCell.leader.id, 'Y');
      expect(xCell.memberIds, ['Y', 'X']);
    });

    test(
      'every emitted cell leader is its min-rank member, across randomised trials',
      () {
        final rng = Random(9);
        for (var trial = 0; trial < 20; trial++) {
          final n = rng.nextInt(60) + 1;
          final points = List<_Row>.generate(
            n,
            (i) => _pt(
              'p$i',
              east: rng.nextDouble() * 400 - 200,
              north: rng.nextDouble() * 400 - 200,
              score: rng.nextInt(10),
            ),
          );
          final cols = _columns(points);
          const r = 60.0;
          final index = buildClusterIndex(cols, _baseLat, _baseLng);
          final order = buildRankOrder(cols, ClusterSort.score);
          final rows = nearPointClusterRows(
            index: index,
            rankOrder: order,
            radiusMetres: r,
          );
          for (var c = 0; c < rows.leaderRows.length; c++) {
            final memberSlice = rows.memberRows.sublist(
              rows.memberOffsets[c],
              rows.memberOffsets[c + 1],
            );
            final minRankMember = memberSlice.reduce(
              (a, b) => order.rank[a] < order.rank[b] ? a : b,
            );
            expect(
              rows.leaderRows[c],
              minRankMember,
              reason: 'cell $c leader must be its min-rank member',
            );
          }
        }
      },
    );
  });

  group('nearPointClusterRows — determinism', () {
    test('identical input yields byte-identical ClusterRows', () {
      final points = generateSyntheticNearPoints(n: 500, seed: 55);
      final index = buildClusterIndex(points, _baseLat, _baseLng);
      final order = buildRankOrder(points, ClusterSort.score);
      final first = nearPointClusterRows(
        index: index,
        rankOrder: order,
        radiusMetres: 60,
      );
      final second = nearPointClusterRows(
        index: index,
        rankOrder: order,
        radiusMetres: 60,
      );

      expect(first.leaderRows, second.leaderRows);
      expect(first.memberRows, second.memberRows);
      expect(first.memberOffsets, second.memberOffsets);
      expect(first.spreads, second.spreads);
      expect(first.hullLats, second.hullLats);
      expect(first.hullLngs, second.hullLngs);
      expect(first.hullOffsets, second.hullOffsets);
    });
  });

  group('assignToNearestSite / nearPointClusterRows — site-relative bounds', () {
    test(
      'every member lies within R of its cluster\'s site, across randomised trials',
      () {
        final rng = Random(21);
        for (var trial = 0; trial < 20; trial++) {
          final n = rng.nextInt(60);
          final points = List<_Row>.generate(
            n,
            (i) => _pt(
              'p$i',
              east: rng.nextDouble() * 600 - 300,
              north: rng.nextDouble() * 600 - 300,
              score: rng.nextInt(10),
            ),
          );
          final cols = _columns(points);
          const r = 80.0;
          final index = buildClusterIndex(cols, _baseLat, _baseLng);
          final order = buildRankOrder(cols, ClusterSort.score);
          final siteRows = selectSites(
            index: index,
            rankOrder: order,
            radiusMetres: r,
          ).siteRows;
          final rows = nearPointClusterRows(
            index: index,
            rankOrder: order,
            radiusMetres: r,
          );

          expect(
            rows.leaderRows.length,
            siteRows.length,
            reason: 'cell count == site count',
          );
          for (var c = 0; c < siteRows.length; c++) {
            final siteIdx = siteRows[c];
            final sx = index.coords[2 * siteIdx];
            final sy = index.coords[2 * siteIdx + 1];
            for (
              var j = rows.memberOffsets[c];
              j < rows.memberOffsets[c + 1];
              j++
            ) {
              final m = rows.memberRows[j];
              final dx = index.coords[2 * m] - sx;
              final dy = index.coords[2 * m + 1] - sy;
              expect(sqrt(dx * dx + dy * dy), lessThanOrEqualTo(r + 1e-6));
            }
          }
        }
      },
    );
  });

  group('assignToNearestSite — AssignBreakdown', () {
    test('sitesOut/pointsInScope match the sweep, every accumulator is '
        'non-negative, and the rows are unchanged from the same sweep run '
        'through nearPointClusterRows', () {
      final points = List<_Row>.generate(
        40,
        (i) =>
            _pt('p$i', east: (i % 8) * 40.0, north: (i ~/ 8) * 40.0, score: i),
      );
      final cols = _columns(points);
      final index = buildClusterIndex(cols, _baseLat, _baseLng);
      final order = buildRankOrder(cols, ClusterSort.score);
      const r = 30.0;
      final siteRows = selectSites(
        index: index,
        rankOrder: order,
        radiusMetres: r,
      ).siteRows;

      final result = assignToNearestSite(
        index: index,
        rankOrder: order,
        siteRows: siteRows,
        radiusMetres: r,
        sweepOrder: _sweepOrderOf(index.coords),
      );

      expect(result.timings.sitesOut, siteRows.length);
      expect(result.timings.pointsInScope, points.length);
      expect(result.timings.siteTreeBuildMs, greaterThanOrEqualTo(0));
      expect(result.timings.nearestQueriesMs, greaterThanOrEqualTo(0));
      expect(result.timings.bucketRankSortMs, greaterThanOrEqualTo(0));
      expect(result.timings.spreadCentroidMs, greaterThanOrEqualTo(0));
      expect(result.timings.hullBuildMs, greaterThanOrEqualTo(0));
      expect(result.timings.outputPackMs, greaterThanOrEqualTo(0));

      // convexHull runs once per emitted cell, so the call/point counts land
      // on the same totals the cell count and scope size already pin.
      expect(result.timings.hullSortMs, greaterThanOrEqualTo(0));
      expect(
        result.timings.hullSortMs,
        lessThanOrEqualTo(result.timings.hullBuildMs),
      );
      expect(result.timings.hullCalls, result.timings.sitesOut);
      expect(result.timings.hullPoints, result.timings.pointsInScope);

      // No sub-layer was requested, so the sub-hull side of the sink never
      // ran — every field here reads the sink's untouched zero state.
      expect(result.timings.subHullBuildMs, 0);
      expect(result.timings.subHullSortMs, 0);
      expect(result.timings.subHullCalls, 0);
      expect(result.timings.subHullPoints, 0);

      // The breakdown rides alongside the rows -- it never changes them.
      final rows = nearPointClusterRows(
        index: index,
        rankOrder: order,
        radiusMetres: r,
      );
      expect(result.rows.leaderRows, rows.leaderRows);
      expect(result.rows.memberRows, rows.memberRows);
      expect(result.rows.memberOffsets, rows.memberOffsets);
      expect(result.rows.spreads, rows.spreads);
      expect(result.rows.hullLats, rows.hullLats);
      expect(result.rows.centroidLats, rows.centroidLats);
    });

    test('a scoped sweep reports pointsInScope as the scope length, not the '
        'full resident count', () {
      final points = List<_Row>.generate(
        10,
        (i) => _pt('p$i', east: i * 10.0, north: 0, score: i),
      );
      final cols = _columns(points);
      final index = buildClusterIndex(cols, _baseLat, _baseLng);
      final order = buildRankOrder(cols, ClusterSort.score);
      const scope = [0, 1, 2, 3];
      final siteRows = selectSites(
        index: index,
        rankOrder: order,
        radiusMetres: 5,
        scope: scope,
      ).siteRows;

      final result = assignToNearestSite(
        index: index,
        rankOrder: order,
        siteRows: siteRows,
        radiusMetres: 5,
        sweepOrder: _sweepOrderOf(index.coords),
        scope: scope,
      );

      expect(result.timings.pointsInScope, scope.length);
    });
  });

  group('measureCellExtents', () {
    const divisor = 1.5;
    const floorMetres = 5.0;

    test('measures each cell\'s mean and farthest-member distance, matching '
        'an independent re-derivation from the same cellOf', () {
      // Two cells, well apart: cell 0 an asymmetric triangle (site not at
      // its own centroid), cell 1 a single far-off point.
      final cols = _columns([
        _pt('a', east: 0, north: 0, score: 100),
        _pt('b', east: 90, north: 0, score: 10),
        _pt('c', east: 0, north: 30, score: 5),
        _pt('solo', east: 5000, north: 0, score: 1),
      ]);
      final index = buildClusterIndex(cols, _baseLat, _baseLng);
      // a/b/c → cell 0, solo → cell 1, row 3 marked out of scope by -1 isn't
      // exercised here (see the dedicated out-of-scope test below).
      final cellOf = Int32List.fromList([0, 0, 0, 1]);

      final subRadii = measureCellExtents(
        index: index,
        cellOf: cellOf,
        cellCount: 2,
        divisor: divisor,
        floorMetres: floorMetres,
      );

      double extentOf(List<int> members) {
        var sumX = 0.0, sumY = 0.0;
        for (final m in members) {
          sumX += index.coords[2 * m];
          sumY += index.coords[2 * m + 1];
        }
        final meanX = sumX / members.length;
        final meanY = sumY / members.length;
        var maxSq = 0.0;
        for (final m in members) {
          final dx = index.coords[2 * m] - meanX;
          final dy = index.coords[2 * m + 1] - meanY;
          final dSq = dx * dx + dy * dy;
          if (dSq > maxSq) maxSq = dSq;
        }
        return sqrt(maxSq);
      }

      final extent0 = extentOf([0, 1, 2]);
      expect(
        subRadii[0],
        closeTo(
          subdivisionRadiusMetres(
            extent0,
            divisor: divisor,
            floorMetres: floorMetres,
          ),
          1e-6,
        ),
      );
      // A single-member cell's mean is itself, so its extent is 0 — the
      // sentinel, whatever floorMetres is tuned to.
      expect(subRadii[1], 0);
    });

    test('a cell at or under the floor once divided gets the sentinel 0, '
        'not the floored value subdivisionRadiusMetres would return', () {
      // Symmetric pair: mean is the midpoint, so the measured extent is
      // half the pair's separation. Chosen so extent / divisor sits clearly
      // under the floor rather than riding its exact edge, which the lat/lng
      // round trip could tip either way.
      final separation = divisor * floorMetres;
      final cols = _columns([
        _pt('a', east: 0, north: 0, score: 100),
        _pt('b', east: separation, north: 0, score: 10),
      ]);
      final index = buildClusterIndex(cols, _baseLat, _baseLng);
      final cellOf = Int32List.fromList([0, 0]);

      final subRadii = measureCellExtents(
        index: index,
        cellOf: cellOf,
        cellCount: 1,
        divisor: divisor,
        floorMetres: floorMetres,
      );

      expect(subRadii[0], 0);
    });

    test('a cell comfortably above the floor gets a real radius equal to '
        'subdivisionRadiusMetres of its measured extent', () {
      final separation = 20 * divisor * floorMetres;
      final cols = _columns([
        _pt('a', east: 0, north: 0, score: 100),
        _pt('b', east: separation, north: 0, score: 10),
      ]);
      final index = buildClusterIndex(cols, _baseLat, _baseLng);
      final cellOf = Int32List.fromList([0, 0]);

      final subRadii = measureCellExtents(
        index: index,
        cellOf: cellOf,
        cellCount: 1,
        divisor: divisor,
        floorMetres: floorMetres,
      );

      final expectedExtent = separation / 2;
      expect(
        subRadii[0],
        closeTo(
          subdivisionRadiusMetres(
            expectedExtent,
            divisor: divisor,
            floorMetres: floorMetres,
          ),
          1e-6,
        ),
      );
      expect(subRadii[0], greaterThan(floorMetres));
    });

    test('a row marked out of scope (-1) never contributes to any cell\'s '
        'mean or extent', () {
      final cols = _columns([
        _pt('a', east: 0, north: 0, score: 100),
        _pt('b', east: 10, north: 0, score: 10),
        // Far outlier that would blow up cell 0's extent if it leaked in.
        _pt('outside', east: 100000, north: 0, score: 1),
      ]);
      final index = buildClusterIndex(cols, _baseLat, _baseLng);
      final cellOf = Int32List.fromList([0, 0, -1]);

      final subRadii = measureCellExtents(
        index: index,
        cellOf: cellOf,
        cellCount: 1,
        divisor: divisor,
        floorMetres: floorMetres,
      );

      // Just 'a' and 'b', 10 m apart: extent 5 m either side of the floor
      // depending on how floorMetres is tuned, but always far below what
      // the 100 km outlier would have produced.
      expect(subRadii[0], lessThan(1000));
    });

    test('an empty cell (no members assigned) reads the sentinel 0', () {
      final cols = _columns([_pt('a', east: 0, north: 0, score: 100)]);
      final index = buildClusterIndex(cols, _baseLat, _baseLng);
      final cellOf = Int32List.fromList([-1]);

      final subRadii = measureCellExtents(
        index: index,
        cellOf: cellOf,
        cellCount: 1,
        divisor: divisor,
        floorMetres: floorMetres,
      );

      expect(subRadii[0], 0);
    });
  });

  group('nearPointCluster — scoped nearest-site + leader', () {
    test('nearest-site reassignment and leader selection apply within scope, '
        'ignoring out-of-scope points', () {
      final points = [
        _pt('a', east: 0, north: 0, score: 10),
        _pt('b', east: 60, north: 0, score: 5),
        _pt('p', east: 45, north: 0, score: 1),
        _pt('out', east: 1000, north: 0, score: 100),
      ];
      final cols = _columns(points);
      final index = buildClusterIndex(cols, _baseLat, _baseLng);
      final order = buildRankOrder(cols, ClusterSort.score);
      final aIdx = points.indexWhere((p) => p.id == 'a');
      final bIdx = points.indexWhere((p) => p.id == 'b');
      final pIdx = points.indexWhere((p) => p.id == 'p');

      final clusters = nearPointCluster(
        points: cols,
        index: index,
        rankOrder: order,
        radiusMetres: 50,
        scope: [aIdx, bIdx, pIdx],
      );

      expect(clusters, hasLength(2));
      expect(_seededBy(clusters, 'a').memberIds, ['a']);
      // p (45m from a, 15m from b) is nearer b — reassigned under
      // nearest-site, same as the unscoped case; 'out' never seeds or is
      // claimed despite outranking everything.
      expect(_seededBy(clusters, 'b').memberIds, ['b', 'p']);
    });
  });

  group('nearPointCluster — scoped', () {
    // Builds the index/rankOrder split so tests can call nearPointCluster
    // directly with a scope, bypassing the whole-set clusterPoints wrapper.
    ({NearPointColumns cols, ClusterIndex index, RankOrder order}) build(
      List<_Row> points,
    ) {
      final cols = _columns(points);
      return (
        cols: cols,
        index: buildClusterIndex(cols, _baseLat, _baseLng),
        order: buildRankOrder(cols, ClusterSort.score),
      );
    }

    test('null scope reproduces the whole-set flat pass', () {
      final points = [
        _pt('a', east: 0, north: 0, score: 10),
        _pt('b', east: 20, north: 0, score: 1),
        _pt('c', east: 500, north: 0, score: 5),
      ];
      final (:cols, :index, :order) = build(points);

      final scoped = nearPointCluster(
        points: cols,
        index: index,
        rankOrder: order,
        radiusMetres: 50,
      );
      final flat = clusterPoints(
        points: cols,
        centerLat: _baseLat,
        centerLng: _baseLng,
        radiusMetres: 50,
        sort: ClusterSort.score,
      );

      expect(scoped.length, flat.length);
      for (var i = 0; i < scoped.length; i++) {
        expect(scoped[i].leader.id, flat[i].leader.id);
        expect(scoped[i].memberIds, flat[i].memberIds);
      }
    });

    test('a scope clusters only its own points — a higher-scored out-of-scope '
        'point sitting among them does not steal the seed', () {
      final points = [
        _pt('a', east: 0, north: 0, score: 5),
        _pt('out', east: 10, north: 0, score: 100), // excluded from scope
        _pt('c', east: 10, north: 10, score: 1),
      ];
      final (:cols, :index, :order) = build(points);
      final aIdx = points.indexWhere((p) => p.id == 'a');
      final cIdx = points.indexWhere((p) => p.id == 'c');

      final clusters = nearPointCluster(
        points: cols,
        index: index,
        rankOrder: order,
        radiusMetres: 50,
        scope: [aIdx, cIdx],
      );

      expect(clusters, hasLength(1));
      expect(clusters.single.leader.id, 'a');
      expect(clusters.single.memberIds, containsAll(['a', 'c']));
      expect(clusters.single.memberIds, isNot(contains('out')));
    });

    test('an out-of-scope point in range is neither a seed nor a member', () {
      final points = [
        _pt('a', east: 0, north: 0, score: 5),
        _pt('out', east: 10, north: 0, score: 1),
      ];
      final (:cols, :index, :order) = build(points);
      final aIdx = points.indexWhere((p) => p.id == 'a');

      final clusters = nearPointCluster(
        points: cols,
        index: index,
        rankOrder: order,
        radiusMetres: 50,
        scope: [aIdx],
      );

      expect(clusters, hasLength(1));
      expect(clusters.single.leader.id, 'a');
      expect(clusters.single.count, 1);
    });

    test('empty scope → no clusters', () {
      final points = [_pt('a', east: 0, north: 0, score: 5)];
      final (:cols, :index, :order) = build(points);

      final clusters = nearPointCluster(
        points: cols,
        index: index,
        rankOrder: order,
        radiusMetres: 50,
        scope: const [],
      );

      expect(clusters, isEmpty);
    });
  });

  group('clusterPoints — determinism', () {
    test('same input produces identical output on repeated calls', () {
      final rng = Random(99);
      final points = List<_Row>.generate(
        50,
        (i) => _pt(
          'p$i',
          east: rng.nextDouble() * 400 - 200,
          north: rng.nextDouble() * 400 - 200,
          score: rng.nextInt(20),
        ),
      );

      final first = _cluster(points, radiusMetres: 60);
      final second = _cluster(points, radiusMetres: 60);

      expect(first.length, second.length);
      for (var i = 0; i < first.length; i++) {
        expect(
          first[i].leader.id,
          second[i].leader.id,
          reason: 'cluster $i seed',
        );
        expect(first[i].count, second[i].count, reason: 'cluster $i count');
        expect(
          first[i].spread,
          closeTo(second[i].spread, 1e-9),
          reason: 'cluster $i spread',
        );
        expect(
          first[i].memberIds,
          second[i].memberIds,
          reason: 'cluster $i memberIds',
        );
      }
    });
  });

  group(
    'nearPointClusterRows / materializeClusters — equivalence with nearPointCluster',
    () {
      // The engine split's core guarantee: rebuilding via the row-based path
      // must reproduce exactly what the pre-split nearPointCluster builds, for
      // every fixture already pinned above plus randomised and large inputs.
      List<MarkerCluster> viaRows(
        NearPointColumns points, {
        required double radiusMetres,
        ClusterSort sort = ClusterSort.score,
      }) {
        final index = buildClusterIndex(points, _baseLat, _baseLng);
        final order = buildRankOrder(points, sort);
        final rows = nearPointClusterRows(
          index: index,
          rankOrder: order,
          radiusMetres: radiusMetres,
        );
        return materializeClusters(points, rows, radiusMetres);
      }

      void expectSameClusters(List<MarkerCluster> a, List<MarkerCluster> b) {
        expect(a.length, b.length);
        for (var i = 0; i < a.length; i++) {
          expect(a[i].leader.id, b[i].leader.id, reason: 'cluster $i seed');
          expect(a[i].count, b[i].count, reason: 'cluster $i count');
          expect(
            a[i].radiusMetres,
            b[i].radiusMetres,
            reason: 'cluster $i radius',
          );
          expect(
            a[i].spread,
            closeTo(b[i].spread, 1e-9),
            reason: 'cluster $i spread',
          );
          expect(
            a[i].memberIds,
            b[i].memberIds,
            reason: 'cluster $i memberIds',
          );
          expect(a[i].hull, b[i].hull, reason: 'cluster $i hull');
          expect(a[i].centroid, b[i].centroid, reason: 'cluster $i centroid');
        }
      }

      test('matches on the hand-built fixtures used above', () {
        final fixtures = <List<_Row>>[
          [
            _pt('a', east: 0, north: 0, score: 10),
            _pt('b', east: 20, north: 0, score: 1),
            _pt('c', east: 0, north: 20, score: 1),
          ],
          [
            _pt('a', east: 0, north: 0, score: 10),
            _pt('b', east: 80, north: 0, score: 5),
            _pt('p', east: 40, north: 0, score: 1),
          ],
          [
            _pt('a', east: 0, north: 0, score: 10),
            _pt('b', east: 40, north: 0, score: 5),
            _pt('c', east: 80, north: 0, score: 1),
          ],
          [
            _pt('a', east: 0, north: 0, score: 5),
            _pt('far', east: 1000, north: 0, score: 5),
          ],
          [_pt('a', east: 0, north: 0)],
        ];
        for (final points in fixtures) {
          final cols = _columns(points);
          final expected = _cluster(points, radiusMetres: 50);
          final actual = viaRows(cols, radiusMetres: 50);
          expectSameClusters(actual, expected);
        }
      });

      test(
        'matches across the random-fixture generator used by the invariants test',
        () {
          final rng = Random(7);
          for (var trial = 0; trial < 30; trial++) {
            final n = rng.nextInt(60);
            final points = List<_Row>.generate(
              n,
              (i) => _pt(
                'p$i',
                east: rng.nextDouble() * 600 - 300,
                north: rng.nextDouble() * 600 - 300,
                score: rng.nextInt(10),
              ),
            );
            final cols = _columns(points);
            final expected = _cluster(
              points,
              radiusMetres: 80,
              sort: ClusterSort.score,
            );
            final actual = viaRows(cols, radiusMetres: 80);
            expectSameClusters(actual, expected);
          }
        },
      );

      test('matches on a seeded 5k-point synthetic set across radii', () {
        final points = generateSyntheticNearPoints(n: 5000, seed: 123);
        for (final r in [20.0, 60.0, 150.0]) {
          final expected = clusterPoints(
            points: points,
            centerLat: _baseLat,
            centerLng: _baseLng,
            radiusMetres: r,
            sort: ClusterSort.score,
          );
          final actual = viaRows(points, radiusMetres: r);
          expectSameClusters(actual, expected);
        }
      });
    },
  );

  group('buildClusterIndexXY — equivalence with buildClusterIndex', () {
    test('coords array element-equal for hand-built points', () {
      final points = [
        _pt('a', east: 0, north: 0, score: 10),
        _pt('b', east: 120, north: -45, score: 1),
        _pt('c', east: -80, north: 200, score: 1),
      ];
      final cols = _columns(points);
      final viaColumns = buildClusterIndex(cols, _baseLat, _baseLng);
      final viaXY = buildClusterIndexXY(
        lats: cols.lats,
        lngs: cols.lngs,
        centerLat: _baseLat,
        centerLng: _baseLng,
      );
      expect(viaXY.coords, viaColumns.coords);
      expect(viaXY.centerLat, viaColumns.centerLat);
    });

    test('tree queries agree on a handful of probes', () {
      final rng = Random(5);
      final points = List<_Row>.generate(
        200,
        (i) => _pt(
          'p$i',
          east: rng.nextDouble() * 600 - 300,
          north: rng.nextDouble() * 600 - 300,
          score: rng.nextInt(10),
        ),
      );
      final cols = _columns(points);
      final viaColumns = buildClusterIndex(cols, _baseLat, _baseLng);
      final viaXY = buildClusterIndexXY(
        lats: cols.lats,
        lngs: cols.lngs,
        centerLat: _baseLat,
        centerLng: _baseLng,
      );
      for (final probe in [(0.0, 0.0), (100.0, -50.0), (-200.0, 250.0)]) {
        final claimedA = List<bool>.filled(cols.length, false);
        final claimedB = List<bool>.filled(cols.length, false);
        final a = viaColumns.tree.within(probe.$1, probe.$2, 80, claimedA)
          ..sort();
        final b = viaXY.tree.within(probe.$1, probe.$2, 80, claimedB)..sort();
        expect(a, b);
      }
    });
  });

  group('buildRankOrderTyped — equivalence with buildRankOrder', () {
    RankOrder viaTyped(NearPointColumns cols, ClusterSort sort) =>
        buildRankOrderTyped(
          ids: cols.ids,
          scores: cols.scores,
          publishedAtSeconds: cols.publishedAtTimestamps,
          sort: sort,
        );

    void expectSameOrder(RankOrder a, RankOrder b) {
      expect(a.order, b.order);
      expect(a.rank, b.rank);
    }

    test('score sort, no ties', () {
      final points = [
        _pt('a', east: 0, north: 0, score: 10),
        _pt('b', east: 20, north: 0, score: 1),
        _pt('c', east: 0, north: 20, score: 5),
      ];
      final cols = _columns(points);
      expectSameOrder(
        viaTyped(cols, ClusterSort.score),
        buildRankOrder(cols, ClusterSort.score),
      );
    });

    test('recency sort, no ties', () {
      final points = [
        _pt('a', east: 0, north: 0, published: DateTime(2026, 1, 1)),
        _pt('b', east: 20, north: 0, published: DateTime(2026, 3, 1)),
        _pt('c', east: 0, north: 20, published: DateTime(2026, 2, 1)),
      ];
      final cols = _columns(points);
      expectSameOrder(
        viaTyped(cols, ClusterSort.recency),
        buildRankOrder(cols, ClusterSort.recency),
      );
    });

    test(
      'score sort id-tiebreak: equal score and published_at, distinct ids',
      () {
        final published = DateTime(2026, 1, 1);
        final points = [
          _pt('zeta', east: 0, north: 0, score: 5, published: published),
          _pt('alpha', east: 20, north: 0, score: 5, published: published),
          _pt('mu', east: 0, north: 20, score: 5, published: published),
        ];
        final cols = _columns(points);
        final typed = viaTyped(cols, ClusterSort.score);
        expectSameOrder(typed, buildRankOrder(cols, ClusterSort.score));
        // Full tie → ids sort ascending: alpha, mu, zeta.
        expect(
          [for (final i in typed.order) cols.ids[i]],
          ['alpha', 'mu', 'zeta'],
        );
      },
    );

    test('recency sort id-tiebreak: equal published_at, distinct ids', () {
      final published = DateTime(2026, 1, 1);
      final points = [
        _pt('zeta', east: 0, north: 0, score: 9, published: published),
        _pt('alpha', east: 20, north: 0, score: 1, published: published),
      ];
      final cols = _columns(points);
      final typed = viaTyped(cols, ClusterSort.recency);
      expectSameOrder(typed, buildRankOrder(cols, ClusterSort.recency));
      expect([for (final i in typed.order) cols.ids[i]], ['alpha', 'zeta']);
    });

    test('a seeded random set across both sorts', () {
      final points = generateSyntheticNearPoints(n: 3000, seed: 77);
      for (final sort in ClusterSort.values) {
        expectSameOrder(viaTyped(points, sort), buildRankOrder(points, sort));
      }
    });
  });

  group('nearPointClusterRows — scope passthrough', () {
    test('matches nearPointCluster(scope:) on a scoped fixture', () {
      final points = [
        _pt('a', east: 0, north: 0, score: 5),
        _pt('out', east: 10, north: 0, score: 100),
        _pt('c', east: 10, north: 10, score: 1),
      ];
      final cols = _columns(points);
      final index = buildClusterIndex(cols, _baseLat, _baseLng);
      final order = buildRankOrder(cols, ClusterSort.score);
      final aIdx = points.indexWhere((p) => p.id == 'a');
      final cIdx = points.indexWhere((p) => p.id == 'c');
      final scope = [aIdx, cIdx];

      final expected = nearPointCluster(
        points: cols,
        index: index,
        rankOrder: order,
        radiusMetres: 50,
        scope: scope,
      );
      final rows = nearPointClusterRows(
        index: index,
        rankOrder: order,
        radiusMetres: 50,
        scope: scope,
      );
      final actual = materializeClusters(cols, rows, 50);

      expect(actual.length, expected.length);
      for (var i = 0; i < actual.length; i++) {
        expect(actual[i].leader.id, expected[i].leader.id);
        expect(actual[i].memberIds, expected[i].memberIds);
      }
    });

    test('empty scope → empty rows, matching nearPointCluster', () {
      final points = [_pt('a', east: 0, north: 0, score: 5)];
      final cols = _columns(points);
      final index = buildClusterIndex(cols, _baseLat, _baseLng);
      final order = buildRankOrder(cols, ClusterSort.score);

      final expected = nearPointCluster(
        points: cols,
        index: index,
        rankOrder: order,
        radiusMetres: 50,
        scope: const [],
      );
      final rows = nearPointClusterRows(
        index: index,
        rankOrder: order,
        radiusMetres: 50,
        scope: const [],
      );
      expect(rows.leaderRows, isEmpty);
      expect(materializeClusters(cols, rows, 50), expected);
      expect(expected, isEmpty);
    });
  });

  group('hull + centroid — non-degenerate cell', () {
    test('a >=3-member non-collinear cell has a hull that is convex, CCW, and '
        'contains every member; its centroid equals polygonCentroid of the '
        'hull and lies inside it', () {
      // 'center' outranks and absorbs the four points around it. The
      // diamond they form has 'center' as an interior point, so the hull
      // must drop it and keep exactly the four outer vertices.
      final points = [
        _pt('center', east: 0, north: 0, score: 100),
        _pt('n', east: 0, north: 40, score: 1),
        _pt('e', east: 40, north: 0, score: 1),
        _pt('s', east: 0, north: -40, score: 1),
        _pt('w', east: -40, north: 0, score: 1),
      ];
      final clusters = _cluster(points, radiusMetres: 60);
      expect(clusters, hasLength(1));
      final cluster = clusters.single;

      expect(cluster.hull.length, greaterThanOrEqualTo(3));

      final proj = LocalProjection(_baseLat, _baseLng);
      final hullMetres = [
        for (final v in cluster.hull) proj.project(v.lat, v.lng),
      ];
      expect(_isConvexCcw(hullMetres), isTrue);

      for (final row in points) {
        final m = proj.project(row.lat, row.lng);
        expect(
          _insideOrOnConvexHull(m, hullMetres),
          isTrue,
          reason: '${row.id} must be inside or on the hull',
        );
      }

      final hullCoords = Float64List(hullMetres.length * 2);
      for (var i = 0; i < hullMetres.length; i++) {
        hullCoords[2 * i] = hullMetres[i].x;
        hullCoords[2 * i + 1] = hullMetres[i].y;
      }
      final expectedCentroid = polygonCentroid([
        for (var i = 0; i < hullMetres.length; i++) i,
      ], hullCoords);
      final centroidMetres = proj.project(
        cluster.centroid.lat,
        cluster.centroid.lng,
      );
      expect(centroidMetres.x, closeTo(expectedCentroid.x, 1e-6));
      expect(centroidMetres.y, closeTo(expectedCentroid.y, 1e-6));
      expect(_insideOrOnConvexHull(centroidMetres, hullMetres), isTrue);
    });
  });

  group('hull + centroid — disjointness', () {
    test("no member of one cell lies strictly inside another cell's hull "
        '(two well-separated, non-degenerate quads)', () {
      final points = [
        _pt('A', east: 0, north: 0, score: 100),
        _pt('A1', east: 25, north: 0, score: 5),
        _pt('A2', east: 25, north: 25, score: 5),
        _pt('A3', east: 0, north: 25, score: 5),
        _pt('B', east: 100, north: 0, score: 90),
        _pt('B1', east: 125, north: 0, score: 5),
        _pt('B2', east: 125, north: 25, score: 5),
        _pt('B3', east: 100, north: 25, score: 5),
      ];
      final cols = _columns(points);
      final index = buildClusterIndex(cols, _baseLat, _baseLng);
      final order = buildRankOrder(cols, ClusterSort.score);
      final rows = nearPointClusterRows(
        index: index,
        rankOrder: order,
        radiusMetres: 40,
      );
      final clusters = materializeClusters(cols, rows, 40);
      expect(clusters, hasLength(2));
      expect(clusters.every((c) => c.hull.length == 4), isTrue);

      final proj = LocalProjection(_baseLat, _baseLng);
      for (final cell in clusters) {
        final hullMetres = [
          for (final v in cell.hull) proj.project(v.lat, v.lng),
        ];
        for (final other in clusters) {
          if (identical(other, cell)) continue;
          for (final id in other.memberIds) {
            final row = points.firstWhere((p) => p.id == id);
            final m = proj.project(row.lat, row.lng);
            expect(
              _strictlyInsideConvexHull(m, hullMetres),
              isFalse,
              reason:
                  '$id must not lie strictly inside ${cell.leader.id}\'s hull',
            );
          }
        }
      }
    });
  });

  group('hull + centroid — small member counts', () {
    test(
      'a 1-member cluster has a 1-vertex hull at the member\'s own coord',
      () {
        final points = [_pt('solo', east: 0, north: 0, score: 5)];
        final clusters = _cluster(points, radiusMetres: 50);
        final c = clusters.single;
        expect(c.hull, hasLength(1));
        expect(c.hull.single.lat, closeTo(points.single.lat, 1e-9));
        expect(c.hull.single.lng, closeTo(points.single.lng, 1e-9));
        expect(c.centroid.lat, closeTo(points.single.lat, 1e-9));
        expect(c.centroid.lng, closeTo(points.single.lng, 1e-9));
      },
    );

    test('a 2-member cluster has a 2-vertex hull (both members) and centroid '
        '== the midpoint', () {
      final points = [
        _pt('a', east: 0, north: 0, score: 10),
        _pt('b', east: 20, north: 0, score: 1),
      ];
      final clusters = _cluster(points, radiusMetres: 50);
      expect(clusters, hasLength(1));
      final c = clusters.single;
      expect(c.hull, hasLength(2));

      final proj = LocalProjection(_baseLat, _baseLng);
      final hullXs = c.hull.map((v) => proj.project(v.lat, v.lng).x).toSet();
      expect(hullXs, {closeTo(0, 1e-6), closeTo(20, 1e-6)});

      final centroidMetres = proj.project(c.centroid.lat, c.centroid.lng);
      expect(centroidMetres.x, closeTo(10, 1e-6));
      expect(centroidMetres.y, closeTo(0, 1e-6));
    });

    test('3 collinear members collapse to a 2-vertex hull (the extreme '
        'endpoints) but centroid == the mean of all 3', () {
      final points = [
        _pt('a', east: 0, north: 0, score: 10),
        _pt('b', east: 20, north: 0, score: 5),
        _pt('c', east: 40, north: 0, score: 1),
      ];
      final clusters = _cluster(points, radiusMetres: 50);
      expect(clusters, hasLength(1));
      final c = clusters.single;
      expect(c.hull, hasLength(2));

      final proj = LocalProjection(_baseLat, _baseLng);
      final hullXs = c.hull.map((v) => proj.project(v.lat, v.lng).x).toSet();
      expect(hullXs, {closeTo(0, 1e-6), closeTo(40, 1e-6)});

      final centroidMetres = proj.project(c.centroid.lat, c.centroid.lng);
      expect(centroidMetres.x, closeTo(20, 1e-6)); // mean of 0, 20, 40
      expect(centroidMetres.y, closeTo(0, 1e-6));
    });
  });

  group('hull — always emitted at real coordinates (no shape gate)', () {
    // These fixtures used to fail the worker's old corner/aspect/extent
    // gates and fall back to an empty hull slice; the worker no longer
    // judges shape at all, so each now emits convexHull's full, real-
    // coordinate output regardless of how sliver-thin or bevel-cut it is.
    test('a hull with an epsilon-off-edge fourth vertex keeps all 4', () {
      final points = [
        _pt('a', east: 0, north: 0, score: 100),
        _pt('b', east: 60, north: 0, score: 1),
        _pt('c', east: 0, north: 60, score: 1),
        _pt('d', east: 30, north: -0.5, score: 1),
      ];
      final cols = _columns(points);
      final index = buildClusterIndex(cols, _baseLat, _baseLng);
      final order = buildRankOrder(cols, ClusterSort.score);
      final rows = nearPointClusterRows(
        index: index,
        rankOrder: order,
        radiusMetres: 70,
      );
      expect(rows.hullOffsets[1] - rows.hullOffsets[0], 4);
    });

    test('a sliver quad (100x4, aspect ~0.08) keeps all 4 vertices', () {
      final cols = _columns(_sliverQuadFixture());
      final index = buildClusterIndex(cols, _baseLat, _baseLng);
      final order = buildRankOrder(cols, ClusterSort.score);
      final rows = nearPointClusterRows(
        index: index,
        rankOrder: order,
        radiusMetres: 110,
      );
      expect(rows.hullOffsets[1] - rows.hullOffsets[0], 4);
    });

    test('a near-coincident 1x1 quad against a 50m radiusMetres keeps all 4 '
        'vertices at their true (uninflated) coordinates', () {
      final points = [
        _pt('a', east: 0, north: 0, score: 100),
        _pt('b', east: 1, north: 0, score: 1),
        _pt('c', east: 1, north: 1, score: 1),
        _pt('d', east: 0, north: 1, score: 1),
      ];
      final cols = _columns(points);
      final index = buildClusterIndex(cols, _baseLat, _baseLng);
      final order = buildRankOrder(cols, ClusterSort.score);
      final rows = nearPointClusterRows(
        index: index,
        rankOrder: order,
        radiusMetres: 50,
      );
      expect(rows.hullOffsets[1] - rows.hullOffsets[0], 4);

      final proj = LocalProjection(_baseLat, _baseLng);
      final hullMetres = [
        for (var j = rows.hullOffsets[0]; j < rows.hullOffsets[1]; j++)
          proj.project(rows.hullLats[j], rows.hullLngs[j]),
      ];
      bool hasVertexNear(double x, double y) => hullMetres.any(
        (p) => (p.x - x).abs() < 1e-6 && (p.y - y).abs() < 1e-6,
      );
      expect(hasVertexNear(0, 0), isTrue);
      expect(hasVertexNear(1, 0), isTrue);
      expect(hasVertexNear(1, 1), isTrue);
      expect(hasVertexNear(0, 1), isTrue);
    });

    test('a scoped pass keeps the same always-emit behaviour', () {
      final points = [
        _pt('a', east: 0, north: 0, score: 100),
        _pt('b', east: 4, north: 0, score: 1),
        _pt('c', east: 4, north: 4, score: 1),
        _pt('d', east: 0, north: 4, score: 1),
        _pt('decoy', east: 2000, north: 0, score: 50),
      ];
      final cols = _columns(points);
      final index = buildClusterIndex(cols, _baseLat, _baseLng);
      final order = buildRankOrder(cols, ClusterSort.score);
      final scope = [0, 1, 2, 3]; // excludes 'decoy'

      final rows = nearPointClusterRows(
        index: index,
        rankOrder: order,
        radiusMetres: 50,
        scope: scope,
      );

      expect(rows.leaderRows, hasLength(1));
      expect(rows.hullOffsets[1] - rows.hullOffsets[0], 4);
    });
  });
}
