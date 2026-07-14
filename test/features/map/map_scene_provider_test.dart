import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:geo_social/core/engines/clustering/marker_cluster.dart';
import 'package:geo_social/core/models/near_point.dart';
import 'package:geo_social/core/models/post_type.dart';
import 'package:geo_social/core/models/visibility.dart';
import 'package:geo_social/core/navigation/panel_stack_provider.dart';
import 'package:geo_social/features/map/clusters_provider.dart';
import 'package:geo_social/features/map/map_scene_provider.dart';
import 'package:geo_social/features/posts/create_post_provider.dart';
import 'package:geo_social/features/map/map_fetch_provider.dart';

// ── Fakes ─────────────────────────────────────────────────────────────────────

class _FakeMapNotifier extends MapNotifier {
  @override
  MapState build() => MapState.initial();
}

// Drives clustersProvider's value directly (mapSceneProvider sorts by radius,
// so give distinct radii where order matters).
class _MutableClusters extends Notifier<List<MarkerCluster>> {
  @override
  List<MarkerCluster> build() => [];
  void set(List<MarkerCluster> v) => state = v;
}

final _mutableClustersProvider =
    NotifierProvider<_MutableClusters, List<MarkerCluster>>(_MutableClusters.new);

// ── Data helpers ──────────────────────────────────────────────────────────────

NearPoint _point(String id) => NearPoint(
      id: id,
      lat: 51.5,
      lng: -0.1,
      score: 0,
      publishedAt: DateTime.utc(2026, 1, 1),
      visibility: Visibility.public,
      isFriend: false,
      isOwn: false,
      postType: PostType.textOnly,
    );

MarkerCluster _cluster(String id) => MarkerCluster(
      seed: _point(id),
      count: 1,
      radiusMetres: 100,
      spread: 0,
      memberIds: [id],
    );

// ── Container factory ─────────────────────────────────────────────────────────

({ProviderContainer container, _MutableClusters clusters}) _setup() {
  final fakeClusters = _MutableClusters();

  final container = ProviderContainer(overrides: [
    _mutableClustersProvider.overrideWith(() => fakeClusters),
    clustersProvider.overrideWith((ref) => ref.watch(_mutableClustersProvider)),
    mapDataProvider.overrideWith(() => _FakeMapNotifier()),
  ]);

  addTearDown(container.dispose);
  container.listen(_mutableClustersProvider, (_, _) {}, fireImmediately: true);
  return (container: container, clusters: fakeClusters);
}

// ── Tests ─────────────────────────────────────────────────────────────────────

void main() {
  setUp(() => FlutterSecureStorage.setMockInitialValues({}));

  group('mapSceneProvider', () {
    test('scene contains clusters', () async {
      final (:container, :clusters) = _setup();

      clusters.set([_cluster('p1'), _cluster('p2')]);
      await pumpEventQueue();

      final scene = container.read(mapSceneProvider);
      expect(scene.clusters, hasLength(2));
    });

    test('cluster update notifies mapSceneProvider', () async {
      final (:container, :clusters) = _setup();
      container.read(mapSceneProvider);

      var count = 0;
      container.listen(mapSceneProvider, (_, _) => count++);

      clusters.set([_cluster('p1')]);
      await pumpEventQueue();

      expect(count, greaterThan(0));
    });

    group('create-post surface active', () {
      test('placing (no panel) → clusters cleared, no pin in scene', () {
        final (:container, :clusters) = _setup();
        clusters.set([_cluster('p1')]);
        expect(container.read(mapSceneProvider).clusters, hasLength(1));

        container.read(createPostProvider.notifier).beginCreate();

        final scene = container.read(mapSceneProvider);
        expect(scene.clusters, isEmpty);
        expect(scene.pinLat, isNull);
        expect(scene.pinLng, isNull);
      });

      test('composing (panel open, pin committed) → pin shown, clusters still cleared', () {
        final (:container, :clusters) = _setup();
        clusters.set([_cluster('p1')]);

        container.read(createPostProvider.notifier).beginCreate();
        container.read(createPostProvider.notifier).commitPin(51.5, -0.1);
        container.read(panelStackProvider.notifier).push(const CreatePostEntry());

        final scene = container.read(mapSceneProvider);
        expect(scene.clusters, isEmpty);
        expect(scene.pinLat, 51.5);
        expect(scene.pinLng, -0.1);
      });

      test('cancel restores clusters', () {
        final (:container, :clusters) = _setup();
        clusters.set([_cluster('p1')]);
        final notifier = container.read(createPostProvider.notifier);
        notifier.beginCreate();
        expect(container.read(mapSceneProvider).clusters, isEmpty);

        notifier.cancel();
        final scene = container.read(mapSceneProvider);
        expect(scene.clusters, hasLength(1));
      });
    });
  });
}
