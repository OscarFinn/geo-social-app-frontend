class DiscoveryCluster {
  const DiscoveryCluster({
    required this.cellId,
    required this.postCount,
    required this.friendCount,
  });

  final String cellId;
  final int postCount;
  final int friendCount;

  factory DiscoveryCluster.fromJson(Map<String, dynamic> json) =>
      DiscoveryCluster(
        cellId: json['cell_id'] as String,
        postCount: json['post_count'] as int,
        friendCount: json['friend_count'] as int,
      );
}
