/// Feasibility-spike vector-tile repaint overlay: fetches the basemap's own
/// MapTiler MVTs, decodes building/road geometry, and recomposes it
/// re-coloured into a bitmap registered via `addImageSource` +
/// `addRasterLayer` (see docs/patina-spike-plan.md, steps 3-5). Builds on
/// [PatinaSpike]'s proven anchoring; same public shape (enable/disable/
/// onCameraIdle/enabled) but no ground-truth dot layer — registration here
/// is judged against the native rendering itself, at the repaint hexagon's
/// boundary. Throwaway: no tests, remove before the production patina pass
/// lands.
library;

import 'dart:io';
import 'dart:math';
import 'dart:ui' as ui;

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_dotenv/flutter_dotenv.dart';
import 'package:maplibre_gl/maplibre_gl.dart';
import 'package:vector_tile/vector_tile.dart';

import 'package:geo_social/core/engines/map_render/map_sources.dart';

const _kImageSourceId = 'patina-spike-rep-source';
const _kRasterLayerId = 'patina-spike-rep-layer';

const _kBitmapSizePx = 2048.0;
const _kViewportAssumptionPx = 1200.0;
const _kQuadViewportFactor = 1.5;

/// Fixed MVT fetch zoom — MapTiler's planet tileset, not the camera's zoom.
const _kTileZoom = 14;

const _kHexRadiusMetres = 500.0;

/// Web Mercator ground resolution constant: metres per pixel at the equator,
/// zoom 0, on a 256px tile.
const _kMetresPerPixelEquatorZoom0 = 156543.03392;
const _kEarthRadiusMetres = 6378137.0;

const _kGroundFill = ui.Color(0xFF7FBFAE);
const _kBuildingColor = ui.Color(0xFF2E6E60);
const _kRoadColor = ui.Color(0xFFC98A8A);

/// Per-class logical-px stroke widths at zoom 16, the reference the plan
/// pins the road table to; baked into bitmap px per-quad in
/// [_bakedRoadWidthPx]. `path_pedestrian` shares `path`'s width, mirroring
/// how `secondary`/`tertiary`/`minor` share one width band.
const _kRoadWidthLogicalPxAtZ16 = <String, double>{
  'motorway': 8,
  'trunk': 8,
  'primary': 7,
  'secondary': 5,
  'tertiary': 5,
  'minor': 5,
  'service': 3,
  'path': 2,
  'path_pedestrian': 2,
};

/// An axis-aligned lat/lng rectangle around a camera centre, sized to
/// [_kQuadViewportFactor] times the assumed viewport — identical computation
/// to `PatinaSpike`'s calibration quad, plus the quad's real-world metre
/// width, which the road-width bake needs.
class _RepaintQuad {
  const _RepaintQuad({
    required this.minLat,
    required this.maxLat,
    required this.minLng,
    required this.maxLng,
    required this.widthMetres,
  });

  final double minLat;
  final double maxLat;
  final double minLng;
  final double maxLng;
  final double widthMetres;

  /// Corner order fixed by the plugin's [LatLngQuad]: topLeft, topRight,
  /// bottomRight, bottomLeft (clockwise from the north-west corner).
  LatLngQuad toLatLngQuad() => LatLngQuad(
    topLeft: LatLng(maxLat, minLng),
    topRight: LatLng(maxLat, maxLng),
    bottomRight: LatLng(minLat, maxLng),
    bottomLeft: LatLng(minLat, minLng),
  );
}

/// Vector-tile repaint spike for the tile-fetch → decode → recolour →
/// `addImageSource`/`updateImageSource` chain. [enable] renders the current
/// camera's quad; a single hardcoded hexagon at the quad centre is clipped,
/// ground-tinted, and repainted with the basemap's own building/road
/// geometry so the boundary can be judged against the native layers still
/// drawn outside it.
class PatinaRepaintSpike {
  PatinaRepaintSpike(this._controller);

  final MapLibreMapController _controller;
  final Dio _dio = Dio();

  /// Raw MVT bytes keyed by `'z/x/y'`, so repeated settles over the same
  /// tiles don't refetch.
  final Map<String, Uint8List> _tileCache = {};

  bool _enabled = false;

  bool get enabled => _enabled;

  /// Adds the repaint raster layer around the current camera centre. No-op
  /// if already enabled or the camera position isn't available yet.
  Future<void> enable() async {
    if (_enabled) return;
    final quad = _quadForCurrentCamera();
    if (quad == null) return;
    await _composeAndUpload(quad, isInitial: true);
    _enabled = true;
  }

  /// Removes the layer and source [enable] added. No-op if not enabled.
  Future<void> disable() async {
    if (!_enabled) return;
    await _controller.removeLayer(_kRasterLayerId);
    await _controller.removeSource(_kImageSourceId);
    _enabled = false;
  }

  /// Recomputes the quad and bitmap for the settled camera and updates the
  /// image source in place. No-op if disabled.
  Future<void> onCameraIdle() async {
    if (!_enabled) return;
    final quad = _quadForCurrentCamera();
    if (quad == null) return;
    await _composeAndUpload(quad, isInitial: false);
  }

  Future<void> _composeAndUpload(
    _RepaintQuad quad, {
    required bool isInitial,
  }) async {
    final apiKey = dotenv.env['MAPTILER_API_KEY']!;
    final box = _MercatorBox.forQuad(quad);

    final xMin = _tileXAt(quad.minLng);
    final xMax = _tileXAt(quad.maxLng);
    final yMin = _tileYAt(quad.maxLat);
    final yMax = _tileYAt(quad.minLat);
    final tiles = [
      for (var x = xMin; x <= xMax; x++)
        for (var y = yMin; y <= yMax; y++)
          (x: x, y: y, key: '$_kTileZoom/$x/$y'),
    ];

    final fetchWatch = Stopwatch();
    for (final t in tiles) {
      if (_tileCache.containsKey(t.key)) continue;
      fetchWatch.start();
      _tileCache[t.key] = await _fetchTileBytes(t.x, t.y, apiKey);
      fetchWatch.stop();
    }

    final decodeWatch = Stopwatch()..start();
    final tileGeoms = [
      for (final t in tiles)
        _extractTileGeometry(_tileCache[t.key]!, t.x, t.y, box),
    ];
    decodeWatch.stop();

    final composeWatch = Stopwatch()..start();
    final picture = _composeBitmap(quad, tileGeoms, box);
    composeWatch.stop();

    final encodeWatch = Stopwatch()..start();
    final bytes = await _encodePng(picture);
    encodeWatch.stop();

    final uploadWatch = Stopwatch()..start();
    if (isInitial) {
      await _controller.addImageSource(
        _kImageSourceId,
        bytes,
        quad.toLatLngQuad(),
      );
      await _controller.addRasterLayer(
        _kImageSourceId,
        _kRasterLayerId,
        const RasterLayerProperties(),
        belowLayerId: kFarLayer,
      );
    } else {
      await _controller.updateImageSource(
        _kImageSourceId,
        bytes,
        quad.toLatLngQuad(),
      );
    }
    uploadWatch.stop();

    debugPrint(
      '[PATINA-SPIKE-REP] tiles=${tiles.length} '
      'fetch=${fetchWatch.elapsedMilliseconds}ms '
      'decode=${decodeWatch.elapsedMilliseconds}ms '
      'compose=${composeWatch.elapsedMilliseconds}ms '
      'encode=${encodeWatch.elapsedMilliseconds}ms '
      'upload=${uploadWatch.elapsedMilliseconds}ms',
    );
  }

  Future<Uint8List> _fetchTileBytes(int x, int y, String apiKey) async {
    final url =
        'https://api.maptiler.com/tiles/v3/$_kTileZoom/$x/$y.pbf?key=$apiKey';
    final response = await _dio.get<List<int>>(
      url,
      options: Options(responseType: ResponseType.bytes),
    );
    final raw = Uint8List.fromList(response.data!);
    // MapTiler serves MVTs gzip-compressed; the bytes responseType bypasses
    // Dio's own content-decoding, so sniff the gzip magic bytes rather than
    // trust a header an intermediate proxy could have stripped.
    if (raw.length >= 2 && raw[0] == 0x1f && raw[1] == 0x8b) {
      return Uint8List.fromList(GZipCodec().decode(raw));
    }
    return raw;
  }

  _RepaintQuad? _quadForCurrentCamera() {
    final pos = _controller.cameraPosition;
    if (pos == null) return null;
    final lat = pos.target.latitude;
    final lng = pos.target.longitude;

    final metresPerPixel =
        _kMetresPerPixelEquatorZoom0 * cos(lat * pi / 180) / pow(2, pos.zoom);
    final halfSpanMetres =
        _kQuadViewportFactor * _kViewportAssumptionPx / 2 * metresPerPixel;

    final dLatDeg = halfSpanMetres / _kEarthRadiusMetres * 180 / pi;
    final dLngDeg =
        halfSpanMetres / (_kEarthRadiusMetres * cos(lat * pi / 180)) * 180 / pi;

    return _RepaintQuad(
      minLat: lat - dLatDeg,
      maxLat: lat + dLatDeg,
      minLng: lng - dLngDeg,
      maxLng: lng + dLngDeg,
      widthMetres: halfSpanMetres * 2,
    );
  }

  ui.Picture _composeBitmap(
    _RepaintQuad quad,
    List<_TileGeometry> tileGeoms,
    _MercatorBox box,
  ) {
    final recorder = ui.PictureRecorder();
    final canvas = ui.Canvas(
      recorder,
      const ui.Rect.fromLTWH(0, 0, _kBitmapSizePx, _kBitmapSizePx),
    );

    final centreLat = (quad.minLat + quad.maxLat) / 2;
    final centreLng = (quad.minLng + quad.maxLng) / 2;

    canvas.save();
    canvas.clipPath(_hexagonPath(centreLat, centreLng, box));
    canvas.drawColor(_kGroundFill, ui.BlendMode.srcOver);

    final buildingPaint = ui.Paint()
      ..color = _kBuildingColor
      ..style = ui.PaintingStyle.fill;
    for (final tg in tileGeoms) {
      for (final ring in tg.buildingRings) {
        canvas.drawPath(ui.Path()..addPolygon(ring, true), buildingPaint);
      }
    }

    final roadPaintByClass = <String, ui.Paint>{};
    for (final tg in tileGeoms) {
      for (final entry in tg.roadsByClass.entries) {
        final paint = roadPaintByClass.putIfAbsent(
          entry.key,
          () => ui.Paint()
            ..color = _kRoadColor
            ..style = ui.PaintingStyle.stroke
            ..strokeCap = ui.StrokeCap.round
            ..strokeJoin = ui.StrokeJoin.round
            ..strokeWidth = _bakedRoadWidthPx(
              entry.key,
              centreLat,
              quad.widthMetres,
            ),
        );
        for (final line in entry.value) {
          if (line.length < 2) continue;
          final path = ui.Path()..moveTo(line.first.dx, line.first.dy);
          for (final point in line.skip(1)) {
            path.lineTo(point.dx, point.dy);
          }
          canvas.drawPath(path, paint);
        }
      }
    }

    canvas.restore();
    return recorder.endRecording();
  }

  Future<Uint8List> _encodePng(ui.Picture picture) async {
    final image = await picture.toImage(
      _kBitmapSizePx.toInt(),
      _kBitmapSizePx.toInt(),
    );
    try {
      final byteData = await image.toByteData(format: ui.ImageByteFormat.png);
      if (byteData == null) {
        throw StateError('PatinaRepaintSpike: PNG encode returned null.');
      }
      return byteData.buffer.asUint8List(
        byteData.offsetInBytes,
        byteData.lengthInBytes,
      );
    } finally {
      image.dispose();
    }
  }
}

/// Building outer rings and road polylines (bucketed by `class`) decoded
/// from one MVT and reprojected into bitmap-px space.
class _TileGeometry {
  const _TileGeometry({
    required this.buildingRings,
    required this.roadsByClass,
  });

  final List<List<ui.Offset>> buildingRings;
  final Map<String, List<List<ui.Offset>>> roadsByClass;
}

_TileGeometry _extractTileGeometry(
  Uint8List bytes,
  int tileX,
  int tileY,
  _MercatorBox box,
) {
  final vt = VectorTile.fromBytes(bytes: bytes);
  final buildingRings = <List<ui.Offset>>[];
  final roadsByClass = <String, List<List<ui.Offset>>>{};

  for (final layer in vt.layers) {
    if (layer.name == 'building') {
      for (final feature in layer.features) {
        if (feature.type != VectorTileGeomType.POLYGON) continue;
        final geometry = feature.decodeGeometry();
        for (final ring in _outerRingsOf(geometry, feature.geometryType)) {
          buildingRings.add(
            _ringToBitmapPoints(ring, tileX, tileY, layer.extent, box),
          );
        }
      }
    } else if (layer.name == 'transportation') {
      for (final feature in layer.features) {
        if (feature.type != VectorTileGeomType.LINESTRING) continue;
        final roadClass = feature.decodeProperties()['class']?.stringValue;
        if (roadClass == null ||
            !_kRoadWidthLogicalPxAtZ16.containsKey(roadClass)) {
          continue;
        }
        final geometry = feature.decodeGeometry();
        final bucket = roadsByClass.putIfAbsent(roadClass, () => []);
        for (final line in _linesOf(geometry, feature.geometryType)) {
          bucket.add(
            _ringToBitmapPoints(line, tileX, tileY, layer.extent, box),
          );
        }
      }
    }
  }

  return _TileGeometry(
    buildingRings: buildingRings,
    roadsByClass: roadsByClass,
  );
}

// Outer ring only — the vector_tile package returns holes as subsequent
// rings per polygon, but a hole-aware even-odd fill is unneeded to prove
// registration/recolour for this spike.
List<List<List<double>>> _outerRingsOf(Geometry? geometry, GeometryType? type) {
  switch (type) {
    case GeometryType.Polygon:
      final rings = (geometry as GeometryPolygon).coordinates;
      return rings.isEmpty ? const [] : [rings.first];
    case GeometryType.MultiPolygon:
      final polygons = (geometry as GeometryMultiPolygon).coordinates ?? [];
      return [
        for (final rings in polygons)
          if (rings.isNotEmpty) rings.first,
      ];
    default:
      return const [];
  }
}

List<List<List<double>>> _linesOf(Geometry? geometry, GeometryType? type) {
  switch (type) {
    case GeometryType.LineString:
      return [(geometry as GeometryLineString).coordinates];
    case GeometryType.MultiLineString:
      return (geometry as GeometryMultiLineString).coordinates;
    default:
      return const [];
  }
}

List<ui.Offset> _ringToBitmapPoints(
  List<List<double>> ring,
  int tileX,
  int tileY,
  int extent,
  _MercatorBox box,
) => [
  for (final point in ring)
    ui.Offset(
      box.pxX(_tileMx(tileX, extent, point[0])),
      box.pxY(_tileMy(tileY, extent, point[1])),
    ),
];

/// Normalised global Web Mercator fraction in `[0, 1]` for a longitude —
/// linear, no projection needed on this axis.
double _mxOf(double lngDeg) => (lngDeg + 180) / 360;

/// Normalised global Web Mercator fraction in `[0, 1]` for a latitude —
/// the standard log-tan projection, monotonic increasing southward so it
/// composes directly with image-space (y-down) pixel rows.
double _myOf(double latDeg) {
  final latRad = latDeg * pi / 180;
  return (1 - log(tan(latRad) + 1 / cos(latRad)) / pi) / 2;
}

// MVT coordinates are tile-local 0..extent; tileX/tileY at z14 place that
// tile in the global mercator-fraction grid, so a tile-local point maps into
// the same [0,1] space _mxOf/_myOf produce for the quad corners — from
// there, both go through one shared linear normalisation (_MercatorBox).
double _tileMx(int tileX, int extent, double px) =>
    (tileX + px / extent) / pow(2, _kTileZoom);
double _tileMy(int tileY, int extent, double py) =>
    (tileY + py / extent) / pow(2, _kTileZoom);

int _tileXAt(double lngDeg) => (_mxOf(lngDeg) * pow(2, _kTileZoom)).floor();
int _tileYAt(double latDeg) => (_myOf(latDeg) * pow(2, _kTileZoom)).floor();

/// Maps mercator-fraction coordinates linearly onto the `2048`px bitmap for
/// one quad. Both the quad's own lat/lng corners and MVT tile-local
/// coordinates go through this same normalisation once converted to
/// mercator fraction, which is what keeps the repainted geometry aligned
/// with the quad the image source is anchored to.
class _MercatorBox {
  const _MercatorBox(this.mxMin, this.mxMax, this.myMin, this.myMax);

  factory _MercatorBox.forQuad(_RepaintQuad quad) => _MercatorBox(
    _mxOf(quad.minLng),
    _mxOf(quad.maxLng),
    _myOf(quad.maxLat),
    _myOf(quad.minLat),
  );

  final double mxMin;
  final double mxMax;
  final double myMin;
  final double myMax;

  double pxX(double mx) => (mx - mxMin) / (mxMax - mxMin) * _kBitmapSizePx;
  double pxY(double my) => (my - myMin) / (myMax - myMin) * _kBitmapSizePx;
}

ui.Path _hexagonPath(double centreLat, double centreLng, _MercatorBox box) {
  final path = ui.Path();
  for (var i = 0; i < 6; i++) {
    final bearingRad = i * pi / 3;
    final northMetres = _kHexRadiusMetres * cos(bearingRad);
    final eastMetres = _kHexRadiusMetres * sin(bearingRad);
    final dLatDeg = northMetres / _kEarthRadiusMetres * 180 / pi;
    final dLngDeg =
        eastMetres /
        (_kEarthRadiusMetres * cos(centreLat * pi / 180)) *
        180 /
        pi;

    final x = box.pxX(_mxOf(centreLng + dLngDeg));
    final y = box.pxY(_myOf(centreLat + dLatDeg));
    if (i == 0) {
      path.moveTo(x, y);
    } else {
      path.lineTo(x, y);
    }
  }
  path.close();
  return path;
}

double _bakedRoadWidthPx(
  String roadClass,
  double latDeg,
  double quadWidthMetres,
) {
  final logicalPx = _kRoadWidthLogicalPxAtZ16[roadClass]!;
  final metresPerLogicalPx =
      _kMetresPerPixelEquatorZoom0 * cos(latDeg * pi / 180) / pow(2, 16);
  return logicalPx * metresPerLogicalPx * (_kBitmapSizePx / quadWidthMetres);
}
