import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:geolocator/geolocator.dart';
import 'package:geo_social/models/discovery_cell.dart';
import 'package:geo_social/models/filter_state.dart';
import 'package:geo_social/providers/sources/discovery_fetch_provider.dart';
import 'package:geo_social/providers/sources/filter_provider.dart';
import 'package:geo_social/providers/sources/location_provider.dart';
import 'package:geo_social/providers/sources/readable_points_provider.dart';

// ── Fake API ──────────────────────────────────────────────────────────────────

class FakeDiscoveryApi implements DiscoveryApi {
  int getDiscoveryCallCount = 0;
  int getDiscoveryChangedCallCount = 0;

  ({List<DiscoveryCell> clusters, DateTime snapshotAt}) fullResult = (
    clusters: [],
    snapshotAt: DateTime.utc(2026, 1, 1),
  );

  ({List<DiscoveryCell> changed, List<String> removedCellIds, DateTime snapshotAt})
      deltaResult = (
    changed: [],
    removedCellIds: [],
    snapshotAt: DateTime.utc(2026, 1, 2),
  );

  FilterState? lastGetDiscoveryFilter;
  double? lastChangedPrevLat;
  double? lastChangedPrevLng;
  DateTime? lastChangedSince;

  @override
  Future<({List<DiscoveryCell> clusters, DateTime snapshotAt})> getDiscovery({
    required double lat,
    required double lng,
    required FilterState filter,
  }) async {
    getDiscoveryCallCount++;
    lastGetDiscoveryFilter = filter;
    return fullResult;
  }

  @override
  Future<({List<DiscoveryCell> changed, List<String> removedCellIds, DateTime snapshotAt})>
      getDiscoveryChanged({
    required double lat,
    required double lng,
    required double prevLat,
    required double prevLng,
    required DateTime since,
    required FilterState filter,
  }) async {
    getDiscoveryChangedCallCount++;
    lastChangedPrevLat = prevLat;
    lastChangedPrevLng = prevLng;
    lastChangedSince = since;
    return deltaResult;
  }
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

DiscoveryCell _cluster({
  required String cellId,
  int postCount = 3,
  int friendCount = 0,
}) =>
    DiscoveryCell(cellId: cellId, postCount: postCount, friendCount: friendCount, lat: 51.5, lng: -0.1);

const _baseLat = 51.5;
const _baseLng = -0.1;
const _metresPerDegLat = 111320.0;

const _nearLat = _baseLat + (kMovementThresholdMetres + 50) / _metresPerDegLat;
const _nearLng = _baseLng;

const _farLat = _baseLat + (kNonOverlapDistanceMetres + 500) / _metresPerDegLat;
const _farLng = _baseLng;

// ── Container factory ─────────────────────────────────────────────────────────

({ProviderContainer container, FakeDiscoveryApi api, StreamController<Position> gps}) _setup() {
  final api = FakeDiscoveryApi();
  final gps = StreamController<Position>.broadcast();

  final container = ProviderContainer(overrides: [
    discoveryApiProvider.overrideWithValue(api),
    locationProvider.overrideWith((ref) => gps.stream),
  ]);

  addTearDown(gps.close);
  container.listen(discoveryFetchProvider, (_, _) {}, fireImmediately: true);

  return (container: container, api: api, gps: gps);
}

// ── Tests ─────────────────────────────────────────────────────────────────────

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => FlutterSecureStorage.setMockInitialValues({}));

  group('discoveryFetchProvider', () {
    group('first GPS fix', () {
      test('triggers a full fetch and exposes the returned clusters', () async {
        final (:container, :api, :gps) = _setup();
        addTearDown(container.dispose);

        final c1 = _cluster(cellId: 'cell1');
        final c2 = _cluster(cellId: 'cell2');
        api.fullResult = (
          clusters: [c1, c2],
          snapshotAt: DateTime.utc(2026, 1, 1),
        );

        container.read(discoveryFetchProvider);
        gps.add(_pos(_baseLat, _baseLng));
        await pumpEventQueue();

        expect(api.getDiscoveryCallCount, 1);
        final state = container.read(discoveryFetchProvider);
        expect(state.clusters.map((c) => c.cellId), containsAll(['cell1', 'cell2']));
        expect(state.lastFetchPosition, isNotNull);
      });
    });

    group('subsequent GPS tick within movement threshold', () {
      test('makes no network call', () async {
        final (:container, :api, :gps) = _setup();
        addTearDown(container.dispose);

        container.read(discoveryFetchProvider);
        gps.add(_pos(_baseLat, _baseLng));
        await pumpEventQueue();
        final callsAfterFirst = api.getDiscoveryCallCount;

        gps.add(_pos(_baseLat + 0.0001, _baseLng)); // ~11 m
        await pumpEventQueue();

        expect(api.getDiscoveryCallCount, callsAfterFirst);
        expect(api.getDiscoveryChangedCallCount, 0);
      });
    });

    group('GPS moves past the movement threshold', () {
      test('triggers a delta call with prev = last fetch position and since = last snapshot',
          () async {
        final (:container, :api, :gps) = _setup();
        addTearDown(container.dispose);

        final snapshot = DateTime.utc(2026, 6, 1);
        api.fullResult = (clusters: [], snapshotAt: snapshot);

        container.read(discoveryFetchProvider);
        gps.add(_pos(_baseLat, _baseLng));
        await pumpEventQueue();

        gps.add(_pos(_nearLat, _nearLng));
        await pumpEventQueue();

        expect(api.getDiscoveryChangedCallCount, 1);
        expect(api.lastChangedPrevLat, closeTo(_baseLat, 0.0001));
        expect(api.lastChangedPrevLng, closeTo(_baseLng, 0.0001));
        expect(api.lastChangedSince, snapshot);
      });

      test('delta changed: a new cell_id is added and an existing cell_id is replaced', () async {
        final (:container, :api, :gps) = _setup();
        addTearDown(container.dispose);

        final existing = _cluster(cellId: 'cell1', postCount: 2);
        api.fullResult = (clusters: [existing], snapshotAt: DateTime.utc(2026, 1, 1));

        container.read(discoveryFetchProvider);
        gps.add(_pos(_baseLat, _baseLng));
        await pumpEventQueue();

        final updated = _cluster(cellId: 'cell1', postCount: 5);
        final newCluster = _cluster(cellId: 'cell2');
        api.deltaResult = (
          changed: [updated, newCluster],
          removedCellIds: [],
          snapshotAt: DateTime.utc(2026, 1, 2),
        );

        gps.add(_pos(_nearLat, _nearLng));
        await pumpEventQueue();

        final ids = container.read(discoveryFetchProvider).clusters.map((c) => c.cellId);
        expect(ids, containsAll(['cell1', 'cell2']));
        final cell1 =
            container.read(discoveryFetchProvider).clusters.firstWhere((c) => c.cellId == 'cell1');
        expect(cell1.postCount, 5);
      });

      test('delta removed_cell_ids are dropped from the held set', () async {
        final (:container, :api, :gps) = _setup();
        addTearDown(container.dispose);

        api.fullResult = (
          clusters: [_cluster(cellId: 'cell1'), _cluster(cellId: 'cell2')],
          snapshotAt: DateTime.utc(2026, 1, 1),
        );

        container.read(discoveryFetchProvider);
        gps.add(_pos(_baseLat, _baseLng));
        await pumpEventQueue();

        api.deltaResult = (
          changed: [],
          removedCellIds: ['cell1'],
          snapshotAt: DateTime.utc(2026, 1, 2),
        );

        gps.add(_pos(_nearLat, _nearLng));
        await pumpEventQueue();

        final ids = container.read(discoveryFetchProvider).clusters.map((c) => c.cellId);
        expect(ids, isNot(contains('cell1')));
        expect(ids, contains('cell2'));
      });

      test('delta changed cells with post_count 0 are filtered out', () async {
        final (:container, :api, :gps) = _setup();
        addTearDown(container.dispose);

        api.fullResult = (
          clusters: [_cluster(cellId: 'cell1', postCount: 3)],
          snapshotAt: DateTime.utc(2026, 1, 1),
        );

        container.read(discoveryFetchProvider);
        gps.add(_pos(_baseLat, _baseLng));
        await pumpEventQueue();

        api.deltaResult = (
          changed: [_cluster(cellId: 'cell1', postCount: 0)],
          removedCellIds: [],
          snapshotAt: DateTime.utc(2026, 1, 2),
        );

        gps.add(_pos(_nearLat, _nearLng));
        await pumpEventQueue();

        final ids = container.read(discoveryFetchProvider).clusters.map((c) => c.cellId);
        expect(ids, isNot(contains('cell1')));
      });

      test('empty delta produces zero notifications on discoveryFetchProvider', () async {
        final (:container, :api, :gps) = _setup();
        addTearDown(container.dispose);

        api.fullResult = (
          clusters: [_cluster(cellId: 'c1')],
          snapshotAt: DateTime.utc(2026, 1, 1),
        );
        api.deltaResult = (changed: [], removedCellIds: [], snapshotAt: DateTime.utc(2026, 1, 2));

        container.read(discoveryFetchProvider);
        gps.add(_pos(_baseLat, _baseLng));
        await pumpEventQueue();

        var notifications = 0;
        container.listen(discoveryFetchProvider, (_, _) => notifications++);

        gps.add(_pos(_nearLat, _nearLng));
        await pumpEventQueue();

        expect(notifications, 0);
      });

      test('snapshot advances after empty delta: next since uses the new snapshot', () async {
        final (:container, :api, :gps) = _setup();
        addTearDown(container.dispose);

        final snap1 = DateTime.utc(2026, 1, 1);
        final snap2 = DateTime.utc(2026, 1, 2);
        api.fullResult = (clusters: [], snapshotAt: snap1);
        api.deltaResult = (changed: [], removedCellIds: [], snapshotAt: snap2);

        container.read(discoveryFetchProvider);
        gps.add(_pos(_baseLat, _baseLng));
        await pumpEventQueue();

        // First delta (empty): advances snapshot to snap2.
        gps.add(_pos(_nearLat, _nearLng));
        await pumpEventQueue();

        // Second delta: since must be snap2, not snap1.
        const step = (kMovementThresholdMetres + 50) / _metresPerDegLat;
        gps.add(_pos(_nearLat + step, _nearLng));
        await pumpEventQueue();

        expect(api.lastChangedSince, snap2);
      });

      test('unchanged cluster instances are kept by reference after a partial delta', () async {
        final (:container, :api, :gps) = _setup();
        addTearDown(container.dispose);

        final c1 = _cluster(cellId: 'c1');
        final c2 = _cluster(cellId: 'c2');
        api.fullResult = (clusters: [c1, c2], snapshotAt: DateTime.utc(2026, 1, 1));

        container.read(discoveryFetchProvider);
        gps.add(_pos(_baseLat, _baseLng));
        await pumpEventQueue();

        final c1AfterFull =
            container.read(discoveryFetchProvider).clusters.firstWhere((c) => c.cellId == 'c1');

        // Delta only updates c2; c1 is unchanged.
        api.deltaResult = (
          changed: [_cluster(cellId: 'c2', postCount: 10)],
          removedCellIds: [],
          snapshotAt: DateTime.utc(2026, 1, 2),
        );

        gps.add(_pos(_nearLat, _nearLng));
        await pumpEventQueue();

        final c1AfterDelta =
            container.read(discoveryFetchProvider).clusters.firstWhere((c) => c.cellId == 'c1');
        expect(identical(c1AfterFull, c1AfterDelta), isTrue);
      });
    });

    group('filter change', () {
      test('triggers a full refetch, not a delta', () async {
        final (:container, :api, :gps) = _setup();
        addTearDown(container.dispose);

        api.fullResult = (clusters: [], snapshotAt: DateTime.utc(2026, 1, 1));

        container.read(discoveryFetchProvider);
        gps.add(_pos(_baseLat, _baseLng));
        await pumpEventQueue();

        final callsBefore = api.getDiscoveryCallCount;

        container.read(filterProvider.notifier).setSort('new');
        await pumpEventQueue();

        expect(api.getDiscoveryCallCount, callsBefore + 1);
        expect(api.getDiscoveryChangedCallCount, 0);
        expect(api.lastGetDiscoveryFilter?.sort, 'new');
      });
    });

    group('jump past non-overlap distance', () {
      test('does a full refetch, not a delta', () async {
        final (:container, :api, :gps) = _setup();
        addTearDown(container.dispose);

        api.fullResult = (clusters: [], snapshotAt: DateTime.utc(2026, 1, 1));

        container.read(discoveryFetchProvider);
        gps.add(_pos(_baseLat, _baseLng));
        await pumpEventQueue();

        final callsBefore = api.getDiscoveryCallCount;

        gps.add(_pos(_farLat, _farLng));
        await pumpEventQueue();

        expect(api.getDiscoveryCallCount, callsBefore + 1);
        expect(api.getDiscoveryChangedCallCount, 0);
      });
    });
  });
}
