import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../clustering/greedy_clusterer.dart';
import '../clustering/marker_cluster.dart';
import '../clustering/zoom_radius.dart';
import 'filter_provider.dart';
import 'points_provider.dart';

/// Cluster markers for the given zoom [bin], computed over the full readable
/// disc. Recomputes when the point set, sort, or bin changes; does **not**
/// recompute on camera pan (the bin key is unchanged by pan).
final clustersProvider = Provider.family<List<MarkerCluster>, int>(
  (ref, bin) {
    final pointsState = ref.watch(pointsProvider);
    final filter = ref.watch(filterProvider);

    final points = pointsState.points;
    final position = pointsState.lastFetchPosition;
    if (points.isEmpty || position == null) return const [];

    final sort = filter.sort == 'score' ? ClusterSort.score : ClusterSort.recency;
    final radius = absorptionRadiusForBin(bin, position.latitude);

    return clusterPoints(
      points: points,
      centerLat: position.latitude,
      centerLng: position.longitude,
      radiusMetres: radius,
      sort: sort,
    );
  },
  name: 'clusters',
);
