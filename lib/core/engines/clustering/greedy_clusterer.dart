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

// ── Hull shape gates ─────────────────────────────────────────────────────────

/// A hull vertex whose removal changes the ring's area by less than this
/// fraction of the whole hull's area isn't a real corner — how the corner
/// gate sees through epsilon bevels and chamfers that inflate the raw
/// vertex count of a shape that still reads as a triangle.
const double kMinHullCornerAreaFraction = 0.08;

/// Minimum hull width-to-diameter ratio a hull must clear to render as a
/// shape rather than a sliver; below this the cell falls back to no hull
/// (the circle marker) regardless of size.
const double kMinHullAspect = 0.35;

/// Hull diameter floor, as a fraction of the pass's `radiusMetres`, below
/// which a shape-sound hull is too small to read at its real size and is
/// inflated for display instead.
const double kMinHullExtentFraction = 0.3;

/// Ceiling on how far [kMinHullExtentFraction] may inflate a hull before the
/// shape reads as magnified point-noise and the cell falls back to no hull
/// instead.
const double kMaxHullInflation = 4.0;

/// Traversal order and reverse-lookup for rank-seeded greedy.
typedef RankOrder = ({
  List<int> order, // rank position → point index (highest-ranked first)
  List<int> rank, // point index → rank position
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

/// Builds rank traversal order from bare id/score/timestamp columns — the
/// typed-array entry point a clustering worker calls directly. Ids are
/// still required for the tiebreak: within an isolate group they're a
/// pointer-array send, not a string copy, so the comparator and id tiebreak
/// stay byte-identical to the whole-columns path. Callers must ensure all
/// three columns are the same length and non-empty.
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

/// Selects the greedy **site** set: walking [rankOrder] highest-ranked
/// first, each still-unclaimed in-scope point becomes a site and claims
/// every unclaimed in-scope point within [radiusMetres] of itself (no
/// chained absorption) — the sweep the single-pass clusterer used to pick
/// its seeds, kept as its own unit so the site set can be pinned
/// byte-identical to that behaviour. Discards the sweep's provisional
/// member grouping; only [assignToNearestSite] turns sites into cells.
///
/// Two properties fall out of this sweep and nothing else needs to build
/// them separately: sites end up pairwise more than [radiusMetres] apart (a
/// site claims everything within R, so no later point inside that disc can
/// itself become a site), and every in-scope point ends up within R of some
/// site (a point within R of no existing site would itself have become
/// one). Coverage is what makes nearest-site assignment always defined.
///
/// [scope] narrows the sweep to a subset of point indices — out-of-scope
/// points can neither seed nor be claimed — exactly as [greedyClusterRows]'s
/// own [scope] does. `null` (the default) sweeps the whole set.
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
    // Scoped: claimed starts all-true (nothing seeds/absorbs) then scope
    // indices are opened up — so claimed keeps meaning exactly "claimed
    // during this sweep" rather than doubling as an out-of-scope marker.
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

/// True when [hull] keeps at least four vertices under effective-area
/// simplification: repeatedly drop the vertex whose removal changes the
/// ring's area least — for a convex ring exactly the triangle (prev, v,
/// next); ties break to the lowest index for determinism — while that
/// change stays below [areaThreshold], stopping the moment the smallest
/// change clears the threshold (true) or the ring would drop below four
/// (false). Self-limiting cost: an honest quad or pentagon stops after one
/// or two scans; O(h²) worst case on tiny h.
bool _hasFourSignificantCorners(
  List<Point<double>> hull,
  double areaThreshold,
) {
  final ring = [...hull];
  while (true) {
    var minIdx = 0;
    var minArea = double.infinity;
    for (var i = 0; i < ring.length; i++) {
      final prev = ring[(i + ring.length - 1) % ring.length];
      final v = ring[i];
      final next = ring[(i + 1) % ring.length];
      final area =
          ((v.x - prev.x) * (next.y - prev.y) -
                  (v.y - prev.y) * (next.x - prev.x))
              .abs() /
          2;
      if (area < minArea) {
        minArea = area;
        minIdx = i;
      }
    }
    if (minArea >= areaThreshold) return true;
    if (ring.length == 4) return false;
    ring.removeAt(minIdx);
  }
}

/// Evaluates the three hull shape gates against [hull]'s vertices, in
/// order, and returns the display scale a sound hull should be emitted at
/// (`1.0` unless it's sound but too small, in which case it's inflated), or
/// `null` when [hull] fails a gate and the cell must fall back to no hull:
///
/// 1. Corner gate: fewer than 4 *significant* vertices can't bound a shape
///    distinct from a triangle read as a shard. Raw count below 4 fails
///    immediately; otherwise [_hasFourSignificantCorners] decides, since
///    `convexHull` only drops exactly-collinear points — a vertex epsilon
///    off an edge, or a corner chamfered into two near-coincident
///    vertices, passes the raw count but still draws as a triangle. The
///    threshold base is the **original** hull area, fixed across drops,
///    and the count is all the simplification is for: the emitted hull
///    stays the full vertex set (insignificant vertices don't change how
///    the shape reads), and the gates below measure the full hull too.
/// 2. Aspect: `width / diameter < minHullAspect` reads as a sliver, where
///    diameter is the farthest vertex pair (brute force — hull vertex
///    counts are small enough that rotating calipers isn't warranted) and
///    width is the spread of every vertex's signed perpendicular offset
///    from the diameter line.
/// 3. Extent floor: a hull shorter than `minHullExtentFraction *
///    radiusMetres` is inflated up to that floor rather than shown
///    unreadably small, capped at [maxHullInflation] past which the shape
///    is magnified point-noise rather than signal.
double? _hullGateScale(
  List<Point<double>> hull, {
  required double radiusMetres,
  required double minHullCornerAreaFraction,
  required double minHullAspect,
  required double minHullExtentFraction,
  required double maxHullInflation,
}) {
  if (hull.length < 4) return null;

  // Shoelace; convexHull's CCW contract makes the sum non-negative.
  var doubleArea = 0.0;
  for (var i = 0; i < hull.length; i++) {
    final p0 = hull[i];
    final p1 = hull[(i + 1) % hull.length];
    doubleArea += p0.x * p1.y - p1.x * p0.y;
  }
  final areaThreshold = minHullCornerAreaFraction * doubleArea / 2;
  if (!_hasFourSignificantCorners(hull, areaThreshold)) return null;

  var maxDSq = 0.0;
  var ai = 0, bi = 1;
  for (var i = 0; i < hull.length; i++) {
    for (var j = i + 1; j < hull.length; j++) {
      final dx = hull[i].x - hull[j].x;
      final dy = hull[i].y - hull[j].y;
      final dSq = dx * dx + dy * dy;
      if (dSq > maxDSq) {
        maxDSq = dSq;
        ai = i;
        bi = j;
      }
    }
  }
  final diameter = sqrt(maxDSq);

  final a = hull[ai];
  final b = hull[bi];
  final ux = (b.x - a.x) / diameter;
  final uy = (b.y - a.y) / diameter;
  var minOffset = double.infinity;
  var maxOffset = -double.infinity;
  for (final v in hull) {
    // Signed perpendicular offset from the a→b line: (v - a) rotated onto
    // the line's normal.
    final offset = (v.x - a.x) * -uy + (v.y - a.y) * ux;
    if (offset < minOffset) minOffset = offset;
    if (offset > maxOffset) maxOffset = offset;
  }
  if ((maxOffset - minOffset) / diameter < minHullAspect) return null;

  final floor = minHullExtentFraction * radiusMetres;
  if (diameter >= floor) return 1.0;
  final scale = floor / diameter;
  return scale <= maxHullInflation ? scale : null;
}

/// Assigns every in-scope point to its nearest [siteRows] site and emits
/// the resulting cells — the second of [greedyClusterRows]'s two sweeps.
///
/// Builds a compact kd-tree over just the site coordinates, then for each
/// in-scope point runs a single allocation-free [KdTree.nearest] query
/// against it, tie-broken by the site's own rank position ([RankOrder.rank]
/// is already a total order, so no separate id tiebreak is needed).
/// [selectSites]'s coverage guarantee means every in-scope point has at
/// least one site within [radiusMetres]; a query returning `-1` indicates
/// [siteRows] and [scope] weren't built from the same sweep as this call.
///
/// Groups points by assigned site, emitting cells in site-discovery (rank)
/// order. Within a cell, the emitted seed is the **leader** — the member
/// with the lowest rank, which can be a different point from the site
/// itself when a higher-ranked point elsewhere lands in this cell by
/// proximity — and [ClusterRows.spreads] measures leader-to-farthest-member
/// distance (not site-to-member).
///
/// Also computes each cell's convex hull and marker-label centroid. A cell
/// with ≥ 3 non-collinear members gets its hull's true area centroid
/// ([polygonCentroid]) regardless of whether the hull passes
/// [_hullGateScale] below — the label sits where the mass is even when the
/// shape itself isn't drawn. A degenerate cell (too few members, or fully
/// collinear) has no polygon to centre on, so the centroid falls back to
/// the plain mean of member points instead. A hull that fails a shape gate
/// emits an empty [ClusterRows.hullOffsets] slice — the same
/// degenerate/fallback signal a too-few-members cell already produces, so
/// callers need no separate flag to tell the two apart.
///
/// [scope] must be the same scope [siteRows] was selected under.
/// [minHullCornerAreaFraction], [minHullAspect], [minHullExtentFraction],
/// and [maxHullInflation] gate and scale each cell's hull — see
/// [_hullGateScale].
ClusterRows assignToNearestSite({
  required ClusterIndex index,
  required RankOrder rankOrder,
  required Int32List siteRows,
  required double radiusMetres,
  List<int>? scope,
  double minHullCornerAreaFraction = kMinHullCornerAreaFraction,
  double minHullAspect = kMinHullAspect,
  double minHullExtentFraction = kMinHullExtentFraction,
  double maxHullInflation = kMaxHullInflation,
}) {
  return span('cluster.assign', () {
    final s = siteRows.length;
    final siteCoords = Float64List(s * 2);
    for (var i = 0; i < s; i++) {
      siteCoords[2 * i] = index.coords[2 * siteRows[i]];
      siteCoords[2 * i + 1] = index.coords[2 * siteRows[i] + 1];
    }
    final siteTree = KdTree(siteCoords);
    // Slot-indexed (not point-index-indexed) so it lines up with what
    // `nearest` returns — a site tree index, i.e. a position in `siteRows`.
    final siteRank = Int32List(s);
    for (var i = 0; i < s; i++) {
      siteRank[i] = rankOrder.rank[siteRows[i]];
    }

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

    final seedRows = <int>[];
    final memberRows = <int>[];
    final memberOffsets = <int>[0];
    final spreads = <double>[];
    final hullLats = <double>[];
    final hullLngs = <double>[];
    final hullOffsets = <int>[0];
    final hullScales = <double>[];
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

      final hull = convexHull(memberPts);
      Point<double> centroidProj;
      if (hull.length >= 3) {
        // The area centroid is well-defined off the hull alone whether or
        // not the hull itself clears the shape gates below — the label
        // stays put at the mass's centre even when the shape falls back to
        // a circle.
        centroidProj = polygonCentroid(hull);
        final scale = _hullGateScale(
          hull,
          radiusMetres: radiusMetres,
          minHullCornerAreaFraction: minHullCornerAreaFraction,
          minHullAspect: minHullAspect,
          minHullExtentFraction: minHullExtentFraction,
          maxHullInflation: maxHullInflation,
        );
        if (scale != null) {
          for (final v in hull) {
            final ll = index.projection.unproject(v.x, v.y);
            hullLats.add(ll.lat);
            hullLngs.add(ll.lng);
          }
          hullScales.add(scale);
        } else {
          hullScales.add(1.0);
        }
      } else {
        // Too few members, or fully collinear — no polygon area to take a
        // centroid of. Fall back to the plain mean of every member point
        // (not just the hull's, which for a collinear run is only the two
        // extreme endpoints).
        var sumX = 0.0, sumY = 0.0;
        for (final p in memberPts) {
          sumX += p.x;
          sumY += p.y;
        }
        centroidProj = Point<double>(
          sumX / memberPts.length,
          sumY / memberPts.length,
        );
        hullScales.add(1.0);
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
    }

    return ClusterRows(
      seedRows: Int32List.fromList(seedRows),
      memberRows: Int32List.fromList(memberRows),
      memberOffsets: Int32List.fromList(memberOffsets),
      spreads: Float64List.fromList(spreads),
      hullLats: Float64List.fromList(hullLats),
      hullLngs: Float64List.fromList(hullLngs),
      hullOffsets: Int32List.fromList(hullOffsets),
      hullScales: Float64List.fromList(hullScales),
      centroidLats: Float64List.fromList(centroidLats),
      centroidLngs: Float64List.fromList(centroidLngs),
    );
  });
}

/// Rank-seeded greedy site selection ([selectSites]) followed by
/// nearest-site assignment ([assignToNearestSite]) — the full two-sweep
/// pass, emitting row indices rather than materialized [MarkerCluster]s.
/// The split lets a clustering worker time the two sweeps separately (see
/// `ClusterTimings.assignMs`) while this combined entry point still runs
/// the whole pass without ever touching [NearPointColumns] (and its
/// non-isolate-crossable `List<String>` ids beyond what [rankOrder] already
/// captured).
///
/// [scope] narrows the sweep to a subset of point indices — out-of-scope
/// points can neither seed nor be absorbed, letting one shared [index]/tree
/// serve multiple concurrent passes (e.g. drill-in) without a per-scope
/// rebuild. `null` (the default) sweeps the whole set, unchanged from before
/// scoping existed.
///
/// Callers must ensure [index] and [rankOrder] were built from the same
/// point set. [minHullCornerAreaFraction], [minHullAspect],
/// [minHullExtentFraction], and [maxHullInflation] pass straight through to
/// [assignToNearestSite] — see its doc for what they gate.
ClusterRows greedyClusterRows({
  required ClusterIndex index,
  required RankOrder rankOrder,
  required double radiusMetres,
  List<int>? scope,
  double minHullCornerAreaFraction = kMinHullCornerAreaFraction,
  double minHullAspect = kMinHullAspect,
  double minHullExtentFraction = kMinHullExtentFraction,
  double maxHullInflation = kMaxHullInflation,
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
      minHullCornerAreaFraction: minHullCornerAreaFraction,
      minHullAspect: minHullAspect,
      minHullExtentFraction: minHullExtentFraction,
      maxHullInflation: maxHullInflation,
    );
  });
}

/// Greedy pass over a pre-built [index] and [rankOrder], materialized to
/// [MarkerCluster]s in one step — see [greedyClusterRows] for the sweep
/// itself and [materializeClusters] for the rebuild. Kept as the direct
/// entry point so every existing caller/test needs no split-awareness.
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
/// of *itself* (no chained absorption). A contested point is claimed by the
/// first seed to reach it — which, because we walk highest-rank-first, is the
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
