/// Transient GeoJSON assembly for shard publish (see
/// `docs/patina-vector-plan.md`, "Publish topology" — GeoJSON exists only
/// transiently at publish time, nothing internal stores it). Ported from
/// `integration_test/support/vector_spike_pipeline.dart`'s device-proven
/// assembly onto the packed cell cache's flat-array [CellGeometry] rather
/// than the spike's own per-class ring lists. Pure Dart, no `maplibre_gl`
/// import, safe to run inside the compose isolate.
library;

import 'dart:typed_data';

import 'package:geo_social/core/engines/patina_render/cell_geometry_builder.dart'
    show CellGeometry;
import 'package:geo_social/core/engines/patina_render/mercator_grid.dart'
    show latDegFromMercatorYFraction;
import 'package:geo_social/core/engines/patina_render/packed_cell_geometry.dart';

/// One shard member: a crusted cell's id paired with its packed geometry —
/// [assembleShardGeoJson]'s own input unit.
typedef ShardMember = (String cellId, CellGeometry geometry);

/// A shard's ONE published GeoJSON `FeatureCollection` — every stratum's
/// features concatenated into a single feature list (`docs/patina-vector-
/// plan.md`'s "Publish topology"): the shard's one published source, which
/// each of `patina_layer_style.dart`'s four stratum filters restricts down
/// to its own layer (`ui/patina_vector_binding.dart`). Draw order
/// *across* strata is governed entirely by layer stacking, never by this
/// array's own order — but *within* one stratum's own filtered subset,
/// MapLibre paints features in the order they appear in the source, so the
/// relative order [assembleShardGeoJson] gives a stratum's features still
/// matters: the ground block's undercoat (see [CellGeometry.ground]'s own
/// doc) must stay first among a cell's own ground features for its
/// siblings to draw over it.
typedef ShardGeoJson = Map<String, Object?>;

/// Assembles [members]' packed geometry into [ShardGeoJson] — the transient
/// GeoJSON a shard publish sends over the platform channel. Every feature
/// carries exactly `{cellId, class}` properties, `class` the int id
/// `cell_geometry_builder.dart`'s `kClassGeometryIds` assigned during
/// packing; colour resolves separately, in `patina_layer_style.dart`'s paint
/// expressions keyed on those same two properties. A packed polygon
/// feature's rings are unclosed ([PackedPolygons]'s own convention) and
/// close here — first coordinate repeated last — since GeoJSON/MapLibre
/// require it. Features concatenate stratum block by stratum block — ground
/// (also carrying road-surface polygons, see [CellGeometry.ground]'s own
/// doc), road, building, waterway, the same order the binding layer stacks
/// them in — and within each block, [members] concatenate in order, so a
/// multi-cell shard's feature order is deterministic throughout.
ShardGeoJson assembleShardGeoJson(List<ShardMember> members) {
  final features = <Map<String, Object?>>[
    for (final (cellId, geometry) in members)
      ..._polygonFeatures(geometry.ground, cellId),
    for (final (cellId, geometry) in members)
      ..._lineFeatures(geometry.roads, cellId),
    for (final (cellId, geometry) in members)
      ..._polygonFeatures(geometry.buildings, cellId),
    for (final (cellId, geometry) in members)
      ..._lineFeatures(geometry.waterways, cellId),
  ];

  return _featureCollection(features);
}

List<Map<String, Object?>> _polygonFeatures(
  PackedPolygons packed,
  String cellId,
) {
  final vertexCount = packed.coords.length ~/ 2;
  return [
    for (var f = 0; f < packed.classIds.length; f++)
      _polygonFeature(packed, f, cellId, vertexCount),
  ];
}

Map<String, Object?> _polygonFeature(
  PackedPolygons packed,
  int featureIndex,
  String cellId,
  int vertexCount,
) {
  final ringStart = packed.featureRingStarts[featureIndex];
  final ringEnd = _rangeEnd(
    packed.featureRingStarts,
    featureIndex,
    packed.ringStarts.length,
  );
  final rings = <List<List<double>>>[
    for (var r = ringStart; r < ringEnd; r++)
      _closedRing(packed, r, vertexCount),
  ];
  return <String, Object?>{
    'type': 'Feature',
    'properties': <String, Object?>{
      'cellId': cellId,
      'class': packed.classIds[featureIndex],
    },
    'geometry': <String, Object?>{'type': 'Polygon', 'coordinates': rings},
  };
}

List<List<double>> _closedRing(
  PackedPolygons packed,
  int ringIndex,
  int vertexCount,
) {
  final vertexStart = packed.ringStarts[ringIndex];
  final vertexEnd = _rangeEnd(packed.ringStarts, ringIndex, vertexCount);
  final points = <List<double>>[
    for (var v = vertexStart; v < vertexEnd; v++) _lngLat(packed.coordAt(v)),
  ];
  if (points.isNotEmpty) points.add(points.first);
  return points;
}

List<Map<String, Object?>> _lineFeatures(PackedLines packed, String cellId) {
  final vertexCount = packed.coords.length ~/ 2;
  return [
    for (var l = 0; l < packed.classIds.length; l++)
      _lineFeature(packed, l, cellId, vertexCount),
  ];
}

Map<String, Object?> _lineFeature(
  PackedLines packed,
  int lineIndex,
  String cellId,
  int vertexCount,
) {
  final vertexStart = packed.lineStarts[lineIndex];
  final vertexEnd = _rangeEnd(packed.lineStarts, lineIndex, vertexCount);
  final points = <List<double>>[
    for (var v = vertexStart; v < vertexEnd; v++) _lngLat(packed.coordAt(v)),
  ];
  return <String, Object?>{
    'type': 'Feature',
    'properties': <String, Object?>{
      'cellId': cellId,
      'class': packed.classIds[lineIndex],
    },
    'geometry': <String, Object?>{'type': 'LineString', 'coordinates': points},
  };
}

/// [starts]' own next-entry-or-end-of-range convention, shared by
/// [PackedPolygons.featureRingStarts]/[PackedPolygons.ringStarts]/
/// [PackedLines.lineStarts]: an entry's extent runs to the next entry's
/// start, or to [fallback] for the last one.
int _rangeEnd(Int32List starts, int index, int fallback) =>
    index + 1 < starts.length ? starts[index + 1] : fallback;

/// [PackedPolygons.coordAt]/[PackedLines.coordAt]'s mercator fraction to a
/// GeoJSON `[lng, lat]` pair — `x` inverts [mercatorXFraction] (linear, so
/// inlined rather than exported, matching every other mercator-fraction ->
/// lng call site in this pipeline); `y` goes through
/// [latDegFromMercatorYFraction], [mercatorYFraction]'s own exact inverse.
List<double> _lngLat(({double x, double y}) mercator) => [
  mercator.x * 360 - 180,
  latDegFromMercatorYFraction(mercator.y),
];

Map<String, Object?> _featureCollection(List<Map<String, Object?>> features) =>
    <String, Object?>{'type': 'FeatureCollection', 'features': features};
