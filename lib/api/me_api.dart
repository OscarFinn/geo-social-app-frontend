import '../models/deleted_post_summary.dart';
import '../models/post.dart';
import '../models/post_stats.dart';
import 'client.dart';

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
