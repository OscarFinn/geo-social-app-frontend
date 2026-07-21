import 'dart:math';

/// Default cluster absorption radius in *screen pixels*. A seed claims every
/// unclaimed point within this many pixels (converted to metres at the current
/// zoom). Smaller ⇒ more, tighter clusters at every zoom. Tunable.
const double kClusterPx = 72;

const double _earthCircumference = 40075016.686;

/// Web Mercator ground resolution: metres covered by one screen pixel at [zoom]
/// and [latDeg]. Mirrors the 256-tile constant in `geo_utils.dart`, which the
/// map's pin-limiter has already validated against real-world distance.
double metresPerPixel(double zoom, double latDeg) =>
    _earthCircumference * cos(latDeg * pi / 180) / (256 * pow(2, zoom));

/// Converts a pixel absorption radius into metres at [zoom]/[latDeg] — the
/// radius the kd-tree queries with for the greedy pass.
double absorptionRadiusMetres(double pixels, double zoom, double latDeg) =>
    pixels * metresPerPixel(zoom, latDeg);

// ── Camera zoom range ─────────────────────────────────────────────────────────
//
// The app is about a local area (500 m readable disc, ~5 km discovery), not the
// world, so the camera is clamped to a tight range. At kMinZoom the full
// discovery extent fits one phone screen; below it seeds pack closer than
// kClusterPx and markers overlap. Above kMaxZoom the absorption radius drops
// below ~8 m — finer than has product value at 500 m scale.

/// Lowest camera zoom; the natural zoom-out endpoint (whole disc is one cluster).
const double kMinZoom = 13.5;

/// Highest camera zoom.
const double kMaxZoom = 22.0;

/// Initial camera zoom — pinned to [kMinZoom] so the camera, the bin seed, and
/// the [MinMaxZoomPreference] clamp can't drift apart.
const double kInitialZoom = kMinZoom;

// ── Camera distance ────────────────────────────────────────────────────────────

/// MapLibre GL-JS's camera-to-centre-distance factor (`tan(fov/2) = 1/3`).
/// Calibratable: native MapLibre's FOV may not match the JS renderer exactly,
/// so this is tuned against the on-device HUD readout rather than derived.
const double kCameraToCenterFactor = 1.5;

/// Reference logical viewport height (px) the cluster bin model is pinned to
/// (see [effectiveDistanceMetres]), so cluster grain is device-invariant: a
/// taller phone screen shows more world at a given zoom, not coarser
/// clusters. The reference device's own logical map height — chosen so
/// [effectiveDistanceMetres] matches the calibrated on-device HUD readout
/// (~975 m at z17/lat 51.5). Tunable.
const double kReferenceViewportHeightPx = 874.0;

/// Default latitude for [effectiveDistanceMetres] before a real camera
/// latitude is available — e.g. seeding `ClusterBinNotifier`'s initial state,
/// or the debug HUD before the first GPS fix. [kClusterBinBoundariesMetres]
/// is generated from pure metre tunables now, so unlike its old hand-seeded
/// form this constant no longer influences the table itself.
const double kClusterBinReferenceLatDeg = 51.5;

/// Physical camera-to-target distance in metres — how far MapLibre's 3D
/// camera sits from the point the map is centred on, at [viewportHeightPx].
/// The debug HUD's `dist` readout; the cluster bin model uses
/// [effectiveDistanceMetres] instead, which is deliberately not this value.
double cameraDistanceMetres({
  required double zoom,
  required double latDeg,
  required double viewportHeightPx,
}) => kCameraToCenterFactor * viewportHeightPx * metresPerPixel(zoom, latDeg);

/// Effective camera distance in metres — what the cluster bin model keys on.
/// Multiplies by the fixed [kReferenceViewportHeightPx] rather than the
/// device's actual viewport height, so cluster grain is device-invariant,
/// then scales by [viewportRatio]: how much of the device's own full map
/// window is currently shown (1.0 for a fullscreen map; smaller for a
/// compact view, e.g. a drill-in panel covering part of the screen).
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
//
// A bin buckets [effectiveDistanceMetres] rather than a raw zoom level, so the
// boundaries are metres a human can read and hand-tune. The table itself is
// generated, not hand-edited: [kClusterBinMaxMetres], [kClusterBinMinMetres],
// and [kClusterBinRatio] are the only tunables — retuning cluster grain means
// moving one or two numbers there, never touching the table.
// binForDistance adds hysteresis so a camera wobbling near a boundary doesn't
// chatter between bins. Once resolved to a bin, absorptionRadiusForBin turns
// it into metres straight from the bin's own boundary — no zoom lookup — so
// consecutive bins relate by exactly [kClusterBinRatio].

/// Lowest bin: the integer floor of [kMinZoom].
const int kMinZoomBin = 13;

/// Furthest (coarsest) boundary in metres. Together with
/// [kClusterBinMinMetres] and [kClusterBinRatio], the sole tunables
/// [kClusterBinBoundariesMetres] is generated from — retune cluster grain by
/// changing these, never the generated table.
const double kClusterBinMaxMetres = 4000.0;

/// Nearest (finest) boundary in metres — see [kClusterBinMaxMetres].
const double kClusterBinMinMetres = 62.5;

/// Ratio between consecutive boundaries — see [kClusterBinMaxMetres].
const double kClusterBinRatio = 2.0;

/// Generates a descending boundary table from [maxMetres] down to and
/// including [minMetres], each step dividing the previous by [ratio]. The
/// stop condition tolerates floating-point drift accumulated over repeated
/// division, so the [minMetres] endpoint is always included even when the
/// last division lands a hair short of it.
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
/// [kClusterBinMaxMetres] to [kClusterBinMinMetres] by [kClusterBinRatio] —
/// see the "Cluster bins" note above. Generated, not hand-edited: retune by
/// changing the three constants above, never this list directly.
final List<double> kClusterBinBoundariesMetres = generateBinBoundaries(
  maxMetres: kClusterBinMaxMetres,
  minMetres: kClusterBinMinMetres,
);

/// Highest bin — derived from [kClusterBinBoundariesMetres]'s length so it
/// always matches the generated grain count instead of needing to be kept in
/// sync by hand.
final int kMaxZoomBin = kMinZoomBin + kClusterBinBoundariesMetres.length;

/// Fractional tolerance band around a boundary a crossing must clear before
/// the bin flips — camera wobble within the band keeps the previous bin.
/// Tunable.
const double kClusterBinHysteresisTolerance = 0.05;

/// Maps an effective distance [dEff] (see [effectiveDistanceMetres]) to a
/// cluster bin. With [previousBin] null, returns the bin [dEff] falls into
/// with no hysteresis — used to seed initial state. Otherwise applies
/// hysteresis against [previousBin]: [dEff] must clear the boundary adjacent
/// to [previousBin], in the direction of travel, by [hysteresisTolerance]
/// before the bin flips — so a camera wobbling near a boundary doesn't
/// chatter, and flipping back requires re-crossing that same boundary the
/// other way. [boundariesMetres] defaults to null, resolving to the
/// production table [kClusterBinBoundariesMetres] (now generated, so it can't
/// be a compile-time default value); [hysteresisTolerance] defaults to
/// [kClusterBinHysteresisTolerance]. Callers — tests included — can pass
/// either explicitly to pin their own values instead of coupling to tuning
/// changes.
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

/// Absorption radius in metres for [bin] — a fixed pixel budget ([pixels])
/// converted to metres via the bin's own geometric-midpoint distance rather
/// than a zoom lookup, so consecutive bins relate by exactly [ratio].
/// Latitude no longer enters here: it already folds into bin selection
/// through [effectiveDistanceMetres]'s `cos(lat)` term, so applying it again
/// to the radius would double-count it. [boundariesMetres] defaults to null,
/// resolving to the production table [kClusterBinBoundariesMetres] (mirroring
/// [binForDistance]'s pattern); [ratio], [pixels], [cameraToCenterFactor], and
/// [referenceViewportHeightPx] default to their production constants.
/// Callers — tests included — can pass any of these explicitly to pin their
/// own values instead of coupling to tuning changes.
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
  // The coarsest bin has no upper boundary in the table to take a midpoint
  // of, so it extrapolates one step past boundaries.first instead.
  final repDistance = index < 0
      ? boundaries.first * sqrtRatio
      : boundaries[index] / sqrtRatio;
  return pixels *
      repDistance /
      (cameraToCenterFactor * referenceViewportHeightPx);
}

// ── Cluster marker sizing ─────────────────────────────────────────────────────

/// Minimum drawn radius in pixels for a standalone cluster marker (count == 1).
const double kClusterMinRadiusPx = 10.0;
