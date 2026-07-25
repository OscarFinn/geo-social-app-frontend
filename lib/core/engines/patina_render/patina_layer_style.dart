/// Colour resolution and paint-expression assembly for the vector patina
/// layers (`docs/patina-vector-plan.md`, "Colour + expression builder").
/// Pure Dart — no `maplibre_gl` import — every expression here is a plain
/// nested `List<Object>`/`String`/`num` JSON-shaped structure; the
/// `features/map` layer (a later lot) wraps them into plugin
/// `LayerProperties` types.
///
/// A published feature carries exactly one property, `class` (the int id
/// [kClassGeometryIds] assigns); its owning member's identity rides on the
/// feature's own GeoJSON `id` instead (`shard_geojson.dart`'s
/// `assembleShardGeoJson` — the STRING form of that member's index in the
/// shard's own ordered member list), so every expression here matches on
/// `["id"]` and `["get","class"]` only, never a `["get","cellId"]` read.
library;

import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:geo_social/core/engines/clustering/zoom_radius.dart'
    show kMinZoom, kMaxZoom;
import 'package:geo_social/core/engines/patina_render/cell_geometry_builder.dart'
    show kClassGeometryIds;
import 'package:geo_social/core/engines/patina_render/patina_style_width_rewrite.dart';
import 'package:geo_social/core/engines/patina_render/patina_transform.dart';
import 'package:geo_social/core/engines/patina_render/tile_features.dart'
    show RoadWidthTable, kRoadAndRailClasses;

/// The outer match's fallback and every inner match's own (unreachable)
/// fallback — a cell, or within a cell a class, absent from an
/// expression's arms paints fully transparent. This is the plan's
/// "un-crusted cells go transparent immediately" mechanism: a cell simply
/// omitted from [resolvePatinaCellColors]'s input never gets an outer arm.
const String kPatinaTransparentColor = 'rgba(0,0,0,0)';

/// Default line-width margin over the ground-true stroke width
/// (`docs/patina-vector-plan.md`, "Road widths") — an under-wide re-skin
/// would leak the original road/waterway colour at its stroke edges, and
/// re-skin-never-erase makes full coverage the priority.
const double kDefaultPatinaRoadOverWidthFactor = 1.0;

/// Stroke width for waterway (river) lines — not part of [RoadWidthTable]
/// since waterways aren't zoom-scaled the way roads are; a flat default,
/// constructor-settable per call.
const double kDefaultRiverStrokeWidthPx = 3.0;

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

/// One stratum's own layer filter: every [classes] member's own
/// [kClassGeometryIds] id as an `["==", ["get","class"], id]` arm, OR'd
/// together in a single `["any", ...]` — the shape MapLibre attaches at
/// layer-add time (`ui/patina_vector_binding.dart`), which is how a
/// shard's single combined GeoJSON source resolves down to each of its
/// four layers' own stratum. Never a `match` over these ids: Android's
/// layer-filter converter rejects integer `match` labels, so a filter must
/// stay an equality chain even though `match` reads tidier.
List<Object> _stratumFilter(Set<String> classes) => [
  'any',
  for (final cls in classes)
    [
      '==',
      ['get', 'class'],
      kClassGeometryIds[cls]!,
    ],
];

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

/// Ground fill layer's own filter — see [_stratumFilter].
final List<Object> kPatinaGroundFillFilter = _stratumFilter(
  kPatinaGroundFillClasses,
);

/// Building fill layer's own class set.
const Set<String> kPatinaBuildingFillClasses = {'building'};

/// Building fill layer's own filter — see [_stratumFilter].
final List<Object> kPatinaBuildingFillFilter = _stratumFilter(
  kPatinaBuildingFillClasses,
);

/// Road line layer's own class set — every class the classifier produces
/// as a road/rail LINESTRING; `bridge`/`pier` are road-surface polygons
/// and belong to [kPatinaGroundFillClasses] instead.
const Set<String> kPatinaRoadLineClasses = kRoadAndRailClasses;

/// Road line layer's own filter — see [_stratumFilter].
final List<Object> kPatinaRoadLineFilter = _stratumFilter(
  kPatinaRoadLineClasses,
);

/// Waterway line layer's own class set.
const Set<String> kPatinaWaterwayLineClasses = {'river'};

/// Waterway line layer's own filter — see [_stratumFilter].
final List<Object> kPatinaWaterwayLineFilter = _stratumFilter(
  kPatinaWaterwayLineClasses,
);

/// Ground fill layer's colour expression: outer `match` on `["id"]`
/// (a member's own index in [memberOrder] — see [_layerColorExpression]),
/// inner `match` on `class` restricted to [kPatinaGroundFillClasses].
List<Object> groundFillColorExpression(
  Map<String, Map<String, ui.Color>> cellColors,
  List<String> memberOrder,
) => _layerColorExpression(cellColors, memberOrder, kPatinaGroundFillClasses);

/// Building fill layer's colour expression — see [groundFillColorExpression].
List<Object> buildingFillColorExpression(
  Map<String, Map<String, ui.Color>> cellColors,
  List<String> memberOrder,
) => _layerColorExpression(cellColors, memberOrder, kPatinaBuildingFillClasses);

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

/// Reports a road/waterway width layer whose live style expression couldn't
/// be translated — see [unsupportedWidthTokens]. This file stays pure
/// Dart and never logs itself (isolate-safety, this directory's own
/// invariant); the caller with observability access supplies the reporter
/// that actually surfaces it loudly.
typedef PatinaWidthFallbackReporter =
    void Function(String layerId, Set<String> untranslatableFields);

/// Every road/rail class's ground-true width expression: an
/// `["interpolate", ["exponential", 2], ["zoom"], ...]` doubling from
/// [kMinZoom] to [kMaxZoom] exactly as Web Mercator ground resolution
/// itself doubles per zoom level, keyed by `class` rather than a
/// `["get", "widthPx"]` feature-property read — the published geometry
/// (`docs/patina-vector-plan.md`, lot 6) carries only `cellId`/`class`, no
/// per-feature width. [roadWidths] supplies the logical-px width at
/// [kMinZoom] per class ([RoadWidthTable]); each is scaled by
/// [overWidthFactor] before either zoom stop is built, so the margin is
/// ground-true too, not just the base width. [roadLineWidthExpression]'s own
/// fallback path when no live style width resolves a class.
List<Object> _groundTrueRoadLineWidthExpression({
  required RoadWidthTable roadWidths,
  required double overWidthFactor,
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

/// Road/rail width, class by class, baked into ONE legal top-level
/// `["interpolate", ["linear"], ["zoom"], z, <match>, ...]` — MapLibre
/// allows `["zoom"]` only as the input of a single outermost
/// interpolate/step, so a per-class curve can't nest inside an outer
/// per-class `match` the way colour does; instead every zoom this
/// expression stops at gets its own `["match", ["get","class"], ...]` of
/// already-computed numbers. Stop zooms are the union of every
/// contributing layer's own stops ([styleWidthCurveShape]) plus
/// [_groundTrueRoadLineWidthExpression]'s two — always exponential, so
/// densified to every integer zoom in range
/// ([kMinZoom]..[kMaxZoom]) for sub-pixel accuracy between baked stops,
/// which any other non-linear contributing curve also triggers. A class
/// whose [styleLineWidths] entry is missing (the live style hasn't arrived
/// yet) or untranslatable (any field but `class` — reported via
/// [onUntranslatableWidth]) is evaluated from the ground-true curve at
/// each stop instead — never a separately nested curve. `styleLineWidths`
/// left at its empty default returns the ground-true expression
/// unmodified, the same shape as before this class existed.
List<Object> roadLineWidthExpression({
  RoadWidthTable roadWidths = const RoadWidthTable(),
  double overWidthFactor = kDefaultPatinaRoadOverWidthFactor,
  Map<String, Object> styleLineWidths = const {},
  PatinaWidthFallbackReporter? onUntranslatableWidth,
}) {
  final groundTrue = _groundTrueRoadLineWidthExpression(
    roadWidths: roadWidths,
    overWidthFactor: overWidthFactor,
  );
  if (styleLineWidths.isEmpty) return groundTrue;

  final resolved = <String, Object>{};
  for (final layerId in kPatinaWidthLayerClasses.keys) {
    final raw = styleLineWidths[layerId];
    if (raw == null) continue;
    final unsupported = unsupportedWidthTokens(raw);
    if (unsupported.isNotEmpty) {
      onUntranslatableWidth?.call(layerId, unsupported);
      continue;
    }
    resolved[layerId] = raw;
  }
  if (resolved.isEmpty) return groundTrue;

  return _bakeZoomCurve(
        curves: [groundTrue, ...resolved.values],
        outputAt: (zoom) => _bakedRoadClassMatch(
          zoom: zoom,
          resolved: resolved,
          roadWidths: roadWidths,
          overWidthFactor: overWidthFactor,
        ),
      ) ??
      groundTrue; // groundTrue always contributes stops, so never actually null
}

/// One baked stop's output for [roadLineWidthExpression]: every road/rail
/// class's width at [zoom], already [overWidthFactor]-scaled, as a single
/// `["match", ["get","class"], intId, number, ..., fallback]` — a plain
/// number arm, never a nested curve. [kPatinaWidthLayerClasses]'s classes
/// exactly cover [kRoadAndRailClasses] (tested), so the trailing fallback
/// is unreachable.
Object _bakedRoadClassMatch({
  required double zoom,
  required Map<String, Object> resolved,
  required RoadWidthTable roadWidths,
  required double overWidthFactor,
}) {
  final arms = <Object>[];
  for (final entry in kPatinaWidthLayerClasses.entries) {
    final curve = resolved[entry.key];
    for (final cls in entry.value) {
      final value = curve != null
          ? evaluateStyleWidthExpression(curve, zoom: zoom, classString: cls) *
                overWidthFactor
          : _groundTrueWidthAt(
              cls: cls,
              zoom: zoom,
              roadWidths: roadWidths,
              overWidthFactor: overWidthFactor,
            );
      arms
        ..add(kClassGeometryIds[cls]!)
        ..add(value);
    }
  }
  return [
    'match',
    ['get', 'class'],
    ...arms,
    0.0, // unreachable: every road-layer feature's class is in kRoadAndRailClasses
  ];
}

/// [cls]'s ground-true width at an arbitrary [zoom] — the same exponential-
/// base-2 curve [_groundTrueRoadLineWidthExpression] bakes into a two-stop
/// MapLibre expression, evaluated directly against [RoadWidthTable] instead
/// of through that expression: its own match arms key on the published int
/// class id (correct for a `["get","class"]` MapLibre reads at paint time),
/// which [evaluateStyleWidthExpression]'s string `classString` can't match
/// against, so per-class baking needs this closed-form twin rather than
/// evaluating the expression form. Clamped outside [kMinZoom]/[kMaxZoom],
/// matching both `RoadWidthTable.roadWidthLogicalPx` and MapLibre's own
/// interpolate-outside-stops behaviour.
double _groundTrueWidthAt({
  required String cls,
  required double zoom,
  required RoadWidthTable roadWidths,
  required double overWidthFactor,
}) {
  final base = roadWidths.roadWidthLogicalPx(cls, kMinZoom) * overWidthFactor;
  final zoomSpan = math.pow(2, kMaxZoom - kMinZoom).toDouble();
  final t = ((zoom - kMinZoom) / (kMaxZoom - kMinZoom)).clamp(0.0, 1.0);
  return base + (base * zoomSpan - base) * (math.pow(2, t) - 1);
}

/// Bakes a single top-level `["interpolate", ["linear"], ["zoom"], ...]`
/// over the union of [curves]' own stop zooms ([styleWidthCurveShape]),
/// densified to every integer zoom in [kMinZoom]..[kMaxZoom] when any
/// contributing curve is non-linear — piecewise-linear stops otherwise
/// under- or over-shoot a curved original between them. [outputAt] computes
/// each stop's own output. `null` when no contributing curve has any zoom
/// dependence at all (nothing to bake — the caller falls back to a flat
/// value).
List<Object>? _bakeZoomCurve({
  required Iterable<Object> curves,
  required Object Function(double zoom) outputAt,
}) {
  final zooms = <double>{};
  var needsDensify = false;
  for (final curve in curves) {
    final shape = styleWidthCurveShape(curve);
    zooms.addAll(shape.stopZooms);
    if (!shape.isLinear) needsDensify = true;
  }
  if (zooms.isEmpty) return null;
  if (needsDensify) {
    for (var z = kMinZoom.ceil(); z <= kMaxZoom.floor(); z++) {
      zooms.add(z.toDouble());
    }
  }
  final sortedZooms = zooms.toList()..sort();
  return [
    'interpolate',
    const ['linear'],
    const ['zoom'],
    for (final z in sortedZooms) ...[z, outputAt(z)],
  ];
}

/// Road line layer's paint — see [PatinaLinePaint] and
/// [roadLineWidthExpression].
PatinaLinePaint roadLinePaint(
  Map<String, Map<String, ui.Color>> cellColors,
  List<String> memberOrder, {
  RoadWidthTable roadWidths = const RoadWidthTable(),
  double overWidthFactor = kDefaultPatinaRoadOverWidthFactor,
  Map<String, Object> styleLineWidths = const {},
  PatinaWidthFallbackReporter? onUntranslatableWidth,
}) => (
  lineColor: _layerColorExpression(
    cellColors,
    memberOrder,
    kPatinaRoadLineClasses,
  ),
  lineWidth: roadLineWidthExpression(
    roadWidths: roadWidths,
    overWidthFactor: overWidthFactor,
    styleLineWidths: styleLineWidths,
    onUntranslatableWidth: onUntranslatableWidth,
  ),
);

/// Waterway line layer's paint — see [PatinaLinePaint]. The live style's
/// own "River" width, baked into a legal top-level zoom curve the same way
/// [roadLineWidthExpression] bakes its per-class one (single class here, so
/// each stop is a plain number, never a `match`) when [styleLineWidths]
/// carries a translatable entry; otherwise the ground-true flat default,
/// [kDefaultRiverStrokeWidthPx] — unlike [roadLinePaint]'s width, never
/// zoom-scaled in the fallback case,
/// so it stays a plain number there, not an interpolate expression.
PatinaLinePaint waterwayLinePaint(
  Map<String, Map<String, ui.Color>> cellColors,
  List<String> memberOrder, {
  double strokeWidthPx = kDefaultRiverStrokeWidthPx,
  double overWidthFactor = kDefaultPatinaRoadOverWidthFactor,
  Map<String, Object> styleLineWidths = const {},
  PatinaWidthFallbackReporter? onUntranslatableWidth,
}) {
  final fallback = strokeWidthPx * overWidthFactor;
  final raw = styleLineWidths[kPatinaWaterwayWidthLayerId];
  Object lineWidth = fallback;
  if (raw != null) {
    final unsupported = unsupportedWidthTokens(raw);
    if (unsupported.isNotEmpty) {
      onUntranslatableWidth?.call(kPatinaWaterwayWidthLayerId, unsupported);
    } else {
      double valueAt(double zoom) =>
          evaluateStyleWidthExpression(raw, zoom: zoom, classString: 'river') *
          overWidthFactor;
      lineWidth =
          _bakeZoomCurve(curves: [raw], outputAt: valueAt) ??
          valueAt(kMinZoom); // no zoom dependence at all: one flat number
    }
  }
  return (
    lineColor: _layerColorExpression(
      cellColors,
      memberOrder,
      kPatinaWaterwayLineClasses,
    ),
    lineWidth: lineWidth,
  );
}

/// Builds one layer's outer `["match", ["id"], ...]`: [memberOrder] is the
/// shard's own ordered member cellId list (`shard_geojson.dart`'s
/// `assembleShardGeoJson` input order), so a cellId's position in it is
/// exactly the string label that function stamped onto the member's
/// features as their GeoJSON `id`. A member missing from [cellColors]
/// (un-crusted — see `patina_vector_overlay_provider.dart`'s
/// `_resolvePaint`) is skipped outright rather than shifting every later
/// member's own index down, which is what keeps a live recolour from
/// relabelling an untouched member.
List<Object> _layerColorExpression(
  Map<String, Map<String, ui.Color>> cellColors,
  List<String> memberOrder,
  Set<String> layerClasses,
) {
  final arms = <Object>[];
  for (var i = 0; i < memberOrder.length; i++) {
    final classColors = cellColors[memberOrder[i]];
    if (classColors == null) continue;
    arms
      ..add(i.toString())
      ..add(_classMatchExpression(classColors, layerClasses));
  }
  return [
    'match',
    ['id'],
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
