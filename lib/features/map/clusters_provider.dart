import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:geo_social/core/engines/clustering/greedy_clusterer.dart';
import 'package:geo_social/core/engines/clustering/marker_cluster.dart';
import 'package:geo_social/core/filter/filter_provider.dart';
import 'package:geo_social/features/map/map_fetch_provider.dart';
import './cluster_index_provider.dart';
import './rank_order_provider.dart';
import './shell_plan_provider.dart';

// ── Clusters (variable-radius depth greedy pass) ───────────────────────────────

/// Cluster markers over the full readable disc. Each point's absorption radius
/// grows with its camera-plane depth (via [shellPlanProvider]), so clusters are
/// tight near the camera and wide far away — one continuous field, no bands.
/// Recomputes when positions change, sort changes, or the pose changes.
/// Invariant to [MapState.lastFetchPosition], [MapState.isLoading], and filter
/// time-range fields — those never reach this provider.
final clustersProvider = Provider<List<MarkerCluster>>((ref) {
  final index = ref.watch(clusterIndexProvider);
  if (index == null) return const [];
  // The filter's string vocabulary is translated to ClusterSort here, the
  // one place that reads it — the provider graph stays closed over it.
  final sortName = ref.watch(filterProvider.select((f) => f.sort));
  final sort = sortName == 'score' ? ClusterSort.score : ClusterSort.recency;
  final rankOrder = ref.watch(rankOrderProvider(sort));
  if (rankOrder == null) return const [];
  final plan = ref.watch(shellPlanProvider);
  if (plan == null) return const [];
  final points = ref.watch(mapDataProvider.select((s) => s.near));

  return depthGreedyCluster(
    points: points,
    index: index,
    rankOrder: rankOrder,
    plan: plan,
    // Point's-radius keeps clusters depth-local; flip to seedRadius to compare.
    rule: ClaimRule.pointRadius,
  );
}, name: 'clusters');
