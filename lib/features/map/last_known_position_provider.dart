import 'package:flutter_riverpod/flutter_riverpod.dart';

import './map_fetch_provider.dart';

/// Derives lat/lng straight from `mapDataProvider`'s sweep position — the
/// same origin clustering projects around. Consumers use this as the API
/// coordinate for by-ids requests, which is correct: seeds are proven
/// readable at this position. Non-null iff there's a disc to speak of: near
/// points loaded and a sweep has set an origin.
final lastKnownPositionProvider = Provider<({double lat, double lng})?>(
  (ref) {
    final near = ref.watch(mapDataProvider.select((s) => s.near));
    final sweepPosition = ref.watch(
      mapDataProvider.select((s) => s.sweepPosition),
    );
    if (near.isEmpty || sweepPosition == null) return null;
    return (lat: sweepPosition.latitude, lng: sweepPosition.longitude);
  },
  name: 'lastKnownPosition',
);
