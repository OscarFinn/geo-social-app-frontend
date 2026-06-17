import 'package:geo_social/features/profile/deleted_post_summary.dart';
import 'package:geo_social/core/models/post.dart';
import 'package:geo_social/core/models/post_type.dart';
import 'package:geo_social/core/models/visibility.dart';

Post buildPost({
  String id = '1',
  String userId = 'u1',
  String username = 'alice',
  String body = 'body',
  double lat = 51.5,
  double lng = -0.1,
  PostType postType = PostType.textOnly,
  Visibility visibility = Visibility.public,
  DateTime? pinnedAt,
  bool isFriend = false,
  DateTime? publishedAt,
  String? imageUrl,
  String? avatarUrl,
  String? displayName,
}) =>
    Post(
      id: id,
      userId: userId,
      username: username,
      body: body,
      lat: lat,
      lng: lng,
      postType: postType,
      visibility: visibility,
      pinnedAt: pinnedAt ?? DateTime(2026, 5, 26, 12),
      isFriend: isFriend,
      publishedAt: publishedAt,
      imageUrl: imageUrl,
      avatarUrl: avatarUrl,
      displayName: displayName,
    );

DeletedPostSummary buildDeletedPostSummary({
  String id = '1',
  String preview = 'preview',
  DateTime? pinnedAt,
  DateTime? deletedAt,
  String? firstImage,
}) =>
    DeletedPostSummary(
      id: id,
      preview: preview,
      pinnedAt: pinnedAt ?? DateTime(2026, 5, 26, 12),
      deletedAt: deletedAt ?? DateTime(2026, 6, 1, 12),
      firstImage: firstImage,
    );
