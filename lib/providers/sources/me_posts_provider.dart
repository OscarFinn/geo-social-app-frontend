import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../api/me_api.dart' as me_api;
import 'package:geo_social/core/models/post.dart';
import 'package:geo_social/core/models/post_stats.dart';
import 'package:geo_social/core/stats/post_stats_provider.dart';

abstract class MePostsApi {
  Future<(List<Post>, Map<String, PostStats>)> getMyPosts();
}

class _HttpMePostsApi implements MePostsApi {
  @override
  Future<(List<Post>, Map<String, PostStats>)> getMyPosts() =>
      me_api.getMyPosts();
}

final mePostsApiProvider = Provider<MePostsApi>(
  (ref) => _HttpMePostsApi(),
  name: 'mePostsApi',
);

class MePostsNotifier extends AsyncNotifier<List<Post>> {
  @override
  Future<List<Post>> build() async {
    final (posts, stats) = await ref.read(mePostsApiProvider).getMyPosts();
    for (final entry in stats.entries) {
      ref.read(postStatsProvider(entry.key).notifier).seed(entry.value);
    }
    return posts;
  }

  void removePost(String postId) {
    final current = state.value;
    if (current == null) return;
    state = AsyncValue.data(
      current.where((p) => p.id != postId).toList(),
    );
  }

  void updatePost(Post updated) {
    final current = state.value;
    if (current == null) return;
    final idx = current.indexWhere((p) => p.id == updated.id);
    if (idx < 0) return;
    if (identical(current[idx], updated)) return;
    final next = [...current];
    next[idx] = updated;
    state = AsyncValue.data(next);
  }
}

final mePostsProvider =
    AsyncNotifierProvider<MePostsNotifier, List<Post>>(MePostsNotifier.new, name: 'mePosts');
