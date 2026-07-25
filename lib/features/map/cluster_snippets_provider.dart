import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../posts/posts_api.dart' as posts_api;
import 'package:geo_social/core/models/post.dart';
import 'package:geo_social/core/models/post_stats.dart';
import './last_known_position_provider.dart';
import './preview_selection_provider.dart';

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
// Background prefetch: whenever the preview selection changes, fetch the seed
// Post objects for any of its seeds not yet in the cache. Keyed off
// previewSelectionProvider's budgeted slot-holding set rather than every
// cluster in the disc, which at high zoom can run into the thousands — far
// more serial batches than a build should ever have to await. Cache is
// additive — entries are never evicted mid-session.
//
// Not autoDispose — the cache must survive reclusters (zoom/tilt changes) so
// high-ranked seeds (stable across selections) are never re-fetched.
//
// Commits incrementally, batch by batch, rather than only once the whole
// loop finishes: a later selection change can abandon a build mid-loop (the
// same notifier instance's next build() runs while the old one is still
// suspended awaiting a batch), and an id must never be marked fetched before
// its post actually lands in _result — otherwise the abandoned batch's ids
// are stranded as fetched-but-absent and nothing ever asks for them again.

const int _kBatchSize = 50; // mirrors kPostsByIdsLimit

class ClusterSnippetsNotifier extends AsyncNotifier<Map<String, Post>> {
  final Set<String> _fetched = {};
  Map<String, Post> _result = const {};

  @override
  Future<Map<String, Post>> build() async {
    final selected = ref.watch(previewSelectionProvider).selected;
    final pos = ref.watch(lastKnownPositionProvider);

    if (pos == null || selected.isEmpty) return _result;

    final seedIds = {for (final c in selected) c.seed.id};
    final missing = seedIds.difference(_fetched).toList();
    if (missing.isEmpty) return _result;

    for (final batch in _chunks(missing, _kBatchSize)) {
      final (posts, _) = await ref
          .read(clusterSnippetsApiProvider)
          .getPostsByIds(batch, lat: pos.lat, lng: pos.lng);
      if (posts.isEmpty) continue;
      // Re-read _result rather than carry a snapshot across the await above:
      // a superseding build may have committed its own batches in the
      // meantime, and basing this merge on a stale copy would erase them.
      final mutable = Map<String, Post>.from(_result)
        ..addEntries(posts.map((post) => MapEntry(post.id, post)));
      _result = Map.unmodifiable(mutable);
      _fetched.addAll(posts.map((post) => post.id));
      state = AsyncData(_result);
    }
    return _result;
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
