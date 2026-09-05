/// Pins the clustering pass against a reference implementation written
/// independently of it: index-ordered bucketing, an explicit per-bucket rank
/// sort, object-based hulls. Identical `ClusterRows` out is the evidence that
/// the production pass's cheaper shape changed only its cost.
library;

import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:geo_social/core/engines/clustering/cluster_rows.dart';
import 'package:geo_social/core/engines/clustering/hull_simplify.dart';
import 'package:geo_social/core/engines/clustering/near_point_clusterer.dart';
import 'package:geo_social/core/engines/clustering/kd_tree.dart';
import 'package:geo_social/core/engines/clustering/zoom_radius.dart';
import 'package:geo_social/core/models/near_point_columns.dart';

import '../../../support/synthetic_near_points.dart';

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

NearPointColumns _columns(List<_Row> rows) {
  final n = rows.length;
  return NearPointColumns(
    ids: [for (final r in rows) r.id],
    lats: Float64List.fromList([for (final r in rows) r.lat]),
    lngs: Float64List.fromList([for (final r in rows) r.lng]),
    scores: Int32List.fromList([for (final r in rows) r.score]),
    publishedAtTimestamps: Int64List.fromList([
      for (final r in rows) r.publishedAtUnix,
    ]),
    flags: Uint8List(n),
  );
}

// ── Reference implementation ────────────────────────────────────────────────

/// Andrew's monotone chain over boxed points, in the order the caller hands
/// them — the shape the hull build had before it read coordinates by row
/// index out of the projected buffer. [sorted] must already be ascending by
/// (x, y), the same precondition `convexHull` itself now carries, so the
/// caller — not this function — owns the sort.
List<Point<double>> _referenceHull(List<Point<double>> sorted) {
  if (sorted.length < 3) return sorted;

  double cross(Point<double> o, Point<double> a, Point<double> b) =>
      (a.x - o.x) * (b.y - o.y) - (a.y - o.y) * (b.x - o.x);

  final lower = <Point<double>>[];
  for (final p in sorted) {
    while (lower.length >= 2 &&
        cross(lower[lower.length - 2], lower[lower.length - 1], p) <= 0) {
      lower.removeLast();
    }
    lower.add(p);
  }
  final upper = <Point<double>>[];
  for (final p in sorted.reversed) {
    while (upper.length >= 2 &&
        cross(upper[upper.length - 2], upper[upper.length - 1], p) <= 0) {
      upper.removeLast();
    }
    upper.add(p);
  }
  lower.removeLast();
  upper.removeLast();
  return [...lower, ...upper];
}

/// The ascending-(x, y, row-index) order `assignToNearestSite` now requires
/// as its `sweepOrder` argument, derived from [coords] itself rather than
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

/// Area centroid of a simple polygon given as boxed vertices.
Point<double> _referenceCentroid(List<Point<double>> ring) {
  var doubleArea = 0.0;
  var cx = 0.0;
  var cy = 0.0;
  for (var i = 0; i < ring.length; i++) {
    final p0 = ring[i];
    final p1 = ring[(i + 1) % ring.length];
    final c = p0.x * p1.y - p1.x * p0.y;
    doubleArea += c;
    cx += (p0.x + p1.x) * c;
    cy += (p0.y + p1.y) * c;
  }
  final sixArea = 3 * doubleArea;
  return Point<double>(cx / sixArea, cy / sixArea);
}

/// The cell around site [slot] as a membership test, written straight from
/// the assignment rule: no farther than [radiusMetres] from that site, and
/// no nearer to any other.
bool Function(Point<double>) _referenceCellGround({
  required Float64List siteCoords,
  required int slot,
  required double radiusMetres,
}) {
  final sx = siteCoords[2 * slot];
  final sy = siteCoords[2 * slot + 1];
  return (p) {
    final mine = sqrt(pow(p.x - sx, 2) + pow(p.y - sy, 2));
    if (mine > radiusMetres) return false;
    for (var i = 0; i < siteCoords.length ~/ 2; i++) {
      if (i == slot) continue;
      final other = sqrt(
        pow(p.x - siteCoords[2 * i], 2) + pow(p.y - siteCoords[2 * i + 1], 2),
      );
      if (other < mine) return false;
    }
    return true;
  };
}

/// Nearest-site assignment as it was written before the rank-order rework:
/// points visited in row-index order, each finished bucket sorted by rank,
/// and every cell's spread walked back from its leader once the bucket is
/// complete.
ClusterRows _referenceAssign({
  required ClusterIndex index,
  required RankOrder rankOrder,
  required Int32List siteRows,
  required double radiusMetres,
  List<int>? scope,
}) {
  final s = siteRows.length;
  final siteCoords = Float64List(s * 2);
  for (var i = 0; i < s; i++) {
    siteCoords[2 * i] = index.coords[2 * siteRows[i]];
    siteCoords[2 * i + 1] = index.coords[2 * siteRows[i] + 1];
  }
  final siteTree = KdTree(siteCoords);
  final siteRank = Int32List(s);
  for (var i = 0; i < s; i++) {
    siteRank[i] = rankOrder.rank[siteRows[i]];
  }

  final buckets = List.generate(s, (_) => <int>[]);
  final n = index.coords.length ~/ 2;
  final points = scope ?? List<int>.generate(n, (i) => i);
  for (final p in points) {
    final slot = siteTree.nearest(
      index.coords[2 * p],
      index.coords[2 * p + 1],
      radiusMetres,
      tieBreak: siteRank,
    );
    buckets[slot].add(p);
  }

  final leaderRows = <int>[];
  final memberRows = <int>[];
  final memberOffsets = <int>[0];
  final spreads = <double>[];
  final hullLats = <double>[];
  final hullLngs = <double>[];
  final hullOffsets = <int>[0];
  final centroidLats = <double>[];
  final centroidLngs = <double>[];

  for (var slot = 0; slot < s; slot++) {
    final members = buckets[slot]
      ..sort((a, b) => rankOrder.rank[a].compareTo(rankOrder.rank[b]));
    final leader = members.first;
    final lx = index.coords[2 * leader];
    final ly = index.coords[2 * leader + 1];

    var maxSq = 0.0;
    final memberPts = <Point<double>>[];
    for (final idx in members) {
      final mx = index.coords[2 * idx];
      final my = index.coords[2 * idx + 1];
      memberPts.add(Point<double>(mx, my));
      final dx = mx - lx;
      final dy = my - ly;
      final dSq = dx * dx + dy * dy;
      if (dSq > maxSq) maxSq = dSq;
    }

    // _referenceHull's own precondition: input sorted ascending by (x, y),
    // row-index tiebreak -- the same rule the production sweep order
    // applies, adopted here so the two paths feed their hull build
    // identically ordered.
    final hullOrder = [...members]
      ..sort((a, b) {
        final byX = index.coords[2 * a].compareTo(index.coords[2 * b]);
        if (byX != 0) return byX;
        final byY = index.coords[2 * a + 1].compareTo(index.coords[2 * b + 1]);
        if (byY != 0) return byY;
        return a.compareTo(b);
      });
    final hullPts = [
      for (final idx in hullOrder)
        Point<double>(index.coords[2 * idx], index.coords[2 * idx + 1]),
    ];
    final hull = _referenceHull(hullPts);
    Point<double> centroidProj;
    if (hull.length >= 3) {
      centroidProj = _referenceCentroid(hull);
    } else {
      var sumX = 0.0, sumY = 0.0;
      for (final p in memberPts) {
        sumX += p.x;
        sumY += p.y;
      }
      centroidProj = Point<double>(
        sumX / memberPts.length,
        sumY / memberPts.length,
      );
    }

    final drawn = hull.length > kHullSimplifyTargetPoints
        ? simplifyHullOutward(
            hull,
            _referenceCellGround(
              siteCoords: siteCoords,
              slot: slot,
              radiusMetres: radiusMetres,
            ),
            targetPoints: kHullSimplifyTargetPoints,
            maxAddedAreaFrac: kHullSimplifyMaxAddedAreaFrac,
          )
        : hull;
    for (final v in drawn) {
      final ll = index.projection.unproject(v.x, v.y);
      hullLats.add(ll.lat);
      hullLngs.add(ll.lng);
    }
    hullOffsets.add(hullLats.length);
    final centroidLL = index.projection.unproject(
      centroidProj.x,
      centroidProj.y,
    );
    centroidLats.add(centroidLL.lat);
    centroidLngs.add(centroidLL.lng);

    leaderRows.add(leader);
    memberRows.addAll(members);
    memberOffsets.add(memberRows.length);
    spreads.add(maxSq == 0 ? 0 : sqrt(maxSq));
  }

  return ClusterRows(
    leaderRows: Int32List.fromList(leaderRows),
    memberRows: Int32List.fromList(memberRows),
    memberOffsets: Int32List.fromList(memberOffsets),
    spreads: Float64List.fromList(spreads),
    claimSpreads: Float64List(s),
    hullLats: Float64List.fromList(hullLats),
    hullLngs: Float64List.fromList(hullLngs),
    hullOffsets: Int32List.fromList(hullOffsets),
    centroidLats: Float64List.fromList(centroidLats),
    centroidLngs: Float64List.fromList(centroidLngs),
    // The reference models the main layer only; the production call it is
    // compared against is made without a sub-layer to match.
    subOffsets: Int32List(s + 1),
    subSiteRows: Int32List(0),
    subLeaderRows: Int32List(0),
    subCounts: Int32List(0),
    subSpreads: Float64List(0),
    subClaimSpreads: Float64List(0),
    subCentroidLats: Float64List(0),
    subCentroidLngs: Float64List(0),
    subHullLats: Float64List(0),
    subHullLngs: Float64List(0),
    subHullOffsets: Int32List(1),
  );
}

void _expectSameRows(ClusterRows actual, ClusterRows expected, String where) {
  expect(actual.leaderRows, expected.leaderRows, reason: '$where leaderRows');
  expect(actual.memberRows, expected.memberRows, reason: '$where memberRows');
  expect(
    actual.memberOffsets,
    expected.memberOffsets,
    reason: '$where memberOffsets',
  );
  expect(actual.spreads, expected.spreads, reason: '$where spreads');
  expect(
    actual.hullOffsets,
    expected.hullOffsets,
    reason: '$where hullOffsets',
  );
  expect(actual.hullLats, expected.hullLats, reason: '$where hullLats');
  expect(actual.hullLngs, expected.hullLngs, reason: '$where hullLngs');
  expect(
    actual.centroidLats,
    expected.centroidLats,
    reason: '$where centroidLats',
  );
  expect(
    actual.centroidLngs,
    expected.centroidLngs,
    reason: '$where centroidLngs',
  );
}

void _expectAssignMatchesReference(
  NearPointColumns cols, {
  required double radiusMetres,
  ClusterSort sort = ClusterSort.score,
  List<int>? scope,
  required String where,
}) {
  final index = buildClusterIndex(cols, _baseLat, _baseLng);
  final order = buildRankOrder(cols, sort);
  final siteRows = selectSites(
    index: index,
    rankOrder: order,
    radiusMetres: radiusMetres,
    scope: scope,
  ).siteRows;
  final actual = assignToNearestSite(
    index: index,
    rankOrder: order,
    siteRows: siteRows,
    radiusMetres: radiusMetres,
    sweepOrder: _sweepOrderOf(index.coords),
    scope: scope,
  );
  final expected = _referenceAssign(
    index: index,
    rankOrder: order,
    siteRows: siteRows,
    radiusMetres: radiusMetres,
    scope: scope,
  );
  _expectSameRows(actual.rows, expected, where);
  expect(actual.timings.sitesOut, siteRows.length, reason: '$where sitesOut');
  expect(
    actual.timings.pointsInScope,
    scope?.length ?? cols.ids.length,
    reason: '$where pointsInScope',
  );
}

void main() {
  group('assignToNearestSite — equivalence with the reference assignment', () {
    test('hand-built fixtures across radii', () {
      final fixtures = <(String, List<_Row>)>[
        ('single point', [_pt('a', east: 0, north: 0, score: 5)]),
        (
          'pair',
          [
            _pt('a', east: 0, north: 0, score: 10),
            _pt('b', east: 20, north: 0, score: 1),
          ],
        ),
        (
          'collinear triple',
          [
            _pt('a', east: 0, north: 0, score: 10),
            _pt('b', east: 20, north: 0, score: 5),
            _pt('c', east: 40, north: 0, score: 1),
          ],
        ),
        (
          'diamond with interior leader',
          [
            _pt('center', east: 0, north: 0, score: 100),
            _pt('n', east: 0, north: 40, score: 1),
            _pt('e', east: 40, north: 0, score: 1),
            _pt('s', east: 0, north: -40, score: 1),
            _pt('w', east: -40, north: 0, score: 1),
          ],
        ),
        (
          'coincident pair',
          [
            _pt('a', east: 10, north: 10, score: 5),
            _pt('b', east: 10, north: 10, score: 1),
          ],
        ),
        (
          'leader is not the site',
          [
            _pt('Z', east: 0, north: 0, score: 100),
            _pt('Y', east: 40, north: 0, score: 60),
            _pt('X', east: 50, north: 0, score: 50),
          ],
        ),
        (
          'two separated quads',
          [
            _pt('A', east: 0, north: 0, score: 100),
            _pt('A1', east: 25, north: 0, score: 5),
            _pt('A2', east: 25, north: 25, score: 5),
            _pt('A3', east: 0, north: 25, score: 5),
            _pt('B', east: 100, north: 0, score: 90),
            _pt('B1', east: 125, north: 0, score: 5),
            _pt('B2', east: 125, north: 25, score: 5),
            _pt('B3', east: 100, north: 25, score: 5),
          ],
        ),
      ];
      for (final (name, points) in fixtures) {
        for (final r in [15.0, 45.0, 110.0]) {
          _expectAssignMatchesReference(
            _columns(points),
            radiusMetres: r,
            where: '$name @ r=$r',
          );
        }
      }
    });

    test('randomised trials across both sorts', () {
      final rng = Random(41);
      for (var trial = 0; trial < 30; trial++) {
        final n = rng.nextInt(80) + 1;
        final points = List<_Row>.generate(
          n,
          (i) => _pt(
            'p$i',
            east: rng.nextDouble() * 600 - 300,
            north: rng.nextDouble() * 600 - 300,
            // A narrow score range forces ties, so the id tiebreak and the
            // duplicate-coordinate hull paths both get exercised.
            score: rng.nextInt(3),
          ),
        );
        for (final sort in ClusterSort.values) {
          _expectAssignMatchesReference(
            _columns(points),
            radiusMetres: 80,
            sort: sort,
            where: 'trial $trial / ${sort.name}',
          );
        }
      }
    });

    test('a scoped sweep matches the reference over the same scope', () {
      final rng = Random(17);
      final points = List<_Row>.generate(
        400,
        (i) => _pt(
          'p$i',
          east: rng.nextDouble() * 800 - 400,
          north: rng.nextDouble() * 800 - 400,
          score: rng.nextInt(6),
        ),
      );
      final cols = _columns(points);
      // Deliberately not a contiguous prefix: rank order and row order have
      // to disagree for the walk order to be under test at all.
      final scope = [for (var i = 0; i < points.length; i += 3) i];
      for (final r in [25.0, 90.0]) {
        _expectAssignMatchesReference(
          cols,
          radiusMetres: r,
          scope: scope,
          where: 'scoped @ r=$r',
        );
      }
    });

    test('a seeded synthetic set across radii', () {
      final cols = generateSyntheticNearPoints(n: 4000, seed: 321);
      for (final r in [20.0, 60.0, 150.0]) {
        _expectAssignMatchesReference(
          cols,
          radiusMetres: r,
          where: 'synthetic @ r=$r',
        );
      }
    });
  });

  group('selectSubSites — cell-scoped selection', () {
    // The divisor and floor are the group's own fixture values: the rule is
    // under test, not the production tunables' particular numbers.
    const divisor = 1.5;
    const floorMetres = 2.0;

    /// Which main cell each in-scope row falls in — nearest site within
    /// [radiusMetres], ties broken by site rank, `-1` out of scope. The same
    /// question nearest-site assignment answers, asked directly.
    Int32List cellsOf(
      ClusterIndex index,
      RankOrder rankOrder,
      Int32List siteRows,
      double radiusMetres, {
      List<int>? scope,
    }) {
      final s = siteRows.length;
      final siteCoords = Float64List(s * 2);
      final siteRank = Int32List(s);
      for (var i = 0; i < s; i++) {
        siteCoords[2 * i] = index.coords[2 * siteRows[i]];
        siteCoords[2 * i + 1] = index.coords[2 * siteRows[i] + 1];
        siteRank[i] = rankOrder.rank[siteRows[i]];
      }
      final tree = KdTree(siteCoords);
      final n = index.coords.length ~/ 2;
      final cells = Int32List(n)..fillRange(0, n, -1);
      final rows = scope ?? [for (var i = 0; i < n; i++) i];
      for (final p in rows) {
        cells[p] = tree.nearest(
          index.coords[2 * p],
          index.coords[2 * p + 1],
          radiusMetres,
          tieBreak: siteRank,
        );
      }
      return cells;
    }

    Float64List subRadiiOf(Float64List claimSpreads) => Float64List.fromList([
      for (final s in claimSpreads)
        subdivisionRadiusMetres(s, divisor: divisor, floorMetres: floorMetres),
    ]);

    /// One cell's sub-sites, selected over that cell's points alone: the same
    /// selection rule, brute-forced, with no other cell in the picture.
    List<int> perCellReference(
      ClusterIndex index,
      RankOrder rankOrder,
      Int32List cells,
      int cell,
      double subRadius,
    ) {
      final members = [
        for (final p in rankOrder.order)
          if (cells[p] == cell) p,
      ];
      final claimed = <int>{};
      final sites = <int>[];
      for (final seed in members) {
        if (claimed.contains(seed)) continue;
        final sx = index.coords[2 * seed];
        final sy = index.coords[2 * seed + 1];
        for (final q in members) {
          if (claimed.contains(q)) continue;
          final dx = index.coords[2 * q] - sx;
          final dy = index.coords[2 * q + 1] - sy;
          if (dx * dx + dy * dy <= subRadius * subRadius) claimed.add(q);
        }
        sites.add(seed);
      }
      return sites;
    }

    ({
      ClusterIndex index,
      RankOrder order,
      SiteSelection main,
      Int32List cells,
      Float64List subRadii,
      SubSiteSelection sub,
    })
    run(NearPointColumns cols, double radiusMetres, {List<int>? scope}) {
      final index = buildClusterIndex(cols, _baseLat, _baseLng);
      final order = buildRankOrder(cols, ClusterSort.score);
      final main = selectSites(
        index: index,
        rankOrder: order,
        radiusMetres: radiusMetres,
        scope: scope,
      );
      final cells = cellsOf(
        index,
        order,
        main.siteRows,
        radiusMetres,
        scope: scope,
      );
      final subRadii = subRadiiOf(main.claimSpreads);
      final sub = selectSubSites(
        index: index,
        rankOrder: order,
        cellOf: cells,
        subRadii: subRadii,
      );
      return (
        index: index,
        order: order,
        main: main,
        cells: cells,
        subRadii: subRadii,
        sub: sub,
      );
    }

    List<_Row> randomPoints(Random rng, int n) => List<_Row>.generate(
      n,
      (i) => _pt(
        'p$i',
        east: rng.nextDouble() * 600 - 300,
        north: rng.nextDouble() * 600 - 300,
        score: rng.nextInt(5),
      ),
    );

    test('one global walk gives each cell exactly what selecting inside that '
        'cell alone would', () {
      final rng = Random(101);
      for (var trial = 0; trial < 20; trial++) {
        final cols = _columns(randomPoints(rng, rng.nextInt(90) + 1));
        for (final r in [60.0, 140.0]) {
          final got = run(cols, r);
          for (var c = 0; c < got.main.siteRows.length; c++) {
            final slice = got.sub.siteRows.sublist(
              got.sub.offsets[c],
              got.sub.offsets[c + 1],
            );
            expect(
              slice,
              perCellReference(
                got.index,
                got.order,
                got.cells,
                c,
                got.subRadii[c],
              ),
              reason: 'trial $trial cell $c @ r=$r',
            );
          }
        }
      }
    });

    test('every sub-site sits in the cell it was selected into, and every '
        'cell keeps its slice in rank order', () {
      final rng = Random(202);
      for (var trial = 0; trial < 15; trial++) {
        final cols = _columns(randomPoints(rng, rng.nextInt(90) + 1));
        final got = run(cols, 90);
        for (var c = 0; c < got.main.siteRows.length; c++) {
          var previousRank = -1;
          for (var i = got.sub.offsets[c]; i < got.sub.offsets[c + 1]; i++) {
            final row = got.sub.siteRows[i];
            expect(got.cells[row], c, reason: 'trial $trial sub-site $row');
            expect(got.order.rank[row], greaterThan(previousRank));
            previousRank = got.order.rank[row];
          }
        }
      }
    });

    test('every in-scope point has a sub-site of its own cell within that '
        "cell's sub-radius — the nesting the layer below relies on", () {
      final rng = Random(303);
      for (var trial = 0; trial < 15; trial++) {
        final cols = _columns(randomPoints(rng, rng.nextInt(90) + 1));
        final got = run(cols, 75);
        for (var p = 0; p < cols.ids.length; p++) {
          final c = got.cells[p];
          expect(c, greaterThanOrEqualTo(0));
          var covered = false;
          for (var i = got.sub.offsets[c]; i < got.sub.offsets[c + 1]; i++) {
            final site = got.sub.siteRows[i];
            final dx = got.index.coords[2 * p] - got.index.coords[2 * site];
            final dy =
                got.index.coords[2 * p + 1] - got.index.coords[2 * site + 1];
            if (sqrt(dx * dx + dy * dy) <= got.subRadii[c] + 1e-9) {
              covered = true;
              break;
            }
          }
          expect(covered, isTrue, reason: 'trial $trial point $p uncovered');
        }
      }
    });

    test(
      "a cell's sub-sites are pairwise further apart than its sub-radius",
      () {
        final rng = Random(404);
        for (var trial = 0; trial < 15; trial++) {
          final cols = _columns(randomPoints(rng, rng.nextInt(90) + 1));
          final got = run(cols, 120);
          for (var c = 0; c < got.main.siteRows.length; c++) {
            for (var i = got.sub.offsets[c]; i < got.sub.offsets[c + 1]; i++) {
              for (var j = i + 1; j < got.sub.offsets[c + 1]; j++) {
                final a = got.sub.siteRows[i];
                final b = got.sub.siteRows[j];
                final dx = got.index.coords[2 * a] - got.index.coords[2 * b];
                final dy =
                    got.index.coords[2 * a + 1] - got.index.coords[2 * b + 1];
                expect(
                  sqrt(dx * dx + dy * dy),
                  greaterThan(got.subRadii[c] - 1e-9),
                  reason: 'trial $trial cell $c sub-sites $a/$b',
                );
              }
            }
          }
        }
      },
    );

    test('a scoped sweep leaves out-of-scope rows out of every cell', () {
      final rng = Random(505);
      final cols = _columns(randomPoints(rng, 200));
      final scope = [for (var i = 0; i < 200; i += 2) i];
      final got = run(cols, 80, scope: scope);
      final inScope = scope.toSet();
      for (final row in got.sub.siteRows) {
        expect(inScope, contains(row));
      }
      // Coverage still holds for the rows that are in scope.
      for (final p in scope) {
        expect(got.cells[p], greaterThanOrEqualTo(0));
      }
    });

    test('a cell whose points all sit inside its sub-radius has exactly one '
        'sub-site: its own highest-ranked member', () {
      // Inside the floor, so the sub-radius is the floor whatever the
      // cell's own reach divides down to.
      final near = floorMetres / 2;
      final points = [
        _pt('a', east: 0, north: 0, score: 10),
        _pt('b', east: near, north: 0, score: 5),
        _pt('c', east: 0, north: near, score: 1),
      ];
      final got = run(_columns(points), 200);
      expect(got.main.siteRows, hasLength(1));
      expect(got.sub.offsets, [0, 1]);
      expect(got.sub.siteRows.single, 0); // 'a', the top-ranked row
    });
  });

  group('assignToNearestSite — the two-layer output', () {
    const divisor = 1.5;
    const floorMetres = 3.0;

    ({
      ClusterIndex index,
      RankOrder order,
      ClusterRows rows,
      AssignBreakdown timings,
      Float64List subRadii,
    })
    runTwoLayer(
      NearPointColumns cols,
      double radiusMetres, {
      List<int>? scope,
    }) {
      final index = buildClusterIndex(cols, _baseLat, _baseLng);
      final order = buildRankOrder(cols, ClusterSort.score);
      final main = selectSites(
        index: index,
        rankOrder: order,
        radiusMetres: radiusMetres,
        scope: scope,
      );
      final cells = assignMainCells(
        index: index,
        rankOrder: order,
        siteRows: main.siteRows,
        radiusMetres: radiusMetres,
        scope: scope,
      );
      // Sized from the cells assignMainCells actually assembled, exactly as
      // the worker session now measures — not from main.claimSpreads.
      final subRadii = measureCellExtents(
        index: index,
        cellOf: cells.cellOf,
        cellCount: main.siteRows.length,
        divisor: divisor,
        floorMetres: floorMetres,
      );
      final sub = selectSubSites(
        index: index,
        rankOrder: order,
        cellOf: cells.cellOf,
        subRadii: subRadii,
      );
      final result = assignToNearestSite(
        index: index,
        rankOrder: order,
        siteRows: main.siteRows,
        radiusMetres: radiusMetres,
        sweepOrder: _sweepOrderOf(index.coords),
        scope: scope,
        mainCells: cells,
        claimSpreads: main.claimSpreads,
        subSites: sub,
      );
      return (
        index: index,
        order: order,
        rows: result.rows,
        timings: result.timings,
        subRadii: subRadii,
      );
    }

    List<_Row> randomPoints(Random rng, int n) => List<_Row>.generate(
      n,
      (i) => _pt(
        'p$i',
        east: rng.nextDouble() * 500 - 250,
        north: rng.nextDouble() * 500 - 250,
        score: rng.nextInt(5),
      ),
    );

    /// Which sub-cell each of cluster [c]'s members lands in, brute-forced
    /// against the stored sub-site rows — the re-derivation drilling relies
    /// on, done here without any of the pass's own bookkeeping.
    Map<int, List<int>> subMembersOf(
      ClusterIndex index,
      RankOrder order,
      ClusterRows rows,
      int c,
    ) {
      final members = [
        for (var j = rows.memberOffsets[c]; j < rows.memberOffsets[c + 1]; j++)
          rows.memberRows[j],
      ]..sort((a, b) => order.rank[a].compareTo(order.rank[b]));
      final byCell = <int, List<int>>{};
      for (final p in members) {
        var best = -1;
        var bestSq = double.infinity;
        for (var i = rows.subOffsets[c]; i < rows.subOffsets[c + 1]; i++) {
          final site = rows.subSiteRows[i];
          final dx = index.coords[2 * p] - index.coords[2 * site];
          final dy = index.coords[2 * p + 1] - index.coords[2 * site + 1];
          final dSq = dx * dx + dy * dy;
          if (dSq < bestSq) {
            bestSq = dSq;
            best = i;
          }
        }
        (byCell[best] ??= <int>[]).add(p);
      }
      return byCell;
    }

    test('same inputs give a byte-identical two-layer result', () {
      final cols = generateSyntheticNearPoints(n: 2500, seed: 909);
      for (final r in [30.0, 90.0]) {
        final a = runTwoLayer(cols, r).rows;
        final b = runTwoLayer(cols, r).rows;
        expect(a.subOffsets, b.subOffsets, reason: 'subOffsets @ r=$r');
        expect(a.subSiteRows, b.subSiteRows, reason: 'subSiteRows @ r=$r');
        expect(
          a.subLeaderRows,
          b.subLeaderRows,
          reason: 'subLeaderRows @ r=$r',
        );
        expect(a.subCounts, b.subCounts, reason: 'subCounts @ r=$r');
        expect(a.subSpreads, b.subSpreads, reason: 'subSpreads @ r=$r');
        expect(
          a.subClaimSpreads,
          b.subClaimSpreads,
          reason: 'subClaimSpreads @ r=$r',
        );
        expect(a.subCentroidLats, b.subCentroidLats, reason: 'subCentroids');
        expect(a.subCentroidLngs, b.subCentroidLngs, reason: 'subCentroids');
        expect(a.subHullLats, b.subHullLats, reason: 'subHullLats @ r=$r');
        expect(a.subHullLngs, b.subHullLngs, reason: 'subHullLngs @ r=$r');
        expect(a.subHullOffsets, b.subHullOffsets, reason: 'subHullOffsets');
      }
    });

    test('every sub-cell nests inside the cluster it is filed under: its site '
        'and leader are members, the slice accounts for every member exactly '
        'once, and a cluster has sub-cells only when its measured subRadii '
        "entry clears the sentinel", () {
      final rng = Random(707);
      for (var trial = 0; trial < 15; trial++) {
        final cols = _columns(randomPoints(rng, rng.nextInt(120) + 1));
        final got = runTwoLayer(cols, 70);
        final rows = got.rows;
        for (var c = 0; c < rows.leaderRows.length; c++) {
          final members = {
            for (
              var j = rows.memberOffsets[c];
              j < rows.memberOffsets[c + 1];
              j++
            )
              rows.memberRows[j],
          };
          var counted = 0;
          for (var i = rows.subOffsets[c]; i < rows.subOffsets[c + 1]; i++) {
            expect(members, contains(rows.subSiteRows[i]));
            expect(members, contains(rows.subLeaderRows[i]));
            counted += rows.subCounts[i];
          }
          final subCellCount = rows.subOffsets[c + 1] - rows.subOffsets[c];
          if (got.subRadii[c] > 0) {
            expect(
              subCellCount,
              greaterThan(0),
              reason:
                  'trial $trial cluster $c above the floor has no '
                  'sub-cells',
            );
            expect(
              counted,
              members.length,
              reason: 'trial $trial cluster $c sub-cell counts',
            );
          } else {
            // At the sentinel: the cell was skipped outright, so none of its
            // members were claimed into a sub-cell at all.
            expect(
              subCellCount,
              0,
              reason: 'trial $trial cluster $c at the floor has sub-cells',
            );
            expect(
              counted,
              0,
              reason: 'trial $trial cluster $c at the floor claimed members',
            );
          }
        }
        expect(rows.subOffsets.last, rows.subSiteRows.length);
        expect(rows.subOffsets.last, got.timings.subSitesOut);
      }
    });

    test('sub-cell aggregates match a re-derivation from the stored sites '
        'alone — the guarantee that not storing sub-membership costs '
        'nothing', () {
      final rng = Random(808);
      for (var trial = 0; trial < 12; trial++) {
        final cols = _columns(randomPoints(rng, rng.nextInt(120) + 1));
        final got = runTwoLayer(cols, 85);
        final rows = got.rows;
        for (var c = 0; c < rows.leaderRows.length; c++) {
          final derived = subMembersOf(got.index, got.order, rows, c);
          for (var i = rows.subOffsets[c]; i < rows.subOffsets[c + 1]; i++) {
            final members = derived[i]!;
            expect(rows.subCounts[i], members.length, reason: 'sub $i count');
            expect(
              rows.subLeaderRows[i],
              members.first,
              reason: 'sub $i leader',
            );

            final lx = got.index.coords[2 * members.first];
            final ly = got.index.coords[2 * members.first + 1];
            var maxSq = 0.0;
            for (final m in members) {
              final dx = got.index.coords[2 * m] - lx;
              final dy = got.index.coords[2 * m + 1] - ly;
              final dSq = dx * dx + dy * dy;
              if (dSq > maxSq) maxSq = dSq;
            }
            expect(
              rows.subSpreads[i],
              maxSq == 0 ? 0 : sqrt(maxSq),
              reason: 'sub $i spread',
            );
          }
        }
      }
    });

    test('the main layer is untouched by the sub-layer riding along', () {
      final cols = generateSyntheticNearPoints(n: 2000, seed: 4242);
      for (final r in [25.0, 80.0]) {
        final withSub = runTwoLayer(cols, r).rows;
        final index = buildClusterIndex(cols, _baseLat, _baseLng);
        final order = buildRankOrder(cols, ClusterSort.score);
        final bare = nearPointClusterRows(
          index: index,
          rankOrder: order,
          radiusMetres: r,
        );
        _expectSameRows(withSub, bare, 'r=$r');
      }
    });

    test('a scoped two-layer pass keeps every sub-site inside the scope', () {
      final rng = Random(606);
      final cols = _columns(randomPoints(rng, 300));
      final scope = [for (var i = 0; i < 300; i += 3) i];
      final rows = runTwoLayer(cols, 60, scope: scope).rows;
      final inScope = scope.toSet();
      for (final row in rows.subSiteRows) {
        expect(inScope, contains(row));
      }
      for (final row in rows.subLeaderRows) {
        expect(inScope, contains(row));
      }
    });
  });

  group('ServedClusterRows.subLayerRowsAt — the layer a drill serves', () {
    const divisor = 1.5;
    const floorMetres = 3.0;

    ({ClusterIndex index, RankOrder order, ClusterRows rows}) runTwoLayer(
      NearPointColumns cols,
      double radiusMetres,
    ) {
      final index = buildClusterIndex(cols, _baseLat, _baseLng);
      final order = buildRankOrder(cols, ClusterSort.score);
      final main = selectSites(
        index: index,
        rankOrder: order,
        radiusMetres: radiusMetres,
      );
      final cells = assignMainCells(
        index: index,
        rankOrder: order,
        siteRows: main.siteRows,
        radiusMetres: radiusMetres,
      );
      final sub = selectSubSites(
        index: index,
        rankOrder: order,
        cellOf: cells.cellOf,
        subRadii: Float64List.fromList([
          for (final s in main.claimSpreads)
            subdivisionRadiusMetres(
              s,
              divisor: divisor,
              floorMetres: floorMetres,
            ),
        ]),
      );
      final result = assignToNearestSite(
        index: index,
        rankOrder: order,
        siteRows: main.siteRows,
        radiusMetres: radiusMetres,
        sweepOrder: _sweepOrderOf(index.coords),
        mainCells: cells,
        claimSpreads: main.claimSpreads,
        subSites: sub,
      );
      return (index: index, order: order, rows: result.rows);
    }

    test('serving a stored sub-layer gives exactly what a real pass over the '
        'same sites gives — membership, leaders and hulls alike', () {
      final cols = generateSyntheticNearPoints(n: 1200, seed: 5150);
      const radius = 70.0;
      final got = runTwoLayer(cols, radius);
      final served = ServedClusterRows(
        rows: got.rows,
        points: cols,
        radiusMetres: radius,
      );

      var checked = 0;
      for (var c = 0; c < got.rows.leaderRows.length; c++) {
        final drillRows = served.subLayerRowsAt(c);
        if (drillRows == null) continue;
        checked++;

        // The pass the drill request itself runs: assign the drilled members
        // to the stored sub-sites, unbounded because the site set is given.
        final scope = [
          for (
            var j = got.rows.memberOffsets[c];
            j < got.rows.memberOffsets[c + 1];
            j++
          )
            got.rows.memberRows[j],
        ]..sort();
        final lo = got.rows.subOffsets[c];
        final hi = got.rows.subOffsets[c + 1];
        final siteRows = Int32List.fromList([
          for (var i = lo; i < hi; i++) got.rows.subSiteRows[i],
        ]);
        final cells = assignMainCells(
          index: got.index,
          rankOrder: got.order,
          siteRows: siteRows,
          radiusMetres: double.infinity,
          scope: scope,
        );
        final worker = assignToNearestSite(
          index: got.index,
          rankOrder: got.order,
          siteRows: siteRows,
          radiusMetres: double.infinity,
          sweepOrder: _sweepOrderOf(got.index.coords),
          scope: scope,
          mainCells: cells,
        ).rows;

        expect(
          drillRows.leaderRows,
          worker.leaderRows,
          reason: 'cluster $c seeds',
        );
        expect(
          drillRows.memberRows,
          worker.memberRows,
          reason: 'cluster $c members',
        );
        expect(
          drillRows.memberOffsets,
          worker.memberOffsets,
          reason: 'cluster $c offsets',
        );
        expect(
          drillRows.hullLats,
          worker.hullLats,
          reason: 'cluster $c hull lats',
        );
        expect(
          drillRows.hullOffsets,
          worker.hullOffsets,
          reason: 'cluster $c hull offsets',
        );
        expect(
          drillRows.centroidLats,
          worker.centroidLats,
          reason: 'cluster $c centroids',
        );
        expect(drillRows.spreads, worker.spreads, reason: 'cluster $c spreads');
      }
      expect(checked, greaterThan(0), reason: 'no cluster carried a sub-layer');
    });

    test('a served sub-layer carries no layer of its own — the signal that a '
        'pass still has to run for it', () {
      final cols = generateSyntheticNearPoints(n: 600, seed: 2718);
      final got = runTwoLayer(cols, 50);
      final served = ServedClusterRows(
        rows: got.rows,
        points: cols,
        radiusMetres: 50,
      );
      final drillRows = served.subLayerRowsAt(0)!;
      expect(drillRows.subSiteRows, isEmpty);
      expect(drillRows.subOffsets, hasLength(drillRows.leaderRows.length + 1));
      expect(drillRows.subOffsets.last, 0);
    });

    test('a cluster with no stored sub-layer serves nothing', () {
      final cols = generateSyntheticNearPoints(n: 200, seed: 31);
      final index = buildClusterIndex(cols, _baseLat, _baseLng);
      final order = buildRankOrder(cols, ClusterSort.score);
      final bare = nearPointClusterRows(
        index: index,
        rankOrder: order,
        radiusMetres: 60,
      );
      final served = ServedClusterRows(
        rows: bare,
        points: cols,
        radiusMetres: 60,
      );
      expect(served.subLayerRowsAt(0), isNull);
    });
  });
}
