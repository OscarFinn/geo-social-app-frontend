import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:geo_social/core/engines/clustering/zoom_radius.dart';

/// Current cluster bin, driven by the map camera's effective distance (see
/// [effectiveDistanceMetres]). Hysteresis against the previous bin lives here
/// rather than at each call site, because the previous bin *is* this
/// notifier's state.
class ClusterBinNotifier extends Notifier<int> {
  ClusterBinNotifier({
    this.boundariesMetres,
    this.hysteresisTolerance = kClusterBinHysteresisTolerance,
  });

  /// Forwarded to [binForDistance]. Defaults to null, resolving to the
  /// production table [kClusterBinBoundariesMetres]; tests can pin their own
  /// table instead of coupling to tuning changes.
  final List<double>? boundariesMetres;

  /// Forwarded to [binForDistance]. Defaults to [kClusterBinHysteresisTolerance].
  final double hysteresisTolerance;

  @override
  int build() => binForDistance(
    effectiveDistanceMetres(
      zoom: kInitialZoom,
      latDeg: kClusterBinReferenceLatDeg,
      viewportRatio: 1.0,
    ),
    previousBin: null,
    boundariesMetres: boundariesMetres,
    hysteresisTolerance: hysteresisTolerance,
  );

  /// Applies [dEff] (see [effectiveDistanceMetres]) against the current bin
  /// with hysteresis; no-ops when the resolved bin is unchanged.
  void update(double dEff) {
    final next = binForDistance(
      dEff,
      previousBin: state,
      boundariesMetres: boundariesMetres,
      hysteresisTolerance: hysteresisTolerance,
    );
    if (next != state) state = next;
  }
}

final clusterBinProvider = NotifierProvider<ClusterBinNotifier, int>(
  ClusterBinNotifier.new,
  name: 'clusterBin',
);
