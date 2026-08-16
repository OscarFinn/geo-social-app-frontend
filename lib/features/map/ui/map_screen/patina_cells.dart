/// Far cells onto the engine's native patina surface (`setPatinaCells`,
/// `package:map_patina`). [patinaCellsFor] is pure — a far-cell list in,
/// engine values out — so the mapping is testable without a mounted engine.
library;

import 'dart:typed_data' show Float64List;

import 'package:map_patina/map_patina.dart' show PatinaCell;

import 'package:geo_social/core/models/far_cell.dart';

/// Every far cell as an engine patina cell, in [far]'s own order — unfiltered
/// and unmasked, so patina renders inside the readable disc too. Empty is
/// meaningful rather than a no-op: it clears the engine's patina field.
List<PatinaCell> patinaCellsFor(List<FarCell> far) => [
  for (final cell in far)
    PatinaCell(ring: _lngLatRing(cell.boundary), strength: cell.patina),
];

/// [boundary]'s flat lat,lng pairs rebuilt as the flat lng,lat pairs the
/// engine takes: its coordinate buffers are x,y order, while H3 — and so
/// [FarCell.boundary] — reports lat first.
Float64List _lngLatRing(Float64List boundary) {
  final ring = Float64List(boundary.length);
  for (var i = 0; i < boundary.length; i += 2) {
    ring[i] = boundary[i + 1];
    ring[i + 1] = boundary[i];
  }
  return ring;
}
