import 'package:geo_social/core/models/post.dart';
import 'package:geo_social/core/models/post_stats.dart';
import 'package:geo_social/core/models/post_type.dart';
import 'package:geo_social/core/models/visibility.dart';
import 'package:geo_social/core/network/client.dart';

Future<(Post, PostStats)> getPost({
  required String id,
  required double lat,
  required double lng,
}) async {
  final response = await dio.get(
    '/posts/$id',
    queryParameters: {'lat': lat, 'lng': lng},
  );
  final json = response.data as Map<String, dynamic>;
  return (Post.fromJson(json), PostStats.fromPostJson(json));
}

Future<String> createPost({
  required String body,
  required double lat,
  required double lng,
  PostType postType = PostType.textOnly,
  Visibility visibility = Visibility.public,
  String? imageKey,
  bool publish = true,
}) async {
  final response = await dio.post(
    '/posts',
    data: {
      'body': body,
      'lat': lat,
      'lng': lng,
      'post_type': postType.toJson(),
      'visibility': visibility.toJson(),
      'image_key': ?imageKey,
      'publish': publish,
    },
  );
  return response.data['id'] as String;
}

Future<(List<Post>, Map<String, PostStats>)> getPostsByIds(
  List<String> ids, {
  required double lat,
  required double lng,
}) async {
  final response = await dio.post(
    '/posts/by-ids',
    data: {'ids': ids, 'lat': lat, 'lng': lng},
  );
  return _parsePostList(
    (response.data as Map<String, dynamic>)['posts'] as List,
  );
}

// EditPostRequest is spec'd as {body?, visibility?} only — there is no field
// to clear an existing image via edit, so that capability from the old
// contract has been dropped rather than guessed at.
Future<void> editPost(String id, {String? body, Visibility? visibility}) =>
    dio.patch(
      '/posts/$id',
      data: {'body': ?body, 'visibility': ?visibility?.toJson()},
    );

Future<void> deletePost(String id) => dio.delete('/posts/$id');

Future<String> publishPost(String id) async {
  final response = await dio.post('/posts/$id/publish');
  return response.data['id'] as String;
}

Future<void> restorePost(String id) => dio.post('/posts/$id/restore');

Future<void> permanentDeletePost(String id) =>
    dio.delete('/posts/$id/permanent');

Future<void> vote({required String id, required String direction}) =>
    dio.post('/posts/$id/vote', data: {'direction': direction});

Future<void> removeVote(String id) => dio.delete('/posts/$id/vote');

Future<List<PostStats>> getStats(List<String> ids) async {
  final response = await dio.get(
    '/posts/stats',
    queryParameters: {'ids': ids.join(',')},
  );
  return (response.data as List)
      .map((e) => PostStats.fromJson(e as Map<String, dynamic>))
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
