import 'dart:math';

/// Default cluster absorption radius in *screen pixels*. A seed claims every
/// unclaimed point within this many pixels (converted to metres at the current
/// zoom). Tunable; ~64 px is the starting point from the plan.
const double kClusterPx = 64;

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

// ── Zoom bins ─────────────────────────────────────────────────────────────────
//
// Bin boundaries mirror resolutionForZoom in h3_utils.dart (16/17/18/19/20).
// Each bin uses the midpoint zoom to compute a single fixed absorption radius
// in metres, keeping merge-tightness error symmetric across the bin.
// Midpoints are placeholders — tune after seeing the app running.

const _kBinCount = 6;
const _kBinMidZooms = [15.0, 16.5, 17.5, 18.5, 19.5, 20.5];

/// Maps a raw map zoom level to a bin index (0–5).
/// The map screen passes this to [clustersProvider] as its family key.
int zoomBin(double zoom) {
  if (zoom < 16) return 0;
  if (zoom < 17) return 1;
  if (zoom < 18) return 2;
  if (zoom < 19) return 3;
  if (zoom < 20) return 4;
  return 5;
}

/// Absorption radius in metres for [bin] at [latDeg], using the bin's midpoint
/// zoom so the radius is constant within the bin.
double absorptionRadiusForBin(int bin, double latDeg) {
  assert(bin >= 0 && bin < _kBinCount);
  return absorptionRadiusMetres(kClusterPx, _kBinMidZooms[bin], latDeg);
}

// ── Cluster marker sizing ─────────────────────────────────────────────────────

/// Minimum drawn radius in pixels for a standalone cluster marker (count == 1).
const double kClusterMinRadiusPx = 10.0;

/// Maps a cluster's [spread] in metres to a drawn radius in pixels, scaled
/// into [[kClusterMinRadiusPx], [absorptionRadius] / 2 converted to pixels].
///
/// [absorptionRadius] is in metres. [spread] == 0 always returns
/// [kClusterMinRadiusPx] (standalone markers).
/// The returned value is clamped so that two surviving seeds (always > R apart)
/// never have overlapping drawn circles.
double clusterMarkerRadius({
  required double spread,
  required double absorptionRadius,
  double minPx = kClusterMinRadiusPx,
  double maxPx = kClusterPx / 2,
}) {
  if (spread == 0) return minPx;
  return minPx + (maxPx - minPx) * (spread / absorptionRadius).clamp(0.0, 1.0);
}
