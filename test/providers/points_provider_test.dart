import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:geolocator/geolocator.dart';
import 'package:geo_social/core/filter/filter_state.dart';
import 'package:geo_social/models/post_point.dart';
import 'package:geo_social/core/models/post_type.dart';
import 'package:geo_social/core/models/visibility.dart';
import 'package:geo_social/core/filter/filter_provider.dart';
import 'package:geo_social/core/location/location_provider.dart';
import 'package:geo_social/providers/sources/readable_points_provider.dart';

// ── Fake API ──────────────────────────────────────────────────────────────────

class FakeReadablePointsApi implements ReadablePointsApi {
  int getPointsCallCount = 0;
  int getPointsChangedCallCount = 0;
  int getPointsStatsCallCount = 0;

  ({List<PostPoint> points, DateTime snapshotAt}) fullResult = (
    points: [],
    snapshotAt: DateTime.utc(2026, 1, 1),
  );

  ({List<PostPoint> upserts, List<String> removedIds, DateTime snapshotAt}) deltaResult = (
    upserts: [],
    removedIds: [],
    snapshotAt: DateTime.utc(2026, 1, 2),
  );

  ({List<({String id, int score})> stats, DateTime snapshotAt}) statsResult = (
    stats: [],
    snapshotAt: DateTime.utc(2026, 1, 3),
  );

  // Last args received — lets tests assert what was forwarded.
  FilterState? lastGetPointsFilter;
  double? lastChangedPrevLat;
  double? lastChangedPrevLng;
  DateTime? lastChangedSince;
  DateTime? lastStatsSince;

  @override
  Future<({List<PostPoint> points, DateTime snapshotAt})> getPoints({
    required double lat,
    required double lng,
    required FilterState filter,
  }) async {
    getPointsCallCount++;
    lastGetPointsFilter = filter;
    return fullResult;
  }

  @override
  Future<({List<PostPoint> upserts, List<String> removedIds, DateTime snapshotAt})>
      getPointsChanged({
    required double lat,
    required double lng,
    required double prevLat,
    required double prevLng,
    required DateTime since,
    required FilterState filter,
  }) async {
    getPointsChangedCallCount++;
    lastChangedPrevLat = prevLat;
    lastChangedPrevLng = prevLng;
    lastChangedSince = since;
    return deltaResult;
  }

  @override
  Future<({List<({String id, int score})> stats, DateTime snapshotAt})> getPointsStats({
    required double lat,
    required double lng,
    required DateTime since,
    required FilterState filter,
  }) async {
    getPointsStatsCallCount++;
    lastStatsSince = since;
    return statsResult;
  }
}

// ── Helpers ───────────────────────────────────────────────────────────────────

// Builds a Position at the given lat/lng with neutral sensor values.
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
}) =>
    PostPoint(
      id: id,
      lat: lat,
      lng: lng,
      cell: cell,
      score: score,
      publishedAt: DateTime.utc(2026, 1, 1),
      visibility: Visibility.public,
      isFriend: false,
      isOwn: false,
      postType: PostType.textOnly,
    );

// Base position: London.
const _baseLat = 51.5;
const _baseLng = -0.1;

// 1° latitude ≈ 111 320 m at any longitude.
const _metresPerDegLat = 111320.0;

// Past the movement threshold — kMovementThresholdMetres + a 50 m buffer.
const _nearLat = _baseLat + (kMovementThresholdMetres + 50) / _metresPerDegLat;
const _nearLng = _baseLng;

// Past the non-overlap distance — kNonOverlapDistanceMetres + a 500 m buffer.
const _farLat = _baseLat + (kNonOverlapDistanceMetres + 500) / _metresPerDegLat;
const _farLng = _baseLng;

// ── Container factory ─────────────────────────────────────────────────────────

({ProviderContainer container, FakeReadablePointsApi api, StreamController<Position> gps})
    _setup() {
  final api = FakeReadablePointsApi();
  final gps = StreamController<Position>.broadcast();

  final container = ProviderContainer(overrides: [
    readablePointsApiProvider.overrideWithValue(api),
    locationProvider.overrideWith((ref) => gps.stream),
  ]);

  addTearDown(gps.close);

  // Keep the provider actively subscribed for the whole test, mirroring how the
  // UI watches it. Without an active listener its internal
  // ref.listen(locationProvider) doesn't receive later stream events.
  container.listen(readablePointsProvider, (_, _) {}, fireImmediately: true);

  return (container: container, api: api, gps: gps);
}

// ── Tests ─────────────────────────────────────────────────────────────────────

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => FlutterSecureStorage.setMockInitialValues({}));

  group('readablePointsProvider', () {
    group('first GPS fix', () {
      test('triggers a full fetch and exposes the returned points', () async {
        final (:container, :api, :gps) = _setup();
        addTearDown(container.dispose);

        final p1 = _point(id: 'p1');
        final p2 = _point(id: 'p2');
        api.fullResult = (
          points: [p1, p2],
          snapshotAt: DateTime.utc(2026, 1, 1),
        );

        container.read(readablePointsProvider); // initialise
        gps.add(_pos(_baseLat, _baseLng));
        await pumpEventQueue();

        expect(api.getPointsCallCount, 1);
        final state = container.read(readablePointsProvider);
        expect(state.points.map((p) => p.id), containsAll(['p1', 'p2']));
        expect(state.lastFetchPosition, isNotNull);
      });
    });

    group('subsequent GPS tick within movement threshold', () {
      test('makes no network call', () async {
        final (:container, :api, :gps) = _setup();
        addTearDown(container.dispose);

        container.read(readablePointsProvider);
        // First fix → full fetch.
        gps.add(_pos(_baseLat, _baseLng));
        await pumpEventQueue();
        final callsAfterFirst = api.getPointsCallCount;

        // Second fix < 50 m away — just a local filter, no network.
        gps.add(_pos(_baseLat + 0.0001, _baseLng)); // ~11 m
        await pumpEventQueue();

        expect(api.getPointsCallCount, callsAfterFirst);
        expect(api.getPointsChangedCallCount, 0);
      });

      test('emits nothing when no point leaves the disc', () async {
        final (:container, :api, :gps) = _setup();
        addTearDown(container.dispose);

        api.fullResult = (
          points: [_point(id: 'p1')], // p1 well inside disc
          snapshotAt: DateTime.utc(2026, 1, 1),
        );
        container.read(readablePointsProvider);
        gps.add(_pos(_baseLat, _baseLng));
        await pumpEventQueue();

        var emitCount = 0;
        container.listen(readablePointsProvider, (_, _) => emitCount++, fireImmediately: false);

        gps.add(_pos(_baseLat + 0.0001, _baseLng)); // ~11 m, p1 still in disc
        await pumpEventQueue();

        expect(emitCount, 0);
      });

      test('emits exactly once when a point exits the disc', () async {
        final (:container, :api, :gps) = _setup();
        addTearDown(container.dispose);

        // pFar is placed 550 m south — outside the disc but returned by the API.
        // It is held in state after the full fetch; the next sub-threshold GPS
        // tick runs the local filter and removes it.
        final pFar = _point(
          id: 'far',
          lat: _baseLat - (kReadableRadiusMetres + 50) / _metresPerDegLat,
          lng: _baseLng,
        );
        api.fullResult = (
          points: [pFar, _point(id: 'near')],
          snapshotAt: DateTime.utc(2026, 1, 1),
        );
        container.read(readablePointsProvider);
        gps.add(_pos(_baseLat, _baseLng));
        await pumpEventQueue();

        var emitCount = 0;
        container.listen(readablePointsProvider, (_, _) => emitCount++, fireImmediately: false);

        gps.add(_pos(_baseLat + 0.0001, _baseLng)); // ~11 m, pFar still >500 m
        await pumpEventQueue();

        expect(emitCount, 1);
        expect(
          container.read(readablePointsProvider).points.map((p) => p.id),
          isNot(contains('far')),
        );
      });
    });

    group('GPS moves past the movement threshold', () {
      test('triggers a delta call with prev = last fetch position and since = last snapshot',
          () async {
        final (:container, :api, :gps) = _setup();
        addTearDown(container.dispose);

        final snapshot = DateTime.utc(2026, 6, 1);
        api.fullResult = (points: [], snapshotAt: snapshot);

        container.read(readablePointsProvider);
        gps.add(_pos(_baseLat, _baseLng));
        await pumpEventQueue();

        // Move ~100 m north — past 50 m threshold.
        gps.add(_pos(_nearLat, _nearLng));
        await pumpEventQueue();

        expect(api.getPointsChangedCallCount, 1);
        expect(api.lastChangedPrevLat, closeTo(_baseLat, 0.0001));
        expect(api.lastChangedPrevLng, closeTo(_baseLng, 0.0001));
        expect(api.lastChangedSince, snapshot);
      });

      test('delta upsert: a new id is added and an existing id is replaced in place', () async {
        final (:container, :api, :gps) = _setup();
        addTearDown(container.dispose);

        final existing = _point(id: 'p1', score: 1);
        api.fullResult = (points: [existing], snapshotAt: DateTime.utc(2026, 1, 1));

        container.read(readablePointsProvider);
        gps.add(_pos(_baseLat, _baseLng));
        await pumpEventQueue();

        final updated = _point(id: 'p1', score: 5); // same id, new score
        final newPoint = _point(id: 'p2');
        api.deltaResult = (
          upserts: [updated, newPoint],
          removedIds: [],
          snapshotAt: DateTime.utc(2026, 1, 2),
        );

        gps.add(_pos(_nearLat, _nearLng));
        await pumpEventQueue();

        final ids = container.read(readablePointsProvider).points.map((p) => p.id);
        expect(ids, containsAll(['p1', 'p2']));
        final p1 = container.read(readablePointsProvider).points.firstWhere((p) => p.id == 'p1');
        expect(p1.score, 5);
      });

      test('delta removed_ids are dropped from the held set', () async {
        final (:container, :api, :gps) = _setup();
        addTearDown(container.dispose);

        api.fullResult = (
          points: [_point(id: 'p1'), _point(id: 'p2')],
          snapshotAt: DateTime.utc(2026, 1, 1),
        );

        container.read(readablePointsProvider);
        gps.add(_pos(_baseLat, _baseLng));
        await pumpEventQueue();

        api.deltaResult = (
          upserts: [],
          removedIds: ['p1'],
          snapshotAt: DateTime.utc(2026, 1, 2),
        );

        gps.add(_pos(_nearLat, _nearLng));
        await pumpEventQueue();

        final ids = container.read(readablePointsProvider).points.map((p) => p.id);
        expect(ids, isNot(contains('p1')));
        expect(ids, contains('p2'));
      });

      test('non-empty delta advances fetch position and snapshot for next call', () async {
        final (:container, :api, :gps) = _setup();
        addTearDown(container.dispose);

        api.fullResult = (points: [], snapshotAt: DateTime.utc(2026, 1, 1));
        final newSnapshot = DateTime.utc(2026, 1, 2);
        // Non-empty delta so _set is called and lastFetchPosition advances.
        api.deltaResult = (
          upserts: [_point(id: 'new')],
          removedIds: [],
          snapshotAt: newSnapshot,
        );

        container.read(readablePointsProvider);
        gps.add(_pos(_baseLat, _baseLng));
        await pumpEventQueue();

        gps.add(_pos(_nearLat, _nearLng));
        await pumpEventQueue();

        expect(
          container.read(readablePointsProvider).lastFetchPosition!.latitude,
          closeTo(_nearLat, 0.0001),
        );

        // Second move: verify the next delta uses the snapshot from the first.
        final secondNearLat = _nearLat + (kMovementThresholdMetres + 50) / _metresPerDegLat;
        gps.add(_pos(secondNearLat, _nearLng));
        await pumpEventQueue();
        expect(api.lastChangedSince, newSnapshot);
      });

      test('empty delta emits nothing; next delta uses the advanced snapshot', () async {
        final (:container, :api, :gps) = _setup();
        addTearDown(container.dispose);

        api.fullResult = (points: [], snapshotAt: DateTime.utc(2026, 1, 1));
        final emptyDeltaSnapshot = DateTime.utc(2026, 1, 2);
        api.deltaResult = (upserts: [], removedIds: [], snapshotAt: emptyDeltaSnapshot);

        container.read(readablePointsProvider);
        gps.add(_pos(_baseLat, _baseLng));
        await pumpEventQueue();

        var emitCount = 0;
        container.listen(readablePointsProvider, (_, _) => emitCount++, fireImmediately: false);

        gps.add(_pos(_nearLat, _nearLng)); // triggers delta → empty result
        await pumpEventQueue();
        expect(emitCount, 0);

        // Second move: still > 50 m from lastFetchPosition (_baseLat), triggers
        // another delta whose since must use the advanced emptyDeltaSnapshot.
        final secondNearLat = _nearLat + (kMovementThresholdMetres + 50) / _metresPerDegLat;
        gps.add(_pos(secondNearLat, _nearLng));
        await pumpEventQueue();
        expect(api.lastChangedSince, emptyDeltaSnapshot);
      });
    });

    group('local distance filter', () {
      test('excludes a held point now >500 m from current GPS with no fetch', () async {
        final (:container, :api, :gps) = _setup();
        addTearDown(container.dispose);

        // pFar is within the initial disc but placed kReadableRadiusMetres + 50 m
        // south of base, so it falls outside the disc once the user moves north.
        final pFar = _point(
          id: 'far',
          lat: _baseLat - (kReadableRadiusMetres + 50) / _metresPerDegLat,
          lng: _baseLng,
        );
        final pNear = _point(id: 'near', lat: _baseLat, lng: _baseLng);
        api.fullResult = (
          points: [pFar, pNear],
          snapshotAt: DateTime.utc(2026, 1, 1),
        );

        container.read(readablePointsProvider);
        gps.add(_pos(_baseLat, _baseLng));
        await pumpEventQueue();

        final callsAfterFirst = api.getPointsCallCount;

        // Tiny move (no delta), but pFar is now >500 m from new position.
        gps.add(_pos(_baseLat + 0.0001, _baseLng)); // ~11 m
        await pumpEventQueue();

        expect(api.getPointsCallCount, callsAfterFirst);
        expect(api.getPointsChangedCallCount, 0);
        final ids = container.read(readablePointsProvider).points.map((p) => p.id);
        expect(ids, isNot(contains('far')));
        expect(ids, contains('near'));
      });
    });

    group('filter change', () {
      test('triggers a full refetch, not a delta', () async {
        final (:container, :api, :gps) = _setup();
        addTearDown(container.dispose);

        api.fullResult = (points: [], snapshotAt: DateTime.utc(2026, 1, 1));

        container.read(readablePointsProvider);
        gps.add(_pos(_baseLat, _baseLng));
        await pumpEventQueue();

        final callsBefore = api.getPointsCallCount;

        container.read(filterProvider.notifier).setSort('new');
        await pumpEventQueue();

        expect(api.getPointsCallCount, callsBefore + 1);
        expect(api.getPointsChangedCallCount, 0);
        expect(api.lastGetPointsFilter?.sort, 'new');
      });
    });

    group('jump past non-overlap distance', () {
      test('does a full refetch, not a delta', () async {
        final (:container, :api, :gps) = _setup();
        addTearDown(container.dispose);

        api.fullResult = (points: [], snapshotAt: DateTime.utc(2026, 1, 1));

        container.read(readablePointsProvider);
        gps.add(_pos(_baseLat, _baseLng));
        await pumpEventQueue();

        final callsBefore = api.getPointsCallCount;

        // ~1500 m jump — old and new 500 m discs don't overlap.
        gps.add(_pos(_farLat, _farLng));
        await pumpEventQueue();

        expect(api.getPointsCallCount, callsBefore + 1);
        expect(api.getPointsChangedCallCount, 0);
      });
    });

    group('refreshScores', () {
      test('updates scores for points whose id is in the stats result', () async {
        final (:container, :api, :gps) = _setup();
        addTearDown(container.dispose);

        final p1 = _point(id: 'p1', score: 1);
        final p2 = _point(id: 'p2', score: 2);
        api.fullResult = (points: [p1, p2], snapshotAt: DateTime.utc(2026, 1, 1));

        container.read(readablePointsProvider);
        gps.add(_pos(_baseLat, _baseLng));
        await pumpEventQueue();

        api.statsResult = (
          stats: [(id: 'p1', score: 99)],
          snapshotAt: DateTime.utc(2026, 1, 3),
        );

        await container.read(readablePointsProvider.notifier).refreshScores();

        final updated = container.read(readablePointsProvider).points.firstWhere((p) => p.id == 'p1');
        expect(updated.score, 99);
      });

      test('leaves unmatched points unchanged', () async {
        final (:container, :api, :gps) = _setup();
        addTearDown(container.dispose);

        final p2 = _point(id: 'p2', score: 7);
        api.fullResult = (points: [_point(id: 'p1'), p2], snapshotAt: DateTime.utc(2026, 1, 1));

        container.read(readablePointsProvider);
        gps.add(_pos(_baseLat, _baseLng));
        await pumpEventQueue();

        api.statsResult = (
          stats: [(id: 'p1', score: 50)],
          snapshotAt: DateTime.utc(2026, 1, 3),
        );

        await container.read(readablePointsProvider.notifier).refreshScores();

        final p2After = container.read(readablePointsProvider).points.firstWhere((p) => p.id == 'p2');
        expect(p2After.score, 7);
      });

      test('no matching ids: emits nothing and advances the stats cursor', () async {
        final (:container, :api, :gps) = _setup();
        addTearDown(container.dispose);

        api.fullResult = (points: [_point(id: 'p1')], snapshotAt: DateTime.utc(2026, 1, 1));
        container.read(readablePointsProvider);
        gps.add(_pos(_baseLat, _baseLng));
        await pumpEventQueue();

        final statsSnapshot = DateTime.utc(2026, 2, 1);
        api.statsResult = (stats: [(id: 'unknown', score: 99)], snapshotAt: statsSnapshot);

        var emitCount = 0;
        container.listen(readablePointsProvider, (_, _) => emitCount++, fireImmediately: false);

        await container.read(readablePointsProvider.notifier).refreshScores();
        expect(emitCount, 0);

        // Cursor advanced: next call passes statsSnapshot as since.
        api.statsResult = (stats: [], snapshotAt: DateTime.utc(2026, 2, 2));
        await container.read(readablePointsProvider.notifier).refreshScores();
        expect(api.lastStatsSince, statsSnapshot);
      });

      test('stats cursor survives an intervening delta (regression)', () async {
        // Before Pass 1 _deltaFetch created ReadablePointsState(...) without
        // statsSnapshotAt, silently nulling the cursor.
        final (:container, :api, :gps) = _setup();
        addTearDown(container.dispose);

        api.fullResult = (points: [_point(id: 'p1')], snapshotAt: DateTime.utc(2026, 1, 1));
        container.read(readablePointsProvider);
        gps.add(_pos(_baseLat, _baseLng));
        await pumpEventQueue();

        final statsSnapshot = DateTime.utc(2026, 2, 1);
        api.statsResult = (stats: [(id: 'unknown', score: 99)], snapshotAt: statsSnapshot);
        await container.read(readablePointsProvider.notifier).refreshScores();

        // Delta fetch must not reset the stats cursor.
        api.deltaResult = (
          upserts: [_point(id: 'new')],
          removedIds: [],
          snapshotAt: DateTime.utc(2026, 1, 3),
        );
        gps.add(_pos(_nearLat, _nearLng));
        await pumpEventQueue();

        api.statsResult = (stats: [], snapshotAt: DateTime.utc(2026, 2, 2));
        await container.read(readablePointsProvider.notifier).refreshScores();
        expect(api.lastStatsSince, statsSnapshot);
      });

      test('one changed score: emits once, only that PostPoint is a new instance', () async {
        final (:container, :api, :gps) = _setup();
        addTearDown(container.dispose);

        final p1 = _point(id: 'p1', score: 1);
        final p2 = _point(id: 'p2', score: 2);
        api.fullResult = (points: [p1, p2], snapshotAt: DateTime.utc(2026, 1, 1));
        container.read(readablePointsProvider);
        gps.add(_pos(_baseLat, _baseLng));
        await pumpEventQueue();

        final p2Before = container.read(readablePointsProvider).points.firstWhere((p) => p.id == 'p2');

        var emitCount = 0;
        container.listen(readablePointsProvider, (_, _) => emitCount++, fireImmediately: false);

        api.statsResult = (
          stats: [(id: 'p1', score: 99)],
          snapshotAt: DateTime.utc(2026, 1, 3),
        );
        await container.read(readablePointsProvider.notifier).refreshScores();

        expect(emitCount, 1);
        final points = container.read(readablePointsProvider).points;
        expect(points.firstWhere((p) => p.id == 'p1').score, 99);
        // p2 was not touched — must be the same instance.
        expect(identical(p2Before, points.firstWhere((p) => p.id == 'p2')), isTrue);
      });

      test('passes statsSnapshotAt as since on subsequent calls', () async {
        final (:container, :api, :gps) = _setup();
        addTearDown(container.dispose);

        api.fullResult = (points: [_point(id: 'p1')], snapshotAt: DateTime.utc(2026, 1, 1));

        container.read(readablePointsProvider);
        gps.add(_pos(_baseLat, _baseLng));
        await pumpEventQueue();

        final firstStatsSnapshot = DateTime.utc(2026, 2, 1);
        api.statsResult = (stats: [], snapshotAt: firstStatsSnapshot);
        await container.read(readablePointsProvider.notifier).refreshScores();

        api.statsResult = (stats: [], snapshotAt: DateTime.utc(2026, 2, 2));
        await container.read(readablePointsProvider.notifier).refreshScores();

        expect(api.lastStatsSince, firstStatsSnapshot);
      });

      test('is a no-op when there is no fetch position yet', () async {
        final (:container, :api, :gps) = _setup();
        addTearDown(container.dispose);

        container.read(readablePointsProvider);
        // No GPS fix — no fetch position.
        await pumpEventQueue();

        await container.read(readablePointsProvider.notifier).refreshScores();

        expect(api.getPointsStatsCallCount, 0);
      });
    });

    group('insertOptimistic', () {
      test('adds a new point not already present', () async {
        final (:container, :api, :gps) = _setup();
        addTearDown(container.dispose);

        api.fullResult = (points: [_point(id: 'p1')], snapshotAt: DateTime.utc(2026, 1, 1));
        container.read(readablePointsProvider);
        gps.add(_pos(_baseLat, _baseLng));
        await pumpEventQueue();

        container.read(readablePointsProvider.notifier).insertOptimistic(_point(id: 'new'));

        final ids = container.read(readablePointsProvider).points.map((p) => p.id);
        expect(ids, containsAll(['p1', 'new']));
      });

      test('replaces an existing point with the same id', () async {
        final (:container, :api, :gps) = _setup();
        addTearDown(container.dispose);

        api.fullResult = (
          points: [_point(id: 'p1', score: 1)],
          snapshotAt: DateTime.utc(2026, 1, 1),
        );
        container.read(readablePointsProvider);
        gps.add(_pos(_baseLat, _baseLng));
        await pumpEventQueue();

        container.read(readablePointsProvider.notifier).insertOptimistic(_point(id: 'p1', score: 9));

        final state = container.read(readablePointsProvider);
        expect(state.points.length, 1);
        expect(state.points.single.score, 9);
      });

      test('does not touch lastFetchPosition or isLoading', () async {
        final (:container, :api, :gps) = _setup();
        addTearDown(container.dispose);

        api.fullResult = (points: [], snapshotAt: DateTime.utc(2026, 1, 1));
        container.read(readablePointsProvider);
        gps.add(_pos(_baseLat, _baseLng));
        await pumpEventQueue();

        final before = container.read(readablePointsProvider);
        container.read(readablePointsProvider.notifier).insertOptimistic(_point(id: 'new'));
        final after = container.read(readablePointsProvider);

        expect(after.lastFetchPosition, before.lastFetchPosition);
        expect(after.isLoading, before.isLoading);
      });

      test('emits exactly once', () async {
        final (:container, :api, :gps) = _setup();
        addTearDown(container.dispose);

        api.fullResult = (points: [], snapshotAt: DateTime.utc(2026, 1, 1));
        container.read(readablePointsProvider);
        gps.add(_pos(_baseLat, _baseLng));
        await pumpEventQueue();

        var emitCount = 0;
        container.listen(readablePointsProvider, (_, _) => emitCount++, fireImmediately: false);
        container.read(readablePointsProvider.notifier).insertOptimistic(_point(id: 'new'));

        expect(emitCount, 1);
      });

      test('survives an immediately-following delta fetch that does not mention it', () async {
        final (:container, :api, :gps) = _setup();
        addTearDown(container.dispose);

        api.fullResult = (points: [], snapshotAt: DateTime.utc(2026, 1, 1));
        container.read(readablePointsProvider);
        gps.add(_pos(_baseLat, _baseLng));
        await pumpEventQueue();

        container.read(readablePointsProvider.notifier).insertOptimistic(_point(id: 'created'));

        // GPS moves past the threshold — triggers a delta that knows nothing
        // about the just-created post (server hasn't been polled for it yet).
        api.deltaResult = (upserts: [], removedIds: [], snapshotAt: DateTime.utc(2026, 1, 2));
        gps.add(_pos(_nearLat, _nearLng));
        await pumpEventQueue();

        final ids = container.read(readablePointsProvider).points.map((p) => p.id);
        expect(ids, contains('created'));
      });
    });
  });
}
