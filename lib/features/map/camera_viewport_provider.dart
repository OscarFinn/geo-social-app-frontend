import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:geo_social/core/engines/map_render/viewport_cull.dart';

/// Current camera viewport (already padded — see [padBounds]), written from
/// `_onCameraIdle`. Null until the first camera idle, so [mapSceneProvider]
/// knows to pass every cluster through rather than culling to nothing before
/// a real viewport exists.
class CameraViewportNotifier extends Notifier<ViewportBounds?> {
  @override
  ViewportBounds? build() => null;

  void update(ViewportBounds bounds) {
    state = bounds;
  }
}

final cameraViewportProvider =
    NotifierProvider<CameraViewportNotifier, ViewportBounds?>(
      CameraViewportNotifier.new,
      name: 'cameraViewport',
    );
