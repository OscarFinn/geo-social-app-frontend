import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../api/posts_api.dart' as posts_api;
import '../models/discovery_cluster.dart';
import 'filter_provider.dart';
import 'location_provider.dart';

class DiscoveryNotifier extends AsyncNotifier<List<DiscoveryCluster>> {
  @override
  Future<List<DiscoveryCluster>> build() async {
    final filter = ref.watch(filterProvider);
    final position = await ref.watch(locationProvider.future);
    return posts_api.getDiscovery(
      lat: position.latitude,
      lng: position.longitude,
      from: filter.from,
      months: filter.months,
    );
  }
}

final discoveryProvider =
    AsyncNotifierProvider<DiscoveryNotifier, List<DiscoveryCluster>>(
  DiscoveryNotifier.new,
);
