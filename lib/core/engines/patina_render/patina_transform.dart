/// Patina colour resolution: a per-feature OKLCH transform of the basemap's
/// own colour (see the "transform model" contract in
/// `docs/patina-far-cells-plan.md`), never a lookup that replaces it —
/// detail contrasts wherever the original map contrasts. Every classified
/// feature class's own original colour ([kDefaultBaseColors]) runs through
/// [PatinaTransform.transform] at the cell's own patina level; there is no
/// binary original/ramped switch anywhere.
library;

import 'dart:ui' as ui;

import 'package:geo_social/core/engines/patina_render/oklch.dart';

/// One stop in a piecewise-linear curve keyed by lightness — `l` 0-1,
/// `value` whatever the curve represents (hue degrees or chroma).
typedef LightnessCurveStop = ({double l, double value});

/// A piecewise-linear curve over lightness, evaluated between the two
/// stops bracketing a given `l`. Clamps to the first/last stop's value
/// outside the authored range.
class LightnessCurve {
  const LightnessCurve(this.stops);

  final List<LightnessCurveStop> stops;

  double valueAt(double l) {
    if (stops.length == 1 || l <= stops.first.l) return stops.first.value;
    if (l >= stops.last.l) return stops.last.value;
    for (var i = 0; i < stops.length - 1; i++) {
      final lo = stops[i];
      final hi = stops[i + 1];
      if (l <= hi.l) {
        final t = (l - lo.l) / (hi.l - lo.l);
        return lo.value + (hi.value - lo.value) * t;
      }
    }
    return stops.last.value; // unreachable — l < stops.last.l is caught above
  }
}

/// The three vertical strata a claimed cell's geometry paints in — ground →
/// roads → buildings — each gated by its own onset (see
/// [PatinaTransform.groundOnset]/[PatinaTransform.roadOnset]/
/// [PatinaTransform.buildingOnset]).
enum PatinaStratum { ground, road, building }

/// Every classified feature class (see `tile_features.dart`) mapped to the
/// stratum whose onset gates its transform — the single source of truth
/// tying a class's original colour ([kDefaultBaseColors]) to the stratum it
/// transforms under, so the two tables can't drift apart. [kBaseColorClasses]
/// is derived from this map's keys rather than hand-copied.
const Map<String, PatinaStratum> kClassStrata = {
  'background': PatinaStratum.ground,
  'grass': PatinaStratum.ground,
  'wood': PatinaStratum.ground,
  'cemetery': PatinaStratum.ground,
  'water': PatinaStratum.ground,
  'river': PatinaStratum.ground,
  'motorway': PatinaStratum.road,
  'trunk': PatinaStratum.road,
  'primary': PatinaStratum.road,
  'secondary': PatinaStratum.road,
  'tertiary': PatinaStratum.road,
  'minor': PatinaStratum.road,
  'service': PatinaStratum.road,
  'rail': PatinaStratum.road,
  'bridge': PatinaStratum.road,
  'pier': PatinaStratum.road,
  'path': PatinaStratum.road,
  'path_pedestrian': PatinaStratum.road,
  'building': PatinaStratum.building,
};

/// Every class [kClassStrata] (and so [kDefaultBaseColors]) carries a
/// colour for — derived from [kClassStrata]'s own keys so the two tables
/// can't drift apart. Exported so tests and future classification additions
/// can check completeness without hand-copying the key list.
final List<String> kBaseColorClasses = kClassStrata.keys.toList();

/// Patina level (u8) at and above which the ground stratum (background/
/// landcover/landuse/water) starts transforming — `0`: ground transforms
/// from the very first claimed patina level.
const int kPatinaGroundOnset = 0;

/// Patina level (u8) at and above which the road stratum starts
/// transforming. Device-tuning seed, not a contract — see
/// `docs/patina-far-cells-plan.md`.
const int kPatinaRoadOnset = 80;

/// Patina level (u8) at and above which the building stratum starts
/// transforming. Above [kPatinaRoadOnset] — buildings are the last stratum
/// to turn.
const int kPatinaBuildingOnset = 140;

// The basemap style's original sRGB colours, converted by hand from the
// live MapTiler style's hsl() values (see docs/patina-far-cells-plan.md) —
// precomputed rather than converted at runtime so these stay compile-time
// constants. Road classes motorway/trunk/primary/secondary/tertiary/minor/
// service all share one style colour ('road'); path, path_pedestrian and
// rail each have their own.
const ui.Color _kBackgroundColor = ui.Color(0xFFF2C5A1); // hsl(27,76%,79%)
const ui.Color _kGrassColor = ui.Color(0xFFFFA880); // hsl(19,100%,75%)
const ui.Color _kWoodColor = ui.Color(0xFFFA9E80); // hsl(15,92%,74%)
const ui.Color _kCemeteryColor = ui.Color(0xFFF4B894); // hsl(22,82%,77%)
const ui.Color _kWaterColor = ui.Color(0xFFE58F80); // hsl(9,66%,70%)
const ui.Color _kRiverColor = ui.Color(0xFFE58F80); // hsl(9,66%,70%)
const ui.Color _kBridgeColor = ui.Color(0xFFF2C5A1); // hsl(27,76%,79%)
const ui.Color _kPierColor = ui.Color(0xFFF4927C); // hsl(11,84%,72%)
const ui.Color _kBuildingColor = ui.Color(0xFFFBA07E); // hsl(16,94%,74%)
const ui.Color _kRoadColor = ui.Color(0xFFF79473); // hsl(15,89%,71%)
const ui.Color _kRailColor = ui.Color(0xFFF78C6E); // hsl(13,89%,70%)
const ui.Color _kPathColor = ui.Color(0xFFF4997B); // hsl(15,85%,72%)
const ui.Color _kPathPedestrianColor = ui.Color(0xFFF4997B); // hsl(15,85%,72%)

/// Production default base palette — every classified feature class mapped
/// to the basemap's own original colour. The runtime style loader (a later
/// lot) replaces this with colours read from the live `style.json`; this
/// table stays as its offline fallback.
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

/// Production default hue-by-lightness curve: dark originals land near a
/// deep blue-green, midtones a bright verdigris, light originals a pale
/// green.
const LightnessCurve kDefaultHueByLightness = LightnessCurve([
  (l: 0.73, value: 270.0),
  (l: 0.79, value: 220.0),
  (l: 0.84, value: 140.0),
]);

/// Production default chroma-by-lightness curve: midtone peak, pale at the
/// light end, deep-but-restrained at the dark end.
const LightnessCurve kDefaultChromaByLightness = LightnessCurve([
  (l: 0.73, value: 0.11),
  (l: 0.79, value: 0.14),
  (l: 0.84, value: 0.08),
]);

/// Production default hue-contrast gain: sits slightly above 1 so hue
/// distinctions the original map already carries read a touch stronger
/// once transformed.
const double kDefaultHueContrastGain = 3.0;

/// Production default lightness remap: identity — the original's lightness
/// passes through untouched. Reshape (monotonic stops only, or classes swap
/// tonal order) to darken the claimed world or stretch its tonal range.
const LightnessCurve kDefaultLightnessByLightness = LightnessCurve([
  (l: 0.0, value: 0.0),
  (l: 0.80, value: 1.0),
]);

/// The compositor's colour tunables: the hue/chroma-by-lightness curves,
/// [hueContrastGain], an optional [referenceHueDeg] override, and the
/// per-stratum onsets [transform]'s blend strength ramps up from. Every
/// field is constructor-settable with a production default — retuning any
/// of them breaks zero tests.
class PatinaTransform {
  const PatinaTransform({
    this.hueByLightness = kDefaultHueByLightness,
    this.chromaByLightness = kDefaultChromaByLightness,
    this.lightnessByLightness = kDefaultLightnessByLightness,
    this.hueContrastGain = kDefaultHueContrastGain,
    this.referenceHueDeg,
    this.groundOnset = kPatinaGroundOnset,
    this.roadOnset = kPatinaRoadOnset,
    this.buildingOnset = kPatinaBuildingOnset,
  });

  final LightnessCurve lightnessByLightness;
  final LightnessCurve hueByLightness;
  final LightnessCurve chromaByLightness;
  final double hueContrastGain;

  /// Overrides the reference hue every [transform]/[resolveCellPaint] call
  /// would otherwise be given (in production, the loaded style's own
  /// background hue) — `null` defers to whichever value the call site
  /// supplies.
  final double? referenceHueDeg;

  final int groundOnset;
  final int roadOnset;
  final int buildingOnset;

  int _onsetFor(PatinaStratum stratum) => switch (stratum) {
    PatinaStratum.ground => groundOnset,
    PatinaStratum.road => roadOnset,
    PatinaStratum.building => buildingOnset,
  };

  /// Transforms [original] toward this cell's patina target and blends the
  /// two by how far [patina] sits past [onset] (`0` at or below it, fully
  /// blended at `255`):
  ///
  /// - Lightness is preserved from [original] — the identity carrier.
  /// - Target hue is [hueByLightness] at that lightness, plus
  ///   [hueContrastGain] times [original]'s own shortest-arc deviation from
  ///   the reference hue (this instance's own [referenceHueDeg] override if
  ///   set, otherwise the [referenceHueDeg] passed here).
  /// - Target chroma is [chromaByLightness] at that lightness.
  ///
  /// At or below [onset] this returns [original] untouched (strength `0`) —
  /// there is no separate "original" code path, just the zero-strength end
  /// of this same blend.
  ui.Color transform(
    ui.Color original, {
    required int patina,
    required int onset,
    required double referenceHueDeg,
  }) {
    final originalOklch = srgbToOklch(original);
    final reference = this.referenceHueDeg ?? referenceHueDeg;
    final target = OklchColor(
      l: lightnessByLightness.valueAt(originalOklch.l),
      c: chromaByLightness.valueAt(originalOklch.l),
      h:
          hueByLightness.valueAt(originalOklch.l) +
          hueContrastGain * shortestArcDelta(originalOklch.h, reference),
    );
    final strength = patina <= onset
        ? 0.0
        : ((patina - onset) / (255 - onset)).clamp(0.0, 1.0);
    return oklchToSrgb(lerpOklch(originalOklch, target, strength));
  }

  /// Resolves every class in [originals] to its own transformed colour at
  /// [patina] — each class's stratum (see [kClassStrata]) supplies the
  /// onset its own [transform] call gates against. A class missing from
  /// [kClassStrata] defaults to the ground stratum (onset `0`).
  Map<String, ui.Color> resolveCellPaint(
    int patina, {
    required Map<String, ui.Color> originals,
    required double referenceHueDeg,
  }) => {
    for (final entry in originals.entries)
      entry.key: transform(
        entry.value,
        patina: patina,
        onset: _onsetFor(kClassStrata[entry.key] ?? PatinaStratum.ground),
        referenceHueDeg: referenceHueDeg,
      ),
  };
}
