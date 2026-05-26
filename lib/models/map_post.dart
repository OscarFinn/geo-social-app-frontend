class MapPost {
  const MapPost({
    required this.cellId,
    required this.resolution,
    required this.postCount,
    required this.topPostId,
    this.topPostImage,
  });

  final String cellId;
  final int resolution;
  final int postCount;
  final String topPostId;
  final String? topPostImage;

  factory MapPost.fromJson(Map<String, dynamic> json) => MapPost(
        cellId: json['cell_id'] as String,
        resolution: json['resolution'] as int,
        postCount: json['post_count'] as int,
        topPostId: json['top_post_id'] as String,
        topPostImage: json['top_post_image'] as String?,
      );
}
