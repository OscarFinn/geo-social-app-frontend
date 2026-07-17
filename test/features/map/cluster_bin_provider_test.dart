import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:geo_social/core/engines/clustering/zoom_radius.dart';
import 'package:geo_social/features/map/cluster_bin_provider.dart';

// Pinned table/tolerance, injected via the constructor, so a retune of the
// production boundary table can never change what these tests assert.
const _boundaries = [1000.0, 500.0];
const _tolerance = 0.1; // ±10% of a boundary

ProviderContainer _setup() {
  final container = ProviderContainer(
    overrides: [
      clusterBinProvider.overrideWith(
        () => ClusterBinNotifier(
          boundariesMetres: _boundaries,
          hysteresisTolerance: _tolerance,
        ),
      ),
    ],
  );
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
      expect(
        c.read(clusterBinProvider),
        binForDistance(
          _dEff(kInitialZoom),
          previousBin: null,
          boundariesMetres: _boundaries,
          hysteresisTolerance: _tolerance,
        ),
      );
    });

    test('a decisive distance change flips the bin and notifies once', () {
      final c = _setup();
      var count = 0;
      c.listen(clusterBinProvider, (_, _) => count++);
      // 1 m clears every boundary in the pinned table — decisively the
      // finest bin regardless of the notifier's starting state.
      c.read(clusterBinProvider.notifier).update(1);
      expect(count, 1);
      expect(c.read(clusterBinProvider), kMinZoomBin + _boundaries.length);
    });

    test(
      'an update within the hysteresis band produces zero notifications',
      () {
        final c = _setup();
        // Settle decisively on the bin bounded by _boundaries[0] first.
        c.read(clusterBinProvider.notifier).update(600);
        expect(c.read(clusterBinProvider), kMinZoomBin + 1);

        var count = 0;
        c.listen(clusterBinProvider, (_, _) => count++);
        // Just past the boundary but inside the tolerance band — a wobble.
        c
            .read(clusterBinProvider.notifier)
            .update(_boundaries[0] * (1 + _tolerance / 2));
        expect(count, 0);
        expect(c.read(clusterBinProvider), kMinZoomBin + 1);
      },
    );

    test('an update past the hysteresis band flips the bin and notifies', () {
      final c = _setup();
      c.read(clusterBinProvider.notifier).update(600);
      expect(c.read(clusterBinProvider), kMinZoomBin + 1);

      var count = 0;
      c.listen(clusterBinProvider, (_, _) => count++);
      c
          .read(clusterBinProvider.notifier)
          .update(_boundaries[0] * (1 + _tolerance * 2));
      expect(count, 1);
      expect(c.read(clusterBinProvider), kMinZoomBin);
    });
  });
}
