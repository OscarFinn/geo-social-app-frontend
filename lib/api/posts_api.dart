import '../models/discovery_cell.dart';
import '../models/post.dart';
import '../utils/h3_utils.dart';
import '../models/post_point.dart';
import '../models/post_stats.dart';
import '../models/post_type.dart';
import '../models/visibility.dart';
import 'client.dart';


Future<({List<DiscoveryCell> clusters, DateTime snapshotAt})> getDiscovery({
  required double lat,
  required double lng,
  String? from,
  String? to,
  List<int>? months,
}) async {
  final response = await dio.get('/posts/discovery', queryParameters: {
    'lat': lat,
    'lng': lng,
    if (from != null) 'from': from,
    if (to != null) 'to': to,
    if (months != null) 'months': months.join(','),
  });
  final data = response.data as Map<String, dynamic>;
  return (
    clusters: (data['clusters'] as List).map((e) {
      final m = e as Map<String, dynamic>;
      final cellId = m['cell_id'] as String;
      final center = cellCenter(cellId);
      return DiscoveryCell(
        cellId: cellId,
        postCount: m['post_count'] as int,
        friendCount: m['friend_count'] as int,
        lat: center.latitude,
        lng: center.longitude,
      );
    }).toList(),
    snapshotAt: DateTime.parse(data['snapshot_at'] as String),
  );
}

Future<({List<DiscoveryCell> changed, List<String> removedCellIds, DateTime snapshotAt})>
    getDiscoveryChanged({
  required double lat,
  required double lng,
  required double prevLat,
  required double prevLng,
  required DateTime since,
  String? from,
  String? to,
  List<int>? months,
}) async {
  final response = await dio.get('/posts/discovery/changed', queryParameters: {
    'lat': lat,
    'lng': lng,
    'prev_lat': prevLat,
    'prev_lng': prevLng,
    'since': since.toUtc().toIso8601String(),
    if (from != null) 'from': from,
    if (to != null) 'to': to,
    if (months != null) 'months': months.join(','),
  });
  final data = response.data as Map<String, dynamic>;
  return (
    changed: (data['changed'] as List).map((e) {
      final m = e as Map<String, dynamic>;
      final cellId = m['cell_id'] as String;
      final center = cellCenter(cellId);
      return DiscoveryCell(
        cellId: cellId,
        postCount: m['post_count'] as int,
        friendCount: m['friend_count'] as int,
        lat: center.latitude,
        lng: center.longitude,
      );
    }).toList(),
    removedCellIds: (data['removed_cell_ids'] as List).cast<String>(),
    snapshotAt: DateTime.parse(data['snapshot_at'] as String),
  );
}

Future<(List<Post>, Map<String, PostStats>, String?)> getFeed({
  required String cell,
  required int resolution,
  required double lat,
  required double lng,
  String sort = 'score',
  int limit = 50,
  String? cursor,
  String? from,
  String? to,
  List<int>? months,
  bool friendsOnly = false,
}) async {
  final response = await dio.get('/posts/feed', queryParameters: {
    'cell': cell,
    'resolution': resolution,
    'lat': lat,
    'lng': lng,
    'sort': sort,
    'limit': limit,
    if (cursor != null) 'cursor': cursor,
    if (from != null) 'from': from,
    if (to != null) 'to': to,
    if (months != null) 'months': months.join(','),
    if (friendsOnly) 'friends_only': true,
  });
  final data = response.data as Map<String, dynamic>;
  final (posts, stats) = _parsePostList(data['posts'] as List);
  return (posts, stats, data['next_cursor'] as String?);
}

Future<(Post, PostStats)> getPost({
  required String id,
  required double lat,
  required double lng,
}) async {
  final response = await dio.get('/posts/$id', queryParameters: {
    'lat': lat,
    'lng': lng,
  });
  final json = response.data as Map<String, dynamic>;
  return (Post.fromJson(json), PostStats.fromPostJson(json));
}

Future<String> createPost({
  required String body,
  required double lat,
  required double lng,
  PostType postType = PostType.textOnly,
  Visibility visibility = Visibility.public,
  String? imageUrl,
  bool publish = true,
}) async {
  final response = await dio.post('/posts', data: {
    'body': body,
    'lat': lat,
    'lng': lng,
    'post_type': postType.toJson(),
    'visibility': visibility.toJson(),
    if (imageUrl != null) 'image_url': imageUrl,
    'publish': publish,
  });
  return response.data['id'] as String;
}

Future<(List<Post>, Map<String, PostStats>)> getPostsByIds(
  List<String> ids, {
  required double lat,
  required double lng,
}) async {
  final response = await dio.post('/posts/by-ids', data: {
    'ids': ids,
    'lat': lat,
    'lng': lng,
  });
  return _parsePostList(
      (response.data as Map<String, dynamic>)['posts'] as List);
}

Future<void> editPost(String id, {String? body, Visibility? visibility}) =>
    dio.patch('/posts/$id', data: {
      if (body != null) 'body': body,
      if (visibility != null) 'visibility': visibility.toJson(),
    });

Future<void> deletePost(String id) =>
    dio.delete('/posts/$id');

Future<String> publishPost(String id) async {
  final response = await dio.post('/posts/$id/publish');
  return response.data['id'] as String;
}

Future<void> restorePost(String id) =>
    dio.post('/posts/$id/restore');

Future<void> permanentDeletePost(String id) =>
    dio.delete('/posts/$id/permanent');

Future<void> vote({required String id, required String direction}) =>
    dio.post('/posts/$id/vote', data: {'direction': direction});

Future<void> removeVote(String id) =>
    dio.delete('/posts/$id/vote');

Future<List<PostStats>> getStats(List<String> ids) async {
  final response = await dio.get('/posts/stats', queryParameters: {
    'ids': ids.join(','),
  });
  return (response.data as List)
      .map((e) => PostStats.fromJson(e as Map<String, dynamic>))
      .toList();
}

Future<({
  int addedCount,
  List<String> statsChanged,
  DateTime nextSince,
})> getFeedChanged({
  required String cell,
  required int resolution,
  required double lat,
  required double lng,
  required DateTime since,
}) async {
  final response = await dio.get('/posts/feed/changed', queryParameters: {
    'cell': cell,
    'resolution': resolution,
    'lat': lat,
    'lng': lng,
    'since': since.toUtc().toIso8601String(),
  });
  final data = response.data as Map<String, dynamic>;
  return (
    addedCount: data['added_count'] as int,
    statsChanged: (data['stats_changed'] as List).cast<String>(),
    nextSince: DateTime.parse(data['next_since'] as String),
  );
}

Future<({List<PostPoint> points, DateTime snapshotAt})> getPoints({
  required double lat,
  required double lng,
  String? from,
  String? to,
  List<int>? months,
  bool friendsOnly = false,
}) async {
  final response = await dio.get('/posts/points', queryParameters: {
    'lat': lat,
    'lng': lng,
    if (from != null) 'from': from,
    if (to != null) 'to': to,
    if (months != null) 'months': months.join(','),
    if (friendsOnly) 'friends_only': true,
  });
  final data = response.data as Map<String, dynamic>;
  return (
    points: (data['points'] as List)
        .map((e) => PostPoint.fromJson(e as Map<String, dynamic>))
        .toList(),
    snapshotAt: DateTime.parse(data['snapshot_at'] as String),
  );
}

Future<({List<({String id, int score})> stats, DateTime snapshotAt})> getPointsStats({
  required double lat,
  required double lng,
  required DateTime since,
  String? from,
  String? to,
  List<int>? months,
  bool friendsOnly = false,
}) async {
  final response = await dio.get('/posts/points/stats', queryParameters: {
    'lat': lat,
    'lng': lng,
    'since': since.toUtc().toIso8601String(),
    if (from != null) 'from': from,
    if (to != null) 'to': to,
    if (months != null) 'months': months.join(','),
    if (friendsOnly) 'friends_only': true,
  });
  final data = response.data as Map<String, dynamic>;
  return (
    stats: (data['stats'] as List).map((e) {
      final m = e as Map<String, dynamic>;
      return (id: m['id'] as String, score: m['score'] as int);
    }).toList(),
    snapshotAt: DateTime.parse(data['snapshot_at'] as String),
  );
}

Future<({List<PostPoint> upserts, List<String> removedIds, DateTime snapshotAt})>
    getPointsChanged({
  required double lat,
  required double lng,
  required double prevLat,
  required double prevLng,
  required DateTime since,
  String? from,
  String? to,
  List<int>? months,
  bool friendsOnly = false,
}) async {
  final response =
      await dio.get('/posts/points/changed', queryParameters: {
    'lat': lat,
    'lng': lng,
    'prev_lat': prevLat,
    'prev_lng': prevLng,
    'since': since.toUtc().toIso8601String(),
    if (from != null) 'from': from,
    if (to != null) 'to': to,
    if (months != null) 'months': months.join(','),
    if (friendsOnly) 'friends_only': true,
  });
  final data = response.data as Map<String, dynamic>;
  return (
    upserts: (data['upserts'] as List)
        .map((e) => PostPoint.fromJson(e as Map<String, dynamic>))
        .toList(),
    removedIds: (data['removed_ids'] as List).cast<String>(),
    snapshotAt: DateTime.parse(data['snapshot_at'] as String),
  );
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
