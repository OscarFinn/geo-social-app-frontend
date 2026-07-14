import 'dart:math';
import 'dart:typed_data';

import 'package:geo_social/core/observability/instrumentation.dart';
import 'package:geo_social/core/models/near_point.dart';
import 'package:geo_social/core/models/near_point_columns.dart';
import 'package:geo_social/core/engines/clustering/depth_shells.dart';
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
/// serve multiple concurrent passes (depth-shell bands, drill-in) without a
/// per-scope rebuild. `null` (the default) sweeps the whole set, unchanged
/// from before scoping existed.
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

/// Which point's radius decides whether a seed absorbs a neighbour under
/// [depthGreedyCluster].
enum ClaimRule {
  /// Absorb point P when it lies within P's *own* depth radius `R(Z_P)`. Keeps
  /// clusters depth-local — a distant seed's large radius can't reach a near
  /// point whose radius is tiny.
  pointRadius,

  /// Absorb every point within the *seed's* radius `R(Z_seed)`. Simpler, but a
  /// far seed's large radius can swallow nearer points.
  seedRadius,
}

/// Variable-radius greedy over the whole readable disc: every point's
/// absorption radius grows with its camera-plane depth (`R(Z) =
/// plan.radiusForDepth(Z)`), so clusters are tight near the camera and wide far
/// away — one continuous field, no bands, no seams. Points nearer than
/// `plan.cullDepth` (below the screen-bottom line / behind the camera) are
/// dropped. A flat (top-down or drill-in) pose gives every point the same
/// radius, reproducing a plain [greedyCluster] pass by identity.
///
/// [rule] selects whose radius governs a claim; [scope] narrows the sweep to a
/// subset (drill-in) exactly as [greedyCluster]'s does.
List<MarkerCluster> depthGreedyCluster({
  required NearPointColumns points,
  required ClusterIndex index,
  required RankOrder rankOrder,
  required DepthPlan plan,
  ClaimRule rule = ClaimRule.pointRadius,
  List<int>? scope,
}) {
  return span('cluster.depthGreedy', () {
    final n = points.ids.length;
    final radius = Float64List(n);
    final claimed = List<bool>.filled(n, scope != null);
    if (scope != null) {
      for (final i in scope) {
        claimed[i] = false;
      }
    }
    for (var i = 0; i < n; i++) {
      final z = plan.pose.depthOf(index.coords[2 * i], index.coords[2 * i + 1]);
      radius[i] = plan.radiusForDepth(z);
      // Cull below the screen-bottom line / behind the camera (degenerate z).
      if (z < plan.cullDepth) claimed[i] = true;
    }

    // Point-radius claims can reach a farther point whose own (larger) radius
    // extends back to the seed, so the query is inflated past the seed radius;
    // z ≤ z_seed + dist bounds that reach at rSeed / (1 − radiusPerDepth).
    final queryInflation = plan.radiusPerDepth < 1
        ? 1 / (1 - plan.radiusPerDepth)
        : 2.0;

    final clusters = <MarkerCluster>[];
    for (final seedIdx in rankOrder.order) {
      if (claimed[seedIdx]) continue;
      final sx = index.coords[2 * seedIdx];
      final sy = index.coords[2 * seedIdx + 1];
      final rSeed = radius[seedIdx];
      final queryR = rule == ClaimRule.seedRadius
          ? rSeed
          : rSeed * queryInflation;

      final candidates = index.tree.within(sx, sy, queryR, claimed);
      final members = <int>[];
      var maxSq = 0.0;
      for (final idx in candidates) {
        final dx = index.coords[2 * idx] - sx;
        final dy = index.coords[2 * idx + 1] - sy;
        final dSq = dx * dx + dy * dy;
        final claimR = rule == ClaimRule.seedRadius ? rSeed : radius[idx];
        if (dSq <= claimR * claimR) {
          members.add(idx);
          claimed[idx] = true;
          if (dSq > maxSq) maxSq = dSq;
        }
      }
      members.sort((a, b) => rankOrder.rank[a].compareTo(rankOrder.rank[b]));

      clusters.add(
        MarkerCluster(
          seed: NearPoint.fromColumns(points, seedIdx),
          count: members.length,
          radiusMetres: rSeed,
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
