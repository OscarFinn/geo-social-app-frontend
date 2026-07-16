import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:geo_social/core/engines/clustering/zoom_radius.dart';
import 'package:geo_social/features/map/cluster_bin_provider.dart';

ProviderContainer _setup() {
  final container = ProviderContainer();
  addTearDown(container.dispose);
  return container;
}

double _dEff(double zoom) => effectiveDistanceMetres(
  zoom: zoom,
  latDeg: kClusterBinReferenceLatDeg,
  viewportRatio: 1.0,
);

void main() {
  group('ClusterBinNotifier', () {
    test('starts at the no-hysteresis bin for kInitialZoom', () {
      final c = _setup();
      expect(c.read(clusterBinProvider), kMinZoomBin);
      expect(
        c.read(clusterBinProvider),
        binForDistance(_dEff(kInitialZoom), previousBin: null),
      );
    });

    test('a decisive distance change flips the bin and notifies once', () {
      final c = _setup();
      var count = 0;
      c.listen(clusterBinProvider, (_, _) => count++);
      c.read(clusterBinProvider.notifier).update(_dEff(kMaxZoomBin + 0.5));
      expect(count, 1);
      expect(c.read(clusterBinProvider), kMaxZoomBin);
    });

    test(
      'an update within the hysteresis band produces zero notifications',
      () {
        final c = _setup();
        // Settle decisively on bin 17 first.
        c.read(clusterBinProvider.notifier).update(_dEff(17.5));
        expect(c.read(clusterBinProvider), 17);

        final boundary17 = kClusterBinBoundariesMetres[17 - (kMinZoomBin + 1)];
        var count = 0;
        c.listen(clusterBinProvider, (_, _) => count++);
        // Just past the boundary but inside the tolerance band — a wobble.
        c
            .read(clusterBinProvider.notifier)
            .update(boundary17 * (1 + kClusterBinHysteresisTolerance / 2));
        expect(count, 0);
        expect(c.read(clusterBinProvider), 17);
      },
    );

    test('an update past the hysteresis band flips the bin and notifies', () {
      final c = _setup();
      c.read(clusterBinProvider.notifier).update(_dEff(17.5));
      expect(c.read(clusterBinProvider), 17);

      final boundary17 = kClusterBinBoundariesMetres[17 - (kMinZoomBin + 1)];
      var count = 0;
      c.listen(clusterBinProvider, (_, _) => count++);
      c
          .read(clusterBinProvider.notifier)
          .update(boundary17 * (1 + kClusterBinHysteresisTolerance * 2));
      expect(count, 1);
      expect(c.read(clusterBinProvider), 16);
    });
  });
}
