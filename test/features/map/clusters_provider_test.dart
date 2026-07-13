import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:geolocator/geolocator.dart';
import 'package:geo_social/core/engines/clustering/zoom_radius.dart';
import 'package:geo_social/core/models/near_point_columns.dart';
import 'package:geo_social/core/models/far_cell.dart';
import 'package:geo_social/features/map/cluster_index_provider.dart';
import 'package:geo_social/features/map/clusters_provider.dart';
import 'package:geo_social/core/filter/filter_provider.dart';
import 'package:geo_social/features/map/map_fetch_provider.dart';

// ── Fake notifier ─────────────────────────────────────────────────────────────

// Extends the real notifier type so overrideWith type-checks, but overrides
// build() to skip all GPS/network wiring — state is driven by set() instead.
class FakeMapNotifier extends MapNotifier {
  @override
  MapState build() => MapState.initial();
  void set(MapState s) => state = s;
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

typedef _Row = ({String id, double lat, double lng, int score, int publishedAtUnix});

_Row _point({
  required String id,
  double lat = 51.5,
  double lng = -0.1,
  int score = 0,
  DateTime? publishedAt,
}) => (
  id: id,
  lat: lat,
  lng: lng,
  score: score,
  publishedAtUnix:
      (publishedAt ?? DateTime.utc(2026, 1, 1)).millisecondsSinceEpoch ~/ 1000,
);

NearPointColumns _columns(List<_Row> rows) {
  final n = rows.length;
  return NearPointColumns(
    ids: [for (final r in rows) r.id],
    lats: Float64List.fromList([for (final r in rows) r.lat]),
    lngs: Float64List.fromList([for (final r in rows) r.lng]),
    scores: Int32List.fromList([for (final r in rows) r.score]),
    publishedAtTimestamps: Int64List.fromList([
      for (final r in rows) r.publishedAtUnix,
    ]),
    flags: Uint8List(n),
  );
}

MapState _state({
  required List<_Row> points,
  required Position lastFetchPosition,
}) => MapState(
  near: _columns(points),
  far: const <FarCell>[],
  isLoading: false,
  isSweeping: false,
  lastFetchPosition: lastFetchPosition,
);

// ── Container factory ─────────────────────────────────────────────────────────

({ProviderContainer container, FakeMapNotifier points}) _setup() {
  final fakePoints = FakeMapNotifier();

  final container = ProviderContainer(overrides: [
    mapDataProvider.overrideWith(() => fakePoints),
  ]);

  addTearDown(container.dispose);

  // Force the notifier to be built immediately so set() can be called
  // before any provider is watched by the test subject.
  container.listen(mapDataProvider, (_, _) {}, fireImmediately: true);

  return (container: container, points: fakePoints);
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
      final (:container, :points) = _setup();

      final clusters = container.read(clustersProvider(testBin));
      expect(clusters, isEmpty);
    });

    test('recomputes when the point set changes', () {
      final (:container, :points) = _setup();
      container.listen(clustersProvider(testBin), (_, _) {}, fireImmediately: true);

      points.set(_state(
        points: [_point(id: 'p1'), _point(id: 'p2')],
        lastFetchPosition: _pos(51.5, -0.1),
      ));

      final clusters = container.read(clustersProvider(testBin));
      // Both points are close enough to merge into one cluster at bin 0.
      expect(clusters.expand((c) => c.memberIds), containsAll(['p1', 'p2']));
    });

    test('recomputes when sort flips — score sort seeds highest-score point first', () {
      final (:container, :points) = _setup();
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
      points.set(_state(points: [p1, p2], lastFetchPosition: _pos(51.5, -0.1)));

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
      final (:container, :points) = _setup();
      container.listen(clustersProvider(testBin), (_, _) {}, fireImmediately: true);

      container.read(filterProvider.notifier).setSort('score');

      final p1 = _point(id: 'p1', lat: 51.5, lng: -0.1, score: 1);
      final p2 = _point(id: 'p2', lat: 51.518, lng: -0.1, score: 10);
      points.set(_state(points: [p1, p2], lastFetchPosition: _pos(51.5, -0.1)));

      // p2 seeds first (score 10).
      expect(container.read(clustersProvider(testBin)).first.seed.id, 'p2');

      // Simulate refreshScores giving p1 a higher score.
      final updatedP1 = _point(id: 'p1', lat: 51.5, lng: -0.1, score: 99);
      points.set(_state(points: [updatedP1, p2], lastFetchPosition: _pos(51.5, -0.1)));

      // p1 now seeds first (score 99).
      expect(container.read(clustersProvider(testBin)).first.seed.id, 'p1');
    });

    test('different bin → different radius → different clustering', () {
      final (:container, :points) = _setup();

      // Two points ~100 m apart.
      final p1 = _point(id: 'p1', lat: 51.5, lng: -0.1, score: 10);
      final p2 = _point(id: 'p2', lat: 51.5009, lng: -0.1, score: 1); // ~100 m
      points.set(_state(points: [p1, p2], lastFetchPosition: _pos(51.5, -0.1)));

      // Lowest bin (very large radius) — both points merge into one cluster.
      final binLow = container.read(clustersProvider(kMinZoomBin));
      expect(binLow, hasLength(1));

      // Highest bin (very small radius at high zoom) — points are too far apart
      // to merge, so we expect two separate clusters.
      final binHigh = container.read(clustersProvider(kMaxZoomBin));
      expect(binHigh, hasLength(2));
    });

    test('same bin with no dependency changes returns stable result', () {
      final (:container, :points) = _setup();

      points.set(_state(
        points: [_point(id: 'p1')],
        lastFetchPosition: _pos(51.5, -0.1),
      ));

      final first = container.read(clustersProvider(testBin));
      final second = container.read(clustersProvider(testBin));
      expect(identical(first, second), isTrue);
    });
  });

  group('shared cluster index', () {
    test('two bins are computed from one spatial index', () {
      final (:container, :points) = _setup();

      points.set(_state(
        points: [_point(id: 'p1'), _point(id: 'p2', lat: 51.5009)],
        lastFetchPosition: _pos(51.5, -0.1),
      ));

      container.read(clustersProvider(kMinZoomBin));
      final treeAfterBinLow = container.read(clusterIndexProvider)!.tree;
      container.read(clustersProvider(kMaxZoomBin));
      final treeAfterBinHigh = container.read(clusterIndexProvider)!.tree;

      expect(identical(treeAfterBinLow, treeAfterBinHigh), isTrue);
    });

    test('score-only update reuses the index (fingerprint guard)', () {
      final (:container, :points) = _setup();

      final p1 = _point(id: 'p1', score: 1);
      final p2 = _point(id: 'p2', lat: 51.5009, score: 2);
      points.set(_state(points: [p1, p2], lastFetchPosition: _pos(51.5, -0.1)));
      final before = container.read(clusterIndexProvider)!.tree;

      // New columns instance, same ids/positions, changed score — the shape a
      // refreshScores emission has.
      points.set(_state(
        points: [_point(id: 'p1', score: 99), p2],
        lastFetchPosition: _pos(51.5, -0.1),
      ));
      final after = container.read(clusterIndexProvider)!.tree;

      expect(identical(before, after), isTrue);
    });

    test('a moved point rebuilds the index', () {
      final (:container, :points) = _setup();

      points.set(_state(
        points: [_point(id: 'p1'), _point(id: 'p2', lat: 51.5009)],
        lastFetchPosition: _pos(51.5, -0.1),
      ));
      final before = container.read(clusterIndexProvider)!.tree;

      points.set(_state(
        points: [_point(id: 'p1', lat: 51.502), _point(id: 'p2', lat: 51.5009)],
        lastFetchPosition: _pos(51.5, -0.1),
      ));
      final after = container.read(clusterIndexProvider)!.tree;

      expect(identical(before, after), isFalse);
    });

    test('an added point rebuilds the index', () {
      final (:container, :points) = _setup();

      points.set(_state(
        points: [_point(id: 'p1')],
        lastFetchPosition: _pos(51.5, -0.1),
      ));
      final before = container.read(clusterIndexProvider)!.tree;

      points.set(_state(
        points: [_point(id: 'p1'), _point(id: 'p2', lat: 51.5009)],
        lastFetchPosition: _pos(51.5, -0.1),
      ));
      final after = container.read(clusterIndexProvider)!.tree;

      expect(identical(before, after), isFalse);
    });

    test('a months-only filter change does not recompute clusters', () {
      final (:container, :points) = _setup();

      points.set(_state(
        points: [_point(id: 'p1')],
        lastFetchPosition: _pos(51.5, -0.1),
      ));
      final before = container.read(clustersProvider(testBin));

      container.read(filterProvider.notifier).setMonths([1, 2, 3]);
      final after = container.read(clustersProvider(testBin));

      expect(identical(before, after), isTrue);
    });

    test('a position-only update does not recompute clusters', () {
      final (:container, :points) = _setup();

      final samePoints = [_point(id: 'p1')];
      final sameColumns = _columns(samePoints);
      points.set(MapState(
        near: sameColumns,
        far: const <FarCell>[],
        isLoading: false,
        isSweeping: false,
        lastFetchPosition: _pos(51.5, -0.1),
      ));
      final before = container.read(clustersProvider(testBin));

      // Same columns instance, new fetch position — the shape of an empty delta.
      points.set(MapState(
        near: sameColumns,
        far: const <FarCell>[],
        isLoading: false,
        isSweeping: false,
        lastFetchPosition: _pos(51.5004, -0.1),
      ));
      final after = container.read(clustersProvider(testBin));

      expect(identical(before, after), isTrue);
    });
  });
}
