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
    required this.postId,
    required this.seedIdx,
    required this.centroidIdx,
    required this.form,
  });

  /// Seed post id, matching [SceneMarker.id].
  final String id;

  /// The post this marker's card previews — see [SceneMarker.postId]. What a
  /// tap on the card opens, so it must stay the id the card was built from
  /// rather than one re-derived at tap time.
  final String postId;

  /// This marker's card anchor — the cluster's hull centroid, which is why
  /// a card floats apart from its own ground dot.
  final int centroidIdx;

  /// Ground-tie dot's point index — see [SceneMarker.leaderLat].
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
/// [photoImages]/[cardBodies] are the card content by post id, carried
/// alongside so a card can resolve its own content ([MarkerEntry.id])
/// without a second lookup into [MapScene].
class MarkerOverlayModel {
  const MarkerOverlayModel({
    required this.points,
    required this.entries,
    this.photoImages = const {},
    this.cardBodies = const {},
  });

  /// The model with no markers at all, as one shared instance — what the
  /// overlay steps its painted model to when the engine publishes "place
  /// nothing". A marker-less engine republishes that every tick, so minting a
  /// fresh instance per clear would churn the identity both painters key
  /// their repaint and relayout decisions off.
  static final MarkerOverlayModel empty = MarkerOverlayModel(
    points: Float64List(0),
    entries: const [],
  );

  /// Never mutated after construction — [markerOverlayModelFor] hands this
  /// same buffer to a later model by reference on its reuse paths, so a
  /// write here would corrupt a model another part of the tree may still be
  /// painting from.
  final Float64List points;
  final List<MarkerEntry> entries;
  final Map<String, ui.Image> photoImages;
  final Map<String, String> cardBodies;
}

/// Derives [scene]'s overlay model: two (lng, lat) pairs per [SceneMarker] —
/// the seed's real GPS position, then the hull centroid its card floats
/// above — in scene order.
///
/// [previous] enables reuse: the overlay pairs projection publishes to a
/// model by [MarkerOverlayModel.points] identity, so rebuilding the buffer
/// when nothing changed unpairs every publish in flight for nothing. When
/// [scene]'s markers match what [previous] was built from, its points (and,
/// if forms and previewed posts also match, its entries) carry over by
/// reference and only [MapScene.photoImages]/[MapScene.cardBodies] are taken
/// fresh; any geometry difference rebuilds from scratch.
MarkerOverlayModel markerOverlayModelFor(
  MapScene scene, {
  MarkerOverlayModel? previous,
}) {
  final markers = scene.markers;
  if (previous != null && previous.entries.length == markers.length) {
    var geometryChanged = false;
    var contentChanged = false;
    for (var i = 0; i < markers.length; i++) {
      final marker = markers[i];
      final entry = previous.entries[i];
      final base = i * 4;
      // Every field the model derives from belongs in this comparison — a
      // new SceneMarker field that feeds points or entries and is left out
      // here would let reuse serve a stale model.
      if (entry.id != marker.id ||
          previous.points[base] != marker.leaderLng ||
          previous.points[base + 1] != marker.leaderLat ||
          previous.points[base + 2] != marker.centroidLng ||
          previous.points[base + 3] != marker.centroidLat) {
        geometryChanged = true;
        break;
      }
      if (entry.form != marker.form || entry.postId != marker.postId) {
        contentChanged = true;
      }
    }
    if (!geometryChanged) {
      if (!contentChanged) {
        return MarkerOverlayModel(
          points: previous.points,
          entries: previous.entries,
          photoImages: scene.photoImages,
          cardBodies: scene.cardBodies,
        );
      }
      return MarkerOverlayModel(
        points: previous.points,
        entries: List<MarkerEntry>.generate(markers.length, (i) {
          final entry = previous.entries[i];
          return MarkerEntry(
            id: entry.id,
            postId: markers[i].postId,
            seedIdx: entry.seedIdx,
            centroidIdx: entry.centroidIdx,
            form: markers[i].form,
          );
        }),
        photoImages: scene.photoImages,
        cardBodies: scene.cardBodies,
      );
    }
  }

  final points = Float64List(markers.length * 4);
  final entries = List<MarkerEntry>.generate(markers.length, (i) {
    final marker = markers[i];
    final seedIdx = i * 2;
    final centroidIdx = seedIdx + 1;
    points[seedIdx * 2] = marker.leaderLng;
    points[seedIdx * 2 + 1] = marker.leaderLat;
    points[centroidIdx * 2] = marker.centroidLng;
    points[centroidIdx * 2 + 1] = marker.centroidLat;
    return MarkerEntry(
      id: marker.id,
      postId: marker.postId,
      seedIdx: seedIdx,
      centroidIdx: centroidIdx,
      form: marker.form,
    );
  });
  return MarkerOverlayModel(
    points: points,
    entries: entries,
    photoImages: scene.photoImages,
    cardBodies: scene.cardBodies,
  );
}
