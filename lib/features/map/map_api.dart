/// Adapter over the binary `/map`, `/map/delta`, and `/map/stats` endpoints.
/// The decoders in `lib/core/codec/` stay H3-free; this is the one place
/// that resolves a [FarCellRow]'s `cellId` to a centroid and boundary,
/// turning it into a domain [FarCell] the UI can render directly.
library;

import 'dart:typed_data';
import 'dart:developer' as dev;

import 'package:dio/dio.dart';

import 'package:geo_social/core/codec/map_payload_decoder.dart';
import 'package:geo_social/core/codec/wire_types.dart';
import 'package:geo_social/core/models/far_cell.dart';
import 'package:geo_social/core/models/near_point_columns.dart';
import 'package:geo_social/core/network/client.dart';
import 'package:geo_social/core/utils/h3_utils.dart' as h3_utils;

/// Domain shape of a decoded `GET /map` (v4, full load) response.
/// [near] is passed through unchanged; `far` stays null when the wire
/// response omitted `FAR_CELLS` (an expansion call, `inner > 0`) — see
/// [MapPayload.far]. [payloadBytes] and [serverTimeMs] are measurements of
/// this call itself (response size and the `server-timing` header), fed to
/// `BandPlanner` to size the next band — see [MapApi].
class MapResult {
  const MapResult({
    required this.header,
    required this.near,
    this.far,
    required this.payloadBytes,
    this.serverTimeMs,
  });
  final MapWireHeader header;
  final NearPointColumns near;
  final List<FarCell>? far;
  final int payloadBytes;
  final double? serverTimeMs;
}

/// Domain shape of a decoded `GET /map/delta` (v5, banded sweep) response.
/// Section presence tracks which call of the sweep produced it, not whether
/// anything changed — see [MapDeltaPayload]. [payloadBytes]/[serverTimeMs]
/// are this call's own measurements — see [MapResult].
class MapDeltaResult {
  const MapDeltaResult({
    required this.header,
    required this.near,
    this.removedPoints,
    this.far,
    this.removedCells,
    required this.payloadBytes,
    this.serverTimeMs,
  });
  final MapWireHeader header;
  final NearPointColumns near;
  final List<String>? removedPoints;
  final List<FarCell>? far;
  final List<String>? removedCells;
  final int payloadBytes;
  final double? serverTimeMs;
}

/// Domain shape of a decoded `GET /map/stats` (v6, value-only poll)
/// response. Unlike [MapDeltaResult], every field here is reconciled on
/// every call, so null means "nothing changed" — see [MapStatsPayload].
/// [payloadBytes]/[serverTimeMs] are this call's own measurements — see
/// [MapResult].
class MapStatsResult {
  const MapStatsResult({
    required this.baseTime,
    this.pointStats,
    this.far,
    this.removedCells,
    required this.payloadBytes,
    this.serverTimeMs,
  });
  final int baseTime;
  final List<PointStatRow>? pointStats;
  final List<FarCell>? far;
  final List<String>? removedCells;
  final int payloadBytes;
  final double? serverTimeMs;
}

abstract class MapApi {
  Future<MapResult> getMap({
    required double lat,
    required double lng,
    double? inner,
    double? outer,
    CancelToken? cancelToken,
  });

  Future<MapDeltaResult> getMapDelta({
    required double lat,
    required double lng,
    required double prevLat,
    required double prevLng,
    required DateTime since,
    double? inner,
    double? outer,
    CancelToken? cancelToken,
  });

  Future<MapStatsResult> getMapStats({
    required double lat,
    required double lng,
    required DateTime since,
  });

  /// Out-of-band patch for a friendship change on `userId` — same v5 wire
  /// shape as `/map/delta` but outside the banded sweep. The response's
  /// `base_time` is informational only and must never feed a sweep cursor.
  Future<MapDeltaResult> getFriendResync({
    required String userId,
    required double lat,
    required double lng,
  });
}

/// Live implementation over the shared [dio] client. `cellCenter` and
/// `cellBoundary` are injectable because they're the H3-native calls in
/// this layer — the real H3 lookup needs the native lib loaded, which
/// `flutter_test` can't do, so tests supply fakes.
class HttpMapApi implements MapApi {
  const HttpMapApi({
    this.cellCenter = h3_utils.cellCenter,
    this.cellBoundary = h3_utils.cellBoundary,
  });

  final ({double lat, double lng}) Function(String cellId) cellCenter;
  final Float64List Function(String cellId) cellBoundary;

  @override
  Future<MapResult> getMap({
    required double lat,
    required double lng,
    double? inner,
    double? outer,
    CancelToken? cancelToken,
  }) async {
    final response = await dio.get<dynamic>(
      '/map',
      queryParameters: {
        'lat': lat,
        'lng': lng,
        if (inner != null) 'inner': inner,
        if (outer != null) 'outer': outer,
      },
      options: Options(responseType: ResponseType.bytes),
      cancelToken: cancelToken,
    );
    final bytes = _asBytes(response.data);
    final payload = decodeMap(bytes);
    return MapResult(
      header: payload.header,
      near: payload.near,
      far: _resolveFar(payload.far),
      payloadBytes: bytes.length,
      serverTimeMs: _parseServerTiming(response.headers),
    );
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
  }) async {
    final response = await dio.get<dynamic>(
      '/map/delta',
      queryParameters: {
        'lat': lat,
        'lng': lng,
        'prev_lat': prevLat,
        'prev_lng': prevLng,
        'since': since.toUtc().toIso8601String(),
        if (inner != null) 'inner': inner,
        if (outer != null) 'outer': outer,
      },
      options: Options(responseType: ResponseType.bytes),
      cancelToken: cancelToken,
    );
    final bytes = _asBytes(response.data);
    final payload = decodeMapDelta(bytes);
    return MapDeltaResult(
      header: payload.header,
      near: payload.near,
      removedPoints: payload.removedPoints,
      far: _resolveFar(payload.far),
      removedCells: payload.removedCells,
      payloadBytes: bytes.length,
      serverTimeMs: _parseServerTiming(response.headers),
    );
  }

  @override
  Future<MapStatsResult> getMapStats({
    required double lat,
    required double lng,
    required DateTime since,
  }) async {
    final response = await dio.get<dynamic>(
      '/map/stats',
      queryParameters: {
        'lat': lat,
        'lng': lng,
        'since': since.toUtc().toIso8601String(),
      },
      options: Options(responseType: ResponseType.bytes),
    );
    final bytes = _asBytes(response.data);
    final payload = decodeMapStats(bytes);
    return MapStatsResult(
      baseTime: payload.baseTime,
      pointStats: payload.pointStats,
      far: _resolveFar(payload.far),
      removedCells: payload.removedCells,
      payloadBytes: bytes.length,
      serverTimeMs: _parseServerTiming(response.headers),
    );
  }

  @override
  Future<MapDeltaResult> getFriendResync({
    required String userId,
    required double lat,
    required double lng,
  }) async {
    final response = await dio.get<dynamic>(
      '/map/friend',
      queryParameters: {'user_id': userId, 'lat': lat, 'lng': lng},
      options: Options(responseType: ResponseType.bytes),
    );
    final bytes = _asBytes(response.data);
    final payload = decodeMapDelta(bytes);
    return MapDeltaResult(
      header: payload.header,
      near: payload.near,
      removedPoints: payload.removedPoints,
      far: _resolveFar(payload.far),
      removedCells: payload.removedCells,
      payloadBytes: bytes.length,
      serverTimeMs: _parseServerTiming(response.headers),
    );
  }

  List<FarCell>? _resolveFar(List<FarCellRow>? rows) {
    if (rows == null) return null;
    return [for (final row in rows) _toFarCell(row)];
  }

  FarCell _toFarCell(FarCellRow row) {
    final id = row.cellId.toRadixString(16);
    final center = cellCenter(id);
    return FarCell(
      cellId: id,
      pulse: row.pulse,
      patina: row.patina,
      friendIds: row.friendIds,
      lat: center.lat,
      lng: center.lng,
      boundary: cellBoundary(id),
    );
  }
}

// dio's bytes ResponseType normally yields a Uint8List, but coerces a plain
// List<int> defensively in case an interceptor or a different adapter hands
// back something else.
Uint8List _asBytes(dynamic data) {
  if (data is Uint8List) return data;
  if (data is List<int>) return Uint8List.fromList(data);
  throw StateError('expected binary map response, got ${data.runtimeType}');
}

final _serverTimingDur = RegExp(r'dur=([\d.]+)');

// Reads the `Server-Timing: total;dur=<ms>` header the backend sends on
// every map response. Null when the header is missing (e.g. a test fixture
// adapter that doesn't set it), so callers feeding BandPlanner fall back to
// its own smoothed prediction.
final _serverTimingMetric = RegExp(r'(\w+);dur=([\d.]+)');
double? _parseServerTiming(Headers headers) {
  final values = headers['server-timing'];
  if (values == null || values.isEmpty) return null;

  final metrics = <String, double>{};
  for (final m in _serverTimingMetric.allMatches(values.join(','))) {
    final v = double.tryParse(m.group(2)!);
    if (v != null) metrics[m.group(1)!] = v;
  }
  dev.log('''
  server-timing: $metrics
  ''', name: 'server-timing');

  return metrics['total'];
}
