import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:geo_social/core/engines/clustering/greedy_clusterer.dart';
import 'package:geo_social/core/engines/clustering/marker_cluster.dart';
import 'package:geo_social/core/engines/clustering/zoom_radius.dart';
import 'package:geo_social/core/filter/filter_provider.dart';
import 'package:geo_social/features/map/map_fetch_provider.dart';
import './cluster_bin_provider.dart';
import './cluster_index_provider.dart';
import './map_director_provider.dart';
import './rank_order_provider.dart';

// ── Clusters (flat fixed-radius greedy pass) ────────────────────────────────

/// Cluster markers over the full readable disc with a single fixed-radius
/// greedy pass. The radius comes from the cluster bin — [MapDirector
/// .clusterRenderBin] when a cluster panel has frozen it, otherwise the live
/// bin from `clusterBinProvider` — so one clustering path serves both browse
/// and drill-in. Clusters depend only on data, sort, and bin — never on
/// camera pitch/bearing/pan.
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
  final clusterRenderBin = ref.watch(
    mapDirectorProvider.select((d) => d.clusterRenderBin),
  );
  final int bin = clusterRenderBin ?? ref.watch(clusterBinProvider);
  final radius = absorptionRadiusForBin(bin);
  final points = ref.watch(mapDataProvider.select((s) => s.near));

  return greedyCluster(
    points: points,
    index: index,
    rankOrder: rankOrder,
    radiusMetres: radius,
  );
}, name: 'clusters');
