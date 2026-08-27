import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:geo_social/core/engines/map_render/view_quad.dart';
import './camera_settled_provider.dart';

/// Same shape as [CameraSettled], so consumers can switch between the
/// settled and live camera by swapping one watch.
typedef CameraLive = CameraSettled;

/// The camera marker selection runs against: updated mid-movement once the
/// camera has moved far enough, and on every settle. At rest it holds
/// exactly what [cameraSettledProvider] holds.
class CameraLiveNotifier extends Notifier<CameraLive> {
  @override
  CameraLive build() => (pose: null, quad: null);

  /// Publishes one camera. Omit [quad] when the settle's corner capture
  /// failed (no live engine): [pose] still updates and the previous quad
  /// stays in place rather than clearing.
  void update(SettledCameraPose pose, {List<CornerPair>? quad}) {
    state = (pose: pose, quad: quad ?? state.quad);
  }
}

final cameraLiveProvider = NotifierProvider<CameraLiveNotifier, CameraLive>(
  CameraLiveNotifier.new,
  name: 'cameraLive',
);
