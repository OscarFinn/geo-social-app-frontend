/// A directly-publishable stand-in for [PatinaVectorOverlayNotifier]: skips
/// the real scheduler/geometry/isolate pipeline and the live style-palette
/// fetch its real `build()` triggers, so a widget test mounting [MapScreen]
/// never does real network work. A test asserting the map-controller wiring
/// drives state with [publish]; a test only needing `map_screen` to mount
/// cleanly can ignore the recorded calls entirely.
library;

import 'package:geo_social/core/engines/map_render/view_quad.dart';
import 'package:geo_social/features/map/patina_vector_overlay_provider.dart';
import 'package:maplibre_gl/maplibre_gl.dart' show CameraPosition;

class FakePatinaVectorNotifier extends PatinaVectorOverlayNotifier {
  final onCameraIdleCalls =
      <({List<CornerPair> pairs, ({double lat, double lng}) userLocation})>[];
  int onMemoryPressureCallCount = 0;

  @override
  Map<int, PatinaShardFrame> build() => {};

  @override
  void onCameraIdle(
    CameraPosition pose,
    List<CornerPair> pairs, {
    required ({double lat, double lng}) userLocation,
    double devicePixelRatio = 1.0,
  }) {
    onCameraIdleCalls.add((pairs: pairs, userLocation: userLocation));
  }

  @override
  void onMemoryPressure() => onMemoryPressureCallCount++;

  /// Publishes [next] as the provider's own state — the trigger for
  /// `map_screen`'s `ref.listen(patinaVectorOverlayProvider, ...)`.
  void publish(Map<int, PatinaShardFrame> next) => state = next;
}
