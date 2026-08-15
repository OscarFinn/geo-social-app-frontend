/// Content-cadence model for the marker overlay (`marker_overlay.dart`):
/// [markerOverlayModelFor] derives one immutable [MarkerOverlayModel] from a
/// [MapScene] on scene change — pure and engine-free, so the mapping is
/// testable without a mounted [MapPatina].
library;

import 'dart:typed_data' show Float64List;
import 'dart:ui' as ui;

import 'package:geo_social/core/engines/map_render/map_scene.dart';
import 'package:geo_social/core/engines/map_render/scene_marker.dart';

/// One marker's overlay bookkeeping for the current [MapScene]. [seedIdx] and
/// [centroidIdx] are point indices into [MarkerOverlayModel.points] (not flat
/// -array offsets) — the same loop that appends a marker's two points appends
/// its entry, so the two lists can never drift apart.
class MarkerEntry {
  const MarkerEntry({
    required this.id,
    required this.seedIdx,
    required this.centroidIdx,
    required this.form,
  });

  /// Seed post id, matching [SceneMarker.id].
  final String id;

  /// This marker's card anchor — the cluster's hull centroid, which is why
  /// a card floats apart from its own ground dot.
  final int centroidIdx;

  /// Ground-tie dot's point index — the seed's real GPS position.
  final int seedIdx;

  /// Which content the overlay's card renders for this marker — see
  /// [MarkerForm].
  final MarkerForm form;
}

/// [points] flat lng/lat pairs (engine convention — passed straight through
/// as [MapPatina.markerPoints]), two per [SceneMarker] (seed then centroid),
/// and [entries], one per marker in scene order. Index correspondence is a
/// construction guarantee, not a runtime check — see [markerOverlayModelFor].
///
/// [previewImages] is the composed card bitmaps by post id, carried alongside
/// so a card can resolve its own content ([MarkerEntry.id]) without a second
/// lookup into [MapScene].
class MarkerOverlayModel {
  const MarkerOverlayModel({
    required this.points,
    required this.entries,
    this.previewImages = const {},
  });

  final Float64List points;
  final List<MarkerEntry> entries;
  final Map<String, ui.Image> previewImages;
}

/// Derives [scene]'s overlay model: two (lng, lat) pairs per [SceneMarker] —
/// the seed's real GPS position, then the hull centroid its card floats
/// above — in scene order.
MarkerOverlayModel markerOverlayModelFor(MapScene scene) {
  final markers = scene.markers;
  final points = Float64List(markers.length * 4);
  final entries = List<MarkerEntry>.generate(markers.length, (i) {
    final marker = markers[i];
    final seedIdx = i * 2;
    final centroidIdx = seedIdx + 1;
    points[seedIdx * 2] = marker.seedLng;
    points[seedIdx * 2 + 1] = marker.seedLat;
    points[centroidIdx * 2] = marker.centroidLng;
    points[centroidIdx * 2 + 1] = marker.centroidLat;
    return MarkerEntry(
      id: marker.id,
      seedIdx: seedIdx,
      centroidIdx: centroidIdx,
      form: marker.form,
    );
  });
  return MarkerOverlayModel(
    points: points,
    entries: entries,
    previewImages: scene.previewImages,
  );
}
