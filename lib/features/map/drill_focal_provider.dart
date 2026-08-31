/// Which drill cluster owns focus, debounced for markers/camera, and each
/// cluster's resolved display post (a sticky leader or its default seed).
library;

import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:geo_social/core/engines/clustering/marker_cluster.dart';
import 'package:geo_social/core/models/post.dart';
// seam: map→posts — focal/paged posts are posts vocabulary.
import '../posts/focal_post_provider.dart';
import '../posts/paged_posts_provider.dart';
import './cluster_media_cache_provider.dart';
import './clusters_provider.dart';
import './map_director_provider.dart';
import './cluster_preview_selection_provider.dart';

/// How long focus must rest on a post before markers/camera react — the
/// list's own tint stays instant. Tunable, judged on device.
const kFocalMarkerRestMs = 100;

/// Post id → owning cluster's seed id, from every member of every cluster in
/// [clusters] — the drill's own sub-cluster list while a drill is open.
Map<String, String> postClusterLookup(List<MarkerCluster> clusters) {
  final lookup = <String, String>{};
  for (final cluster in clusters) {
    for (final memberId in cluster.memberIds) {
      lookup[memberId] = cluster.leader.id;
    }
  }
  return lookup;
}

/// [FocalCoordinatorNotifier]'s state: [focalPost] is [focalPostProvider]
/// rested for [kFocalMarkerRestMs] (a structural close — null — clears
/// immediately, no rest); [stickyLeaders] maps a cluster seed id to the last
/// rested focal post it owned, kept after focus moves elsewhere.
class FocalCoordinatorState {
  const FocalCoordinatorState({
    required this.focalPost,
    required this.stickyLeaders,
  });

  final String? focalPost;
  final Map<String, String> stickyLeaders;
}

/// Owns the two stateful pieces of drill focus — the debounced focal post
/// and the sticky-leader map it feeds — scoped to an open drill per
/// [mapDirectorProvider]'s `drillScope`: no drill, no tracking, empty
/// state, and never a running rest timer. A drill-scope change cancels any
/// in-flight timer and starts clean. A rested focal post and its cluster's
/// sticky-leader claim land in one state update.
class FocalCoordinatorNotifier extends Notifier<FocalCoordinatorState> {
  FocalCoordinatorNotifier({
    this.restDuration = const Duration(milliseconds: kFocalMarkerRestMs),
  });

  final Duration restDuration;
  Timer? _timer;

  /// The sticky claims themselves — every [FocalCoordinatorState] is built
  /// from this, and nothing below reads them back off the `state` getter.
  /// That getter re-runs [build] and force-flushes this notifier's ancestors,
  /// which a listener or timer can trigger at any depth of someone else's
  /// notification cascade; assigning `state` does neither.
  Map<String, String> _stickyLeaders = const {};

  @override
  FocalCoordinatorState build() {
    final drillScope = ref.watch(
      mapDirectorProvider.select((d) => d.drillScope),
    );
    _timer?.cancel();
    _stickyLeaders = const {};
    if (drillScope == null) {
      return const FocalCoordinatorState(focalPost: null, stickyLeaders: {});
    }
    ref.listen(focalPostProvider.select((s) => s.current), (_, next) {
      _timer?.cancel();
      if (next == null) {
        state = FocalCoordinatorState(
          focalPost: null,
          stickyLeaders: _stickyLeaders,
        );
        return;
      }
      _timer = Timer(restDuration, () => _settle(next));
    });
    ref.onDispose(() => _timer?.cancel());
    return FocalCoordinatorState(
      focalPost: ref.read(focalPostProvider).current,
      stickyLeaders: _stickyLeaders,
    );
  }

  /// The rest window has elapsed for [postId]: it becomes the settled focal
  /// post and its owning cluster claims it as sticky leader — both landing
  /// in one state update. Re-checks the drill is still open: a drill-scope
  /// change cancels [_timer], but that cancellation and this callback can
  /// both already be queued in the same microtask flush.
  void _settle(String postId) {
    if (ref.read(mapDirectorProvider).drillScope == null) return;
    final clusterId = postClusterLookup(ref.read(clustersProvider))[postId];
    if (clusterId != null && _stickyLeaders[clusterId] != postId) {
      _stickyLeaders = {..._stickyLeaders, clusterId: postId};
    }
    state = FocalCoordinatorState(
      focalPost: postId,
      stickyLeaders: _stickyLeaders,
    );
  }
}

final focalCoordinatorProvider =
    NotifierProvider<FocalCoordinatorNotifier, FocalCoordinatorState>(
      FocalCoordinatorNotifier.new,
      name: 'focalCoordinator',
    );

/// [FocalCoordinatorState.focalPost] resolved to its owning cluster's seed
/// id — null with no drill open, no rested focal post, or a cluster
/// [postClusterLookup] doesn't (yet) know.
final focalClusterIdProvider = Provider<String?>((ref) {
  if (ref.watch(mapDirectorProvider.select((d) => d.drillScope)) == null) {
    return null;
  }
  final postId = ref.watch(focalCoordinatorProvider.select((s) => s.focalPost));
  if (postId == null) return null;
  return postClusterLookup(ref.watch(clustersProvider))[postId];
}, name: 'focalClusterId');

/// Cluster seed id → the [Post] its card should display: the sticky
/// leader's post once resolvable, otherwise the seed's own. A sticky post
/// resolves off [pagedPosts], never refetched — a focal post is always one
/// the list or detail already shows.
///
/// A plain function (not a provider) so [ClusterMediaCacheNotifier] can
/// call it directly against its own snippet cache — see that class's doc
/// comment for why it can't watch [clusterDisplayPostsProvider] instead.
Map<String, Post> resolveClusterDisplayPosts({
  required List<MarkerCluster> selection,
  required Map<String, Post> seedPosts,
  required Map<String, String> stickyLeaders,
  required List<Post> pagedPosts,
}) {
  final pagedById = {for (final post in pagedPosts) post.id: post};
  final result = <String, Post>{};
  for (final cluster in selection) {
    final leaderId = cluster.leader.id;
    final stickyPostId = stickyLeaders[leaderId];
    final post = (stickyPostId != null && stickyPostId != leaderId)
        ? (pagedById[stickyPostId] ?? seedPosts[leaderId])
        : seedPosts[leaderId];
    if (post != null) result[leaderId] = post;
  }
  return result;
}

/// Reactive wrapper over [resolveClusterDisplayPosts] for consumers that
/// only need the resolved posts, not the caches behind them (e.g.
/// `clusterCardBodiesProvider`).
final clusterDisplayPostsProvider = Provider<Map<String, Post>>((ref) {
  final selection = ref.watch(clusterPreviewSelectionProvider);
  final seedPosts = ref.watch(
    clusterMediaCacheProvider.select((s) => s.snippets),
  );
  final sticky = ref.watch(
    focalCoordinatorProvider.select((s) => s.stickyLeaders),
  );
  final pagedPosts = ref.watch(postsPagedProvider).value?.posts ?? const [];
  return resolveClusterDisplayPosts(
    selection: selection,
    seedPosts: seedPosts,
    stickyLeaders: sticky,
    pagedPosts: pagedPosts,
  );
}, name: 'clusterDisplayPosts');
