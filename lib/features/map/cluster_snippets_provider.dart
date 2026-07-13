import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../posts/posts_api.dart' as posts_api;
import 'package:geo_social/core/models/post.dart';
import 'package:geo_social/core/models/post_stats.dart';
import './clusters_provider.dart';
import './last_known_position_provider.dart';
import './zoom_bin_provider.dart';

// ── API abstraction ───────────────────────────────────────────────────────────
// Separate from ClusterPostsApi so drill-in and preview fetches are injectable
// independently in tests (different call histories, different fakes).

abstract class ClusterSnippetsApi {
  Future<(List<Post>, Map<String, PostStats>)> getPostsByIds(
    List<String> ids, {
    required double lat,
    required double lng,
  });
}

class _HttpClusterSnippetsApi implements ClusterSnippetsApi {
  @override
  Future<(List<Post>, Map<String, PostStats>)> getPostsByIds(
    List<String> ids, {
    required double lat,
    required double lng,
  }) => posts_api.getPostsByIds(ids, lat: lat, lng: lng);
}

final clusterSnippetsApiProvider = Provider<ClusterSnippetsApi>(
  (ref) => _HttpClusterSnippetsApi(),
  name: 'seedPreviewApi',
);

// ── ClusterSnippetsNotifier ──────────────────────────────────────────────────────
//
// Background prefetch: whenever the visible cluster set changes, fetch the seed
// Post objects for any seeds not yet in the cache. Cache is additive —
// entries are never evicted mid-session.
//
// Not autoDispose — the cache must survive zoom-bin changes so high-ranked
// seeds (stable across bins) are never re-fetched.

const int _kBatchSize = 50; // mirrors kPostsByIdsLimit

class ClusterSnippetsNotifier extends AsyncNotifier<Map<String, Post>> {
  final Set<String> _fetched = {};
  Map<String, Post> _result = const {};

  @override
  Future<Map<String, Post>> build() async {
    final bin = ref.watch(zoomBinProvider);
    final clusters = ref.watch(clustersProvider(bin));
    final pos = ref.watch(lastKnownPositionProvider);

    if (pos == null || clusters.isEmpty) return _result;

    final seedIds = {for (final c in clusters) c.seed.id};
    final missing = seedIds.difference(_fetched).toList();
    if (missing.isEmpty) return _result;

    final mutable = Map<String, Post>.from(_result);
    for (final batch in _chunks(missing, _kBatchSize)) {
      final (posts, _) = await ref
          .read(clusterSnippetsApiProvider)
          .getPostsByIds(batch, lat: pos.lat, lng: pos.lng);
      for (final post in posts) {
        mutable[post.id] = post;
        _fetched.add(post.id);
      }
    }
    return _result = Map.unmodifiable(mutable);
  }
}

final clusterSnippetsProvider =
    AsyncNotifierProvider<ClusterSnippetsNotifier, Map<String, Post>>(
      ClusterSnippetsNotifier.new,
      name: 'seedPreviews',
    );

// ── Helpers ───────────────────────────────────────────────────────────────────

Iterable<List<T>> _chunks<T>(List<T> list, int size) sync* {
  for (var i = 0; i < list.length; i += size) {
    yield list.sublist(i, (i + size).clamp(0, list.length));
  }
}
