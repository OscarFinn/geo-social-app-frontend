/// Resolved body text for every text-form post [clusterPreviewSelectionProvider]
/// currently selects, straight off [clusterDisplayPostsProvider] — a
/// cluster's sticky leader post once it has one, its seed post otherwise.
/// Unlike [ClusterMediaCacheState.previewImages]'s photo bitmaps, this needs no
/// decode step and no retention of its own: the underlying post cache
/// already keeps a fetched post for the rest of the session, so recomputing
/// this map on every rebuild costs nothing more than a dict comprehension. A
/// seed absent from the result hasn't resolved yet; its card renders the
/// loading skeleton until it does.
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:geo_social/core/models/post_type.dart';
import './drill_focal_provider.dart';
import './cluster_preview_selection_provider.dart';

final clusterCardBodiesProvider = Provider<Map<String, String>>((ref) {
  final selection = ref.watch(clusterPreviewSelectionProvider);
  final displayPosts = ref.watch(clusterDisplayPostsProvider);
  return {
    for (final cluster in selection)
      if (displayPosts[cluster.leader.id] case final post?)
        if (post.postType == PostType.textOnly) cluster.leader.id: post.body,
  };
}, name: 'clusterCardBodies');
