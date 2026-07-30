import 'package:flutter_riverpod/flutter_riverpod.dart';

/// The camera pose inputs `CameraProjection`
/// (`core/engines/map_render/camera_projection.dart`) needs, published once
/// per settle from `ui/map_screen/camera.dart`'s `_onCameraIdle` — never
/// from the per-frame move callback, so a mid-gesture pose is impossible for
/// a consumer to observe.
typedef SettledCameraPose = ({
  double targetLat,
  double targetLng,
  double zoom,
  double bearingDegrees,
  double tiltDegrees,
  double viewportWidth,
  double viewportHeight,
  double insetTop,
  double insetBottom,
  double insetLeft,
  double insetRight,
});

/// Null before the first camera settle, so a consumer can tell "no pose yet"
/// apart from a real pose that happens to sit at the zero values.
class SettledCameraPoseNotifier extends Notifier<SettledCameraPose?> {
  @override
  SettledCameraPose? build() => null;

  void update(SettledCameraPose pose) {
    state = pose;
  }
}

final settledCameraPoseProvider =
    NotifierProvider<SettledCameraPoseNotifier, SettledCameraPose?>(
      SettledCameraPoseNotifier.new,
      name: 'settledCameraPose',
    );
