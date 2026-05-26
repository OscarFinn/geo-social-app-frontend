class Post {
  const Post({
    required this.id,
    required this.userId,
    required this.username,
    required this.body,
    required this.lat,
    required this.lng,
    required this.createdAt,
    required this.mediaUrls,
  });

  final String id;
  final String userId;
  final String username;
  final String body;
  final double lat;
  final double lng;
  final DateTime createdAt;
  final List<String> mediaUrls;

  factory Post.fromJson(Map<String, dynamic> json) => Post(
        id: json['id'] as String,
        userId: json['user_id'] as String,
        username: json['username'] as String,
        body: json['body'] as String,
        lat: (json['lat'] as num).toDouble(),
        lng: (json['lng'] as num).toDouble(),
        createdAt: DateTime.parse(json['created_at'] as String),
        mediaUrls: (json['media_urls'] as List<dynamic>).cast<String>(),
      );
}
