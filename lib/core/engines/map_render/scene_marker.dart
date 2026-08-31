/// One marker's per-frame kind — every part of the marker (bitmap, frame
/// geometry, in due course the layer choice) reads off the same sealed
/// value, so a photo card and a text card cannot disagree about which they
/// are. The bitmap itself is found by the marker's own [SceneMarker.id], so
/// no form carries a payload.
sealed class MarkerForm {
  const MarkerForm();
}

/// A photo card, drawn only once its composed bitmap exists — it has no
/// static fallback frame to show meanwhile.
class PhotoMarker extends MarkerForm {
  const PhotoMarker();

  @override
  bool operator ==(Object other) => other is PhotoMarker;

  @override
  int get hashCode => (PhotoMarker).hashCode;
}

/// A text-only card, drawn from the moment it is selected — its composed
/// bitmap (frame plus broken body) paints over a shared loading skeleton
/// frame that stands in until the bitmap lands.
class TextMarker extends MarkerForm {
  const TextMarker();

  @override
  bool operator ==(Object other) => other is TextMarker;

  @override
  int get hashCode => (TextMarker).hashCode;
}

/// One marker's full description for a frame — every part the marker draws
/// (card, snippet, ground dot) builds from this one record, so the parts
/// cannot disagree with each other. Cross-referenced by [id] against the
/// cluster it renders over.
class SceneMarker {
  const SceneMarker({
    required this.id,
    required this.postId,
    required this.centroidLat,
    required this.centroidLng,
    required this.leaderLat,
    required this.leaderLng,
    required this.form,
    this.offscreen = false,
  });

  /// Seed post id — the cluster this marker is drawn for.
  final String id;

  /// The post this marker's card actually previews — the cluster's sticky
  /// leader once it has one, its seed otherwise. [leaderLat]/[leaderLng] and
  /// [form] describe this post, not necessarily the seed's.
  final String postId;

  /// Card anchor — the cluster's hull-centroid (or the mean of its members
  /// when hull-less), matching the cell's own label point.
  final double centroidLat;
  final double centroidLng;

  /// Ground-tie dot coordinate — the displayed post's real GPS position
  /// (the cluster's sticky leader once it has one, otherwise its seed).
  final double leaderLat;
  final double leaderLng;

  final MarkerForm form;

  /// True when the last settle's view quad does not cover this marker's
  /// centroid — rendered translucent under the debug capture freeze.
  final bool offscreen;

  @override
  bool operator ==(Object other) =>
      other is SceneMarker &&
      other.id == id &&
      other.postId == postId &&
      other.centroidLat == centroidLat &&
      other.centroidLng == centroidLng &&
      other.leaderLat == leaderLat &&
      other.leaderLng == leaderLng &&
      other.form == form &&
      other.offscreen == offscreen;

  @override
  int get hashCode => Object.hash(
    id,
    postId,
    centroidLat,
    centroidLng,
    leaderLat,
    leaderLng,
    form,
    offscreen,
  );
}
