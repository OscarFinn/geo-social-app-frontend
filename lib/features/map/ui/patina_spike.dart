/// Feasibility-spike calibration overlay proving `addImageSource` +
/// `addRasterLayer` + `updateImageSource` can place a client-rendered bitmap
/// correctly geo-anchored on the map (see docs/patina-spike-plan.md, steps
/// 1-2). Throwaway: no tests, remove before the production patina pass lands.
library;

import 'dart:math';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:maplibre_gl/maplibre_gl.dart';

import 'package:geo_social/core/engines/map_render/map_sources.dart';

const _kImageSourceId = 'patina-spike-cal-source';
const _kRasterLayerId = 'patina-spike-cal-layer';
const _kDotSourceId = 'patina-spike-dot-source';
const _kDotLayerId = 'patina-spike-dot-layer';

const _kBitmapSizePx = 2048.0;
const _kViewportAssumptionPx = 1200.0;
const _kQuadViewportFactor = 1.5;
const _kGridStepDeg = 0.002;
const _kBorderWidthPx = 4.0;
const _kGridLineWidthPx = 2.0;
const _kCrosshairArmPx = 32.0;
const _kCrosshairWidthPx = 3.0;

/// Web Mercator ground resolution constant: metres per pixel at the equator,
/// zoom 0, on a 256px tile.
const _kMetresPerPixelEquatorZoom0 = 156543.03392;
const _kEarthRadiusMetres = 6378137.0;

const _kRedBorder = ui.Color(0xFFFF0000);
const _kDarkTeal = ui.Color(0xFF004D40);

/// An axis-aligned lat/lng rectangle around a camera centre, sized to
/// [_kQuadViewportFactor] times the assumed viewport.
class _CalibrationQuad {
  const _CalibrationQuad({
    required this.minLat,
    required this.maxLat,
    required this.minLng,
    required this.maxLng,
  });

  final double minLat;
  final double maxLat;
  final double minLng;
  final double maxLng;

  /// Corner order fixed by the plugin's [LatLngQuad]: topLeft, topRight,
  /// bottomRight, bottomLeft (clockwise from the north-west corner) —
  /// confirmed against maplibre_gl_platform_interface's `location.dart`.
  LatLngQuad toLatLngQuad() => LatLngQuad(
    topLeft: LatLng(maxLat, minLng),
    topRight: LatLng(maxLat, maxLng),
    bottomRight: LatLng(minLat, maxLng),
    bottomLeft: LatLng(minLat, minLng),
  );
}

/// Calibration spike for `addImageSource` + `addRasterLayer` anchoring.
/// [enable] renders a synthetic bitmap (red border, crosshair, gridlines)
/// geo-locked over the camera's viewport and adds engine-drawn ground-truth
/// dots at the same coordinates; if the bitmap's gridline crossings sit
/// under the dots through pan/rotate/pitch/zoom, image-source anchoring and
/// the mercator interpolation it depends on are both proven correct.
class PatinaSpike {
  PatinaSpike(this._controller);

  final MapLibreMapController _controller;
  bool _enabled = false;

  bool get enabled => _enabled;

  /// Adds the calibration raster layer and ground-truth dot layer around the
  /// current camera centre. No-op if already enabled or the camera position
  /// isn't available yet.
  Future<void> enable() async {
    if (_enabled) return;
    final quad = _quadForCurrentCamera();
    if (quad == null) return;
    await _composeAndUpload(quad, isInitial: true);
    _enabled = true;
  }

  /// Removes the layers and sources [enable] added. No-op if not enabled.
  Future<void> disable() async {
    if (!_enabled) return;
    await _controller.removeLayer(_kDotLayerId);
    await _controller.removeSource(_kDotSourceId);
    await _controller.removeLayer(_kRasterLayerId);
    await _controller.removeSource(_kImageSourceId);
    _enabled = false;
  }

  /// Recomputes the quad and bitmap for the settled camera and updates both
  /// the image source and the ground-truth dots in place. No-op if disabled.
  Future<void> onCameraIdle() async {
    if (!_enabled) return;
    final quad = _quadForCurrentCamera();
    if (quad == null) return;
    await _composeAndUpload(quad, isInitial: false);
  }

  Future<void> _composeAndUpload(
    _CalibrationQuad quad, {
    required bool isInitial,
  }) async {
    final composeWatch = Stopwatch()..start();
    final picture = _composeBitmap(quad);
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
      await _controller.addGeoJsonSource(_kDotSourceId, _dotsGeoJson(quad));
      await _controller.addCircleLayer(
        _kDotSourceId,
        _kDotLayerId,
        const CircleLayerProperties(
          circleRadius: 4,
          circleColor: '#00FF00',
          circleStrokeWidth: 1.5,
          circleStrokeColor: '#003300',
        ),
        enableInteraction: false,
      );
    } else {
      await _controller.updateImageSource(
        _kImageSourceId,
        bytes,
        quad.toLatLngQuad(),
      );
      await _controller.setGeoJsonSource(_kDotSourceId, _dotsGeoJson(quad));
    }
    uploadWatch.stop();

    debugPrint(
      '[PATINA-SPIKE] compose=${composeWatch.elapsedMilliseconds}ms '
      'encode=${encodeWatch.elapsedMilliseconds}ms '
      'upload=${uploadWatch.elapsedMilliseconds}ms',
    );
  }

  _CalibrationQuad? _quadForCurrentCamera() {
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

    return _CalibrationQuad(
      minLat: lat - dLatDeg,
      maxLat: lat + dLatDeg,
      minLng: lng - dLngDeg,
      maxLng: lng + dLngDeg,
    );
  }

  Map<String, dynamic> _dotsGeoJson(_CalibrationQuad quad) {
    final features = <Map<String, dynamic>>[
      for (final latG in _stepsWithin(quad.minLat, quad.maxLat, _kGridStepDeg))
        for (final lngG in _stepsWithin(
          quad.minLng,
          quad.maxLng,
          _kGridStepDeg,
        ))
          {
            'type': 'Feature',
            'geometry': {
              'type': 'Point',
              'coordinates': [lngG, latG],
            },
            'properties': <String, dynamic>{},
          },
    ];
    return {'type': 'FeatureCollection', 'features': features};
  }

  ui.Picture _composeBitmap(_CalibrationQuad quad) {
    final recorder = ui.PictureRecorder();
    final canvas = ui.Canvas(
      recorder,
      const ui.Rect.fromLTWH(0, 0, _kBitmapSizePx, _kBitmapSizePx),
    );

    // The plugin stretches the bitmap across the quad's corners linearly in
    // Web Mercator space (the map's native projection), not linearly in
    // latitude — so a pixel row for a given latitude must go through the
    // mercator y transform below, or gridlines away from the quad's edges
    // land off their true geographic position.
    final yMax = _mercatorY(quad.maxLat);
    final yMin = _mercatorY(quad.minLat);
    final yRange = yMax - yMin;

    double pixelY(double latDeg) =>
        (yMax - _mercatorY(latDeg)) / yRange * _kBitmapSizePx;
    double pixelX(double lngDeg) =>
        (lngDeg - quad.minLng) / (quad.maxLng - quad.minLng) * _kBitmapSizePx;

    final borderPaint = ui.Paint()..color = _kRedBorder;
    canvas.drawRect(
      const ui.Rect.fromLTWH(0, 0, _kBitmapSizePx, _kBorderWidthPx),
      borderPaint,
    );
    canvas.drawRect(
      const ui.Rect.fromLTWH(
        0,
        _kBitmapSizePx - _kBorderWidthPx,
        _kBitmapSizePx,
        _kBorderWidthPx,
      ),
      borderPaint,
    );
    canvas.drawRect(
      const ui.Rect.fromLTWH(0, 0, _kBorderWidthPx, _kBitmapSizePx),
      borderPaint,
    );
    canvas.drawRect(
      const ui.Rect.fromLTWH(
        _kBitmapSizePx - _kBorderWidthPx,
        0,
        _kBorderWidthPx,
        _kBitmapSizePx,
      ),
      borderPaint,
    );

    final gridPaint = ui.Paint()
      ..color = _kDarkTeal
      ..strokeWidth = _kGridLineWidthPx;
    for (final latG in _stepsWithin(quad.minLat, quad.maxLat, _kGridStepDeg)) {
      final y = pixelY(latG);
      canvas.drawLine(ui.Offset(0, y), ui.Offset(_kBitmapSizePx, y), gridPaint);
    }
    for (final lngG in _stepsWithin(quad.minLng, quad.maxLng, _kGridStepDeg)) {
      final x = pixelX(lngG);
      canvas.drawLine(ui.Offset(x, 0), ui.Offset(x, _kBitmapSizePx), gridPaint);
    }

    final centreLat = (quad.minLat + quad.maxLat) / 2;
    final centreLng = (quad.minLng + quad.maxLng) / 2;
    final cx = pixelX(centreLng);
    final cy = pixelY(centreLat);
    final crosshairPaint = ui.Paint()
      ..color = _kRedBorder
      ..strokeWidth = _kCrosshairWidthPx;
    canvas.drawLine(
      ui.Offset(cx - _kCrosshairArmPx, cy),
      ui.Offset(cx + _kCrosshairArmPx, cy),
      crosshairPaint,
    );
    canvas.drawLine(
      ui.Offset(cx, cy - _kCrosshairArmPx),
      ui.Offset(cx, cy + _kCrosshairArmPx),
      crosshairPaint,
    );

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
        throw StateError('PatinaSpike: PNG encode returned null.');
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

/// Natural-log Web Mercator y (unscaled): monotonic in latitude, used only
/// for interpolation ratios between the quad's north/south edges.
double _mercatorY(double latDeg) {
  final latRad = latDeg * pi / 180;
  return log(tan(pi / 4 + latRad / 2));
}

List<double> _stepsWithin(double minDeg, double maxDeg, double stepDeg) {
  final start = (minDeg / stepDeg).ceil();
  final end = (maxDeg / stepDeg).floor();
  return [for (var i = start; i <= end; i++) i * stepDeg];
}
