import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../api/me_api.dart' as me_api;
import '../../models/post.dart';
import 'post_stats_provider.dart';

class MePostsNotifier extends AsyncNotifier<List<Post>> {
  @override
  Future<List<Post>> build() async {
    final (posts, stats) = await me_api.getMyPosts();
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
}

final mePostsProvider =
    AsyncNotifierProvider<MePostsNotifier, List<Post>>(MePostsNotifier.new, name: 'mePosts');
