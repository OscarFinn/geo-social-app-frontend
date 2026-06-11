import 'dart:math';

import '../instrumentation.dart';
import '../models/post_point.dart';
import 'kd_tree.dart';
import 'marker_cluster.dart';
import 'projection.dart';

/// Ordering used to rank posts for seeding.
enum ClusterSort {
  /// Score (up−down) desc, tiebreak most-recent `published_at`.
  score,

  /// `published_at` desc — the "new" feed sort.
  recency,
}

// ── Split types ───────────────────────────────────────────────────────────────

/// Projection + coordinate index + kd-tree built from a point set.
/// Rebuilt only when point POSITIONS change; score/visibility updates reuse the
/// same instance (fingerprint guard in [ClusterIndexNotifier]).
/// coords will become Float64List in Pass 5 when KdTree gets the matching update.
typedef ClusterIndex = ({
  LocalProjection projection,
  List<Point<double>> coords,
  KdTree tree,
});

extension ClusterIndexGeometry on ClusterIndex {
  double get centerLat => projection.centerLat;
}

/// Traversal order and reverse-lookup for rank-seeded greedy.
typedef RankOrder = ({
  List<int> order, // rank position → point index (highest-ranked first)
  List<int> rank,  // point index → rank position
});

// ── Split functions ───────────────────────────────────────────────────────────

/// Builds a [ClusterIndex] from [points] projected about ([centerLat],
/// [centerLng]). Callers must ensure [points] is non-empty.
ClusterIndex buildClusterIndex(
  List<PostPoint> points,
  double centerLat,
  double centerLng,
) {
  final proj = LocalProjection(centerLat, centerLng);
  final coords = span('cluster.project', () => List<Point<double>>.generate(
    points.length,
    (i) => proj.project(points[i].lat, points[i].lng),
  ));
  final tree = span('cluster.tree', () => KdTree(coords));
  return (projection: proj, coords: coords, tree: tree);
}

/// Builds rank traversal order for [points] under [sort].
/// Callers must ensure [points] is non-empty.
RankOrder buildRankOrder(List<PostPoint> points, ClusterSort sort) {
  return span('cluster.sort', () {
    final n = points.length;
    final o = List<int>.generate(n, (i) => i)
      ..sort((a, b) => _compare(points[a], points[b], sort));
    final r = List<int>.filled(n, 0);
    for (var pos = 0; pos < n; pos++) {
      r[o[pos]] = pos;
    }
    return (order: o, rank: r);
  });
}

/// Greedy pass over a pre-built [index] and [rankOrder].
/// Callers must ensure [points] is non-empty and consistent with [index].
List<MarkerCluster> greedyCluster({
  required List<PostPoint> points,
  required ClusterIndex index,
  required RankOrder rankOrder,
  required double radiusMetres,
}) {
  return span('cluster.greedy', () {
    final n = points.length;
    final claimed = List<bool>.filled(n, false);
    final clusters = <MarkerCluster>[];

    for (final seedIdx in rankOrder.order) {
      if (claimed[seedIdx]) continue;
      final sx = index.coords[seedIdx].x;
      final sy = index.coords[seedIdx].y;

      final members = <int>[];
      for (final idx in index.tree.within(sx, sy, radiusMetres)) {
        if (!claimed[idx]) {
          claimed[idx] = true;
          members.add(idx);
        }
      }
      members.sort((a, b) => rankOrder.rank[a].compareTo(rankOrder.rank[b]));

      var spread = 0.0;
      for (final idx in members) {
        final dx = index.coords[idx].x - sx;
        final dy = index.coords[idx].y - sy;
        final d = sqrt(dx * dx + dy * dy);
        if (d > spread) spread = d;
      }

      clusters.add(MarkerCluster(
        seed: points[seedIdx],
        count: members.length,
        spread: spread,
        memberIds: [for (final idx in members) points[idx].id],
      ));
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
  required List<PostPoint> points,
  required double centerLat,
  required double centerLng,
  required double radiusMetres,
  required ClusterSort sort,
}) {
  if (points.isEmpty) return const [];
  final index = buildClusterIndex(points, centerLat, centerLng);
  final order = buildRankOrder(points, sort);
  return greedyCluster(points: points, index: index, rankOrder: order, radiusMetres: radiusMetres);
}

int _compare(PostPoint a, PostPoint b, ClusterSort sort) {
  switch (sort) {
    case ClusterSort.score:
      final byScore = b.score.compareTo(a.score);
      if (byScore != 0) return byScore;
      final byRecency = b.publishedAt.compareTo(a.publishedAt);
      if (byRecency != 0) return byRecency;
      return a.id.compareTo(b.id);
    case ClusterSort.recency:
      final byRecency = b.publishedAt.compareTo(a.publishedAt);
      if (byRecency != 0) return byRecency;
      return a.id.compareTo(b.id);
  }
}
