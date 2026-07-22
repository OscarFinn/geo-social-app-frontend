import 'dart:typed_data';

/// One H3 far-cell aggregate — the abstract pulse/patina signal shown
/// beyond the readable disc — with its centroid and boundary resolved for
/// map rendering. `cellId` is the lowercase-hex H3 index; friend membership
/// visible here is already resolved by the decoder, this never carries a
/// raw friend-id offset.
class FarCell {
  const FarCell({
    required this.cellId,
    required this.pulse,
    required this.patina,
    required this.friendIds,
    required this.lat,
    required this.lng,
    required this.boundary,
  });

  final String cellId;
  final int pulse;
  final int patina;
  final List<String> friendIds;
  final double lat;
  final double lng;

  /// The cell's H3 boundary, flattened to `[lat0, lng0, lat1, lng1, ...]`
  /// pairs in H3 vertex order (5 for a pentagon, 6 for a hexagon). The
  /// ring is closed but not duplicated — no repeated first vertex.
  final Float64List boundary;
}
