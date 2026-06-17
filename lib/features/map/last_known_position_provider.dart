import 'package:flutter_riverpod/flutter_riverpod.dart';

import './cluster_index_provider.dart';

/// Derives lat/lng from the cluster index projection centre — the same position
/// used to build the detail disc. Consumers use this as the API coordinate for
/// by-ids requests, which is correct: seeds are proven readable at this position.
final lastKnownPositionProvider = Provider<({double lat, double lng})?>(
  (ref) {
    final index = ref.watch(clusterIndexProvider);
    if (index == null) return null;
    return (lat: index.projection.centerLat, lng: index.projection.centerLng);
  },
  name: 'lastKnownPosition',
);
