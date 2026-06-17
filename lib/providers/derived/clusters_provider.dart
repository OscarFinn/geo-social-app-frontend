import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:geo_social/core/engines/clustering/greedy_clusterer.dart';
import 'package:geo_social/core/engines/clustering/marker_cluster.dart';
import 'package:geo_social/core/engines/clustering/zoom_radius.dart';
import '../../models/post_point.dart';
import 'package:geo_social/core/filter/filter_provider.dart';
import '../sources/readable_points_provider.dart';

// ── Cluster index (projection + tree) ─────────────────────────────────────────
// Chain internal — app code outside this file must not watch clusterIndexProvider.

class ClusterIndexNotifier extends Notifier<ClusterIndex?> {
  List<PostPoint>? _builtFrom;
  ClusterIndex? _cached;

  @override
  ClusterIndex? build() {
    final points = ref.watch(readablePointsProvider.select((s) => s.points));
    if (points.isEmpty) return null;
    final origin = ref.read(readablePointsProvider).lastFetchPosition;
    if (origin == null) return null;
    if (_samePositions(points, _builtFrom)) return _cached;
    _builtFrom = points;
    return _cached = buildClusterIndex(points, origin.latitude, origin.longitude);
  }

  static bool _samePositions(List<PostPoint> a, List<PostPoint>? b) {
    if (b == null || a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      final pa = a[i], pb = b[i];
      if (!identical(pa, pb) &&
          (pa.id != pb.id || pa.lat != pb.lat || pa.lng != pb.lng)) {
        return false;
      }
    }
    return true;
  }
}

final clusterIndexProvider = NotifierProvider<ClusterIndexNotifier, ClusterIndex?>(
  ClusterIndexNotifier.new,
  name: 'clusterIndex',
);

// ── Rank order ─────────────────────────────────────────────────────────────────
// Chain internal — app code outside this file must not watch rankOrderProvider.

final rankOrderProvider = Provider.family<RankOrder?, ClusterSort>(
  (ref, sort) {
    final points = ref.watch(readablePointsProvider.select((s) => s.points));
    if (points.isEmpty) return null;
    return buildRankOrder(points, sort);
  },
  name: 'rankOrder',
);

// ── Last-known position (pure doubles, no native types) ───────────────────────
// Derives lat/lng from the cluster index projection centre — the same position
// used to build the readable disc. Consumers use this as the API coordinate for
// by-ids requests, which is correct: seeds are proven readable at this position.

final lastKnownPositionProvider = Provider<({double lat, double lng})?>(
  (ref) {
    final index = ref.watch(clusterIndexProvider);
    if (index == null) return null;
    return (lat: index.projection.centerLat, lng: index.projection.centerLng);
  },
  name: 'lastKnownPosition',
);

// ── Clusters (greedy pass only) ────────────────────────────────────────────────

/// Cluster markers for the given zoom [bin], computed over the full readable
/// disc. Recomputes when positions change, sort changes, or the bin changes.
/// Invariant to [ReadablePointsState.lastFetchPosition], [ReadablePointsState.isLoading], and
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
    final points = ref.watch(readablePointsProvider.select((s) => s.points));
    return greedyCluster(
      points: points,
      index: index,
      rankOrder: rankOrder,
      radiusMetres: absorptionRadiusForBin(bin, index.centerLat),
    );
  },
  name: 'clusters',
);
