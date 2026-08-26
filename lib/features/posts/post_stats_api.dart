import 'package:geo_social/core/models/post_stats.dart';
import 'package:geo_social/core/stats/post_stats_provider.dart';

import 'posts_api.dart' as posts_api;

/// [PostStatsApi] backed by the real `/posts` vote/stats endpoints — the
/// implementation `app/main.dart` overrides [postStatsApiProvider] with, so
/// `core/stats` never has to import `features/`.
class HttpPostStatsApi implements PostStatsApi {
  @override
  Future<void> vote({required String id, required String direction}) =>
      posts_api.vote(id: id, direction: direction);

  @override
  Future<void> removeVote(String id) => posts_api.removeVote(id);

  @override
  Future<List<PostStats>> getStats(List<String> ids) => posts_api.getStats(ids);
}
