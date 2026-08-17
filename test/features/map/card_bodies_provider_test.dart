import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:geo_social/core/engines/clustering/marker_cluster.dart';
import 'package:geo_social/core/models/near_point.dart';
import 'package:geo_social/core/models/post.dart';
import 'package:geo_social/core/models/post_type.dart';
import 'package:geo_social/core/models/visibility.dart';
import 'package:geo_social/features/map/card_bodies_provider.dart';
import 'package:geo_social/features/map/cluster_snippets_provider.dart';
import 'package:geo_social/features/map/preview_selection_provider.dart';

import '../../support/fixtures.dart';

class _FakePreviewSelection extends PreviewSelectionNotifier {
  @override
  List<MarkerCluster> build() => const [];
  void set(List<MarkerCluster> v) => state = v;
}

class _FakeClusterSnippets extends ClusterSnippetsNotifier {
  _FakeClusterSnippets(this._posts);
  final Map<String, Post> _posts;
  @override
  Future<Map<String, Post>> build() async => _posts;
  void set(Map<String, Post> v) => state = AsyncData(v);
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

({
  ProviderContainer container,
  _FakePreviewSelection selection,
  _FakeClusterSnippets snippets,
})
_setup({Map<String, Post> posts = const {}}) {
  final fakeSelection = _FakePreviewSelection();
  final fakeSnippets = _FakeClusterSnippets(posts);
  final container = ProviderContainer(
    overrides: [
      previewSelectionProvider.overrideWith(() => fakeSelection),
      clusterSnippetsProvider.overrideWith(() => fakeSnippets),
    ],
  );
  addTearDown(container.dispose);
  container.listen(previewSelectionProvider, (_, _) {}, fireImmediately: true);
  return (container: container, selection: fakeSelection, snippets: fakeSnippets);
}

void main() {
  test(
    'a selected text-only post with a resolved body appears under its own id',
    () async {
      final posts = {
        'a': buildPost(id: 'a', postType: PostType.textOnly, body: 'hello world'),
      };
      final (:container, :selection, snippets: _) = _setup(posts: posts);
      await container.read(clusterSnippetsProvider.future);

      selection.set([_cluster('a')]);

      expect(container.read(cardBodiesProvider), {'a': 'hello world'});
    },
  );

  test('a selected text-only post with no resolved post yet is absent', () {
    final (:container, :selection, snippets: _) = _setup();

    selection.set([_cluster('a')]);

    expect(container.read(cardBodiesProvider), isEmpty);
  });

  test('a selected photo-form post never contributes a body', () {
    final posts = {
      'a': buildPost(id: 'a', postType: PostType.camera, body: 'hello world'),
    };
    final (:container, :selection, snippets: _) = _setup(posts: posts);

    selection.set([_cluster('a', postType: PostType.camera)]);

    expect(container.read(cardBodiesProvider), isEmpty);
  });

  test('a post no longer selected drops out of the map', () async {
    final posts = {
      'a': buildPost(id: 'a', postType: PostType.textOnly, body: 'hello world'),
    };
    final (:container, :selection, snippets: _) = _setup(posts: posts);
    await container.read(clusterSnippetsProvider.future);

    selection.set([_cluster('a')]);
    expect(container.read(cardBodiesProvider), isNotEmpty);

    selection.set(const []);
    expect(container.read(cardBodiesProvider), isEmpty);
  });
}
