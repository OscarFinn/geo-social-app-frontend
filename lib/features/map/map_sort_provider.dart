import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:geo_social/core/engines/clustering/near_point_clusterer.dart'
    show ClusterSort;

/// The map's cluster-ordering choice — presentation, not a filter predicate,
/// so it lives here rather than in `core/filter`; [ClustersNotifier] is its
/// only reader.
class MapSortNotifier extends Notifier<ClusterSort> {
  @override
  ClusterSort build() => ClusterSort.score;

  void setSort(ClusterSort sort) => state = sort;
}

final mapSortProvider = NotifierProvider<MapSortNotifier, ClusterSort>(
  MapSortNotifier.new,
  name: 'mapSort',
);
