import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:geo_social/core/engines/clustering/zoom_radius.dart';

/// Current cluster bin, driven by the map camera's effective distance (see
/// [effectiveDistanceMetres]). Hysteresis against the previous bin lives here
/// rather than at each call site, because the previous bin *is* this
/// notifier's state.
class ClusterBinNotifier extends Notifier<int> {
  @override
  int build() => binForDistance(
    effectiveDistanceMetres(
      zoom: kInitialZoom,
      latDeg: kClusterBinReferenceLatDeg,
      viewportRatio: 1.0,
    ),
    previousBin: null,
  );

  /// Applies [dEff] (see [effectiveDistanceMetres]) against the current bin
  /// with hysteresis; no-ops when the resolved bin is unchanged.
  void update(double dEff) {
    final next = binForDistance(dEff, previousBin: state);
    if (next != state) state = next;
  }
}

final clusterBinProvider = NotifierProvider<ClusterBinNotifier, int>(
  ClusterBinNotifier.new,
  name: 'clusterBin',
);
