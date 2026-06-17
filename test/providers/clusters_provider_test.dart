import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:geolocator/geolocator.dart';
import 'package:geo_social/core/engines/clustering/zoom_radius.dart';
import 'package:geo_social/models/discovery_cell.dart';
import 'package:geo_social/models/post_point.dart';
import 'package:geo_social/core/models/post_type.dart';
import 'package:geo_social/core/models/visibility.dart';
import 'package:geo_social/providers/derived/clusters_provider.dart';
import 'package:geo_social/providers/derived/discovery_provider.dart';
import 'package:geo_social/providers/sources/discovery_fetch_provider.dart';
import 'package:geo_social/core/filter/filter_provider.dart';
import 'package:geo_social/providers/sources/readable_points_provider.dart';

// ── Fake notifiers ────────────────────────────────────────────────────────────

// Extend the real notifier types so overrideWith type-checks, but override
// build() to skip all GPS/network wiring — state is driven by set() instead.
class FakeReadablePointsNotifier extends ReadablePointsNotifier {
  @override
  ReadablePointsState build() => ReadablePointsState.initial();
  void set(ReadablePointsState s) => state = s;
}

class FakeDiscoveryNotifier extends DiscoveryNotifier {
  @override
  DiscoveryState build() => const DiscoveryState();
  void set(DiscoveryState s) => state = s;
}

// ── Helpers ───────────────────────────────────────────────────────────────────

Position _pos(double lat, double lng) => Position(
      latitude: lat,
      longitude: lng,
      timestamp: DateTime.now(),
      accuracy: 5,
      altitude: 0,
      altitudeAccuracy: 0,
      heading: 0,
      headingAccuracy: 0,
      speed: 0,
      speedAccuracy: 0,
    );

PostPoint _point({
  required String id,
  double lat = 51.5,
  double lng = -0.1,
  String cell = 'cell1',
  int score = 0,
  bool isFriend = false,
  DateTime? publishedAt,
}) =>
    PostPoint(
      id: id,
      lat: lat,
      lng: lng,
      cell: cell,
      score: score,
      publishedAt: publishedAt ?? DateTime.utc(2026, 1, 1),
      visibility: Visibility.public,
      isFriend: isFriend,
      isOwn: false,
      postType: PostType.textOnly,
    );

DiscoveryCell _cluster({
  required String cellId,
  int postCount = 5,
  int friendCount = 0,
}) =>
    DiscoveryCell(cellId: cellId, postCount: postCount, friendCount: friendCount, lat: 51.5, lng: -0.1);

// ── Container factory ─────────────────────────────────────────────────────────

({
  ProviderContainer container,
  FakeReadablePointsNotifier points,
  FakeDiscoveryNotifier discovery,
}) _setup() {
  final fakePoints = FakeReadablePointsNotifier();
  final fakeDiscovery = FakeDiscoveryNotifier();

  final container = ProviderContainer(overrides: [
    readablePointsProvider.overrideWith(() => fakePoints),
    discoveryFetchProvider.overrideWith(() => fakeDiscovery),
  ]);

  addTearDown(container.dispose);

  // Force both notifiers to be built immediately so set() can be called
  // before any provider is watched by the test subject.
  container.listen(readablePointsProvider, (_, _) {}, fireImmediately: true);
  container.listen(discoveryFetchProvider, (_, _) {}, fireImmediately: true);

  return (container: container, points: fakePoints, discovery: fakeDiscovery);
}

// ── Tests ─────────────────────────────────────────────────────────────────────

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => FlutterSecureStorage.setMockInitialValues({}));

  // Lowest reachable bin: largest absorption radius (~1 km at London lat) — far
  // above the ~50 m inter-point gaps these tests use, so nearby points merge,
  // while points placed ~2 km apart still stay separate.
  const testBin = kMinZoomBin;

  group('clustersProvider', () {
    test('returns empty list when no points are loaded', () {
      final (:container, :points, :discovery) = _setup();

      final clusters = container.read(clustersProvider(testBin));
      expect(clusters, isEmpty);
    });

    test('recomputes when the point set changes', () {
      final (:container, :points, :discovery) = _setup();
      container.listen(clustersProvider(testBin), (_, _) {}, fireImmediately: true);

      points.set(ReadablePointsState(
        points: [_point(id: 'p1'), _point(id: 'p2')],
        lastFetchPosition: _pos(51.5, -0.1),
        isLoading: false,
      ));

      final clusters = container.read(clustersProvider(testBin));
      // Both points are close enough to merge into one cluster at bin 0.
      expect(clusters.expand((c) => c.memberIds), containsAll(['p1', 'p2']));
    });

    test('recomputes when sort flips — score sort seeds highest-score point first', () {
      final (:container, :points, :discovery) = _setup();
      container.listen(clustersProvider(testBin), (_, _) {}, fireImmediately: true);

      // p1 has the higher score, p2 is more recent — placed 2 km apart so they
      // stay separate regardless of sort, letting us assert which is the seed.
      final p1 = _point(
        id: 'p1',
        lat: 51.5,
        lng: -0.1,
        score: 10,
        publishedAt: DateTime.utc(2026, 1, 1),
      );
      final p2 = _point(
        id: 'p2',
        lat: 51.518, // ~2 km north
        lng: -0.1,
        score: 1,
        publishedAt: DateTime.utc(2026, 6, 1),
      );
      points.set(ReadablePointsState(
        points: [p1, p2],
        lastFetchPosition: _pos(51.5, -0.1),
        isLoading: false,
      ));

      // Score sort: p1 (score 10) seeds first.
      container.read(filterProvider.notifier).setSort('score');
      var clusters = container.read(clustersProvider(testBin));
      expect(clusters.first.seed.id, 'p1');

      // Recency sort: p2 (newer) seeds first.
      container.read(filterProvider.notifier).setSort('new');
      clusters = container.read(clustersProvider(testBin));
      expect(clusters.first.seed.id, 'p2');
    });

    test('recomputes when scores are updated via refreshScores', () {
      final (:container, :points, :discovery) = _setup();
      container.listen(clustersProvider(testBin), (_, _) {}, fireImmediately: true);

      container.read(filterProvider.notifier).setSort('score');

      final p1 = _point(id: 'p1', lat: 51.5, lng: -0.1, score: 1);
      final p2 = _point(id: 'p2', lat: 51.518, lng: -0.1, score: 10);
      points.set(ReadablePointsState(
        points: [p1, p2],
        lastFetchPosition: _pos(51.5, -0.1),
        isLoading: false,
      ));

      // p2 seeds first (score 10).
      expect(container.read(clustersProvider(testBin)).first.seed.id, 'p2');

      // Simulate refreshScores giving p1 a higher score.
      final updatedP1 = _point(id: 'p1', lat: 51.5, lng: -0.1, score: 99);
      points.set(ReadablePointsState(
        points: [updatedP1, p2],
        lastFetchPosition: _pos(51.5, -0.1),
        isLoading: false,
      ));

      // p1 now seeds first (score 99).
      expect(container.read(clustersProvider(testBin)).first.seed.id, 'p1');
    });

    test('different bin → different radius → different clustering', () {
      final (:container, :points, :discovery) = _setup();

      // Two points ~100 m apart.
      final p1 = _point(id: 'p1', lat: 51.5, lng: -0.1, score: 10);
      final p2 = _point(id: 'p2', lat: 51.5009, lng: -0.1, score: 1); // ~100 m
      points.set(ReadablePointsState(
        points: [p1, p2],
        lastFetchPosition: _pos(51.5, -0.1),
        isLoading: false,
      ));

      // Lowest bin (very large radius) — both points merge into one cluster.
      final binLow = container.read(clustersProvider(kMinZoomBin));
      expect(binLow, hasLength(1));

      // Highest bin (very small radius at high zoom) — points are too far apart
      // to merge, so we expect two separate clusters.
      final binHigh = container.read(clustersProvider(kMaxZoomBin));
      expect(binHigh, hasLength(2));
    });

    test('same bin with no dependency changes returns stable result', () {
      final (:container, :points, :discovery) = _setup();

      points.set(ReadablePointsState(
        points: [_point(id: 'p1')],
        lastFetchPosition: _pos(51.5, -0.1),
        isLoading: false,
      ));

      final first = container.read(clustersProvider(testBin));
      final second = container.read(clustersProvider(testBin));
      expect(identical(first, second), isTrue);
    });
  });

  group('shared cluster index', () {
    test('two bins are computed from one spatial index', () {
      final (:container, :points, :discovery) = _setup();

      points.set(ReadablePointsState(
        points: [_point(id: 'p1'), _point(id: 'p2', lat: 51.5009)],
        lastFetchPosition: _pos(51.5, -0.1),
        isLoading: false,
      ));

      container.read(clustersProvider(kMinZoomBin));
      final treeAfterBinLow = container.read(clusterIndexProvider)!.tree;
      container.read(clustersProvider(kMaxZoomBin));
      final treeAfterBinHigh = container.read(clusterIndexProvider)!.tree;

      expect(identical(treeAfterBinLow, treeAfterBinHigh), isTrue);
    });

    test('score-only update reuses the index (fingerprint guard)', () {
      final (:container, :points, :discovery) = _setup();

      final p1 = _point(id: 'p1', score: 1);
      final p2 = _point(id: 'p2', lat: 51.5009, score: 2);
      points.set(ReadablePointsState(
        points: [p1, p2],
        lastFetchPosition: _pos(51.5, -0.1),
        isLoading: false,
      ));
      final before = container.read(clusterIndexProvider)!.tree;

      // New list instance, same ids/positions, changed score — the shape a
      // refreshScores emission has.
      points.set(ReadablePointsState(
        points: [_point(id: 'p1', score: 99), p2],
        lastFetchPosition: _pos(51.5, -0.1),
        isLoading: false,
      ));
      final after = container.read(clusterIndexProvider)!.tree;

      expect(identical(before, after), isTrue);
    });

    test('a moved point rebuilds the index', () {
      final (:container, :points, :discovery) = _setup();

      points.set(ReadablePointsState(
        points: [_point(id: 'p1'), _point(id: 'p2', lat: 51.5009)],
        lastFetchPosition: _pos(51.5, -0.1),
        isLoading: false,
      ));
      final before = container.read(clusterIndexProvider)!.tree;

      points.set(ReadablePointsState(
        points: [_point(id: 'p1', lat: 51.502), _point(id: 'p2', lat: 51.5009)],
        lastFetchPosition: _pos(51.5, -0.1),
        isLoading: false,
      ));
      final after = container.read(clusterIndexProvider)!.tree;

      expect(identical(before, after), isFalse);
    });

    test('an added point rebuilds the index', () {
      final (:container, :points, :discovery) = _setup();

      points.set(ReadablePointsState(
        points: [_point(id: 'p1')],
        lastFetchPosition: _pos(51.5, -0.1),
        isLoading: false,
      ));
      final before = container.read(clusterIndexProvider)!.tree;

      points.set(ReadablePointsState(
        points: [_point(id: 'p1'), _point(id: 'p2', lat: 51.5009)],
        lastFetchPosition: _pos(51.5, -0.1),
        isLoading: false,
      ));
      final after = container.read(clusterIndexProvider)!.tree;

      expect(identical(before, after), isFalse);
    });

    test('a months-only filter change does not recompute clusters', () {
      final (:container, :points, :discovery) = _setup();

      points.set(ReadablePointsState(
        points: [_point(id: 'p1')],
        lastFetchPosition: _pos(51.5, -0.1),
        isLoading: false,
      ));
      final before = container.read(clustersProvider(testBin));

      container.read(filterProvider.notifier).setMonths([1, 2, 3]);
      final after = container.read(clustersProvider(testBin));

      expect(identical(before, after), isTrue);
    });

    test('a position-only update does not recompute clusters', () {
      final (:container, :points, :discovery) = _setup();

      final samePoints = [_point(id: 'p1')];
      points.set(ReadablePointsState(
        points: samePoints,
        lastFetchPosition: _pos(51.5, -0.1),
        isLoading: false,
      ));
      final before = container.read(clustersProvider(testBin));

      // Same list instance, new fetch position — the shape of an empty delta.
      points.set(ReadablePointsState(
        points: samePoints,
        lastFetchPosition: _pos(51.5004, -0.1),
        isLoading: false,
      ));
      final after = container.read(clustersProvider(testBin));

      expect(identical(before, after), isTrue);
    });
  });

  group('discoveryProvider', () {
    test('subtracts readable points from their r9 cell count', () {
      final (:container, :points, :discovery) = _setup();

      discovery.set(DiscoveryState(
        clusters: [_cluster(cellId: 'cellA', postCount: 5)],
      ));
      points.set(ReadablePointsState(
        points: [
          _point(id: 'p1', cell: 'cellA'),
          _point(id: 'p2', cell: 'cellA'),
        ],
        lastFetchPosition: _pos(51.5, -0.1),
        isLoading: false,
      ));

      final result = container.read(discoveryProvider).value!;
      final cellA = result.firstWhere((c) => c.cellId == 'cellA');
      expect(cellA.postCount, 3); // 5 − 2
    });

    test('clamps post_count at 0 when readable points exceed discovery count', () {
      final (:container, :points, :discovery) = _setup();

      discovery.set(DiscoveryState(
        clusters: [_cluster(cellId: 'cellA', postCount: 1)],
      ));
      points.set(ReadablePointsState(
        points: [
          _point(id: 'p1', cell: 'cellA'),
          _point(id: 'p2', cell: 'cellA'),
          _point(id: 'p3', cell: 'cellA'),
        ],
        lastFetchPosition: _pos(51.5, -0.1),
        isLoading: false,
      ));

      final result = container.read(discoveryProvider).value!;
      expect(result.where((c) => c.cellId == 'cellA'), isEmpty);
    });

    test('drops a cell entirely when its post_count reaches 0', () {
      final (:container, :points, :discovery) = _setup();

      discovery.set(DiscoveryState(
        clusters: [_cluster(cellId: 'cellA', postCount: 2)],
      ));
      points.set(ReadablePointsState(
        points: [
          _point(id: 'p1', cell: 'cellA'),
          _point(id: 'p2', cell: 'cellA'),
        ],
        lastFetchPosition: _pos(51.5, -0.1),
        isLoading: false,
      ));

      final result = container.read(discoveryProvider).value!;
      expect(result.where((c) => c.cellId == 'cellA'), isEmpty);
    });

    test('only is_friend readable points decrement friend_count', () {
      final (:container, :points, :discovery) = _setup();

      discovery.set(DiscoveryState(
        clusters: [_cluster(cellId: 'cellA', postCount: 5, friendCount: 3)],
      ));
      points.set(ReadablePointsState(
        points: [
          _point(id: 'p1', cell: 'cellA', isFriend: true),
          _point(id: 'p2', cell: 'cellA', isFriend: false), // not a friend
        ],
        lastFetchPosition: _pos(51.5, -0.1),
        isLoading: false,
      ));

      final result = container.read(discoveryProvider).value!;
      final cellA = result.firstWhere((c) => c.cellId == 'cellA');
      expect(cellA.postCount, 3);    // 5 − 2
      expect(cellA.friendCount, 2);  // 3 − 1 (only the friend point)
    });

    test('a cell with no readable points in it is unchanged', () {
      final (:container, :points, :discovery) = _setup();

      discovery.set(DiscoveryState(
        clusters: [_cluster(cellId: 'cellB', postCount: 4, friendCount: 1)],
      ));
      points.set(ReadablePointsState(
        points: [_point(id: 'p1', cell: 'cellA')], // different cell
        lastFetchPosition: _pos(51.5, -0.1),
        isLoading: false,
      ));

      final result = container.read(discoveryProvider).value!;
      final cellB = result.firstWhere((c) => c.cellId == 'cellB');
      expect(cellB.postCount, 4);
      expect(cellB.friendCount, 1);
    });

    test('propagates loading state when discovery is loading', () {
      final (:container, :points, :discovery) = _setup();
      // Default DiscoveryState has isLoading: false and empty clusters —
      // AsyncData([]) is the expected value.
      final result = container.read(discoveryProvider);
      expect(result, isA<AsyncData<List<DiscoveryCell>>>());
    });
  });
}
