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
  final n = points.length;
  if (n == 0) return const [];

  final proj = LocalProjection(centerLat, centerLng);
  final coords = span('cluster.project', () => List<Point<double>>.generate(
    n,
    (i) => proj.project(points[i].lat, points[i].lng),
  ));

  // Rank order, highest-ranked first.
  final (:order, :rank) = span('cluster.sort', () {
    final o = List<int>.generate(n, (i) => i)
      ..sort((a, b) => _compare(points[a], points[b], sort));
    // rank[i] = position of point i in the order, for sorting member ids.
    final r = List<int>.filled(n, 0);
    for (var pos = 0; pos < n; pos++) {
      r[o[pos]] = pos;
    }
    return (order: o, rank: r);
  });

  final tree = span('cluster.tree', () => KdTree(coords));

  return span('cluster.greedy', () {
    final claimed = List<bool>.filled(n, false);
    final clusters = <MarkerCluster>[];

    for (final seedIdx in order) {
      if (claimed[seedIdx]) continue;
      final sx = coords[seedIdx].x;
      final sy = coords[seedIdx].y;

      // Still-unclaimed points within R of the seed (includes the seed itself).
      final members = <int>[];
      for (final idx in tree.within(sx, sy, radiusMetres)) {
        if (!claimed[idx]) {
          claimed[idx] = true;
          members.add(idx);
        }
      }
      // Highest-ranked member (the seed) first.
      members.sort((a, b) => rank[a].compareTo(rank[b]));

      var spread = 0.0;
      for (final idx in members) {
        final dx = coords[idx].x - sx;
        final dy = coords[idx].y - sy;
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
