import 'dart:math';

/// Default cluster absorption radius in *screen pixels*. A seed claims every
/// unclaimed point within this many pixels (converted to metres at the current
/// zoom). Smaller ⇒ more, tighter clusters at every zoom. Tunable.
const double kClusterPx = 104;

const double _earthCircumference = 40075016.686;

/// Web Mercator ground resolution: metres covered by one screen pixel at
/// [zoom] and [latDeg]. Uses the same 256-tile constant as `geo_utils.dart`.
double metresPerPixel(double zoom, double latDeg) =>
    _earthCircumference * cos(latDeg * pi / 180) / (256 * pow(2, zoom));

/// Converts a pixel absorption radius into metres at [zoom]/[latDeg] — the
/// radius the kd-tree queries with for the clustering pass.
double absorptionRadiusMetres(double pixels, double zoom, double latDeg) =>
    pixels * metresPerPixel(zoom, latDeg);

// ── Camera zoom range ─────────────────────────────────────────────────────────

/// Lowest camera zoom: the full ~5 km discovery extent fits one phone screen,
/// and the whole disc reads as one cluster. Below it, seeds pack closer than
/// [kClusterPx] and markers overlap.
const double kMinZoom = 14.5;

/// Highest camera zoom. Above it the absorption radius falls below ~8 m, finer
/// than has product value at 500 m scale.
const double kMaxZoom = 22.0;

/// Initial camera zoom, pinned to [kMinZoom] so the camera, the bin seed and
/// the [MinMaxZoomPreference] clamp can't drift apart.
const double kInitialZoom = kMinZoom;

// ── Camera distance ────────────────────────────────────────────────────────────

/// The renderer's camera-to-centre-distance factor (`tan(fov/2) = 1/3`).
/// Tuned against the on-device HUD readout rather than derived. Tunable.
const double kCameraToCenterFactor = 1.5;

/// Reference logical viewport height (px) the cluster bin model is pinned to
/// (see [effectiveDistanceMetres]), keeping cluster grain device-invariant: a
/// taller screen shows more world at a given zoom, not coarser clusters. Set
/// so [effectiveDistanceMetres] matches the calibrated on-device HUD readout
/// (~975 m at z17/lat 51.5). Tunable.
const double kReferenceViewportHeightPx = 874.0;

/// Latitude [effectiveDistanceMetres] falls back to before a real camera
/// latitude is available, e.g. seeding `ClusterBinNotifier` or the debug HUD
/// before the first GPS fix. Does not affect [kClusterBinBoundariesMetres],
/// which is generated from metre tunables.
const double kClusterBinReferenceLatDeg = 51.5;

/// Physical camera-to-target distance in metres at [viewportHeightPx]: how far
/// the renderer's 3D camera sits from the map centre, as shown by the debug
/// HUD's `dist` readout. The cluster bin model keys on
/// [effectiveDistanceMetres] instead.
double cameraDistanceMetres({
  required double zoom,
  required double latDeg,
  required double viewportHeightPx,
}) => kCameraToCenterFactor * viewportHeightPx * metresPerPixel(zoom, latDeg);

/// Effective camera distance in metres, the value the cluster bin model keys
/// on. Uses the fixed [kReferenceViewportHeightPx] rather than the device's
/// actual viewport height, keeping cluster grain device-invariant, then scales
/// by [viewportRatio]: how much of the device's full map window is shown (1.0
/// fullscreen, smaller when a panel covers part of the screen).
double effectiveDistanceMetres({
  required double zoom,
  required double latDeg,
  required double viewportRatio,
}) =>
    kCameraToCenterFactor *
    kReferenceViewportHeightPx *
    metresPerPixel(zoom, latDeg) *
    viewportRatio;

// ── Cluster bins ─────────────────────────────────────────────────────────────

/// Lowest bin: the integer floor of [kMinZoom].
const int kMinZoomBin = 13;

/// Furthest (coarsest) boundary in metres. With [kClusterBinMinMetres] and
/// [kClusterBinRatio], one of the three tunables [kClusterBinBoundariesMetres]
/// is generated from; retune cluster grain here, never in the generated table.
const double kClusterBinMaxMetres = 4000.0;

/// Nearest (finest) boundary in metres — see [kClusterBinMaxMetres].
const double kClusterBinMinMetres = 62.5;

/// Ratio between consecutive boundaries — see [kClusterBinMaxMetres]. Also
/// sets the on-screen cluster density swing within one bin (ratio² between a
/// bin's edges): √2 halves the 4× swing the original 2.0 had.
const double kClusterBinRatio = sqrt2;

/// Generates a descending boundary table from [maxMetres] down to and
/// including [minMetres], each step dividing the previous by [ratio]. The stop
/// condition carries an epsilon so [minMetres] is still included when repeated
/// division lands a hair short of it.
List<double> generateBinBoundaries({
  required double maxMetres,
  required double minMetres,
  double ratio = kClusterBinRatio,
}) {
  const epsilon = 1e-9;
  final boundaries = <double>[];
  var boundary = maxMetres;
  while (boundary >= minMetres * (1 - epsilon)) {
    boundaries.add(boundary);
    boundary /= ratio;
  }
  return boundaries;
}

/// Effective-distance boundaries in metres, descending from
/// [kClusterBinMaxMetres] to [kClusterBinMinMetres] by [kClusterBinRatio].
/// Bins bucket [effectiveDistanceMetres] rather than raw zoom, so boundaries
/// are readable, hand-tunable metres. Generated, not hand-edited.
final List<double> kClusterBinBoundariesMetres = generateBinBoundaries(
  maxMetres: kClusterBinMaxMetres,
  minMetres: kClusterBinMinMetres,
);

/// Highest bin, derived from [kClusterBinBoundariesMetres]'s length so it
/// tracks the generated grain count.
final int kMaxZoomBin = kMinZoomBin + kClusterBinBoundariesMetres.length;

/// Fractional tolerance band around a boundary a crossing must clear before
/// the bin flips; camera wobble within the band keeps the previous bin.
/// Tunable.
const double kClusterBinHysteresisTolerance = 0.05;

/// Maps an effective distance [dEff] (see [effectiveDistanceMetres]) to a
/// cluster bin. With [previousBin] null, returns the bin [dEff] falls into
/// with no hysteresis, for seeding initial state. Otherwise [dEff] must clear
/// the boundary adjacent to [previousBin], in the direction of travel, by
/// [hysteresisTolerance] before the bin flips, so a camera wobbling near a
/// boundary doesn't chatter.
///
/// A null [boundariesMetres] resolves to [kClusterBinBoundariesMetres], which
/// is generated and so can't be a compile-time default. Callers, tests
/// included, can pass either knob explicitly to pin their own values.
int binForDistance(
  double dEff, {
  required int? previousBin,
  List<double>? boundariesMetres,
  double hysteresisTolerance = kClusterBinHysteresisTolerance,
}) {
  final boundaries = boundariesMetres ?? kClusterBinBoundariesMetres;
  var bare = kMinZoomBin;
  for (var i = 0; i < boundaries.length; i++) {
    if (dEff <= boundaries[i]) bare = kMinZoomBin + 1 + i;
  }
  if (previousBin == null || bare == previousBin) return bare;

  final crossingUp = bare > previousBin;
  final edgeBin = crossingUp ? previousBin + 1 : previousBin;
  final edgeIndex = edgeBin - (kMinZoomBin + 1);
  if (edgeIndex < 0 || edgeIndex >= boundaries.length) return bare;

  final boundary = boundaries[edgeIndex];
  final decisive = crossingUp
      ? dEff < boundary * (1 - hysteresisTolerance)
      : dEff > boundary * (1 + hysteresisTolerance);
  return decisive ? bare : previousBin;
}

/// Absorption radius in metres for [bin]: the fixed [pixels] budget converted
/// via the bin's own geometric-midpoint distance rather than a zoom lookup, so
/// consecutive bins relate by exactly [ratio]. Latitude is absent because it
/// already folds into bin selection through [effectiveDistanceMetres]'s
/// `cos(lat)` term.
///
/// A null [boundariesMetres] resolves to [kClusterBinBoundariesMetres];
/// callers, tests included, can pass any knob explicitly to pin their own
/// values.
double absorptionRadiusForBin(
  int bin, {
  List<double>? boundariesMetres,
  double ratio = kClusterBinRatio,
  double pixels = kClusterPx,
  double cameraToCenterFactor = kCameraToCenterFactor,
  double referenceViewportHeightPx = kReferenceViewportHeightPx,
}) {
  final boundaries = boundariesMetres ?? kClusterBinBoundariesMetres;
  assert(bin >= kMinZoomBin && bin <= kMinZoomBin + boundaries.length);
  final index = bin - (kMinZoomBin + 1);
  final sqrtRatio = sqrt(ratio);
  // The coarsest bin has no upper boundary to take a midpoint of, so its
  // representative distance is extrapolated one step past boundaries.first.
  final repDistance = index < 0
      ? boundaries.first * sqrtRatio
      : boundaries[index] / sqrtRatio;
  return pixels *
      repDistance /
      (cameraToCenterFactor * referenceViewportHeightPx);
}

// ── Subdivision ──────────────────────────────────────────────────────────────

/// How much finer a cell's subdivision is than the cell's own reach — smaller
/// ⇒ fewer, wider sub-cells. Tunable.
const double kSubdivisionDivisor = 1.5;

/// Floor under any subdivision radius — the finest browse grain, derived
/// from the bin table so retuning carries it along.
final double kSubdivisionFloorMetres = absorptionRadiusForBin(kMaxZoomBin);

/// The radius a cell subdivides at: [spreadMetres] ÷ [divisor], floored at
/// [floorMetres]. One rule for every layer.
double subdivisionRadiusMetres(
  double spreadMetres, {
  required double divisor,
  required double floorMetres,
}) => max(spreadMetres / divisor, floorMetres);

// ── Hull simplification ───────────────────────────────────────────────────────

/// Vertex count a cluster hull is simplified down to before it leaves the
/// clusterer. Tunable.
const int kHullSimplifyTargetPoints = 12;

/// Most of the hull's own area one removal may add. Caps how far a pair of
/// near-parallel edges can shoot out to meet, which is what would otherwise
/// blow a long thin hull's pointed ends far past its members. Tunable.
const double kHullSimplifyMaxAddedAreaFrac = 0.02;

// ── Cluster marker sizing ─────────────────────────────────────────────────────

/// Minimum drawn radius in pixels for a standalone cluster marker (count == 1).
const double kClusterMinRadiusPx = 10.0;
