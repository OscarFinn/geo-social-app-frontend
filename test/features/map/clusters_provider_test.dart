import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:geolocator/geolocator.dart';
import 'package:geo_social/core/engines/clustering/marker_cluster.dart';
import 'package:geo_social/core/engines/clustering/zoom_radius.dart';
import 'package:geo_social/core/models/near_point_columns.dart';
import 'package:geo_social/core/models/far_cell.dart';
import 'package:geo_social/features/map/cluster_worker.dart';
import 'package:geo_social/features/map/cluster_worker_session.dart';
import 'package:geo_social/features/map/clusters_provider.dart';
import 'package:geo_social/features/map/map_director_provider.dart';
import 'package:geo_social/core/filter/filter_provider.dart';
import 'package:geo_social/features/map/map_fetch_provider.dart';
import 'package:geo_social/features/map/cluster_bin_provider.dart';

// ── Fakes ─────────────────────────────────────────────────────────────────────

// Extends the real notifier type so overrideWith type-checks, but overrides
// build() to skip all GPS/network wiring — state is driven by set() instead.
class FakeMapNotifier extends MapNotifier {
  @override
  MapState build() => MapState.initial();
  void set(MapState s) => state = s;
}

/// Wraps a real, isolate-free [ClusterWorkerSession] so replies are the
/// genuine clustering output, but gates every [cluster] call behind its own
/// [Completer] so a test decides exactly when a reply lands — the same
/// keep-previous/coalescing/stale-reply races the real worker's async round
/// trip creates, reproducible without a real isolate.
class FakeClusterCompute implements ClusterCompute {
  final _session = ClusterWorkerSession();

  int callCount = 0;
  final List<Completer<void>> gates = [];
  Object? _nextError;

  /// The next [cluster] call throws [error] (after its gate is released)
  /// instead of computing a reply.
  void throwNext(Object error) => _nextError = error;

  /// Releases the most recently issued call still waiting on its gate —
  /// safe to call blind because this notifier never has more than one
  /// worker call in flight at a time, so "most recent" is unambiguous.
  void releaseLatest() {
    for (final gate in gates.reversed) {
      if (!gate.isCompleted) {
        gate.complete();
        return;
      }
    }
  }

  @override
  Future<ClusterReply> cluster(
    SetPointsRequest points,
    ClusterRequest request,
  ) async {
    callCount++;
    final gate = Completer<void>();
    gates.add(gate);
    await gate.future;

    final error = _nextError;
    if (error != null) {
      _nextError = null;
      throw error;
    }

    _session.handle(points);
    return _session.handle(request) as ClusterReply;
  }

  @override
  void dispose() {}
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
  required Position sweepPosition,
  NearPointColumns? near,
}) => MapState(
  near: near ?? _columns(points),
  far: const <FarCell>[],
  isLoading: false,
  isSweeping: false,
  lastFetchPosition: sweepPosition,
  sweepPosition: sweepPosition,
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

final _centre = _pos(51.5, -0.1);

// ── Container factory ─────────────────────────────────────────────────────────

({ProviderContainer container, FakeMapNotifier points, FakeClusterCompute compute})
_setup({int? clusterRenderBin}) {
  final fakePoints = FakeMapNotifier();
  final compute = FakeClusterCompute();

  final container = ProviderContainer(
    overrides: [
      mapDataProvider.overrideWith(() => fakePoints),
      clusterWorkerProvider.overrideWithValue(compute),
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

  return (container: container, points: fakePoints, compute: compute);
}

// ── Tests ─────────────────────────────────────────────────────────────────────

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => FlutterSecureStorage.setMockInitialValues({}));

  group('clustersProvider — basics', () {
    test('empty near yields const [] with no worker call', () {
      final (:container, :points, :compute) = _setup();

      expect(container.read(clustersProvider), isEmpty);
      expect(compute.callCount, 0);
    });

    test('a single bin merges co-located points into one cluster', () async {
      final (:container, :points, :compute) = _setup();
      container
          .read(clusterBinProvider.notifier)
          .update(_dEffForBin(kMinZoomBin));
      points.set(
        _state(
          points: [_point(id: 'p1'), _point(id: 'p2')],
          sweepPosition: _centre,
        ),
      );

      container.read(clustersProvider); // memo miss → dispatch, gated
      compute.releaseLatest();
      await container.read(clustersProvider.notifier).whenSettled();

      final clusters = container.read(clustersProvider);
      expect(clusters, hasLength(1));
      expect(_memberIds(clusters), containsAll(['p1', 'p2']));
    });

    test('recomputes when the point set changes', () async {
      final (:container, :points, :compute) = _setup();
      container
          .read(clusterBinProvider.notifier)
          .update(_dEffForBin(kMinZoomBin));

      points.set(
        _state(points: [_point(id: 'p1')], sweepPosition: _centre),
      );
      container.read(clustersProvider);
      compute.releaseLatest();
      await container.read(clustersProvider.notifier).whenSettled();
      expect(_memberIds(container.read(clustersProvider)), ['p1']);

      points.set(
        _state(
          points: [_point(id: 'p1'), _point(id: 'p2')],
          sweepPosition: _centre,
        ),
      );
      container.read(clustersProvider);
      compute.releaseLatest();
      await container.read(clustersProvider.notifier).whenSettled();

      expect(
        _memberIds(container.read(clustersProvider)),
        containsAll(['p1', 'p2']),
      );
    });

    test(
      'near becoming empty again clears state back to an empty list',
      () async {
        final (:container, :points, :compute) = _setup();
        container
            .read(clusterBinProvider.notifier)
            .update(_dEffForBin(kMinZoomBin));
        points.set(
          _state(points: [_point(id: 'p1')], sweepPosition: _centre),
        );
        container.read(clustersProvider);
        compute.releaseLatest();
        await container.read(clustersProvider.notifier).whenSettled();
        expect(container.read(clustersProvider), isNotEmpty);

        points.set(MapState.initial());

        expect(container.read(clustersProvider), isEmpty);
      },
    );

    test(
      'sort flip round trip: new sort recomputes, flipping back hits the memo',
      () async {
        final (:container, :points, :compute) = _setup();
        container
            .read(clusterBinProvider.notifier)
            .update(_dEffForBin(kMinZoomBin));

        // p1 has the higher score, p2 is more recent — placed 2 km apart so
        // they stay separate regardless of sort, letting us assert seeding.
        final p1 = _point(
          id: 'p1',
          score: 10,
          publishedAt: DateTime.utc(2026, 1, 1),
        );
        final p2 = _point(
          id: 'p2',
          lat: 51.518,
          score: 1,
          publishedAt: DateTime.utc(2026, 6, 1),
        );
        points.set(_state(points: [p1, p2], sweepPosition: _centre));

        container.read(clustersProvider); // score sort (default), dispatch #1
        compute.releaseLatest();
        await container.read(clustersProvider.notifier).whenSettled();
        expect(container.read(clustersProvider).first.seed.id, 'p1');

        container.read(filterProvider.notifier).setSort('new');
        container.read(clustersProvider); // recency sort, dispatch #2
        expect(compute.callCount, 2);
        compute.releaseLatest();
        await container.read(clustersProvider.notifier).whenSettled();
        expect(container.read(clustersProvider).first.seed.id, 'p2');

        container.read(filterProvider.notifier).setSort('score');
        final flippedBack = container.read(clustersProvider); // memo hit
        expect(compute.callCount, 2, reason: 'flipping back to score hits the memo');
        expect(flippedBack.first.seed.id, 'p1');
      },
    );

    test('clusterRenderBin overrides the live zoom bin', () async {
      final (:container, :points, :compute) = _setup(
        clusterRenderBin: kMaxZoomBin,
      );
      // Live bin says "merge" (kMinZoomBin's radius is large); the frozen
      // clusterRenderBin should win and split them instead.
      container
          .read(clusterBinProvider.notifier)
          .update(_dEffForBin(kMinZoomBin));

      final p1 = _point(id: 'p1', score: 10);
      final p2 = _point(id: 'p2', lat: 51.5009, score: 1); // ~100 m
      points.set(_state(points: [p1, p2], sweepPosition: _centre));

      container.read(clustersProvider);
      compute.releaseLatest();
      await container.read(clustersProvider.notifier).whenSettled();

      final clusters = container.read(clustersProvider);
      expect(clusters, hasLength(2));
      for (final c in clusters) {
        expect(c.radiusMetres, absorptionRadiusForBin(kMaxZoomBin));
      }
    });
  });

  group('clustersProvider — input scoping', () {
    test('a months-only filter change does not recompute clusters', () async {
      final (:container, :points, :compute) = _setup();
      container
          .read(clusterBinProvider.notifier)
          .update(_dEffForBin(kMinZoomBin));
      points.set(
        _state(points: [_point(id: 'p1')], sweepPosition: _centre),
      );
      container.read(clustersProvider);
      compute.releaseLatest();
      await container.read(clustersProvider.notifier).whenSettled();
      final before = container.read(clustersProvider);

      container.read(filterProvider.notifier).setMonths([1, 2, 3]);
      final after = container.read(clustersProvider);

      expect(identical(before, after), isTrue);
      expect(compute.callCount, 1);
    });

    test('a position-only update does not recompute clusters', () async {
      final (:container, :points, :compute) = _setup();
      container
          .read(clusterBinProvider.notifier)
          .update(_dEffForBin(kMinZoomBin));

      final sameColumns = _columns([_point(id: 'p1')]);
      points.set(
        _state(points: const [], near: sameColumns, sweepPosition: _centre),
      );
      container.read(clustersProvider);
      compute.releaseLatest();
      await container.read(clustersProvider.notifier).whenSettled();
      final before = container.read(clustersProvider);

      // Same columns instance and sweep origin, new lastFetchPosition — the
      // shape of an empty delta committing.
      points.set(
        MapState(
          near: sameColumns,
          far: const <FarCell>[],
          isLoading: false,
          isSweeping: false,
          lastFetchPosition: _pos(51.5004, -0.1),
          sweepPosition: _centre,
        ),
      );
      final after = container.read(clustersProvider);

      expect(identical(before, after), isTrue);
      expect(compute.callCount, 1);
    });
  });

  group('clustersProvider — coalescing', () {
    test(
      'keep-previous: while a reply is gated, the provider still serves the previous list',
      () async {
        final (:container, :points, :compute) = _setup();
        container
            .read(clusterBinProvider.notifier)
            .update(_dEffForBin(kMinZoomBin));

        points.set(
          _state(points: [_point(id: 'p1')], sweepPosition: _centre),
        );
        container.read(clustersProvider);
        compute.releaseLatest();
        await container.read(clustersProvider.notifier).whenSettled();
        final established = container.read(clustersProvider);
        expect(established, hasLength(1));

        points.set(
          _state(
            points: [_point(id: 'p1'), _point(id: 'p2', lat: 51.6)],
            sweepPosition: _centre,
          ),
        );
        final duringFlight = container.read(clustersProvider);

        expect(identical(duringFlight, established), isTrue);
        expect(compute.callCount, 2);
      },
    );

    test(
      'latest-wins: three rapid updates while gated collapse to two calls, newest wins',
      () async {
        final (:container, :points, :compute) = _setup();
        container
            .read(clusterBinProvider.notifier)
            .update(_dEffForBin(kMinZoomBin));

        points.set(
          _state(points: [_point(id: 'p1')], sweepPosition: _centre),
        );
        container.read(clustersProvider); // dispatch #1, gated
        expect(compute.callCount, 1);

        points.set(
          _state(
            points: [_point(id: 'p1'), _point(id: 'p2', lat: 51.501)],
            sweepPosition: _centre,
          ),
        );
        container.read(clustersProvider); // becomes pending
        points.set(
          _state(
            points: [
              _point(id: 'p1'),
              _point(id: 'p2', lat: 51.501),
              _point(id: 'p3', lat: 51.502),
            ],
            sweepPosition: _centre,
          ),
        );
        container.read(clustersProvider); // overwrites pending
        points.set(
          _state(
            points: [
              _point(id: 'p1'),
              _point(id: 'p2', lat: 51.501),
              _point(id: 'p3', lat: 51.502),
              _point(id: 'p4', lat: 51.503),
            ],
            sweepPosition: _centre,
          ),
        );
        container.read(clustersProvider); // overwrites pending again

        expect(compute.callCount, 1, reason: 'the middle updates are never sent');

        compute.releaseLatest(); // call #1 completes
        await pumpEventQueue(); // lets the pending dispatch (call #2) fire
        expect(compute.callCount, 2);

        compute.releaseLatest(); // call #2 completes
        await container.read(clustersProvider.notifier).whenSettled();

        expect(compute.callCount, 2);
        expect(
          _memberIds(container.read(clustersProvider)),
          containsAll(['p1', 'p2', 'p3', 'p4']),
        );
      },
    );
  });

  group('clustersProvider — memo', () {
    test(
      'bin A → B → A with unchanged data: two calls, the third is instant',
      () async {
        final (:container, :points, :compute) = _setup();
        points.set(
          _state(
            points: [_point(id: 'p1'), _point(id: 'p2', lat: 51.5009)],
            sweepPosition: _centre,
          ),
        );

        container
            .read(clusterBinProvider.notifier)
            .update(_dEffForBin(kMinZoomBin));
        container.read(clustersProvider);
        compute.releaseLatest();
        await container.read(clustersProvider.notifier).whenSettled();
        final binA = container.read(clustersProvider);
        expect(compute.callCount, 1);

        container
            .read(clusterBinProvider.notifier)
            .update(_dEffForBin(kMaxZoomBin));
        container.read(clustersProvider);
        compute.releaseLatest();
        await container.read(clustersProvider.notifier).whenSettled();
        final binB = container.read(clustersProvider);
        expect(compute.callCount, 2);
        expect(binA.length == binB.length, isFalse);

        container
            .read(clusterBinProvider.notifier)
            .update(_dEffForBin(kMinZoomBin));
        final thirdVisit = container.read(clustersProvider); // memo hit

        expect(compute.callCount, 2, reason: 'no third call — memo hit');
        expect(thirdVisit.length, binA.length);
        expect(
          thirdVisit.first.radiusMetres,
          absorptionRadiusForBin(kMinZoomBin),
        );
      },
    );

    test(
      'a new near instance clears the memo, forcing a second compute for the same bin',
      () async {
        final (:container, :points, :compute) = _setup();
        container
            .read(clusterBinProvider.notifier)
            .update(_dEffForBin(kMinZoomBin));

        points.set(
          _state(points: [_point(id: 'p1')], sweepPosition: _centre),
        );
        container.read(clustersProvider);
        compute.releaseLatest();
        await container.read(clustersProvider.notifier).whenSettled();
        expect(compute.callCount, 1);

        points.set(
          _state(
            points: [_point(id: 'p1'), _point(id: 'p2', lat: 51.5009)],
            sweepPosition: _centre,
          ),
        );
        container.read(clustersProvider); // new generation → memo cleared → miss

        expect(compute.callCount, 2);
        compute.releaseLatest();
        await container.read(clustersProvider.notifier).whenSettled();
      },
    );

    test(
      'memo evicts the least-recently-used entry past maxMemoEntries',
      () async {
        final points = FakeMapNotifier();
        final compute = FakeClusterCompute();
        final container = ProviderContainer(
          overrides: [
            mapDataProvider.overrideWith(() => points),
            clusterWorkerProvider.overrideWithValue(compute),
            clustersProvider.overrideWith(() => ClustersNotifier(maxMemoEntries: 2)),
          ],
        );
        addTearDown(container.dispose);
        container.listen(mapDataProvider, (_, _) {}, fireImmediately: true);

        points.set(
          _state(
            points: [_point(id: 'p1'), _point(id: 'p2', lat: 51.5009)],
            sweepPosition: _centre,
          ),
        );

        Future<void> visitBin(int bin) async {
          container.read(clusterBinProvider.notifier).update(_dEffForBin(bin));
          final before = compute.callCount;
          container.read(clustersProvider);
          if (compute.callCount > before) {
            compute.releaseLatest();
            await container.read(clustersProvider.notifier).whenSettled();
          }
        }

        await visitBin(kMinZoomBin); // A — memo: [A]
        await visitBin(kMinZoomBin + 1); // B — memo: [A, B]
        await visitBin(kMinZoomBin + 2); // C — evicts A, memo: [B, C]
        expect(compute.callCount, 3);

        await visitBin(kMinZoomBin); // A again — evicted, must recompute
        expect(compute.callCount, 4);
      },
    );
  });

  group("clustersProvider — owner's stale-reply rule", () {
    test(
      'a generation-stale reply matching sort/bin/origin is served but not memoized',
      () async {
        final (:container, :points, :compute) = _setup();
        container
            .read(clusterBinProvider.notifier)
            .update(_dEffForBin(kMinZoomBin));
        final notifier = container.read(clustersProvider.notifier);

        final nearV1 = _columns([_point(id: 'p1')]);
        points.set(_state(points: const [], near: nearV1, sweepPosition: _centre));
        container.read(clustersProvider); // dispatch #1 (gen 1), gated
        expect(compute.callCount, 1);

        final nearV2 = _columns([
          _point(id: 'p1'),
          _point(id: 'p2', lat: 51.5009),
        ]);
        points.set(_state(points: const [], near: nearV2, sweepPosition: _centre));
        container.read(clustersProvider); // gen bumps to 2 → miss → becomes pending
        expect(notifier.debugMemoLength, 0);

        compute.releaseLatest(); // gen-1 reply arrives; desired is gen 2 now
        await pumpEventQueue();

        // Served — sort/bin/origin still match, so this is fresher than
        // whatever was showing, even though it's not the full gen-2 answer.
        expect(_memberIds(container.read(clustersProvider)), ['p1']);
        expect(notifier.debugMemoLength, 0, reason: 'a generation-stale reply is never memoized');
        expect(compute.callCount, 2, reason: 'the pending gen-2 request was dispatched next');

        compute.releaseLatest(); // the legitimate gen-2 reply
        await container.read(clustersProvider.notifier).whenSettled();

        expect(notifier.debugMemoLength, 1, reason: 'an exact-match reply IS memoized');
        expect(
          _memberIds(container.read(clustersProvider)),
          containsAll(['p1', 'p2']),
        );
      },
    );

    test('a reply arriving after the bin changed is dropped, state untouched', () async {
      final (:container, :points, :compute) = _setup();
      container
          .read(clusterBinProvider.notifier)
          .update(_dEffForBin(kMinZoomBin));

      final nearV1 = _columns([_point(id: 'p1')]);
      points.set(_state(points: const [], near: nearV1, sweepPosition: _centre));
      container.read(clustersProvider); // dispatch #1 (bin A, gen 1)
      compute.releaseLatest();
      await container.read(clustersProvider.notifier).whenSettled();
      final established = container.read(clustersProvider);
      expect(established, hasLength(1));

      // A genuinely new near instance, same bin — bumps generation, forces a
      // fresh in-flight call this test can then invalidate via a bin change.
      final nearV2 = _columns([_point(id: 'p1'), _point(id: 'p2', lat: 51.5009)]);
      points.set(_state(points: const [], near: nearV2, sweepPosition: _centre));
      container.read(clustersProvider); // dispatch #2 (bin A, gen 2), gated
      expect(compute.callCount, 2);

      container
          .read(clusterBinProvider.notifier)
          .update(_dEffForBin(kMaxZoomBin)); // bin changes while #2 is gated
      final duringFlight = container.read(clustersProvider);
      expect(identical(duringFlight, established), isTrue);

      compute.releaseLatest(); // #2's reply (bin A) arrives; desired is bin B now
      await pumpEventQueue();

      expect(
        identical(container.read(clustersProvider), established),
        isTrue,
        reason: 'sort/bin/origin no longer match — dropped, not served',
      );
      expect(compute.callCount, 3, reason: 'the pending bin-B request was dispatched next');
    });
  });

  group('clustersProvider — worker failure', () {
    test('a worker exception keeps the last-good list and does not throw', () async {
      final (:container, :points, :compute) = _setup();
      container
          .read(clusterBinProvider.notifier)
          .update(_dEffForBin(kMinZoomBin));

      points.set(
        _state(points: [_point(id: 'p1')], sweepPosition: _centre),
      );
      container.read(clustersProvider);
      compute.releaseLatest();
      await container.read(clustersProvider.notifier).whenSettled();
      final established = container.read(clustersProvider);
      expect(established, isNotEmpty);

      compute.throwNext(ClusterWorkerException('boom'));
      points.set(
        _state(
          points: [_point(id: 'p1'), _point(id: 'p2', lat: 51.5009)],
          sweepPosition: _centre,
        ),
      );
      container.read(clustersProvider);
      compute.releaseLatest();
      await container.read(clustersProvider.notifier).whenSettled();

      expect(identical(container.read(clustersProvider), established), isTrue);
    });
  });

  group('clustersProvider — disposal', () {
    test('disposal mid-flight: no throw, no state write after dispose', () async {
      final (:container, :points, :compute) = _setup();
      container
          .read(clusterBinProvider.notifier)
          .update(_dEffForBin(kMinZoomBin));
      points.set(
        _state(points: [_point(id: 'p1')], sweepPosition: _centre),
      );

      container.read(clustersProvider); // dispatch, gated
      expect(compute.callCount, 1);

      container.dispose();
      compute.releaseLatest();

      // If the disposal guard were missing, completing the reply would try
      // to write state through a disposed provider element and throw inside
      // the .then callback — an uncaught async error that fails this test.
      await pumpEventQueue();
    });
  });
}
