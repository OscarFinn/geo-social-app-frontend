import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:geo_social/core/models/post_stats.dart';

/// Vote/stats calls [PostStatsNotifier] and [refreshStats] need from the
/// posts backend. The real implementation lives in `features/posts` (it
/// delegates to `posts_api`) and is wired in via [postStatsApiProvider]'s
/// override in `app/main.dart` — this keeps `core/` free of a `features/`
/// import.
abstract class PostStatsApi {
  Future<void> vote({required String id, required String direction});
  Future<void> removeVote(String id);
  Future<List<PostStats>> getStats(List<String> ids);
}

final postStatsApiProvider = Provider<PostStatsApi>(
  (ref) => throw UnimplementedError(
    'postStatsApiProvider has no default — override it with the real '
    'implementation (see app/main.dart)',
  ),
  name: 'postStatsApi',
);

class PostStatsNotifier extends Notifier<PostStats?> {
  PostStatsNotifier(this._postId);
  final String _postId;

  @override
  PostStats? build() => null;

  void seed(PostStats stats) {
    state = stats;
  }

  Future<void> vote(String direction) {
    final current = state;
    if (current == null) return Future.value();

    final removing = current.userVote == direction;
    final delta = removing
        ? (direction == 'up' ? -1 : 1)
        : current.userVote == null
        ? (direction == 'up' ? 1 : -1)
        : (direction == 'up' ? 2 : -2);

    state = current.copyWith(
      userVote: removing ? null : direction,
      optimisticVote: current.optimisticVote + delta,
    );

    return _callApi(direction, removing, current);
  }

  Future<void> _callApi(
    String direction,
    bool removing,
    PostStats previous,
  ) async {
    try {
      final api = ref.read(postStatsApiProvider);
      if (removing) {
        await api.removeVote(_postId);
      } else {
        await api.vote(id: _postId, direction: direction);
      }
    } catch (_) {
      state = previous;
    }
  }
}

final postStatsProvider =
    NotifierProvider.family<PostStatsNotifier, PostStats?, String>(
      (postId) => PostStatsNotifier(postId),
      name: 'postStats',
    );

Future<void> refreshStats(List<String> ids, WidgetRef ref) async {
  final statsList = await ref.read(postStatsApiProvider).getStats(ids);
  for (final stats in statsList) {
    ref.read(postStatsProvider(stats.postId).notifier).seed(stats);
  }
}
