import 'dart:math';
import 'dart:typed_data';

import 'package:geo_social/core/observability/instrumentation.dart';
import 'package:geo_social/core/models/near_point.dart';
import 'package:geo_social/core/models/near_point_columns.dart';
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

// ── Split functions ───────────────────────────────────────────────────────────

/// Builds a [ClusterIndex] from [points] projected about ([centerLat],
/// [centerLng]). Callers must ensure [points] is non-empty.
ClusterIndex buildClusterIndex(
  NearPointColumns points,
  double centerLat,
  double centerLng,
) {
  final proj = LocalProjection(centerLat, centerLng);
  final n = points.ids.length;
  final coords = span('cluster.project', () {
    final buf = Float64List(n * 2);
    for (var i = 0; i < n; i++) {
      final p = proj.project(points.lats[i], points.lngs[i]);
      buf[2 * i] = p.x;
      buf[2 * i + 1] = p.y;
    }
    return buf;
  });
  final tree = span('cluster.tree', () => KdTree(coords));
  return (projection: proj, coords: coords, tree: tree);
}

/// Builds rank traversal order for [points] under [sort].
/// Callers must ensure [points] is non-empty.
RankOrder buildRankOrder(NearPointColumns points, ClusterSort sort) {
  return span('cluster.sort', () {
    final n = points.ids.length;
    // Pre-extract sort keys into typed arrays to avoid per-comparison
    // DateTime method dispatch over the full list.
    final epochs = Int64List(n);
    final scores = Int32List(n);
    for (var i = 0; i < n; i++) {
      epochs[i] = points.publishedAtTimestamps[i];
      scores[i] = points.scores[i];
    }
    final o = List<int>.generate(n, (i) => i)
      ..sort((a, b) {
        switch (sort) {
          case ClusterSort.score:
            final byScore = scores[b] - scores[a];
            if (byScore != 0) return byScore;
            final byEpoch = epochs[b].compareTo(epochs[a]);
            if (byEpoch != 0) return byEpoch;
          case ClusterSort.recency:
            final byEpoch = epochs[b].compareTo(epochs[a]);
            if (byEpoch != 0) return byEpoch;
        }
        return points.ids[a].compareTo(points.ids[b]);
      });
    final r = List<int>.filled(n, 0);
    for (var pos = 0; pos < n; pos++) {
      r[o[pos]] = pos;
    }
    return (order: o, rank: r);
  });
}

/// Greedy pass over a pre-built [index] and [rankOrder].
///
/// [scope] narrows the sweep to a subset of point indices — out-of-scope
/// points can neither seed nor be absorbed, letting one shared [index]/tree
/// serve multiple concurrent passes (e.g. drill-in) without a per-scope
/// rebuild. `null` (the default) sweeps the whole set, unchanged from before
/// scoping existed.
///
/// Callers must ensure [points] is non-empty and consistent with [index].
List<MarkerCluster> greedyCluster({
  required NearPointColumns points,
  required ClusterIndex index,
  required RankOrder rankOrder,
  required double radiusMetres,
  List<int>? scope,
}) {
  return span('cluster.greedy', () {
    final n = points.ids.length;
    // Scoped: claimed starts all-true (nothing seeds/absorbs) then scope
    // indices are opened up — so claimed keeps meaning exactly "claimed
    // during this sweep" rather than doubling as an out-of-scope marker.
    final claimed = List<bool>.filled(n, scope != null);
    if (scope != null) {
      for (final i in scope) {
        claimed[i] = false;
      }
    }
    final clusters = <MarkerCluster>[];

    for (final seedIdx in rankOrder.order) {
      if (claimed[seedIdx]) continue;
      final sx = index.coords[2 * seedIdx];
      final sy = index.coords[2 * seedIdx + 1];

      final members = index.tree.within(sx, sy, radiusMetres, claimed);
      for (final idx in members) {
        claimed[idx] = true;
      }
      members.sort((a, b) => rankOrder.rank[a].compareTo(rankOrder.rank[b]));

      var maxSq = 0.0;
      for (final idx in members) {
        final dx = index.coords[2 * idx] - sx;
        final dy = index.coords[2 * idx + 1] - sy;
        final dSq = dx * dx + dy * dy;
        if (dSq > maxSq) maxSq = dSq;
      }

      clusters.add(
        MarkerCluster(
          seed: NearPoint.fromColumns(points, seedIdx),
          count: members.length,
          radiusMetres: radiusMetres,
          spread: maxSq == 0 ? 0 : sqrt(maxSq),
          memberIds: [for (final idx in members) points.ids[idx]],
        ),
      );
    }
    return clusters;
  });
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
