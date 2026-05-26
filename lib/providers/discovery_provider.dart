import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../api/posts_api.dart' as posts_api;
import '../models/discovery_cluster.dart';

typedef DiscoveryKey = ({double lat, double lng});

class DiscoveryNotifier extends AsyncNotifier<List<DiscoveryCluster>> {
  DiscoveryNotifier(this._key);
  final DiscoveryKey _key;

  @override
  Future<List<DiscoveryCluster>> build() =>
      posts_api.getDiscovery(lat: _key.lat, lng: _key.lng);
}

final discoveryProvider = AsyncNotifierProvider.family<DiscoveryNotifier,
    List<DiscoveryCluster>, DiscoveryKey>(
  (key) => DiscoveryNotifier(key),
);
