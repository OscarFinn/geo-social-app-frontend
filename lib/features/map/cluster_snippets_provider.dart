/// The cluster-snippets API seam: fetches seed [Post] objects by id. The
/// cache that calls it lives in `cluster_media_cache_provider.dart`
/// (`ClusterMediaCacheNotifier.fetchSnippets`) — kept separate from
/// [ClusterPostsApi] (drill-in fetches) so preview and drill-in calls are
/// injectable independently in tests (different call histories, different
/// fakes).
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';

// seam: map→posts — posts_api is posts vocabulary.
import '../posts/posts_api.dart' as posts_api;
import 'package:geo_social/core/models/post.dart';
import 'package:geo_social/core/models/post_stats.dart';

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
