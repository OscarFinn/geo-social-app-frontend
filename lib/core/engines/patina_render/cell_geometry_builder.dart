/// Per-cell packed vector geometry (see `docs/patina-vector-plan.md`,
/// "Geometry pipeline"): clips each data tile's decoded features to the
/// tile's own exact bounds (dropping MVT buffer duplicates) then to the
/// cell's hex, and packs the survivors per stratum. [buildCellGeometry] is
/// pure and synchronous, designed to run under `Isolate.run` unchanged;
/// [buildCellGeometryFromTiles] adds only tile enumeration and an injected
/// fetch — caching stays the caller's concern, this is the seam the
/// decode cache plugs into.
library;

import 'dart:typed_data';

import 'package:geo_social/core/engines/map_render/view_quad.dart'
    show GroundPoint;
import 'package:geo_social/core/engines/patina_render/cell_bounds.dart';
import 'package:geo_social/core/engines/patina_render/cell_clip.dart';
import 'package:geo_social/core/engines/patina_render/packed_cell_geometry.dart';
import 'package:geo_social/core/engines/patina_render/patina_transform.dart'
    show kBaseColorClasses;
import 'package:geo_social/core/engines/patina_render/tile_features.dart';
import 'package:geo_social/core/models/far_cell.dart';

/// String feature class -> packed-geometry class id, in [kBaseColorClasses]'s
/// own order (itself `kClassStrata`'s key order, `patina_transform.dart`) —
/// the same authority the colour pipeline ties each class to its stratum
/// with, so a class's id and its stratum can never drift apart.
final Map<String, int> kClassGeometryIds = {
  for (var i = 0; i < kBaseColorClasses.length; i++) kBaseColorClasses[i]: i,
};

/// [boundary]'s own mercator-fraction bounding box — the quantisation grid
/// frame every container in one cell's [CellGeometry] shares, so the same
/// shared vertex quantises identically across every stratum inside one
/// cell (though not necessarily against a neighbouring cell's own bbox —
/// see `docs/patina-vector-plan.md`'s Flagged decisions).
CellBbox _boundaryBbox(List<GroundPoint> boundary) {
  var minX = double.infinity;
  var maxX = -double.infinity;
  var minY = double.infinity;
  var maxY = -double.infinity;
  for (final p in boundary) {
    if (p.mx < minX) minX = p.mx;
    if (p.mx > maxX) maxX = p.mx;
    if (p.my < minY) minY = p.my;
    if (p.my > maxY) maxY = p.my;
  }
  return (minX: minX, minY: minY, maxX: maxX, maxY: maxY);
}

int _classId(String className) {
  final id = kClassGeometryIds[className];
  if (id == null) {
    throw ArgumentError.value(className, 'className', 'not in kClassStrata');
  }
  return id;
}

/// One data tile's decoded, not-yet-clipped input to [buildCellGeometry]:
/// its grid coordinates (for [tileBoundsRing]'s buffer-removal clip) plus
/// its classified features.
typedef CellDataTile = ({
  int tileX,
  int tileY,
  ClassifiedTileFeatures features,
});

/// One cell's packed geometry, in the four containers
/// `docs/patina-vector-plan.md`'s publish topology groups separately.
/// [ground] carries every ground-stratum polygon *and* road-surface
/// polygons (bridge/pier decks): those gate colour under the road stratum
/// (see `kClassStrata`) but publish in the ground fill layer group, so
/// colour resolution and publish grouping diverge for that one class
/// family — geometry follows the group, not the stratum. [buildings] is
/// building fills. [roads] is road/rail centerlines. [waterways] is
/// river/stream lines, kept apart from [ground] since a line can't share a
/// polygon container.
class CellGeometry {
  const CellGeometry({
    required this.ground,
    required this.buildings,
    required this.roads,
    required this.waterways,
  });

  final PackedPolygons ground;
  final PackedPolygons buildings;
  final PackedLines roads;
  final PackedLines waterways;

  /// Sum of every container's own [PackedPolygons.byteSizeBytes] /
  /// [PackedLines.byteSizeBytes] — the cell cache's budget currency.
  int get byteSizeBytes =>
      ground.byteSizeBytes +
      buildings.byteSizeBytes +
      roads.byteSizeBytes +
      waterways.byteSizeBytes;

  bool get isEmpty =>
      ground.isEmpty && buildings.isEmpty && roads.isEmpty && waterways.isEmpty;
}

/// Clips every tile in [tiles] to its own exact [tileZoom] bounds (dropping
/// MVT buffer duplicates), then to [cellBoundary]'s hex, packing survivors
/// per stratum and concatenating across [tiles] in order. Every container
/// quantises against [cellBoundary]'s own bounding box, computed once and
/// shared by all four (see [_boundaryBbox]). Pure and synchronous over
/// plain inputs so a caller can hand it straight to `Isolate.run`.
CellGeometry buildCellGeometry({
  required List<GroundPoint> cellBoundary,
  required int tileZoom,
  required List<CellDataTile> tiles,
}) {
  final cellBbox = _boundaryBbox(cellBoundary);

  // The cell's own opaque undercoat: [cellBoundary] itself as a ground
  // feature at the background class, first in the container so every
  // sibling ground feature draws over it — coverage, not translucency,
  // over bare basemap (`docs/patina-vector-plan.md`'s Contract), mirroring
  // the bitmap compositor's flat-fill-first layering (`patina_paint.dart`).
  final groundPolygons = <PackedPolygonFeatureInput>[
    (classId: _classId('background'), rings: [cellBoundary]),
  ];
  final buildingPolygons = <PackedPolygonFeatureInput>[];
  final roadLines = <PackedLineInput>[];
  final waterwayLines = <PackedLineInput>[];

  for (final tile in tiles) {
    final tileClip = tileBoundsRing(tileZoom, tile.tileX, tile.tileY);

    void clipRingsInto(
      List<PackedPolygonFeatureInput> out,
      String className,
      List<Float64List> rings,
    ) {
      if (rings.isEmpty) return;
      final classId = _classId(className);
      for (final ring in rings) {
        final atTile = clipRingToConvex(_flatToGroundPoints(ring), tileClip);
        if (atTile.length < 3) continue;
        final atCell = clipRingToConvex(atTile, cellBoundary);
        if (atCell.length < 3) continue;
        out.add((classId: classId, rings: [atCell]));
      }
    }

    void clipLinesInto(
      List<PackedLineInput> out,
      String className,
      List<Float64List> lines,
    ) {
      if (lines.isEmpty) return;
      final classId = _classId(className);
      for (final line in lines) {
        final flat = _flatToGroundPoints(line);
        for (final atTile in clipPolylineToConvex(flat, tileClip)) {
          if (atTile.length < 2) continue;
          for (final atCell in clipPolylineToConvex(atTile, cellBoundary)) {
            if (atCell.length < 2) continue;
            out.add((classId: classId, points: atCell));
          }
        }
      }
    }

    tile.features.groundPolygonsByClass.forEach(
      (cls, rings) => clipRingsInto(groundPolygons, cls, rings),
    );
    clipRingsInto(groundPolygons, 'water', tile.features.waterPolygons);
    tile.features.roadSurfacePolygonsByClass.forEach(
      (cls, rings) => clipRingsInto(groundPolygons, cls, rings),
    );
    clipRingsInto(buildingPolygons, 'building', tile.features.buildingRings);

    tile.features.roadLinesByClass.forEach(
      (cls, lines) => clipLinesInto(roadLines, cls, lines),
    );
    clipLinesInto(waterwayLines, 'river', tile.features.waterwayLines);
  }

  return CellGeometry(
    ground: PackedPolygons.fromFeatures(groundPolygons, bbox: cellBbox),
    buildings: PackedPolygons.fromFeatures(buildingPolygons, bbox: cellBbox),
    roads: PackedLines.fromLines(roadLines, bbox: cellBbox),
    waterways: PackedLines.fromLines(waterwayLines, bbox: cellBbox),
  );
}

/// [cell]'s boundary drives tile enumeration ([tilesForCellBoundary]) and
/// geometry assembly ([buildCellGeometry]); [fetchTile] supplies each
/// tile's already-decoded features. [cell.cellId] rides along only as the
/// caller's own identity key — this function never reads it. Caching stays
/// the caller's concern; this is the seam a decode cache plugs into.
Future<CellGeometry> buildCellGeometryFromTiles({
  required FarCell cell,
  required int tileZoom,
  required Future<ClassifiedTileFeatures> Function(int tileX, int tileY)
  fetchTile,
}) async {
  final cellBoundary = cellBoundaryToMercator(cell.boundary);
  final tileCoords = tilesForCellBoundary(cellBoundary, tileZoom: tileZoom);
  final tiles = <CellDataTile>[
    for (final coord in tileCoords)
      (
        tileX: coord.x,
        tileY: coord.y,
        features: await fetchTile(coord.x, coord.y),
      ),
  ];
  return buildCellGeometry(
    cellBoundary: cellBoundary,
    tileZoom: tileZoom,
    tiles: tiles,
  );
}

List<GroundPoint> _flatToGroundPoints(Float64List flat) => [
  for (var i = 0; i < flat.length; i += 2) (mx: flat[i], my: flat[i + 1]),
];
