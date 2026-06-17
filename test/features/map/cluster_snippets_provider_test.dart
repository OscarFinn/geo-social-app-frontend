import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:geo_social/core/engines/clustering/marker_cluster.dart';
import 'package:geo_social/core/models/post.dart';
import 'package:geo_social/core/models/post_stats.dart';
import 'package:geo_social/core/models/post_type.dart';
import 'package:geo_social/core/models/post_point.dart';
import 'package:geo_social/core/models/visibility.dart';
import 'package:geo_social/features/map/clusters_provider.dart';
import 'package:geo_social/features/map/zoom_bin_provider.dart';
import 'package:geo_social/features/map/cluster_snippets_provider.dart';
import 'package:geo_social/features/map/last_known_position_provider.dart';

import '../../support/fixtures.dart';

// ── Helpers ───────────────────────────────────────────────────────────────────

class _FakeClusterSnippetsApi implements ClusterSnippetsApi {
  _FakeClusterSnippetsApi(this.posts);
  final List<Post> posts;
  final List<List<String>> calls = [];

  @override
  Future<(List<Post>, Map<String, PostStats>)> getPostsByIds(
    List<String> ids, {
    required double lat,
    required double lng,
  }) async {
    calls.add(ids);
    final byId = {for (final p in posts) p.id: p};
    return ([for (final id in ids) if (byId.containsKey(id)) byId[id]!], <String, PostStats>{});
  }
}

MarkerCluster _cluster(String seedId) => MarkerCluster(
      seed: PostPoint(
        id: seedId,
        lat: 51.5,
        lng: -0.1,
        cell: 'cell',
        score: 0,
        publishedAt: DateTime(2026, 1, 1),
        visibility: Visibility.public,
        isFriend: false,
        isOwn: false,
        postType: PostType.textOnly,
      ),
      count: 1,
      radiusMetres: 50,
      spread: 0,
      memberIds: [seedId],
    );

ProviderContainer _container({
  required List<MarkerCluster> clusters,
  required List<Post> posts,
  int bin = 3,
}) {
  final api = _FakeClusterSnippetsApi(posts);
  final container = ProviderContainer(
    overrides: [
      clusterSnippetsApiProvider.overrideWithValue(api),
      lastKnownPositionProvider.overrideWithValue((lat: 51.5, lng: -0.1)),
      zoomBinProvider.overrideWith(_FixedBin.new),
      clustersProvider.overrideWith((ref, _) => clusters),
    ],
  );
  // Set the fixed bin value AFTER construction so the notifier exists.
  container.read(zoomBinProvider.notifier).update(bin);
  return container;
}

class _FixedBin extends ZoomBinNotifier {}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => FlutterSecureStorage.setMockInitialValues({}));

  group('clusterSnippetsProvider', () {
    test('fetches seed ids from current clusters', () async {
      final c1 = _cluster('s1');
      final c2 = _cluster('s2');
      final container = _container(
        clusters: [c1, c2],
        posts: [buildPost(id: 's1'), buildPost(id: 's2')],
      );
      addTearDown(container.dispose);

      final result = await container.read(clusterSnippetsProvider.future);

      expect(result.keys, containsAll(['s1', 's2']));
    });

    test('returns Post objects keyed by seed id', () async {
      final post = buildPost(id: 'seed1', body: 'hello world');
      final container = _container(
        clusters: [_cluster('seed1')],
        posts: [post],
      );
      addTearDown(container.dispose);

      final result = await container.read(clusterSnippetsProvider.future);

      expect(result['seed1']?.body, 'hello world');
    });

    test('does not re-fetch already cached seeds when bin changes', () async {
      final api = _FakeClusterSnippetsApi([buildPost(id: 's1')]);
      final container = ProviderContainer(
        overrides: [
          clusterSnippetsApiProvider.overrideWithValue(api),
          lastKnownPositionProvider.overrideWithValue((lat: 51.5, lng: -0.1)),
          zoomBinProvider.overrideWith(_FixedBin.new),
          clustersProvider.overrideWith((ref, _) => [_cluster('s1')]),
        ],
      );
      addTearDown(container.dispose);
      container.read(zoomBinProvider.notifier).update(3);

      // First fetch
      await container.read(clusterSnippetsProvider.future);
      expect(api.calls, hasLength(1));

      // Simulate zoom change that yields the same seeds
      container.read(zoomBinProvider.notifier).update(4);
      await container.read(clusterSnippetsProvider.future);

      // No second API call because s1 is already cached
      expect(api.calls, hasLength(1));
    });

    test('delta-fetches only unseen ids when new seeds appear', () async {
      // First bin has s1; second bin adds s2.
      var currentClusters = [_cluster('s1')];
      final api = _FakeClusterSnippetsApi([
        buildPost(id: 's1'),
        buildPost(id: 's2'),
      ]);
      final container = ProviderContainer(
        overrides: [
          clusterSnippetsApiProvider.overrideWithValue(api),
          lastKnownPositionProvider.overrideWithValue((lat: 51.5, lng: -0.1)),
          zoomBinProvider.overrideWith(_FixedBin.new),
          clustersProvider.overrideWith((ref, _) => currentClusters),
        ],
      );
      addTearDown(container.dispose);
      container.read(zoomBinProvider.notifier).update(3);

      // First fetch: only s1
      await container.read(clusterSnippetsProvider.future);
      expect(api.calls.last, ['s1']);

      // Update clusters to include s2
      currentClusters = [_cluster('s1'), _cluster('s2')];
      container.read(zoomBinProvider.notifier).update(4);
      await container.read(clusterSnippetsProvider.future);

      // Only s2 should be fetched; s1 is cached
      expect(api.calls.last, ['s2']);
    });

    test('skips fetch when no position is available', () async {
      final api = _FakeClusterSnippetsApi([buildPost(id: 's1')]);
      final container = ProviderContainer(
        overrides: [
          clusterSnippetsApiProvider.overrideWithValue(api),
          lastKnownPositionProvider.overrideWithValue(null),
          zoomBinProvider.overrideWith(_FixedBin.new),
          clustersProvider.overrideWith((ref, _) => [_cluster('s1')]),
        ],
      );
      addTearDown(container.dispose);

      await container.read(clusterSnippetsProvider.future);

      expect(api.calls, isEmpty);
    });

    test('chunks requests when missing ids exceed 50', () async {
      final seedIds = List.generate(60, (i) => 's$i');
      final posts = seedIds.map((id) => buildPost(id: id)).toList();
      final api = _FakeClusterSnippetsApi(posts);
      final clusters = seedIds.map(_cluster).toList();
      final container = ProviderContainer(
        overrides: [
          clusterSnippetsApiProvider.overrideWithValue(api),
          lastKnownPositionProvider.overrideWithValue((lat: 51.5, lng: -0.1)),
          zoomBinProvider.overrideWith(_FixedBin.new),
          clustersProvider.overrideWith((ref, _) => clusters),
        ],
      );
      addTearDown(container.dispose);

      await container.read(clusterSnippetsProvider.future);

      expect(api.calls, hasLength(2));
      expect(api.calls[0], hasLength(50));
      expect(api.calls[1], hasLength(10));
    });
  });
}
