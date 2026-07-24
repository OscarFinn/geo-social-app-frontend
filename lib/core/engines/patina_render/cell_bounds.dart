/// Cell/tile ground-geometry helpers for the vector patina pipeline (see
/// `docs/patina-vector-plan.md`, "Geometry pipeline"): projecting a crusted
/// cell's server-supplied boundary into the mercator-fraction ring
/// `cell_clip.dart`'s convex-clip primitives consume, and enumerating which
/// data tiles at a given zoom a cell's boundary overlaps. Pure math only —
/// every crusted cell arrives as a [FarCell] with its boundary already
/// resolved server-side, so this pipeline never itself calls into H3;
/// resolving an H3 cell id into boundary vertices is a native call that
/// stays in `core/utils/h3_utils.dart`, outside this isolate-safe engine.
library;

import 'dart:typed_data';

import 'package:geo_social/core/engines/map_render/view_quad.dart'
    show GroundPoint;
import 'package:geo_social/core/engines/patina_render/mercator_grid.dart';

/// [boundary] (flat `[lat0, lng0, lat1, lng1, ...]`, H3 vertex order, not
/// closed — `FarCell.boundary`'s own convention) projected into the ground
/// mercator-fraction ring `cell_clip.dart`'s clip primitives consume — the
/// same per-vertex projection `patina_scene.dart`'s `_buildCellPaint`
/// already applies to a cell's boundary, pulled out here as its own
/// reusable step.
List<GroundPoint> cellBoundaryToMercator(Float64List boundary) {
  final vertexCount = boundary.length ~/ 2;
  return [
    for (var i = 0; i < vertexCount; i++)
      (
        mx: mercatorXFraction(boundary[i * 2 + 1]),
        my: mercatorYFraction(boundary[i * 2]),
      ),
  ];
}

/// Every data tile at [tileZoom] whose bounds intersect [cellBoundary]'s
/// (mercator-fraction) bounding box — the exact set of tiles a cell's
/// geometry needs pulling from. Goes through the existing lat/lng tile grid
/// ([tilesForBox]) rather than re-deriving tile-index arithmetic: the
/// mercator bbox converts back to lat/lng exactly ([mercatorXFraction]'s
/// inverse is linear; [latDegFromMercatorYFraction] is [mercatorYFraction]'s
/// own exact inverse).
List<({int x, int y})> tilesForCellBoundary(
  List<GroundPoint> cellBoundary, {
  required int tileZoom,
}) {
  var minMx = double.infinity;
  var maxMx = -double.infinity;
  var minMy = double.infinity;
  var maxMy = -double.infinity;
  for (final p in cellBoundary) {
    if (p.mx < minMx) minMx = p.mx;
    if (p.mx > maxMx) maxMx = p.mx;
    if (p.my < minMy) minMy = p.my;
    if (p.my > maxMy) maxMy = p.my;
  }
  return tilesForBox(
    // my increases southward, so the boundary's smaller my is its north
    // (larger-latitude) edge — mirrors MercatorBox.forLatLngBox's own
    // myMin/myMax <-> maxLat/minLat convention.
    maxLat: latDegFromMercatorYFraction(minMy),
    minLat: latDegFromMercatorYFraction(maxMy),
    minLng: minMx * 360 - 180,
    maxLng: maxMx * 360 - 180,
    tileZoom: tileZoom,
  );
}
