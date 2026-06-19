import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:geo_social/core/engines/clustering/greedy_clusterer.dart';
import 'package:geo_social/core/models/post_point.dart';
import './detail_points_provider.dart';

// Chain internal — app code outside this file must not watch clusterIndexProvider.

class ClusterIndexNotifier extends Notifier<ClusterIndex?> {
  List<PostPoint>? _builtFrom;
  ClusterIndex? _cached;

  @override
  ClusterIndex? build() {
    final points = ref.watch(detailPointsProvider.select((s) => s.points));
    if (points.isEmpty) return null;
    final origin = ref.read(detailPointsProvider).lastFetchPosition;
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
