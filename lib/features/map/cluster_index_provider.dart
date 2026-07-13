import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:geo_social/core/models/near_point_columns.dart';

import 'package:geo_social/core/engines/clustering/greedy_clusterer.dart';
import 'map_fetch_provider.dart';

// Chain internal — app code outside this file must not watch clusterIndexProvider.

class ClusterIndexNotifier extends Notifier<ClusterIndex?> {
  NearPointColumns? _builtFrom;
  ClusterIndex? _cached;

  @override
  ClusterIndex? build() {
    final points = ref.watch(mapDataProvider.select((s) => s.near));
    if (points.ids.isEmpty) return null;
    final origin = ref.read(mapDataProvider).lastFetchPosition;
    if (origin == null) return null;
    if (_samePositions(points, _builtFrom)) return _cached;
    _builtFrom = points;
    return _cached = buildClusterIndex(
      points,
      origin.latitude,
      origin.longitude,
    );
  }

  static bool _samePositions(NearPointColumns a, NearPointColumns? b) {
    if (b == null) return false;
    // A score refresh reuses the same coordinate arrays, so this identity
    // check is the common-case fast path — no per-row comparison needed.
    if (identical(a.ids, b.ids) &&
        identical(a.lats, b.lats) &&
        identical(a.lngs, b.lngs)) {
      return true;
    }
    if (a.ids.length != b.ids.length) return false;
    for (var i = 0; i < a.ids.length; i++) {
      if (a.ids[i] != b.ids[i] ||
          a.lats[i] != b.lats[i] ||
          a.lngs[i] != b.lngs[i]) {
        return false;
      }
    }
    return true;
  }
}

final clusterIndexProvider =
    NotifierProvider<ClusterIndexNotifier, ClusterIndex?>(
      ClusterIndexNotifier.new,
      name: 'clusterIndex',
    );
