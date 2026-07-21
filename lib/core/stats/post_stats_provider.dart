import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../features/posts/posts_api.dart'
    as posts_api; // seam: core→posts; vote/stats should be abstracted behind an interface
import 'package:geo_social/core/models/post_stats.dart';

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
      if (removing) {
        await posts_api.removeVote(_postId);
      } else {
        await posts_api.vote(id: _postId, direction: direction);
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
  final statsList = await posts_api.getStats(ids);
  for (final stats in statsList) {
    ref.read(postStatsProvider(stats.postId).notifier).seed(stats);
  }
}
