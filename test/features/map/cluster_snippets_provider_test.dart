import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:geo_social/core/engines/clustering/greedy_clusterer.dart';
import 'package:geo_social/core/engines/clustering/marker_cluster.dart';
import 'package:geo_social/core/models/post.dart';
import 'package:geo_social/core/models/post_stats.dart';
import 'package:geo_social/core/models/post_type.dart';
import 'package:geo_social/core/models/near_point.dart';
import 'package:geo_social/core/models/visibility.dart';
import 'package:geo_social/features/map/clusters_provider.dart';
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
      seed: NearPoint(
        id: seedId,
        lat: 51.5,
        lng: -0.1,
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

// Riverpod only re-evaluates a plain Provider when something it watches
// changes, so tests drive clustersProvider's fake value through this mutable
// notifier rather than a fresh override per read.
class _MutableBands extends Notifier<List<MarkerCluster>> {
  @override
  List<MarkerCluster> build() => [];
  void set(List<MarkerCluster> clusters) => state = clusters;
}

final _mutableBandsProvider =
    NotifierProvider<_MutableBands, List<MarkerCluster>>(_MutableBands.new);

({ProviderContainer container, _MutableBands bands}) _container({
  required List<MarkerCluster> clusters,
  required ClusterSnippetsApi api,
  double? lat = 51.5,
  double? lng = -0.1,
}) {
  final fakeBands = _MutableBands();
  final container = ProviderContainer(
    overrides: [
      clusterSnippetsApiProvider.overrideWithValue(api),
      lastKnownPositionProvider.overrideWithValue(
        lat == null || lng == null ? null : (lat: lat, lng: lng),
      ),
      _mutableBandsProvider.overrideWith(() => fakeBands),
      clustersProvider.overrideWith((ref) => ref.watch(_mutableBandsProvider)),
    ],
  );
  container.listen(_mutableBandsProvider, (_, _) {}, fireImmediately: true);
  fakeBands.set(clusters);
  return (container: container, bands: fakeBands);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => FlutterSecureStorage.setMockInitialValues({}));

  group('clusterSnippetsProvider', () {
    test('fetches seed ids from current clusters', () async {
      final c1 = _cluster('s1');
      final c2 = _cluster('s2');
      final api = _FakeClusterSnippetsApi([
        buildPost(id: 's1'),
        buildPost(id: 's2'),
      ]);
      final (:container, :bands) = _container(clusters: [c1, c2], api: api);
      addTearDown(container.dispose);

      final result = await container.read(clusterSnippetsProvider.future);

      expect(result.keys, containsAll(['s1', 's2']));
    });

    test('returns Post objects keyed by seed id', () async {
      final post = buildPost(id: 'seed1', body: 'hello world');
      final api = _FakeClusterSnippetsApi([post]);
      final (:container, :bands) = _container(
        clusters: [_cluster('seed1')],
        api: api,
      );
      addTearDown(container.dispose);

      final result = await container.read(clusterSnippetsProvider.future);

      expect(result['seed1']?.body, 'hello world');
    });

    test(
      'does not re-fetch already cached seeds when the band set recomputes',
      () async {
        final api = _FakeClusterSnippetsApi([buildPost(id: 's1')]);
        final (:container, :bands) = _container(
          clusters: [_cluster('s1')],
          api: api,
        );
        addTearDown(container.dispose);

        // First fetch
        await container.read(clusterSnippetsProvider.future);
        expect(api.calls, hasLength(1));

        // Simulate a recluster (e.g. a tilt change) that yields the same seeds.
        bands.set([_cluster('s1')]);
        await container.read(clusterSnippetsProvider.future);

        // No second API call because s1 is already cached
        expect(api.calls, hasLength(1));
      },
    );

    test('delta-fetches only unseen ids when new seeds appear', () async {
      final api = _FakeClusterSnippetsApi([
        buildPost(id: 's1'),
        buildPost(id: 's2'),
      ]);
      final (:container, :bands) = _container(
        clusters: [_cluster('s1')],
        api: api,
      );
      addTearDown(container.dispose);

      // First fetch: only s1
      await container.read(clusterSnippetsProvider.future);
      expect(api.calls.last, ['s1']);

      // Update clusters to include s2
      bands.set([_cluster('s1'), _cluster('s2')]);
      await container.read(clusterSnippetsProvider.future);

      // Only s2 should be fetched; s1 is cached
      expect(api.calls.last, ['s2']);
    });

    test('skips fetch when no position is available', () async {
      final api = _FakeClusterSnippetsApi([buildPost(id: 's1')]);
      final (:container, :bands) = _container(
        clusters: [_cluster('s1')],
        api: api,
        lat: null,
        lng: null,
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
      final (:container, :bands) = _container(clusters: clusters, api: api);
      addTearDown(container.dispose);

      await container.read(clusterSnippetsProvider.future);

      expect(api.calls, hasLength(2));
      expect(api.calls[0], hasLength(50));
      expect(api.calls[1], hasLength(10));
    });
  });
}
