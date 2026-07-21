import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:geo_social/core/engines/clustering/cluster_rows.dart';
import 'package:geo_social/core/engines/clustering/convex_hull.dart';
import 'package:geo_social/core/engines/clustering/greedy_clusterer.dart';
import 'package:geo_social/core/engines/clustering/projection.dart';
import 'package:geo_social/core/models/near_point_columns.dart';

import '../../../support/synthetic_near_points.dart';

const _baseLat = 51.5;
const _baseLng = -0.12;
final double _mPerDegLat = 6378137.0 * pi / 180;
final double _mPerDegLng = _mPerDegLat * cos(_baseLat * pi / 180);

/// Three points at a known offset from [_baseLat]/[_baseLng]: 'a' (score 10)
/// seeds and absorbs 'b' and 'c' (20m away, score 1 each) at any radius
/// ≥ 20m — used to pin exact `ClusterRows`/`materializeClusters` output,
/// not just structural invariants.
NearPointColumns _threePointFixture() => NearPointColumns(
  ids: const ['a', 'b', 'c'],
  lats: Float64List.fromList([
    _baseLat,
    _baseLat,
    _baseLat + 20 / _mPerDegLat,
  ]),
  lngs: Float64List.fromList([
    _baseLng,
    _baseLng + 20 / _mPerDegLng,
    _baseLng,
  ]),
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
  final c = rows.seedRows.length;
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
      rows.seedRows[i],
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
  // that's either empty (degenerate/fallback) or a real (>=3-vertex) polygon.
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
      hullLen == 0 || hullLen >= 3,
      isTrue,
      reason: 'cluster $i hull must be empty (degenerate) or a real polygon',
    );
  }

  // hullScales is display-only inflation: never below 1.0, and pinned to
  // exactly 1.0 whenever the cluster has no emitted hull to inflate.
  expect(rows.hullScales.length, c);
  for (var i = 0; i < c; i++) {
    expect(
      rows.hullScales[i],
      greaterThanOrEqualTo(1.0),
      reason: 'cluster $i hullScale must be >= 1.0',
    );
    final hullLen = rows.hullOffsets[i + 1] - rows.hullOffsets[i];
    if (hullLen == 0) {
      expect(
        rows.hullScales[i],
        1.0,
        reason: 'cluster $i has no hull, so hullScale must be exactly 1.0',
      );
    }
  }
}

void main() {
  group('ClusterRows — well-formedness', () {
    test('on a small synthetic set', () {
      final points = generateSyntheticNearPoints(n: 200, seed: 11);
      final index = buildClusterIndex(points, _baseLat, _baseLng);
      final order = buildRankOrder(points, ClusterSort.score);
      final rows = greedyClusterRows(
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
        final rows = greedyClusterRows(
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
      final rows = greedyClusterRows(
        index: index,
        rankOrder: order,
        radiusMetres: 40,
      );
      _expectWellFormed(rows);
      expect(rows.seedRows, isEmpty);
      expect(materializeClusters(points, rows, 40), isEmpty);
    });
  });

  group('materializeClusters — exact output', () {
    test(
      'reproduces seed-first member order, offsets, and spread; the '
      "hull-derived centroid survives even though 3 members can't clear "
      'the hull vertex gate',
      () {
        final points = _threePointFixture();
        final index = buildClusterIndex(points, _baseLat, _baseLng);
        final order = buildRankOrder(points, ClusterSort.score);
        final rows = greedyClusterRows(
          index: index,
          rankOrder: order,
          radiusMetres: 50,
          minHullCornerAreaFraction: 0.05,
          minHullAspect: 0.3,
          minHullExtentFraction: 0.15,
          maxHullInflation: 2.0,
        );

        expect(rows.seedRows, [0]);
        expect(rows.memberRows, [0, 1, 2]);
        expect(rows.memberOffsets, [0, 3]);
        expect(rows.spreads.single, closeTo(20, 1e-6));

        final clusters = materializeClusters(points, rows, 50);
        expect(clusters, hasLength(1));
        expect(clusters.single.seed.id, 'a');
        expect(clusters.single.count, 3);
        expect(clusters.single.radiusMetres, 50);
        expect(clusters.single.memberIds, ['a', 'b', 'c']);
        // The cluster's own real spatial size — 'c' sits exactly 20m from
        // seed 'a', the farthest member — distinct from radiusMetres (the
        // 50m absorption radius it was built at, not the footprint it
        // covers).
        expect(clusters.single.spread, closeTo(20, 1e-6));

        // a/b/c's convex hull is the full non-collinear triangle — but the
        // vertex gate requires >= 4 vertices, which a 3-member cell can
        // never produce, so no hull is emitted.
        expect(rows.hullOffsets, [0, 0]);
        expect(clusters.single.hull, isEmpty);
        expect(clusters.single.hullScale, 1.0);

        // The label still anchors to the triangle's own area centroid, not
        // the plain member mean — centroid choice doesn't depend on
        // whether the hull cleared the gate.
        final proj = LocalProjection(_baseLat, _baseLng);
        final triangleMetres = [
          proj.project(points.lats[0], points.lngs[0]),
          proj.project(points.lats[1], points.lngs[1]),
          proj.project(points.lats[2], points.lngs[2]),
        ];
        final expectedCentroid = polygonCentroid(convexHull(triangleMetres));
        final centroidMetres = proj.project(
          clusters.single.centroid.lat,
          clusters.single.centroid.lng,
        );
        expect(centroidMetres.x, closeTo(expectedCentroid.x, 1e-6));
        expect(centroidMetres.y, closeTo(expectedCentroid.y, 1e-6));
      },
    );

    test("multiple clusters keep each other's slices independent", () {
      final points = _twoClusterFixture();
      final index = buildClusterIndex(points, _baseLat, _baseLng);
      final order = buildRankOrder(points, ClusterSort.score);
      final rows = greedyClusterRows(
        index: index,
        rankOrder: order,
        radiusMetres: 50,
      );

      expect(rows.seedRows, [0, 2]);
      expect(rows.memberOffsets, [0, 2, 3]);
      expect(rows.memberRows, [0, 1, 2]);
      expect(rows.spreads, [closeTo(20, 1e-6), closeTo(0, 1e-6)]);

      final clusters = materializeClusters(points, rows, 50);
      expect(clusters.map((c) => c.seed.id), ['a', 'far']);
      expect(clusters[0].memberIds, ['a', 'b']);
      expect(clusters[1].memberIds, ['far']);
      expect(clusters[0].spread, closeTo(20, 1e-6));
      // 'far' absorbs no neighbours — a standalone marker, spread 0.
      expect(clusters[1].spread, closeTo(0, 1e-6));
    });
  });

  group('hullScale — rows/materialize equivalence', () {
    test('a hull-less cell carries hullScale 1.0 through materialize', () {
      final points = _threePointFixture();
      final index = buildClusterIndex(points, _baseLat, _baseLng);
      final order = buildRankOrder(points, ClusterSort.score);
      // a/b/c form a non-collinear triangle — 3 hull vertices fails the
      // vertex gate regardless of the other two thresholds.
      final rows = greedyClusterRows(
        index: index,
        rankOrder: order,
        radiusMetres: 50,
        minHullCornerAreaFraction: 0.05,
        minHullAspect: 0.05,
        minHullExtentFraction: 0.05,
        maxHullInflation: 2.0,
      );
      final clusters = materializeClusters(points, rows, 50);

      expect(rows.hullScales.single, 1.0);
      expect(clusters.single.hullScale, 1.0);
    });

    test('an inflated hull carries its exact scale through materialize', () {
      final points = NearPointColumns(
        ids: const ['a', 'b', 'c', 'd'],
        lats: Float64List.fromList([
          _baseLat,
          _baseLat,
          _baseLat + 4 / _mPerDegLat,
          _baseLat + 4 / _mPerDegLat,
        ]),
        lngs: Float64List.fromList([
          _baseLng,
          _baseLng + 4 / _mPerDegLng,
          _baseLng + 4 / _mPerDegLng,
          _baseLng,
        ]),
        scores: Int32List.fromList([100, 1, 1, 1]),
        publishedAtTimestamps: Int64List.fromList([0, 0, 0, 0]),
        flags: Uint8List(4),
      );
      final index = buildClusterIndex(points, _baseLat, _baseLng);
      final order = buildRankOrder(points, ClusterSort.score);
      // A 4x4 square is fat (aspect ~1.0) but its ~5.66m diagonal sits below
      // a 10m floor (0.2 * 50), so the hull emits inflated rather than
      // falling back.
      final rows = greedyClusterRows(
        index: index,
        rankOrder: order,
        radiusMetres: 50,
        minHullCornerAreaFraction: 0.05,
        minHullAspect: 0.3,
        minHullExtentFraction: 0.2,
        maxHullInflation: 2.0,
      );
      final clusters = materializeClusters(points, rows, 50);

      expect(rows.hullOffsets[1] - rows.hullOffsets[0], 4);
      expect(rows.hullScales.single, greaterThan(1.0));
      expect(clusters.single.hullScale, rows.hullScales.single);
    });
  });
}
