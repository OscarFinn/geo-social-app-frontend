import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:geo_social/core/engines/clustering/cluster_rows.dart';
import 'package:geo_social/core/engines/clustering/convex_hull.dart';
import 'package:geo_social/core/engines/clustering/greedy_clusterer.dart';
import 'package:geo_social/core/engines/clustering/marker_cluster.dart';
import 'package:geo_social/core/engines/clustering/projection.dart';
import 'package:geo_social/core/models/near_point_columns.dart';

import '../../../support/synthetic_near_points.dart';

// All fixtures are placed relative to this centre, and the clusterer is given
// the same centre, so a point built at (east, north) metres projects back to
// ~(east, north) — letting tests reason in plain metres.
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
    clusters.firstWhere((c) => c.seed.id == id);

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
        expect(clusters.single.seed.id, 'a');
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
      expect(clusters.single.seed.id, 'new');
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
      expect(byScore.single.seed.id, 'm');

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
          expect(c.memberIds, contains(c.seed.id));
          expect(c.memberIds.first, c.seed.id);
          expect(c.count, c.memberIds.length);

          // Spread is the farthest member distance from the leader.
          final maxMember = c.memberIds
              .map((m) => distById(c.seed.id, m, points))
              .fold<double>(0, max);
          expect(c.spread, closeTo(maxMember, 1e-6));
        }

        // What no longer holds under nearest-site membership, and is
        // pinned elsewhere instead: "every member within R of its seed"
        // and "no two seeds within R of each other" were properties of the
        // *site* (guaranteed by the greedy separation/coverage sweep) —
        // see the `selectSites` and site-relative-bounds groups below.
        // The leader is not the site, so neither bound holds against
        // `c.seed` here (plan §1.8 Q1: adjacent leaders can land within R
        // of each other).
      }
    });
  });

  group('selectSites', () {
    test(
      'pins the exact site set for a hand-built fixture (seeding unchanged)',
      () {
        // a claims p (40m, within 50m R); b sits 80m from a — out of reach —
        // and is unclaimed when its turn comes, so it seeds separately. This
        // is the exact site set the pre-split single-loop clusterer produced
        // for this fixture.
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
        );
        expect([for (final i in sites) cols.ids[i]], ['a', 'b']);
      },
    );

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
      );
      expect([for (final i in sites) cols.ids[i]], ['a', 'c']);
    });

    test('respects scope exactly as the old single-loop seeding did: '
        'out-of-scope points can neither seed nor be claimed', () {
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
      );
      expect([for (final i in sites) cols.ids[i]], ['a']);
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
        );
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

  group('A/B/C/D worked example (plan §1.5)', () {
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
        expect(clusters.map((c) => c.seed.id).toList(), ['A', 'B']);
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
      expect(xCell.seed.id, 'Y');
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
          final rows = greedyClusterRows(
            index: index,
            rankOrder: order,
            radiusMetres: r,
          );
          for (var c = 0; c < rows.seedRows.length; c++) {
            final memberSlice = rows.memberRows.sublist(
              rows.memberOffsets[c],
              rows.memberOffsets[c + 1],
            );
            final minRankMember = memberSlice.reduce(
              (a, b) => order.rank[a] < order.rank[b] ? a : b,
            );
            expect(
              rows.seedRows[c],
              minRankMember,
              reason: 'cell $c leader must be its min-rank member',
            );
          }
        }
      },
    );
  });

  group('greedyClusterRows — determinism', () {
    test(
      'identical input yields byte-identical ClusterRows, including hullScales',
      () {
        final points = generateSyntheticNearPoints(n: 500, seed: 55);
        final index = buildClusterIndex(points, _baseLat, _baseLng);
        final order = buildRankOrder(points, ClusterSort.score);
        final first = greedyClusterRows(
          index: index,
          rankOrder: order,
          radiusMetres: 60,
          minHullCornerAreaFraction: 0.03,
          minHullAspect: 0.3,
          minHullExtentFraction: 0.15,
          maxHullInflation: 2.5,
        );
        final second = greedyClusterRows(
          index: index,
          rankOrder: order,
          radiusMetres: 60,
          minHullCornerAreaFraction: 0.03,
          minHullAspect: 0.3,
          minHullExtentFraction: 0.15,
          maxHullInflation: 2.5,
        );

        expect(first.seedRows, second.seedRows);
        expect(first.memberRows, second.memberRows);
        expect(first.memberOffsets, second.memberOffsets);
        expect(first.spreads, second.spreads);
        expect(first.hullLats, second.hullLats);
        expect(first.hullLngs, second.hullLngs);
        expect(first.hullOffsets, second.hullOffsets);
        expect(first.hullScales, second.hullScales);
      },
    );
  });

  group('assignToNearestSite / greedyClusterRows — site-relative bounds', () {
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
          );
          final rows = greedyClusterRows(
            index: index,
            rankOrder: order,
            radiusMetres: r,
          );

          expect(
            rows.seedRows.length,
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

  group('greedyCluster — scoped nearest-site + leader', () {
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

      final clusters = greedyCluster(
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

  group('greedyCluster — scoped', () {
    // Builds the index/rankOrder split so tests can call greedyCluster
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

      final scoped = greedyCluster(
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
        expect(scoped[i].seed.id, flat[i].seed.id);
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

      final clusters = greedyCluster(
        points: cols,
        index: index,
        rankOrder: order,
        radiusMetres: 50,
        scope: [aIdx, cIdx],
      );

      expect(clusters, hasLength(1));
      expect(clusters.single.seed.id, 'a');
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

      final clusters = greedyCluster(
        points: cols,
        index: index,
        rankOrder: order,
        radiusMetres: 50,
        scope: [aIdx],
      );

      expect(clusters, hasLength(1));
      expect(clusters.single.seed.id, 'a');
      expect(clusters.single.count, 1);
    });

    test('empty scope → no clusters', () {
      final points = [_pt('a', east: 0, north: 0, score: 5)];
      final (:cols, :index, :order) = build(points);

      final clusters = greedyCluster(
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
        expect(first[i].seed.id, second[i].seed.id, reason: 'cluster $i seed');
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
    'greedyClusterRows / materializeClusters — equivalence with greedyCluster',
    () {
      // The engine split's core guarantee: rebuilding via the row-based path
      // must reproduce exactly what the pre-split greedyCluster builds, for
      // every fixture already pinned above plus randomised and large inputs.
      List<MarkerCluster> viaRows(
        NearPointColumns points, {
        required double radiusMetres,
        ClusterSort sort = ClusterSort.score,
      }) {
        final index = buildClusterIndex(points, _baseLat, _baseLng);
        final order = buildRankOrder(points, sort);
        final rows = greedyClusterRows(
          index: index,
          rankOrder: order,
          radiusMetres: radiusMetres,
        );
        return materializeClusters(points, rows, radiusMetres);
      }

      void expectSameClusters(List<MarkerCluster> a, List<MarkerCluster> b) {
        expect(a.length, b.length);
        for (var i = 0; i < a.length; i++) {
          expect(a[i].seed.id, b[i].seed.id, reason: 'cluster $i seed');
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

  group('greedyClusterRows — scope passthrough', () {
    test('matches greedyCluster(scope:) on a scoped fixture', () {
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

      final expected = greedyCluster(
        points: cols,
        index: index,
        rankOrder: order,
        radiusMetres: 50,
        scope: scope,
      );
      final rows = greedyClusterRows(
        index: index,
        rankOrder: order,
        radiusMetres: 50,
        scope: scope,
      );
      final actual = materializeClusters(cols, rows, 50);

      expect(actual.length, expected.length);
      for (var i = 0; i < actual.length; i++) {
        expect(actual[i].seed.id, expected[i].seed.id);
        expect(actual[i].memberIds, expected[i].memberIds);
      }
    });

    test('empty scope → empty rows, matching greedyCluster', () {
      final points = [_pt('a', east: 0, north: 0, score: 5)];
      final cols = _columns(points);
      final index = buildClusterIndex(cols, _baseLat, _baseLng);
      final order = buildRankOrder(cols, ClusterSort.score);

      final expected = greedyCluster(
        points: cols,
        index: index,
        rankOrder: order,
        radiusMetres: 50,
        scope: const [],
      );
      final rows = greedyClusterRows(
        index: index,
        rankOrder: order,
        radiusMetres: 50,
        scope: const [],
      );
      expect(rows.seedRows, isEmpty);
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

      final expectedCentroid = polygonCentroid(hullMetres);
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
      // A 3-member triangle can never itself clear the hull vertex gate
      // (>= 4 vertices), so disjointness here is pinned on two fat 25m
      // squares — site plus 3 absorbed corners each — well clear of the
      // aspect/extent gates too.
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
      final rows = greedyClusterRows(
        index: index,
        rankOrder: order,
        radiusMetres: 40,
        minHullCornerAreaFraction: 0.05,
        minHullAspect: 0.3,
        minHullExtentFraction: 0.15,
        maxHullInflation: 2.0,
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
                  '$id must not lie strictly inside ${cell.seed.id}\'s hull',
            );
          }
        }
      }
    });
  });

  group('hull + centroid — degenerate cells', () {
    test('a 1-member cluster has an empty hull and centroid == the member\'s '
        'own coord', () {
      final points = [_pt('solo', east: 0, north: 0, score: 5)];
      final clusters = _cluster(points, radiusMetres: 50);
      final c = clusters.single;
      expect(c.hull, isEmpty);
      expect(c.centroid.lat, closeTo(points.single.lat, 1e-9));
      expect(c.centroid.lng, closeTo(points.single.lng, 1e-9));
    });

    test(
      'a 2-member cluster has an empty hull and centroid == the midpoint',
      () {
        final points = [
          _pt('a', east: 0, north: 0, score: 10),
          _pt('b', east: 20, north: 0, score: 1),
        ];
        final clusters = _cluster(points, radiusMetres: 50);
        expect(clusters, hasLength(1));
        final c = clusters.single;
        expect(c.hull, isEmpty);

        final proj = LocalProjection(_baseLat, _baseLng);
        final centroidMetres = proj.project(c.centroid.lat, c.centroid.lng);
        expect(centroidMetres.x, closeTo(10, 1e-6));
        expect(centroidMetres.y, closeTo(0, 1e-6));
      },
    );

    test(
      '3 collinear members have an empty hull and centroid == their mean',
      () {
        final points = [
          _pt('a', east: 0, north: 0, score: 10),
          _pt('b', east: 20, north: 0, score: 5),
          _pt('c', east: 40, north: 0, score: 1),
        ];
        final clusters = _cluster(points, radiusMetres: 50);
        expect(clusters, hasLength(1));
        final c = clusters.single;
        expect(c.hull, isEmpty);

        final proj = LocalProjection(_baseLat, _baseLng);
        final centroidMetres = proj.project(c.centroid.lat, c.centroid.lng);
        expect(centroidMetres.x, closeTo(20, 1e-6)); // mean of 0, 20, 40
        expect(centroidMetres.y, closeTo(0, 1e-6));
      },
    );
  });

  group('hull shape gates', () {
    group('corner gate', () {
      test(
        '4-member cell with one interior point (triangle hull) emits no '
        "hull; centroid is the triangle's area centroid, not the member mean",
        () {
          final points = [
            _pt('center', east: 10, north: 10, score: 100),
            _pt('a', east: 0, north: 0, score: 1),
            _pt('b', east: 60, north: 0, score: 1),
            _pt('c', east: 0, north: 60, score: 1),
          ];
          final cols = _columns(points);
          final index = buildClusterIndex(cols, _baseLat, _baseLng);
          final order = buildRankOrder(cols, ClusterSort.score);
          final rows = greedyClusterRows(
            index: index,
            rankOrder: order,
            radiusMetres: 55,
            minHullCornerAreaFraction: 0.05,
            minHullAspect: 0.3,
            minHullExtentFraction: 0.15,
            maxHullInflation: 2.0,
          );

          expect(rows.seedRows, hasLength(1));
          expect(rows.hullOffsets[1] - rows.hullOffsets[0], 0);
          expect(rows.hullScales.single, 1.0);

          // Triangle (0,0)-(60,0)-(0,60)'s area centroid is the mean of its
          // 3 vertices — (20, 20) — distinct from the 4-member mean (which
          // the interior point would pull toward (17.5, 17.5)).
          final proj = LocalProjection(_baseLat, _baseLng);
          final centroidMetres = proj.project(
            rows.centroidLats.single,
            rows.centroidLngs.single,
          );
          expect(centroidMetres.x, closeTo(20, 1e-6));
          expect(centroidMetres.y, closeTo(20, 1e-6));
        },
      );

      test('beveled triangle (4 vertices, one epsilon off an edge) → no hull '
          'under an explicit corner-area fraction', () {
        // d sits 0.5m outside edge a-b: a legal 4-vertex hull whose
        // fourth vertex carves only 15m² of the ~1815m² hull — a triangle
        // in everything but raw count.
        final points = [
          _pt('a', east: 0, north: 0, score: 100),
          _pt('b', east: 60, north: 0, score: 1),
          _pt('c', east: 0, north: 60, score: 1),
          _pt('d', east: 30, north: -0.5, score: 1),
        ];
        final cols = _columns(points);
        final index = buildClusterIndex(cols, _baseLat, _baseLng);
        final order = buildRankOrder(cols, ClusterSort.score);
        final rows = greedyClusterRows(
          index: index,
          rankOrder: order,
          radiusMetres: 70,
          minHullCornerAreaFraction: 0.05,
          minHullAspect: 0.3,
          minHullExtentFraction: 0.15,
          maxHullInflation: 2.0,
        );

        expect(rows.seedRows, hasLength(1));
        expect(rows.hullOffsets[1] - rows.hullOffsets[0], 0);
        expect(rows.hullScales.single, 1.0);
      });

      test('the same beveled fixture with fraction 0 → hull emitted (pins the '
          'parameter, not the tuning)', () {
        final points = [
          _pt('a', east: 0, north: 0, score: 100),
          _pt('b', east: 60, north: 0, score: 1),
          _pt('c', east: 0, north: 60, score: 1),
          _pt('d', east: 30, north: -0.5, score: 1),
        ];
        final cols = _columns(points);
        final index = buildClusterIndex(cols, _baseLat, _baseLng);
        final order = buildRankOrder(cols, ClusterSort.score);
        final rows = greedyClusterRows(
          index: index,
          rankOrder: order,
          radiusMetres: 70,
          minHullCornerAreaFraction: 0.0,
          minHullAspect: 0.3,
          minHullExtentFraction: 0.15,
          maxHullInflation: 2.0,
        );

        expect(rows.hullOffsets[1] - rows.hullOffsets[0], 4);
        expect(rows.hullScales.single, 1.0);
      });

      test('chamfered triangle (5 vertices, one corner cut by two '
          'near-coincident vertices) → no hull', () {
        // Corner (60,0) of triangle a-(60,0)-c is cut between p and r,
        // with q bulging 0.3m outside the chamfer line — a legal
        // 5-vertex hull. q's removal (~0.5m²) simplifies first, then p's
        // (~79m²) is still under 5% of the ~1795m² hull with the ring at
        // 4, so the shape counts as the triangle it reads as.
        final points = [
          _pt('a', east: 0, north: 0, score: 100),
          _pt('p', east: 56, north: 0, score: 1),
          _pt('q', east: 56.87, north: 1.30, score: 1),
          _pt('r', east: 57.17, north: 2.83, score: 1),
          _pt('c', east: 0, north: 60, score: 1),
        ];
        final cols = _columns(points);
        final index = buildClusterIndex(cols, _baseLat, _baseLng);
        final order = buildRankOrder(cols, ClusterSort.score);
        final rows = greedyClusterRows(
          index: index,
          rankOrder: order,
          radiusMetres: 70,
          minHullCornerAreaFraction: 0.05,
          minHullAspect: 0.3,
          minHullExtentFraction: 0.15,
          maxHullInflation: 2.0,
        );

        expect(rows.seedRows, hasLength(1));
        expect(rows.hullOffsets[1] - rows.hullOffsets[0], 0);
        expect(rows.hullScales.single, 1.0);
      });

      test('honest square under the same explicit fraction → hull emitted, '
          'all vertices kept in the drawn ring', () {
        final points = [
          _pt('a', east: 0, north: 0, score: 100),
          _pt('b', east: 40, north: 0, score: 1),
          _pt('c', east: 40, north: 40, score: 1),
          _pt('d', east: 0, north: 40, score: 1),
        ];
        final cols = _columns(points);
        final index = buildClusterIndex(cols, _baseLat, _baseLng);
        final order = buildRankOrder(cols, ClusterSort.score);
        final rows = greedyClusterRows(
          index: index,
          rankOrder: order,
          radiusMetres: 60,
          minHullCornerAreaFraction: 0.05,
          minHullAspect: 0.3,
          minHullExtentFraction: 0.15,
          maxHullInflation: 2.0,
        );

        expect(rows.hullOffsets[1] - rows.hullOffsets[0], 4);
        expect(rows.hullScales.single, 1.0);

        final proj = LocalProjection(_baseLat, _baseLng);
        final hullMetres = [
          for (var j = rows.hullOffsets[0]; j < rows.hullOffsets[1]; j++)
            proj.project(rows.hullLats[j], rows.hullLngs[j]),
        ];
        bool hasVertexNear(double x, double y) => hullMetres.any(
          (p) => (p.x - x).abs() < 1e-6 && (p.y - y).abs() < 1e-6,
        );
        expect(hasVertexNear(0, 0), isTrue);
        expect(hasVertexNear(40, 0), isTrue);
        expect(hasVertexNear(40, 40), isTrue);
        expect(hasVertexNear(0, 40), isTrue);
      });
    });

    group('aspect gate', () {
      test('sliver quad below an explicit aspect threshold → no hull', () {
        final cols = _columns(_sliverQuadFixture());
        final index = buildClusterIndex(cols, _baseLat, _baseLng);
        final order = buildRankOrder(cols, ClusterSort.score);
        final rows = greedyClusterRows(
          index: index,
          rankOrder: order,
          radiusMetres: 110,
          minHullCornerAreaFraction: 0.05,
          minHullAspect: 0.15,
          minHullExtentFraction: 0.15,
          maxHullInflation: 2.0,
        );
        expect(rows.hullOffsets[1] - rows.hullOffsets[0], 0);
        expect(rows.hullScales.single, 1.0);
      });

      test('the same fixture with a permissive explicit aspect threshold → '
          'hull emitted (pins the parameter, not the tuning)', () {
        final cols = _columns(_sliverQuadFixture());
        final index = buildClusterIndex(cols, _baseLat, _baseLng);
        final order = buildRankOrder(cols, ClusterSort.score);
        final rows = greedyClusterRows(
          index: index,
          rankOrder: order,
          radiusMetres: 110,
          minHullCornerAreaFraction: 0.05,
          minHullAspect: 0.05,
          minHullExtentFraction: 0.15,
          maxHullInflation: 2.0,
        );
        expect(rows.hullOffsets[1] - rows.hullOffsets[0], 4);
      });
    });

    group('extent floor', () {
      test('tiny fat quad below an explicit floor emits the hull at real '
          'coordinates with hullScale == floor / diameter', () {
        final points = [
          _pt('a', east: 0, north: 0, score: 100),
          _pt('b', east: 4, north: 0, score: 1),
          _pt('c', east: 4, north: 4, score: 1),
          _pt('d', east: 0, north: 4, score: 1),
        ];
        final cols = _columns(points);
        final index = buildClusterIndex(cols, _baseLat, _baseLng);
        final order = buildRankOrder(cols, ClusterSort.score);
        final rows = greedyClusterRows(
          index: index,
          rankOrder: order,
          radiusMetres: 50,
          minHullCornerAreaFraction: 0.05,
          minHullAspect: 0.3,
          minHullExtentFraction: 0.2,
          maxHullInflation: 2.0,
        );

        expect(rows.hullOffsets[1] - rows.hullOffsets[0], 4);
        final diameter = sqrt(4 * 4.0 + 4 * 4.0); // a-c diagonal
        final floor = 0.2 * 50;
        expect(rows.hullScales.single, closeTo(floor / diameter, 1e-6));

        // Stored at real coordinates — inflation is a display-only scale
        // carried alongside, not baked into the emitted geometry.
        final proj = LocalProjection(_baseLat, _baseLng);
        final hullMetres = [
          for (var j = rows.hullOffsets[0]; j < rows.hullOffsets[1]; j++)
            proj.project(rows.hullLats[j], rows.hullLngs[j]),
        ];
        bool hasVertexNear(double x, double y) => hullMetres.any(
          (p) => (p.x - x).abs() < 1e-6 && (p.y - y).abs() < 1e-6,
        );
        expect(hasVertexNear(0, 0), isTrue);
        expect(hasVertexNear(4, 0), isTrue);
        expect(hasVertexNear(4, 4), isTrue);
        expect(hasVertexNear(0, 4), isTrue);
      });

      test(
        'near-coincident quad whose required scale exceeds an explicit cap → no hull',
        () {
          final points = [
            _pt('a', east: 0, north: 0, score: 100),
            _pt('b', east: 1, north: 0, score: 1),
            _pt('c', east: 1, north: 1, score: 1),
            _pt('d', east: 0, north: 1, score: 1),
          ];
          final cols = _columns(points);
          final index = buildClusterIndex(cols, _baseLat, _baseLng);
          final order = buildRankOrder(cols, ClusterSort.score);
          final rows = greedyClusterRows(
            index: index,
            rankOrder: order,
            radiusMetres: 50,
            minHullCornerAreaFraction: 0.05,
            minHullAspect: 0.3,
            minHullExtentFraction: 0.2, // floor = 10, diameter ~= 1.414
            maxHullInflation: 2.0, // required scale ~= 7.07, far past the cap
          );
          expect(rows.hullOffsets[1] - rows.hullOffsets[0], 0);
          expect(rows.hullScales.single, 1.0);
        },
      );
    });

    group('scoped pass', () {
      test('applies the same gates as the unscoped pass', () {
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

        final rows = greedyClusterRows(
          index: index,
          rankOrder: order,
          radiusMetres: 50,
          scope: scope,
          minHullCornerAreaFraction: 0.05,
          minHullAspect: 0.3,
          minHullExtentFraction: 0.2,
          maxHullInflation: 2.0,
        );

        expect(rows.seedRows, hasLength(1));
        expect(rows.hullOffsets[1] - rows.hullOffsets[0], 4);
        final diameter = sqrt(4 * 4.0 + 4 * 4.0);
        final floor = 0.2 * 50;
        expect(rows.hullScales.single, closeTo(floor / diameter, 1e-6));
      });
    });
  });
}
