import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:geo_social/core/engines/map_render/view_quad.dart';

/// The settled camera's own pose fields — tilt, bearing, viewport size and
/// insets, and the ground point the camera targets — alongside the fitted
/// `GroundToScreen` solver built from [CameraSettled.quad].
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

/// One settle's camera state, published as a single notification from the
/// settle handler — never the per-frame move callback, so a mid-gesture
/// value is unobservable. [quad] keeps screen/ground corner pairs rather
/// than a finished shape: fits need the screen half; build the ground shape
/// with [quadFromCornerPairs]. Both fields are null before the first settle.
typedef CameraSettled = ({SettledCameraPose? pose, List<CornerPair>? quad});

class CameraSettledNotifier extends Notifier<CameraSettled> {
  @override
  CameraSettled build() => (pose: null, quad: null);

  /// Publishes a settle. Omit [quad] when the viewport-corner capture
  /// failed (no live engine attached): [pose] still updates and the
  /// previous quad stays in place rather than clearing.
  void update(SettledCameraPose pose, {List<CornerPair>? quad}) {
    state = (pose: pose, quad: quad ?? state.quad);
  }
}

final cameraSettledProvider =
    NotifierProvider<CameraSettledNotifier, CameraSettled>(
      CameraSettledNotifier.new,
      name: 'cameraSettled',
    );
