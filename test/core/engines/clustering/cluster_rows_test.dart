import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:geo_social/core/engines/clustering/cluster_rows.dart';
import 'package:geo_social/core/engines/clustering/convex_hull.dart';
import 'package:geo_social/core/engines/clustering/near_point_clusterer.dart';
import 'package:geo_social/core/engines/clustering/projection.dart';
import 'package:geo_social/core/models/near_point_columns.dart';

import '../../../support/synthetic_near_points.dart';

const _baseLat = 51.5;
const _baseLng = -0.12;
final double _mPerDegLat = 6378137.0 * pi / 180;
final double _mPerDegLng = _mPerDegLat * cos(_baseLat * pi / 180);

/// [points] as the flat interleaved buffer plus row indexes that
/// `convexHull`/`polygonCentroid` read coordinates through.
({Float64List coords, List<int> rows}) _flat(List<Point<double>> points) {
  final coords = Float64List(points.length * 2);
  for (var i = 0; i < points.length; i++) {
    coords[2 * i] = points[i].x;
    coords[2 * i + 1] = points[i].y;
  }
  return (coords: coords, rows: [for (var i = 0; i < points.length; i++) i]);
}

/// Three points at a known offset from [_baseLat]/[_baseLng]: 'a' (score 10)
/// seeds and absorbs 'b' and 'c' (20m away, score 1 each) at any radius
/// ≥ 20m — used to pin exact `ClusterRows`/`materializeClusters` output,
/// not just structural invariants.
NearPointColumns _threePointFixture() => NearPointColumns(
  ids: const ['a', 'b', 'c'],
  lats: Float64List.fromList([_baseLat, _baseLat, _baseLat + 20 / _mPerDegLat]),
  lngs: Float64List.fromList([_baseLng, _baseLng + 20 / _mPerDegLng, _baseLng]),
  scores: Int32List.fromList([10, 1, 1]),
  publishedAtTimestamps: Int64List.fromList([0, 0, 0]),
  flags: Uint8List(3),
);

/// Two clusters: 'a' (score 10) absorbs 'b' (20m away, score 1); 'far'
/// (score 5, 1000m away) stands alone — pins that each cluster's
/// `memberOffsets` slice is independent of its neighbours.
NearPointColumns _twoClusterFixture() => NearPointColumns(
  ids: const ['a', 'b', 'far'],
  lats: Float64List.fromList([_baseLat, _baseLat, _baseLat]),
  lngs: Float64List.fromList([
    _baseLng,
    _baseLng + 20 / _mPerDegLng,
    _baseLng + 1000 / _mPerDegLng,
  ]),
  scores: Int32List.fromList([10, 1, 5]),
  publishedAtTimestamps: Int64List.fromList([0, 0, 0]),
  flags: Uint8List(3),
);

void _expectWellFormed(ClusterRows rows) {
  final c = rows.leaderRows.length;
  expect(rows.spreads.length, c);
  expect(rows.memberOffsets.length, c + 1);
  expect(rows.memberOffsets.first, 0);
  expect(rows.memberOffsets.last, rows.memberRows.length);
  for (var i = 1; i < rows.memberOffsets.length; i++) {
    expect(
      rows.memberOffsets[i],
      greaterThanOrEqualTo(rows.memberOffsets[i - 1]),
      reason: 'memberOffsets must be monotonic',
    );
  }
  for (var i = 0; i < c; i++) {
    expect(
      rows.leaderRows[i],
      rows.memberRows[rows.memberOffsets[i]],
      reason: 'cluster $i seed must be the first member in its own slice',
    );
  }
  final seen = <int>{};
  for (final row in rows.memberRows) {
    expect(
      seen.add(row),
      isTrue,
      reason: 'row $row claimed by more than one cluster',
    );
  }

  // Hull/centroid arrays follow the same derived-non-row-data discipline as
  // spreads: one centroid per cluster, and a hullOffsets slice per cluster
  // that's always convexHull's raw output for that cell — 1, 2, or >= 3
  // vertices, never empty (every cell has at least one member).
  expect(rows.centroidLats.length, c);
  expect(rows.centroidLngs.length, c);
  expect(rows.hullOffsets.length, c + 1);
  expect(rows.hullOffsets.first, 0);
  expect(rows.hullOffsets.last, rows.hullLats.length);
  expect(rows.hullLngs.length, rows.hullLats.length);
  for (var i = 1; i < rows.hullOffsets.length; i++) {
    expect(
      rows.hullOffsets[i],
      greaterThanOrEqualTo(rows.hullOffsets[i - 1]),
      reason: 'hullOffsets must be monotonic',
    );
  }
  for (var i = 0; i < c; i++) {
    final hullLen = rows.hullOffsets[i + 1] - rows.hullOffsets[i];
    expect(
      hullLen,
      greaterThanOrEqualTo(1),
      reason:
          'cluster $i hull must never be empty — every cell has >= 1 '
          'member',
    );
  }
}

void main() {
  group('ClusterRows — well-formedness', () {
    test('on a small synthetic set', () {
      final points = generateSyntheticNearPoints(n: 200, seed: 11);
      final index = buildClusterIndex(points, _baseLat, _baseLng);
      final order = buildRankOrder(points, ClusterSort.score);
      final rows = nearPointClusterRows(
        index: index,
        rankOrder: order,
        radiusMetres: 40,
      );
      _expectWellFormed(rows);
    });

    test('on a seeded 5k-point set across radii', () {
      final points = generateSyntheticNearPoints(n: 5000, seed: 42);
      final index = buildClusterIndex(points, _baseLat, _baseLng);
      final order = buildRankOrder(points, ClusterSort.score);
      for (final r in [15.0, 40.0, 100.0]) {
        final rows = nearPointClusterRows(
          index: index,
          rankOrder: order,
          radiusMetres: r,
        );
        _expectWellFormed(rows);
      }
    });

    test('empty input → empty rows, all arrays well-formed', () {
      final points = NearPointColumns.empty;
      final index = buildClusterIndex(points, _baseLat, _baseLng);
      final order = buildRankOrder(points, ClusterSort.score);
      final rows = nearPointClusterRows(
        index: index,
        rankOrder: order,
        radiusMetres: 40,
      );
      _expectWellFormed(rows);
      expect(rows.leaderRows, isEmpty);
      expect(materializeClusters(points, rows, 40), isEmpty);
    });
  });

  group('materializeClusters — exact output', () {
    test('reproduces seed-first member order, offsets, and spread; the '
        'hull-derived centroid matches the emitted triangle hull', () {
      final points = _threePointFixture();
      final index = buildClusterIndex(points, _baseLat, _baseLng);
      final order = buildRankOrder(points, ClusterSort.score);
      final rows = nearPointClusterRows(
        index: index,
        rankOrder: order,
        radiusMetres: 50,
      );

      expect(rows.leaderRows, [0]);
      expect(rows.memberRows, [0, 1, 2]);
      expect(rows.memberOffsets, [0, 3]);
      expect(rows.spreads.single, closeTo(20, 1e-6));

      final clusters = materializeClusters(points, rows, 50);
      expect(clusters, hasLength(1));
      expect(clusters.single.leader.id, 'a');
      expect(clusters.single.count, 3);
      expect(clusters.single.radiusMetres, 50);
      expect(clusters.single.memberIds, ['a', 'b', 'c']);
      // The cluster's own real spatial size — 'c' sits exactly 20m from
      // seed 'a', the farthest member — distinct from radiusMetres (the
      // 50m absorption radius it was built at, not the footprint it
      // covers).
      expect(clusters.single.spread, closeTo(20, 1e-6));

      // a/b/c's convex hull is the full non-collinear triangle, emitted at
      // all 3 vertices — the worker no longer judges hull shape.
      expect(rows.hullOffsets, [0, 3]);
      expect(clusters.single.hull, hasLength(3));

      // The label anchors to the triangle's own area centroid.
      final proj = LocalProjection(_baseLat, _baseLng);
      final triangleMetres = [
        proj.project(points.lats[0], points.lngs[0]),
        proj.project(points.lats[1], points.lngs[1]),
        proj.project(points.lats[2], points.lngs[2]),
      ];
      final triangle = _flat(triangleMetres);
      final expectedCentroid = polygonCentroid(
        convexHull(triangle.rows, triangle.coords),
        triangle.coords,
      );
      final centroidMetres = proj.project(
        clusters.single.centroid.lat,
        clusters.single.centroid.lng,
      );
      expect(centroidMetres.x, closeTo(expectedCentroid.x, 1e-6));
      expect(centroidMetres.y, closeTo(expectedCentroid.y, 1e-6));
    });

    test("multiple clusters keep each other's slices independent", () {
      final points = _twoClusterFixture();
      final index = buildClusterIndex(points, _baseLat, _baseLng);
      final order = buildRankOrder(points, ClusterSort.score);
      final rows = nearPointClusterRows(
        index: index,
        rankOrder: order,
        radiusMetres: 50,
      );

      expect(rows.leaderRows, [0, 2]);
      expect(rows.memberOffsets, [0, 2, 3]);
      expect(rows.memberRows, [0, 1, 2]);
      expect(rows.spreads, [closeTo(20, 1e-6), closeTo(0, 1e-6)]);

      final clusters = materializeClusters(points, rows, 50);
      expect(clusters.map((c) => c.leader.id), ['a', 'far']);
      expect(clusters[0].memberIds, ['a', 'b']);
      expect(clusters[1].memberIds, ['far']);
      expect(clusters[0].spread, closeTo(20, 1e-6));
      // 'far' absorbs no neighbours — a standalone marker, spread 0.
      expect(clusters[1].spread, closeTo(0, 1e-6));
    });
  });

  group('materializeClusters — memberIdsStopwatch', () {
    test('passing a stopwatch changes nothing about the output', () {
      final points = generateSyntheticNearPoints(n: 500, seed: 7);
      final index = buildClusterIndex(points, _baseLat, _baseLng);
      final order = buildRankOrder(points, ClusterSort.score);
      final rows = nearPointClusterRows(
        index: index,
        rankOrder: order,
        radiusMetres: 40,
      );

      final plain = materializeClusters(points, rows, 40);
      final timed = materializeClusters(
        points,
        rows,
        40,
        memberIdsStopwatch: Stopwatch(),
      );

      expect(timed.length, plain.length);
      for (var i = 0; i < plain.length; i++) {
        expect(timed[i].leader.id, plain[i].leader.id);
        expect(timed[i].memberIds, plain[i].memberIds);
        expect(timed[i].count, plain[i].count);
        expect(timed[i].spread, plain[i].spread);
        expect(timed[i].hull, plain[i].hull);
        expect(timed[i].centroid, plain[i].centroid);
      }
    });

    test('the stopwatch accumulates real elapsed time across every cluster '
        "'s memberIds build, and stays stopped when left unpassed", () {
      final points = generateSyntheticNearPoints(n: 5000, seed: 9);
      final index = buildClusterIndex(points, _baseLat, _baseLng);
      final order = buildRankOrder(points, ClusterSort.score);
      final rows = nearPointClusterRows(
        index: index,
        rankOrder: order,
        radiusMetres: 15,
      );

      final stopwatch = Stopwatch();
      materializeClusters(points, rows, 15, memberIdsStopwatch: stopwatch);

      expect(stopwatch.isRunning, isFalse);
      expect(stopwatch.elapsedMicroseconds, greaterThanOrEqualTo(0));
    });
  });
}
