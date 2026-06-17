import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:geo_social/clustering/marker_cluster.dart';
import 'package:geo_social/models/discovery_cell.dart';
import 'package:geo_social/models/filter_state.dart';
import 'package:geo_social/models/post.dart';
import 'package:geo_social/models/post_point.dart';
import 'package:geo_social/models/post_type.dart';
import 'package:geo_social/models/visibility.dart';
import 'package:geo_social/providers/derived/clusters_provider.dart';
import 'package:geo_social/providers/derived/discovery_provider.dart';
import 'package:geo_social/providers/sources/feed_provider.dart';
import 'package:geo_social/providers/scene/map_mode_provider.dart';
import 'package:geo_social/providers/scene/map_scene_provider.dart';
import 'package:geo_social/providers/sources/pin_capture_provider.dart';
import 'package:geo_social/providers/sources/readable_points_provider.dart';

// ── Fakes ─────────────────────────────────────────────────────────────────────

class FakeFeedNotifier extends FeedNotifier {
  final List<Post> _posts;
  FakeFeedNotifier(super.key, this._posts);

  @override
  FeedState build() => FeedState(posts: _posts);
}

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

Post _post(String id) => Post(
      id: id,
      userId: 'u1',
      username: 'u',
      body: 'b',
      lat: 51.5,
      lng: -0.1,
      postType: PostType.textOnly,
      visibility: Visibility.public,
      pinnedAt: DateTime.utc(2026, 1, 1),
      isFriend: false,
    );

FeedKey _key(String cell) => (
      cell: cell,
      resolution: 9,
      lat: 51.5,
      lng: -0.1,
      filter: const FilterState(),
    );

// ── Container factory ─────────────────────────────────────────────────────────

({ProviderContainer container, _MutableClusters clusters}) _setup({
  List<DiscoveryCell> discovery = const [],
  FeedKey? feedKey,
  List<Post> feedPosts = const [],
}) {
  final fakeClusters = _MutableClusters();
  final key = feedKey;

  final container = ProviderContainer(overrides: [
    _mutableClustersProvider.overrideWith(() => fakeClusters),
    clustersProvider.overrideWith((ref, bin) => ref.watch(_mutableClustersProvider)),
    discoveryProvider.overrideWithValue(AsyncData(discovery)),
    readablePointsProvider.overrideWith(() => _FakeReadablePointsNotifier()),
    if (key != null)
      feedProvider(key).overrideWith(() => FakeFeedNotifier(key, feedPosts)),
  ]);

  addTearDown(container.dispose);
  container.listen(_mutableClustersProvider, (_, _) {}, fireImmediately: true);
  return (container: container, clusters: fakeClusters);
}

// ── Tests ─────────────────────────────────────────────────────────────────────

void main() {
  setUp(() => FlutterSecureStorage.setMockInitialValues({}));

  group('mapSceneProvider', () {
    group('BrowseMode', () {
      test('scene contains clusters and discovery, no feedPins', () async {
        final (:container, :clusters) = _setup(
          discovery: [_cell('d1')],
        );

        clusters.set([_cluster('p1'), _cluster('p2')]);
        await pumpEventQueue();

        final scene = container.read(mapSceneProvider);
        expect(scene.clusters, hasLength(2));
        expect(scene.discovery, hasLength(1));
        expect(scene.feedPins, isEmpty);
        expect(scene.activePostId, isNull);
      });

      test('cluster update in browse mode notifies mapSceneProvider', () async {
        final (:container, :clusters) = _setup();
        container.read(mapSceneProvider);

        var count = 0;
        container.listen(mapSceneProvider, (_, _) => count++);

        clusters.set([_cluster('p1')]);
        await pumpEventQueue();

        expect(count, greaterThan(0));
      });
    });

    group('CellPanelMode', () {
      test('scene contains feedPins and activePostId, no clusters or discovery', () async {
        final key = _key('cell1');
        final (:container, :clusters) = _setup(
          feedKey: key,
          feedPosts: [_post('p1'), _post('p2')],
          discovery: [_cell('d1')],
        );

        clusters.set([_cluster('c1')]);
        await pumpEventQueue();

        container.read(mapModeProvider.notifier).toCell(
              feedKey: key,
              activePostId: 'p1',
            );
        await pumpEventQueue();

        final scene = container.read(mapSceneProvider);
        expect(scene.feedPins, hasLength(2));
        expect(scene.activePostId, 'p1');
        expect(scene.clusters, isEmpty);
        expect(scene.discovery, isEmpty);
      });
    });

    group('pin capture', () {
      test('active → scene goes empty, clusters + discovery hidden', () {
        final (:container, :clusters) = _setup(discovery: [_cell('d1')]);
        clusters.set([_cluster('p1')]);
        // Browse-mode scene shows clusters/discovery before the interaction.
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

    group('mode transitions', () {
      test('browse → cell → browse restores cluster and discovery content', () async {
        final key = _key('cell1');
        final (:container, :clusters) = _setup(
          discovery: [_cell('d1')],
          feedKey: key,
          feedPosts: [_post('p1')],
        );

        clusters.set([_cluster('c1')]);
        await pumpEventQueue();

        final sceneInBrowse = container.read(mapSceneProvider);
        expect(sceneInBrowse.clusters, hasLength(1));

        container.read(mapModeProvider.notifier).toCell(feedKey: key);
        await pumpEventQueue();
        expect(container.read(mapSceneProvider).clusters, isEmpty);

        container.read(mapModeProvider.notifier).toBrowse();
        await pumpEventQueue();

        final sceneRestored = container.read(mapSceneProvider);
        expect(sceneRestored.clusters, hasLength(1));
        expect(sceneRestored.discovery, hasLength(1));
      });
    });
  });
}
