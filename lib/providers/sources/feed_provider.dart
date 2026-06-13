import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../api/posts_api.dart' as posts_api;
import '../../models/filter_state.dart';
import '../../models/post.dart';
import '../../models/post_stats.dart';
import 'post_stats_provider.dart';

typedef FeedKey = ({
  String cell,
  int resolution,
  double lat,
  double lng,
  FilterState filter,
});

class FeedState {
  const FeedState({
    this.posts = const [],
    this.isInitialLoading = false,
    this.newPostsAvailable = 0,
    this.nextCursor,
    this.error,
  });

  final List<Post> posts;
  final bool isInitialLoading;
  final int newPostsAvailable;
  final String? nextCursor;

  // Set only when the initial load failed. copyWith preserves it; success
  // paths build a fresh FeedState so it clears.
  final Object? error;

  FeedState copyWith({
    List<Post>? posts,
    bool? isInitialLoading,
    int? newPostsAvailable,
    String? nextCursor,
  }) =>
      FeedState(
        posts: posts ?? this.posts,
        isInitialLoading: isInitialLoading ?? this.isInitialLoading,
        newPostsAvailable: newPostsAvailable ?? this.newPostsAvailable,
        nextCursor: nextCursor ?? this.nextCursor,
        error: error,
      );
}

abstract class FeedApi {
  Future<(List<Post>, Map<String, PostStats>, String?)> getFeed({
    required String cell,
    required int resolution,
    required double lat,
    required double lng,
    required FilterState filter,
    int limit = 50,
    String? cursor,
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

class _HttpFeedApi implements FeedApi {
  @override
  Future<(List<Post>, Map<String, PostStats>, String?)> getFeed({
    required String cell,
    required int resolution,
    required double lat,
    required double lng,
    required FilterState filter,
    int limit = 50,
    String? cursor,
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
        cursor: cursor,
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

final feedApiProvider = Provider<FeedApi>((ref) => _HttpFeedApi(), name: 'feedApi');

class FeedNotifier extends Notifier<FeedState> {
  FeedNotifier(this._key);
  final FeedKey _key;
  DateTime _nextSince = DateTime.now().toUtc();

  // True once this provider is disposed — guards state writes from in-flight
  // async work that resolves after the panel closes.
  bool _disposed = false;

  // The in-flight initial load. Exposed via [whenLoaded] so callers/tests can
  // await first data (the sync Notifier has no AsyncNotifier `.future`).
  Future<void>? _loadFuture;

  // A freshly-created post to keep pinned at index 0. When the background load
  // returns, this post is filtered out of the server results and prepended, so
  // it shows instantly and never duplicates or re-renders.
  Post? _seededPost;

  @override
  FeedState build() {
    ref.onDispose(() => _disposed = true);
    _loadFuture = _load();
    return const FeedState(isInitialLoading: true);
  }

  // Completes when the initial load settles (success or error).
  Future<void> get whenLoaded => _loadFuture ?? Future.value();

  Future<void> _load() async {
    try {
      final (posts, stats, nextCursor) = await ref.read(feedApiProvider).getFeed(
            cell: _key.cell,
            resolution: _key.resolution,
            lat: _key.lat,
            lng: _key.lng,
            filter: _key.filter,
          );
      _seedStats(stats);
      _nextSince = DateTime.now().toUtc();

      final seeded = _seededPost;
      final merged = seeded == null
          ? posts
          : [seeded, ...posts.where((p) => p.id != seeded.id)];
      _set(FeedState(posts: merged, nextCursor: nextCursor));
    } catch (e) {
      _set(FeedState(posts: state.posts, error: e));
    }
  }

  // Optimistically insert a just-created post at the front. Seeds zero stats so
  // the action bar renders immediately, and pins the post for the load merge.
  void prepend(Post post) {
    _seededPost = post;
    ref.read(postStatsProvider(post.id).notifier).seed(
          PostStats(
            postId: post.id,
            upvotes: 0,
            downvotes: 0,
            commentCount: 0,
          ),
        );
    _set(state.copyWith(
      posts: [post, ...state.posts.where((p) => p.id != post.id)],
    ));
  }

  Future<void> poll() async {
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

    _set(state.copyWith(
      newPostsAvailable: state.newPostsAvailable + result.addedCount,
    ));
  }

  Future<void> refresh() async {
    final (posts, stats, nextCursor) = await ref.read(feedApiProvider).getFeed(
          cell: _key.cell,
          resolution: _key.resolution,
          lat: _key.lat,
          lng: _key.lng,
          filter: _key.filter,
        );
    _seedStats(stats);
    _nextSince = DateTime.now().toUtc();
    _seededPost = null;
    _set(FeedState(posts: posts, nextCursor: nextCursor));
  }

  void removePost(String postId) {
    _set(state.copyWith(
      posts: state.posts.where((p) => p.id != postId).toList(),
    ));
  }

  void updatePost(Post updated) {
    final posts = state.posts;
    final idx = posts.indexWhere((p) => p.id == updated.id);
    if (idx < 0) return;
    if (identical(posts[idx], updated)) return;
    final next = [...posts];
    next[idx] = updated;
    _set(state.copyWith(posts: next));
  }

  void _set(FeedState next) {
    if (!_disposed) state = next;
  }

  void _seedStats(Map<String, PostStats> stats) {
    for (final entry in stats.entries) {
      ref.read(postStatsProvider(entry.key).notifier).seed(entry.value);
    }
  }
}

final feedProvider =
    NotifierProvider.family<FeedNotifier, FeedState, FeedKey>(
  (key) => FeedNotifier(key),
  name: 'feed',
);
