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

/// The true, unpadded visible region, written from the same camera callbacks
/// that write [cameraViewportProvider]'s padded bounds. Null until the first
/// camera idle. Preview selection tiers on it: candidates come from the
/// padded viewport, but a cluster inside this region is admitted before any
/// pad-zone one, so an off-screen cluster never displaces a visible one when
/// candidates outnumber the budget.
class CameraStrictViewportNotifier extends Notifier<ViewportBounds?> {
  @override
  ViewportBounds? build() => null;

  void update(ViewportBounds bounds) {
    state = bounds;
  }
}

final cameraStrictViewportProvider =
    NotifierProvider<CameraStrictViewportNotifier, ViewportBounds?>(
      CameraStrictViewportNotifier.new,
      name: 'cameraStrictViewport',
    );
