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

// ── Zoom bins ─────────────────────────────────────────────────────────────────
//
// The bin *is* the integer zoom value (bin 16 means z ∈ [16, 17)). Each bin uses
// its midpoint zoom to compute a single fixed absorption radius in metres,
// keeping merge-tightness error symmetric across the bin. Because every reachable
// zoom falls in an interior bin and consecutive bins halve the metre radius,
// post-recluster seeds stay 32–128 px apart at every zoom the camera can reach.

/// Lowest bin: the integer floor of [kMinZoom].
const int kMinZoomBin = 13;

/// Highest bin. Spans [21, 22] so no zero-width bin exists at exactly [kMaxZoom].
const int kMaxZoomBin = 21;

/// Maps a raw map zoom level to a bin, clamped to the camera's reachable range.
/// The map screen passes this to [clustersProvider] as its family key.
int zoomBin(double zoom) => zoom.floor().clamp(kMinZoomBin, kMaxZoomBin);

/// Absorption radius in metres for [bin] at [latDeg], using the bin's midpoint
/// zoom so the radius is constant within the bin.
double absorptionRadiusForBin(int bin, double latDeg) {
  assert(bin >= kMinZoomBin && bin <= kMaxZoomBin);
  return absorptionRadiusMetres(kClusterPx, bin + 0.5, latDeg);
}

// ── Cluster marker sizing ─────────────────────────────────────────────────────

/// Minimum drawn radius in pixels for a standalone cluster marker (count == 1).
const double kClusterMinRadiusPx = 10.0;
