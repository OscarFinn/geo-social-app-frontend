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

/// A text-only card. [snippet] is the pre-broken, ellipsised body a text
/// marker's `textField` draws; null while the post hasn't resolved yet, which
/// renders the loading skeleton frame with no text drawn over it.
class TextMarker extends MarkerForm {
  const TextMarker(this.snippet);

  final String? snippet;

  @override
  bool operator ==(Object other) =>
      other is TextMarker && other.snippet == snippet;

  @override
  int get hashCode => snippet.hashCode;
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
