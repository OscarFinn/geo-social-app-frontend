import 'package:geo_social/core/models/post_type.dart';
import 'package:geo_social/core/models/signed_media.dart';
import 'package:geo_social/core/models/visibility.dart';

class Post {
  const Post({
    required this.id,
    required this.userId,
    required this.username,
    required this.body,
    required this.lat,
    required this.lng,
    required this.postType,
    required this.visibility,
    required this.pinnedAt,
    required this.isFriend,
    this.publishedAt,
    this.image,
    this.avatar,
    this.displayName,
  });

  final String id;
  final String userId;
  final String username;
  final String body;
  final double lat;
  final double lng;
  final PostType postType;
  final Visibility visibility;
  final DateTime pinnedAt;
  final bool isFriend;
  final DateTime? publishedAt;
  final SignedMedia? image;
  final SignedMedia? avatar;
  final String? displayName;

  Post copyWith({String? body, Visibility? visibility}) => Post(
        id: id,
        userId: userId,
        username: username,
        body: body ?? this.body,
        lat: lat,
        lng: lng,
        postType: postType,
        visibility: visibility ?? this.visibility,
        pinnedAt: pinnedAt,
        isFriend: isFriend,
        publishedAt: publishedAt,
        image: image,
        avatar: avatar,
        displayName: displayName,
      );

  factory Post.fromJson(Map<String, dynamic> json) => Post(
        id: json['id'] as String,
        userId: json['user_id'] as String,
        username: json['username'] as String,
        body: json['body'] as String,
        lat: (json['lat'] as num).toDouble(),
        lng: (json['lng'] as num).toDouble(),
        postType: PostType.fromJson(json['post_type'] as String),
        visibility: Visibility.fromJson(json['visibility'] as String),
        pinnedAt: DateTime.parse(json['pinned_at'] as String),
        isFriend: json['is_friend'] as bool,
        publishedAt: json['published_at'] != null
            ? DateTime.parse(json['published_at'] as String)
            : null,
        image: json['image'] != null
            ? SignedMedia.fromJson(json['image'] as Map<String, dynamic>)
            : null,
        avatar: json['avatar'] != null
            ? SignedMedia.fromJson(json['avatar'] as Map<String, dynamic>)
            : null,
        displayName: json['display_name'] as String?,
      );
}
