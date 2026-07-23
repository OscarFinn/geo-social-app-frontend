/// MVT decode → classified geometry, split into two steps so a tile's
/// decode can be cached across composes: [decodeTileFeatures] (and its
/// bytes-decoding wrapper [decodeTileFeaturesBytes]) output global Web
/// Mercator fraction coordinates, box-independent; [projectTileFeatures]
/// then applies one compositor bitmap's linear mercator→bitmap-px
/// transform. Classification mirrors the app's basemap style exactly (see
/// the layer→filter table in `docs/patina-far-cells-plan.md`) — only what
/// the style actually draws gets repainted. Lifted from the repaint spike's
/// building/road decode (`patina_repaint_spike.dart`) and extended to
/// landcover/landuse/water.
library;

import 'dart:math';
import 'dart:typed_data';

import 'package:geo_social/core/engines/patina_render/mercator_grid.dart';
import 'package:vector_tile/vector_tile.dart';

/// Road/rail line classes the `transportation` layer's LINESTRING features
/// are classified into — matches the basemap style's line layers exactly.
const Set<String> kRoadAndRailClasses = {
  'motorway',
  'trunk',
  'primary',
  'secondary',
  'tertiary',
  'minor',
  'service',
  'path',
  'path_pedestrian',
  'rail',
};

/// One MVT tile's (or a merged whole-box's) decoded geometry, bucketed
/// exactly the way the basemap style draws it — see the class-level doc for
/// the source layer→filter table. Point lists are flat `[x0, y0, x1, y1,
/// ...]` pairs (not closed for a ring, matching `FarCell.boundary`'s own
/// convention), the shape a worker isolate can hand back without per-point
/// boxing. The same shape serves two pipeline stages: mercator-fraction
/// coordinates immediately after [decodeTileFeatures]/[decodeTileFeaturesBytes]
/// (cacheable, box-independent), bitmap px after [projectTileFeatures] has
/// run against one compositor bitmap's [MercatorBox].
///
/// [roadSurfacePolygonsByClass] holds the `transportation`-layer POLYGON
/// features (bridge/pier decks): they belong to the *roads* stratum — same
/// gate and ramp as the road/rail lines — but paint as fills, not strokes,
/// so they can share neither [roadLinesByClass] nor [groundPolygonsByClass].
class ClassifiedTileFeatures {
  const ClassifiedTileFeatures({
    this.buildingRings = const [],
    this.roadLinesByClass = const {},
    this.waterPolygons = const [],
    this.waterwayLines = const [],
    this.groundPolygonsByClass = const {},
    this.roadSurfacePolygonsByClass = const {},
  });

  /// `building` layer polygons (outer rings only) — always its own bucket,
  /// no sub-classification.
  final List<Float64List> buildingRings;

  /// `transportation` LINESTRINGs bucketed by MVT `class` (see
  /// [kRoadAndRailClasses]) — the roads stratum's gate/ramp applies
  /// uniformly across every bucket; the split exists so per-class widths
  /// and (below-gate) original colours can differ.
  final Map<String, List<Float64List>> roadLinesByClass;

  /// `water` layer polygons (`brunnel != tunnel`, `intermittent != 1`).
  final List<Float64List> waterPolygons;

  /// `waterway` layer lines.
  final List<Float64List> waterwayLines;

  /// `landcover`/`landuse` polygons bucketed by style class — `grass`
  /// (covers both `grass` and `wetland`), `wood`, `cemetery`. Painted
  /// uniformly by the ground ramp today regardless of bucket; classified
  /// separately so a future pass can diverge per bucket without a
  /// structural change (mirrors how water already got its own ramp entry).
  final Map<String, List<Float64List>> groundPolygonsByClass;

  /// `transportation` POLYGON surface fills, bucketed `bridge`/`pier` — see
  /// the class doc for why this is a field beyond the plan's literal five.
  final Map<String, List<Float64List>> roadSurfacePolygonsByClass;

  /// Concatenates every bucket across [parts] — how a multi-tile box's
  /// per-tile classifications combine into one whole-box result.
  static ClassifiedTileFeatures merge(Iterable<ClassifiedTileFeatures> parts) {
    final buildingRings = <Float64List>[];
    final roadLinesByClass = <String, List<Float64List>>{};
    final waterPolygons = <Float64List>[];
    final waterwayLines = <Float64List>[];
    final groundPolygonsByClass = <String, List<Float64List>>{};
    final roadSurfacePolygonsByClass = <String, List<Float64List>>{};

    for (final part in parts) {
      buildingRings.addAll(part.buildingRings);
      waterPolygons.addAll(part.waterPolygons);
      waterwayLines.addAll(part.waterwayLines);
      _mergeInto(roadLinesByClass, part.roadLinesByClass);
      _mergeInto(groundPolygonsByClass, part.groundPolygonsByClass);
      _mergeInto(roadSurfacePolygonsByClass, part.roadSurfacePolygonsByClass);
    }

    return ClassifiedTileFeatures(
      buildingRings: buildingRings,
      roadLinesByClass: roadLinesByClass,
      waterPolygons: waterPolygons,
      waterwayLines: waterwayLines,
      groundPolygonsByClass: groundPolygonsByClass,
      roadSurfacePolygonsByClass: roadSurfacePolygonsByClass,
    );
  }
}

void _mergeInto(
  Map<String, List<Float64List>> target,
  Map<String, List<Float64List>> source,
) {
  source.forEach((key, value) {
    target.putIfAbsent(key, () => []).addAll(value);
  });
}

/// Decodes [bytes] as one MVT and classifies it into [frame]'s global
/// mercator-fraction space.
ClassifiedTileFeatures decodeTileFeaturesBytes(
  Uint8List bytes,
  TileFrame frame,
) => decodeTileFeatures(VectorTile.fromBytes(bytes: bytes), frame);

/// Classifies an already-decoded tile into [frame]'s global mercator-
/// fraction space — separated from [decodeTileFeaturesBytes] so a test (or
/// a caller juggling many tiles) can decode once and classify without
/// repeating the protobuf parse. The result is box-independent (cacheable
/// across composes); pass it through [projectTileFeatures] to place it on
/// one compositor bitmap.
ClassifiedTileFeatures decodeTileFeatures(VectorTile tile, TileFrame frame) {
  final buildingRings = <Float64List>[];
  final roadLinesByClass = <String, List<Float64List>>{};
  final waterPolygons = <Float64List>[];
  final waterwayLines = <Float64List>[];
  final groundPolygonsByClass = <String, List<Float64List>>{};
  final roadSurfacePolygonsByClass = <String, List<Float64List>>{};

  for (final layer in tile.layers) {
    switch (layer.name) {
      case 'building':
        for (final feature in layer.features) {
          if (feature.type != VectorTileGeomType.POLYGON) continue;
          for (final ring in _outerRingsOf(feature)) {
            buildingRings.add(_project(ring, frame));
          }
        }
      case 'landcover':
        for (final feature in layer.features) {
          if (feature.type != VectorTileGeomType.POLYGON) continue;
          final cls = _classOf(feature);
          final bucket = switch (cls) {
            'grass' || 'wetland' => 'grass',
            'wood' => 'wood',
            _ => null,
          };
          if (bucket == null) continue;
          final rings = groundPolygonsByClass.putIfAbsent(bucket, () => []);
          for (final ring in _outerRingsOf(feature)) {
            rings.add(_project(ring, frame));
          }
        }
      case 'landuse':
        for (final feature in layer.features) {
          if (feature.type != VectorTileGeomType.POLYGON) continue;
          if (_classOf(feature) != 'cemetery') continue;
          final rings = groundPolygonsByClass.putIfAbsent('cemetery', () => []);
          for (final ring in _outerRingsOf(feature)) {
            rings.add(_project(ring, frame));
          }
        }
      case 'water':
        for (final feature in layer.features) {
          if (feature.type != VectorTileGeomType.POLYGON) continue;
          final props = feature.decodeProperties();
          if (props['brunnel']?.stringValue == 'tunnel') continue;
          if (props['intermittent']?.stringValue == '1') continue;
          for (final ring in _outerRingsOf(feature)) {
            waterPolygons.add(_project(ring, frame));
          }
        }
      case 'waterway':
        for (final feature in layer.features) {
          if (feature.type != VectorTileGeomType.LINESTRING) continue;
          for (final line in _linesOf(feature)) {
            waterwayLines.add(_project(line, frame));
          }
        }
      case 'transportation':
        for (final feature in layer.features) {
          final cls = _classOf(feature);
          if (feature.type == VectorTileGeomType.POLYGON) {
            final brunnel = feature.decodeProperties()['brunnel']?.stringValue;
            final bucket = brunnel == 'bridge'
                ? 'bridge'
                : cls == 'pier'
                ? 'pier'
                : null;
            if (bucket == null) continue;
            final rings = roadSurfacePolygonsByClass.putIfAbsent(
              bucket,
              () => [],
            );
            for (final ring in _outerRingsOf(feature)) {
              rings.add(_project(ring, frame));
            }
          } else if (feature.type == VectorTileGeomType.LINESTRING) {
            if (cls == null || !kRoadAndRailClasses.contains(cls)) continue;
            final lines = roadLinesByClass.putIfAbsent(cls, () => []);
            for (final line in _linesOf(feature)) {
              lines.add(_project(line, frame));
            }
          }
        }
    }
  }

  return ClassifiedTileFeatures(
    buildingRings: buildingRings,
    roadLinesByClass: roadLinesByClass,
    waterPolygons: waterPolygons,
    waterwayLines: waterwayLines,
    groundPolygonsByClass: groundPolygonsByClass,
    roadSurfacePolygonsByClass: roadSurfacePolygonsByClass,
  );
}

String? _classOf(VectorTileFeature feature) =>
    feature.decodeProperties()['class']?.stringValue;

// Outer ring only — a hole-aware even-odd fill isn't needed to repaint a
// class's fill colour, only its footprint.
List<List<List<double>>> _outerRingsOf(VectorTileFeature feature) {
  final geometry = feature.decodeGeometry();
  switch (feature.geometryType) {
    case GeometryType.Polygon:
      final rings = (geometry as GeometryPolygon).coordinates;
      return rings.isEmpty ? const [] : [rings.first];
    case GeometryType.MultiPolygon:
      final polygons = (geometry as GeometryMultiPolygon).coordinates ?? [];
      return [
        for (final rings in polygons)
          if (rings.isNotEmpty) rings.first,
      ];
    default:
      return const [];
  }
}

List<List<List<double>>> _linesOf(VectorTileFeature feature) {
  final geometry = feature.decodeGeometry();
  switch (feature.geometryType) {
    case GeometryType.LineString:
      return [(geometry as GeometryLineString).coordinates];
    case GeometryType.MultiLineString:
      return (geometry as GeometryMultiLineString).coordinates;
    default:
      return const [];
  }
}

Float64List _project(List<List<double>> points, TileFrame frame) {
  final out = Float64List(points.length * 2);
  for (var i = 0; i < points.length; i++) {
    out[i * 2] = frame.mxFraction(points[i][0]);
    out[i * 2 + 1] = frame.myFraction(points[i][1]);
  }
  return out;
}

/// Applies [box]'s linear mercator-fraction → bitmap-px transform to every
/// point across every bucket of [features] — the second half of the
/// decode/project split, so a decode-cache hit's mercator-fraction geometry
/// still needs this cheap per-compose step to land on this compose's own
/// bitmap.
ClassifiedTileFeatures projectTileFeatures(
  ClassifiedTileFeatures features,
  MercatorBox box,
) {
  List<Float64List> projectAll(List<Float64List> parts) => [
    for (final part in parts) _applyBoxProjection(part, box),
  ];
  Map<String, List<Float64List>> projectByClass(
    Map<String, List<Float64List>> byClass,
  ) => {
    for (final entry in byClass.entries) entry.key: projectAll(entry.value),
  };

  return ClassifiedTileFeatures(
    buildingRings: projectAll(features.buildingRings),
    roadLinesByClass: projectByClass(features.roadLinesByClass),
    waterPolygons: projectAll(features.waterPolygons),
    waterwayLines: projectAll(features.waterwayLines),
    groundPolygonsByClass: projectByClass(features.groundPolygonsByClass),
    roadSurfacePolygonsByClass: projectByClass(
      features.roadSurfacePolygonsByClass,
    ),
  );
}

Float64List _applyBoxProjection(
  Float64List mercatorFractionPoints,
  MercatorBox box,
) {
  final out = Float64List(mercatorFractionPoints.length);
  for (var i = 0; i < mercatorFractionPoints.length; i += 2) {
    out[i] = box.pxX(mercatorFractionPoints[i]);
    out[i + 1] = box.pxY(mercatorFractionPoints[i + 1]);
  }
  return out;
}

/// One width stop: at [zoom], the class's stroke width is [widthLogicalPx]
/// logical (CSS-style) pixels — the same stops-table shape a MapLibre style
/// zoom-interpolates `line-width` with.
class RoadWidthStop {
  const RoadWidthStop(this.zoom, this.widthLogicalPx);

  final int zoom;
  final double widthLogicalPx;
}

const List<RoadWidthStop> _kMotorwayTrunkStops = [
  RoadWidthStop(12, 3.5),
  RoadWidthStop(13, 5),
  RoadWidthStop(15, 7),
  RoadWidthStop(16, 8),
  RoadWidthStop(17, 9),
];

const List<RoadWidthStop> _kPrimaryStops = [
  RoadWidthStop(12, 0.75),
  RoadWidthStop(13, 2.5),
  RoadWidthStop(15, 6),
  RoadWidthStop(16, 7),
  RoadWidthStop(17, 8),
];

const List<RoadWidthStop> _kSecondaryTertiaryMinorStops = [
  RoadWidthStop(13, 0.5),
  RoadWidthStop(15, 3),
  RoadWidthStop(16, 5),
  RoadWidthStop(17, 8),
];

const List<RoadWidthStop> _kServiceStops = [
  RoadWidthStop(15, 2),
  RoadWidthStop(16, 3),
  RoadWidthStop(17, 4),
];

const List<RoadWidthStop> _kPathStops = [
  RoadWidthStop(15, 2),
  RoadWidthStop(17, 4),
];

const List<RoadWidthStop> _kRailStops = [
  RoadWidthStop(13, 0.85),
  RoadWidthStop(17, 2),
];

/// Production default width stops, seeded from the basemap style's own
/// `line-width` zoom stops. `path_pedestrian` shares `path`'s width,
/// mirroring how `secondary`/`tertiary`/`minor` share one width band.
const Map<String, List<RoadWidthStop>> kDefaultRoadWidthStops = {
  'motorway': _kMotorwayTrunkStops,
  'trunk': _kMotorwayTrunkStops,
  'primary': _kPrimaryStops,
  'secondary': _kSecondaryTertiaryMinorStops,
  'tertiary': _kSecondaryTertiaryMinorStops,
  'minor': _kSecondaryTertiaryMinorStops,
  'service': _kServiceStops,
  'path': _kPathStops,
  'path_pedestrian': _kPathStops,
  'rail': _kRailStops,
};

/// Per-class road/rail stroke widths, zoom-interpolated then baked to
/// bitmap px for one compositor bitmap. Constructor-injectable — tests pin
/// their own [stopsByClass] rather than coupling to the production seeds.
class RoadWidthTable {
  const RoadWidthTable({this.stopsByClass = kDefaultRoadWidthStops});

  final Map<String, List<RoadWidthStop>> stopsByClass;

  /// The piecewise-linear logical-px width for [roadClass] at [zoom],
  /// clamped to the first/last stop outside the authored range. `0` for a
  /// class with no stops at all.
  double roadWidthLogicalPx(String roadClass, double zoom) {
    final stops = stopsByClass[roadClass];
    if (stops == null || stops.isEmpty) return 0;
    if (zoom <= stops.first.zoom) return stops.first.widthLogicalPx;
    if (zoom >= stops.last.zoom) return stops.last.widthLogicalPx;
    for (var i = 0; i < stops.length - 1; i++) {
      final lo = stops[i];
      final hi = stops[i + 1];
      if (zoom <= hi.zoom) {
        final t = (zoom - lo.zoom) / (hi.zoom - lo.zoom);
        return lo.widthLogicalPx + (hi.widthLogicalPx - lo.widthLogicalPx) * t;
      }
    }
    return stops.last.widthLogicalPx; // unreachable
  }

  /// Bakes [roadClass]'s logical-px width (at the settled camera [zoom],
  /// not the MVT fetch zoom) into bitmap px for a compositor bitmap of
  /// [bitmapSizePx] covering [quadWidthMetres] of real ground at [latDeg].
  double bakedWidthBitmapPx({
    required String roadClass,
    required double zoom,
    required double latDeg,
    required double quadWidthMetres,
    required double bitmapSizePx,
  }) {
    final logicalPx = roadWidthLogicalPx(roadClass, zoom);
    final metresPerLogicalPx =
        kMetresPerPixelEquatorZoom0Tile512 *
        cos(latDeg * pi / 180) /
        pow(2, zoom);
    return logicalPx * metresPerLogicalPx * (bitmapSizePx / quadWidthMetres);
  }
}
