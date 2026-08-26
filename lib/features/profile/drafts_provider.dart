import 'package:flutter_riverpod/flutter_riverpod.dart';

import './me_api.dart' as me_api;
// seam: profile→posts — publish/delete are posts vocabulary.
import '../posts/posts_api.dart' as posts_api;
import 'package:geo_social/core/models/post.dart';
import 'package:geo_social/core/models/post_stats.dart';
import './me_posts_provider.dart';
import 'package:geo_social/core/stats/post_stats_provider.dart';

abstract class DraftsApi {
  Future<(List<Post>, Map<String, PostStats>)> getDrafts();
  Future<String> publishPost(String id);
  Future<void> deletePost(String id);
}

class _HttpDraftsApi implements DraftsApi {
  @override
  Future<(List<Post>, Map<String, PostStats>)> getDrafts() =>
      me_api.getDrafts();

  @override
  Future<String> publishPost(String id) => posts_api.publishPost(id);

  @override
  Future<void> deletePost(String id) => posts_api.deletePost(id);
}

final draftsApiProvider = Provider<DraftsApi>(
  (ref) => _HttpDraftsApi(),
  name: 'draftsApi',
);

class DraftsNotifier extends AsyncNotifier<List<Post>> {
  @override
  Future<List<Post>> build() async {
    final (posts, stats) = await ref.read(draftsApiProvider).getDrafts();
    _seedStats(stats);
    return posts;
  }

  Future<void> publish(String id) async {
    await ref.read(draftsApiProvider).publishPost(id);
    final current = state.value;
    if (current != null) {
      state = AsyncValue.data(current.where((p) => p.id != id).toList());
    }
    ref.invalidate(mePostsProvider);
  }

  void updateDraft(Post updated) {
    final current = state.value;
    if (current == null) return;
    final idx = current.indexWhere((p) => p.id == updated.id);
    if (idx < 0) return;
    if (identical(current[idx], updated)) return;
    final next = [...current];
    next[idx] = updated;
    state = AsyncValue.data(next);
  }

  Future<void> delete(String id) async {
    await ref.read(draftsApiProvider).deletePost(id);
    removeDraft(id);
  }

  void removeDraft(String id) {
    final current = state.value;
    if (current == null) return;
    state = AsyncValue.data(current.where((p) => p.id != id).toList());
  }

  void _seedStats(Map<String, PostStats> stats) {
    for (final entry in stats.entries) {
      ref.read(postStatsProvider(entry.key).notifier).seed(entry.value);
    }
  }
}

final draftsProvider =
    AsyncNotifierProvider.autoDispose<DraftsNotifier, List<Post>>(
      DraftsNotifier.new,
      name: 'drafts',
    );
