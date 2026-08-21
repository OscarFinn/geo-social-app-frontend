import 'dart:math' as math;
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_dotenv/flutter_dotenv.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:geo_social/core/codec/wire_types.dart';
import 'package:geo_social/core/models/far_cell.dart';
import 'package:geo_social/core/network/client.dart';
import 'package:geo_social/features/map/map_api.dart';

import '../../support/codec_fixtures.dart';

/// Returns the vendored fixture's bytes for whatever request the adapter
/// receives, and records the request so a test can assert on the exact
/// query-param names sent.
class _FixtureAdapter implements HttpClientAdapter {
  _FixtureAdapter(this.bytes, {this.serverTiming});
  final Uint8List bytes;
  final String? serverTiming;
  RequestOptions? lastRequest;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    lastRequest = options;
    return ResponseBody.fromBytes(
      bytes,
      200,
      headers: {
        Headers.contentTypeHeader: ['application/octet-stream'],
        if (serverTiming != null) 'server-timing': [serverTiming!],
      },
    );
  }

  @override
  void close({bool force = false}) {}
}

/// A deterministic stand-in for `cellCenter` (real H3 native lookups don't
/// run under `flutter_test`, see report) — derives a distinct lat/lng from
/// the cell id hex so tests can assert HttpMapApi wired the right id through
/// without loading the H3 native library.
({double lat, double lng}) _fakeCellCenter(String cellId) {
  final n = int.parse(cellId, radix: 16);
  return (lat: (n % 180).toDouble(), lng: (n % 90).toDouble());
}

/// Same rationale as [_fakeCellCenter]: a deterministic stand-in for
/// `cellBoundary`, six vertices radiating from the fake centroid.
Float64List _fakeCellBoundary(String cellId) {
  final center = _fakeCellCenter(cellId);
  final flat = Float64List(12);
  for (var i = 0; i < 6; i++) {
    final angle = i * (2 * math.pi / 6);
    flat[i * 2] = center.lat + 0.001 * math.cos(angle);
    flat[i * 2 + 1] = center.lng + 0.001 * math.sin(angle);
  }
  return flat;
}

void expectFarCellsMatchFixture(
  List<FarCell>? actual,
  List<FarCellRow>? expected,
) {
  if (expected == null) {
    expect(actual, isNull, reason: 'far cells');
    return;
  }
  expect(actual, isNotNull, reason: 'far cells');
  expect(actual!.length, expected.length, reason: 'far cell count');
  for (var i = 0; i < expected.length; i++) {
    final a = actual[i];
    final e = expected[i];
    final expectedId = e.cellId.toRadixString(16);
    final expectedCenter = _fakeCellCenter(expectedId);
    expect(a.cellId, expectedId, reason: 'far[$i].cellId');
    expect(a.pulse, e.pulse, reason: 'far[$i].pulse');
    expect(a.patina, e.patina, reason: 'far[$i].patina');
    expect(a.friendIds, e.friendIds, reason: 'far[$i].friendIds');
    expect(a.lat, expectedCenter.lat, reason: 'far[$i].lat');
    expect(a.lng, expectedCenter.lng, reason: 'far[$i].lng');
    expect(
      a.boundary,
      _fakeCellBoundary(expectedId),
      reason: 'far[$i].boundary',
    );
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() => dotenv.load(fileName: '.env'));

  final api = HttpMapApi(
    cellCenter: _fakeCellCenter,
    cellBoundary: _fakeCellBoundary,
  );

  group('HttpMapApi.getMap decodes /map (v4) golden fixtures', () {
    for (final name in listCodecFixtureNames().where(
      (n) => n.startsWith('map_v4_'),
    )) {
      test(name, () async {
        final fixture = loadCodecFixture(name);
        final adapter = _FixtureAdapter(fixture.bytes);
        dio.httpClientAdapter = adapter;

        final result = await api.getMap(
          lat: 51.5,
          lng: -0.1,
          inner: 10,
          outer: 500,
        );

        expect(adapter.lastRequest!.path, '/map');
        expect(adapter.lastRequest!.queryParameters, {
          'lat': 51.5,
          'lng': -0.1,
          'inner': 10,
          'outer': 500,
        });

        expect(result.header.version, fixture.version);
        expect(result.header.baseLat, fixture.header.baseLat);
        expect(result.header.baseLng, fixture.header.baseLng);
        expect(result.header.baseTime, fixture.header.baseTime);
        expect(result.header.latScale, fixture.header.latScale);
        expect(result.header.lngScale, fixture.header.lngScale);

        final nearRows = List<NearPointRow>.generate(
          result.near.ids.length,
          (i) => NearPointRow.fromColumns(result.near, i),
        );
        expectNearPointsEqual(nearRows, fixture.nearPoints!);

        expectFarCellsMatchFixture(result.far, fixture.farCells);
      });
    }
  });

  group('HttpMapApi.getMapDelta decodes /map/delta (v5) golden fixtures', () {
    for (final name in listCodecFixtureNames().where(
      (n) => n.startsWith('delta_v5_'),
    )) {
      test(name, () async {
        final fixture = loadCodecFixture(name);
        final adapter = _FixtureAdapter(fixture.bytes);
        dio.httpClientAdapter = adapter;

        final since = DateTime.utc(2026, 1, 1, 12);
        final result = await api.getMapDelta(
          lat: 51.5,
          lng: -0.1,
          prevLat: 51.4,
          prevLng: -0.2,
          since: since,
        );

        expect(adapter.lastRequest!.path, '/map/delta');
        expect(adapter.lastRequest!.queryParameters, {
          'lat': 51.5,
          'lng': -0.1,
          'prev_lat': 51.4,
          'prev_lng': -0.2,
          'since': since.toUtc().toIso8601String(),
        });

        expect(result.header.version, fixture.version);
        expect(result.header.baseTime, fixture.header.baseTime);

        final nearRows = List<NearPointRow>.generate(
          result.near.ids.length,
          (i) => NearPointRow.fromColumns(result.near, i),
        );
        expectNearPointsEqual(nearRows, fixture.nearPoints!);

        expectFarCellsMatchFixture(result.far, fixture.farCells);
        expect(result.removedPoints, fixture.removedPoints);
        expect(result.removedCells, fixture.removedCells);
      });
    }
  });

  group('HttpMapApi.getMapStats decodes /map/stats (v6) golden fixtures', () {
    for (final name in listCodecFixtureNames().where(
      (n) => n.startsWith('stats_v6_'),
    )) {
      test(name, () async {
        final fixture = loadCodecFixture(name);
        final adapter = _FixtureAdapter(fixture.bytes);
        dio.httpClientAdapter = adapter;

        final since = DateTime.utc(2026, 1, 1, 12);
        final result = await api.getMapStats(
          lat: 51.5,
          lng: -0.1,
          since: since,
        );

        expect(adapter.lastRequest!.path, '/map/stats');
        expect(adapter.lastRequest!.queryParameters, {
          'lat': 51.5,
          'lng': -0.1,
          'since': since.toUtc().toIso8601String(),
        });

        expect(result.baseTime, fixture.baseTime);
        expectPointStatsEqual(result.pointStats, fixture.pointStats);
        expectFarCellsMatchFixture(result.far, fixture.farCells);
        expect(result.removedCells, fixture.removedCells);
      });
    }
  });

  group('HttpMapApi.getFriendResync', () {
    test(
      'requests /map/friend with user_id/lat/lng and decodes the v5 payload',
      () async {
        final fixture = loadCodecFixture('delta_v5_anchor');
        final adapter = _FixtureAdapter(fixture.bytes);
        dio.httpClientAdapter = adapter;

        final result = await api.getFriendResync(
          userId: 'user-1',
          lat: 51.5,
          lng: -0.1,
        );

        expect(adapter.lastRequest!.path, '/map/friend');
        expect(adapter.lastRequest!.queryParameters, {
          'user_id': 'user-1',
          'lat': 51.5,
          'lng': -0.1,
        });
        expect(adapter.lastRequest!.responseType, ResponseType.bytes);

        expect(result.header.version, fixture.version);
        expect(result.header.baseTime, fixture.header.baseTime);

        final nearRows = List<NearPointRow>.generate(
          result.near.ids.length,
          (i) => NearPointRow.fromColumns(result.near, i),
        );
        expectNearPointsEqual(nearRows, fixture.nearPoints!);
        expect(result.removedPoints, fixture.removedPoints);
        expect(result.removedCells, fixture.removedCells);
      },
    );

    test(
      'reports payload size and parses the server-timing header',
      () async {
        final fixture = loadCodecFixture('delta_v5_anchor');
        final adapter = _FixtureAdapter(
          fixture.bytes,
          serverTiming: 'total;dur=42.0',
        );
        dio.httpClientAdapter = adapter;

        final result = await api.getFriendResync(
          userId: 'user-1',
          lat: 51.5,
          lng: -0.1,
        );

        expect(result.payloadBytes, fixture.bytes.length);
        expect(result.serverTimeMs, 42.0);
      },
    );
  });

  test('getMap omits inner/outer query params when not supplied', () async {
    final fixture = loadCodecFixture('map_v4_empty');
    final adapter = _FixtureAdapter(fixture.bytes);
    dio.httpClientAdapter = adapter;

    await api.getMap(lat: 51.5, lng: -0.1);

    expect(adapter.lastRequest!.queryParameters, {'lat': 51.5, 'lng': -0.1});
  });

  test('getMap requests bytes and forwards a CancelToken', () async {
    final fixture = loadCodecFixture('map_v4_empty');
    final adapter = _FixtureAdapter(fixture.bytes);
    dio.httpClientAdapter = adapter;
    final cancelToken = CancelToken();

    await api.getMap(lat: 51.5, lng: -0.1, cancelToken: cancelToken);

    expect(adapter.lastRequest!.responseType, ResponseType.bytes);
    expect(adapter.lastRequest!.cancelToken, cancelToken);
  });

  test(
    'getMap reports payload size and parses the server-timing header',
    () async {
      final fixture = loadCodecFixture('map_v4_empty');
      final adapter = _FixtureAdapter(
        fixture.bytes,
        serverTiming: 'total;dur=293.0',
      );
      dio.httpClientAdapter = adapter;

      final result = await api.getMap(lat: 51.5, lng: -0.1);

      expect(result.payloadBytes, fixture.bytes.length);
      expect(result.serverTimeMs, 293.0);
    },
  );

  test('getMap leaves serverTimeMs null when the header is absent', () async {
    final fixture = loadCodecFixture('map_v4_empty');
    final adapter = _FixtureAdapter(fixture.bytes);
    dio.httpClientAdapter = adapter;

    final result = await api.getMap(lat: 51.5, lng: -0.1);

    expect(result.serverTimeMs, isNull);
  });
}
