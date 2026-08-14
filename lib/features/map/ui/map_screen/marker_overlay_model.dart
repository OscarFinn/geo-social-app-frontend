/// Content-cadence model for the marker overlay (`marker_overlay.dart`):
/// [markerOverlayModelFor] derives one immutable [MarkerOverlayModel] from a
/// [MapScene] on scene change — pure and engine-free, so the mapping is
/// testable without a mounted [MapPatina].
library;

import 'dart:typed_data' show Float64List;

import 'package:geo_social/core/engines/map_render/map_scene.dart';

/// One marker's overlay bookkeeping for the current [MapScene]. [seedIdx] is
/// a point index into [MarkerOverlayModel.points] (not a flat-array offset)
/// — the same loop that appends a marker's point appends its entry, so the
/// two lists can never drift apart.
class MarkerEntry {
  const MarkerEntry({required this.id, required this.seedIdx});

  /// Seed post id, matching [SceneMarker.id].
  final String id;

  /// Ground-tie dot's point index.
  final int seedIdx;
}

/// [points] flat lng/lat pairs (engine convention — passed straight through
/// as [MapPatina.markerPoints]) and [entries], one per [SceneMarker] in scene
/// order. Index correspondence is a construction guarantee, not a runtime
/// check — see [markerOverlayModelFor].
class MarkerOverlayModel {
  const MarkerOverlayModel({required this.points, required this.entries});

  final Float64List points;
  final List<MarkerEntry> entries;
}

/// Derives [scene]'s overlay model: one (lng, lat) pair per [SceneMarker] at
/// its seed's real GPS position, in scene order.
MarkerOverlayModel markerOverlayModelFor(MapScene scene) {
  final markers = scene.markers;
  final points = Float64List(markers.length * 2);
  final entries = List<MarkerEntry>.generate(markers.length, (i) {
    final marker = markers[i];
    points[i * 2] = marker.seedLng;
    points[i * 2 + 1] = marker.seedLat;
    return MarkerEntry(id: marker.id, seedIdx: i);
  });
  return MarkerOverlayModel(points: points, entries: entries);
}
