import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../api/posts_api.dart' as posts_api;
import '../models/discovery_cluster.dart';
import '../models/filter_state.dart';

typedef DiscoveryKey = ({double lat, double lng, FilterState filter});

class DiscoveryNotifier extends AsyncNotifier<List<DiscoveryCluster>> {
  DiscoveryNotifier(this._key);
  final DiscoveryKey _key;

  @override
  Future<List<DiscoveryCluster>> build() => posts_api.getDiscovery(
        lat: _key.lat,
        lng: _key.lng,
        from: _key.filter.from,
        months: _key.filter.months,
      );
}

final discoveryProvider = AsyncNotifierProvider.family<DiscoveryNotifier,
    List<DiscoveryCluster>, DiscoveryKey>(
  (key) => DiscoveryNotifier(key),
);
