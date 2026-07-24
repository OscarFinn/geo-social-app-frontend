/// Synthetic far-cell cover for the vector patina spike: every H3 cell
/// touching the settled view quad, crusted at a deterministic worst-case
/// strength ramp — never a real backend fetch, per the ratified spec's
/// "client contract" (strength is server-computed; a value update is a
/// value update regardless of backend strategy, so synthesising one here
/// stands in for either).
library;

import 'dart:math';
import 'dart:typed_data';

import 'package:h3_flutter/h3_flutter.dart';

import 'package:geo_social/core/engines/map_render/view_quad.dart';
import 'package:geo_social/core/engines/patina_render/mercator_grid.dart';

/// H3 resolution the backend generates far cells at (`h3o::Resolution::Nine`,
/// `backend/src/map/routes.rs` and `db/mod.rs`) — the frontend never picks
/// this itself, since a real `FarCell`'s resolution is embedded in the
/// server-supplied `cellId`. Cross-repo sourced: the value has no home in
/// this repo for a client-side constant to point at.
const int kSpikeFarCellH3Resolution = 9;

/// One synthesised far cell: an H3 index, a patina strength, and its
/// boundary already in ground mercator fraction (H3 vertex order, not
/// closed — matches `FarCell.boundary`'s own convention).
class SpikeCell {
  const SpikeCell({
    required this.cellId,
    required this.patina,
    required this.boundary,
  });

  final String cellId;
  final int patina;
  final List<GroundPoint> boundary;
}

/// Every H3 cell (at [resolution]) touching [quadGroundCorners] (ground
/// mercator fraction, perimeter order), crusted with [minPatina]..[maxPatina]
/// ramped linearly across cells sorted by `cellId` — deterministic and,
/// since every touching cell is claimed, strictly worst case.
List<SpikeCell> synthesizeCrustedCells(
  List<GroundPoint> quadGroundCorners, {
  int resolution = kSpikeFarCellH3Resolution,
  int minPatina = 60,
  int maxPatina = 255,
}) {
  final h3 = H3Factory().load();
  final perimeter = [
    for (final p in quadGroundCorners)
      GeoCoord(lat: latDegFromMercatorYFraction(p.my), lon: p.mx * 360 - 180),
  ];
  final indexes = h3.polygonToCells(
    perimeter: perimeter,
    resolution: resolution,
  );
  final ids = indexes.map((i) => i.toRadixString(16)).toList()..sort();
  final n = ids.length;
  return [
    for (var i = 0; i < n; i++)
      _cellFor(h3, ids[i], _rampedPatina(i, n, minPatina, maxPatina)),
  ];
}

SpikeCell _cellFor(H3 h3, String cellId, int patina) {
  final verts = h3.cellToBoundary(BigInt.parse('0x$cellId'));
  final boundary = [
    for (final v in verts)
      (mx: mercatorXFraction(v.lon), my: mercatorYFraction(v.lat)),
  ];
  return SpikeCell(cellId: cellId, patina: patina, boundary: boundary);
}

int _rampedPatina(int index, int count, int minPatina, int maxPatina) {
  if (count <= 1) return maxPatina;
  final t = index / (count - 1);
  return (minPatina + t * (maxPatina - minPatina)).round();
}

/// [cells] with a distinct, still-deterministic strength ramp — the
/// recolour arm's stand-in for a fresh server push over unchanged geometry:
/// same cells, same boundaries, strengths reassigned in reverse `cellId`
/// order.
List<SpikeCell> reshuffledStrengths(
  List<SpikeCell> cells, {
  int minPatina = 60,
  int maxPatina = 255,
}) {
  final n = cells.length;
  return [
    for (var i = 0; i < n; i++)
      SpikeCell(
        cellId: cells[i].cellId,
        patina: _rampedPatina(n - 1 - i, n, minPatina, maxPatina),
        boundary: cells[i].boundary,
      ),
  ];
}

/// [cells] with a fresh random strength per cell in [minPatina]..[maxPatina]
/// — unlike [reshuffledStrengths]'s fixed reverse ramp, a new [Random] is
/// drawn every call so consecutive recolour presses in the playground
/// visibly differ from each other. Pipeline cost downstream is
/// patina-value-independent, so this doesn't affect A/B comparability.
List<SpikeCell> randomisedStrengths(
  List<SpikeCell> cells, {
  int minPatina = 60,
  int maxPatina = 255,
}) {
  final rng = Random();
  final span = maxPatina - minPatina + 1;
  return [
    for (final cell in cells)
      SpikeCell(
        cellId: cell.cellId,
        patina: minPatina + rng.nextInt(span),
        boundary: cell.boundary,
      ),
  ];
}

/// [cell]'s boundary as flat ground mercator fraction pairs — the
/// isolate-transferable shape ([Float64List], not the record-typed
/// [GroundPoint] list) [SpikeCell] itself carries for main-isolate geometry
/// work.
Float64List cellBoundaryFlat(SpikeCell cell) {
  final out = Float64List(cell.boundary.length * 2);
  for (var i = 0; i < cell.boundary.length; i++) {
    out[i * 2] = cell.boundary[i].mx;
    out[i * 2 + 1] = cell.boundary[i].my;
  }
  return out;
}

/// Every H3 cell (at [resolution]) whose boundary intersects the disc of
/// [radiusMetres] around ([targetLat], [targetLng]) — pitch and bearing
/// play no part, this is the full potential far-cell zone for that camera
/// target at once, not a viewport-shaped subset of it. Strengths are a
/// fresh worst-case ramp, the same convention [synthesizeCrustedCells] uses.
List<SpikeCell> synthesizeSurroundCells({
  required double targetLat,
  required double targetLng,
  required double radiusMetres,
  int resolution = kSpikeFarCellH3Resolution,
  int minPatina = 60,
  int maxPatina = 255,
}) {
  final h3 = H3Factory().load();
  final centerCell = h3.geoToCell(
    GeoCoord(lat: targetLat, lon: targetLng),
    resolution,
  );
  final edgeLenM = h3.getHexagonEdgeLengthAvg(resolution, H3MetricUnits.m);
  // Grid-step ring radius: hex center-to-center spacing is roughly one edge
  // length, padded further so the candidate set safely covers the disc
  // before the exact per-cell geometry filter below trims it back down.
  final ringSize = (radiusMetres / edgeLenM).ceil() + 3;
  final candidates = h3.gridDisk(centerCell, ringSize);

  // Local flat metres around the target — cell sizes here (tens to low
  // hundreds of metres) are far below the scale where the equirectangular
  // approximation's curvature error would matter against a disc radius
  // measured in kilometres.
  final metresPerDegLat = 111320.0;
  final metresPerDegLng = 111320.0 * cos(targetLat * pi / 180);

  final ids = <String>[];
  for (final idx in candidates) {
    final boundary = h3.cellToBoundary(idx);
    final local = [
      for (final v in boundary)
        (
          x: (v.lon - targetLng) * metresPerDegLng,
          y: (v.lat - targetLat) * metresPerDegLat,
        ),
    ];
    if (_polygonIntersectsDisc(local, radiusMetres)) {
      ids.add(idx.toRadixString(16));
    }
  }
  ids.sort();
  final n = ids.length;
  return [
    for (var i = 0; i < n; i++)
      _cellFor(h3, ids[i], _rampedPatina(i, n, minPatina, maxPatina)),
  ];
}

/// Whether disc-of-[radius]-around-the-origin intersects [poly] (already in
/// local metres centred on the disc): a vertex inside the disc, an edge
/// dipping into it, or the disc's centre landing inside the polygon all
/// count — the three ways a convex hexagon and a circle can overlap.
bool _polygonIntersectsDisc(List<({double x, double y})> poly, double radius) {
  final r2 = radius * radius;
  for (final p in poly) {
    if (p.x * p.x + p.y * p.y <= r2) return true;
  }
  for (var i = 0; i < poly.length; i++) {
    final a = poly[i];
    final b = poly[(i + 1) % poly.length];
    if (_segmentDistanceSquaredToOrigin(a, b) <= r2) return true;
  }
  return _originInsidePolygon(poly);
}

double _segmentDistanceSquaredToOrigin(
  ({double x, double y}) a,
  ({double x, double y}) b,
) {
  final abx = b.x - a.x;
  final aby = b.y - a.y;
  final lenSq = abx * abx + aby * aby;
  if (lenSq == 0) return a.x * a.x + a.y * a.y;
  final t = (-(a.x * abx + a.y * aby) / lenSq).clamp(0.0, 1.0);
  final cx = a.x + t * abx;
  final cy = a.y + t * aby;
  return cx * cx + cy * cy;
}

bool _originInsidePolygon(List<({double x, double y})> poly) {
  var inside = false;
  for (var i = 0, j = poly.length - 1; i < poly.length; j = i++) {
    final vi = poly[i];
    final vj = poly[j];
    final crosses =
        (vi.y > 0) != (vj.y > 0) &&
        0 < (vj.x - vi.x) * (0 - vi.y) / (vj.y - vi.y) + vi.x;
    if (crosses) inside = !inside;
  }
  return inside;
}
