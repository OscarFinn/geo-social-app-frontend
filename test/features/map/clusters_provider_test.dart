import 'dart:async';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:geolocator/geolocator.dart';
import 'package:geo_social/core/engines/clustering/near_point_clusterer.dart'
    show ClusterSort;
import 'package:geo_social/core/engines/clustering/marker_cluster.dart';
import 'package:geo_social/core/engines/clustering/projection.dart';
import 'package:geo_social/core/engines/clustering/zoom_radius.dart';
import 'package:geo_social/core/models/near_point_columns.dart';
import 'package:geo_social/core/models/far_cell.dart';
import 'package:geo_social/core/navigation/panel_stack_provider.dart';
import 'package:geo_social/core/observability/settle_profile.dart';
import 'package:geo_social/features/map/cluster_worker.dart';
import 'package:geo_social/features/map/cluster_worker_session.dart';
import 'package:geo_social/features/map/clusters_provider.dart';
import 'package:geo_social/features/map/map_sort_provider.dart';
import 'package:geo_social/core/auth/auth_provider.dart';
import 'package:geo_social/core/filter/filter_provider.dart';
import 'package:geo_social/core/filter/filter_state.dart';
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

  /// Every [ClusterRequest] actually dispatched, in call order — lets tests
  /// inspect what `_dispatch` computed (e.g. `scopeRows`) without reaching
  /// into the notifier's private state.
  final List<ClusterRequest> requests = [];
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
    requests.add(request);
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
  bool isOwn,
  bool isFriend,
});

_Row _point({
  required String id,
  double lat = 51.5,
  double lng = -0.1,
  int score = 0,
  DateTime? publishedAt,
  bool isOwn = false,
  bool isFriend = false,
}) => (
  id: id,
  lat: lat,
  lng: lng,
  score: score,
  publishedAtUnix:
      (publishedAt ?? DateTime.utc(2026, 1, 1)).millisecondsSinceEpoch ~/ 1000,
  isOwn: isOwn,
  isFriend: isFriend,
);

NearPointColumns _columns(List<_Row> rows) {
  final n = rows.length;
  final flags = Uint8List(n);
  for (var i = 0; i < n; i++) {
    var f = 0;
    if (rows[i].isFriend) f |= 1 << 0;
    if (rows[i].isOwn) f |= 1 << 1;
    flags[i] = f;
  }
  return NearPointColumns(
    ids: [for (final r in rows) r.id],
    lats: Float64List.fromList([for (final r in rows) r.lat]),
    lngs: Float64List.fromList([for (final r in rows) r.lng]),
    scores: Int32List.fromList([for (final r in rows) r.score]),
    publishedAtTimestamps: Int64List.fromList([
      for (final r in rows) r.publishedAtUnix,
    ]),
    flags: flags,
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

/// Every cluster's member ids, read back the way a tap does. A browse
/// cluster carries none of its own, so they come from the serve the list was
/// materialized from — which means this has to be called while [clusters] is
/// still the list on offer.
List<String> _memberIds(
  ProviderContainer container,
  List<MarkerCluster> clusters,
) {
  final notifier = container.read(clustersProvider.notifier);
  return [for (final c in clusters) ...notifier.memberIdsOf(c) ?? c.memberIds];
}

// Releases the notifier's gates one at a time until none are outstanding, for
// tests that want the ladder drain to finish without asserting on each
// intermediate step. The single in-flight invariant means there is never more
// than one to release at a time. Bounded, so a wiring bug that re-warms the
// same bin forever fails fast rather than hanging the suite.
Future<void> _drainFully(FakeClusterCompute compute) async {
  for (var i = 0; i < 30; i++) {
    if (compute.gates.every((g) => g.isCompleted)) return;
    compute.releaseLatest();
    await pumpEventQueue();
  }
}

// Pinned table [clusterBinProvider] is overridden with throughout this file
// (see `_setup`) — kept to 3 boundaries so every bin these tests can drive it
// to still falls inside the range ClustersNotifier's own production-default
// `absorptionRadiusForBin(bin)` call asserts on.
const _pinnedBoundaries = [2000.0, 1000.0, 500.0];

// A decisive in-bin distance for [bin] against [_pinnedBoundaries] — above
// `first` for the coarsest bin, the geometric midpoint between the two
// boundaries a bin sits between, or below `last` for the finest bin the
// table can resolve (any bin further out collapses to that same distance,
// since the table has nothing finer to say). Decisively inside the bin
// regardless of hysteresis, so tests can drive clusterBinProvider straight
// to a target bin.
double _dEffForBin(int bin) {
  final index = bin - (kMinZoomBin + 1);
  if (index < 0) return _pinnedBoundaries.first * 2;
  if (index >= _pinnedBoundaries.length - 1) {
    return _pinnedBoundaries.last / 2;
  }
  return sqrt(_pinnedBoundaries[index] * _pinnedBoundaries[index + 1]);
}

final _centre = _pos(51.5, -0.1);

// ── Container factory ─────────────────────────────────────────────────────────

({
  ProviderContainer container,
  FakeMapNotifier points,
  FakeClusterCompute compute,
})
_setup({
  bool authenticated = true,
  double? subdivisionDivisor,
  double? subdivisionFloorMetres,
}) {
  final fakePoints = FakeMapNotifier();
  final compute = FakeClusterCompute();

  final container = ProviderContainer(
    overrides: [
      mapDataProvider.overrideWith(() => fakePoints),
      clusterWorkerProvider.overrideWithValue(compute),
      authSignedInProvider.overrideWithValue(authenticated),
      clusterBinProvider.overrideWith(
        () => ClusterBinNotifier(boundariesMetres: _pinnedBoundaries),
      ),
      if (subdivisionDivisor != null || subdivisionFloorMetres != null)
        clustersProvider.overrideWith(
          () => ClustersNotifier(
            subdivisionDivisor: subdivisionDivisor ?? 3.0,
            subdivisionFloorMetres: subdivisionFloorMetres,
          ),
        ),
    ],
  );

  addTearDown(container.dispose);

  // Force the notifier to be built immediately so set() can be called
  // before any provider is watched by the test subject.
  container.listen(mapDataProvider, (_, _) {}, fireImmediately: true);

  return (container: container, points: fakePoints, compute: compute);
}

// A cluster drill is real wiring, not a stub: pushing a [ClusterEntry] here
// drives the same [panelStackProvider] → [mapDirectorProvider] → drillScope
// path production does, so mid-test drill changes (push/pop) behave exactly
// like a user drilling and backing out.
ClusterEntry _drillEntry(
  String leaderId,
  List<String> memberIds, {
  double leaderLat = 51.5,
  double leaderLng = -0.1,
  List<String> subSiteIds = const [],
  List<double> subClaimSpreads = const [],
  double subRadiusMetres = 0,
}) => ClusterEntry(
  leaderId: leaderId,
  memberIds: memberIds,
  lat: 51.5,
  lng: -0.1,
  leaderLat: leaderLat,
  leaderLng: leaderLng,
  subSiteIds: subSiteIds,
  subClaimSpreads: subClaimSpreads,
  subRadiusMetres: subRadiusMetres,
);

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
          points: [
            _point(id: 'p1'),
            _point(id: 'p2'),
          ],
          sweepPosition: _centre,
        ),
      );

      container.read(clustersProvider); // memo miss → dispatch, gated
      compute.releaseLatest();
      await container.read(clustersProvider.notifier).whenSettled();

      final clusters = container.read(clustersProvider);
      expect(clusters, hasLength(1));
      expect(_memberIds(container, clusters), containsAll(['p1', 'p2']));
    });

    test('recomputes when the point set changes', () async {
      final (:container, :points, :compute) = _setup();
      container
          .read(clusterBinProvider.notifier)
          .update(_dEffForBin(kMinZoomBin));

      points.set(
        _state(
          points: [_point(id: 'p1')],
          sweepPosition: _centre,
        ),
      );
      container.read(clustersProvider);
      compute.releaseLatest();
      await container.read(clustersProvider.notifier).whenSettled();
      expect(_memberIds(container, container.read(clustersProvider)), ['p1']);

      points.set(
        _state(
          points: [
            _point(id: 'p1'),
            _point(id: 'p2'),
          ],
          sweepPosition: _centre,
        ),
      );
      container.read(clustersProvider);
      compute.releaseLatest();
      await container.read(clustersProvider.notifier).whenSettled();

      expect(
        _memberIds(container, container.read(clustersProvider)),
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
          _state(
            points: [_point(id: 'p1')],
            sweepPosition: _centre,
          ),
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

        // p1 has the higher score, p2 is more recent, placed 2 km apart so
        // they stay separate under either sort and seeding is assertable.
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
        expect(container.read(clustersProvider).first.leader.id, 'p1');

        container.read(mapSortProvider.notifier).setSort(ClusterSort.recency);
        container.read(clustersProvider); // recency sort, dispatch #2
        expect(compute.callCount, 2);
        compute.releaseLatest();
        await container.read(clustersProvider.notifier).whenSettled();
        expect(container.read(clustersProvider).first.leader.id, 'p2');

        container.read(mapSortProvider.notifier).setSort(ClusterSort.score);
        final flippedBack = container.read(clustersProvider); // memo hit
        expect(
          compute.callCount,
          2,
          reason: 'flipping back to score hits the memo',
        );
        expect(flippedBack.first.leader.id, 'p1');
      },
    );
  });

  group('clustersProvider — drill scope', () {
    test(
      'scopes clustering to the drilled cluster\'s members, excluding others',
      () async {
        final (:container, :points, :compute) = _setup();
        container
            .read(panelStackProvider.notifier)
            .push(_drillEntry('s1', ['p1', 'p2']));

        // p3 sits exactly on p1 — if scoping didn't exclude it, any nonzero
        // radius would absorb it into p1's cluster.
        final p1 = _point(id: 'p1', score: 10);
        final p2 = _point(id: 'p2', lat: 51.5009, score: 1);
        final p3 = _point(id: 'p3', score: 5);
        points.set(_state(points: [p1, p2, p3], sweepPosition: _centre));

        container.read(clustersProvider);
        compute.releaseLatest();
        await container.read(clustersProvider.notifier).whenSettled();

        expect(compute.requests.last.scopeRows, hasLength(2));
        final members = _memberIds(container, container.read(clustersProvider));
        expect(members, containsAll(['p1', 'p2']));
        expect(members, isNot(contains('p3')));
      },
    );

    test(
      'a drilled member id absent from the current near set is skipped silently',
      () async {
        final (:container, :points, :compute) = _setup();
        container
            .read(panelStackProvider.notifier)
            .push(_drillEntry('s1', ['p1', 'ghost']));

        points.set(
          _state(
            points: [_point(id: 'p1')],
            sweepPosition: _centre,
          ),
        );

        container.read(clustersProvider);
        compute.releaseLatest();
        await container.read(clustersProvider.notifier).whenSettled();

        expect(compute.requests.last.scopeRows, hasLength(1));
        expect(_memberIds(container, container.read(clustersProvider)), ['p1']);
      },
    );

    test('drill rows intersect with an active filter', () async {
      final (:container, :points, :compute) = _setup();
      container
          .read(panelStackProvider.notifier)
          .push(_drillEntry('s1', ['p1', 'p2']));
      container.read(filterProvider.notifier).setPeople(PeopleScope.mine);

      final p1 = _point(id: 'p1', isOwn: true);
      final p2 = _point(id: 'p2', lat: 51.5009, isOwn: false);
      points.set(_state(points: [p1, p2], sweepPosition: _centre));

      container.read(clustersProvider);
      compute.releaseLatest();
      await container.read(clustersProvider.notifier).whenSettled();

      expect(compute.requests.last.scopeRows, [0]); // p1's row only
      expect(_memberIds(container, container.read(clustersProvider)), ['p1']);
    });

    test('the drill clusters at the radius its scope carries, not one worked '
        'out at dispatch', () async {
      final (:container, :points, :compute) = _setup();
      const carriedRadius = 37.5;
      container
          .read(panelStackProvider.notifier)
          .push(
            _drillEntry(
              's1',
              ['p1', 'p2'],
              subSiteIds: const ['p1'],
              subClaimSpreads: const [12.0],
              subRadiusMetres: carriedRadius,
            ),
          );

      points.set(
        _state(
          points: [
            _point(id: 'p1', score: 10),
            _point(id: 'p2', lat: 51.5009, score: 1),
          ],
          sweepPosition: _centre,
        ),
      );

      container.read(clustersProvider);
      compute.releaseLatest();
      await container.read(clustersProvider.notifier).whenSettled();

      expect(compute.requests.last.radiusMetres, carriedRadius);
      expect(
        container.read(clustersProvider).first.radiusMetres,
        carriedRadius,
      );
    });

    test(
      'a scope carrying no sub-layer falls back to the subdivision floor',
      () async {
        const floor = 500.0;
        final (:container, :points, :compute) = _setup(
          subdivisionFloorMetres: floor,
        );
        container
            .read(panelStackProvider.notifier)
            .push(_drillEntry('s1', ['p1', 'p2']));

        points.set(
          _state(
            points: [
              _point(id: 'p1', score: 10),
              _point(id: 'p2', lat: 51.5001, score: 1),
            ],
            sweepPosition: _centre,
          ),
        );

        container.read(clustersProvider);
        compute.releaseLatest();
        await container.read(clustersProvider.notifier).whenSettled();

        expect(compute.requests.last.radiusMetres, floor);
        expect(compute.requests.last.siteRows, isNull);
        expect(container.read(clustersProvider).first.radiusMetres, floor);
      },
    );

    test('the drill assigns to the sub-sites its scope carries instead of '
        'choosing its own', () async {
      final (:container, :points, :compute) = _setup();
      container
          .read(panelStackProvider.notifier)
          .push(
            _drillEntry(
              's1',
              ['p1', 'p2', 'p3'],
              subSiteIds: const ['p2'],
              subClaimSpreads: const [8.0],
              subRadiusMetres: 20.0,
            ),
          );

      points.set(
        _state(
          points: [
            _point(id: 'p1', score: 10),
            _point(id: 'p2', lat: 51.5009, score: 5),
            _point(id: 'p3', lat: 51.5018, score: 1),
          ],
          sweepPosition: _centre,
        ),
      );

      container.read(clustersProvider);
      compute.releaseLatest();
      await container.read(clustersProvider.notifier).whenSettled();

      // p2's row, and nothing else: every drilled member lands in that one
      // cell however far away it is, because the site set is given.
      expect(compute.requests.last.siteRows, [1]);
      expect(compute.requests.last.siteClaimSpreads, [8.0]);
      expect(container.read(clustersProvider), hasLength(1));
    });

    test('a carried sub-site whose post has left the band drops out of the '
        'site set', () async {
      final (:container, :points, :compute) = _setup();
      container
          .read(panelStackProvider.notifier)
          .push(
            _drillEntry(
              's1',
              ['p1', 'p2'],
              subSiteIds: const ['p1', 'gone'],
              subClaimSpreads: const [4.0, 9.0],
              subRadiusMetres: 15.0,
            ),
          );

      points.set(
        _state(
          points: [
            _point(id: 'p1', score: 10),
            _point(id: 'p2', lat: 51.5009, score: 1),
          ],
          sweepPosition: _centre,
        ),
      );

      container.read(clustersProvider);
      compute.releaseLatest();
      await container.read(clustersProvider.notifier).whenSettled();

      expect(compute.requests.last.siteRows, [0]);
      expect(compute.requests.last.siteClaimSpreads, [4.0]);
    });

    test('the memo distinguishes a drill from browse, and revisiting the same '
        'drill is a memo hit', () async {
      final (:container, :points, :compute) = _setup();
      points.set(
        _state(
          points: [
            _point(id: 'p1'),
            _point(id: 'p2', lat: 51.5009),
          ],
          sweepPosition: _centre,
        ),
      );

      container
          .read(panelStackProvider.notifier)
          .push(_drillEntry('s1', ['p1', 'p2']));
      container.read(clustersProvider); // dispatch #1 (drill s1)
      compute.releaseLatest();
      await container.read(clustersProvider.notifier).whenSettled();
      final drilled = container.read(clustersProvider);
      // Read now: _memberIds answers against whatever is currently served,
      // and two more levels are served before the comparison below.
      final drilledIds = _memberIds(container, drilled);
      expect(compute.callCount, 1);

      container.read(panelStackProvider.notifier).pop(); // back to browse
      container.read(clustersProvider); // dispatch #2 (no drill)
      expect(compute.callCount, 2);
      compute.releaseLatest();
      await container.read(clustersProvider.notifier).whenSettled();

      container
          .read(panelStackProvider.notifier)
          .push(_drillEntry('s1', ['p1', 'p2'])); // revisit s1
      final revisited = container.read(clustersProvider); // memo hit

      expect(compute.callCount, 2, reason: 'no third call — memo hit on s1');
      expect(_memberIds(container, revisited), drilledIds);
    });

    test(
      'a same-seed narrower drill dispatches a fresh worker call, not a memo '
      "hit on the parent's rows",
      () async {
        final (:container, :points, :compute) = _setup();
        points.set(
          _state(
            points: [
              _point(id: 'p1'),
              _point(id: 'p2', lat: 51.5009),
            ],
            sweepPosition: _centre,
          ),
        );

        container
            .read(panelStackProvider.notifier)
            .push(_drillEntry('s1', ['p1', 'p2']));
        container.read(clustersProvider); // dispatch #1 (drill s1, full scope)
        compute.releaseLatest();
        await container.read(clustersProvider.notifier).whenSettled();
        expect(compute.callCount, 1);

        // The centre sub-cluster inherits the parent's seed id (the clustering
        // pass seeds by rank); drilling into it narrows the member set under
        // the same seed — a new query intent, never the parent's memo entry.
        container
            .read(panelStackProvider.notifier)
            .push(_drillEntry('s1', ['p1']));
        container.read(clustersProvider);

        expect(
          compute.callCount,
          2,
          reason: 'narrower same-seed scope must re-dispatch, not memo-hit',
        );
        compute.releaseLatest();
        await container.read(clustersProvider.notifier).whenSettled();

        expect(compute.requests.last.scopeRows, hasLength(1));
        expect(_memberIds(container, container.read(clustersProvider)), ['p1']);
      },
    );

    test(
      'a reply arriving after the drill changed is dropped, state untouched',
      () async {
        final (:container, :points, :compute) = _setup();
        container
            .read(panelStackProvider.notifier)
            .push(_drillEntry('s1', ['p1']));

        final nearV1 = _columns([_point(id: 'p1')]);
        points.set(
          _state(points: const [], near: nearV1, sweepPosition: _centre),
        );
        container.read(clustersProvider); // dispatch #1 (drill s1, gen 1)
        compute.releaseLatest();
        await container.read(clustersProvider.notifier).whenSettled();
        final established = container.read(clustersProvider);
        expect(established, hasLength(1));

        final nearV2 = _columns([
          _point(id: 'p1'),
          _point(id: 'p2', lat: 51.5009),
        ]);
        points.set(
          _state(points: const [], near: nearV2, sweepPosition: _centre),
        );
        container.read(
          clustersProvider,
        ); // dispatch #2 (drill s1, gen 2), gated
        expect(compute.callCount, 2);

        // Drill changes while #2 is gated — a deeper cluster entry, but the
        // topmost one wins the drill scope.
        container
            .read(panelStackProvider.notifier)
            .push(_drillEntry('s2', ['p2']));
        final duringFlight = container.read(clustersProvider);
        expect(identical(duringFlight, established), isTrue);

        compute
            .releaseLatest(); // #2's reply (drill s1) arrives; desired drill is now s2
        await pumpEventQueue();

        expect(
          identical(container.read(clustersProvider), established),
          isTrue,
          reason: 'drill no longer matches — dropped, not served',
        );
        expect(
          compute.callCount,
          3,
          reason: 'the pending drill-changed request was dispatched next',
        );
      },
    );

    test(
      'a bin change during a drill is normalized out of the memo key and does '
      'not dispatch, but browse still recomputes per bin',
      () async {
        final (:container, :points, :compute) = _setup();
        points.set(
          _state(
            points: [
              _point(id: 'p1', score: 10),
              _point(id: 'p2', lat: 51.5009, score: 1),
            ],
            sweepPosition: _centre,
          ),
        );

        // Browse: a bin change still dispatches.
        container
            .read(clusterBinProvider.notifier)
            .update(_dEffForBin(kMinZoomBin));
        container.read(clustersProvider); // dispatch #1
        compute.releaseLatest();
        await container.read(clustersProvider.notifier).whenSettled();
        expect(compute.callCount, 1);

        container
            .read(clusterBinProvider.notifier)
            .update(_dEffForBin(kMinZoomBin + 1));
        container.read(clustersProvider); // dispatch #2
        expect(compute.callCount, 2, reason: 'browse still recomputes per bin');
        compute.releaseLatest();
        await container.read(clustersProvider.notifier).whenSettled();

        // Drill: enter at whatever bin is live now.
        container
            .read(panelStackProvider.notifier)
            .push(_drillEntry('s1', ['p1', 'p2']));
        container.read(clustersProvider); // dispatch #3 (drill s1)
        expect(compute.callCount, 3);
        compute.releaseLatest();
        await container.read(clustersProvider.notifier).whenSettled();

        // A bin change while the drill is active must not dispatch again.
        container
            .read(clusterBinProvider.notifier)
            .update(_dEffForBin(kMinZoomBin));
        container.read(clustersProvider);

        expect(
          compute.callCount,
          3,
          reason: 'bin is normalized out of the memo key while drilled',
        );
      },
    );
  });

  group('clustersProvider — filter integration', () {
    test('a filter change triggers a recompute', () async {
      final (:container, :points, :compute) = _setup();
      container
          .read(clusterBinProvider.notifier)
          .update(_dEffForBin(kMinZoomBin));
      points.set(
        _state(
          points: [_point(id: 'p1')],
          sweepPosition: _centre,
        ),
      );
      container.read(clustersProvider);
      compute.releaseLatest();
      await container.read(clustersProvider.notifier).whenSettled();
      expect(compute.callCount, 1);

      container.read(filterProvider.notifier).setPeople(PeopleScope.mine);
      container.read(clustersProvider);

      expect(compute.callCount, 2);
      compute.releaseLatest();
      await container.read(clustersProvider.notifier).whenSettled();
    });

    test(
      'reset() triggers a recompute rather than settling silently',
      () async {
        final (:container, :points, :compute) = _setup();
        container
            .read(clusterBinProvider.notifier)
            .update(_dEffForBin(kMinZoomBin));
        points.set(
          _state(
            points: [_point(id: 'p1')],
            sweepPosition: _centre,
          ),
        );
        container.read(filterProvider.notifier).setPeople(PeopleScope.mine);
        container.read(clustersProvider);
        compute.releaseLatest();
        await container.read(clustersProvider.notifier).whenSettled();
        expect(compute.callCount, 1);

        container.read(filterProvider.notifier).reset();
        container.read(clustersProvider);

        expect(
          compute.callCount,
          2,
          reason: 'reset must recluster, not just settle back quietly',
        );
        compute.releaseLatest();
        await container.read(clustersProvider.notifier).whenSettled();
      },
    );

    test(
      'the dispatched ClusterRequest carries scopeRows for an active filter, '
      'null for an inactive one',
      () async {
        final (:container, :points, :compute) = _setup();
        container
            .read(clusterBinProvider.notifier)
            .update(_dEffForBin(kMinZoomBin));
        points.set(
          _state(
            points: [
              _point(id: 'own', isOwn: true),
              _point(id: 'other'),
            ],
            sweepPosition: _centre,
          ),
        );

        container.read(clustersProvider); // inactive filter, dispatch #1
        compute.releaseLatest();
        await container.read(clustersProvider.notifier).whenSettled();
        expect(compute.requests.last.scopeRows, isNull);

        container.read(filterProvider.notifier).setPeople(PeopleScope.mine);
        container.read(clustersProvider); // active filter, dispatch #2
        compute.releaseLatest();
        await container.read(clustersProvider.notifier).whenSettled();

        expect(compute.requests.last.scopeRows, isNotNull);
      },
    );

    test('a people scope is ignored at evaluation while logged out', () async {
      final (:container, :points, :compute) = _setup(authenticated: false);
      container
          .read(clusterBinProvider.notifier)
          .update(_dEffForBin(kMinZoomBin));
      points.set(
        _state(
          points: [
            _point(id: 'own', isOwn: true),
            _point(id: 'other'),
          ],
          sweepPosition: _centre,
        ),
      );

      container.read(filterProvider.notifier).setPeople(PeopleScope.mine);
      container.read(clustersProvider);
      compute.releaseLatest();
      await container.read(clustersProvider.notifier).whenSettled();

      // People was the only active constraint, and a guest payload carries
      // no own/friend flag bits — the effective filter must be inactive
      // (scope every row), not "match nothing" (empty map).
      expect(compute.requests.last.scopeRows, isNull);
    });

    test('the memo distinguishes two different filters at the same '
        '(sort, bin, origin), and an empty scope yields an empty cluster list '
        'without throwing', () async {
      final (:container, :points, :compute) = _setup();
      container
          .read(clusterBinProvider.notifier)
          .update(_dEffForBin(kMinZoomBin));
      points.set(
        _state(
          points: [
            _point(id: 'p1'),
            _point(id: 'p2', lat: 51.5009),
          ],
          sweepPosition: _centre,
        ),
      );

      container.read(clustersProvider); // filter A (inactive), dispatch #1
      compute.releaseLatest();
      await container.read(clustersProvider.notifier).whenSettled();
      final resultA = container.read(clustersProvider);
      expect(compute.callCount, 1);
      expect(resultA, isNotEmpty);

      // Neither point is flagged own — "mine" scopes to nothing.
      container.read(filterProvider.notifier).setPeople(PeopleScope.mine);
      container.read(clustersProvider); // filter B, dispatch #2
      compute.releaseLatest();
      await container.read(clustersProvider.notifier).whenSettled();
      expect(compute.callCount, 2);
      expect(container.read(clustersProvider), isEmpty);

      container.read(filterProvider.notifier).reset(); // back to filter A
      final thirdVisit = container.read(clustersProvider); // memo hit

      expect(
        compute.callCount,
        2,
        reason: 'no third call — memo hit on the earlier filter',
      );
      expect(thirdVisit.length, resultA.length);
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
          _state(
            points: [_point(id: 'p1')],
            sweepPosition: _centre,
          ),
        );
        container.read(clustersProvider);
        compute.releaseLatest();
        await container.read(clustersProvider.notifier).whenSettled();
        final established = container.read(clustersProvider);
        expect(established, hasLength(1));

        points.set(
          _state(
            points: [
              _point(id: 'p1'),
              _point(id: 'p2', lat: 51.6),
            ],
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
          _state(
            points: [_point(id: 'p1')],
            sweepPosition: _centre,
          ),
        );
        container.read(clustersProvider); // dispatch #1, gated
        expect(compute.callCount, 1);

        points.set(
          _state(
            points: [
              _point(id: 'p1'),
              _point(id: 'p2', lat: 51.501),
            ],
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

        expect(
          compute.callCount,
          1,
          reason: 'the middle updates are never sent',
        );

        compute.releaseLatest(); // call #1 completes
        await pumpEventQueue(); // lets the pending dispatch (call #2) fire
        expect(compute.callCount, 2);

        compute.releaseLatest(); // call #2 completes
        await container.read(clustersProvider.notifier).whenSettled();

        expect(compute.callCount, 2);
        expect(
          _memberIds(container, container.read(clustersProvider)),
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
        // A gap the coarsest bin merges and the finest pinned-table bin
        // splits — midway between the two bins' production radii, so a bin
        // retune can't silently land both bins on the same cluster count.
        final fineBin = kMinZoomBin + _pinnedBoundaries.length;
        final gapMetres =
            (absorptionRadiusForBin(kMinZoomBin) +
                absorptionRadiusForBin(fineBin)) /
            2;
        final p2 = LocalProjection(
          _centre.latitude,
          _centre.longitude,
        ).unproject(0, gapMetres);
        points.set(
          _state(
            points: [
              _point(id: 'p1'),
              _point(id: 'p2', lat: p2.lat, lng: p2.lng),
            ],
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
          _state(
            points: [_point(id: 'p1')],
            sweepPosition: _centre,
          ),
        );
        container.read(clustersProvider);
        compute.releaseLatest();
        await container.read(clustersProvider.notifier).whenSettled();
        expect(compute.callCount, 1);

        points.set(
          _state(
            points: [
              _point(id: 'p1'),
              _point(id: 'p2', lat: 51.5009),
            ],
            sweepPosition: _centre,
          ),
        );
        container.read(
          clustersProvider,
        ); // new generation → memo cleared → miss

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
            clusterBinProvider.overrideWith(
              () => ClusterBinNotifier(boundariesMetres: _pinnedBoundaries),
            ),
            clustersProvider.overrideWith(
              () => ClustersNotifier(maxMemoEntries: 2),
            ),
          ],
        );
        addTearDown(container.dispose);
        container.listen(mapDataProvider, (_, _) {}, fireImmediately: true);

        points.set(
          _state(
            points: [
              _point(id: 'p1'),
              _point(id: 'p2', lat: 51.5009),
            ],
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

  group('clustersProvider — settle profiling', () {
    test('records a materialize sample for a fresh worker reply', () async {
      final original = settleProfiler;
      settleProfiler = SettleProfiler(enabled: true);
      addTearDown(() => settleProfiler = original);

      final (:container, :points, :compute) = _setup();
      container
          .read(clusterBinProvider.notifier)
          .update(_dEffForBin(kMinZoomBin));
      points.set(
        _state(
          points: [
            _point(id: 'p1'),
            _point(id: 'p2'),
          ],
          sweepPosition: _centre,
        ),
      );

      container.read(clustersProvider);
      compute.releaseLatest();
      await container.read(clustersProvider.notifier).whenSettled();

      final sample = settleProfiler.records.single.materializeSamples.single;
      expect(sample.pointsIn, 2);
      expect(sample.clustersOut, container.read(clustersProvider).length);
      expect(sample.memoHit, isFalse);
    });

    test('a memo hit records its own sample, distinct from the fresh replies '
        'that filled the memo', () async {
      final original = settleProfiler;
      settleProfiler = SettleProfiler(enabled: true);
      addTearDown(() => settleProfiler = original);

      final (:container, :points, :compute) = _setup();
      points.set(
        _state(
          points: [
            _point(id: 'p1'),
            _point(id: 'p2', lat: 51.5009),
          ],
          sweepPosition: _centre,
        ),
      );

      container
          .read(clusterBinProvider.notifier)
          .update(_dEffForBin(kMinZoomBin));
      container.read(clustersProvider);
      compute.releaseLatest();
      await container.read(clustersProvider.notifier).whenSettled();

      container
          .read(clusterBinProvider.notifier)
          .update(_dEffForBin(kMaxZoomBin));
      container.read(clustersProvider);
      compute.releaseLatest();
      await container.read(clustersProvider.notifier).whenSettled();

      container
          .read(clusterBinProvider.notifier)
          .update(_dEffForBin(kMinZoomBin));
      container.read(clustersProvider); // memo hit, no dispatch

      final samples = settleProfiler.records.single.materializeSamples;
      expect(samples.where((s) => !s.memoHit).length, 2);
      expect(samples.where((s) => s.memoHit).length, 1);
    });

    test('records nothing when disabled', () async {
      final original = settleProfiler;
      settleProfiler = SettleProfiler(enabled: false);
      addTearDown(() => settleProfiler = original);

      final (:container, :points, :compute) = _setup();
      container
          .read(clusterBinProvider.notifier)
          .update(_dEffForBin(kMinZoomBin));
      points.set(
        _state(
          points: [_point(id: 'p1')],
          sweepPosition: _centre,
        ),
      );
      container.read(clustersProvider);
      compute.releaseLatest();
      await container.read(clustersProvider.notifier).whenSettled();

      expect(settleProfiler.records, isEmpty);
    });
  });

  group('clustersProvider — a drill serves the layer already stored', () {
    test('the tapped cell\'s sub-layer is on screen before any reply lands, '
        'and one request goes out behind it for the layer below', () async {
      final (:container, :points, :compute) = _setup();
      container
          .read(clusterBinProvider.notifier)
          .update(_dEffForBin(kMinZoomBin));
      points.set(
        _state(
          points: [
            _point(id: 'p1', score: 10),
            _point(id: 'p2', lat: 51.5009, score: 5),
            _point(id: 'p3', lat: 51.5018, score: 1),
          ],
          sweepPosition: _centre,
        ),
      );

      container.read(clustersProvider);
      compute.releaseLatest();
      await container.read(clustersProvider.notifier).whenSettled();

      final notifier = container.read(clustersProvider.notifier);
      final browse = container.read(clustersProvider);
      expect(browse, hasLength(1));
      final located = notifier.locate(browse.single)!;
      final memberIds = notifier.memberIdsIn(located.rows, located.index);
      final sub = notifier.subLayerIn(located.rows, located.index);
      expect(
        sub.siteIds.length,
        greaterThan(1),
        reason: 'the fixture has to subdivide for this to be worth asserting',
      );

      notifier.prepareDrill(
        located.rows,
        located.index,
        browse.single,
        memberIds,
      );
      final callsBefore = compute.callCount;
      container
          .read(panelStackProvider.notifier)
          .push(
            _drillEntry(
              browse.single.leader.id,
              memberIds,
              subSiteIds: sub.siteIds,
              subClaimSpreads: sub.claimSpreads,
              subRadiusMetres: sub.radiusMetres,
            ),
          );

      // Read with the new request still gated: whatever is on offer now came
      // from the stored layer, not from a reply.
      final drilled = container.read(clustersProvider);
      expect(drilled, hasLength(sub.siteIds.length));
      expect(drilled.map((c) => c.radiusMetres).toSet(), {sub.radiusMetres});
      expect(
        compute.callCount,
        callsBefore + 1,
        reason: 'exactly one request, and it is for the layer below',
      );

      compute.releaseLatest();
      await notifier.whenSettled();

      // The pass confirms the same cells it was handed.
      final settled = container.read(clustersProvider);
      expect(
        settled.map((c) => c.leader.id).toList(),
        drilled.map((c) => c.leader.id).toList(),
      );
    });

    test('a prepared drill that never becomes the active one is dropped when '
        'the point set moves on', () async {
      final (:container, :points, :compute) = _setup();
      points.set(
        _state(
          points: [
            _point(id: 'p1', score: 10),
            _point(id: 'p2', lat: 51.5009, score: 1),
          ],
          sweepPosition: _centre,
        ),
      );
      container.read(clustersProvider);
      compute.releaseLatest();
      await container.read(clustersProvider.notifier).whenSettled();

      final notifier = container.read(clustersProvider.notifier);
      final browse = container.read(clustersProvider);
      final located = notifier.locate(browse.first)!;
      notifier.prepareDrill(
        located.rows,
        located.index,
        browse.first,
        notifier.memberIdsIn(located.rows, located.index),
      );

      points.set(
        _state(
          points: [
            _point(id: 'p1', score: 10),
            _point(id: 'p2', lat: 51.5009, score: 1),
          ],
          sweepPosition: _centre,
        ),
      );
      container.read(clustersProvider); // generation bump clears the memo
      compute.releaseLatest();
      await notifier.whenSettled();

      expect(notifier.debugMemoLength, 1, reason: 'only the browse pass');
    });
  });

  group('clustersProvider — member ids off the served rows', () {
    test('a browse cluster carries none of its own; the derived list is its '
        'full membership, seed first, in sort order', () async {
      final (:container, :points, :compute) = _setup();
      final p1 = _point(id: 'p1', score: 1);
      final p2 = _point(id: 'p2', score: 10);
      final p3 = _point(id: 'p3', score: 5);
      points.set(_state(points: [p1, p2, p3], sweepPosition: _centre));

      container.read(clustersProvider);
      compute.releaseLatest();
      await container.read(clustersProvider.notifier).whenSettled();

      final clusters = container.read(clustersProvider);
      expect(clusters, hasLength(1));
      expect(clusters.single.memberIds, isEmpty);
      expect(clusters.single.count, 3);

      final notifier = container.read(clustersProvider.notifier);
      // Score sort, so the highest scorer leads and a paging prefix taken
      // off the front is the same prefix a materialized list would give.
      expect(notifier.memberIdsOf(clusters.single), ['p2', 'p3', 'p1']);
    });

    test('the derived lists partition the point set, one cluster each, and '
        'each is as long as that cluster says it is', () async {
      final (:container, :points, :compute) = _setup();
      container
          .read(clusterBinProvider.notifier)
          .update(_dEffForBin(kMaxZoomBin)); // finest bin — several cells
      final rows = [
        for (var i = 0; i < 12; i++)
          _point(id: 'p$i', lat: 51.5 + i * 0.0004, score: i),
      ];
      points.set(_state(points: rows, sweepPosition: _centre));

      container.read(clustersProvider);
      compute.releaseLatest();
      await container.read(clustersProvider.notifier).whenSettled();

      final clusters = container.read(clustersProvider);
      final notifier = container.read(clustersProvider.notifier);
      final derived = <String>[];
      for (final c in clusters) {
        final ids = notifier.memberIdsOf(c);
        expect(ids, isNotNull);
        expect(ids, hasLength(c.count));
        expect(ids!.first, c.leader.id);
        derived.addAll(ids);
      }
      expect(derived, hasLength(rows.length));
      expect(derived.toSet(), {for (final r in rows) r.id});
    });

    test('a cluster from a list that has since been replaced is not answered '
        'for', () async {
      final (:container, :points, :compute) = _setup();
      points.set(
        _state(
          points: [_point(id: 'p1')],
          sweepPosition: _centre,
        ),
      );
      container.read(clustersProvider);
      compute.releaseLatest();
      await container.read(clustersProvider.notifier).whenSettled();
      final stale = container.read(clustersProvider).single;

      points.set(
        _state(
          points: [
            _point(id: 'p1'),
            _point(id: 'p2', lat: 51.5009),
          ],
          sweepPosition: _centre,
        ),
      );
      container.read(clustersProvider);
      compute.releaseLatest();
      await container.read(clustersProvider.notifier).whenSettled();

      expect(
        container.read(clustersProvider.notifier).memberIdsOf(stale),
        isNull,
      );
    });

    test("a drill's own subdivision keeps its member ids, which the focal "
        'lookup reads directly', () async {
      final (:container, :points, :compute) = _setup();
      container
          .read(panelStackProvider.notifier)
          .push(_drillEntry('s1', ['p1', 'p2']));
      points.set(
        _state(
          points: [
            _point(id: 'p1'),
            _point(id: 'p2', lat: 51.5009),
          ],
          sweepPosition: _centre,
        ),
      );

      container.read(clustersProvider);
      compute.releaseLatest();
      await container.read(clustersProvider.notifier).whenSettled();

      final clusters = container.read(clustersProvider);
      expect(clusters, isNotEmpty);
      for (final c in clusters) {
        expect(c.memberIds, hasLength(c.count));
      }
    });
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
        points.set(
          _state(points: const [], near: nearV1, sweepPosition: _centre),
        );
        container.read(clustersProvider); // dispatch #1 (gen 1), gated
        expect(compute.callCount, 1);

        final nearV2 = _columns([
          _point(id: 'p1'),
          _point(id: 'p2', lat: 51.5009),
        ]);
        points.set(
          _state(points: const [], near: nearV2, sweepPosition: _centre),
        );
        container.read(
          clustersProvider,
        ); // gen bumps to 2 → miss → becomes pending
        expect(notifier.debugMemoLength, 0);

        compute.releaseLatest(); // gen-1 reply arrives; desired is gen 2 now
        await pumpEventQueue();

        // Served — sort/bin/origin still match, so this is fresher than
        // whatever was showing, even though it's not the full gen-2 answer.
        expect(_memberIds(container, container.read(clustersProvider)), ['p1']);
        expect(
          notifier.debugMemoLength,
          0,
          reason: 'a generation-stale reply is never memoized',
        );
        expect(
          compute.callCount,
          2,
          reason: 'the pending gen-2 request was dispatched next',
        );

        compute.releaseLatest(); // the legitimate gen-2 reply
        await container.read(clustersProvider.notifier).whenSettled();

        expect(
          notifier.debugMemoLength,
          1,
          reason: 'an exact-match reply IS memoized',
        );
        expect(
          _memberIds(container, container.read(clustersProvider)),
          containsAll(['p1', 'p2']),
        );
      },
    );

    test(
      'a reply arriving after the bin changed is dropped, state untouched',
      () async {
        final (:container, :points, :compute) = _setup();
        container
            .read(clusterBinProvider.notifier)
            .update(_dEffForBin(kMinZoomBin));

        final nearV1 = _columns([_point(id: 'p1')]);
        points.set(
          _state(points: const [], near: nearV1, sweepPosition: _centre),
        );
        container.read(clustersProvider); // dispatch #1 (bin A, gen 1)
        compute.releaseLatest();
        await container.read(clustersProvider.notifier).whenSettled();
        final established = container.read(clustersProvider);
        expect(established, hasLength(1));

        // A genuinely new near instance, same bin — bumps generation, forces a
        // fresh in-flight call this test can then invalidate via a bin change.
        final nearV2 = _columns([
          _point(id: 'p1'),
          _point(id: 'p2', lat: 51.5009),
        ]);
        points.set(
          _state(points: const [], near: nearV2, sweepPosition: _centre),
        );
        container.read(clustersProvider); // dispatch #2 (bin A, gen 2), gated
        expect(compute.callCount, 2);

        container
            .read(clusterBinProvider.notifier)
            .update(_dEffForBin(kMaxZoomBin)); // bin changes while #2 is gated
        final duringFlight = container.read(clustersProvider);
        expect(identical(duringFlight, established), isTrue);

        compute
            .releaseLatest(); // #2's reply (bin A) arrives; desired is bin B now
        await pumpEventQueue();

        expect(
          identical(container.read(clustersProvider), established),
          isTrue,
          reason: 'sort/bin/origin no longer match — dropped, not served',
        );
        expect(
          compute.callCount,
          3,
          reason: 'the pending bin-B request was dispatched next',
        );
      },
    );

    test(
      'a generation-stale reply is served when a non-default filter still matches',
      () async {
        final (:container, :points, :compute) = _setup();
        container
            .read(clusterBinProvider.notifier)
            .update(_dEffForBin(kMinZoomBin));
        container.read(filterProvider.notifier).setPeople(PeopleScope.mine);
        final notifier = container.read(clustersProvider.notifier);

        final nearV1 = _columns([_point(id: 'p1', isOwn: true)]);
        points.set(
          _state(points: const [], near: nearV1, sweepPosition: _centre),
        );
        container.read(
          clustersProvider,
        ); // dispatch #1 (gen 1, filter=mine), gated
        expect(compute.callCount, 1);

        final nearV2 = _columns([
          _point(id: 'p1', isOwn: true),
          _point(id: 'p2', lat: 51.5009, isOwn: true),
        ]);
        points.set(
          _state(points: const [], near: nearV2, sweepPosition: _centre),
        );
        container.read(
          clustersProvider,
        ); // gen bumps to 2, same filter → pending
        expect(notifier.debugMemoLength, 0);

        compute.releaseLatest(); // gen-1 reply; desired is gen 2, same filter
        await pumpEventQueue();

        expect(_memberIds(container, container.read(clustersProvider)), ['p1']);
        expect(notifier.debugMemoLength, 0);
        expect(
          compute.callCount,
          2,
          reason: 'the pending gen-2 request was dispatched next',
        );

        compute.releaseLatest();
        await container.read(clustersProvider.notifier).whenSettled();
        expect(notifier.debugMemoLength, 1);
      },
    );

    test(
      'a reply arriving after the filter changed is dropped, state untouched',
      () async {
        final (:container, :points, :compute) = _setup();
        container
            .read(clusterBinProvider.notifier)
            .update(_dEffForBin(kMinZoomBin));

        final nearV1 = _columns([_point(id: 'p1')]);
        points.set(
          _state(points: const [], near: nearV1, sweepPosition: _centre),
        );
        container.read(clustersProvider); // dispatch #1 (gen 1, filter=default)
        compute.releaseLatest();
        await container.read(clustersProvider.notifier).whenSettled();
        final established = container.read(clustersProvider);
        expect(established, hasLength(1));

        final nearV2 = _columns([
          _point(id: 'p1'),
          _point(id: 'p2', lat: 51.5009),
        ]);
        points.set(
          _state(points: const [], near: nearV2, sweepPosition: _centre),
        );
        container.read(
          clustersProvider,
        ); // dispatch #2 (gen 2, filter=default), gated
        expect(compute.callCount, 2);

        // Filter changes while #2 is in flight — the intent moves on, not just the data.
        container.read(filterProvider.notifier).setPeople(PeopleScope.mine);
        final duringFlight = container.read(clustersProvider);
        expect(identical(duringFlight, established), isTrue);

        compute
            .releaseLatest(); // #2's reply (filter=default) arrives; desired filter is now `mine`
        await pumpEventQueue();

        expect(
          identical(container.read(clustersProvider), established),
          isTrue,
          reason: 'filter no longer matches — dropped, not served',
        );
        expect(
          compute.callCount,
          3,
          reason: 'the pending filter-changed request was dispatched next',
        );
      },
    );
  });

  group('clustersProvider — worker failure', () {
    test(
      'a worker exception keeps the last-good list and does not throw',
      () async {
        final (:container, :points, :compute) = _setup();
        container
            .read(clusterBinProvider.notifier)
            .update(_dEffForBin(kMinZoomBin));

        points.set(
          _state(
            points: [_point(id: 'p1')],
            sweepPosition: _centre,
          ),
        );
        container.read(clustersProvider);
        compute.releaseLatest();
        await container.read(clustersProvider.notifier).whenSettled();
        final established = container.read(clustersProvider);
        expect(established, isNotEmpty);

        compute.throwNext(ClusterWorkerException('boom'));
        points.set(
          _state(
            points: [
              _point(id: 'p1'),
              _point(id: 'p2', lat: 51.5009),
            ],
            sweepPosition: _centre,
          ),
        );
        container.read(clustersProvider);
        compute.releaseLatest();
        await container.read(clustersProvider.notifier).whenSettled();

        expect(
          identical(container.read(clustersProvider), established),
          isTrue,
        );
      },
    );
  });

  group('clustersProvider — disposal', () {
    test(
      'disposal mid-flight: no throw, no state write after dispose',
      () async {
        final (:container, :points, :compute) = _setup();
        container
            .read(clusterBinProvider.notifier)
            .update(_dEffForBin(kMinZoomBin));
        points.set(
          _state(
            points: [_point(id: 'p1')],
            sweepPosition: _centre,
          ),
        );

        container.read(clustersProvider); // dispatch, gated
        expect(compute.callCount, 1);

        container.dispose();
        compute.releaseLatest();

        // If the disposal guard were missing, completing the reply would try
        // to write state through a disposed provider element and throw inside
        // the .then callback — an uncaught async error that fails this test.
        await pumpEventQueue();
      },
    );
  });

  group('clustersProvider — ladder drain', () {
    test('1. a displayed landing with the camera idle drains missing bins one '
        'at a time, outward from current, until every bin is memoized — '
        'state/lastGood/desired untouched throughout', () async {
      final (:container, :points, :compute) = _setup();
      final notifier = container.read(clustersProvider.notifier);
      notifier.markCameraIdle();

      // The pinned table's finest bin sits strictly inside the production
      // ladder, so the outward order (both neighbours before widening) is
      // actually observable rather than one-sided.
      const center = kMinZoomBin + 3;
      container.read(clusterBinProvider.notifier).update(_dEffForBin(center));
      points.set(
        _state(
          points: [_point(id: 'p1')],
          sweepPosition: _centre,
        ),
      );

      container.read(clustersProvider); // dispatch #1 (bin 16)
      compute.releaseLatest();
      await pumpEventQueue(); // lands; kicks the drain's first warm
      final established = container.read(clustersProvider);
      expect(compute.callCount, 2, reason: '1 initial + the first warm');
      expect(notifier.debugMemoLength, 1);

      // Each iteration's dispatched request is the previous iteration's
      // warm landing kicking the next one — order[0] is already in
      // flight by the time the loop starts. Derived rather than listed so
      // the ladder's size can be retuned: outward from center, both sides
      // before widening, clipped to the ladder.
      final order = [
        for (
          var step = 1;
          center - step >= kMinZoomBin || center + step <= kMaxZoomBin;
          step++
        ) ...[
          if (center - step >= kMinZoomBin) center - step,
          if (center + step <= kMaxZoomBin) center + step,
        ],
      ];
      for (var i = 0; i < order.length; i++) {
        expect(
          compute.requests.last.radiusMetres,
          absorptionRadiusForBin(order[i]),
          reason: 'warming bin ${order[i]} next, outward from $center',
        );
        expect(
          container.read(clustersProvider),
          same(established),
          reason: 'state/lastGood untouched by a warm reply',
        );
        compute.releaseLatest();
        await pumpEventQueue();
      }

      await container.read(clustersProvider.notifier).whenSettled();
      expect(compute.callCount, 1 + order.length);
      expect(notifier.debugMemoLength, 1 + order.length);
      expect(container.read(clustersProvider), same(established));
    });

    test('2. gesture pause: camera-busy set means no background dispatch; the '
        'idle kick resumes it', () async {
      final (:container, :points, :compute) = _setup();
      final notifier = container.read(clustersProvider.notifier);
      notifier.markCameraBusy(); // explicit, though already the default

      container
          .read(clusterBinProvider.notifier)
          .update(_dEffForBin(kMinZoomBin));
      points.set(
        _state(
          points: [_point(id: 'p1')],
          sweepPosition: _centre,
        ),
      );
      container.read(clustersProvider); // dispatch #1
      compute.releaseLatest();
      await notifier.whenSettled();
      expect(
        compute.callCount,
        1,
        reason: 'busy — the drain stays inert after landing',
      );

      notifier.markCameraIdle();
      expect(
        compute.callCount,
        2,
        reason: 'the idle kick warms the first missing bin',
      );

      await _drainFully(compute);
    });

    test('3. a _desired change landing on a memo hit while idle still kicks '
        'the drain, with no camera event', () async {
      final (:container, :points, :compute) = _setup();
      final notifier = container.read(clustersProvider.notifier);

      container
          .read(clusterBinProvider.notifier)
          .update(_dEffForBin(kMinZoomBin)); // bin 13, never moves
      points.set(
        _state(
          points: [_point(id: 'p1')],
          sweepPosition: _centre,
        ),
      );

      notifier.markCameraIdle();
      container.read(clustersProvider); // dispatch #1 (filter=default)
      // Toggle before it lands, so the reply memoizes without serving and
      // only bin 13 of the default filter's ladder ever fills.
      container.read(filterProvider.notifier).setPeople(PeopleScope.mine);
      container.read(clustersProvider); // parks the mine-filter ask
      compute.releaseLatest(); // #1 (default) lands, unmatched
      await pumpEventQueue();
      expect(
        compute.callCount,
        2,
        reason: 'the pending mine-filter ask dispatched next',
      );

      await _drainFully(compute); // mine's ladder drains undisturbed
      final fullLadderCount = compute.callCount;
      final ladderBins = kMaxZoomBin - kMinZoomBin + 1;
      expect(
        notifier.debugMemoLength,
        1 + ladderBins,
        reason:
            "default-filter bin 13 plus mine's full $ladderBins-bin ladder "
            '— exactly at the cap, nothing evicted yet',
      );

      // Toggle back: bin 13's default-filter entry survived (cap never
      // exceeded), so this is a memo hit with no camera event — yet the
      // default filter's finer bins were never warmed.
      container.read(filterProvider.notifier).reset();
      container.read(clustersProvider);

      expect(
        compute.callCount,
        fullLadderCount + 1,
        reason:
            'the memo-hit rebuild kicked the drain for the next '
            'missing bin',
      );
      await _drainFully(compute);
    });

    test('4. priority: no warm dispatch while anything is in flight or '
        'pending; a displayed ask arriving mid-warm parks and dispatches on '
        'the warm landing, never concurrently', () async {
      final (:container, :points, :compute) = _setup();
      final notifier = container.read(clustersProvider.notifier);
      notifier.markCameraIdle();

      container
          .read(clusterBinProvider.notifier)
          .update(_dEffForBin(kMinZoomBin));
      points.set(
        _state(
          points: [_point(id: 'p1')],
          sweepPosition: _centre,
        ),
      );

      container.read(clustersProvider); // dispatch #1 (bin 13)
      compute.releaseLatest();
      await pumpEventQueue(); // lands; kicks warm(bin 14), in flight
      expect(compute.callCount, 2);

      container.read(mapSortProvider.notifier).setSort(ClusterSort.recency);
      container.read(clustersProvider);
      expect(
        compute.callCount,
        2,
        reason:
            'parks in _pending — never dispatched concurrently with '
            'the warm',
      );

      compute.releaseLatest(); // warm(bin 14) lands
      await pumpEventQueue();
      expect(
        compute.callCount,
        3,
        reason:
            'the parked sort-flip dispatched only once the warm '
            'landed',
      );

      await _drainFully(compute);
    });

    test('5. warm never queues: a warm ask while anything is in flight no-ops '
        'and never occupies _pending', () async {
      final (:container, :points, :compute) = _setup();
      final notifier = container.read(clustersProvider.notifier);

      container
          .read(clusterBinProvider.notifier)
          .update(_dEffForBin(kMinZoomBin));
      points.set(
        _state(
          points: [_point(id: 'p1')],
          sweepPosition: _centre,
        ),
      );

      container.read(clustersProvider); // dispatch #1, gated
      expect(compute.callCount, 1);

      notifier.warm(kMinZoomBin + 1);
      expect(
        compute.callCount,
        1,
        reason: 'warm never dispatches while something is in flight',
      );

      // Prove _pending wasn't touched either: a genuine displayed ask
      // still coalesces normally, not blocked by a phantom warm entry.
      points.set(
        _state(
          points: [
            _point(id: 'p1'),
            _point(id: 'p2', lat: 51.501),
          ],
          sweepPosition: _centre,
        ),
      );
      container.read(clustersProvider); // becomes the pending ask
      expect(compute.callCount, 1);

      compute.releaseLatest(); // #1 lands
      await pumpEventQueue();
      expect(
        compute.callCount,
        2,
        reason: 'the pending displayed ask dispatched, not a warm',
      );

      compute.releaseLatest();
      await notifier.whenSettled();
    });

    test('6. crossing hit: changing the live bin to a memoized bin is a memo '
        'hit — no dispatch, instant materialize', () async {
      final (:container, :points, :compute) = _setup();
      points.set(
        _state(
          points: [
            _point(id: 'p1'),
            _point(id: 'p2', lat: 51.5009),
          ],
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
      // Read now: _memberIds answers against whatever is currently served,
      // and another bin is served before the comparison below.
      final binAIds = _memberIds(container, binA);

      container
          .read(clusterBinProvider.notifier)
          .update(_dEffForBin(kMinZoomBin + 1));
      container.read(clustersProvider);
      compute.releaseLatest();
      await container.read(clustersProvider.notifier).whenSettled();

      container
          .read(clusterBinProvider.notifier)
          .update(_dEffForBin(kMinZoomBin)); // crossing back
      final crossedBack = container.read(clustersProvider);

      expect(compute.callCount, 2, reason: 'no third dispatch — a memo hit');
      // MarkerCluster has no value equality, and a memo hit re-materializes
      // fresh instances from the cached rows — compare content, not identity.
      expect(crossedBack.length, binA.length);
      expect(
        crossedBack.first.radiusMetres,
        absorptionRadiusForBin(kMinZoomBin),
      );
      expect(_memberIds(container, crossedBack), binAIds);
    });

    test('7. crossing mid-warm: changing the live bin to the in-flight warm\'s '
        'bin before its reply lands means no second dispatch, and the '
        'landing reply serves as state and memoizes', () async {
      final (:container, :points, :compute) = _setup();
      final notifier = container.read(clustersProvider.notifier);
      notifier.markCameraIdle();

      container
          .read(clusterBinProvider.notifier)
          .update(_dEffForBin(kMinZoomBin));
      points.set(
        _state(
          points: [_point(id: 'p1')],
          sweepPosition: _centre,
        ),
      );

      container.read(clustersProvider); // dispatch #1 (bin 13)
      compute.releaseLatest();
      await pumpEventQueue(); // lands; kicks warm(bin 14), in flight
      expect(compute.callCount, 2);
      expect(notifier.debugMemoLength, 1);

      container
          .read(clusterBinProvider.notifier)
          .update(_dEffForBin(kMinZoomBin + 1)); // cross into bin 14
      container.read(clustersProvider);
      expect(
        compute.callCount,
        2,
        reason: 'dedups against the in-flight warm — no second dispatch',
      );

      compute.releaseLatest(); // the warm's reply lands
      await pumpEventQueue();

      expect(notifier.debugMemoLength, 2);
      expect(_memberIds(container, container.read(clustersProvider)), ['p1']);
      expect(
        container.read(clustersProvider).first.radiusMetres,
        absorptionRadiusForBin(kMinZoomBin + 1),
        reason: 'served as bin 14\'s own result, not left over from bin 13',
      );

      await _drainFully(compute);
    });

    test(
      '8. idempotent asks: a rebuild with an unchanged key while that key '
      'is in flight dispatches nothing; the landing reply still serves',
      () async {
        final (:container, :points, :compute) = _setup();
        container
            .read(clusterBinProvider.notifier)
            .update(_dEffForBin(kMinZoomBin));
        points.set(
          _state(
            points: [
              _point(id: 'p1'),
              _point(id: 'p2', lat: 51.5009),
            ],
            sweepPosition: _centre,
          ),
        );

        container.read(clustersProvider); // dispatch #1 (score sort) — key A
        expect(compute.callCount, 1);

        container
            .read(mapSortProvider.notifier)
            .setSort(ClusterSort.recency); // key B
        container.read(clustersProvider);
        expect(compute.callCount, 1, reason: 'B parks — A is still in flight');

        container
            .read(mapSortProvider.notifier)
            .setSort(ClusterSort.score); // back to key A
        container.read(clustersProvider);
        expect(
          compute.callCount,
          1,
          reason: 'unchanged relative to the in-flight ask — deduped',
        );

        compute.releaseLatest(); // A's reply lands; desired is A
        await pumpEventQueue();

        expect(
          _memberIds(container, container.read(clustersProvider)),
          containsAll(['p1', 'p2']),
          reason: 'A was served, not dropped',
        );
        expect(
          compute.callCount,
          2,
          reason: 'the stale B ask, still parked, dispatches next',
        );

        compute.releaseLatest();
        await container.read(clustersProvider.notifier).whenSettled();
      },
    );

    test(
      '9. mid-warm coalescing: two displayed asks arriving mid-warm '
      'collapse to the newest — only it dispatches after the warm lands',
      () async {
        final (:container, :points, :compute) = _setup();
        final notifier = container.read(clustersProvider.notifier);
        notifier.markCameraIdle();

        container
            .read(clusterBinProvider.notifier)
            .update(_dEffForBin(kMinZoomBin));
        points.set(
          _state(
            points: [_point(id: 'p1')],
            sweepPosition: _centre,
          ),
        );

        container.read(clustersProvider); // dispatch #1 (bin 13)
        compute.releaseLatest();
        await pumpEventQueue(); // lands; kicks warm(bin 14), in flight
        expect(compute.callCount, 2);

        points.set(
          _state(
            points: [
              _point(id: 'p1'),
              _point(id: 'p2', lat: 51.501),
            ],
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

        expect(
          compute.callCount,
          2,
          reason:
              'the middle update never dispatches — still just the '
              'warm in flight',
        );

        compute.releaseLatest(); // warm(bin 14) lands
        await pumpEventQueue();
        expect(
          compute.callCount,
          3,
          reason: 'the newest pending ask dispatched on the warm landing',
        );

        compute.releaseLatest();
        await pumpEventQueue();
        expect(
          _memberIds(container, container.read(clustersProvider)),
          containsAll(['p1', 'p2', 'p3']),
        );
        // The near change bumped generation twice, wiping bin 14's earlier
        // memo entry — the drain re-warms it for the new generation, so
        // settle by draining rather than awaiting whenSettled directly.
        await _drainFully(compute);
      },
    );

    test('10. crossing miss: changing to an un-warmed bin returns last-good '
        'and schedules a recompute (unchanged existing behaviour)', () async {
      final (:container, :points, :compute) = _setup();
      container
          .read(clusterBinProvider.notifier)
          .update(_dEffForBin(kMinZoomBin));
      points.set(
        _state(
          points: [_point(id: 'p1')],
          sweepPosition: _centre,
        ),
      );

      container.read(clustersProvider);
      compute.releaseLatest();
      await container.read(clustersProvider.notifier).whenSettled();
      final binA = container.read(clustersProvider);

      container
          .read(clusterBinProvider.notifier)
          .update(_dEffForBin(kMinZoomBin + 1));
      final duringFlight = container.read(clustersProvider);

      expect(
        identical(duringFlight, binA),
        isTrue,
        reason: 'last-good held while the recompute is in flight',
      );
      expect(compute.callCount, 2);
      compute.releaseLatest();
      await container.read(clustersProvider.notifier).whenSettled();
    });

    test('11. failure bounds: a warm failure matching desired retries once as '
        'displayed; a displayed failure never retries; an unwanted warm '
        'failure stops the drain until the next kick', () async {
      final (:container, :points, :compute) = _setup();
      final notifier = container.read(clustersProvider.notifier);

      container
          .read(clusterBinProvider.notifier)
          .update(_dEffForBin(kMinZoomBin));
      points.set(
        _state(
          points: [_point(id: 'p1')],
          sweepPosition: _centre,
        ),
      );

      // ── warm failure matching desired retries once as displayed ──
      notifier.markCameraIdle();
      container.read(clustersProvider); // dispatch #1 (bin 13)
      compute.releaseLatest();
      await pumpEventQueue(); // lands; kicks warm(bin 14), in flight
      expect(compute.callCount, 2);

      container
          .read(clusterBinProvider.notifier)
          .update(_dEffForBin(kMinZoomBin + 1)); // cross into bin 14
      container.read(clustersProvider); // dedups against the in-flight warm
      compute.throwNext(ClusterWorkerException('warm boom'));
      compute.releaseLatest(); // bin 14's warm fails, matching desired
      await pumpEventQueue();
      expect(compute.callCount, 3, reason: 'retried once as displayed');

      // Busy now, before releasing the retry — otherwise its landing
      // would kick the drain onward to the next bin and this phase's
      // callCount bookkeeping would have to account for that too.
      notifier.markCameraBusy();
      compute.releaseLatest(); // the retry succeeds
      await pumpEventQueue();
      expect(
        container.read(clustersProvider).first.radiusMetres,
        absorptionRadiusForBin(kMinZoomBin + 1),
        reason: 'the retried displayed request served',
      );

      // ── a displayed failure is never retried ──
      final beforeDisplayedFailure = compute.callCount;
      points.set(
        _state(
          points: [
            _point(id: 'p1'),
            _point(id: 'p2', lat: 51.5009),
          ],
          sweepPosition: _centre,
        ),
      ); // new generation → miss → displayed dispatch
      container.read(clustersProvider);
      expect(compute.callCount, beforeDisplayedFailure + 1);
      compute.throwNext(ClusterWorkerException('displayed boom'));
      compute.releaseLatest();
      await pumpEventQueue();
      expect(
        compute.callCount,
        beforeDisplayedFailure + 1,
        reason: 'no retry — camera is busy so the drain cannot mask this',
      );

      // ── an unwanted warm failure stops the drain until the next kick ──
      notifier.markCameraIdle(); // re-warms this generation from bin 14
      compute.releaseLatest(); // bin 14 (desired) warms and succeeds
      await pumpEventQueue();
      expect(notifier.debugMemoLength, 1);

      final unwantedRequest = compute.requests.last;
      expect(
        unwantedRequest.radiusMetres,
        isNot(absorptionRadiusForBin(kMinZoomBin + 1)),
        reason: 'the drain has moved to a neighbour, not what\'s displayed',
      );
      final beforeUnwantedFailure = compute.callCount;

      compute.throwNext(ClusterWorkerException('unwanted warm boom'));
      compute.releaseLatest();
      await pumpEventQueue();
      expect(
        compute.callCount,
        beforeUnwantedFailure,
        reason: 'the drain stops here, not retried immediately',
      );

      notifier.markCameraIdle(); // the next kick
      expect(
        compute.callCount,
        beforeUnwantedFailure + 1,
        reason: 'the same missing bin is retried on the next kick',
      );

      await _drainFully(compute);
    });

    test('12. superseded displayed reply: a current-generation reply whose '
        'intent no longer matches is memoized, not served; crossing back is '
        'a memo hit', () async {
      final (:container, :points, :compute) = _setup();
      container
          .read(clusterBinProvider.notifier)
          .update(_dEffForBin(kMinZoomBin));
      final notifier = container.read(clustersProvider.notifier);

      points.set(
        _state(
          points: [_point(id: 'p1')],
          sweepPosition: _centre,
        ),
      );
      container.read(clustersProvider); // dispatch #1 (bin 13), gated
      expect(compute.callCount, 1);

      container
          .read(clusterBinProvider.notifier)
          .update(_dEffForBin(kMinZoomBin + 1)); // cross before #1 lands
      final duringFlight = container.read(clustersProvider); // parks (bin 14)
      expect(
        compute.callCount,
        1,
        reason: 'bin 14 parks — only one thing is ever in flight',
      );
      expect(notifier.debugMemoLength, 0);

      compute.releaseLatest(); // #1 (bin 13) lands; desired is bin 14 now
      await pumpEventQueue();

      expect(
        identical(container.read(clustersProvider), duringFlight),
        isTrue,
        reason: 'not served — the crossing moved on',
      );
      expect(
        notifier.debugMemoLength,
        1,
        reason: 'memoized anyway — the data is still a good answer',
      );
      expect(
        compute.callCount,
        2,
        reason: 'the parked bin-14 request dispatched next',
      );

      compute.releaseLatest(); // #2 (bin 14) lands and serves+memoizes
      await container.read(clustersProvider.notifier).whenSettled();

      container
          .read(clusterBinProvider.notifier)
          .update(_dEffForBin(kMinZoomBin)); // back to bin 13
      final crossedBack = container.read(clustersProvider);

      expect(
        compute.callCount,
        2,
        reason: 'no third dispatch — bin 13 hit the memo',
      );
      expect(
        crossedBack.first.radiusMetres,
        absorptionRadiusForBin(kMinZoomBin),
      );
    });

    test('13. generation bump: a new near instance clears the memo and the '
        'next drain refills it; a stale-generation warm landing is not '
        'memoized', () async {
      final (:container, :points, :compute) = _setup();
      final notifier = container.read(clustersProvider.notifier);
      notifier.markCameraIdle();

      container
          .read(clusterBinProvider.notifier)
          .update(_dEffForBin(kMinZoomBin));
      points.set(
        _state(
          points: [_point(id: 'p1')],
          sweepPosition: _centre,
        ),
      );

      container.read(clustersProvider); // dispatch #1 (gen 1, bin 13)
      compute.releaseLatest();
      await pumpEventQueue(); // lands; kicks warm(bin 14), gen 1, in flight
      expect(notifier.debugMemoLength, 1);
      expect(compute.callCount, 2);

      points.set(
        _state(
          points: [
            _point(id: 'p1'),
            _point(id: 'p2', lat: 51.5009),
          ],
          sweepPosition: _centre,
        ),
      ); // bumps the generation while bin 14's gen-1 warm is in flight
      container.read(clustersProvider); // gen 2, miss (memo cleared), parks
      expect(
        notifier.debugMemoLength,
        0,
        reason: 'the generation bump clears the memo outright',
      );

      compute.releaseLatest(); // the stale gen-1 warm(bin 14) lands
      await pumpEventQueue();
      expect(
        notifier.debugMemoLength,
        0,
        reason: 'a stale-generation warm landing is never memoized',
      );
      expect(
        compute.callCount,
        3,
        reason: 'the pending gen-2 displayed ask dispatched next',
      );

      compute.releaseLatest(); // gen-2 bin 13 lands
      await pumpEventQueue();
      expect(notifier.debugMemoLength, 1);

      await _drainFully(compute); // gen 2's own drain refills the ladder
      expect(
        notifier.debugMemoLength,
        greaterThan(1),
        reason: 'the drain refilled under the new generation',
      );
    });

    test('14. drill: no drain while drillScope is active', () async {
      final (:container, :points, :compute) = _setup();
      final notifier = container.read(clustersProvider.notifier);
      notifier.markCameraIdle();

      points.set(
        _state(
          points: [
            _point(id: 'p1'),
            _point(id: 'p2', lat: 51.5009),
          ],
          sweepPosition: _centre,
        ),
      );
      container
          .read(panelStackProvider.notifier)
          .push(_drillEntry('s1', ['p1', 'p2']));

      container.read(clustersProvider); // dispatch #1 (drill s1)
      compute.releaseLatest();
      await pumpEventQueue();
      expect(
        compute.callCount,
        1,
        reason: 'drilled — no camera-bin concept, nothing left to warm',
      );

      await pumpEventQueue(); // give any accidental continuation a chance
      expect(compute.callCount, 1);
    });

    test('15. whenSettled: not settled while a warm is in flight; completes '
        'when nothing is in flight and nothing is pending', () async {
      final (:container, :points, :compute) = _setup();
      final notifier = container.read(clustersProvider.notifier);
      notifier.markCameraIdle();

      container
          .read(clusterBinProvider.notifier)
          .update(_dEffForBin(kMinZoomBin));
      points.set(
        _state(
          points: [_point(id: 'p1')],
          sweepPosition: _centre,
        ),
      );

      container.read(clustersProvider); // dispatch #1 (bin 13)
      compute.releaseLatest();
      await pumpEventQueue(); // lands; kicks warm(bin 14), in flight

      var settledFlag = false;
      notifier.whenSettled().then((_) => settledFlag = true);
      await pumpEventQueue();
      expect(settledFlag, isFalse, reason: 'a warm is in flight');

      await _drainFully(compute);
      await pumpEventQueue();
      expect(settledFlag, isTrue);
    });
  });
}
