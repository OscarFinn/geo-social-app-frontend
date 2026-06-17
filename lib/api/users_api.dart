import 'package:geo_social/core/models/post.dart';
import 'package:geo_social/core/models/post_stats.dart';
import '../models/user_card.dart';
import '../models/user_profile.dart';
import 'package:geo_social/core/network/client.dart';

Future<List<UserCard>> searchUsers(String q) async {
  final response = await dio.get('/users/search', queryParameters: {'q': q});
  return (response.data as List)
      .map((e) => UserCard.fromJson(e as Map<String, dynamic>))
      .toList();
}

Future<UserProfile> getUser(String id) async {
  final response = await dio.get('/users/$id');
  return UserProfile.fromJson(response.data as Map<String, dynamic>);
}

Future<(List<Post>, Map<String, PostStats>)> getUserPosts(
  String id, {
  required double lat,
  required double lng,
  int limit = 50,
  int offset = 0,
}) async {
  final response = await dio.get('/users/$id/posts', queryParameters: {
    'lat': lat,
    'lng': lng,
    'limit': limit,
    'offset': offset,
  });
  return _parsePostList(response.data as List);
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
