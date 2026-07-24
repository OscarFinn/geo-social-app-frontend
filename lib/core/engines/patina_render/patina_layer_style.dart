/// Colour resolution and paint-expression assembly for the vector patina
/// layers (`docs/patina-vector-plan.md`, "Colour + expression builder").
/// Pure Dart — no `maplibre_gl` import — every expression here is a plain
/// nested `List<Object>`/`String`/`num` JSON-shaped structure; the
/// `features/map` layer (a later lot) wraps them into plugin
/// `LayerProperties` types.
///
/// A published feature carries exactly two properties, `cellId` (`String`)
/// and `class` (the int id [kClassGeometryIds] assigns), so every
/// expression here matches on those two properties only.
library;

import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:geo_social/core/engines/clustering/zoom_radius.dart'
    show kMinZoom, kMaxZoom;
import 'package:geo_social/core/engines/patina_render/cell_geometry_builder.dart'
    show kClassGeometryIds;
import 'package:geo_social/core/engines/patina_render/patina_paint.dart'
    show kDefaultRiverStrokeWidthPx;
import 'package:geo_social/core/engines/patina_render/patina_transform.dart';
import 'package:geo_social/core/engines/patina_render/tile_features.dart'
    show RoadWidthTable, kRoadAndRailClasses;

/// The outer match's fallback and every inner match's own (unreachable)
/// fallback — a cell, or within a cell a class, absent from an
/// expression's arms paints fully transparent. This is the plan's
/// "un-crusted cells go transparent immediately" mechanism: a cell simply
/// omitted from [resolvePatinaCellColors]'s input never gets an outer arm.
const String kPatinaTransparentColor = 'rgba(0,0,0,0)';

/// Default line-width margin over the compositor's own ground-true stroke
/// width (`docs/patina-vector-plan.md`, "Road widths") — an under-wide
/// re-skin would leak the original road/waterway colour at its stroke
/// edges, and re-skin-never-erase makes full coverage the priority.
const double kDefaultPatinaRoadOverWidthFactor = 1.1;

/// One cell's server-computed strength — [resolvePatinaCellColors]'s input
/// shape, one entry per crusted cell the caller wants coloured.
typedef PatinaCellStrength = ({String cellId, int strength});

/// Resolves every [cellStrengths] entry's own per-class colours through
/// [transform] (see [PatinaTransform.resolveCellPaint]) against the same
/// [palette] and [referenceHueDeg] — the intermediate every expression
/// builder below consumes. A cell absent here never reaches an outer
/// match arm, so it paints transparent.
Map<String, Map<String, ui.Color>> resolvePatinaCellColors({
  required Map<String, ui.Color> palette,
  required double referenceHueDeg,
  required List<PatinaCellStrength> cellStrengths,
  PatinaTransform transform = const PatinaTransform(),
}) => {
  for (final cellStrength in cellStrengths)
    cellStrength.cellId: transform.resolveCellPaint(
      cellStrength.strength,
      originals: palette,
      referenceHueDeg: referenceHueDeg,
    ),
};

/// Ground fill layer's own class set: every ground-stratum class
/// ([kClassStrata]) except `river` (a waterway line, not a ground
/// polygon), plus the road-surface classes `bridge`/`pier` — those gate
/// colour under the road stratum but publish in the ground fill layer
/// group per the vector pipeline's topology (`cell_geometry_builder.dart`'s
/// `CellGeometry.ground` doc).
final Set<String> kPatinaGroundFillClasses = {
  for (final entry in kClassStrata.entries)
    if (entry.value == PatinaStratum.ground && entry.key != 'river') entry.key,
  'bridge',
  'pier',
};

/// Building fill layer's own class set.
const Set<String> kPatinaBuildingFillClasses = {'building'};

/// Road line layer's own class set — every class the classifier produces
/// as a road/rail LINESTRING; `bridge`/`pier` are road-surface polygons
/// and belong to [kPatinaGroundFillClasses] instead.
const Set<String> kPatinaRoadLineClasses = kRoadAndRailClasses;

/// Waterway line layer's own class set.
const Set<String> kPatinaWaterwayLineClasses = {'river'};

/// Ground fill layer's colour expression: outer `match` on `cellId`, inner
/// `match` on `class` restricted to [kPatinaGroundFillClasses].
List<Object> groundFillColorExpression(
  Map<String, Map<String, ui.Color>> cellColors,
) => _layerColorExpression(cellColors, kPatinaGroundFillClasses);

/// Building fill layer's colour expression — see [groundFillColorExpression].
List<Object> buildingFillColorExpression(
  Map<String, Map<String, ui.Color>> cellColors,
) => _layerColorExpression(cellColors, kPatinaBuildingFillClasses);

/// A line layer's colour and width expressions, always produced together.
/// `setLayerProperties` (the plugin call every shard recolour goes
/// through — `docs/patina-vector-plan.md`'s "Recolour protocol")
/// serialises every field of the `LayerProperties` it's given, nulls
/// included, so sending a fresh `lineColor` without `lineWidth` would
/// reset the width to the style default. [roadLinePaint]/
/// [waterwayLinePaint] are the only way to obtain a line colour
/// expression from this file, precisely so that pairing can't be
/// forgotten.
typedef PatinaLinePaint = ({List<Object> lineColor, Object lineWidth});

/// Every road/rail class's ground-true width expression: an
/// `["interpolate", ["exponential", 2], ["zoom"], ...]` doubling from
/// [kMinZoom] to [kMaxZoom] exactly as Web Mercator ground resolution
/// itself doubles per zoom level, keyed by `class` rather than a
/// `["get", "widthPx"]` feature-property read — the published geometry
/// (`docs/patina-vector-plan.md`, lot 6) carries only `cellId`/`class`, no
/// per-feature width. [roadWidths] supplies the logical-px width at
/// [kMinZoom] per class ([RoadWidthTable]); each is scaled by
/// [overWidthFactor] before either zoom stop is built, so the margin is
/// ground-true too, not just the base width.
List<Object> roadLineWidthExpression({
  RoadWidthTable roadWidths = const RoadWidthTable(),
  double overWidthFactor = kDefaultPatinaRoadOverWidthFactor,
}) {
  final baseWidths = {
    for (final cls in kRoadAndRailClasses)
      cls: roadWidths.roadWidthLogicalPx(cls, kMinZoom) * overWidthFactor,
  };
  final zoomSpan = math.pow(2, kMaxZoom - kMinZoom).toDouble();
  return [
    'interpolate',
    ['exponential', 2],
    ['zoom'],
    kMinZoom,
    _classWidthMatchExpression(baseWidths),
    kMaxZoom,
    _classWidthMatchExpression({
      for (final entry in baseWidths.entries) entry.key: entry.value * zoomSpan,
    }),
  ];
}

/// Road line layer's paint — see [PatinaLinePaint].
PatinaLinePaint roadLinePaint(
  Map<String, Map<String, ui.Color>> cellColors, {
  RoadWidthTable roadWidths = const RoadWidthTable(),
  double overWidthFactor = kDefaultPatinaRoadOverWidthFactor,
}) => (
  lineColor: _layerColorExpression(cellColors, kPatinaRoadLineClasses),
  lineWidth: roadLineWidthExpression(
    roadWidths: roadWidths,
    overWidthFactor: overWidthFactor,
  ),
);

/// Waterway line layer's paint — see [PatinaLinePaint]. Waterway width
/// isn't zoom-scaled, matching the bitmap compositor's own
/// [kDefaultRiverStrokeWidthPx] (a flat default, not a [RoadWidthTable]
/// entry), so unlike [roadLinePaint]'s width this stays a plain number,
/// not an interpolate expression.
PatinaLinePaint waterwayLinePaint(
  Map<String, Map<String, ui.Color>> cellColors, {
  double strokeWidthPx = kDefaultRiverStrokeWidthPx,
  double overWidthFactor = kDefaultPatinaRoadOverWidthFactor,
}) => (
  lineColor: _layerColorExpression(cellColors, kPatinaWaterwayLineClasses),
  lineWidth: strokeWidthPx * overWidthFactor,
);

List<Object> _layerColorExpression(
  Map<String, Map<String, ui.Color>> cellColors,
  Set<String> layerClasses,
) {
  final arms = <Object>[];
  for (final entry in cellColors.entries) {
    arms
      ..add(entry.key)
      ..add(_classMatchExpression(entry.value, layerClasses));
  }
  return [
    'match',
    ['get', 'cellId'],
    ...arms,
    kPatinaTransparentColor,
  ];
}

List<Object> _classMatchExpression(
  Map<String, ui.Color> classColors,
  Set<String> layerClasses,
) {
  final arms = <Object>[];
  for (final cls in layerClasses) {
    final color = classColors[cls];
    if (color == null) continue;
    arms
      ..add(kClassGeometryIds[cls]!)
      ..add(_colorToHex(color));
  }
  return [
    'match',
    ['get', 'class'],
    ...arms,
    kPatinaTransparentColor,
  ];
}

List<Object> _classWidthMatchExpression(Map<String, double> widthsByClass) {
  final arms = <Object>[];
  for (final entry in widthsByClass.entries) {
    arms
      ..add(kClassGeometryIds[entry.key]!)
      ..add(entry.value);
  }
  return [
    'match',
    ['get', 'class'],
    ...arms,
    0.0, // unreachable: every road-layer feature's class is in kRoadAndRailClasses
  ];
}

String _colorToHex(ui.Color color) {
  int channel(double v) => (v * 255).round().clamp(0, 255);
  final r = channel(color.r).toRadixString(16).padLeft(2, '0');
  final g = channel(color.g).toRadixString(16).padLeft(2, '0');
  final b = channel(color.b).toRadixString(16).padLeft(2, '0');
  return '#$r$g$b';
}
