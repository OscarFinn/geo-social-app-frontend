import 'package:geo_social/core/models/post_type.dart';
import 'package:geo_social/core/models/signed_media.dart';
import 'package:geo_social/core/models/visibility.dart';

class PostPoint {
  const PostPoint({
    required this.id,
    required this.lat,
    required this.lng,
    required this.cell,
    required this.score,
    required this.publishedAt,
    required this.visibility,
    required this.isFriend,
    required this.isOwn,
    required this.postType,
    this.image,
  });

  final String id;
  final double lat;
  final double lng;

  /// r9 H3 cell — used as the discovery dedup key; no client-side H3 needed.
  final String cell;

  /// upvotes − downvotes; refreshed via /posts/stats, not the points feed.
  final int score;

  final DateTime publishedAt;
  final Visibility visibility;
  final bool isFriend;
  final bool isOwn;
  final PostType postType;
  final SignedMedia? image;

  factory PostPoint.fromJson(Map<String, dynamic> json) => PostPoint(
        id: json['id'] as String,
        lat: (json['lat'] as num).toDouble(),
        lng: (json['lng'] as num).toDouble(),
        cell: json['cell'] as String,
        score: json['score'] as int,
        publishedAt: DateTime.parse(json['published_at'] as String),
        visibility: Visibility.fromJson(json['visibility'] as String),
        isFriend: json['is_friend'] as bool,
        isOwn: json['is_own'] as bool,
        postType: PostType.fromJson(json['post_type'] as String),
        image: json['image'] != null
            ? SignedMedia.fromJson(json['image'] as Map<String, dynamic>)
            : null,
      );
}
