import 'dart:math';
import 'dart:typed_data';

import 'package:geo_social/core/observability/instrumentation.dart';
import 'package:geo_social/core/models/near_point_columns.dart';
import 'package:geo_social/core/engines/clustering/cluster_rows.dart';
import 'package:geo_social/core/engines/clustering/convex_hull.dart';
import 'package:geo_social/core/engines/clustering/kd_tree.dart';
import 'package:geo_social/core/engines/clustering/marker_cluster.dart';
import 'package:geo_social/core/engines/clustering/projection.dart';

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

/// Traversal order and reverse-lookup for rank-seeded greedy.
typedef RankOrder = ({
  List<int> order, // rank position → point index (highest-ranked first)
  List<int> rank, // point index → rank position
});

/// Where one [assignToNearestSite] call's time went, section by section,
/// plus how many points it walked and cells it emitted.
typedef AssignBreakdown = ({
  double siteTreeBuildMs,
  double nearestQueriesMs,
  double bucketRankSortMs,
  double spreadCentroidMs,
  double hullBuildMs,
  double outputPackMs,
  int pointsInScope,
  int sitesOut,
});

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

/// Selects the greedy **site** set: walking [rankOrder] highest-ranked first,
/// each still-unclaimed in-scope point becomes a site and claims every
/// unclaimed in-scope point within [radiusMetres] of itself (no chained
/// absorption). The sweep's provisional member grouping is discarded; only
/// [assignToNearestSite] turns sites into cells.
///
/// Two properties fall out of the sweep. Sites are pairwise more than
/// [radiusMetres] apart, since a site claims everything within R and no later
/// point inside that disc can seed. And every in-scope point lies within R of
/// some site, since a point within R of none would have seeded itself — the
/// coverage that makes nearest-site assignment always defined.
///
/// [scope] narrows the sweep to a subset of point indices; out-of-scope points
/// can neither seed nor be claimed. `null` sweeps the whole set.
///
/// Callers must ensure [index] and [rankOrder] were built from the same
/// point set.
Int32List selectSites({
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
    for (final seedIdx in rankOrder.order) {
      if (claimed[seedIdx]) continue;
      final sx = index.coords[2 * seedIdx];
      final sy = index.coords[2 * seedIdx + 1];

      final members = index.tree.within(sx, sy, radiusMetres, claimed);
      for (final idx in members) {
        claimed[idx] = true;
      }
      siteRows.add(seedIdx);
    }
    return Int32List.fromList(siteRows);
  });
}

/// Assigns every in-scope point to its nearest [siteRows] site and emits the
/// resulting cells: the second of [greedyClusterRows]'s two sweeps.
///
/// Builds a compact kd-tree over just the site coordinates, then runs one
/// allocation-free [KdTree.nearest] query per in-scope point against it,
/// tie-broken by the site's rank position ([RankOrder.rank] is a total order).
/// [selectSites] guarantees a site within [radiusMetres] of every in-scope
/// point, so a query returning `-1` means [siteRows] and [scope] came from a
/// different sweep than this call.
///
/// Groups points by assigned site, emitting cells in site-discovery (rank)
/// order. A cell's emitted seed is its **leader**, the lowest-ranked member,
/// which is not always the site itself; [ClusterRows.spreads] measures
/// leader-to-farthest-member distance.
///
/// Also computes each cell's convex hull and marker-label centroid. The hull
/// is always [convexHull]'s raw output — 1 point for a single member, 2 for
/// two (or for any collinear run), ≥3 otherwise — with no shape gate deciding
/// whether to keep it: what a cell's hull *looks like* is a render-side
/// decision now (`hulls_binding.dart`), not this pass's. The centroid is the
/// hull's area centroid ([polygonCentroid]) whenever it has ≥ 3 vertices, so
/// the label sits at the mass; otherwise the plain mean of member points
/// (too few members, or fully collinear, to bound an area).
///
/// [scope] must be the same scope [siteRows] was selected under.
///
/// Also returns an [AssignBreakdown] of where the call's time went — cheap
/// enough to always compute.
({ClusterRows rows, AssignBreakdown timings}) assignToNearestSite({
  required ClusterIndex index,
  required RankOrder rankOrder,
  required Int32List siteRows,
  required double radiusMetres,
  List<int>? scope,
}) {
  return span('cluster.assign', () {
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
    siteTreeBuildWatch.stop();

    final nearestQueriesWatch = Stopwatch()..start();
    final buckets = List.generate(s, (_) => <int>[]);
    final n = index.coords.length ~/ 2;
    final points = scope ?? List<int>.generate(n, (i) => i);
    for (final p in points) {
      final px = index.coords[2 * p];
      final py = index.coords[2 * p + 1];
      final slot = siteTree.nearest(px, py, radiusMetres, tieBreak: siteRank);
      assert(
        slot != -1,
        'point $p has no site within radiusMetres — siteRows/scope must '
        'come from selectSites over the same sweep',
      );
      buckets[slot].add(p);
    }
    nearestQueriesWatch.stop();

    // Each cell interleaves all four sections, so per-section stopwatches
    // accumulate across the loop.
    final bucketRankSortWatch = Stopwatch();
    final spreadCentroidWatch = Stopwatch();
    final hullBuildWatch = Stopwatch();
    final outputPackWatch = Stopwatch();

    final seedRows = <int>[];
    final memberRows = <int>[];
    final memberOffsets = <int>[0];
    final spreads = <double>[];
    final hullLats = <double>[];
    final hullLngs = <double>[];
    final hullOffsets = <int>[0];
    final centroidLats = <double>[];
    final centroidLngs = <double>[];

    for (var slot = 0; slot < s; slot++) {
      bucketRankSortWatch.start();
      final members = buckets[slot]
        ..sort((a, b) => rankOrder.rank[a].compareTo(rankOrder.rank[b]));
      final leader = members.first;
      final lx = index.coords[2 * leader];
      final ly = index.coords[2 * leader + 1];
      bucketRankSortWatch.stop();

      spreadCentroidWatch.start();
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
      spreadCentroidWatch.stop();

      hullBuildWatch.start();
      final hull = convexHull(memberPts);
      hullBuildWatch.stop();

      spreadCentroidWatch.start();
      Point<double> centroidProj;
      if (hull.length >= 3) {
        centroidProj = polygonCentroid(hull);
      } else {
        // Too few members, or fully collinear: no polygon area to take a
        // centroid of. The mean covers every member point, not just the
        // hull's own (possibly 1 or 2) vertices.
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
      spreadCentroidWatch.stop();

      outputPackWatch.start();
      // Emitted exactly as convexHull returns it — 1/2/≥3 vertices — with no
      // shape decision here; the render end classifies what a hull draws as.
      for (final v in hull) {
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

      seedRows.add(leader);
      memberRows.addAll(members);
      memberOffsets.add(memberRows.length);
      spreads.add(maxSq == 0 ? 0 : sqrt(maxSq));
      outputPackWatch.stop();
    }

    outputPackWatch.start();
    final rows = ClusterRows(
      seedRows: Int32List.fromList(seedRows),
      memberRows: Int32List.fromList(memberRows),
      memberOffsets: Int32List.fromList(memberOffsets),
      spreads: Float64List.fromList(spreads),
      hullLats: Float64List.fromList(hullLats),
      hullLngs: Float64List.fromList(hullLngs),
      hullOffsets: Int32List.fromList(hullOffsets),
      centroidLats: Float64List.fromList(centroidLats),
      centroidLngs: Float64List.fromList(centroidLngs),
    );
    outputPackWatch.stop();

    return (
      rows: rows,
      timings: (
        siteTreeBuildMs: siteTreeBuildWatch.elapsedMicroseconds / 1000,
        nearestQueriesMs: nearestQueriesWatch.elapsedMicroseconds / 1000,
        bucketRankSortMs: bucketRankSortWatch.elapsedMicroseconds / 1000,
        spreadCentroidMs: spreadCentroidWatch.elapsedMicroseconds / 1000,
        hullBuildMs: hullBuildWatch.elapsedMicroseconds / 1000,
        outputPackMs: outputPackWatch.elapsedMicroseconds / 1000,
        pointsInScope: points.length,
        sitesOut: s,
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
ClusterRows greedyClusterRows({
  required ClusterIndex index,
  required RankOrder rankOrder,
  required double radiusMetres,
  List<int>? scope,
}) {
  return span('cluster.greedy', () {
    final siteRows = selectSites(
      index: index,
      rankOrder: rankOrder,
      radiusMetres: radiusMetres,
      scope: scope,
    );
    return assignToNearestSite(
      index: index,
      rankOrder: rankOrder,
      siteRows: siteRows,
      radiusMetres: radiusMetres,
      scope: scope,
    ).rows;
  });
}

/// Greedy pass over a pre-built [index] and [rankOrder], materialized to
/// [MarkerCluster]s in one step — see [greedyClusterRows] for the sweep and
/// [materializeClusters] for the rebuild.
///
/// Callers must ensure [points] is non-empty and consistent with [index].
List<MarkerCluster> greedyCluster({
  required NearPointColumns points,
  required ClusterIndex index,
  required RankOrder rankOrder,
  required double radiusMetres,
  List<int>? scope,
}) {
  final rows = greedyClusterRows(
    index: index,
    rankOrder: rankOrder,
    radiusMetres: radiusMetres,
    scope: scope,
  );
  return materializeClusters(points, rows, radiusMetres);
}

// ── Backward-compatible monolith ──────────────────────────────────────────────

/// Rank-seeded greedy clustering over the whole readable disc.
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
  return greedyCluster(
    points: points,
    index: index,
    rankOrder: order,
    radiusMetres: radiusMetres,
  );
}
