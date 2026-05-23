class Post {
  const Post({
    required this.id,
    required this.userId,
    required this.username,
    required this.body,
    required this.lat,
    required this.lng,
    required this.upvotes,
    required this.downvotes,
    required this.createdAt,
    required this.mediaUrls,
    required this.commentCount,
    this.userVote,
  });

  final String id;
  final String userId;
  final String username;
  final String body;
  final double lat;
  final double lng;
  final int upvotes;
  final int downvotes;
  final DateTime createdAt;
  final List<String> mediaUrls;
  final String? userVote; // "up", "down", or null
  final int commentCount;

  // _unset sentinel lets copyWith distinguish "pass null" from "don't change".
  static const _unset = Object();

  Post copyWith({Object? userVote = _unset}) => Post(
        id: id,
        userId: userId,
        username: username,
        body: body,
        lat: lat,
        lng: lng,
        upvotes: upvotes,
        downvotes: downvotes,
        createdAt: createdAt,
        mediaUrls: mediaUrls,
        commentCount: commentCount,
        userVote: identical(userVote, _unset) ? this.userVote : userVote as String?,
      );

  factory Post.fromJson(Map<String, dynamic> json) => Post(
        id: json['id'] as String,
        userId: json['user_id'] as String,
        username: json['username'] as String,
        body: json['body'] as String,
        lat: (json['lat'] as num).toDouble(),
        lng: (json['lng'] as num).toDouble(),
        upvotes: json['upvotes'] as int,
        downvotes: json['downvotes'] as int,
        createdAt: DateTime.parse(json['created_at'] as String),
        mediaUrls: (json['media_urls'] as List<dynamic>).cast<String>(),
        userVote: json['user_vote'] as String?,
        commentCount: json['comment_count'] as int,
      );
}
