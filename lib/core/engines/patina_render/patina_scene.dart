/// Declarative composition of one compositor bitmap: far cells + classified
/// tile geometry + palette → the paint-ready [PatinaScene]. No `Canvas`
/// here — this is pure data, walked by a renderer downstream.
library;

import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:geo_social/core/engines/patina_render/mercator_grid.dart';
import 'package:geo_social/core/engines/patina_render/patina_transform.dart';
import 'package:geo_social/core/engines/patina_render/tile_features.dart';
import 'package:geo_social/core/models/far_cell.dart';

/// One claimed cell's resolved paint: its boundary projected into the
/// scene's bitmap px ([cellPathPx], flat `[x0, y0, x1, y1, ...]` pairs,
/// H3 vertex order, not closed — same convention as [FarCell.boundary]),
/// every classified feature class's own transformed [classColors] (see
/// [PatinaTransform.resolveCellPaint]) plus the transformed `background`
/// class as [groundColor], its per-class road stroke widths in bitmap px
/// (only for classes actually present in the scene's features), and
/// [features] — this cell's own bucketed subset of [PatinaScene.features].
class PatinaCellPaint {
  const PatinaCellPaint({
    required this.cellId,
    required this.cellPathPx,
    required this.groundColor,
    required this.classColors,
    required this.roadWidthsBitmapPx,
    required this.features,
  });

  final String cellId;
  final Float64List cellPathPx;

  /// The transformed `background` class colour — the flat fill this cell's
  /// clip paints first, before any class polygon layers on top of it.
  final ui.Color groundColor;

  /// Every classified feature class's own colour, resolved through
  /// [PatinaTransform.resolveCellPaint] at this cell's own patina level.
  final Map<String, ui.Color> classColors;

  final Map<String, double> roadWidthsBitmapPx;

  /// Every feature (across every bucket) whose own bounding box intersects
  /// this cell's ([cellPathPx]'s) bounding box — a bbox test only, so a
  /// feature spanning two cells correctly lands in both cells' buckets;
  /// `Canvas.clipPath` against [cellPathPx] still handles the exact edge.
  /// Buckets hold the same [Float64List] instances as [PatinaScene.features]
  /// (no geometry copying), so the walker can iterate a cell's own bucket
  /// instead of replaying every feature under every cell's clip.
  final ClassifiedTileFeatures features;
}

/// One compositor bitmap's full composition: every claimed cell that
/// overlaps the box, plus the classified geometry shared across all of
/// them (there's one basemap, not one per cell). Every cell already carries
/// its own fully-resolved [PatinaCellPaint.classColors], so — unlike the
/// v1 gate/ramp model — no palette needs to travel alongside the scene for
/// a walker to resolve colour from.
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
/// latitude. [originals]/[referenceHueDeg] feed [transform]'s own
/// [PatinaTransform.resolveCellPaint] once per cell, at that cell's own
/// patina level.
PatinaScene buildPatinaScene({
  required List<FarCell> cells,
  required ClassifiedTileFeatures features,
  required MercatorBox box,
  required PatinaTransform transform,
  required Map<String, ui.Color> originals,
  required double referenceHueDeg,
  required double settledZoom,
  RoadWidthTable roadWidths = const RoadWidthTable(),
}) {
  final roadClasses = features.roadLinesByClass.keys.toList();
  final featureIndex = _FeatureBboxIndex(features);
  final builtCells = <PatinaCellPaint>[];
  for (final cell in cells) {
    final built = _buildCellPaint(
      cell: cell,
      box: box,
      transform: transform,
      originals: originals,
      referenceHueDeg: referenceHueDeg,
      settledZoom: settledZoom,
      roadWidths: roadWidths,
      roadClasses: roadClasses,
      featureIndex: featureIndex,
    );
    if (built != null) builtCells.add(built);
  }
  return PatinaScene(cells: builtCells, features: features);
}

PatinaCellPaint? _buildCellPaint({
  required FarCell cell,
  required MercatorBox box,
  required PatinaTransform transform,
  required Map<String, ui.Color> originals,
  required double referenceHueDeg,
  required double settledZoom,
  required RoadWidthTable roadWidths,
  required List<String> roadClasses,
  required _FeatureBboxIndex featureIndex,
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

  final classColors = transform.resolveCellPaint(
    cell.patina,
    originals: originals,
    referenceHueDeg: referenceHueDeg,
  );

  return PatinaCellPaint(
    cellId: cell.cellId,
    cellPathPx: pathPx,
    groundColor: classColors['background']!,
    classColors: classColors,
    roadWidthsBitmapPx: widths,
    features: featureIndex.bucketFor(_bboxOfFlat(pathPx)),
  );
}

/// A flat geometry's own axis-aligned bounding box in bitmap px.
typedef _Bbox = ({double minX, double maxX, double minY, double maxY});

_Bbox _bboxOfFlat(Float64List flat) {
  var minX = double.infinity;
  var maxX = -double.infinity;
  var minY = double.infinity;
  var maxY = -double.infinity;
  for (var i = 0; i < flat.length; i += 2) {
    final x = flat[i];
    final y = flat[i + 1];
    if (x < minX) minX = x;
    if (x > maxX) maxX = x;
    if (y < minY) minY = y;
    if (y > maxY) maxY = y;
  }
  return (minX: minX, maxX: maxX, minY: minY, maxY: maxY);
}

bool _bboxesOverlap(_Bbox a, _Bbox b) =>
    a.minX <= b.maxX &&
    a.maxX >= b.minX &&
    a.minY <= b.maxY &&
    a.maxY >= b.minY;

List<Float64List> _bucketList(
  List<Float64List> features,
  List<_Bbox> bboxes,
  _Bbox cellBbox,
) => [
  for (var i = 0; i < features.length; i++)
    if (_bboxesOverlap(bboxes[i], cellBbox)) features[i],
];

Map<String, List<Float64List>> _bucketByClass(
  Map<String, List<Float64List>> features,
  Map<String, List<_Bbox>> bboxesByClass,
  _Bbox cellBbox,
) {
  final out = <String, List<Float64List>>{};
  for (final entry in features.entries) {
    final bucketed = _bucketList(
      entry.value,
      bboxesByClass[entry.key]!,
      cellBbox,
    );
    if (bucketed.isNotEmpty) out[entry.key] = bucketed;
  }
  return out;
}

/// Precomputes every feature's own bounding box once per compose pass, so
/// assigning features to cells is an O(cells x features) bbox compare
/// rather than an O(cells x features) geometry replay under a `Canvas`
/// clip — the cost `patina_paint.dart`'s walker used to pay every frame.
class _FeatureBboxIndex {
  _FeatureBboxIndex(this._features)
    : _buildingRingBboxes = [
        for (final f in _features.buildingRings) _bboxOfFlat(f),
      ],
      _waterPolygonBboxes = [
        for (final f in _features.waterPolygons) _bboxOfFlat(f),
      ],
      _waterwayLineBboxes = [
        for (final f in _features.waterwayLines) _bboxOfFlat(f),
      ],
      _roadLineBboxesByClass = {
        for (final e in _features.roadLinesByClass.entries)
          e.key: [for (final f in e.value) _bboxOfFlat(f)],
      },
      _groundPolygonBboxesByClass = {
        for (final e in _features.groundPolygonsByClass.entries)
          e.key: [for (final f in e.value) _bboxOfFlat(f)],
      },
      _roadSurfaceBboxesByClass = {
        for (final e in _features.roadSurfacePolygonsByClass.entries)
          e.key: [for (final f in e.value) _bboxOfFlat(f)],
      };

  final ClassifiedTileFeatures _features;
  final List<_Bbox> _buildingRingBboxes;
  final List<_Bbox> _waterPolygonBboxes;
  final List<_Bbox> _waterwayLineBboxes;
  final Map<String, List<_Bbox>> _roadLineBboxesByClass;
  final Map<String, List<_Bbox>> _groundPolygonBboxesByClass;
  final Map<String, List<_Bbox>> _roadSurfaceBboxesByClass;

  /// This cell's own feature subset — see [PatinaCellPaint.features] for
  /// the bbox-test-only contract.
  ClassifiedTileFeatures bucketFor(_Bbox cellBbox) => ClassifiedTileFeatures(
    buildingRings: _bucketList(
      _features.buildingRings,
      _buildingRingBboxes,
      cellBbox,
    ),
    roadLinesByClass: _bucketByClass(
      _features.roadLinesByClass,
      _roadLineBboxesByClass,
      cellBbox,
    ),
    waterPolygons: _bucketList(
      _features.waterPolygons,
      _waterPolygonBboxes,
      cellBbox,
    ),
    waterwayLines: _bucketList(
      _features.waterwayLines,
      _waterwayLineBboxes,
      cellBbox,
    ),
    groundPolygonsByClass: _bucketByClass(
      _features.groundPolygonsByClass,
      _groundPolygonBboxesByClass,
      cellBbox,
    ),
    roadSurfacePolygonsByClass: _bucketByClass(
      _features.roadSurfacePolygonsByClass,
      _roadSurfaceBboxesByClass,
      cellBbox,
    ),
  );
}
