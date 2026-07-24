/// Fetch -> decode -> clip -> colour -> publish for the vector patina spike:
/// enumerates the settled view quad's z14 data tiles, decodes and clips
/// their features to the tile's exact bounds, clips the merged result to
/// every synthesised far cell, colours each clipped feature through the
/// production [PatinaTransform] at the cell's own strength, and publishes
/// one GeoJSON source/layer per stratum at the [kFarLayer] anchor. Decode
/// and clip run under `Isolate.run` ([computeClippedGeometry]), mirroring
/// `patina_overlay_provider.dart`'s own off-UI-isolate compose step; colour
/// and JSON assembly get their own `Isolate.run` call
/// ([colourAndAssemble]) so the recolour arm can rerun just that half
/// against cached, unchanged geometry.
library;

import 'dart:convert';
import 'dart:io' show ProcessInfo;
import 'dart:isolate';
import 'dart:math';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:maplibre_gl/maplibre_gl.dart';

import 'package:geo_social/core/engines/clustering/zoom_radius.dart';
import 'package:geo_social/core/engines/map_render/map_sources.dart';
import 'package:geo_social/core/engines/map_render/view_quad.dart';
import 'package:geo_social/core/engines/patina_render/mercator_grid.dart';
import 'package:geo_social/core/engines/patina_render/patina_compose.dart'
    show kPatinaMvtExtent;
import 'package:geo_social/core/engines/patina_render/patina_transform.dart';
import 'package:geo_social/core/engines/patina_render/tile_features.dart';
import 'package:geo_social/features/map/patina_overlay_provider.dart'
    show kDefaultPatinaTileZoom;

import 'vector_spike_geometry.dart';

// ── Corner pairs / tile enumeration ─────────────────────────────────────

/// The settle's four screen-corner/ground pairs, captured the same way
/// `map_screen.dart`'s private `_patinaCornerPairs` does (real `toLatLng`
/// unprojections, [region]'s own corners as the fallback) — duplicated here
/// because that method isn't reachable from outside the widget's state, not
/// because the technique differs.
Future<List<CornerPair>> capturePatinaCornerPairs(
  MapLibreMapController controller,
  LatLngBounds region,
  Size viewportSize,
  double devicePixelRatio, {
  required TargetPlatform platform,
}) async {
  final w = viewportSize.width;
  final h = viewportSize.height;
  final screenPoints = [
    Point(0.0, 0.0),
    Point(w, 0.0),
    Point(0.0, h),
    Point(w, h),
  ];
  final queryScale = platform == TargetPlatform.android
      ? devicePixelRatio
      : 1.0;

  List<CornerPair>? pairs;
  try {
    final corners = await Future.wait([
      for (final p in screenPoints)
        controller.toLatLng(Point(p.x * queryScale, p.y * queryScale)),
    ]);
    pairs = [
      for (var i = 0; i < screenPoints.length; i++)
        (
          ground: (
            mx: mercatorXFraction(corners[i].longitude),
            my: mercatorYFraction(corners[i].latitude),
          ),
          screen: (sx: screenPoints[i].x, sy: screenPoints[i].y),
        ),
    ];
  } catch (_) {
    pairs = null;
  }
  return pairs ?? _fallbackCornerPairs(region, w, h);
}

List<CornerPair> _fallbackCornerPairs(LatLngBounds region, double w, double h) {
  final minLat = region.southwest.latitude;
  final maxLat = region.northeast.latitude;
  final minLng = region.southwest.longitude;
  final maxLng = region.northeast.longitude;
  return [
    (
      ground: (mx: mercatorXFraction(minLng), my: mercatorYFraction(maxLat)),
      screen: (sx: 0.0, sy: 0.0),
    ),
    (
      ground: (mx: mercatorXFraction(maxLng), my: mercatorYFraction(maxLat)),
      screen: (sx: w, sy: 0.0),
    ),
    (
      ground: (mx: mercatorXFraction(minLng), my: mercatorYFraction(minLat)),
      screen: (sx: 0.0, sy: h),
    ),
    (
      ground: (mx: mercatorXFraction(maxLng), my: mercatorYFraction(minLat)),
      screen: (sx: w, sy: h),
    ),
  ];
}

/// [pairs] (Z order: TL, TR, BL, BR) reordered into the perimeter cycle
/// Sutherland–Hodgman clipping needs — the same reorder
/// `patinaNeededSetForPose` applies before handing corners to
/// `clipTileToQuad`.
List<GroundPoint> cornerPairsToQuad(List<CornerPair> pairs) => [
  pairs[0].ground,
  pairs[1].ground,
  pairs[3].ground,
  pairs[2].ground,
];

/// Every z-[zoom] data tile touching [quad], found by [lodTileCover] with
/// no LoD drop — the mixed-zoom cover collapses to a single-zoom, quad-exact
/// enumeration when `fullZoom == minZoom` and `maxDrop == 0`.
List<({int x, int y})> zoomTilesForQuad(
  List<GroundPoint> quad,
  GroundToScreen fit,
  int zoom,
) => [
  for (final t in lodTileCover(
    quad: quad,
    groundToScreen: fit,
    fullZoom: zoom,
    maxDrop: 0,
    minZoom: zoom,
    splitThresholdPx: double.infinity,
  ))
    (x: t.x, y: t.y),
];

// ── Decode + clip (Isolate.run) ─────────────────────────────────────────

class SpikeTileBytes {
  const SpikeTileBytes({required this.x, required this.y, required this.bytes});
  final int x;
  final int y;
  final Uint8List bytes;
}

class SpikeClipInput {
  const SpikeClipInput({
    required this.tiles,
    required this.tileZoom,
    required this.cellBoundaries,
  });
  final List<SpikeTileBytes> tiles;
  final int tileZoom;

  /// `cellId` -> boundary, flat ground-mercator-fraction pairs.
  final Map<String, Float64List> cellBoundaries;
}

/// One cell's geometry, clipped but not yet coloured — the reusable half of
/// the pipeline the recolour arm replays colour/JSON against without
/// refetching or reclipping.
class SpikeClippedCell {
  const SpikeClippedCell({
    required this.cellId,
    required this.groundRingsByClass,
    required this.buildingRings,
    required this.roadLinesByClass,
  });
  final String cellId;

  /// `grass`/`wood`/`cemetery`/`water` -> clipped rings.
  final Map<String, List<Float64List>> groundRingsByClass;
  final List<Float64List> buildingRings;
  final Map<String, List<Float64List>> roadLinesByClass;
}

class SpikeClippedGeometry {
  const SpikeClippedGeometry({
    required this.cells,
    required this.decodeMs,
    required this.clipMs,
    required this.tileCount,
  });
  final List<SpikeClippedCell> cells;
  final int decodeMs;
  final int clipMs;
  final int tileCount;
}

class _TileFeatures {
  const _TileFeatures({
    required this.groundRingsByClass,
    required this.buildingRings,
    required this.roadLinesByClass,
  });
  final Map<String, List<Float64List>> groundRingsByClass;
  final List<Float64List> buildingRings;
  final Map<String, List<Float64List>> roadLinesByClass;
}

/// Decodes every tile, clips each to its own bounds (killing MVT buffer
/// duplicates before the tiles are merged), then clips the merged whole-quad
/// geometry to every cell in [SpikeClipInput.cellBoundaries]. Pure and
/// synchronous so a caller can hand it straight to `Isolate.run`.
/// Runs [computeClippedGeometry] on a spawned isolate. Kept as its own
/// top-level function, with [input] its only parameter, so the closure
/// `Isolate.run` sends never shares a lexical scope with anything holding a
/// `MapLibreMapController`/`WidgetTester`/`ProviderContainer` — those all
/// land in one compiler-shared capture context per enclosing scope, and
/// `Isolate.run`'s sendability check walks that whole context even when the
/// closure body only touches [input].
Future<SpikeClippedGeometry> computeClippedGeometryIsolated(
  SpikeClipInput input,
) => Isolate.run(() => computeClippedGeometry(input));

SpikeClippedGeometry computeClippedGeometry(SpikeClipInput input) {
  final decodeWatch = Stopwatch()..start();
  final perTile = <_TileFeatures>[];
  for (final tile in input.tiles) {
    final frame = TileFrame(
      tileX: tile.x,
      tileY: tile.y,
      tileZoom: input.tileZoom,
      extent: kPatinaMvtExtent,
    );
    final decoded = decodeTileFeaturesBytes(tile.bytes, frame);
    perTile.add(_reduceAndClipToTile(decoded, tile.x, tile.y, input.tileZoom));
  }
  decodeWatch.stop();

  final clipWatch = Stopwatch()..start();
  final merged = _mergeTileFeatures(perTile);
  final index = _FeatureIndex(merged);

  final cells = [
    for (final entry in input.cellBoundaries.entries)
      _clipCellFeatures(entry.key, flatToGroundPoints(entry.value), index),
  ];
  clipWatch.stop();

  return SpikeClippedGeometry(
    cells: cells,
    decodeMs: decodeWatch.elapsedMilliseconds,
    clipMs: clipWatch.elapsedMilliseconds,
    tileCount: input.tiles.length,
  );
}

_TileFeatures _reduceAndClipToTile(
  ClassifiedTileFeatures decoded,
  int x,
  int y,
  int zoom,
) {
  final tileClip = tileBoundsRing(zoom, x, y);

  List<Float64List> clipRings(List<Float64List> rings) => [
    for (final ring in rings)
      if (clipRingToConvex(flatToGroundPoints(ring), tileClip).length >= 3)
        groundPointsToFlat(
          clipRingToConvex(flatToGroundPoints(ring), tileClip),
        ),
  ];

  Map<String, List<Float64List>> clipRingsByClass(
    Map<String, List<Float64List>> byClass,
  ) {
    final out = <String, List<Float64List>>{};
    for (final entry in byClass.entries) {
      final rings = clipRings(entry.value);
      if (rings.isNotEmpty) out[entry.key] = rings;
    }
    return out;
  }

  Map<String, List<Float64List>> clipLinesByClass(
    Map<String, List<Float64List>> byClass,
  ) {
    final out = <String, List<Float64List>>{};
    for (final entry in byClass.entries) {
      final lines = <Float64List>[];
      for (final line in entry.value) {
        for (final sub in clipPolylineToConvex(
          flatToGroundPoints(line),
          tileClip,
        )) {
          if (sub.length >= 2) lines.add(groundPointsToFlat(sub));
        }
      }
      if (lines.isNotEmpty) out[entry.key] = lines;
    }
    return out;
  }

  final groundByClass = <String, List<Float64List>>{
    ...decoded.groundPolygonsByClass,
    if (decoded.waterPolygons.isNotEmpty) 'water': decoded.waterPolygons,
  };

  return _TileFeatures(
    groundRingsByClass: clipRingsByClass(groundByClass),
    buildingRings: clipRings(decoded.buildingRings),
    roadLinesByClass: clipLinesByClass(decoded.roadLinesByClass),
  );
}

_TileFeatures _mergeTileFeatures(List<_TileFeatures> parts) {
  final groundByClass = <String, List<Float64List>>{};
  final buildingRings = <Float64List>[];
  final roadByClass = <String, List<Float64List>>{};
  for (final part in parts) {
    buildingRings.addAll(part.buildingRings);
    for (final entry in part.groundRingsByClass.entries) {
      groundByClass.putIfAbsent(entry.key, () => []).addAll(entry.value);
    }
    for (final entry in part.roadLinesByClass.entries) {
      roadByClass.putIfAbsent(entry.key, () => []).addAll(entry.value);
    }
  }
  return _TileFeatures(
    groundRingsByClass: groundByClass,
    buildingRings: buildingRings,
    roadLinesByClass: roadByClass,
  );
}

/// Every merged feature's own bounding box, precomputed once so assigning
/// features to cells is an O(cells x features) bbox compare rather than an
/// O(cells x features) full clip — mirrors `patina_scene.dart`'s own
/// `_FeatureBboxIndex`.
class _FeatureIndex {
  _FeatureIndex(this.features)
    : groundBboxByClass = {
        for (final e in features.groundRingsByClass.entries)
          e.key: [for (final r in e.value) bboxOfPoints(flatToGroundPoints(r))],
      },
      buildingBboxes = [
        for (final r in features.buildingRings)
          bboxOfPoints(flatToGroundPoints(r)),
      ],
      roadBboxByClass = {
        for (final e in features.roadLinesByClass.entries)
          e.key: [for (final l in e.value) bboxOfPoints(flatToGroundPoints(l))],
      };

  final _TileFeatures features;
  final Map<String, List<SpikeBbox>> groundBboxByClass;
  final List<SpikeBbox> buildingBboxes;
  final Map<String, List<SpikeBbox>> roadBboxByClass;
}

SpikeClippedCell _clipCellFeatures(
  String cellId,
  List<GroundPoint> boundary,
  _FeatureIndex index,
) {
  final cellBbox = bboxOfPoints(boundary);

  final groundRingsByClass = <String, List<Float64List>>{};
  index.features.groundRingsByClass.forEach((cls, rings) {
    final bboxes = index.groundBboxByClass[cls]!;
    final out = <Float64List>[];
    for (var i = 0; i < rings.length; i++) {
      if (!bboxesOverlap(bboxes[i], cellBbox)) continue;
      final clipped = clipRingToConvex(flatToGroundPoints(rings[i]), boundary);
      if (clipped.length >= 3) out.add(groundPointsToFlat(clipped));
    }
    if (out.isNotEmpty) groundRingsByClass[cls] = out;
  });

  final buildingRings = <Float64List>[];
  for (var i = 0; i < index.features.buildingRings.length; i++) {
    if (!bboxesOverlap(index.buildingBboxes[i], cellBbox)) continue;
    final clipped = clipRingToConvex(
      flatToGroundPoints(index.features.buildingRings[i]),
      boundary,
    );
    if (clipped.length >= 3) buildingRings.add(groundPointsToFlat(clipped));
  }

  final roadLinesByClass = <String, List<Float64List>>{};
  index.features.roadLinesByClass.forEach((cls, lines) {
    final bboxes = index.roadBboxByClass[cls]!;
    final out = <Float64List>[];
    for (var i = 0; i < lines.length; i++) {
      if (!bboxesOverlap(bboxes[i], cellBbox)) continue;
      for (final sub in clipPolylineToConvex(
        flatToGroundPoints(lines[i]),
        boundary,
      )) {
        if (sub.length >= 2) out.add(groundPointsToFlat(sub));
      }
    }
    if (out.isNotEmpty) roadLinesByClass[cls] = out;
  });

  return SpikeClippedCell(
    cellId: cellId,
    groundRingsByClass: groundRingsByClass,
    buildingRings: buildingRings,
    roadLinesByClass: roadLinesByClass,
  );
}

// ── Colour + GeoJSON assembly (Isolate.run) ─────────────────────────────

class SpikeColourInput {
  const SpikeColourInput({
    required this.clipped,
    required this.cellPatinaById,
    required this.cellBackgroundRingById,
    required this.originals,
    required this.referenceHueDeg,
    required this.roadWidthPxByClass,
  });
  final SpikeClippedGeometry clipped;
  final Map<String, int> cellPatinaById;
  final Map<String, Float64List> cellBackgroundRingById;
  final Map<String, ui.Color> originals;
  final double referenceHueDeg;
  final Map<String, double> roadWidthPxByClass;
}

class SpikeColourResult {
  const SpikeColourResult({
    required this.colourMs,
    required this.jsonMs,
    required this.cellCount,
    required this.featureCount,
    required this.totalBytes,
    required this.groundFc,
    required this.buildingFc,
    required this.roadFc,
  });
  final int colourMs;
  final int jsonMs;
  final int cellCount;
  final int featureCount;
  final int totalBytes;
  final Map<String, dynamic> groundFc;
  final Map<String, dynamic> buildingFc;
  final Map<String, dynamic> roadFc;
}

/// Resolves every cell's paint through the production [PatinaTransform]
/// (same call [patina_scene.dart]'s `buildPatinaScene` makes), then
/// assembles one GeoJSON `FeatureCollection` per stratum — ground fills
/// (including one full-hex background undercoat per cell, matching the
/// compositor's own flat-fill-first layering), building fills, and road
/// lines carrying a `widthPx` property for [roadLineWidthExpression] to
/// scale. Pure and synchronous so a caller can hand it to `Isolate.run`.
SpikeColourResult colourAndAssemble(SpikeColourInput input) {
  const transform = PatinaTransform();
  final colourWatch = Stopwatch()..start();
  final classColorsById = <String, Map<String, ui.Color>>{};
  for (final cell in input.clipped.cells) {
    final patina = input.cellPatinaById[cell.cellId]!;
    classColorsById[cell.cellId] = transform.resolveCellPaint(
      patina,
      originals: input.originals,
      referenceHueDeg: input.referenceHueDeg,
    );
  }
  colourWatch.stop();

  final jsonWatch = Stopwatch()..start();
  final groundFeatures = <Map<String, dynamic>>[];
  final buildingFeatures = <Map<String, dynamic>>[];
  final roadFeatures = <Map<String, dynamic>>[];

  for (final cell in input.clipped.cells) {
    final colors = classColorsById[cell.cellId]!;

    final backgroundRing = input.cellBackgroundRingById[cell.cellId];
    if (backgroundRing != null) {
      groundFeatures.add(
        _ringFeature(
          flatToGroundPoints(backgroundRing),
          cell.cellId,
          'background',
          colors['background']!,
        ),
      );
    }

    cell.groundRingsByClass.forEach((cls, rings) {
      final color = colors[cls];
      if (color == null) return;
      for (final ring in rings) {
        groundFeatures.add(
          _ringFeature(flatToGroundPoints(ring), cell.cellId, cls, color),
        );
      }
    });

    for (final ring in cell.buildingRings) {
      buildingFeatures.add(
        _ringFeature(
          flatToGroundPoints(ring),
          cell.cellId,
          'building',
          colors['building']!,
        ),
      );
    }

    cell.roadLinesByClass.forEach((cls, lines) {
      final color = colors[cls];
      final widthPx = input.roadWidthPxByClass[cls];
      if (color == null || widthPx == null) return;
      for (final line in lines) {
        roadFeatures.add(
          _lineFeature(
            flatToGroundPoints(line),
            cell.cellId,
            cls,
            color,
            widthPx,
          ),
        );
      }
    });
  }

  final groundFc = _featureCollection(groundFeatures);
  final buildingFc = _featureCollection(buildingFeatures);
  final roadFc = _featureCollection(roadFeatures);
  final totalBytes =
      utf8.encode(jsonEncode(groundFc)).length +
      utf8.encode(jsonEncode(buildingFc)).length +
      utf8.encode(jsonEncode(roadFc)).length;
  jsonWatch.stop();

  return SpikeColourResult(
    colourMs: colourWatch.elapsedMilliseconds,
    jsonMs: jsonWatch.elapsedMilliseconds,
    cellCount: input.clipped.cells.length,
    featureCount:
        groundFeatures.length + buildingFeatures.length + roadFeatures.length,
    totalBytes: totalBytes,
    groundFc: groundFc,
    buildingFc: buildingFc,
    roadFc: roadFc,
  );
}

/// Runs [colourAndAssemble] on a spawned isolate — see
/// [computeClippedGeometryIsolated]'s doc for why this needs its own
/// minimal-scope top-level function rather than an inline `Isolate.run` call
/// at each arm's own call site.
Future<SpikeColourResult> colourAndAssembleIsolated(SpikeColourInput input) =>
    Isolate.run(() => colourAndAssemble(input));

/// Total feature count [colourAndAssemble] would produce for [geometry] —
/// one background ring per cell plus every clipped ground/building/road
/// feature — without re-running colour resolution or JSON assembly. The
/// paint-expression recolour arm reports against this since it never
/// rebuilds the published `FeatureCollection`s it's recolouring.
int countClippedFeatures(SpikeClippedGeometry geometry) {
  var count = 0;
  for (final cell in geometry.cells) {
    count += 1; // background ring
    for (final rings in cell.groundRingsByClass.values) {
      count += rings.length;
    }
    count += cell.buildingRings.length;
    for (final lines in cell.roadLinesByClass.values) {
      count += lines.length;
    }
  }
  return count;
}

class SpikePaintExpressions {
  const SpikePaintExpressions({
    required this.groundColorExpr,
    required this.buildingColorExpr,
    required this.roadColorExpr,
    required this.colourMs,
    required this.exprBytes,
  });
  final List<dynamic> groundColorExpr;
  final List<dynamic> buildingColorExpr;
  final List<dynamic> roadColorExpr;
  final int colourMs;
  final int exprBytes;
}

/// The paint-expression twin of [colourAndAssemble]: resolves every cell's
/// paint through the same [PatinaTransform] call, but instead of writing a
/// `color` onto each feature and re-sending geometry, folds every cell's
/// resolved colours into one nested `["match", ["get","cellId"], ...]`
/// expression per stratum layer — each arm's value itself a `["match",
/// ["get","class"], ...]` over that cell's classes. Geometry, and the
/// `cellId`/`class` properties it carries, stay exactly as last published.
/// Pure and synchronous so a caller can hand it to `Isolate.run`.
SpikePaintExpressions buildPaintExpressions(SpikeColourInput input) {
  const transform = PatinaTransform();
  final colourWatch = Stopwatch()..start();

  final groundArms = <dynamic>[];
  final buildingArms = <dynamic>[];
  final roadArms = <dynamic>[];

  for (final cell in input.clipped.cells) {
    final patina = input.cellPatinaById[cell.cellId]!;
    final classColors = transform.resolveCellPaint(
      patina,
      originals: input.originals,
      referenceHueDeg: input.referenceHueDeg,
    );

    final groundClasses = {'background', ...cell.groundRingsByClass.keys};
    groundArms
      ..add(cell.cellId)
      ..add(_classMatchExpr(classColors, groundClasses));

    if (cell.buildingRings.isNotEmpty) {
      buildingArms
        ..add(cell.cellId)
        ..add(_classMatchExpr(classColors, const {'building'}));
    }

    if (cell.roadLinesByClass.isNotEmpty) {
      roadArms
        ..add(cell.cellId)
        ..add(_classMatchExpr(classColors, cell.roadLinesByClass.keys.toSet()));
    }
  }
  colourWatch.stop();

  final groundExpr = [
    'match',
    ['get', 'cellId'],
    ...groundArms,
    '#000000',
  ];
  final buildingExpr = [
    'match',
    ['get', 'cellId'],
    ...buildingArms,
    '#000000',
  ];
  final roadExpr = [
    'match',
    ['get', 'cellId'],
    ...roadArms,
    '#000000',
  ];

  final exprBytes =
      utf8.encode(jsonEncode(groundExpr)).length +
      utf8.encode(jsonEncode(buildingExpr)).length +
      utf8.encode(jsonEncode(roadExpr)).length;

  return SpikePaintExpressions(
    groundColorExpr: groundExpr,
    buildingColorExpr: buildingExpr,
    roadColorExpr: roadExpr,
    colourMs: colourWatch.elapsedMilliseconds,
    exprBytes: exprBytes,
  );
}

/// Runs [buildPaintExpressions] on a spawned isolate — see
/// [computeClippedGeometryIsolated]'s doc for why this needs its own
/// minimal-scope top-level function rather than an inline `Isolate.run` call
/// at the call site.
Future<SpikePaintExpressions> buildPaintExpressionsIsolated(
  SpikeColourInput input,
) => Isolate.run(() => buildPaintExpressions(input));

/// One layer's inner `["match", ["get","class"], cls1, colour1, ...,
/// fallback]` arm — [classes] is the exact set of `class` values the cell's
/// features in this stratum carry, so the fallback (required by the
/// expression grammar) is never actually reached at render time.
List<dynamic> _classMatchExpr(
  Map<String, ui.Color> classColors,
  Set<String> classes,
) {
  final arms = <dynamic>[];
  var fallback = '#000000';
  for (final cls in classes) {
    final color = classColors[cls];
    if (color == null) continue;
    final hex = _colorHex(color);
    arms
      ..add(cls)
      ..add(hex);
    fallback = hex;
  }
  return [
    'match',
    ['get', 'class'],
    ...arms,
    fallback,
  ];
}

Map<String, dynamic> _featureCollection(List<Map<String, dynamic>> features) =>
    {'type': 'FeatureCollection', 'features': features};

Map<String, dynamic> _ringFeature(
  List<GroundPoint> ring,
  String cellId,
  String cls,
  ui.Color color,
) => {
  'type': 'Feature',
  'properties': {'cellId': cellId, 'class': cls, 'color': _colorHex(color)},
  'geometry': {
    'type': 'Polygon',
    'coordinates': [_closedLngLatRing(ring)],
  },
};

Map<String, dynamic> _lineFeature(
  List<GroundPoint> line,
  String cellId,
  String cls,
  ui.Color color,
  double widthPx,
) => {
  'type': 'Feature',
  'properties': {
    'cellId': cellId,
    'class': cls,
    'color': _colorHex(color),
    'widthPx': widthPx,
  },
  'geometry': {
    'type': 'LineString',
    'coordinates': [
      for (final p in line)
        [_lngFromMx(p.mx), latDegFromMercatorYFraction(p.my)],
    ],
  },
};

List<List<double>> _closedLngLatRing(List<GroundPoint> ring) {
  final pts = [
    for (final p in ring) [_lngFromMx(p.mx), latDegFromMercatorYFraction(p.my)],
  ];
  if (pts.isNotEmpty &&
      (pts.first[0] != pts.last[0] || pts.first[1] != pts.last[1])) {
    pts.add(pts.first);
  }
  return pts;
}

double _lngFromMx(double mx) => mx * 360 - 180;

String _colorHex(ui.Color c) {
  int channel(double v) => (v * 255).round().clamp(0, 255);
  final r = channel(c.r).toRadixString(16).padLeft(2, '0');
  final g = channel(c.g).toRadixString(16).padLeft(2, '0');
  final b = channel(c.b).toRadixString(16).padLeft(2, '0');
  return '#$r$g$b';
}

// ── Publish (channel span) ──────────────────────────────────────────────

const kSpikeGroundSource = 'patina-spike-ground-source';
const kSpikeGroundLayer = 'patina-spike-ground-layer';
const kSpikeBuildingSource = 'patina-spike-building-source';
const kSpikeBuildingLayer = 'patina-spike-building-layer';
const kSpikeRoadSource = 'patina-spike-road-source';
const kSpikeRoadLayer = 'patina-spike-road-layer';

/// `widthPx` (the road feature's logical-px width at [kMinZoom], baked by
/// [roadWidthPxByClass]) scaled by exact powers of 2 per zoom level —
/// ground-true because Web Mercator resolution itself doubles every zoom
/// level, unlike the basemap style's own hand-authored (non-exponential)
/// width stops. Mirrors `radius_expression.dart`'s `clusterRadiusExpression`
/// (`coverPx` scaled the same way) rather than the plugin's `Expressions`
/// helper class, which this codebase doesn't use for exponential stops.
List<dynamic> roadLineWidthExpression() => [
  'interpolate',
  ['exponential', 2],
  ['zoom'],
  kMinZoom,
  ['get', 'widthPx'],
  kMaxZoom,
  [
    '*',
    pow(2, kMaxZoom - kMinZoom),
    ['get', 'widthPx'],
  ],
];

/// Every road/rail class's logical-px width at [kMinZoom] — the spike's
/// pose zoom, and [roadLineWidthExpression]'s own reference stop.
Map<String, double> roadWidthPxByClass({
  RoadWidthTable roadWidths = const RoadWidthTable(),
}) => {
  for (final cls in kRoadAndRailClasses)
    cls: roadWidths.roadWidthLogicalPx(cls, kMinZoom),
};

/// First-ever publish: adds all three sources and layers, below [kFarLayer]
/// — the same anchor `map_screen.dart`'s patina image layers use. Returns
/// the awaited call duration in ms (the channel span).
Future<int> publishSpikeSourcesInitial(
  MapLibreMapController controller, {
  required Map<String, dynamic> groundFc,
  required Map<String, dynamic> buildingFc,
  required Map<String, dynamic> roadFc,
}) async {
  final watch = Stopwatch()..start();
  await controller.addGeoJsonSource(kSpikeGroundSource, groundFc);
  await controller.addFillLayer(
    kSpikeGroundSource,
    kSpikeGroundLayer,
    FillLayerProperties(fillColor: const ['get', 'color']),
    belowLayerId: kFarLayer,
  );
  await controller.addGeoJsonSource(kSpikeBuildingSource, buildingFc);
  await controller.addFillLayer(
    kSpikeBuildingSource,
    kSpikeBuildingLayer,
    FillLayerProperties(fillColor: const ['get', 'color']),
    belowLayerId: kFarLayer,
  );
  await controller.addGeoJsonSource(kSpikeRoadSource, roadFc);
  await controller.addLineLayer(
    kSpikeRoadSource,
    kSpikeRoadLayer,
    LineLayerProperties(
      lineColor: const ['get', 'color'],
      lineWidth: roadLineWidthExpression(),
    ),
    belowLayerId: kFarLayer,
  );
  watch.stop();
  return watch.elapsedMilliseconds;
}

/// A republish against already-added sources — the recolour arm's channel
/// span, `setGeoJsonSource` only (no layer churn).
Future<int> republishSpikeSources(
  MapLibreMapController controller, {
  required Map<String, dynamic> groundFc,
  required Map<String, dynamic> buildingFc,
  required Map<String, dynamic> roadFc,
}) async {
  final watch = Stopwatch()..start();
  await controller.setGeoJsonSource(kSpikeGroundSource, groundFc);
  await controller.setGeoJsonSource(kSpikeBuildingSource, buildingFc);
  await controller.setGeoJsonSource(kSpikeRoadSource, roadFc);
  watch.stop();
  return watch.elapsedMilliseconds;
}

/// Applies [expressions] to the three already-published layers without
/// touching their sources — the paint-expression recolour arm's channel
/// span. `setLayerProperties` sends every field of the [LayerProperties] it's
/// given, nulls included, so the road layer's `lineWidth` is re-sent
/// alongside its new `lineColor` or it would reset to the style default.
/// Because this only ever changes layer paint, a paint recolour's match
/// expression stays live until the next [publishSpikeSourcesInitial] call
/// re-adds the layer — a bare [republishSpikeSources] after it leaves the
/// expression in place and its fresh per-feature `color` unread.
Future<int> applySpikePaintExpressions(
  MapLibreMapController controller,
  SpikePaintExpressions expressions,
) async {
  final watch = Stopwatch()..start();
  await controller.setLayerProperties(
    kSpikeGroundLayer,
    FillLayerProperties(fillColor: expressions.groundColorExpr),
  );
  await controller.setLayerProperties(
    kSpikeBuildingLayer,
    FillLayerProperties(fillColor: expressions.buildingColorExpr),
  );
  await controller.setLayerProperties(
    kSpikeRoadLayer,
    LineLayerProperties(
      lineColor: expressions.roadColorExpr,
      lineWidth: roadLineWidthExpression(),
    ),
  );
  watch.stop();
  return watch.elapsedMilliseconds;
}

// ── Reporting ────────────────────────────────────────────────────────────

void printSpikeSpan({
  required String arm,
  required int fetchMs,
  required int decodeMs,
  required int clipMs,
  required int colourMs,
  required int jsonMs,
  required int channelMs,
  required int cells,
  required int features,
  required int bytes,
  required int over16ms,
  required int over32ms,
}) {
  debugPrint(
    '[PATINA-SPIKE] arm=$arm fetch=${fetchMs}ms decode=${decodeMs}ms '
    'clip=${clipMs}ms colour=${colourMs}ms json=${jsonMs}ms '
    'channel=${channelMs}ms cells=$cells features=$features bytes=${_kb(bytes)}KB '
    'over16ms=$over16ms over32ms=$over32ms',
  );
}

/// The paint-expression recolour arm's span: no fetch/decode/clip/json (it
/// never re-touches geometry) and no `bytes` (nothing goes through
/// `jsonEncode`) — `expr` is the nested match expressions' own payload size
/// instead, the paint path's analogue to the republish path's `bytes`.
void printSpikePaintSpan({
  required String arm,
  required int colourMs,
  required int exprBytes,
  required int channelMs,
  required int cells,
  required int features,
}) {
  debugPrint(
    '[PATINA-SPIKE] arm=$arm colour=${colourMs}ms expr=${_kb(exprBytes)}KB '
    'channel=${channelMs}ms cells=$cells features=$features',
  );
}

int _kb(int bytes) => (bytes / 1024).round();

/// Process resident set size in MB — how much holding a full publish costs,
/// read right after a publish completes since RSS keeps climbing with GC
/// pauses/allocator slack otherwise.
int currentRssMb() => (ProcessInfo.currentRss / (1024 * 1024)).round();

/// The compose grid's fixed MVT fetch zoom, re-exported so the test file
/// doesn't need its own import of the production provider just for this one
/// constant.
const int kSpikeDataTileZoom = kDefaultPatinaTileZoom;
