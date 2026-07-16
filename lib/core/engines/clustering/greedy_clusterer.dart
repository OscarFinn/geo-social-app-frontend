import 'dart:math';
import 'dart:typed_data';

import 'package:geo_social/core/observability/instrumentation.dart';
import 'package:geo_social/core/models/near_point_columns.dart';
import 'package:geo_social/core/engines/clustering/cluster_rows.dart';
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
            final byEpoch = publishedAtSeconds[b].compareTo(publishedAtSeconds[a]);
            if (byEpoch != 0) return byEpoch;
          case ClusterSort.recency:
            final byEpoch = publishedAtSeconds[b].compareTo(publishedAtSeconds[a]);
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

/// Greedy pass over a pre-built [index] and [rankOrder], emitting row
/// indices rather than materialized [MarkerCluster]s — the split that lets
/// a clustering worker run the sweep without ever touching
/// [NearPointColumns] (and its non-isolate-crossable `List<String>` ids
/// beyond what [rankOrder] already captured).
///
/// [scope] narrows the sweep to a subset of point indices — out-of-scope
/// points can neither seed nor be absorbed, letting one shared [index]/tree
/// serve multiple concurrent passes (e.g. drill-in) without a per-scope
/// rebuild. `null` (the default) sweeps the whole set, unchanged from before
/// scoping existed.
///
/// Callers must ensure [index] and [rankOrder] were built from the same
/// point set.
ClusterRows greedyClusterRows({
  required ClusterIndex index,
  required RankOrder rankOrder,
  required double radiusMetres,
  List<int>? scope,
}) {
  return span('cluster.greedy', () {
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

    final seedRows = <int>[];
    final memberRows = <int>[];
    final memberOffsets = <int>[0];
    final spreads = <double>[];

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

      seedRows.add(seedIdx);
      memberRows.addAll(members);
      memberOffsets.add(memberRows.length);
      spreads.add(maxSq == 0 ? 0 : sqrt(maxSq));
    }

    return ClusterRows(
      seedRows: Int32List.fromList(seedRows),
      memberRows: Int32List.fromList(memberRows),
      memberOffsets: Int32List.fromList(memberOffsets),
      spreads: Float64List.fromList(spreads),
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
