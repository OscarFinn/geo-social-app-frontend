import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../api/posts_api.dart' as posts_api;
import '../models/filter_state.dart';
import '../models/post.dart';
import '../models/post_stats.dart';
import 'post_stats_provider.dart';

typedef FeedKey = ({
  String cell,
  int resolution,
  double lat,
  double lng,
  FilterState filter,
});

class FeedState {
  const FeedState({required this.posts, this.addedCount = 0});
  final List<Post> posts;
  final int addedCount;

  FeedState copyWith({List<Post>? posts, int? addedCount}) => FeedState(
        posts: posts ?? this.posts,
        addedCount: addedCount ?? this.addedCount,
      );
}

abstract class FeedApi {
  Future<(List<Post>, Map<String, PostStats>)> getFeed({
    required String cell,
    required int resolution,
    required double lat,
    required double lng,
    required FilterState filter,
    int limit = 50,
    int offset = 0,
  });

  Future<({int addedCount, List<String> statsChanged, DateTime nextSince})>
      getFeedChanged({
    required String cell,
    required int resolution,
    required double lat,
    required double lng,
    required DateTime since,
  });

  Future<List<PostStats>> getStats(List<String> ids);
}

class _RealFeedApi implements FeedApi {
  @override
  Future<(List<Post>, Map<String, PostStats>)> getFeed({
    required String cell,
    required int resolution,
    required double lat,
    required double lng,
    required FilterState filter,
    int limit = 50,
    int offset = 0,
  }) =>
      posts_api.getFeed(
        cell: cell,
        resolution: resolution,
        lat: lat,
        lng: lng,
        sort: filter.sort,
        from: filter.from,
        months: filter.months,
        limit: limit,
        offset: offset,
      );

  @override
  Future<({int addedCount, List<String> statsChanged, DateTime nextSince})>
      getFeedChanged({
    required String cell,
    required int resolution,
    required double lat,
    required double lng,
    required DateTime since,
  }) =>
          posts_api.getFeedChanged(
            cell: cell,
            resolution: resolution,
            lat: lat,
            lng: lng,
            since: since,
          );

  @override
  Future<List<PostStats>> getStats(List<String> ids) =>
      posts_api.getStats(ids);
}

final feedApiProvider = Provider<FeedApi>((ref) => _RealFeedApi());

class FeedNotifier extends AsyncNotifier<FeedState> {
  FeedNotifier(this._key);
  final FeedKey _key;
  DateTime _nextSince = DateTime.now().toUtc();

  @override
  Future<FeedState> build() async {
    final (posts, stats) = await ref.read(feedApiProvider).getFeed(
          cell: _key.cell,
          resolution: _key.resolution,
          lat: _key.lat,
          lng: _key.lng,
          filter: _key.filter,
        );
    _seedStats(stats);
    _nextSince = DateTime.now().toUtc();
    return FeedState(posts: posts);
  }

  Future<void> poll() async {
    final current = state.value;
    if (current == null) return;

    final result = await ref.read(feedApiProvider).getFeedChanged(
          cell: _key.cell,
          resolution: _key.resolution,
          lat: _key.lat,
          lng: _key.lng,
          since: _nextSince,
        );

    _nextSince = result.nextSince;

    if (result.statsChanged.isNotEmpty) {
      final updatedStats =
          await ref.read(feedApiProvider).getStats(result.statsChanged);
      for (final s in updatedStats) {
        ref.read(postStatsProvider(s.postId).notifier).seed(s);
      }
    }

    state = AsyncValue.data(
      current.copyWith(addedCount: current.addedCount + result.addedCount),
    );
  }

  Future<void> refresh() async {
    final (posts, stats) = await ref.read(feedApiProvider).getFeed(
          cell: _key.cell,
          resolution: _key.resolution,
          lat: _key.lat,
          lng: _key.lng,
          filter: _key.filter,
        );
    _seedStats(stats);
    _nextSince = DateTime.now().toUtc();
    state = AsyncValue.data(FeedState(posts: posts));
  }

  void removePost(String postId) {
    final current = state.value;
    if (current == null) return;
    state = AsyncValue.data(
      current.copyWith(
        posts: current.posts.where((p) => p.id != postId).toList(),
      ),
    );
  }

  void _seedStats(Map<String, PostStats> stats) {
    for (final entry in stats.entries) {
      ref.read(postStatsProvider(entry.key).notifier).seed(entry.value);
    }
  }
}

final feedProvider =
    AsyncNotifierProvider.family<FeedNotifier, FeedState, FeedKey>(
  (key) => FeedNotifier(key),
);
