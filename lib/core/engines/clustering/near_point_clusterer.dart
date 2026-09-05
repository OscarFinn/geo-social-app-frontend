import 'dart:math';
import 'dart:typed_data';

import 'package:geo_social/core/observability/instrumentation.dart';
import 'package:geo_social/core/models/near_point_columns.dart';
import 'package:geo_social/core/engines/clustering/cluster_rows.dart';
import 'package:geo_social/core/engines/clustering/convex_hull.dart';
import 'package:geo_social/core/engines/clustering/hull_simplify.dart';
import 'package:geo_social/core/engines/clustering/kd_tree.dart';
import 'package:geo_social/core/engines/clustering/marker_cluster.dart';
import 'package:geo_social/core/engines/clustering/projection.dart';
import 'package:geo_social/core/engines/clustering/zoom_radius.dart'
    show
        kHullSimplifyMaxAddedAreaFrac,
        kHullSimplifyTargetPoints,
        subdivisionRadiusMetres;

/// Ordering used to rank posts for seeding.
enum ClusterSort {
  /// Score (up−down) desc, tiebreak most-recent `published_at`.
  score,

  /// `published_at` desc — the "new" feed sort.
  recency,
}

// ── Split types ───────────────────────────────────────────────────────────────

/// Projection + flat coordinate buffer + kd-tree built from a point set.
/// Rebuilt only when point POSITIONS change; score/visibility updates reuse the
/// same instance (fingerprint guard in [ClusterIndexNotifier]).
typedef ClusterIndex = ({
  LocalProjection projection,
  Float64List coords, // interleaved (x, y) pairs, index-aligned with points
  KdTree tree,
});

extension ClusterIndexGeometry on ClusterIndex {
  double get centerLat => projection.centerLat;
}

/// Traversal order and reverse-lookup for the clustering pass.
typedef RankOrder = ({
  List<int> order, // rank position → point index (highest-ranked first)
  List<int> rank, // point index → rank position
});

/// What one [selectSites] sweep produced: the site rows in discovery (rank)
/// order, and how far each site actually reached when it claimed.
typedef SiteSelection = ({
  Int32List siteRows,

  /// Each site's farthest claim in metres; 0 for a site that claimed only
  /// itself.
  Float64List claimSpreads,
});

/// What one [selectSubSites] sweep produced, grouped by main cell.
typedef SubSiteSelection = ({
  /// Sub-site rows grouped by cell, each slice in rank order — any prefix
  /// of a slice is that cell's top-k sub-sites.
  Int32List siteRows,

  /// Length `main cell count + 1`, bounding each cell's slice of [siteRows]
  /// and [claimSpreads].
  Int32List offsets,

  /// Each sub-site's farthest claim, parallel to [siteRows].
  Float64List claimSpreads,
});

/// The cell every in-scope row belongs to, plus what asking cost.
typedef MainCellAssignment = ({
  /// Point row → site slot (a position in the site set), `-1` out of scope.
  Int32List cellOf,

  /// The site coordinates the answer was found in, flat (x, y) by site slot,
  /// and the tree over them — kept because a cell's own boundary is a
  /// question about its neighbouring sites (see [simplifyHullOutward]).
  Float64List siteCoords,
  KdTree siteTree,
  int pointsInScope,
  double siteTreeBuildMs,
  double nearestQueriesMs,
});

/// Where one [assignToNearestSite] call's time went. [bucketRankSortMs],
/// [hullSortMs] and [subHullSortMs] always read zero — kept so run schemas
/// line up. [cellMeasureMs] is timed by the caller and passed through.
typedef AssignBreakdown = ({
  double siteTreeBuildMs,
  double nearestQueriesMs,
  double cellMeasureMs,
  double bucketRankSortMs,
  double spreadCentroidMs,
  double hullBuildMs,
  double hullSortMs,
  double outputPackMs,
  double subQueriesMs,
  double dealOutMs,
  double subHullBuildMs,
  double subHullSortMs,
  int pointsInScope,
  int sitesOut,
  int subSitesOut,
  int hullCalls,
  int hullPoints,
  int subHullCalls,
  int subHullPoints,
  int hullVerticesIn,
  int hullVerticesOut,
  int hullVerticesInMax,
  int hullVerticesOutMax,
  int hullSimplified,
  int subHullVerticesIn,
  int subHullVerticesOut,
  int subHullVerticesInMax,
  int subHullVerticesOutMax,
  int subHullSimplified,
});

/// The ascending-(x, y, row-index) order `convexHull` requires its input
/// pre-sorted into — for callers without the worker's cached sweep order.
Int32List _sweepOrderFromCoords(Float64List coords) {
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

// ── Split functions ───────────────────────────────────────────────────────────

/// Builds a [ClusterIndex] from [points] projected about ([centerLat],
/// [centerLng]). Callers must ensure [points] is non-empty.
ClusterIndex buildClusterIndex(
  NearPointColumns points,
  double centerLat,
  double centerLng,
) {
  return buildClusterIndexXY(
    lats: points.lats,
    lngs: points.lngs,
    centerLat: centerLat,
    centerLng: centerLng,
  );
}

/// Builds a [ClusterIndex] from bare coordinate columns projected about
/// ([centerLat], [centerLng]) — the typed-array entry point a clustering
/// worker calls directly, without a [NearPointColumns] in hand.
/// [lats]/[lngs] must be the same length; callers must ensure it's non-zero.
ClusterIndex buildClusterIndexXY({
  required Float64List lats,
  required Float64List lngs,
  required double centerLat,
  required double centerLng,
}) {
  final proj = LocalProjection(centerLat, centerLng);
  final n = lats.length;
  final coords = span('cluster.project', () {
    final buf = Float64List(n * 2);
    for (var i = 0; i < n; i++) {
      proj.projectInto(lats[i], lngs[i], buf, 2 * i);
    }
    return buf;
  });
  final tree = span('cluster.tree', () => KdTree(coords));
  return (projection: proj, coords: coords, tree: tree);
}

/// Builds rank traversal order for [points] under [sort].
/// Callers must ensure [points] is non-empty.
RankOrder buildRankOrder(NearPointColumns points, ClusterSort sort) {
  return buildRankOrderTyped(
    ids: points.ids,
    scores: points.scores,
    publishedAtSeconds: points.publishedAtTimestamps,
    sort: sort,
  );
}

/// Builds rank traversal order from bare id/score/timestamp columns: the
/// typed-array entry point a clustering worker calls directly. Ids are still
/// required for the tiebreak; within an isolate group they cross as a
/// pointer-array send rather than a string copy. Callers must ensure all three
/// columns are the same length and non-empty.
RankOrder buildRankOrderTyped({
  required List<String> ids,
  required Int32List scores,
  required Int64List publishedAtSeconds,
  required ClusterSort sort,
}) {
  return span('cluster.sort', () {
    final n = ids.length;
    final o = List<int>.generate(n, (i) => i)
      ..sort((a, b) {
        switch (sort) {
          case ClusterSort.score:
            final byScore = scores[b] - scores[a];
            if (byScore != 0) return byScore;
            final byEpoch = publishedAtSeconds[b].compareTo(
              publishedAtSeconds[a],
            );
            if (byEpoch != 0) return byEpoch;
          case ClusterSort.recency:
            final byEpoch = publishedAtSeconds[b].compareTo(
              publishedAtSeconds[a],
            );
            if (byEpoch != 0) return byEpoch;
        }
        return ids[a].compareTo(ids[b]);
      });
    final r = List<int>.filled(n, 0);
    for (var pos = 0; pos < n; pos++) {
      r[o[pos]] = pos;
    }
    return (order: o, rank: r);
  });
}

/// Picks the site set: walking [rankOrder] best-ranked first, each unclaimed
/// point becomes a site and claims everything within [radiusMetres]. The
/// grouping is discarded — only [assignToNearestSite] builds cells. Sites
/// end up pairwise more than [radiusMetres] apart, and every in-scope point
/// within [radiusMetres] of some site. [scope] limits who can seed or be
/// claimed; `null` sweeps everything.
SiteSelection selectSites({
  required ClusterIndex index,
  required RankOrder rankOrder,
  required double radiusMetres,
  List<int>? scope,
}) {
  return span('cluster.selectSites', () {
    final n = index.coords.length ~/ 2;
    // When scoped, claimed starts all-true and only scope indices open up, so
    // it never doubles as an out-of-scope marker.
    final claimed = List<bool>.filled(n, scope != null);
    if (scope != null) {
      for (final i in scope) {
        claimed[i] = false;
      }
    }

    final siteRows = <int>[];
    final claimSpreads = <double>[];
    for (final seedIdx in rankOrder.order) {
      if (claimed[seedIdx]) continue;
      final sx = index.coords[2 * seedIdx];
      final sy = index.coords[2 * seedIdx + 1];

      final members = index.tree.within(sx, sy, radiusMetres, claimed);
      // The claim walk is the only pass that ever sees these distances, so
      // the running max is taken here rather than paid for again later.
      var maxSq = 0.0;
      for (final idx in members) {
        claimed[idx] = true;
        final dx = index.coords[2 * idx] - sx;
        final dy = index.coords[2 * idx + 1] - sy;
        final dSq = dx * dx + dy * dy;
        if (dSq > maxSq) maxSq = dSq;
      }
      siteRows.add(seedIdx);
      claimSpreads.add(maxSq == 0 ? 0 : sqrt(maxSq));
    }
    return (
      siteRows: Int32List.fromList(siteRows),
      claimSpreads: Float64List.fromList(claimSpreads),
    );
  });
}

/// Selects every cell's sub-site set in one global rank-order walk: an
/// unclaimed point seeds in the cell it lies in and claims same-cell points
/// within that cell's own sub-radius. Equal to running the sweep per cell.
///
/// A cell whose [subRadii] entry is `0` (the sentinel [measureCellExtents]
/// emits at or under the floor) is skipped outright: its points never seed
/// and are never claimed, so that cell's slice comes out empty rather than
/// every point getting a sub-site of its own.
SubSiteSelection selectSubSites({
  required ClusterIndex index,
  required RankOrder rankOrder,
  required Int32List cellOf,
  required Float64List subRadii,
}) {
  return span('cluster.selectSubSites', () {
    final n = index.coords.length ~/ 2;
    final cells = subRadii.length;
    final claimed = List<bool>.filled(n, true);
    for (var i = 0; i < n; i++) {
      if (cellOf[i] >= 0) claimed[i] = false;
    }

    final siteRows = <int>[];
    final siteCells = <int>[];
    final claimSpreads = <double>[];
    final perCellCount = Int32List(cells);
    for (final seedIdx in rankOrder.order) {
      final cell = cellOf[seedIdx];
      if (cell < 0 || subRadii[cell] <= 0 || claimed[seedIdx]) continue;
      final sx = index.coords[2 * seedIdx];
      final sy = index.coords[2 * seedIdx + 1];

      var maxSq = 0.0;
      for (final idx in index.tree.within(sx, sy, subRadii[cell], claimed)) {
        if (cellOf[idx] != cell) continue;
        claimed[idx] = true;
        final dx = index.coords[2 * idx] - sx;
        final dy = index.coords[2 * idx + 1] - sy;
        final dSq = dx * dx + dy * dy;
        if (dSq > maxSq) maxSq = dSq;
      }
      siteRows.add(seedIdx);
      siteCells.add(cell);
      claimSpreads.add(maxSq == 0 ? 0 : sqrt(maxSq));
      perCellCount[cell]++;
    }

    // Regrouped by cell, discovery order kept within each — so a cell's
    // slice stays in rank order and any prefix of it is that cell's top-k.
    final offsets = Int32List(cells + 1);
    for (var c = 0; c < cells; c++) {
      offsets[c + 1] = offsets[c] + perCellCount[c];
    }
    final cursor = Int32List.fromList(offsets.sublist(0, cells));
    final groupedRows = Int32List(siteRows.length);
    final groupedSpreads = Float64List(siteRows.length);
    for (var i = 0; i < siteRows.length; i++) {
      final slot = cursor[siteCells[i]]++;
      groupedRows[slot] = siteRows[i];
      groupedSpreads[slot] = claimSpreads[i];
    }

    return (
      siteRows: groupedRows,
      offsets: offsets,
      claimSpreads: groupedSpreads,
    );
  });
}

/// Which cell every in-scope point falls in: the nearest [siteRows] site
/// within [radiusMetres], tie-broken by the site's rank position
/// ([RankOrder.rank] is a total order). `-1` marks a row outside [scope].
/// Asked once and handed on: the sub-site sweep and the assignment walk both
/// need this answer, and the query is the expensive part of both.
MainCellAssignment assignMainCells({
  required ClusterIndex index,
  required RankOrder rankOrder,
  required Int32List siteRows,
  required double radiusMetres,
  List<int>? scope,
}) {
  return span('cluster.mainCells', () {
    final siteTreeBuildWatch = Stopwatch()..start();
    final s = siteRows.length;
    final siteCoords = Float64List(s * 2);
    for (var i = 0; i < s; i++) {
      siteCoords[2 * i] = index.coords[2 * siteRows[i]];
      siteCoords[2 * i + 1] = index.coords[2 * siteRows[i] + 1];
    }
    final siteTree = KdTree(siteCoords);
    // Slot-indexed, matching what `nearest` returns: a site tree index, i.e. a
    // position in `siteRows`.
    final siteRank = Int32List(s);
    for (var i = 0; i < s; i++) {
      siteRank[i] = rankOrder.rank[siteRows[i]];
    }

    final n = index.coords.length ~/ 2;
    // Membership as a lookup rather than a re-sorted copy of the caller's
    // row-ordered scope: every walk downstream runs in rank order, and this
    // keeps that one global order for every caller.
    List<bool>? inScope;
    if (scope != null) {
      inScope = List<bool>.filled(n, false);
      for (final i in scope) {
        inScope[i] = true;
      }
    }
    siteTreeBuildWatch.stop();

    final nearestQueriesWatch = Stopwatch()..start();
    final cellOf = Int32List(n)..fillRange(0, n, -1);
    var pointsWalked = 0;
    for (final p in rankOrder.order) {
      if (inScope != null && !inScope[p]) continue;
      final slot = siteTree.nearest(
        index.coords[2 * p],
        index.coords[2 * p + 1],
        radiusMetres,
        tieBreak: siteRank,
      );
      assert(
        slot != -1,
        'point $p has no site within radiusMetres — siteRows/scope must '
        'come from selectSites over the same sweep',
      );
      cellOf[p] = slot;
      pointsWalked++;
    }
    nearestQueriesWatch.stop();

    return (
      cellOf: cellOf,
      siteCoords: siteCoords,
      siteTree: siteTree,
      pointsInScope: pointsWalked,
      siteTreeBuildMs: siteTreeBuildWatch.elapsedMicroseconds / 1000,
      nearestQueriesMs: nearestQueriesWatch.elapsedMicroseconds / 1000,
    );
  });
}

/// Each main cell's sub-radius, measured from the members [cellOf] actually
/// assembled: farthest member from the cell's mean, divided down by
/// [subdivisionRadiusMetres]'s rule. Sizing from a site's claim-time reach
/// undershoots, because nearest-centre assignment hands a cell points its
/// site never claimed.
///
/// A cell whose radius would land at or under [floorMetres] — or with no
/// members at all — gets the sentinel `0`: [selectSubSites] and
/// [assignToNearestSite] read it as "don't subdivide this cell".
Float64List measureCellExtents({
  required ClusterIndex index,
  required Int32List cellOf,
  required int cellCount,
  required double divisor,
  required double floorMetres,
}) {
  return span('cluster.cellMeasure', () {
    final sumX = Float64List(cellCount);
    final sumY = Float64List(cellCount);
    final counts = Int32List(cellCount);
    for (var p = 0; p < cellOf.length; p++) {
      final cell = cellOf[p];
      if (cell < 0) continue;
      sumX[cell] += index.coords[2 * p];
      sumY[cell] += index.coords[2 * p + 1];
      counts[cell]++;
    }

    final meanX = Float64List(cellCount);
    final meanY = Float64List(cellCount);
    for (var c = 0; c < cellCount; c++) {
      if (counts[c] == 0) continue;
      meanX[c] = sumX[c] / counts[c];
      meanY[c] = sumY[c] / counts[c];
    }

    final maxSq = Float64List(cellCount);
    for (var p = 0; p < cellOf.length; p++) {
      final cell = cellOf[p];
      if (cell < 0) continue;
      final dx = index.coords[2 * p] - meanX[cell];
      final dy = index.coords[2 * p + 1] - meanY[cell];
      final dSq = dx * dx + dy * dy;
      if (dSq > maxSq[cell]) maxSq[cell] = dSq;
    }

    final subRadii = Float64List(cellCount);
    for (var c = 0; c < cellCount; c++) {
      if (counts[c] == 0) continue; // sentinel 0: nothing assigned to size from
      final extent = sqrt(maxSq[c]);
      subRadii[c] = extent / divisor <= floorMetres
          ? 0
          : subdivisionRadiusMetres(
              extent,
              divisor: divisor,
              floorMetres: floorMetres,
            );
    }
    return subRadii;
  });
}

/// A cell's own ground as a yes/no test on a projected point: within
/// [radiusMetres] of the cell's site, and no closer to any other site. Only
/// sites within `2 * radiusMetres` can win a point off this one, so the
/// neighbourhood query is all the test ever needs.
bool Function(Point<double>) _cellGround({
  required MainCellAssignment cells,
  required int slot,
  required double radiusMetres,
}) {
  final siteCoords = cells.siteCoords;
  final sx = siteCoords[2 * slot];
  final sy = siteCoords[2 * slot + 1];
  final neighbours = cells.siteTree.within(sx, sy, 2 * radiusMetres);
  final radiusSq = radiusMetres * radiusMetres;

  return (p) {
    final dx = p.x - sx;
    final dy = p.y - sy;
    final mineSq = dx * dx + dy * dy;
    if (mineSq > radiusSq) return false;
    for (final n in neighbours) {
      if (n == slot) continue;
      final nx = p.x - siteCoords[2 * n];
      final ny = p.y - siteCoords[2 * n + 1];
      if (nx * nx + ny * ny < mineSq) return false;
    }
    return true;
  };
}

/// A sub-cell's ground: its parent cell's ground, narrowed to the points
/// closer to this sub-site than to any other sub-site of that cell — the
/// same rule the assignment walk uses to place a point.
bool Function(Point<double>) _subCellGround({
  required bool Function(Point<double>) parentGround,
  required Float64List coords,
  required Int32List subRows,
  required int sliceStart,
  required int sliceEnd,
  required int index,
}) {
  final mx = coords[2 * subRows[index]];
  final my = coords[2 * subRows[index] + 1];

  return (p) {
    if (!parentGround(p)) return false;
    final dx = p.x - mx;
    final dy = p.y - my;
    final mineSq = dx * dx + dy * dy;
    for (var i = sliceStart; i < sliceEnd; i++) {
      if (i == index) continue;
      final ox = p.x - coords[2 * subRows[i]];
      final oy = p.y - coords[2 * subRows[i] + 1];
      if (ox * ox + oy * oy < mineSq) return false;
    }
    return true;
  };
}

/// Assigns every in-scope point to its nearest [siteRows] site and emits the
/// resulting cells, with each cell's hull, centroid and spread — and the
/// sub-cell layer alongside when [subSites] is given.
///
/// Cells emit in site order; a cell's seed is its highest-ranked member
/// (the leader), which is not always the site. [sweepOrder] must cover
/// every row in [index], sorted by (x, y) — hull input is dealt out from
/// it. [scope] must match the scope [siteRows] was selected under.
({ClusterRows rows, AssignBreakdown timings}) assignToNearestSite({
  required ClusterIndex index,
  required RankOrder rankOrder,
  required Int32List siteRows,
  required double radiusMetres,
  required Int32List sweepOrder,
  List<int>? scope,
  MainCellAssignment? mainCells,
  Float64List? claimSpreads,
  SubSiteSelection? subSites,

  /// See [AssignBreakdown.cellMeasureMs].
  double cellMeasureMs = 0,
}) {
  return span('cluster.assign', () {
    final s = siteRows.length;
    final cells =
        mainCells ??
        assignMainCells(
          index: index,
          rankOrder: rankOrder,
          siteRows: siteRows,
          radiusMetres: radiusMetres,
          scope: scope,
        );
    final cellOf = cells.cellOf;
    final n = index.coords.length ~/ 2;

    final nearestQueriesWatch = Stopwatch()..start();
    final buckets = List.generate(s, (_) => <int>[]);
    // A cell's first arrival under rank-order traversal is its leader, so
    // spread grows as members land instead of needing a second walk.
    final leaderX = Float64List(s);
    final leaderY = Float64List(s);
    final spreadSq = Float64List(s);
    for (final p in rankOrder.order) {
      final slot = cellOf[p];
      if (slot < 0) continue;
      final px = index.coords[2 * p];
      final py = index.coords[2 * p + 1];
      final bucket = buckets[slot];
      if (bucket.isEmpty) {
        leaderX[slot] = px;
        leaderY[slot] = py;
      } else {
        final dx = px - leaderX[slot];
        final dy = py - leaderY[slot];
        final dSq = dx * dx + dy * dy;
        if (dSq > spreadSq[slot]) spreadSq[slot] = dSq;
      }
      bucket.add(p);
    }
    nearestQueriesWatch.stop();

    final subQueriesWatch = Stopwatch();
    final subCount = subSites?.siteRows.length ?? 0;
    final subBuckets = List.generate(subCount, (_) => <int>[]);
    final subLeaderX = Float64List(subCount);
    final subLeaderY = Float64List(subCount);
    final subSpreadSq = Float64List(subCount);
    // Each point's chosen sub-cell, `-1` out of scope (or with no sub-layer
    // at all) — the deal-out walk's second target, alongside cellOf.
    final subCellOf = Int32List(n)..fillRange(0, n, -1);
    if (subSites != null) {
      subQueriesWatch.start();
      final subOffsets = subSites.offsets;
      final subRows = subSites.siteRows;
      for (final p in rankOrder.order) {
        final cell = cellOf[p];
        if (cell < 0) continue;
        final px = index.coords[2 * p];
        final py = index.coords[2 * p + 1];
        // A cell's own sub-sites are few — they sit more than the cell's
        // sub-radius apart inside a cell no wider than its own reach — so
        // scanning the slice beats indexing it.
        var best = -1;
        var bestSq = double.infinity;
        for (var i = subOffsets[cell]; i < subOffsets[cell + 1]; i++) {
          final site = subRows[i];
          final dx = px - index.coords[2 * site];
          final dy = py - index.coords[2 * site + 1];
          final dSq = dx * dx + dy * dy;
          // Strictly closer only, so a tie keeps the earlier — higher-ranked
          // — sub-site, the same order the slice is already in.
          if (dSq < bestSq) {
            bestSq = dSq;
            best = i;
          }
        }
        subCellOf[p] = best;
        // The cell's own sub-layer was skipped at the floor: no slice to
        // have scanned, so best stayed -1 and there's no bucket to join.
        if (best < 0) continue;
        final bucket = subBuckets[best];
        if (bucket.isEmpty) {
          subLeaderX[best] = px;
          subLeaderY[best] = py;
        } else {
          final dx = px - subLeaderX[best];
          final dy = py - subLeaderY[best];
          final dSq = dx * dx + dy * dy;
          if (dSq > subSpreadSq[best]) subSpreadSq[best] = dSq;
        }
        bucket.add(p);
      }
      subQueriesWatch.stop();
    }

    // One pass over the pre-sorted sweep order places every in-scope row
    // into its cell's and sub-cell's hull-input slices — hull input arrives
    // sorted without any per-cell sort.
    final dealOutWatch = Stopwatch()..start();
    final mainHullInputOffsets = Int32List(s + 1);
    for (var slot = 0; slot < s; slot++) {
      mainHullInputOffsets[slot + 1] =
          mainHullInputOffsets[slot] + buckets[slot].length;
    }
    final mainHullInputFlat = Int32List(mainHullInputOffsets[s]);
    final mainHullCursor = Int32List.fromList(
      mainHullInputOffsets.sublist(0, s),
    );

    final subHullInputOffsets = Int32List(subCount + 1);
    for (var i = 0; i < subCount; i++) {
      subHullInputOffsets[i + 1] =
          subHullInputOffsets[i] + subBuckets[i].length;
    }
    final subHullInputFlat = Int32List(subHullInputOffsets[subCount]);
    final subHullCursor = Int32List.fromList(
      subHullInputOffsets.sublist(0, subCount),
    );

    for (final row in sweepOrder) {
      final slot = cellOf[row];
      if (slot < 0) continue;
      mainHullInputFlat[mainHullCursor[slot]++] = row;
      final subSlot = subCellOf[row];
      if (subSlot >= 0) {
        subHullInputFlat[subHullCursor[subSlot]++] = row;
      }
    }
    dealOutWatch.stop();

    // Each cell interleaves all three sections, so per-section stopwatches
    // accumulate across the loop.
    final spreadCentroidWatch = Stopwatch();
    final hullBuildWatch = Stopwatch();
    final hullSink = HullTimingSink();
    final subHullBuildWatch = Stopwatch();
    final subHullSink = HullTimingSink();
    final outputPackWatch = Stopwatch();

    var hullVerticesIn = 0;
    var hullVerticesOut = 0;
    var hullVerticesInMax = 0;
    var hullVerticesOutMax = 0;
    var hullSimplified = 0;
    var subHullVerticesIn = 0;
    var subHullVerticesOut = 0;
    var subHullVerticesInMax = 0;
    var subHullVerticesOutMax = 0;
    var subHullSimplified = 0;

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
      final members = buckets[slot];
      final leader = members.first;

      hullBuildWatch.start();
      final hull = convexHull(
        Int32List.sublistView(
          mainHullInputFlat,
          mainHullInputOffsets[slot],
          mainHullInputOffsets[slot + 1],
        ),
        index.coords,
        hullSink,
      );
      final points = [
        for (final v in hull)
          Point(index.coords[2 * v], index.coords[2 * v + 1]),
      ];
      final drawn = hull.length > kHullSimplifyTargetPoints
          ? simplifyHullOutward(
              points,
              _cellGround(cells: cells, slot: slot, radiusMetres: radiusMetres),
              targetPoints: kHullSimplifyTargetPoints,
              maxAddedAreaFrac: kHullSimplifyMaxAddedAreaFrac,
            )
          : points;
      hullBuildWatch.stop();

      hullVerticesIn += hull.length;
      hullVerticesOut += drawn.length;
      if (hull.length > hullVerticesInMax) hullVerticesInMax = hull.length;
      if (drawn.length > hullVerticesOutMax) hullVerticesOutMax = drawn.length;
      if (hull.length > kHullSimplifyTargetPoints) hullSimplified++;

      spreadCentroidWatch.start();
      double centroidX, centroidY;
      if (hull.length >= 3) {
        final c = polygonCentroid(hull, index.coords);
        centroidX = c.x;
        centroidY = c.y;
      } else {
        // Too few members, or fully collinear: no polygon area to take a
        // centroid of. The mean covers every member point, not just the
        // hull's own (possibly 1 or 2) vertices.
        var sumX = 0.0, sumY = 0.0;
        for (final idx in members) {
          sumX += index.coords[2 * idx];
          sumY += index.coords[2 * idx + 1];
        }
        centroidX = sumX / members.length;
        centroidY = sumY / members.length;
      }
      spreadCentroidWatch.stop();

      outputPackWatch.start();
      // Vertex count carries no shape decision here — 1, 2 or many — the
      // render end classifies what a hull draws as.
      for (final p in drawn) {
        final ll = index.projection.unproject(p.x, p.y);
        hullLats.add(ll.lat);
        hullLngs.add(ll.lng);
      }
      hullOffsets.add(hullLats.length);
      final centroidLL = index.projection.unproject(centroidX, centroidY);
      centroidLats.add(centroidLL.lat);
      centroidLngs.add(centroidLL.lng);

      leaderRows.add(leader);
      memberRows.addAll(members);
      memberOffsets.add(memberRows.length);
      spreads.add(spreadSq[slot] == 0 ? 0 : sqrt(spreadSq[slot]));
      outputPackWatch.stop();
    }

    // Sub-cells come out already grouped by their parent cell, in the order
    // they were selected — so the emitted slices need no regrouping and a
    // cell's prefix stays its top-k.
    final subLeaderRows = Int32List(subCount);
    final subCounts = Int32List(subCount);
    final subSpreads = Float64List(subCount);
    final subCentroidLats = Float64List(subCount);
    final subCentroidLngs = Float64List(subCount);
    final subHullLats = <double>[];
    final subHullLngs = <double>[];
    final subHullOffsets = Int32List(subCount + 1);

    // Sub-hulls come out grouped by parent cell (see the deal-out pass
    // above), so a parent's ground test is built once on first need and
    // reused for the rest of that cell's sub-hulls.
    int? parentCellSlot;
    bool Function(Point<double>)? parentGround;

    for (var i = 0; i < subCount; i++) {
      final members = subBuckets[i];

      subHullBuildWatch.start();
      final hull = convexHull(
        Int32List.sublistView(
          subHullInputFlat,
          subHullInputOffsets[i],
          subHullInputOffsets[i + 1],
        ),
        index.coords,
        subHullSink,
      );
      final points = [
        for (final v in hull)
          Point(index.coords[2 * v], index.coords[2 * v + 1]),
      ];
      var drawn = points;
      if (hull.length > kHullSimplifyTargetPoints) {
        final cell = cellOf[subSites!.siteRows[i]];
        if (cell != parentCellSlot) {
          parentCellSlot = cell;
          parentGround = _cellGround(
            cells: cells,
            slot: cell,
            radiusMetres: radiusMetres,
          );
        }
        drawn = simplifyHullOutward(
          points,
          _subCellGround(
            parentGround: parentGround!,
            coords: index.coords,
            subRows: subSites.siteRows,
            sliceStart: subSites.offsets[cell],
            sliceEnd: subSites.offsets[cell + 1],
            index: i,
          ),
          targetPoints: kHullSimplifyTargetPoints,
          maxAddedAreaFrac: kHullSimplifyMaxAddedAreaFrac,
        );
      }
      subHullBuildWatch.stop();

      subHullVerticesIn += hull.length;
      subHullVerticesOut += drawn.length;
      if (hull.length > subHullVerticesInMax) {
        subHullVerticesInMax = hull.length;
      }
      if (drawn.length > subHullVerticesOutMax) {
        subHullVerticesOutMax = drawn.length;
      }
      if (hull.length > kHullSimplifyTargetPoints) subHullSimplified++;

      spreadCentroidWatch.start();
      double centroidX, centroidY;
      if (hull.length >= 3) {
        final c = polygonCentroid(hull, index.coords);
        centroidX = c.x;
        centroidY = c.y;
      } else {
        var sumX = 0.0, sumY = 0.0;
        for (final idx in members) {
          sumX += index.coords[2 * idx];
          sumY += index.coords[2 * idx + 1];
        }
        centroidX = sumX / members.length;
        centroidY = sumY / members.length;
      }
      spreadCentroidWatch.stop();

      outputPackWatch.start();
      for (final p in drawn) {
        final ll = index.projection.unproject(p.x, p.y);
        subHullLats.add(ll.lat);
        subHullLngs.add(ll.lng);
      }
      subHullOffsets[i + 1] = subHullLats.length;
      final centroidLL = index.projection.unproject(centroidX, centroidY);
      subCentroidLats[i] = centroidLL.lat;
      subCentroidLngs[i] = centroidLL.lng;
      subLeaderRows[i] = members.first;
      subCounts[i] = members.length;
      subSpreads[i] = subSpreadSq[i] == 0 ? 0 : sqrt(subSpreadSq[i]);
      outputPackWatch.stop();
    }

    outputPackWatch.start();
    final rows = ClusterRows(
      leaderRows: Int32List.fromList(leaderRows),
      memberRows: Int32List.fromList(memberRows),
      memberOffsets: Int32List.fromList(memberOffsets),
      spreads: Float64List.fromList(spreads),
      claimSpreads: claimSpreads ?? Float64List(s),
      hullLats: Float64List.fromList(hullLats),
      hullLngs: Float64List.fromList(hullLngs),
      hullOffsets: Int32List.fromList(hullOffsets),
      centroidLats: Float64List.fromList(centroidLats),
      centroidLngs: Float64List.fromList(centroidLngs),
      subOffsets: subSites?.offsets ?? Int32List(s + 1),
      subSiteRows: subSites?.siteRows ?? Int32List(0),
      subClaimSpreads: subSites?.claimSpreads ?? Float64List(0),
      subLeaderRows: subLeaderRows,
      subCounts: subCounts,
      subSpreads: subSpreads,
      subCentroidLats: subCentroidLats,
      subCentroidLngs: subCentroidLngs,
      subHullLats: Float64List.fromList(subHullLats),
      subHullLngs: Float64List.fromList(subHullLngs),
      subHullOffsets: subHullOffsets,
    );
    outputPackWatch.stop();

    return (
      rows: rows,
      timings: (
        siteTreeBuildMs: cells.siteTreeBuildMs,
        nearestQueriesMs:
            cells.nearestQueriesMs +
            nearestQueriesWatch.elapsedMicroseconds / 1000,
        cellMeasureMs: cellMeasureMs,
        bucketRankSortMs: 0,
        spreadCentroidMs: spreadCentroidWatch.elapsedMicroseconds / 1000,
        hullBuildMs: hullBuildWatch.elapsedMicroseconds / 1000,
        hullSortMs: hullSink.sortWatch.elapsedMicroseconds / 1000,
        outputPackMs: outputPackWatch.elapsedMicroseconds / 1000,
        subQueriesMs: subQueriesWatch.elapsedMicroseconds / 1000,
        dealOutMs: dealOutWatch.elapsedMicroseconds / 1000,
        subHullBuildMs: subHullBuildWatch.elapsedMicroseconds / 1000,
        subHullSortMs: subHullSink.sortWatch.elapsedMicroseconds / 1000,
        pointsInScope: cells.pointsInScope,
        sitesOut: s,
        subSitesOut: subCount,
        hullCalls: hullSink.calls,
        hullPoints: hullSink.points,
        subHullCalls: subHullSink.calls,
        subHullPoints: subHullSink.points,
        hullVerticesIn: hullVerticesIn,
        hullVerticesOut: hullVerticesOut,
        hullVerticesInMax: hullVerticesInMax,
        hullVerticesOutMax: hullVerticesOutMax,
        hullSimplified: hullSimplified,
        subHullVerticesIn: subHullVerticesIn,
        subHullVerticesOut: subHullVerticesOut,
        subHullVerticesInMax: subHullVerticesInMax,
        subHullVerticesOutMax: subHullVerticesOutMax,
        subHullSimplified: subHullSimplified,
      ),
    );
  });
}

/// The full two-sweep pass: rank-seeded site selection ([selectSites]) then
/// nearest-site assignment ([assignToNearestSite]), emitting row indices
/// rather than materialized [MarkerCluster]s. Runs without touching
/// [NearPointColumns], whose `List<String>` ids can't cross an isolate
/// boundary; callers that need the sweeps timed separately (see
/// `ClusterTimings.assignMs`) can invoke the two directly.
///
/// [scope] narrows the sweep to a subset of point indices; out-of-scope points
/// can neither seed nor be absorbed, so one shared [index]/tree can serve
/// concurrent passes (e.g. drill-in) without a per-scope rebuild. `null`
/// sweeps the whole set.
///
/// Callers must ensure [index] and [rankOrder] were built from the same point
/// set.
ClusterRows nearPointClusterRows({
  required ClusterIndex index,
  required RankOrder rankOrder,
  required double radiusMetres,
  List<int>? scope,
}) {
  return span('cluster.pass', () {
    final selection = selectSites(
      index: index,
      rankOrder: rankOrder,
      radiusMetres: radiusMetres,
      scope: scope,
    );
    return assignToNearestSite(
      index: index,
      rankOrder: rankOrder,
      siteRows: selection.siteRows,
      radiusMetres: radiusMetres,
      // No cached, origin-independent sweep order to hand in here (that
      // lives on the worker session) -- built fresh from the index's own
      // projected coords instead.
      sweepOrder: _sweepOrderFromCoords(index.coords),
      scope: scope,
    ).rows;
  });
}

/// Clustering pass over a pre-built [index] and [rankOrder], materialized to
/// [MarkerCluster]s in one step — see [nearPointClusterRows] for the sweep and
/// [materializeClusters] for the rebuild.
///
/// Callers must ensure [points] is non-empty and consistent with [index].
List<MarkerCluster> nearPointCluster({
  required NearPointColumns points,
  required ClusterIndex index,
  required RankOrder rankOrder,
  required double radiusMetres,
  List<int>? scope,
}) {
  final rows = nearPointClusterRows(
    index: index,
    rankOrder: rankOrder,
    radiusMetres: radiusMetres,
    scope: scope,
  );
  return materializeClusters(points, rows, radiusMetres);
}

// ── Backward-compatible monolith ──────────────────────────────────────────────

/// The full clustering pass over the whole readable disc.
///
/// Points are projected into local metres about ([centerLat], [centerLng]),
/// indexed in a [KdTree], then walked in rank order: each still-unclaimed post
/// **seeds** a cluster and claims every unclaimed point within [radiusMetres]
/// of *itself* (no chained absorption). A contested point goes to the first
/// seed to reach it, which under highest-rank-first traversal is the
/// highest-ranked seed in range. A post that absorbs no neighbours becomes a
/// standalone marker (`count == 1`).
///
/// Pure and deterministic: the sort is a total order (id tiebreak), so identical
/// input yields identical clusters.
List<MarkerCluster> clusterPoints({
  required NearPointColumns points,
  required double centerLat,
  required double centerLng,
  required double radiusMetres,
  required ClusterSort sort,
}) {
  if (points.ids.isEmpty) return const [];
  final index = buildClusterIndex(points, centerLat, centerLng);
  final order = buildRankOrder(points, sort);
  return nearPointCluster(
    points: points,
    index: index,
    rankOrder: order,
    radiusMetres: radiusMetres,
  );
}
