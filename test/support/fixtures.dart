import 'package:geo_social/features/profile/deleted_post_summary.dart';
import 'package:geo_social/core/models/post.dart';
import 'package:geo_social/core/models/post_type.dart';
import 'package:geo_social/core/models/signed_media.dart';
import 'package:geo_social/core/models/visibility.dart';

/// Convenience [SignedMedia] fixture — tests care about the key, not the
/// token, so it defaults to a fixed placeholder.
SignedMedia media(String key, {String token = 'test-token'}) =>
    SignedMedia(key: key, token: token);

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
  SignedMedia? image,
  SignedMedia? avatar,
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
      image: image,
      avatar: avatar,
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
