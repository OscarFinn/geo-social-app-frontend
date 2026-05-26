class DiscoveryCluster {
  const DiscoveryCluster({required this.h3R11, required this.postCount});

  final String h3R11;
  final int postCount;

  factory DiscoveryCluster.fromJson(Map<String, dynamic> json) =>
      DiscoveryCluster(
        h3R11: json['h3_r11'] as String,
        postCount: json['post_count'] as int,
      );
}
