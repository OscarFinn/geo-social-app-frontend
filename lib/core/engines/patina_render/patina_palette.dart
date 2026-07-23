/// Patina paint resolution: the per-stratum gate+ramp tables and the
/// original-sRGB base palette they fall back to below gate. Ramps are
/// authored in OKLCH ([oklch.dart]) and converted to sRGB once here, at the
/// paint boundary — nothing downstream of [PatinaPalette.resolveCellPaint]
/// touches OKLCH again.
library;

import 'dart:ui' as ui;

import 'package:geo_social/core/engines/patina_render/oklch.dart';

/// One ramp stop: the patina level (u8, 0-255) at which the ramp passes
/// through [color] exactly.
class PatinaRampStop {
  const PatinaRampStop(this.patina, this.color);

  final int patina;
  final OklchColor color;
}

/// An ordered set of OKLCH stops, evaluated by piecewise [lerpOklch]
/// between the two stops bracketing a given patina value. Clamps to the
/// first/last stop's colour outside the authored range.
class PatinaRamp {
  const PatinaRamp(this.stops);

  final List<PatinaRampStop> stops;

  OklchColor colorAt(int patina) {
    if (stops.length == 1 || patina <= stops.first.patina) {
      return stops.first.color;
    }
    if (patina >= stops.last.patina) return stops.last.color;
    for (var i = 0; i < stops.length - 1; i++) {
      final lo = stops[i];
      final hi = stops[i + 1];
      if (patina <= hi.patina) {
        final t = (patina - lo.patina) / (hi.patina - lo.patina);
        return lerpOklch(lo.color, hi.color, t);
      }
    }
    return stops
        .last
        .color; // unreachable — patina < last.patina is caught above
  }
}

/// A stratum's resolved paint: either ramped to a concrete sRGB [color], or
/// [OriginalPaint] — a marker carrying no colour, meaning "paint each
/// feature in this stratum with its own basemap-original colour", looked up
/// per feature from [PatinaPalette.baseColors] by whoever walks the scene.
/// Modelled as a sealed type (not a nullable colour) so a below-gate
/// stratum can't be mistaken for "no colour resolved yet".
sealed class StrataPaint {
  const StrataPaint();
}

class RampedPaint extends StrataPaint {
  const RampedPaint(this.color);
  final ui.Color color;
}

class OriginalPaint extends StrataPaint {
  const OriginalPaint();
}

/// One cell's resolved paint, one entry per stratum in the ground → roads →
/// buildings claim order, plus [groundClassColors] for the grass/wood/
/// cemetery ground-class polygons painted on top of the flat [ground] fill.
/// Ground and water have no gate — always ramped — while roads and
/// buildings resolve to [OriginalPaint] below their gate.
class CellPaint {
  const CellPaint({
    required this.ground,
    required this.groundClassColors,
    required this.water,
    required this.road,
    required this.building,
  });

  final ui.Color ground;

  /// Per-class variant of [ground] for `groundPolygonsByClass` features
  /// (see `tile_features.dart`) — one entry per key in
  /// [PatinaPalette.groundClassOffsets], resolved by
  /// [PatinaPalette.resolveCellPaint].
  final Map<String, ui.Color> groundClassColors;
  final ui.Color water;
  final StrataPaint road;
  final StrataPaint building;
}

/// Patina level (u8) at and above which the roads stratum ramps instead of
/// repainting in its original colour. Device-tuning seed, not a contract —
/// see `docs/patina-far-cells-plan.md`.
const int kPatinaRoadGate = 90;

/// Patina level (u8) at and above which the buildings stratum ramps.
/// Above [kPatinaRoadGate] — buildings are the last stratum to turn.
const int kPatinaBuildingGate = 170;

/// Every feature-class key [kDefaultBaseColors] (and so
/// [PatinaPalette.baseColors] by default) carries a colour for — the
/// classification buckets [tile_features.dart] produces. Exported so tests
/// and future classification additions can check completeness without
/// hand-copying the key list.
const List<String> kBaseColorClasses = [
  'background',
  'grass',
  'wood',
  'cemetery',
  'water',
  'river',
  'bridge',
  'pier',
  'building',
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
];

// The basemap style's original sRGB colours, converted by hand from the
// live MapTiler style's hsl() values (see docs/patina-far-cells-plan.md) —
// precomputed rather than converted at runtime so these stay compile-time
// constants. Road classes motorway/trunk/primary/secondary/tertiary/minor/
// service all share one style colour ('road'); path, path_pedestrian and
// rail each have their own.
const ui.Color _kBackgroundColor = ui.Color(0xFFE4C2AF); // hsl(22,50%,79%)
const ui.Color _kGrassColor = ui.Color(0xFFE8A58D); // hsl(16,66%,73%)
const ui.Color _kWoodColor = ui.Color(0xFFE19C89); // hsl(13,59%,71%)
const ui.Color _kCemeteryColor = ui.Color(0xFFDCB9AD); // hsl(15,40%,77%)
const ui.Color _kWaterColor = ui.Color(0xFFD38D95); // hsl(353,44%,69%)
const ui.Color _kRiverColor = ui.Color(0xFFD6AC9F); // hsl(15,40%,73%)
const ui.Color _kBridgeColor = ui.Color(0xFFDF9586); // hsl(10,58%,70%)
const ui.Color _kPierColor = ui.Color(0xFFE3A292); // hsl(12,59%,73%)
const ui.Color _kBuildingColor = ui.Color(0xFFE3A292); // hsl(12,59%,73%)
const ui.Color _kRoadColor = ui.Color(0xFFD69595); // hsl(0,44%,71%)
const ui.Color _kRailColor = ui.Color(0xFFD9B3A6); // hsl(15,40%,75%)
const ui.Color _kPathColor = ui.Color(0xFFEAAE99); // hsl(15,66%,76%)
const ui.Color _kPathPedestrianColor = ui.Color(0xFFDDBCB0); // hsl(15,40%,78%)

/// Production default base palette — every classified feature class mapped
/// to the basemap's own original colour. Constructor-injectable via
/// [PatinaPalette.baseColors]; tests pin their own map rather than coupling
/// to these.
const Map<String, ui.Color> kDefaultBaseColors = {
  'background': _kBackgroundColor,
  'grass': _kGrassColor,
  'wood': _kWoodColor,
  'cemetery': _kCemeteryColor,
  'water': _kWaterColor,
  'river': _kRiverColor,
  'bridge': _kBridgeColor,
  'pier': _kPierColor,
  'building': _kBuildingColor,
  'motorway': _kRoadColor,
  'trunk': _kRoadColor,
  'primary': _kRoadColor,
  'secondary': _kRoadColor,
  'tertiary': _kRoadColor,
  'minor': _kRoadColor,
  'service': _kRoadColor,
  'path': _kPathColor,
  'path_pedestrian': _kPathPedestrianColor,
  'rail': _kRailColor,
};

// Production seed ramps — plausible pale-yellow -> pale-green -> muted-
// verdigris-teal journeys. Ground and water stay capped muted (low
// chroma); roads and buildings run to a vibrant green-teal ceiling
// (hue ~170-185, high chroma), buildings the most vibrant of the two.
// Structure matters here, not the exact numbers — Oscar retunes these on
// device.
const PatinaRamp kDefaultGroundRamp = PatinaRamp([
  PatinaRampStop(0, OklchColor(l: 0.92, c: 0.045, h: 95)),
  PatinaRampStop(128, OklchColor(l: 0.86, c: 0.07, h: 135)),
  PatinaRampStop(255, OklchColor(l: 0.78, c: 0.09, h: 175)),
]);

// Seeded to kDefaultGroundRamp's own values (a separate table, not the same
// instance) so it can diverge later without a structural change.
const PatinaRamp kDefaultWaterRamp = PatinaRamp([
  PatinaRampStop(0, OklchColor(l: 0.92, c: 0.045, h: 95)),
  PatinaRampStop(128, OklchColor(l: 0.86, c: 0.07, h: 135)),
  PatinaRampStop(255, OklchColor(l: 0.78, c: 0.09, h: 175)),
]);

const PatinaRamp kDefaultRoadsRamp = PatinaRamp([
  PatinaRampStop(kPatinaRoadGate, OklchColor(l: 0.72, c: 0.13, h: 150)),
  PatinaRampStop(255, OklchColor(l: 0.62, c: 0.19, h: 178)),
]);

const PatinaRamp kDefaultBuildingsRamp = PatinaRamp([
  PatinaRampStop(kPatinaBuildingGate, OklchColor(l: 0.68, c: 0.15, h: 155)),
  PatinaRampStop(255, OklchColor(l: 0.58, c: 0.21, h: 182)),
]);

/// Production default ground-class offsets: grass/wood/cemetery each read
/// as a slightly deeper, greener variant of the cell's own ground colour
/// rather than losing their footprint into the flat ground fill. Seeds —
/// Oscar retunes these on device.
const Map<String, OklchOffset> kDefaultGroundClassOffsets = {
  'grass': OklchOffset(deltaL: -0.04, deltaC: 0.015),
  'wood': OklchOffset(deltaL: -0.07, deltaC: 0.02),
  'cemetery': OklchOffset(deltaL: -0.03),
};

/// The compositor's paint tunables: one OKLCH [PatinaRamp] per stratum,
/// the two gates roads/buildings resolve against, the per-ground-class
/// [groundClassOffsets], and the basemap's original-colour table below-gate
/// strata repaint in. Every field is constructor-settable with a
/// production default — retuning any of them (ramps, gates, offsets, base
/// colours) breaks zero tests.
class PatinaPalette {
  const PatinaPalette({
    this.ground = kDefaultGroundRamp,
    this.water = kDefaultWaterRamp,
    this.roads = kDefaultRoadsRamp,
    this.buildings = kDefaultBuildingsRamp,
    this.roadGate = kPatinaRoadGate,
    this.buildingGate = kPatinaBuildingGate,
    this.groundClassOffsets = kDefaultGroundClassOffsets,
    this.baseColors = kDefaultBaseColors,
  });

  final PatinaRamp ground;
  final PatinaRamp water;
  final PatinaRamp roads;
  final PatinaRamp buildings;
  final int roadGate;
  final int buildingGate;

  /// Per-ground-class OKLCH offset from the cell's own resolved ground
  /// colour — keyed by the same bucket names as `groundPolygonsByClass`
  /// (see `tile_features.dart`). Applied in [resolveCellPaint] before sRGB
  /// conversion, so a class without an entry here simply has no
  /// [CellPaint.groundClassColors] entry and stays inside the flat ground
  /// fill.
  final Map<String, OklchOffset> groundClassOffsets;

  /// Original basemap sRGB colour per classified feature class — see
  /// [kBaseColorClasses] for the full key set. Consulted by the scene
  /// walker for any stratum [resolveCellPaint] resolved to [OriginalPaint].
  final Map<String, ui.Color> baseColors;

  /// Resolves [patina] to this cell's per-stratum paint. Ground and water
  /// always ramp; roads and buildings ramp only at or above their gate,
  /// otherwise resolve to [OriginalPaint] (see that type's doc for how the
  /// actual original colour gets applied). Each [groundClassOffsets] entry
  /// shifts the same resolved ground OKLCH before it, too, goes through
  /// sRGB conversion.
  CellPaint resolveCellPaint(int patina) {
    final groundOklch = ground.colorAt(patina);
    return CellPaint(
      ground: oklchToSrgb(groundOklch),
      groundClassColors: {
        for (final entry in groundClassOffsets.entries)
          entry.key: oklchToSrgb(applyOklchOffset(groundOklch, entry.value)),
      },
      water: oklchToSrgb(water.colorAt(patina)),
      road: patina >= roadGate
          ? RampedPaint(oklchToSrgb(roads.colorAt(patina)))
          : const OriginalPaint(),
      building: patina >= buildingGate
          ? RampedPaint(oklchToSrgb(buildings.colorAt(patina)))
          : const OriginalPaint(),
    );
  }
}
