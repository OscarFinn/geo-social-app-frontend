import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:geo_social/core/engines/clustering/marker_cluster.dart';
import 'package:geo_social/models/discovery_cell.dart';
import 'package:geo_social/models/post_point.dart';
import 'package:geo_social/core/models/post_type.dart';
import 'package:geo_social/core/models/visibility.dart';
import 'package:geo_social/providers/derived/clusters_provider.dart';
import 'package:geo_social/providers/derived/discovery_provider.dart';
import 'package:geo_social/providers/scene/map_scene_provider.dart';
import 'package:geo_social/providers/sources/pin_capture_provider.dart';
import 'package:geo_social/providers/sources/readable_points_provider.dart';

// ── Fakes ─────────────────────────────────────────────────────────────────────

class _FakeReadablePointsNotifier extends ReadablePointsNotifier {
  @override
  ReadablePointsState build() => ReadablePointsState.initial();
}

class _MutableClusters extends Notifier<List<MarkerCluster>> {
  @override
  List<MarkerCluster> build() => [];
  void set(List<MarkerCluster> v) => state = v;
}

final _mutableClustersProvider =
    NotifierProvider<_MutableClusters, List<MarkerCluster>>(_MutableClusters.new);

// ── Data helpers ──────────────────────────────────────────────────────────────

PostPoint _point(String id) => PostPoint(
      id: id,
      lat: 51.5,
      lng: -0.1,
      cell: 'c1',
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

DiscoveryCell _cell(String cellId) =>
    DiscoveryCell(cellId: cellId, postCount: 3, friendCount: 0, lat: 51.5, lng: -0.1);

// ── Container factory ─────────────────────────────────────────────────────────

({ProviderContainer container, _MutableClusters clusters}) _setup({
  List<DiscoveryCell> discovery = const [],
}) {
  final fakeClusters = _MutableClusters();

  final container = ProviderContainer(overrides: [
    _mutableClustersProvider.overrideWith(() => fakeClusters),
    clustersProvider.overrideWith((ref, bin) => ref.watch(_mutableClustersProvider)),
    discoveryProvider.overrideWithValue(AsyncData(discovery)),
    readablePointsProvider.overrideWith(() => _FakeReadablePointsNotifier()),
  ]);

  addTearDown(container.dispose);
  container.listen(_mutableClustersProvider, (_, _) {}, fireImmediately: true);
  return (container: container, clusters: fakeClusters);
}

// ── Tests ─────────────────────────────────────────────────────────────────────

void main() {
  setUp(() => FlutterSecureStorage.setMockInitialValues({}));

  group('mapSceneProvider', () {
    test('scene contains clusters and discovery', () async {
      final (:container, :clusters) = _setup(
        discovery: [_cell('d1')],
      );

      clusters.set([_cluster('p1'), _cluster('p2')]);
      await pumpEventQueue();

      final scene = container.read(mapSceneProvider);
      expect(scene.clusters, hasLength(2));
      expect(scene.discovery, hasLength(1));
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

    group('pin capture', () {
      test('active → scene goes empty, clusters + discovery hidden', () {
        final (:container, :clusters) = _setup(discovery: [_cell('d1')]);
        clusters.set([_cluster('p1')]);
        expect(container.read(mapSceneProvider).clusters, hasLength(1));

        container
            .read(pinCaptureProvider.notifier)
            .enter(anchorLat: 51.5, anchorLng: -0.1);

        final scene = container.read(mapSceneProvider);
        expect(scene.clusters, isEmpty);
        expect(scene.discovery, isEmpty);
      });

      test('exit restores clusters + discovery', () {
        final (:container, :clusters) = _setup(discovery: [_cell('d1')]);
        clusters.set([_cluster('p1')]);
        final notifier = container.read(pinCaptureProvider.notifier);
        notifier.enter(anchorLat: 51.5, anchorLng: -0.1);
        expect(container.read(mapSceneProvider).clusters, isEmpty);

        notifier.exit();
        final scene = container.read(mapSceneProvider);
        expect(scene.clusters, hasLength(1));
        expect(scene.discovery, hasLength(1));
      });
    });
  });
}
