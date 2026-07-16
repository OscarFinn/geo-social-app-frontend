import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:geolocator/geolocator.dart';
import 'package:geo_social/core/engines/clustering/zoom_radius.dart';
import 'package:geo_social/core/models/near_point_columns.dart';
import 'package:geo_social/core/models/far_cell.dart';
import 'package:geo_social/features/map/cluster_index_provider.dart';
import 'package:geo_social/features/map/clusters_provider.dart';
import 'package:geo_social/core/filter/filter_provider.dart';
import 'package:geo_social/features/map/map_fetch_provider.dart';
import 'package:geo_social/features/map/cluster_bin_provider.dart';

// ── Fake notifier ─────────────────────────────────────────────────────────────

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

typedef _Row = ({String id, double lat, double lng, int score});

_Row _point({
  required String id,
  double lat = 51.5,
  double lng = -0.1,
  int score = 0,
}) => (id: id, lat: lat, lng: lng, score: score);

/// Builds a [NearPointColumns] from test rows. Each call allocates fresh
/// typed-data arrays, so two lists built from the same rows are equal in
/// value but never `identical` — this is what makes the "score refresh
/// reuses the identity fast path" test meaningful: it must reuse the same
/// underlying arrays, not merely equal ones.
NearPointColumns _columns(List<_Row> rows) {
  final n = rows.length;
  return NearPointColumns(
    ids: [for (final r in rows) r.id],
    lats: Float64List.fromList([for (final r in rows) r.lat]),
    lngs: Float64List.fromList([for (final r in rows) r.lng]),
    scores: Int32List.fromList([for (final r in rows) r.score]),
    publishedAtTimestamps: Int64List(n),
    flags: Uint8List(n),
  );
}

MapState _state({
  required List<_Row> points,
  required Position lastFetchPosition,
  NearPointColumns? near,
  Position? sweepPosition,
}) => MapState(
  near: near ?? _columns(points),
  far: const <FarCell>[],
  isLoading: false,
  isSweeping: false,
  lastFetchPosition: lastFetchPosition,
  sweepPosition: sweepPosition ?? lastFetchPosition,
);

// The effective distance at a bin's own midpoint zoom, at the reference
// latitude/ratio — decisively inside the bin regardless of hysteresis, so
// tests can drive clusterBinProvider straight to a target bin.
double _dEffForBin(int bin) => effectiveDistanceMetres(
  zoom: bin + 0.5,
  latDeg: kClusterBinReferenceLatDeg,
  viewportRatio: 1.0,
);

({ProviderContainer container, FakeMapNotifier points}) _setup() {
  final fake = FakeMapNotifier();
  final container = ProviderContainer(
    overrides: [mapDataProvider.overrideWith(() => fake)],
  );
  addTearDown(container.dispose);
  container.read(mapDataProvider); // initialise
  return (container: container, points: fake);
}

// ── Tests ─────────────────────────────────────────────────────────────────────

void main() {
  group('clusterIndexProvider', () {
    test(
      'months filter change does not rebuild the index or recompute clusters',
      () {
        final (:container, :points) = _setup();
        container
            .read(clusterBinProvider.notifier)
            .update(_dEffForBin(kMinZoomBin));
        container.listen(clustersProvider, (_, _) {}, fireImmediately: true);

        points.set(
          _state(
            points: [_point(id: 'p1')],
            lastFetchPosition: _pos(51.5, -0.1),
          ),
        );

        var clusterFires = 0;
        container.listen(
          clustersProvider,
          (_, _) => clusterFires++,
          fireImmediately: false,
        );

        container.read(filterProvider.notifier).setMonths([1, 2, 3]);

        expect(clusterFires, 0);
      },
    );

    test(
      'score refresh with same coordinate arrays returns the identical index instance',
      () {
        final (:container, :points) = _setup();
        container.listen(
          clusterIndexProvider,
          (_, _) {},
          fireImmediately: true,
        );

        final cols = _columns([
          _point(id: 'p1', score: 1),
          _point(id: 'p2', score: 2),
        ]);
        points.set(
          _state(
            points: const [],
            near: cols,
            lastFetchPosition: _pos(51.5, -0.1),
          ),
        );

        // Assert identity on .tree, not the record: record identity is
        // unspecified by the Dart spec (boxing), while KdTree is a class with
        // stable identity — and tree reuse is the contract being proven.
        final treeBefore = container.read(clusterIndexProvider)!.tree;

        // Same coordinate arrays (identity, not just value) — only scores
        // differ, exactly the shape a refreshScores emission produces via
        // MapNotifier._applyScores.
        final rescored = NearPointColumns(
          ids: cols.ids,
          lats: cols.lats,
          lngs: cols.lngs,
          scores: Int32List.fromList([99, 2]),
          publishedAtTimestamps: cols.publishedAtTimestamps,
          flags: cols.flags,
        );
        points.set(
          _state(
            points: const [],
            near: rescored,
            lastFetchPosition: _pos(51.5, -0.1),
          ),
        );

        final treeAfter = container.read(clusterIndexProvider)!.tree;
        expect(identical(treeBefore, treeAfter), isTrue);
      },
    );

    test(
      'index is available before a completed sweep, keyed on sweepPosition',
      () {
        final (:container, :points) = _setup();
        container.listen(
          clusterIndexProvider,
          (_, _) {},
          fireImmediately: true,
        );

        points.set(
          MapState(
            near: _columns([_point(id: 'p1')]),
            far: const <FarCell>[],
            isLoading: true,
            isSweeping: true,
            lastFetchPosition: null,
            sweepPosition: _pos(51.5, -0.1),
          ),
        );

        expect(container.read(clusterIndexProvider), isNotNull);
      },
    );

    test(
      'index rebuilds when sweepPosition moves even with identical point arrays',
      () {
        final (:container, :points) = _setup();
        container.listen(
          clusterIndexProvider,
          (_, _) {},
          fireImmediately: true,
        );

        final cols = _columns([_point(id: 'p1')]);
        points.set(
          _state(
            points: const [],
            near: cols,
            lastFetchPosition: _pos(51.5, -0.1),
            sweepPosition: _pos(51.5, -0.1),
          ),
        );
        final treeBefore = container.read(clusterIndexProvider)!.tree;

        // Same points array (identity, not just value) — only the origin moved,
        // simulating a teleport landing on an otherwise-unchanged cache.
        points.set(
          _state(
            points: const [],
            near: cols,
            lastFetchPosition: _pos(51.5, -0.1),
            sweepPosition: _pos(51.6, -0.1),
          ),
        );
        final treeAfter = container.read(clusterIndexProvider)!.tree;

        expect(identical(treeBefore, treeAfter), isFalse);
      },
    );

    test(
      'cache hits when points and origin are both unchanged, even across distinct Position instances',
      () {
        final (:container, :points) = _setup();
        container.listen(
          clusterIndexProvider,
          (_, _) {},
          fireImmediately: true,
        );

        final cols = _columns([_point(id: 'p1')]);
        points.set(
          _state(
            points: const [],
            near: cols,
            lastFetchPosition: _pos(51.5, -0.1),
            sweepPosition: _pos(51.5, -0.1),
          ),
        );
        final treeBefore = container.read(clusterIndexProvider)!.tree;

        // A fresh Position instance with the same lat/lng — origin equality
        // must compare value, not identity.
        points.set(
          _state(
            points: const [],
            near: cols,
            lastFetchPosition: _pos(51.5, -0.1),
            sweepPosition: _pos(51.5, -0.1),
          ),
        );
        final treeAfter = container.read(clusterIndexProvider)!.tree;

        expect(identical(treeBefore, treeAfter), isTrue);
      },
    );

    test('new columns with a moved point rebuilds the index', () {
      final (:container, :points) = _setup();
      container.listen(clusterIndexProvider, (_, _) {}, fireImmediately: true);

      points.set(
        _state(
          points: [_point(id: 'p1', lat: 51.5, lng: -0.1)],
          lastFetchPosition: _pos(51.5, -0.1),
        ),
      );

      final treeBefore = container.read(clusterIndexProvider)!.tree;

      points.set(
        _state(
          points: [
            _point(id: 'p1', lat: 51.501, lng: -0.1),
          ], // position changed
          lastFetchPosition: _pos(51.501, -0.1),
        ),
      );

      final treeAfter = container.read(clusterIndexProvider)!.tree;
      expect(identical(treeBefore, treeAfter), isFalse);
    });

    test(
      'two different zoom bins share the same index (built once per point-set change)',
      () {
        final (:container, :points) = _setup();
        container
            .read(clusterBinProvider.notifier)
            .update(_dEffForBin(kMinZoomBin));
        container.listen(clustersProvider, (_, _) {}, fireImmediately: true);

        var indexFires = 0;
        container.listen(
          clusterIndexProvider,
          (_, _) => indexFires++,
          fireImmediately: false,
        );

        points.set(
          _state(
            points: [_point(id: 'p1')],
            lastFetchPosition: _pos(51.5, -0.1),
          ),
        );

        // Read at one bin, then again at another — neither should trigger an
        // additional index build.
        container.read(clustersProvider);
        container
            .read(clusterBinProvider.notifier)
            .update(_dEffForBin(kMinZoomBin + 1));
        container.read(clustersProvider);

        expect(
          indexFires,
          1,
        ); // one build for the point-set change, shared by both readings
      },
    );
  });
}
