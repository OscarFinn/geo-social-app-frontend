import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:geo_social/core/engines/clustering/zoom_radius.dart';

/// A camera settle snapshot — zoom, pitch/bearing (degrees, matching
/// MapLibre's own units), the look-at target, and the viewport height driving
/// clusters_provider's depth-shell recluster. Value-equal so
/// [CameraPoseNotifier.update] can no-op on an unchanged pose.
class CameraReading {
  const CameraReading({
    required this.zoom,
    required this.pitchDeg,
    required this.bearingDeg,
    required this.targetLat,
    required this.targetLng,
    required this.viewportHeightPx,
  });

  final double zoom;
  final double pitchDeg;
  final double bearingDeg;
  final double targetLat;
  final double targetLng;
  final double viewportHeightPx;

  @override
  bool operator ==(Object other) =>
      other is CameraReading &&
      other.zoom == zoom &&
      other.pitchDeg == pitchDeg &&
      other.bearingDeg == bearingDeg &&
      other.targetLat == targetLat &&
      other.targetLng == targetLng &&
      other.viewportHeightPx == viewportHeightPx;

  @override
  int get hashCode => Object.hash(
        zoom,
        pitchDeg,
        bearingDeg,
        targetLat,
        targetLng,
        viewportHeightPx,
      );
}

class CameraPoseNotifier extends Notifier<CameraReading> {
  @override
  CameraReading build() => const CameraReading(
        zoom: kInitialZoom,
        pitchDeg: 0,
        bearingDeg: 0,
        targetLat: 0,
        targetLng: 0,
        viewportHeightPx: 0,
      );

  void update(CameraReading next) {
    if (next != state) state = next;
  }
}

final cameraPoseProvider =
    NotifierProvider<CameraPoseNotifier, CameraReading>(
  CameraPoseNotifier.new,
  name: 'cameraPose',
);
