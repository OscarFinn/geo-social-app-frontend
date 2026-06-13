import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../api/posts_api.dart' as posts_api;
import '../../models/post.dart';
import '../../models/post_stats.dart';
import 'post_stats_provider.dart';

/// The server caps `/posts/by-ids` at 50 ids per request; callers must not
/// exceed it. Larger clusters show their top-ranked 50 (members are sorted
/// seed-first); pagination / "load more" is a follow-up.
const kPostsByIdsLimit = 50;

abstract class ClusterPostsApi {
  Future<(List<Post>, Map<String, PostStats>)> getPostsByIds(
    List<String> ids, {
    required double lat,
    required double lng,
  });
}

class _HttpClusterPostsApi implements ClusterPostsApi {
  @override
  Future<(List<Post>, Map<String, PostStats>)> getPostsByIds(
    List<String> ids, {
    required double lat,
    required double lng,
  }) =>
      posts_api.getPostsByIds(ids, lat: lat, lng: lng);
}

final clusterPostsApiProvider = Provider<ClusterPostsApi>(
  (ref) => _HttpClusterPostsApi(),
  name: 'clusterPostsApi',
);

class ClusterPostsNotifier extends AsyncNotifier<List<Post>> {
  @override
  Future<List<Post>> build() async => const [];

  Future<void> load({
    required List<String> ids,
    required double lat,
    required double lng,
  }) async {
    if (ids.isEmpty) {
      state = const AsyncValue.data([]);
      return;
    }
    state = const AsyncValue.loading();
    final (posts, stats) = await ref
        .read(clusterPostsApiProvider)
        .getPostsByIds(ids, lat: lat, lng: lng);
    for (final entry in stats.entries) {
      ref.read(postStatsProvider(entry.key).notifier).seed(entry.value);
    }
    state = AsyncValue.data(posts);
  }
}

final clusterPostsProvider =
    AsyncNotifierProvider.autoDispose<ClusterPostsNotifier, List<Post>>(
  ClusterPostsNotifier.new,
  name: 'clusterPosts',
);
