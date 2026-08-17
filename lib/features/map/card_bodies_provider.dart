/// Resolved body text for every text-only post [previewSelectionProvider]
/// currently selects, straight off [clusterSnippetsProvider]'s post cache.
/// Unlike [clusterPreviewImagesProvider]'s photo bitmaps, this needs no
/// decode step and no retention of its own: `clusterSnippetsProvider`
/// already keeps a fetched post for the rest of the session, so recomputing
/// this map on every rebuild costs nothing more than a dict comprehension. A
/// seed absent from the result hasn't resolved yet; its card renders the
/// loading skeleton until it does.
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:geo_social/core/models/post_type.dart';
import './cluster_snippets_provider.dart';
import './preview_selection_provider.dart';

final cardBodiesProvider = Provider<Map<String, String>>((ref) {
  final selection = ref.watch(previewSelectionProvider);
  final posts = ref.watch(clusterSnippetsProvider).value ?? const {};
  return {
    for (final cluster in selection)
      if (cluster.seed.postType == PostType.textOnly)
        if (posts[cluster.seed.id] case final post?) cluster.seed.id: post.body,
  };
}, name: 'cardBodies');
