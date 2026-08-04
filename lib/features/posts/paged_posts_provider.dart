import 'package:flutter_riverpod/flutter_riverpod.dart';

import './posts_api.dart' as posts_api;
import 'package:geo_social/core/models/post.dart';
import 'package:geo_social/core/models/post_stats.dart';
import 'package:geo_social/core/stats/post_stats_provider.dart';

/// The server caps `/posts/by-ids` at 50 ids per request.
const kPostsByIdsLimit = 50;

// ── API abstraction ───────────────────────────────────────────────────────────

abstract class PagedPostsApi {
  Future<(List<Post>, Map<String, PostStats>)> getPostsByIds(
    List<String> ids, {
    required double lat,
    required double lng,
  });
}

class _HttpPagedPostsApi implements PagedPostsApi {
  @override
  Future<(List<Post>, Map<String, PostStats>)> getPostsByIds(
    List<String> ids, {
    required double lat,
    required double lng,
  }) => posts_api.getPostsByIds(ids, lat: lat, lng: lng);
}

final pagedPostsApiProvider = Provider<PagedPostsApi>(
  (ref) => _HttpPagedPostsApi(),
  name: 'clusterPostsApi',
);

// ── State ─────────────────────────────────────────────────────────────────────

class PagedPostsState {
  const PagedPostsState({
    required this.posts,
    required this.totalCount,
    this.loadedIdCount = 0,
    this.isLoadingMore = false,
  });

  final List<Post> posts;

  /// Total number of members in this cluster (length of the full id list).
  final int totalCount;

  /// How many member ids have been requested so far — the paging cursor.
  /// Not derivable from [posts]: an id can resolve to no post (deleted, or no
  /// longer visible to this viewer), and counting posts would re-request that
  /// id's window forever.
  final int loadedIdCount;

  /// True while a [PagedPostsNotifier.loadMore] request is in flight.
  final bool isLoadingMore;

  bool get hasMore => loadedIdCount < totalCount;

  PagedPostsState copyWith({
    List<Post>? posts,
    int? totalCount,
    int? loadedIdCount,
    bool? isLoadingMore,
  }) => PagedPostsState(
    posts: posts ?? this.posts,
    totalCount: totalCount ?? this.totalCount,
    loadedIdCount: loadedIdCount ?? this.loadedIdCount,
    isLoadingMore: isLoadingMore ?? this.isLoadingMore,
  );
}

// ── Notifier ──────────────────────────────────────────────────────────────────

class PagedPostsNotifier extends AsyncNotifier<PagedPostsState> {
  List<String> _allMemberIds = const [];
  double _lat = 0;
  double _lng = 0;

  @override
  Future<PagedPostsState> build() async =>
      const PagedPostsState(posts: [], totalCount: 0);

  /// Load the first page of [allMemberIds]. Stores the full list for later
  /// [loadMore] calls; only the first [kPostsByIdsLimit] ids are fetched now.
  Future<void> load({
    required List<String> allMemberIds,
    required double lat,
    required double lng,
  }) async {
    _allMemberIds = allMemberIds;
    _lat = lat;
    _lng = lng;

    if (allMemberIds.isEmpty) {
      state = const AsyncValue.data(PagedPostsState(posts: [], totalCount: 0));
      return;
    }

    state = const AsyncValue.loading();
    final batch = allMemberIds.take(kPostsByIdsLimit).toList();
    final (posts, stats) = await ref
        .read(pagedPostsApiProvider)
        .getPostsByIds(batch, lat: lat, lng: lng);
    _seedStats(stats);
    state = AsyncValue.data(
      PagedPostsState(
        posts: _inRequestOrder(batch, posts),
        totalCount: allMemberIds.length,
        loadedIdCount: batch.length,
      ),
    );
  }

  /// Append the next [kPostsByIdsLimit] members. No-op when [hasMore] is false
  /// or a load is already in progress.
  Future<void> loadMore() async {
    final current = state.value;
    if (current == null || !current.hasMore || current.isLoadingMore) return;

    state = AsyncValue.data(current.copyWith(isLoadingMore: true));

    final nextBatch = _allMemberIds
        .skip(current.loadedIdCount)
        .take(kPostsByIdsLimit)
        .toList();
    final (newPosts, stats) = await ref
        .read(pagedPostsApiProvider)
        .getPostsByIds(nextBatch, lat: _lat, lng: _lng);
    _seedStats(stats);

    final refreshed = state.value ?? current;
    state = AsyncValue.data(
      PagedPostsState(
        posts: [...refreshed.posts, ..._inRequestOrder(nextBatch, newPosts)],
        totalCount: _allMemberIds.length,
        loadedIdCount: current.loadedIdCount + nextBatch.length,
      ),
    );
  }

  /// Load with [pinned] held at the top — used by the create-post landing.
  /// [pinned]'s body is already known (the create response), so it's never
  /// fetched; the forward window covers the rest of [allMemberIds] in their
  /// existing rank order. Reorders the stored member list so a later
  /// [loadMore] continues correctly from where this window left off.
  Future<void> loadWithPinned({
    required Post pinned,
    required List<String> allMemberIds,
    required double lat,
    required double lng,
  }) async {
    _allMemberIds = [pinned.id, ...allMemberIds.where((id) => id != pinned.id)];
    _lat = lat;
    _lng = lng;

    ref
        .read(postStatsProvider(pinned.id).notifier)
        .seed(
          PostStats(
            postId: pinned.id,
            upvotes: 0,
            downvotes: 0,
            commentCount: 0,
          ),
        );

    final window = _allMemberIds.skip(1).take(kPostsByIdsLimit).toList();
    if (window.isEmpty) {
      state = AsyncValue.data(
        PagedPostsState(
          posts: [pinned],
          totalCount: _allMemberIds.length,
          loadedIdCount: 1,
        ),
      );
      return;
    }

    state = const AsyncValue.loading();
    final (posts, stats) = await ref
        .read(pagedPostsApiProvider)
        .getPostsByIds(window, lat: lat, lng: lng);
    _seedStats(stats);
    state = AsyncValue.data(
      PagedPostsState(
        posts: [pinned, ..._inRequestOrder(window, posts)],
        totalCount: _allMemberIds.length,
        loadedIdCount: 1 + window.length,
      ),
    );
  }

  /// Restores [requestedIds] order over [fetched]. `/posts/by-ids` gives no
  /// ordering guarantee, and the requested id list already carries the
  /// clustering sort's rank order (score then recency, or recency alone), so
  /// request order is the order the list must render in. An id the server
  /// returned nothing for simply drops out.
  List<Post> _inRequestOrder(List<String> requestedIds, List<Post> fetched) {
    final byId = {for (final post in fetched) post.id: post};
    return [for (final id in requestedIds) ?byId[id]];
  }

  void _seedStats(Map<String, PostStats> stats) {
    for (final entry in stats.entries) {
      ref.read(postStatsProvider(entry.key).notifier).seed(entry.value);
    }
  }
}

final pagedPostsProvider =
    AsyncNotifierProvider.autoDispose<PagedPostsNotifier, PagedPostsState>(
      PagedPostsNotifier.new,
      name: 'clusterPosts',
    );
