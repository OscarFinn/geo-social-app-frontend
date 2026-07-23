/// The thin `Canvas` walker: turns a [PatinaScene] into a `ui.Picture`.
/// Every cell independently redraws its own bucketed subset of the shared
/// basemap geometry ([PatinaCellPaint.features], assigned during compose —
/// see `patina_scene.dart`) clipped to its own boundary, in vertical world
/// order — ground → water → roads → buildings — so a later cell's building
/// can occlude an earlier cell's road exactly as the real basemap would
/// layer them.
library;

import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:geo_social/core/engines/patina_render/patina_scene.dart';

/// Stroke width for waterway (river) lines — not part of [RoadWidthTable]
/// since waterways aren't zoom-scaled the way roads are; a flat default,
/// constructor-settable per call.
const double kDefaultRiverStrokeWidthPx = 3.0;

/// Paints [scene] into a picture sized for a [bitmapSizePx] square bitmap.
/// Every bucket paints in its own resolved [PatinaCellPaint.classColors]
/// entry, keyed by that bucket's own classified feature class — a class
/// missing from the map (no original colour supplied for it) simply isn't
/// painted, same as an empty bucket. Grass/wood/cemetery ground polygons
/// ([ClassifiedTileFeatures.groundPolygonsByClass]) paint over the
/// [PatinaCellPaint.groundColor] fill in their own class colour, so a park
/// keeps its footprint instead of flattening into the surrounding fill;
/// water polygons and waterway (river) lines likewise resolve independently
/// (`water` vs `river`), so a river need not share a lake's colour.
ui.Picture paintPatinaScene(
  PatinaScene scene, {
  required double bitmapSizePx,
  double riverStrokeWidthPx = kDefaultRiverStrokeWidthPx,
}) {
  final recorder = ui.PictureRecorder();
  final canvas = ui.Canvas(
    recorder,
    ui.Rect.fromLTWH(0, 0, bitmapSizePx, bitmapSizePx),
  );

  for (final cell in scene.cells) {
    canvas.save();
    canvas.clipPath(_pathFromFlat(cell.cellPathPx, close: true));

    canvas.drawColor(cell.groundColor, ui.BlendMode.srcOver);

    for (final entry in cell.features.groundPolygonsByClass.entries) {
      final color = cell.classColors[entry.key];
      if (color == null || entry.value.isEmpty) continue;
      _fillPolygons(canvas, entry.value, color);
    }

    final waterColor = cell.classColors['water'];
    if (waterColor != null) {
      _fillPolygons(canvas, cell.features.waterPolygons, waterColor);
    }
    final riverColor = cell.classColors['river'];
    if (riverColor != null) {
      _strokeLines(
        canvas,
        cell.features.waterwayLines,
        riverColor,
        riverStrokeWidthPx,
      );
    }

    for (final entry in cell.features.roadSurfacePolygonsByClass.entries) {
      final color = cell.classColors[entry.key];
      if (color == null || entry.value.isEmpty) continue;
      _fillPolygons(canvas, entry.value, color);
    }
    for (final entry in cell.features.roadLinesByClass.entries) {
      final widthPx = cell.roadWidthsBitmapPx[entry.key];
      final color = cell.classColors[entry.key];
      if (widthPx == null || widthPx <= 0 || color == null) continue;
      _strokeLines(canvas, entry.value, color, widthPx);
    }

    final buildingColor = cell.classColors['building'];
    if (cell.features.buildingRings.isNotEmpty && buildingColor != null) {
      _fillPolygons(canvas, cell.features.buildingRings, buildingColor);
    }

    canvas.restore();
  }

  return recorder.endRecording();
}

void _fillPolygons(ui.Canvas canvas, List<Float64List> rings, ui.Color color) {
  if (rings.isEmpty) return;
  final paint = ui.Paint()
    ..color = color
    ..style = ui.PaintingStyle.fill;
  for (final ring in rings) {
    canvas.drawPath(_pathFromFlat(ring, close: true), paint);
  }
}

void _strokeLines(
  ui.Canvas canvas,
  List<Float64List> lines,
  ui.Color color,
  double widthPx,
) {
  if (lines.isEmpty) return;
  final paint = ui.Paint()
    ..color = color
    ..style = ui.PaintingStyle.stroke
    ..strokeWidth = widthPx
    ..strokeCap = ui.StrokeCap.round
    ..strokeJoin = ui.StrokeJoin.round;
  for (final line in lines) {
    canvas.drawPath(_pathFromFlat(line, close: false), paint);
  }
}

/// Builds a path from a flat `[x0, y0, x1, y1, ...]` point list — the
/// convention every geometry bucket in this engine shares.
ui.Path _pathFromFlat(Float64List flat, {required bool close}) {
  final path = ui.Path();
  if (flat.length < 2) return path;
  path.moveTo(flat[0], flat[1]);
  for (var i = 2; i < flat.length; i += 2) {
    path.lineTo(flat[i], flat[i + 1]);
  }
  if (close) path.close();
  return path;
}
