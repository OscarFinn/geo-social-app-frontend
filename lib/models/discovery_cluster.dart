class DiscoveryCluster {
  const DiscoveryCluster({required this.cellId, required this.postCount});

  final String cellId;
  final int postCount;

  factory DiscoveryCluster.fromJson(Map<String, dynamic> json) =>
      DiscoveryCluster(
        cellId: json['cell_id'] as String,
        postCount: json['post_count'] as int,
      );
}
