import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:geo_social/core/engines/clustering/zoom_radius.dart';
import 'package:geo_social/providers/scene/zoom_bin_provider.dart';

ProviderContainer _setup() {
  final container = ProviderContainer();
  addTearDown(container.dispose);
  return container;
}

void main() {
  group('ZoomBinNotifier', () {
    test('starts at the initial-zoom bin', () {
      final c = _setup();
      expect(c.read(zoomBinProvider), zoomBin(kInitialZoom));
    });

    test('update to a different bin emits a notification', () {
      final c = _setup();
      var count = 0;
      c.listen(zoomBinProvider, (_, _) => count++);
      c.read(zoomBinProvider.notifier).update(14);
      expect(count, 1);
      expect(c.read(zoomBinProvider), 14);
    });

    test('update to the same bin produces zero notifications', () {
      final c = _setup();
      c.read(zoomBinProvider.notifier).update(14);
      var count = 0;
      c.listen(zoomBinProvider, (_, _) => count++);
      c.read(zoomBinProvider.notifier).update(14);
      expect(count, 0);
    });
  });
}
