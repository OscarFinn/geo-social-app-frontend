/// Declarative composition of one compositor bitmap: far cells + classified
/// tile geometry + palette → the paint-ready [PatinaScene]. No `Canvas`
/// here — this is pure data, walked by a renderer downstream.
library;

import 'dart:typed_data';

import 'package:geo_social/core/engines/patina_render/mercator_grid.dart';
import 'package:geo_social/core/engines/patina_render/patina_palette.dart';
import 'package:geo_social/core/engines/patina_render/tile_features.dart';
import 'package:geo_social/core/models/far_cell.dart';

/// One claimed cell's resolved paint: its boundary projected into the
/// scene's bitmap px ([cellPathPx], flat `[x0, y0, x1, y1, ...]` pairs,
/// H3 vertex order, not closed — same convention as [FarCell.boundary]),
/// its per-stratum [paint], and its per-class road stroke widths in bitmap
/// px (only for classes actually present in the scene's features).
class PatinaCellPaint {
  const PatinaCellPaint({
    required this.cellId,
    required this.cellPathPx,
    required this.paint,
    required this.roadWidthsBitmapPx,
  });

  final String cellId;
  final Float64List cellPathPx;
  final CellPaint paint;
  final Map<String, double> roadWidthsBitmapPx;
}

/// One compositor bitmap's full composition: every claimed cell that
/// overlaps the box, plus the classified geometry shared across all of
/// them (there's one basemap, not one per cell).
class PatinaScene {
  const PatinaScene({required this.cells, required this.features});

  final List<PatinaCellPaint> cells;
  final ClassifiedTileFeatures features;
}

/// Builds the scene for one compositor bitmap. [cells] outside [box]
/// entirely are dropped (a cheap bounding-box reject, not a precise clip —
/// [PatinaCellPaint.cellPathPx] still carries the full boundary for
/// whoever clips against it). Road widths bake from [settledZoom] (the
/// settled camera zoom, not the MVT fetch zoom) at each cell's own
/// latitude.
PatinaScene buildPatinaScene({
  required List<FarCell> cells,
  required ClassifiedTileFeatures features,
  required MercatorBox box,
  required PatinaPalette palette,
  required double settledZoom,
  RoadWidthTable roadWidths = const RoadWidthTable(),
}) {
  final roadClasses = features.roadLinesByClass.keys.toList();
  final builtCells = <PatinaCellPaint>[];
  for (final cell in cells) {
    final built = _buildCellPaint(
      cell: cell,
      box: box,
      palette: palette,
      settledZoom: settledZoom,
      roadWidths: roadWidths,
      roadClasses: roadClasses,
    );
    if (built != null) builtCells.add(built);
  }
  return PatinaScene(cells: builtCells, features: features);
}

PatinaCellPaint? _buildCellPaint({
  required FarCell cell,
  required MercatorBox box,
  required PatinaPalette palette,
  required double settledZoom,
  required RoadWidthTable roadWidths,
  required List<String> roadClasses,
}) {
  final vertexCount = cell.boundary.length ~/ 2;
  final mxs = Float64List(vertexCount);
  final mys = Float64List(vertexCount);
  var minMx = double.infinity;
  var maxMx = -double.infinity;
  var minMy = double.infinity;
  var maxMy = -double.infinity;

  for (var i = 0; i < vertexCount; i++) {
    final lat = cell.boundary[i * 2];
    final lng = cell.boundary[i * 2 + 1];
    final mx = mercatorXFraction(lng);
    final my = mercatorYFraction(lat);
    mxs[i] = mx;
    mys[i] = my;
    if (mx < minMx) minMx = mx;
    if (mx > maxMx) maxMx = mx;
    if (my < minMy) minMy = my;
    if (my > maxMy) maxMy = my;
  }

  final overlapsBox =
      maxMx >= box.mxMin &&
      minMx <= box.mxMax &&
      maxMy >= box.myMin &&
      minMy <= box.myMax;
  if (!overlapsBox) return null;

  final pathPx = Float64List(vertexCount * 2);
  for (var i = 0; i < vertexCount; i++) {
    pathPx[i * 2] = box.pxX(mxs[i]);
    pathPx[i * 2 + 1] = box.pxY(mys[i]);
  }

  final widths = <String, double>{
    for (final roadClass in roadClasses)
      roadClass: roadWidths.bakedWidthBitmapPx(
        roadClass: roadClass,
        zoom: settledZoom,
        latDeg: cell.lat,
        quadWidthMetres: box.groundWidthMetres,
        bitmapSizePx: box.bitmapSizePx,
      ),
  };

  return PatinaCellPaint(
    cellId: cell.cellId,
    cellPathPx: pathPx,
    paint: palette.resolveCellPaint(cell.patina),
    roadWidthsBitmapPx: widths,
  );
}
