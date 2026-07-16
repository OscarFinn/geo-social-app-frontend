import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:geolocator/geolocator.dart';
import 'package:geo_social/core/engines/clustering/marker_cluster.dart';
import 'package:geo_social/core/engines/clustering/zoom_radius.dart';
import 'package:geo_social/core/models/near_point_columns.dart';
import 'package:geo_social/core/models/far_cell.dart';
import 'package:geo_social/features/map/cluster_index_provider.dart';
import 'package:geo_social/features/map/clusters_provider.dart';
import 'package:geo_social/features/map/map_director_provider.dart';
import 'package:geo_social/core/filter/filter_provider.dart';
import 'package:geo_social/features/map/map_fetch_provider.dart';
import 'package:geo_social/features/map/cluster_bin_provider.dart';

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

typedef _Row = ({
  String id,
  double lat,
  double lng,
  int score,
  int publishedAtUnix,
});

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
  sweepPosition: lastFetchPosition,
);

List<String> _memberIds(List<MarkerCluster> clusters) =>
    clusters.expand((c) => c.memberIds).toList();

// The effective distance at a bin's own midpoint zoom, at the reference
// latitude/ratio — decisively inside the bin regardless of hysteresis, so
// tests can drive clusterBinProvider straight to a target bin.
double _dEffForBin(int bin) => effectiveDistanceMetres(
  zoom: bin + 0.5,
  latDeg: kClusterBinReferenceLatDeg,
  viewportRatio: 1.0,
);

// ── Container factory ─────────────────────────────────────────────────────────

({ProviderContainer container, FakeMapNotifier points}) _setup({
  int? clusterRenderBin,
}) {
  final fakePoints = FakeMapNotifier();

  final container = ProviderContainer(
    overrides: [
      mapDataProvider.overrideWith(() => fakePoints),
      if (clusterRenderBin != null)
        mapDirectorProvider.overrideWithValue(
          MapDirector(clusterRenderBin: clusterRenderBin),
        ),
    ],
  );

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

  final centre = _pos(51.5, -0.1);

  group('clustersProvider', () {
    test('returns empty list when no points are loaded', () {
      final (:container, :points) = _setup();

      expect(container.read(clustersProvider), isEmpty);
    });

    test('a single bin merges co-located points into one cluster', () {
      final (:container, :points) = _setup();
      points.set(
        _state(
          points: [
            _point(id: 'p1'),
            _point(id: 'p2'),
          ],
          lastFetchPosition: centre,
        ),
      );
      container
          .read(clusterBinProvider.notifier)
          .update(_dEffForBin(kMinZoomBin));

      final clusters = container.read(clustersProvider);
      expect(clusters, hasLength(1));
      expect(_memberIds(clusters), containsAll(['p1', 'p2']));
    });

    test('recomputes when the point set changes', () {
      final (:container, :points) = _setup();
      container.listen(clustersProvider, (_, _) {}, fireImmediately: true);
      container
          .read(clusterBinProvider.notifier)
          .update(_dEffForBin(kMinZoomBin));

      points.set(
        _state(
          points: [
            _point(id: 'p1'),
            _point(id: 'p2'),
          ],
          lastFetchPosition: centre,
        ),
      );

      // Both points are close enough to merge into one cluster at this bin.
      expect(
        _memberIds(container.read(clustersProvider)),
        containsAll(['p1', 'p2']),
      );
    });

    test(
      'recomputes when sort flips — score sort seeds highest-score point first',
      () {
        final (:container, :points) = _setup();
        container.listen(clustersProvider, (_, _) {}, fireImmediately: true);
        container
            .read(clusterBinProvider.notifier)
            .update(_dEffForBin(kMinZoomBin));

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
        points.set(_state(points: [p1, p2], lastFetchPosition: centre));

        // Score sort: p1 (score 10) seeds first.
        container.read(filterProvider.notifier).setSort('score');
        var bands = container.read(clustersProvider);
        expect(bands.first.seed.id, 'p1');

        // Recency sort: p2 (newer) seeds first.
        container.read(filterProvider.notifier).setSort('new');
        bands = container.read(clustersProvider);
        expect(bands.first.seed.id, 'p2');
      },
    );

    test('recomputes when scores are updated via refreshScores', () {
      final (:container, :points) = _setup();
      container.listen(clustersProvider, (_, _) {}, fireImmediately: true);
      container
          .read(clusterBinProvider.notifier)
          .update(_dEffForBin(kMinZoomBin));
      container.read(filterProvider.notifier).setSort('score');

      final p1 = _point(id: 'p1', lat: 51.5, lng: -0.1, score: 1);
      final p2 = _point(id: 'p2', lat: 51.518, lng: -0.1, score: 10);
      points.set(_state(points: [p1, p2], lastFetchPosition: centre));

      // p2 seeds first (score 10).
      expect(container.read(clustersProvider).first.seed.id, 'p2');

      // Simulate refreshScores giving p1 a higher score.
      final updatedP1 = _point(id: 'p1', lat: 51.5, lng: -0.1, score: 99);
      points.set(_state(points: [updatedP1, p2], lastFetchPosition: centre));

      // p1 now seeds first (score 99).
      expect(container.read(clustersProvider).first.seed.id, 'p1');
    });

    test('same data and same bin returns a stable (identical) result', () {
      final (:container, :points) = _setup();
      container
          .read(clusterBinProvider.notifier)
          .update(_dEffForBin(kMinZoomBin));

      points.set(
        _state(
          points: [_point(id: 'p1')],
          lastFetchPosition: centre,
        ),
      );

      final first = container.read(clustersProvider);
      final second = container.read(clustersProvider);
      expect(identical(first, second), isTrue);
    });

    test(
      'a bin change changes the absorption radius and reclusters accordingly',
      () {
        final (:container, :points) = _setup();

        // Two points ~100 m apart.
        final p1 = _point(id: 'p1', lat: 51.5, lng: -0.1, score: 10);
        final p2 = _point(
          id: 'p2',
          lat: 51.5009,
          lng: -0.1,
          score: 1,
        ); // ~100 m
        points.set(_state(points: [p1, p2], lastFetchPosition: centre));

        // Lowest bin (large radius) — both points merge into one cluster, at
        // the radius the bin's midpoint zoom implies.
        container
            .read(clusterBinProvider.notifier)
            .update(_dEffForBin(kMinZoomBin));
        final low = container.read(clustersProvider);
        expect(low, hasLength(1));
        expect(low.single.radiusMetres, absorptionRadiusForBin(kMinZoomBin));

        // Highest bin (small radius) — points are too far apart to merge.
        container
            .read(clusterBinProvider.notifier)
            .update(_dEffForBin(kMaxZoomBin));
        final high = container.read(clustersProvider);
        expect(high, hasLength(2));
        for (final c in high) {
          expect(c.radiusMetres, absorptionRadiusForBin(kMaxZoomBin));
        }
      },
    );

    test('clusterRenderBin overrides the live zoom bin', () {
      final (:container, :points) = _setup(clusterRenderBin: kMaxZoomBin);
      // Live bin says "merge" (kMinZoomBin's radius is large); the frozen
      // clusterRenderBin should win and split them instead.
      container
          .read(clusterBinProvider.notifier)
          .update(_dEffForBin(kMinZoomBin));

      final p1 = _point(id: 'p1', lat: 51.5, lng: -0.1, score: 10);
      final p2 = _point(id: 'p2', lat: 51.5009, lng: -0.1, score: 1); // ~100 m
      points.set(_state(points: [p1, p2], lastFetchPosition: centre));

      final clusters = container.read(clustersProvider);
      expect(clusters, hasLength(2));
      for (final c in clusters) {
        expect(c.radiusMetres, absorptionRadiusForBin(kMaxZoomBin));
      }
    });
  });

  group('shared cluster index', () {
    test('two bins are computed from one spatial index', () {
      final (:container, :points) = _setup();

      points.set(
        _state(
          points: [
            _point(id: 'p1'),
            _point(id: 'p2', lat: 51.5009),
          ],
          lastFetchPosition: centre,
        ),
      );

      container
          .read(clusterBinProvider.notifier)
          .update(_dEffForBin(kMinZoomBin));
      container.read(clustersProvider);
      final treeAfterLow = container.read(clusterIndexProvider)!.tree;

      container
          .read(clusterBinProvider.notifier)
          .update(_dEffForBin(kMaxZoomBin));
      container.read(clustersProvider);
      final treeAfterHigh = container.read(clusterIndexProvider)!.tree;

      expect(identical(treeAfterLow, treeAfterHigh), isTrue);
    });

    test('score-only update reuses the index (fingerprint guard)', () {
      final (:container, :points) = _setup();

      final p1 = _point(id: 'p1', score: 1);
      final p2 = _point(id: 'p2', lat: 51.5009, score: 2);
      points.set(_state(points: [p1, p2], lastFetchPosition: centre));
      final before = container.read(clusterIndexProvider)!.tree;

      // New columns instance, same ids/positions, changed score — the shape a
      // refreshScores emission has.
      points.set(
        _state(
          points: [
            _point(id: 'p1', score: 99),
            p2,
          ],
          lastFetchPosition: centre,
        ),
      );
      final after = container.read(clusterIndexProvider)!.tree;

      expect(identical(before, after), isTrue);
    });

    test('a moved point rebuilds the index', () {
      final (:container, :points) = _setup();

      points.set(
        _state(
          points: [
            _point(id: 'p1'),
            _point(id: 'p2', lat: 51.5009),
          ],
          lastFetchPosition: centre,
        ),
      );
      final before = container.read(clusterIndexProvider)!.tree;

      points.set(
        _state(
          points: [
            _point(id: 'p1', lat: 51.502),
            _point(id: 'p2', lat: 51.5009),
          ],
          lastFetchPosition: centre,
        ),
      );
      final after = container.read(clusterIndexProvider)!.tree;

      expect(identical(before, after), isFalse);
    });

    test('an added point rebuilds the index', () {
      final (:container, :points) = _setup();

      points.set(
        _state(
          points: [_point(id: 'p1')],
          lastFetchPosition: centre,
        ),
      );
      final before = container.read(clusterIndexProvider)!.tree;

      points.set(
        _state(
          points: [
            _point(id: 'p1'),
            _point(id: 'p2', lat: 51.5009),
          ],
          lastFetchPosition: centre,
        ),
      );
      final after = container.read(clusterIndexProvider)!.tree;

      expect(identical(before, after), isFalse);
    });

    test('a months-only filter change does not recompute clusters', () {
      final (:container, :points) = _setup();
      container
          .read(clusterBinProvider.notifier)
          .update(_dEffForBin(kMinZoomBin));

      points.set(
        _state(
          points: [_point(id: 'p1')],
          lastFetchPosition: centre,
        ),
      );
      final before = container.read(clustersProvider);

      container.read(filterProvider.notifier).setMonths([1, 2, 3]);
      final after = container.read(clustersProvider);

      expect(identical(before, after), isTrue);
    });

    test('a position-only update does not recompute clusters', () {
      final (:container, :points) = _setup();
      container
          .read(clusterBinProvider.notifier)
          .update(_dEffForBin(kMinZoomBin));

      final samePoints = [_point(id: 'p1')];
      final sameColumns = _columns(samePoints);
      points.set(
        MapState(
          near: sameColumns,
          far: const <FarCell>[],
          isLoading: false,
          isSweeping: false,
          lastFetchPosition: centre,
        ),
      );
      final before = container.read(clustersProvider);

      // Same columns instance, new fetch position — the shape of an empty delta.
      points.set(
        MapState(
          near: sameColumns,
          far: const <FarCell>[],
          isLoading: false,
          isSweeping: false,
          lastFetchPosition: _pos(51.5004, -0.1),
        ),
      );
      final after = container.read(clustersProvider);

      expect(identical(before, after), isTrue);
    });
  });
}
