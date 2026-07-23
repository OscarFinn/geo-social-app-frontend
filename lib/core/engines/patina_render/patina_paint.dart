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

import 'package:geo_social/core/engines/patina_render/patina_palette.dart';
import 'package:geo_social/core/engines/patina_render/patina_scene.dart';

/// Stroke width for waterway (river) lines — not part of [RoadWidthTable]
/// since waterways aren't zoom-scaled the way roads are; a flat default,
/// constructor-settable per call.
const double kDefaultRiverStrokeWidthPx = 3.0;

/// Paints [scene] into a picture sized for a [bitmapSizePx] square bitmap.
/// Grass/wood/cemetery ground polygons ([ClassifiedTileFeatures.groundPolygonsByClass])
/// paint over the ground fill in [CellPaint.groundClassColors] — one of
/// [PatinaPalette.groundClassOffsets]'s per-class variants of that cell's
/// own ground colour, so a park keeps its footprint instead of flattening
/// into the surrounding fill.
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

    canvas.drawColor(cell.paint.ground, ui.BlendMode.srcOver);

    for (final entry in cell.features.groundPolygonsByClass.entries) {
      final color = cell.paint.groundClassColors[entry.key];
      if (color == null || entry.value.isEmpty) continue;
      _fillPolygons(canvas, entry.value, color);
    }

    _fillPolygons(canvas, cell.features.waterPolygons, cell.paint.water);
    _strokeLines(
      canvas,
      cell.features.waterwayLines,
      cell.paint.water,
      riverStrokeWidthPx,
    );

    for (final entry in cell.features.roadSurfacePolygonsByClass.entries) {
      if (entry.value.isEmpty) continue;
      _fillPolygons(
        canvas,
        entry.value,
        _resolveStrataColor(cell.paint.road, scene.baseColors, entry.key),
      );
    }
    for (final entry in cell.features.roadLinesByClass.entries) {
      final widthPx = cell.roadWidthsBitmapPx[entry.key];
      if (widthPx == null || widthPx <= 0) continue;
      _strokeLines(
        canvas,
        entry.value,
        _resolveStrataColor(cell.paint.road, scene.baseColors, entry.key),
        widthPx,
      );
    }

    if (cell.features.buildingRings.isNotEmpty) {
      _fillPolygons(
        canvas,
        cell.features.buildingRings,
        _resolveStrataColor(cell.paint.building, scene.baseColors, 'building'),
      );
    }

    canvas.restore();
  }

  return recorder.endRecording();
}

/// A stratum's paintable colour: [StrataPaint]'s own ramped colour when
/// resolved, otherwise [baseColors]'s original colour for [featureClass] —
/// the lookup [OriginalPaint]'s own doc describes.
ui.Color _resolveStrataColor(
  StrataPaint paint,
  Map<String, ui.Color> baseColors,
  String featureClass,
) => switch (paint) {
  RampedPaint(:final color) => color,
  OriginalPaint() => baseColors[featureClass]!,
};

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
