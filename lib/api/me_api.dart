import '../models/deleted_post_summary.dart';
import '../models/me_profile.dart';
import 'package:geo_social/core/models/post.dart';
import 'package:geo_social/core/models/post_stats.dart';
import 'package:geo_social/core/network/client.dart';

Future<MeProfile> getMe() async {
  final response = await dio.get('/me');
  return MeProfile.fromJson(response.data as Map<String, dynamic>);
}

Future<MeProfile> updateMe({
  String? displayName,
  String? bio,
  String? avatarUrl,
}) async {
  final response = await dio.patch('/me', data: {
    if (displayName != null) 'display_name': displayName,
    if (bio != null) 'bio': bio,
    if (avatarUrl != null) 'avatar_url': avatarUrl,
  });
  return MeProfile.fromJson(response.data as Map<String, dynamic>);
}

Future<(List<Post>, Map<String, PostStats>)> getMyPosts({
  int limit = 50,
  int offset = 0,
}) async {
  final response = await dio.get('/me/posts', queryParameters: {
    'limit': limit,
    'offset': offset,
  });
  return _parsePostList(response.data as List);
}

Future<(List<Post>, Map<String, PostStats>)> getDrafts() async {
  final response = await dio.get('/me/drafts');
  return _parsePostList(response.data as List);
}

Future<List<DeletedPostSummary>> getDeletedPosts() async {
  final response = await dio.get('/me/posts/deleted');
  return (response.data as List)
      .map((e) => DeletedPostSummary.fromJson(e as Map<String, dynamic>))
      .toList();
}

(List<Post>, Map<String, PostStats>) _parsePostList(List<dynamic> data) {
  final posts = <Post>[];
  final stats = <String, PostStats>{};
  for (final item in data) {
    final json = item as Map<String, dynamic>;
    final post = Post.fromJson(json);
    posts.add(post);
    stats[post.id] = PostStats.fromPostJson(json);
  }
  return (posts, stats);
}
