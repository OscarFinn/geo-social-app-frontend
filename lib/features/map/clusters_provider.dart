import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:geo_social/core/engines/clustering/greedy_clusterer.dart';
import 'package:geo_social/core/engines/clustering/marker_cluster.dart';
import 'package:geo_social/core/engines/clustering/zoom_radius.dart';
import 'package:geo_social/core/filter/filter_provider.dart';
import './cluster_index_provider.dart';
import './rank_order_provider.dart';
import './detail_points_provider.dart';

// ── Clusters (greedy pass only) ────────────────────────────────────────────────

/// Cluster markers for the given zoom [bin], computed over the full readable
/// disc. Recomputes when positions change, sort changes, or the bin changes.
/// Invariant to [DetailPointsState.lastFetchPosition], [DetailPointsState.isLoading], and
/// filter time-range fields — those never reach this provider.
final clustersProvider = Provider.family<List<MarkerCluster>, int>(
  (ref, bin) {
    final index = ref.watch(clusterIndexProvider);
    if (index == null) return const [];
    // The filter's string vocabulary is translated to ClusterSort here, the
    // one place that reads it — the family key space stays closed.
    final sortName = ref.watch(filterProvider.select((f) => f.sort));
    final sort = sortName == 'score' ? ClusterSort.score : ClusterSort.recency;
    final rankOrder = ref.watch(rankOrderProvider(sort));
    if (rankOrder == null) return const [];
    final points = ref.watch(detailPointsProvider.select((s) => s.points));
    return greedyCluster(
      points: points,
      index: index,
      rankOrder: rankOrder,
      radiusMetres: absorptionRadiusForBin(bin, index.centerLat),
    );
  },
  name: 'clusters',
);
