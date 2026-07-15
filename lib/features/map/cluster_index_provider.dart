import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:geolocator/geolocator.dart';
import 'package:geo_social/core/models/near_point_columns.dart';

import 'package:geo_social/core/engines/clustering/greedy_clusterer.dart';
import 'map_fetch_provider.dart';

// Chain internal — app code outside this file must not watch clusterIndexProvider.

/// Builds the kd-tree from `mapDataProvider`'s near points, projected around
/// [MapState.sweepPosition] rather than `lastFetchPosition` — the latter only
/// commits once a sweep completes, which would leave clustering empty for
/// the whole first sweep of a session. `sweepPosition` is set the moment a
/// sweep starts, so an index is available from band 1.
class ClusterIndexNotifier extends Notifier<ClusterIndex?> {
  NearPointColumns? _builtFrom;
  Position? _builtFromOrigin;
  ClusterIndex? _cached;

  @override
  ClusterIndex? build() {
    final points = ref.watch(mapDataProvider.select((s) => s.near));
    if (points.ids.isEmpty) return null;
    // watch, not read: the origin must invalidate the cache when it moves
    // (e.g. a teleport), otherwise the kd-tree stays built around the stale
    // projection origin.
    final origin = ref.watch(mapDataProvider.select((s) => s.sweepPosition));
    if (origin == null) return null;
    if (_samePositions(points, _builtFrom) &&
        _sameOrigin(origin, _builtFromOrigin)) {
      return _cached;
    }
    _builtFrom = points;
    _builtFromOrigin = origin;
    return _cached = buildClusterIndex(
      points,
      origin.latitude,
      origin.longitude,
    );
  }

  static bool _sameOrigin(Position a, Position? b) =>
      b != null && a.latitude == b.latitude && a.longitude == b.longitude;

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
