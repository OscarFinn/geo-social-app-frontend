class DiscoveryCell {
  const DiscoveryCell({
    required this.cellId,
    required this.postCount,
    required this.friendCount,
    required this.lat,
    required this.lng,
  });

  final String cellId;
  final int postCount;
  final int friendCount;
  final double lat;
  final double lng;
}
