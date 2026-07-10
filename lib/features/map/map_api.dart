/// Adapter over the binary `/map`, `/map/delta`, and `/map/stats` endpoints.
/// The decoders in `lib/core/codec/` stay H3-free; this is the one place
/// that resolves a [FarCellRow]'s `cellId` to a centroid, turning it into a
/// domain [FarCell] the UI can render directly.
library;

import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:maplibre_gl/maplibre_gl.dart';

import 'package:geo_social/core/codec/map_payload_decoder.dart';
import 'package:geo_social/core/codec/wire_types.dart';
import 'package:geo_social/core/models/far_cell.dart';
import 'package:geo_social/core/network/client.dart';
import 'package:geo_social/core/utils/h3_utils.dart' as h3_utils;

/// Domain shape of a decoded `GET /map` (v4, full load) response.
/// [near] is passed through unchanged; `far` stays null when the wire
/// response omitted `FAR_CELLS` (an expansion call, `inner > 0`) — see
/// [MapPayload.far].
class MapResult {
  const MapResult({required this.header, required this.near, this.far});
  final MapWireHeader header;
  final NearPointColumns near;
  final List<FarCell>? far;
}

/// Domain shape of a decoded `GET /map/delta` (v5, banded sweep) response.
/// Section presence tracks which call of the sweep produced it, not whether
/// anything changed — see [MapDeltaPayload].
class MapDeltaResult {
  const MapDeltaResult({
    required this.header,
    required this.near,
    this.removedPoints,
    this.far,
    this.removedCells,
  });
  final MapWireHeader header;
  final NearPointColumns near;
  final List<String>? removedPoints;
  final List<FarCell>? far;
  final List<String>? removedCells;
}

/// Domain shape of a decoded `GET /map/stats` (v6, value-only poll)
/// response. Unlike [MapDeltaResult], every field here is reconciled on
/// every call, so null means "nothing changed" — see [MapStatsPayload].
class MapStatsResult {
  const MapStatsResult({
    required this.baseTime,
    this.pointStats,
    this.far,
    this.removedCells,
  });
  final int baseTime;
  final List<PointStatRow>? pointStats;
  final List<FarCell>? far;
  final List<String>? removedCells;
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
}

/// Live implementation over the shared [dio] client. `cellCenter` is
/// injectable because it's the one H3-native call in this layer — the real
/// H3 lookup needs the native lib loaded, which `flutter_test` can't do, so
/// tests supply a fake.
class HttpMapApi implements MapApi {
  const HttpMapApi({this.cellCenter = h3_utils.cellCenter});

  final LatLng Function(String cellId) cellCenter;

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
    final payload = decodeMap(_asBytes(response.data));
    return MapResult(
      header: payload.header,
      near: payload.near,
      far: _resolveFar(payload.far),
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
    final payload = decodeMapDelta(_asBytes(response.data));
    return MapDeltaResult(
      header: payload.header,
      near: payload.near,
      removedPoints: payload.removedPoints,
      far: _resolveFar(payload.far),
      removedCells: payload.removedCells,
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
    final payload = decodeMapStats(_asBytes(response.data));
    return MapStatsResult(
      baseTime: payload.baseTime,
      pointStats: payload.pointStats,
      far: _resolveFar(payload.far),
      removedCells: payload.removedCells,
    );
  }

  List<FarCell>? _resolveFar(List<FarCellRow>? rows) {
    if (rows == null) return null;
    return [
      for (final row in rows) _toFarCell(row),
    ];
  }

  FarCell _toFarCell(FarCellRow row) {
    final id = row.cellId.toRadixString(16);
    final center = cellCenter(id);
    return FarCell(
      cellId: id,
      pulse: row.pulse,
      patina: row.patina,
      friendIds: row.friendIds,
      lat: center.latitude,
      lng: center.longitude,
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
