/// Which drill cluster owns focus, debounced for markers/camera, and each
/// cluster's resolved display post (a sticky leader or its default seed).
///
/// // seam: map→posts — `pagedPostsProvider`/`focalPostProvider` are posts
/// vocabulary, not map geometry.
library;

import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:geo_social/core/engines/clustering/marker_cluster.dart';
import 'package:geo_social/core/models/post.dart';
import '../posts/focal_post_provider.dart';
import '../posts/paged_posts_provider.dart';
import './cluster_snippets_provider.dart';
import './clusters_provider.dart';
import './map_director_provider.dart';
import './preview_selection_provider.dart';

/// How long focus must rest on a post before markers/camera react — the
/// list's own tint stays instant. Tunable, judged on device.
const kFocalMarkerRestMs = 100;

/// Post id → owning cluster's seed id, from every member of every cluster in
/// [clusters] — the drill's own sub-cluster list while a drill is open.
Map<String, String> postClusterLookup(List<MarkerCluster> clusters) {
  final lookup = <String, String>{};
  for (final cluster in clusters) {
    for (final memberId in cluster.memberIds) {
      lookup[memberId] = cluster.seed.id;
    }
  }
  return lookup;
}

/// Reactive wrapper over [postClusterLookup] — rebuilds whenever
/// [clustersProvider]'s list changes.
final postClusterLookupProvider = Provider<Map<String, String>>(
  (ref) => postClusterLookup(ref.watch(clustersProvider)),
  name: 'postClusterLookup',
);

/// [focalPostProvider], rested: republishes a non-null value once it has
/// held steady for [kFocalMarkerRestMs] — every intervening change resets
/// the wait. A null (nothing focal — the list/detail unmounting) clears
/// immediately, no rest: it's a structural close, not a scroll settling.
class DebouncedFocalPostNotifier extends Notifier<String?> {
  DebouncedFocalPostNotifier({
    this.restDuration = const Duration(milliseconds: kFocalMarkerRestMs),
  });

  final Duration restDuration;
  Timer? _timer;

  @override
  String? build() {
    ref.listen(focalPostProvider, (_, next) {
      _timer?.cancel();
      if (next == null) {
        state = null;
        return;
      }
      _timer = Timer(restDuration, () => state = next);
    });
    ref.onDispose(() => _timer?.cancel());
    return ref.read(focalPostProvider);
  }
}

final debouncedFocalPostProvider =
    NotifierProvider<DebouncedFocalPostNotifier, String?>(
      DebouncedFocalPostNotifier.new,
      name: 'debouncedFocalPost',
    );

/// [debouncedFocalPostProvider] resolved to its owning cluster's seed id —
/// null with no drill open, no rested focal post, or a cluster
/// [postClusterLookupProvider] doesn't (yet) know.
final debouncedFocalClusterIdProvider = Provider<String?>((ref) {
  if (ref.watch(mapDirectorProvider.select((d) => d.drillScope)) == null) {
    return null;
  }
  final postId = ref.watch(debouncedFocalPostProvider);
  if (postId == null) return null;
  return ref.watch(postClusterLookupProvider)[postId];
}, name: 'debouncedFocalClusterId');

/// Cluster seed id → the last rested focal post it owned, kept after focus
/// moves elsewhere; absent means never focused (shows its seed post).
/// Watching [MapDirector.drillScope] resets it on drill close or root
/// change, while a post detail pushed over the drill leaves it intact.
class DrillStickyLeadersNotifier extends Notifier<Map<String, String>> {
  @override
  Map<String, String> build() {
    final drillScope = ref.watch(
      mapDirectorProvider.select((d) => d.drillScope),
    );
    if (drillScope == null) return const {};
    ref.listen(debouncedFocalPostProvider, (_, postId) {
      if (postId == null) return;
      final clusterId = ref.read(postClusterLookupProvider)[postId];
      if (clusterId == null || state[clusterId] == postId) return;
      state = {...state, clusterId: postId};
    });
    return const {};
  }
}

final drillStickyLeadersProvider =
    NotifierProvider<DrillStickyLeadersNotifier, Map<String, String>>(
      DrillStickyLeadersNotifier.new,
      name: 'drillStickyLeaders',
    );

/// Cluster seed id → the [Post] its card should display: the sticky
/// leader's post once resolvable, otherwise the seed's own. A sticky post
/// resolves off [pagedPostsProvider]'s loaded posts, never refetched — a
/// focal post is always one the list or detail already shows.
final clusterDisplayPostsProvider = Provider<Map<String, Post>>((ref) {
  final selection = ref.watch(previewSelectionProvider);
  final seedPosts = ref.watch(clusterSnippetsProvider).value ?? const {};
  final sticky = ref.watch(drillStickyLeadersProvider);
  final pagedById = {
    for (final post in ref.watch(pagedPostsProvider).value?.posts ?? const [])
      post.id: post,
  };

  final result = <String, Post>{};
  for (final cluster in selection) {
    final seedId = cluster.seed.id;
    final stickyPostId = sticky[seedId];
    final post = (stickyPostId != null && stickyPostId != seedId)
        ? (pagedById[stickyPostId] ?? seedPosts[seedId])
        : seedPosts[seedId];
    if (post != null) result[seedId] = post;
  }
  return result;
}, name: 'clusterDisplayPosts');
