/// One H3 far-cell aggregate — the abstract pulse/patina signal shown
/// beyond the readable disc — with its centroid resolved for map
/// rendering. `cellId` is the lowercase-hex H3 index; friend membership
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
  });

  final String cellId;
  final int pulse;
  final int patina;
  final List<String> friendIds;
  final double lat;
  final double lng;
}
