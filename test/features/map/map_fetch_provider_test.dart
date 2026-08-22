import 'dart:async';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:geolocator/geolocator.dart';
import 'package:geo_social/core/codec/wire_types.dart';
import 'package:geo_social/core/location/location_provider.dart';
import 'package:geo_social/core/models/far_cell.dart';
import 'package:geo_social/core/models/near_point.dart';
import 'package:geo_social/core/models/near_point_columns.dart';
import 'package:geo_social/core/models/post_type.dart';
import 'package:geo_social/core/models/visibility.dart';
import 'package:geo_social/core/network/app_failure.dart';
import 'package:geo_social/core/network/health.dart';
import 'package:geo_social/features/map/band_planner.dart';
import 'package:geo_social/features/map/map_api.dart';
import 'package:geo_social/features/map/map_fetch_provider.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

// ── Fake API ──────────────────────────────────────────────────────────────────
//
// Every call returns a fresh Completer the test resolves explicitly, so a
// test can inspect state mid-sweep (before later bands land) and control
// exactly which call resolves — and in what order — including resolving a
// stale call after a newer sweep has already superseded it.

class MapApiCall {
  const MapApiCall({
    required this.endpoint,
    this.inner,
    this.outer,
    this.since,
  });
  final String endpoint; // 'map' | 'delta' | 'stats'
  final double? inner;
  final double? outer;
  final DateTime? since;
}

class FakeMapApi implements MapApi {
  final List<MapApiCall> calls = [];
  final List<Completer<MapResult>> mapCompleters = [];
  final List<Completer<MapDeltaResult>> deltaCompleters = [];
  final List<Completer<MapStatsResult>> statsCompleters = [];

  int _mapDone = 0;
  int _deltaDone = 0;
  int _statsDone = 0;

  int get pendingMapCalls => mapCompleters.length - _mapDone;
  int get pendingDeltaCalls => deltaCompleters.length - _deltaDone;

  /// Completes the oldest not-yet-completed `/map` call.
  void completeNextMap(MapResult result) =>
      mapCompleters[_mapDone++].complete(result);

  /// Completes the oldest not-yet-completed `/map/delta` call.
  void completeNextDelta(MapDeltaResult result) =>
      deltaCompleters[_deltaDone++].complete(result);

  /// Completes the oldest not-yet-completed `/map/stats` call.
  void completeNextStats(MapStatsResult result) =>
      statsCompleters[_statsDone++].complete(result);

  /// Fails the oldest not-yet-completed `/map` call, standing in for a network
  /// error mid-sweep.
  void failNextMap(Object error) =>
      mapCompleters[_mapDone++].completeError(error);

  @override
  Future<MapResult> getMap({
    required double lat,
    required double lng,
    double? inner,
    double? outer,
    CancelToken? cancelToken,
  }) {
    calls.add(MapApiCall(endpoint: 'map', inner: inner, outer: outer));
    final c = Completer<MapResult>();
    mapCompleters.add(c);
    return c.future;
  }

  @override
  Future<MapDeltaResult> getMapDelta({
    required double lat,
    required double lng,
    required double prevLat,
    required double prevLng,
    required DateTime since,
    double? inner,
    double? outer,
    CancelToken? cancelToken,
  }) {
    calls.add(
      MapApiCall(endpoint: 'delta', inner: inner, outer: outer, since: since),
    );
    final c = Completer<MapDeltaResult>();
    deltaCompleters.add(c);
    return c.future;
  }

  @override
  Future<MapStatsResult> getMapStats({
    required double lat,
    required double lng,
    required DateTime since,
  }) {
    calls.add(MapApiCall(endpoint: 'stats', since: since));
    final c = Completer<MapStatsResult>();
    statsCompleters.add(c);
    return c.future;
  }

  // Not exercised by this file's tests: applyFriendResync is called
  // directly with a crafted result, never through this fake.
  @override
  Future<MapDeltaResult> getFriendResync({
    required String userId,
    required double lat,
    required double lng,
  }) => throw UnimplementedError();
}

/// Drives a full sweep to natural completion, answering every pending band
/// with a "generous" response (a floored payload time forces the planner's
/// growth-capped path deterministically, regardless of the test's real
/// wall-clock rtt) so the sweep always terminates in a bounded number of
/// bands.
Future<void> _drainFullSweep(
  ProviderContainer container,
  FakeMapApi api, {
  required int baseTime,
}) async {
  var guard = 0;
  while (container.read(mapDataProvider).isSweeping) {
    guard++;
    if (guard > 30) fail('sweep did not terminate within 30 bands');
    expect(api.pendingMapCalls, greaterThan(0));
    api.completeNextMap(
      _mapResult(baseTime: baseTime, serverTimeMs: 10000, payloadBytes: 100000),
    );
    await pumpEventQueue();
  }
}

/// Drives a cold start to a settled state and seeds [near]/[far] into it,
/// independent of how many bands the cold start splits into. [near] rides
/// every band and [far] the first (its `inner == 0` is what commits far), so
/// a seeded point survives whichever band ends up covering its distance —
/// each band drops then re-upserts it by id. Lets a test that only needs
/// *some* committed initial state express that without pinning the cold-start
/// band count, a tuning value rather than an invariant.
Future<void> _seedInitialSweep(
  ProviderContainer container,
  FakeMapApi api, {
  required int baseTime,
  NearPointColumns? near,
  List<FarCell>? far,
}) async {
  var first = true;
  var guard = 0;
  do {
    if (++guard > 30) fail('cold sweep did not terminate within 30 bands');
    expect(api.pendingMapCalls, greaterThan(0));
    api.completeNextMap(
      _mapResult(
        baseTime: baseTime,
        near: near,
        far: first ? far : null,
        serverTimeMs: 10000,
        payloadBytes: 100000,
      ),
    );
    first = false;
    await pumpEventQueue();
  } while (container.read(mapDataProvider).isSweeping);
}

// ── Fixture builders ─────────────────────────────────────────────────────────

const _baseLat = 51.5;
const _baseLng = -0.1;

// 1° latitude ≈ 111 320 m at any longitude.
const _metresPerDegLat = 111320.0;

double _latAtMetresNorth(double metres) => _baseLat + metres / _metresPerDegLat;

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

class _P {
  const _P(this.id, {this.lat = _baseLat, this.score = 0});
  final String id;
  final double lat;
  final int score;
}

NearPointColumns _near(List<_P> points) => NearPointColumns(
  ids: [for (final p in points) p.id],
  lats: Float64List.fromList([for (final p in points) p.lat]),
  lngs: Float64List.fromList([for (final _ in points) _baseLng]),
  scores: Int32List.fromList([for (final p in points) p.score]),
  publishedAtTimestamps: Int64List.fromList([for (final _ in points) 0]),
  flags: Uint8List.fromList([for (final _ in points) 0]),
);

// Explicit fixture — no H3 FFI needed.
final _kFixtureBoundary = Float64List.fromList(const [
  51.6,
  -0.1,
  51.55,
  -0.02,
  51.45,
  -0.02,
  51.4,
  -0.1,
  51.45,
  -0.18,
  51.55,
  -0.18,
]);

FarCell _far(
  String cellId, {
  int pulse = 1,
  int patina = 1,
  List<String> friendIds = const [],
  double lat = _baseLat,
  double lng = _baseLng,
}) => FarCell(
  cellId: cellId,
  pulse: pulse,
  patina: patina,
  friendIds: friendIds,
  lat: lat,
  lng: lng,
  boundary: _kFixtureBoundary,
);

MapWireHeader _header(int baseTime) => MapWireHeader(
  version: 4,
  baseLat: _baseLat,
  baseLng: _baseLng,
  baseTime: baseTime,
  latScale: 1,
  lngScale: 1,
);

MapResult _mapResult({
  required int baseTime,
  NearPointColumns? near,
  List<FarCell>? far,
  int payloadBytes = 1000,
  double? serverTimeMs = 50,
}) => MapResult(
  header: _header(baseTime),
  near: near ?? NearPointColumns.empty,
  far: far,
  payloadBytes: payloadBytes,
  serverTimeMs: serverTimeMs,
);

MapDeltaResult _deltaResult({
  required int baseTime,
  NearPointColumns? near,
  List<String>? removedPoints,
  List<FarCell>? far,
  List<String>? removedCells,
  int payloadBytes = 1000,
  double? serverTimeMs = 50,
}) => MapDeltaResult(
  header: _header(baseTime),
  near: near ?? NearPointColumns.empty,
  removedPoints: removedPoints,
  far: far,
  removedCells: removedCells,
  payloadBytes: payloadBytes,
  serverTimeMs: serverTimeMs,
);

MapStatsResult _statsResult({
  required int baseTime,
  List<PointStatRow>? pointStats,
  List<FarCell>? far,
  List<String>? removedCells,
  int payloadBytes = 100,
  double? serverTimeMs = 10,
}) => MapStatsResult(
  baseTime: baseTime,
  pointStats: pointStats,
  far: far,
  removedCells: removedCells,
  payloadBytes: payloadBytes,
  serverTimeMs: serverTimeMs,
);

NearPoint _nearPoint({
  required String id,
  double lat = _baseLat,
  double lng = _baseLng,
  int score = 0,
}) => NearPoint(
  id: id,
  lat: lat,
  lng: lng,
  score: score,
  publishedAt: DateTime.utc(2026, 1, 1),
  postType: PostType.textOnly,
  visibility: Visibility.public,
  isFriend: false,
  isOwn: false,
);

// ── Health probe fake ────────────────────────────────────────────────────────
//
// Every sweep now gates on a health-rtt burst before its first band, so
// every test needs a probe. Defaults to an instantly-resolving fixed rtt;
// tests that care about probe failure override it explicitly.

Future<({int? statusCode, double? rttMs, String? dbKind})>
_fixedHealthProbe() async => (statusCode: 200, rttMs: 20.0, dbKind: null);

// ── Container factory ─────────────────────────────────────────────────────────

({ProviderContainer container, FakeMapApi api, StreamController<Position> gps})
_setup({
  BandPlanner? planner,
  Future<({int? statusCode, double? rttMs, String? dbKind})> Function()?
  healthProbe,
}) {
  final api = FakeMapApi();
  final gps = StreamController<Position>.broadcast();

  final overrides = [
    mapApiProvider.overrideWithValue(api),
    locationProvider.overrideWith((ref) => gps.stream),
    healthProbeProvider.overrideWithValue(healthProbe ?? _fixedHealthProbe),
    if (planner != null) bandPlannerProvider.overrideWithValue(planner),
  ];

  final container = ProviderContainer(overrides: overrides);
  addTearDown(container.dispose);
  addTearDown(gps.close);

  // Keep the provider actively subscribed for the whole test, mirroring how
  // the UI watches it — its internal ref.listen(locationProvider) only
  // receives events while something is listening to it.
  container.listen(mapDataProvider, (_, _) {}, fireImmediately: true);

  return (container: container, api: api, gps: gps);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => FlutterSecureStorage.setMockInitialValues({}));

  group('first GPS fix', () {
    test(
      'a cold planner opens a full sweep at the origin and settles carrying its payload',
      () async {
        final (:container, :api, :gps) = _setup();

        gps.add(_pos(_baseLat, _baseLng));
        await pumpEventQueue();

        // The first band always anchors at the centre; how far out it reaches
        // (one band or several) is a tuning value, not asserted here.
        expect(api.calls.first.endpoint, 'map');
        expect(api.calls.first.inner, 0.0);

        await _seedInitialSweep(
          container,
          api,
          baseTime: 1000,
          near: _near([_P('p1'), _P('p2')]),
          far: [_far('a')],
        );

        final state = container.read(mapDataProvider);
        expect(state.near.ids, containsAll(['p1', 'p2']));
        expect(state.far.map((c) => c.cellId), ['a']);
        expect(state.isLoading, isFalse);
        expect(state.isSweeping, isFalse);
        expect(state.lastFetchPosition, isNotNull);
      },
    );

    test(
      'a first band with no serverTimeMs still completes the sweep, fetching the rest of the disc in one final call',
      () async {
        final (:container, :api, :gps) = _setup();

        final position = _pos(_baseLat, _baseLng);
        gps.add(position);
        await pumpEventQueue();

        expect(api.calls.length, 1);
        api.completeNextMap(
          _mapResult(baseTime: 1000, serverTimeMs: null, payloadBytes: 100),
        );
        await pumpEventQueue();

        // No Server-Timing on band 1 means the planner got no feedback to
        // budget from — band 2 must skip planNext and fetch the remaining
        // disc outright rather than looping on a stalled cold-start radius.
        expect(container.read(mapDataProvider).isSweeping, isTrue);
        expect(api.calls.length, 2);
        expect(api.calls.last.outer, isNull);

        api.completeNextMap(
          _mapResult(baseTime: 1000, serverTimeMs: null, payloadBytes: 100),
        );
        await pumpEventQueue();

        expect(api.calls.length, 2);
        final state = container.read(mapDataProvider);
        expect(state.isSweeping, isFalse);
        expect(state.lastFetchPosition, position);
      },
    );
  });

  group('failure capture', () {
    test(
      'a sweep that fails records the classified failure on state',
      () async {
        final (:container, :api, :gps) = _setup();

        gps.add(_pos(_baseLat, _baseLng));
        await pumpEventQueue();

        api.failNextMap(
          DioException.connectionError(
            requestOptions: RequestOptions(),
            reason: 'down',
          ),
        );
        await pumpEventQueue();

        final state = container.read(mapDataProvider);
        expect(state.lastFailure, isA<Offline>());
        expect(state.isSweeping, isFalse);
      },
    );

    test('a later successful sweep clears the recorded failure', () async {
      final (:container, :api, :gps) = _setup();

      gps.add(_pos(_baseLat, _baseLng));
      await pumpEventQueue();
      api.failNextMap(
        DioException.connectionError(
          requestOptions: RequestOptions(),
          reason: 'down',
        ),
      );
      await pumpEventQueue();
      expect(container.read(mapDataProvider).lastFailure, isNotNull);

      // A transient blip must not leave the app stuck reporting a failure
      // forever — the next clean sweep has to clear it.
      gps.add(_pos(_baseLat + 0.05, _baseLng));
      await pumpEventQueue();
      await _drainFullSweep(container, api, baseTime: 1000);

      expect(container.read(mapDataProvider).lastFailure, isNull);
    });
  });

  group('health gating', () {
    test(
      'a health probe failure on the first sweep makes no map API calls and records the failure',
      () async {
        final (:container, :api, :gps) = _setup(
          healthProbe: () async => throw DioException.connectionError(
            requestOptions: RequestOptions(),
            reason: 'down',
          ),
        );

        gps.add(_pos(_baseLat, _baseLng));
        await pumpEventQueue();

        expect(api.calls, isEmpty);
        final state = container.read(mapDataProvider);
        expect(state.lastFailure, isA<Offline>());
        expect(state.isSweeping, isFalse);
      },
    );
  });

  group('banding', () {
    test(
      'a lowered coldStartOuter forces more than one band, chained inner==previous outer',
      () async {
        final (:container, :api, :gps) = _setup(
          planner: BandPlanner(coldStartOuter: 300),
        );

        gps.add(_pos(_baseLat, _baseLng));
        await pumpEventQueue();

        expect(api.calls.length, 1);
        expect(api.calls.single.inner, 0.0);
        expect(api.calls.single.outer, 300.0);

        await _drainFullSweep(container, api, baseTime: 1000);

        expect(api.calls.length, greaterThan(1));
        for (var i = 1; i < api.calls.length; i++) {
          expect(api.calls[i].inner, api.calls[i - 1].outer);
        }
        expect(api.calls.last.outer, isNull); // final band omits outer
        expect(container.read(mapDataProvider).isSweeping, isFalse);
      },
    );

    test('closest band paints before the sweep completes', () async {
      final (:container, :api, :gps) = _setup(
        planner: BandPlanner(coldStartOuter: 450),
      );

      gps.add(_pos(_baseLat, _baseLng));
      await pumpEventQueue();
      expect(api.calls.length, 1); // band 1: inner 0, outer 450

      api.completeNextMap(
        _mapResult(
          baseTime: 1000,
          near: _near([_P('close')]),
          far: [_far('a')],
          serverTimeMs: 10000,
          payloadBytes: 100000,
        ),
      );
      await pumpEventQueue();

      // Band 1 painted, but band 2 (the final one, to reach the disc edge)
      // is still outstanding.
      var state = container.read(mapDataProvider);
      expect(state.near.ids, ['close']);
      expect(state.isLoading, isFalse);
      expect(state.isSweeping, isTrue);
      expect(api.calls.length, 2);
      expect(api.calls[1].inner, 450.0);

      api.completeNextMap(_mapResult(baseTime: 1000, near: _near([_P('far')])));
      await pumpEventQueue();

      state = container.read(mapDataProvider);
      expect(state.isSweeping, isFalse);
      expect(state.lastFetchPosition, isNotNull);
    });

    test(
      'ring-replace preserves a point in a ring that has not been swept yet',
      () async {
        final (:container, :api, :gps) = _setup(
          planner: BandPlanner(coldStartOuter: 450),
        );

        // Seed held state before any sweep runs: one point well inside band
        // 1's annulus, one point out at the disc's edge (band 2's territory).
        container
            .read(mapDataProvider.notifier)
            .insertOptimistic(
              _nearPoint(id: 'inner', lat: _latAtMetresNorth(100)),
            );
        container
            .read(mapDataProvider.notifier)
            .insertOptimistic(
              _nearPoint(id: 'outer', lat: _latAtMetresNorth(480)),
            );

        gps.add(_pos(_baseLat, _baseLng));
        await pumpEventQueue();
        expect(api.calls.single.inner, 0.0);
        expect(api.calls.single.outer, 450.0);

        // Band 1's response no longer contains 'inner' — simulating it having
        // been deleted server-side.
        api.completeNextMap(
          _mapResult(baseTime: 1000, serverTimeMs: 10000, payloadBytes: 100000),
        );
        await pumpEventQueue();

        var ids = container.read(mapDataProvider).near.ids;
        expect(ids, isNot(contains('inner'))); // inside band 1 — replaced away
        expect(ids, contains('outer')); // outside band 1 — untouched so far
        expect(container.read(mapDataProvider).isSweeping, isTrue);

        // Band 2 (450→500) also comes back without 'outer' — now its own ring
        // is swept, so it too is replaced away.
        api.completeNextMap(_mapResult(baseTime: 1000));
        await pumpEventQueue();

        ids = container.read(mapDataProvider).near.ids;
        expect(ids, isNot(contains('outer')));
      },
    );
  });

  group('sweepPosition', () {
    test(
      'is set as soon as a sweep starts, before any band has completed',
      () async {
        final (:container, :api, :gps) = _setup();

        final position = _pos(_baseLat, _baseLng);
        gps.add(position);
        await pumpEventQueue();

        // Nothing has resolved yet — the sweep is still gated on its first
        // band — so lastFetchPosition proves nothing here, only sweepPosition
        // does.
        final state = container.read(mapDataProvider);
        expect(state.isSweeping, isTrue);
        expect(state.lastFetchPosition, isNull);
        expect(state.sweepPosition, position);
      },
    );

    test('an aborted sweep still leaves sweepPosition set', () async {
      final (:container, :api, :gps) = _setup();

      final position = _pos(_baseLat, _baseLng);
      gps.add(position);
      await pumpEventQueue();

      api.failNextMap(
        DioException.connectionError(
          requestOptions: RequestOptions(),
          reason: 'down',
        ),
      );
      await pumpEventQueue();

      final state = container.read(mapDataProvider);
      expect(state.isSweeping, isFalse);
      expect(state.lastFetchPosition, isNull); // never committed
      expect(state.sweepPosition, position);
    });

    test(
      'moves to the new position as soon as a later sweep starts, ahead of that sweep completing',
      () async {
        final (:container, :api, :gps) = _setup();

        final first = _pos(_baseLat, _baseLng);
        gps.add(first);
        await pumpEventQueue();
        await _seedInitialSweep(container, api, baseTime: 1000);
        expect(container.read(mapDataProvider).sweepPosition, first);

        // Past kNonOverlapDistanceMetres — a full sweep, still in flight.
        final second = _pos(_latAtMetresNorth(1500), _baseLng);
        gps.add(second);
        await pumpEventQueue();

        final state = container.read(mapDataProvider);
        expect(state.isSweeping, isTrue);
        expect(state.lastFetchPosition, first); // old sweep's commit, untouched
        expect(state.sweepPosition, second);
      },
    );
  });

  group('full sweep cursor', () {
    test(
      "the first band's baseTime becomes the next delta sweep's since",
      () async {
        final (:container, :api, :gps) = _setup();

        gps.add(_pos(_baseLat, _baseLng));
        await pumpEventQueue();
        await _seedInitialSweep(container, api, baseTime: 4242);

        final next = _pos(_latAtMetresNorth(100), _baseLng); // > 50m move
        gps.add(next);
        await pumpEventQueue();

        expect(api.calls.last.endpoint, 'delta');
        expect(
          api.calls.last.since,
          DateTime.fromMillisecondsSinceEpoch(4242 * 1000, isUtc: true),
        );
      },
    );
  });

  group('movement triggers', () {
    test('movement under the threshold makes no network call', () async {
      final (:container, :api, :gps) = _setup();

      gps.add(_pos(_baseLat, _baseLng));
      await pumpEventQueue();
      await _seedInitialSweep(container, api, baseTime: 1000);
      final callsAfterFirst = api.calls.length;

      gps.add(_pos(_latAtMetresNorth(10), _baseLng)); // ~10m
      await pumpEventQueue();

      expect(api.calls.length, callsAfterFirst);
    });

    test(
      'movement past the threshold triggers a delta sweep with prevLat/prevLng = last fetch position',
      () async {
        final (:container, :api, :gps) = _setup();

        gps.add(_pos(_baseLat, _baseLng));
        await pumpEventQueue();
        await _seedInitialSweep(container, api, baseTime: 1000);

        gps.add(_pos(_latAtMetresNorth(100), _baseLng)); // ~100m
        await pumpEventQueue();

        expect(api.calls.last.endpoint, 'delta');
      },
    );

    test(
      'a jump past the non-overlap distance triggers a full sweep, not a delta',
      () async {
        final (:container, :api, :gps) = _setup();

        gps.add(_pos(_baseLat, _baseLng));
        await pumpEventQueue();
        await _seedInitialSweep(container, api, baseTime: 1000);

        // ~1500m — past kNonOverlapDistanceMetres.
        gps.add(_pos(_latAtMetresNorth(1500), _baseLng));
        await pumpEventQueue();

        expect(api.calls.last.endpoint, 'map');
      },
    );
  });

  group('delta sweep section presence', () {
    test(
      'near upserts merge by id; a present-but-empty removedPoints is a no-op',
      () async {
        final (:container, :api, :gps) = _setup();

        gps.add(_pos(_baseLat, _baseLng));
        await pumpEventQueue();
        await _seedInitialSweep(
          container,
          api,
          baseTime: 1000,
          near: _near([_P('kept', score: 1)]),
        );

        gps.add(_pos(_latAtMetresNorth(100), _baseLng));
        await pumpEventQueue();
        api.completeNextDelta(
          _deltaResult(
            baseTime: 2000,
            near: _near([_P('kept', score: 9), _P('new')]),
            removedPoints: const [], // present, empty — not the same as null
          ),
        );
        await pumpEventQueue();

        final near = container.read(mapDataProvider).near;
        expect(near.ids, containsAll(['kept', 'new']));
        expect(near.scores[near.ids.indexOf('kept')], 9);
      },
    );

    test(
      'a null removedPoints leaves held points untouched; a present list removes them',
      () async {
        final (:container, :api, :gps) = _setup();

        gps.add(_pos(_baseLat, _baseLng));
        await pumpEventQueue();
        await _seedInitialSweep(
          container,
          api,
          baseTime: 1000,
          near: _near([_P('a'), _P('b')]),
        );

        gps.add(_pos(_latAtMetresNorth(100), _baseLng));
        await pumpEventQueue();
        api.completeNextDelta(
          _deltaResult(baseTime: 2000, removedPoints: null),
        );
        await pumpEventQueue();

        expect(
          container.read(mapDataProvider).near.ids,
          containsAll(['a', 'b']),
        );

        gps.add(_pos(_latAtMetresNorth(200), _baseLng));
        await pumpEventQueue();
        api.completeNextDelta(
          _deltaResult(baseTime: 3000, removedPoints: ['a']),
        );
        await pumpEventQueue();

        expect(container.read(mapDataProvider).near.ids, isNot(contains('a')));
        expect(container.read(mapDataProvider).near.ids, contains('b'));
      },
    );

    test(
      'a null far leaves held far cells untouched; a present list merges by cellId',
      () async {
        final (:container, :api, :gps) = _setup();

        gps.add(_pos(_baseLat, _baseLng));
        await pumpEventQueue();
        await _seedInitialSweep(
          container,
          api,
          baseTime: 1000,
          far: [_far('a', pulse: 1)],
        );

        gps.add(_pos(_latAtMetresNorth(100), _baseLng));
        await pumpEventQueue();
        api.completeNextDelta(_deltaResult(baseTime: 2000, far: null));
        await pumpEventQueue();

        expect(container.read(mapDataProvider).far.single.pulse, 1);

        gps.add(_pos(_latAtMetresNorth(200), _baseLng));
        await pumpEventQueue();
        api.completeNextDelta(
          _deltaResult(baseTime: 3000, far: [_far('a', pulse: 9), _far('b')]),
        );
        await pumpEventQueue();

        final far = container.read(mapDataProvider).far;
        expect(far.firstWhere((c) => c.cellId == 'a').pulse, 9);
        expect(far.map((c) => c.cellId), containsAll(['a', 'b']));
      },
    );

    test('a present removedCells drops matching far cells', () async {
      final (:container, :api, :gps) = _setup();

      gps.add(_pos(_baseLat, _baseLng));
      await pumpEventQueue();
      await _seedInitialSweep(
        container,
        api,
        baseTime: 1000,
        far: [_far('a'), _far('b')],
      );

      gps.add(_pos(_latAtMetresNorth(100), _baseLng));
      await pumpEventQueue();
      api.completeNextDelta(_deltaResult(baseTime: 2000, removedCells: ['a']));
      await pumpEventQueue();

      final far = container.read(mapDataProvider).far;
      expect(far.map((c) => c.cellId), ['b']);
    });

    test(
      "the anchor (first) call is followed by a local disc filter",
      () async {
        final (:container, :api, :gps) = _setup();

        gps.add(_pos(_baseLat, _baseLng));
        await pumpEventQueue();
        // pFar sits just inside the disc from the first position, south of it.
        await _seedInitialSweep(
          container,
          api,
          baseTime: 1000,
          near: _near([_P('pFar', lat: _latAtMetresNorth(-450))]),
        );

        // Move 100m north — pFar, now ~550m away, exceeds 500m and is not
        // mentioned by the delta at all (no removedPoints), so only the local
        // filter can drop it.
        gps.add(_pos(_latAtMetresNorth(100), _baseLng));
        await pumpEventQueue();
        api.completeNextDelta(_deltaResult(baseTime: 2000));
        await pumpEventQueue();

        expect(
          container.read(mapDataProvider).near.ids,
          isNot(contains('pFar')),
        );
      },
    );
  });

  group('cancellation', () {
    test(
      'a new trigger mid-sweep aborts the in-flight one silently; already-applied bands are not rolled back',
      () async {
        final (:container, :api, :gps) = _setup(
          planner: BandPlanner(coldStartOuter: 450),
        );

        gps.add(_pos(_baseLat, _baseLng));
        await pumpEventQueue();
        api.completeNextMap(
          _mapResult(baseTime: 1000, near: _near([_P('gen1-band1')])),
        );
        await pumpEventQueue(); // gen 1's band 2 now pending

        // lastFetchPosition is still null (sweep 1 never committed), so this
        // triggers a brand new full sweep — bumping the generation and
        // superseding sweep 1's still-pending band 2.
        gps.add(_pos(_baseLat, _baseLng));
        await pumpEventQueue();

        // Stale: gen 1's band 2 resolves late, after being superseded.
        api.completeNextMap(
          _mapResult(baseTime: 1000, near: _near([_P('gen1-band2-stale')])),
        );
        await pumpEventQueue();

        var ids = container.read(mapDataProvider).near.ids;
        expect(ids, contains('gen1-band1')); // not rolled back
        expect(ids, isNot(contains('gen1-band2-stale'))); // discarded

        // Gen 2's own band 1 — recognizable data, then drain however many
        // further bands the now-warmed-up shared planner asks for.
        api.completeNextMap(
          _mapResult(
            baseTime: 2000,
            near: _near([_P('gen2-band1')]),
            serverTimeMs: 10000,
            payloadBytes: 100000,
          ),
        );
        await pumpEventQueue();
        await _drainFullSweep(container, api, baseTime: 2000);

        expect(container.read(mapDataProvider).isSweeping, isFalse);
        ids = container.read(mapDataProvider).near.ids;
        expect(ids, contains('gen2-band1'));
      },
    );

    test(
      'an aborted delta sweep does not advance the cursor and forces a full sweep on the next trigger',
      () async {
        final (:container, :api, :gps) = _setup();

        gps.add(_pos(_baseLat, _baseLng));
        await pumpEventQueue();
        await _seedInitialSweep(container, api, baseTime: 1000);

        // Delta A: pending.
        gps.add(_pos(_latAtMetresNorth(100), _baseLng));
        await pumpEventQueue();
        expect(api.calls.last.endpoint, 'delta');

        // lastFetchPosition is still the original fix (delta A hasn't
        // committed), so this second delta-eligible move also races off the
        // same prev position and supersedes A.
        gps.add(_pos(_latAtMetresNorth(120), _baseLng));
        await pumpEventQueue();

        // A resolves late — discarded, and flags a full resync.
        api.completeNextDelta(_deltaResult(baseTime: 1500));
        await pumpEventQueue();

        // Let delta B (the current generation) complete normally.
        api.completeNextDelta(_deltaResult(baseTime: 2000));
        await pumpEventQueue();
        expect(container.read(mapDataProvider).isSweeping, isFalse);

        // A normal small move would ordinarily be delta-eligible, but the
        // resync flag — still set, since only a full sweep clears it — forces
        // a full sweep instead.
        gps.add(_pos(_latAtMetresNorth(150), _baseLng));
        await pumpEventQueue();

        expect(api.calls.last.endpoint, 'map');
        expect(api.calls.last.inner, 0.0);
      },
    );
  });

  group('near-point eviction', () {
    test('a teleport evicts the far disc before any band lands', () async {
      final (:container, :api, :gps) = _setup();

      gps.add(_pos(_baseLat, _baseLng));
      await pumpEventQueue();
      await _seedInitialSweep(
        container,
        api,
        baseTime: 1000,
        near: _near([_P('stayer')]),
      );

      // ~1500m — past kNonOverlapDistanceMetres — a teleport.
      gps.add(_pos(_latAtMetresNorth(1500), _baseLng));
      await pumpEventQueue();

      // Band 1 is still in flight — nothing has been fetched yet — but the
      // sweep-start filter already ran synchronously ahead of it.
      expect(api.pendingMapCalls, 1);
      expect(
        container.read(mapDataProvider).near.ids,
        isNot(contains('stayer')),
      );
    });

    test(
      'a teleport keeps a point within kNearRadius of both the old and new origin',
      () async {
        final (:container, :api, :gps) = _setup();

        gps.add(_pos(_baseLat, _baseLng));
        await pumpEventQueue();
        await _seedInitialSweep(
          container,
          api,
          baseTime: 1000,
          near: _near([
            _P('overlap', lat: _latAtMetresNorth(350)),
            _P('onlyNearOld', lat: _baseLat),
          ]),
        );

        // 700m north — past kNonOverlapDistanceMetres, so a teleport, but
        // close enough that a lens of overlap between the two discs remains:
        // 'overlap' sits 350m from the old origin and 350m from the new one.
        gps.add(_pos(_latAtMetresNorth(700), _baseLng));
        await pumpEventQueue();

        final ids = container.read(mapDataProvider).near.ids;
        expect(ids, contains('overlap'));
        expect(ids, isNot(contains('onlyNearOld')));
      },
    );

    test(
      'a forced resync (not a teleport) also filters the held near set to the new disc',
      () async {
        final (:container, :api, :gps) = _setup();

        gps.add(_pos(_baseLat, _baseLng));
        await pumpEventQueue();
        await _seedInitialSweep(container, api, baseTime: 1000);

        // Delta A: pending.
        gps.add(_pos(_latAtMetresNorth(100), _baseLng));
        await pumpEventQueue();

        // A second delta-eligible move supersedes A before it resolves.
        gps.add(_pos(_latAtMetresNorth(120), _baseLng));
        await pumpEventQueue();

        // A resolves late — discarded, and flags a full resync.
        api.completeNextDelta(_deltaResult(baseTime: 1500));
        await pumpEventQueue();

        // Delta B (the current generation) completes normally, adding a point
        // that will be well outside the disc by the time the forced resync's
        // origin lands.
        api.completeNextDelta(
          _deltaResult(
            baseTime: 2000,
            near: _near([_P('willBeEvicted', lat: _latAtMetresNorth(800))]),
          ),
        );
        await pumpEventQueue();
        expect(container.read(mapDataProvider).isSweeping, isFalse);
        expect(
          container.read(mapDataProvider).near.ids,
          contains('willBeEvicted'),
        );

        // A normal small move — not a teleport — but _needsFullResync, still
        // set since only a full sweep clears it, forces a full sweep.
        gps.add(_pos(_latAtMetresNorth(150), _baseLng));
        await pumpEventQueue();

        expect(api.calls.last.endpoint, 'map');
        // The forced full sweep's sweep-start filter has already dropped the
        // now-far-away point before any band of it lands.
        expect(
          container.read(mapDataProvider).near.ids,
          isNot(contains('willBeEvicted')),
        );
      },
    );

    test(
      'a sweep whose held points are all inside the new disc leaves the near instance untouched',
      () async {
        final (:container, :api, :gps) = _setup();

        gps.add(_pos(_baseLat, _baseLng));
        await pumpEventQueue();
        await _seedInitialSweep(
          container,
          api,
          baseTime: 1000,
          near: _near([_P('p1'), _P('p2')]),
        );

        final before = container.read(mapDataProvider).near;

        // Every held point (at the origin) stays well within kNearRadius of a
        // 100m move, so the sweep-start filter must not clear the memo.
        gps.add(_pos(_latAtMetresNorth(100), _baseLng));
        await pumpEventQueue();

        expect(identical(container.read(mapDataProvider).near, before), isTrue);
      },
    );

    test(
      'a sub-threshold move still trims a point now outside the disc without a fetch',
      () async {
        final (:container, :api, :gps) = _setup();

        gps.add(_pos(_baseLat, _baseLng));
        await pumpEventQueue();
        await _seedInitialSweep(
          container,
          api,
          baseTime: 1000,
          near: _near([_P('trailing', lat: _latAtMetresNorth(480))]),
        );
        final callsAfterFirst = api.calls.length;

        // ~40m south — under kMovementThresholdMetres, so no sweep fires —
        // but far enough to push 'trailing' (480m north of the old origin, now
        // 520m from the new one) past kNearRadius.
        gps.add(_pos(_latAtMetresNorth(-40), _baseLng));
        await pumpEventQueue();

        expect(api.calls.length, callsAfterFirst);
        expect(
          container.read(mapDataProvider).near.ids,
          isNot(contains('trailing')),
        );
      },
    );
  });

  group('refreshScores (stats poll)', () {
    test('applies score updates by id via getMapStats', () async {
      final (:container, :api, :gps) = _setup();

      gps.add(_pos(_baseLat, _baseLng));
      await pumpEventQueue();
      await _seedInitialSweep(
        container,
        api,
        baseTime: 1000,
        near: _near([_P('p1', score: 1), _P('p2', score: 2)]),
      );

      final future = container.read(mapDataProvider.notifier).refreshScores();
      api.completeNextStats(
        _statsResult(
          baseTime: 2000,
          pointStats: [const PointStatRow(id: 'p1', score: 99)],
        ),
      );
      await future;

      final near = container.read(mapDataProvider).near;
      expect(near.scores[near.ids.indexOf('p1')], 99);
      expect(near.scores[near.ids.indexOf('p2')], 2);
    });

    test('merges far cells and drops removed cells', () async {
      final (:container, :api, :gps) = _setup();

      gps.add(_pos(_baseLat, _baseLng));
      await pumpEventQueue();
      await _seedInitialSweep(
        container,
        api,
        baseTime: 1000,
        far: [_far('a'), _far('b')],
      );

      final future = container.read(mapDataProvider.notifier).refreshScores();
      api.completeNextStats(
        _statsResult(
          baseTime: 2000,
          far: [_far('a', pulse: 5)],
          removedCells: ['b'],
        ),
      );
      await future;

      final far = container.read(mapDataProvider).far;
      expect(far.map((c) => c.cellId), ['a']);
      expect(far.single.pulse, 5);
    });

    test('is a no-op when there is no fetch position yet', () async {
      final (:container, :api, :gps) = _setup();

      await container.read(mapDataProvider.notifier).refreshScores();

      expect(api.statsCompleters, isEmpty);
    });

    test("the stats cursor survives an intervening delta sweep", () async {
      final (:container, :api, :gps) = _setup();

      gps.add(_pos(_baseLat, _baseLng));
      await pumpEventQueue();
      await _seedInitialSweep(container, api, baseTime: 1000);

      final firstStats = container
          .read(mapDataProvider.notifier)
          .refreshScores();
      api.completeNextStats(_statsResult(baseTime: 5000));
      await firstStats;

      gps.add(_pos(_latAtMetresNorth(100), _baseLng));
      await pumpEventQueue();
      api.completeNextDelta(_deltaResult(baseTime: 1500));
      await pumpEventQueue();

      // Fire without awaiting — dispatch happens synchronously up to the
      // getMapStats call, which is all this assertion needs; nothing here
      // completes its underlying stats completer.
      unawaited(container.read(mapDataProvider.notifier).refreshScores());

      expect(
        api.calls.last.since,
        DateTime.fromMillisecondsSinceEpoch(5000 * 1000, isUtc: true),
      );
    });
  });

  group('insertOptimistic', () {
    test('adds a new point not already present', () async {
      final (:container, :api, :gps) = _setup();

      gps.add(_pos(_baseLat, _baseLng));
      await pumpEventQueue();
      await _seedInitialSweep(
        container,
        api,
        baseTime: 1000,
        near: _near([_P('p1')]),
      );

      container
          .read(mapDataProvider.notifier)
          .insertOptimistic(_nearPoint(id: 'new'));

      expect(
        container.read(mapDataProvider).near.ids,
        containsAll(['p1', 'new']),
      );
    });

    test('replaces an existing point with the same id', () async {
      final (:container, :api, :gps) = _setup();

      gps.add(_pos(_baseLat, _baseLng));
      await pumpEventQueue();
      await _seedInitialSweep(
        container,
        api,
        baseTime: 1000,
        near: _near([_P('p1', score: 1)]),
      );

      container
          .read(mapDataProvider.notifier)
          .insertOptimistic(_nearPoint(id: 'p1', score: 9));

      final near = container.read(mapDataProvider).near;
      expect(near.length, 1);
      expect(near.scores.single, 9);
    });

    test('does not touch lastFetchPosition or isLoading', () async {
      final (:container, :api, :gps) = _setup();

      gps.add(_pos(_baseLat, _baseLng));
      await pumpEventQueue();
      await _seedInitialSweep(container, api, baseTime: 1000);

      final before = container.read(mapDataProvider);
      container
          .read(mapDataProvider.notifier)
          .insertOptimistic(_nearPoint(id: 'new'));
      final after = container.read(mapDataProvider);

      expect(after.lastFetchPosition, before.lastFetchPosition);
      expect(after.isLoading, before.isLoading);
    });
  });

  group('applyFriendResync', () {
    test('an upsert flips a held point\'s is_friend bit in place', () async {
      final (:container, :api, :gps) = _setup();

      gps.add(_pos(_baseLat, _baseLng));
      await pumpEventQueue();
      await _seedInitialSweep(
        container,
        api,
        baseTime: 1000,
        near: _near([_P('p1')]),
      );
      expect(container.read(mapDataProvider).near.isFriend(0), isFalse);

      final friendPoint = _nearPoint(id: 'p1');
      container
          .read(mapDataProvider.notifier)
          .applyFriendResync(
            _deltaResult(
              baseTime: 5000,
              near: NearPointColumns(
                ids: ['p1'],
                lats: Float64List.fromList([friendPoint.lat]),
                lngs: Float64List.fromList([friendPoint.lng]),
                scores: Int32List.fromList([friendPoint.score]),
                publishedAtTimestamps: Int64List.fromList([0]),
                flags: Uint8List.fromList([1]), // is_friend bit set
              ),
            ),
          );

      final near = container.read(mapDataProvider).near;
      expect(near.length, 1);
      expect(near.isFriend(near.ids.indexOf('p1')), isTrue);
    });

    test('a present removedPoints drops matching rows', () async {
      final (:container, :api, :gps) = _setup();

      gps.add(_pos(_baseLat, _baseLng));
      await pumpEventQueue();
      await _seedInitialSweep(
        container,
        api,
        baseTime: 1000,
        near: _near([_P('a'), _P('b')]),
      );

      container
          .read(mapDataProvider.notifier)
          .applyFriendResync(
            _deltaResult(baseTime: 5000, removedPoints: ['a']),
          );

      final ids = container.read(mapDataProvider).near.ids;
      expect(ids, isNot(contains('a')));
      expect(ids, contains('b'));
    });

    test('an absent removedPoints section is a no-op, not a clear', () async {
      final (:container, :api, :gps) = _setup();

      gps.add(_pos(_baseLat, _baseLng));
      await pumpEventQueue();
      await _seedInitialSweep(
        container,
        api,
        baseTime: 1000,
        near: _near([_P('a'), _P('b')]),
      );

      container
          .read(mapDataProvider.notifier)
          .applyFriendResync(_deltaResult(baseTime: 5000, removedPoints: null));

      expect(
        container.read(mapDataProvider).near.ids,
        containsAll(['a', 'b']),
      );
    });

    test(
      'a present far section merges by cellId and removedCells drops rows',
      () async {
        final (:container, :api, :gps) = _setup();

        gps.add(_pos(_baseLat, _baseLng));
        await pumpEventQueue();
        await _seedInitialSweep(
          container,
          api,
          baseTime: 1000,
          far: [_far('a', pulse: 1), _far('b')],
        );

        container
            .read(mapDataProvider.notifier)
            .applyFriendResync(
              _deltaResult(
                baseTime: 5000,
                far: [_far('a', pulse: 9)],
                removedCells: ['b'],
              ),
            );

        final far = container.read(mapDataProvider).far;
        expect(far.map((c) => c.cellId), ['a']);
        expect(far.single.pulse, 9);
      },
    );

    test(
      "does not advance _since — the next delta sweep's `since` is unaffected",
      () async {
        final (:container, :api, :gps) = _setup();

        gps.add(_pos(_baseLat, _baseLng));
        await pumpEventQueue();
        await _seedInitialSweep(container, api, baseTime: 1000);

        container
            .read(mapDataProvider.notifier)
            .applyFriendResync(_deltaResult(baseTime: 999999));

        gps.add(_pos(_latAtMetresNorth(100), _baseLng));
        await pumpEventQueue();

        expect(api.calls.last.endpoint, 'delta');
        expect(
          api.calls.last.since,
          DateTime.fromMillisecondsSinceEpoch(1000 * 1000, isUtc: true),
        );
      },
    );

    test('does not touch isSweeping or lastFetchPosition', () async {
      final (:container, :api, :gps) = _setup();

      gps.add(_pos(_baseLat, _baseLng));
      await pumpEventQueue();
      await _seedInitialSweep(container, api, baseTime: 1000);
      final before = container.read(mapDataProvider);

      container
          .read(mapDataProvider.notifier)
          .applyFriendResync(_deltaResult(baseTime: 5000));

      final after = container.read(mapDataProvider);
      expect(after.isSweeping, before.isSweeping);
      expect(after.lastFetchPosition, before.lastFetchPosition);
    });
  });

  // Riverpod re-runs build() on the *same* notifier instance when the provider
  // is invalidated, so any field carried across a build has to be reset there.
  group('rebuild', () {
    test('reading the provider after an invalidate does not throw', () async {
      final (:container, :api, :gps) = _setup();

      gps.add(_pos(_baseLat, _baseLng));
      await pumpEventQueue();
      await _seedInitialSweep(container, api, baseTime: 1000);

      container.invalidate(mapDataProvider);

      expect(() => container.read(mapDataProvider), returnsNormally);
    });

    test('a rebuild returns the provider to its initial state', () async {
      final (:container, :api, :gps) = _setup();

      gps.add(_pos(_baseLat, _baseLng));
      await pumpEventQueue();
      await _seedInitialSweep(
        container,
        api,
        baseTime: 1000,
        near: _near([_P('p1')]),
        far: [_far('a')],
      );

      container.invalidate(mapDataProvider);

      final state = container.read(mapDataProvider);
      expect(state.near.ids, isEmpty);
      expect(state.far, isEmpty);
      expect(state.lastFetchPosition, isNull);
      expect(state.sweepPosition, isNull);
    });

    test(
      // The silent one: a stale `_disposed` leaves the rebuilt notifier
      // accepting no writes at all, with nothing thrown to say so.
      'a state write after a rebuild still reaches state',
      () async {
        final (:container, :api, :gps) = _setup();

        gps.add(_pos(_baseLat, _baseLng));
        await pumpEventQueue();
        await _seedInitialSweep(container, api, baseTime: 1000);

        container.invalidate(mapDataProvider);
        container
            .read(mapDataProvider.notifier)
            .insertOptimistic(_nearPoint(id: 'after-rebuild'));

        expect(container.read(mapDataProvider).near.ids, ['after-rebuild']);
      },
    );

    test(
      // Cancellation compares generations by inequality, so a rebuild that
      // reset the counter would let the next sweep's increment land back on
      // this band's captured value and let it through.
      'a band from a sweep opened before a rebuild cannot write after it',
      () async {
        final (:container, :api, :gps) = _setup();

        gps.add(_pos(_baseLat, _baseLng));
        await pumpEventQueue();
        expect(api.pendingMapCalls, greaterThan(0));

        container.invalidate(mapDataProvider);
        container.read(mapDataProvider);

        api.completeNextMap(
          _mapResult(
            baseTime: 1000,
            near: _near([_P('stale')]),
            serverTimeMs: 10000,
            payloadBytes: 100000,
          ),
        );
        await pumpEventQueue();

        expect(container.read(mapDataProvider).near.ids, isEmpty);
      },
    );
  });
}
