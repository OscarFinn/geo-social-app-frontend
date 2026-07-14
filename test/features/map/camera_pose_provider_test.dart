import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:geo_social/core/engines/clustering/zoom_radius.dart';
import 'package:geo_social/features/map/camera_pose_provider.dart';

ProviderContainer _setup() {
  final container = ProviderContainer();
  addTearDown(container.dispose);
  return container;
}

void main() {
  group('CameraPoseNotifier', () {
    test('starts at initial zoom, zero pitch/bearing/target, zero viewport', () {
      final c = _setup();
      final reading = c.read(cameraPoseProvider);
      expect(reading.zoom, kInitialZoom);
      expect(reading.pitchDeg, 0);
      expect(reading.bearingDeg, 0);
      expect(reading.targetLat, 0);
      expect(reading.targetLng, 0);
      expect(reading.viewportHeightPx, 0);
    });

    test('update to a different reading emits a notification', () {
      final c = _setup();
      var count = 0;
      c.listen(cameraPoseProvider, (_, _) => count++);

      const next = CameraReading(
        zoom: 16,
        pitchDeg: 30,
        bearingDeg: 45,
        targetLat: 51.5,
        targetLng: -0.1,
        viewportHeightPx: 800,
      );
      c.read(cameraPoseProvider.notifier).update(next);

      expect(count, 1);
      expect(c.read(cameraPoseProvider), next);
    });

    test('update to an equal reading produces zero notifications', () {
      final c = _setup();
      const reading = CameraReading(
        zoom: 16,
        pitchDeg: 30,
        bearingDeg: 45,
        targetLat: 51.5,
        targetLng: -0.1,
        viewportHeightPx: 800,
      );
      c.read(cameraPoseProvider.notifier).update(reading);

      var count = 0;
      c.listen(cameraPoseProvider, (_, _) => count++);
      c.read(cameraPoseProvider.notifier).update(
            const CameraReading(
              zoom: 16,
              pitchDeg: 30,
              bearingDeg: 45,
              targetLat: 51.5,
              targetLng: -0.1,
              viewportHeightPx: 800,
            ),
          );

      expect(count, 0);
    });
  });
}
