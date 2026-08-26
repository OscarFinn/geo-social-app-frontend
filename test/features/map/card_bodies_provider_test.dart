import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:geo_social/core/engines/clustering/marker_cluster.dart';
import 'package:geo_social/core/models/near_point.dart';
import 'package:geo_social/core/models/post.dart';
import 'package:geo_social/core/models/post_type.dart';
import 'package:geo_social/core/models/visibility.dart';
import 'package:geo_social/features/map/card_bodies_provider.dart';
import 'package:geo_social/features/map/cluster_media_cache_provider.dart';
import 'package:geo_social/features/map/drill_focal_provider.dart';
import 'package:geo_social/features/map/map_fetch_provider.dart';
import 'package:geo_social/features/map/preview_selection_provider.dart';
import 'package:geo_social/features/posts/paged_posts_provider.dart';

import '../../support/fixtures.dart';

class _FakePreviewSelection extends PreviewSelectionNotifier {
  @override
  List<MarkerCluster> build() => const [];
  void set(List<MarkerCluster> v) => state = v;
}

/// Skips both network fetches -- [_posts] seeds the snippet cache directly
/// on build, and thumbnails are never needed here.
class _FakeClusterMediaCache extends ClusterMediaCacheNotifier {
  _FakeClusterMediaCache(this._posts);
  final Map<String, Post> _posts;

  @override
  void fetchSnippets() {}
  @override
  void fetchThumbnails() {}

  @override
  ClusterMediaCacheState build() {
    super.build();
    debugSeedSnippets(_posts);
    return state;
  }
}

class _FakeStickyLeaders extends FocalCoordinatorNotifier {
  @override
  FocalCoordinatorState build() =>
      const FocalCoordinatorState(focalPost: null, stickyLeaders: {});
  void set(Map<String, String> v) => state = FocalCoordinatorState(
    focalPost: state.focalPost,
    stickyLeaders: v,
  );
}

class _FakeMapNotifier extends MapNotifier {
  @override
  MapState build() => MapState.initial();
}

class _FakePagedPosts extends PagedPostsNotifier {
  _FakePagedPosts(this._posts);
  final List<Post> _posts;
  @override
  Future<PagedPostsState> build() async =>
      PagedPostsState(posts: _posts, totalCount: _posts.length);
}

MarkerCluster _cluster(String id, {PostType postType = PostType.textOnly}) =>
    MarkerCluster(
      seed: NearPoint(
        id: id,
        lat: 0,
        lng: 0,
        score: 0,
        publishedAt: DateTime.utc(2026, 1, 1),
        visibility: Visibility.public,
        isFriend: false,
        isOwn: false,
        postType: postType,
      ),
      count: 1,
      radiusMetres: 100,
      spread: 0,
      memberIds: [id],
      hull: const [],
      centroid: (lat: 0, lng: 0),
    );

({ProviderContainer container, _FakePreviewSelection selection}) _setup({
  Map<String, Post> posts = const {},
}) {
  final fakeSelection = _FakePreviewSelection();
  final container = ProviderContainer(
    overrides: [
      previewSelectionProvider.overrideWith(() => fakeSelection),
      mapDataProvider.overrideWith(() => _FakeMapNotifier()),
      clusterMediaCacheProvider.overrideWith(
        () => _FakeClusterMediaCache(posts),
      ),
    ],
  );
  addTearDown(container.dispose);
  container.listen(previewSelectionProvider, (_, _) {}, fireImmediately: true);
  return (container: container, selection: fakeSelection);
}

void main() {
  test(
    'a selected text-only post with a resolved body appears under its own id',
    () async {
      final posts = {
        'a': buildPost(
          id: 'a',
          postType: PostType.textOnly,
          body: 'hello world',
        ),
      };
      final (:container, :selection) = _setup(posts: posts);

      selection.set([_cluster('a')]);

      expect(container.read(cardBodiesProvider), {'a': 'hello world'});
    },
  );

  test('a selected text-only post with no resolved post yet is absent', () {
    final (:container, :selection) = _setup();

    selection.set([_cluster('a')]);

    expect(container.read(cardBodiesProvider), isEmpty);
  });

  test('a selected photo-form post never contributes a body', () {
    final posts = {
      'a': buildPost(id: 'a', postType: PostType.camera, body: 'hello world'),
    };
    final (:container, :selection) = _setup(posts: posts);

    selection.set([_cluster('a', postType: PostType.camera)]);

    expect(container.read(cardBodiesProvider), isEmpty);
  });

  test('a post no longer selected drops out of the map', () async {
    final posts = {
      'a': buildPost(id: 'a', postType: PostType.textOnly, body: 'hello world'),
    };
    final (:container, :selection) = _setup(posts: posts);

    selection.set([_cluster('a')]);
    expect(container.read(cardBodiesProvider), isNotEmpty);

    selection.set(const []);
    expect(container.read(cardBodiesProvider), isEmpty);
  });

  test("a sticky leader post's body reaches cardBodiesProvider under its "
      "cluster's seed id, not the seed's own body", () async {
    final seedPost = buildPost(id: 'a', body: 'seed body');
    final stickyPost = buildPost(id: 'a2', body: 'sticky body');
    final fakeSelection = _FakePreviewSelection();
    final fakeSticky = _FakeStickyLeaders();
    final container = ProviderContainer(
      overrides: [
        previewSelectionProvider.overrideWith(() => fakeSelection),
        mapDataProvider.overrideWith(() => _FakeMapNotifier()),
        clusterMediaCacheProvider.overrideWith(
          () => _FakeClusterMediaCache({'a': seedPost}),
        ),
        focalCoordinatorProvider.overrideWith(() => fakeSticky),
        pagedPostsProvider.overrideWith(
          () => _FakePagedPosts([seedPost, stickyPost]),
        ),
      ],
    );
    addTearDown(container.dispose);
    // Pins the autoDispose pagedPostsProvider alive -- a mounted panel
    // does this in the real app by watching it.
    container.listen(pagedPostsProvider, (_, _) {});
    await container.read(pagedPostsProvider.future);
    // Forces build() on both fakes before any .set() call below.
    container.read(focalCoordinatorProvider);
    container.read(previewSelectionProvider);

    fakeSticky.set({'a': 'a2'});
    fakeSelection.set([_cluster('a')]);

    expect(container.read(cardBodiesProvider), {'a': 'sticky body'});
  });
}
