import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../api/posts_api.dart' as posts_api;
import '../models/post_stats.dart';

class PostStatsNotifier extends Notifier<PostStats?> {
  PostStatsNotifier(this._postId);
  final String _postId;

  @override
  PostStats? build() => null;

  void seed(PostStats stats) {
    state = stats;
  }

  Future<void> vote(String direction) async {
    final current = state;
    if (current == null) return;

    final removing = current.userVote == direction;
    final delta = removing
        ? (direction == 'up' ? -1 : 1)
        : current.userVote == null
            ? (direction == 'up' ? 1 : -1)
            : (direction == 'up' ? 2 : -2);
    final optimistic = current.copyWith(
      userVote: removing ? null : direction,
      optimisticVote: current.optimisticVote + delta,
    );

    state = optimistic;

    try {
      if (removing) {
        await posts_api.removeVote(_postId);
      } else {
        await posts_api.vote(id: _postId, direction: direction);
      }
    } catch (_) {
      state = current;
    }
  }
}

final postStatsProvider =
    NotifierProvider.family<PostStatsNotifier, PostStats?, String>(
  (postId) => PostStatsNotifier(postId),
);

Future<void> refreshStats(List<String> ids, WidgetRef ref) async {
  final statsList = await posts_api.getStats(ids);
  for (final stats in statsList) {
    ref.read(postStatsProvider(stats.postId).notifier).seed(stats);
  }
}
