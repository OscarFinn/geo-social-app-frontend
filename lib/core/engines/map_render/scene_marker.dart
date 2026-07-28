/// One marker's per-frame form — every part of the marker (icon slot or
/// snippet, in due course the layer choice) reads off the same sealed value,
/// so a photo card and a text card cannot disagree about which they are.
sealed class MarkerForm {
  const MarkerForm();
}

/// A photo card whose bitmap lives in the renderer's pooled preview slot
/// [slot] (see `previewSlotName`) — the slot's bytes are the image-pool
/// channel, not carried here.
class PhotoMarker extends MarkerForm {
  const PhotoMarker(this.slot);

  final int slot;

  @override
  bool operator ==(Object other) => other is PhotoMarker && other.slot == slot;

  @override
  int get hashCode => slot.hashCode;
}

/// A text-only card whose composed bitmap (frame plus broken body, baked by
/// the same pooled-slot pipeline a photo card uses) lives in [slot] — null
/// while the post hasn't resolved (or its bitmap hasn't landed) yet, which
/// renders the shared loading skeleton frame instead.
class TextMarker extends MarkerForm {
  const TextMarker(this.slot);

  final int? slot;

  @override
  bool operator ==(Object other) => other is TextMarker && other.slot == slot;

  @override
  int get hashCode => slot.hashCode;
}

/// One marker's full description for a frame — every feature the marker
/// group builds (card, snippet/slot, ground dot) builds from this one
/// record, so the parts cannot disagree with each other. Cross-referenced by
/// [id] against the cluster it renders over.
class SceneMarker {
  const SceneMarker({
    required this.id,
    required this.centroidLat,
    required this.centroidLng,
    required this.seedLat,
    required this.seedLng,
    required this.form,
    this.offscreen = false,
  });

  /// Seed post id — the cluster this marker is drawn for.
  final String id;

  /// Card anchor — the cluster's hull-centroid (or the mean of its members
  /// when hull-less), matching the cell's own label point.
  final double centroidLat;
  final double centroidLng;

  /// Ground-tie dot coordinate — the seed's real GPS position.
  final double seedLat;
  final double seedLng;

  final MarkerForm form;

  /// True when the last settle's view quad does not cover this marker's
  /// centroid — rendered translucent under the debug capture freeze.
  final bool offscreen;

  @override
  bool operator ==(Object other) =>
      other is SceneMarker &&
      other.id == id &&
      other.centroidLat == centroidLat &&
      other.centroidLng == centroidLng &&
      other.seedLat == seedLat &&
      other.seedLng == seedLng &&
      other.form == form &&
      other.offscreen == offscreen;

  @override
  int get hashCode => Object.hash(
    id,
    centroidLat,
    centroidLng,
    seedLat,
    seedLng,
    form,
    offscreen,
  );
}
