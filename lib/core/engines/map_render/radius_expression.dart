import 'dart:math';

import 'package:geo_social/core/engines/clustering/zoom_radius.dart';

/// Zoom at which a cluster's catchment radius is normalised to pixels. Pinned to
/// [kMinZoom] so the bottom interpolation stop carries the base coefficient.
const double kSpreadNormZoom = kMinZoom;

/// Fraction of its catchment radius a cluster marker is drawn to cover. At 0.5
/// (R/2) adjacent surviving seeds — always ≥ R apart — produce discs that at
/// most touch, tiling the map without overlap. Raise toward 1.0 for blanket,
/// overlapping coverage. Tunable.
const double kClusterCoverFactor = 0.95;

/// Normalise a cluster's catchment radius (metres) to [kSpreadNormZoom] pixels
/// at the cluster's actual latitude. Shipping this in the GeoJSON feature means
/// the layer expression needs only zoom-relative (lat-independent) math.
double coverPxFromMetres(double radiusMetres, double centerLat) =>
    radiusMetres / metresPerPixel(kSpreadNormZoom, centerLat);

// Stop coefficients applied to coverPx: the cover factor scaled by the Mercator
// zoom factor at each stop (2^(zoom − kSpreadNormZoom), i.e. 1 at kMinZoom,
// 2^(kMaxZoom − kMinZoom) at kMaxZoom). coeff(z)·coverPx works out to
// kClusterCoverFactor · radiusMetres / metresPerPixel(z), so the marker covers a
// constant ground fraction and grows with zoom. Exported so the test suite can
// verify the equivalence without running MapLibre.
const double kCoverCoeffMin = kClusterCoverFactor;
final double kCoverCoeffMax = kCoverCoeffMin * pow(2, kMaxZoom - kMinZoom);

/// MapLibre `circleRadius` expression for the pin-placement radius ring.
/// Same zoom interpolation as [clusterRadiusExpression] but with no minimum-
/// pixel floor — the ring must shrink to zero so it tracks ground metres only.
List<dynamic> pinRadiusExpression() => [
  'interpolate',
  ['exponential', 2],
  ['zoom'],
  kMinZoom,
  [
    '*',
    kCoverCoeffMin,
    ['get', 'coverPx'],
  ],
  kMaxZoom,
  [
    '*',
    kCoverCoeffMax,
    ['get', 'coverPx'],
  ],
];

/// MapLibre `circleRadius` expression for cluster markers.
///
/// Features must carry a `coverPx` property computed by [coverPxFromMetres].
/// The expression interpolates with exponential base-2 (matching Mercator
/// metre-per-pixel doubling) between [kMinZoom] and [kMaxZoom], so each marker
/// covers a constant ground footprint and grows continuously with pinch-zoom at
/// zero bridge traffic. Floored at [kClusterMinRadiusPx] for tap-target/visibility;
/// no upper cap — markers are free to grow to cover their catchment disc.
List<dynamic> clusterRadiusExpression() => [
  'interpolate',
  ['exponential', 2],
  ['zoom'],
  kMinZoom,
  _stop(kCoverCoeffMin),
  kMaxZoom,
  _stop(kCoverCoeffMax),
];

/// [clusterRadiusExpression] scaled per feature by [scaleProperty] — the
/// concentric ring radii for a hull-less cell.
///
/// The scale multiplies each zoom stop rather than wrapping the whole
/// expression: `["zoom"]` may only be the input to a top-level `step` or
/// `interpolate`, and nesting one inside an arithmetic operator throws at
/// style load on iOS (Android accepts it, so this only shows on one platform).
///
/// The multiply sits outside [kClusterMinRadiusPx]'s floor, so a ring can be
/// smaller than the tap-target minimum the base circle holds — otherwise every
/// ring would clamp to the same radius on small markers and stack on the edge.
List<dynamic> clusterRingRadiusExpression(String scaleProperty) => [
  'interpolate',
  ['exponential', 2],
  ['zoom'],
  kMinZoom,
  _scaled(_stop(kCoverCoeffMin), scaleProperty),
  kMaxZoom,
  _scaled(_stop(kCoverCoeffMax), scaleProperty),
];

List<dynamic> _scaled(List<dynamic> stop, String scaleProperty) => [
  '*',
  stop,
  ['get', scaleProperty],
];

List<dynamic> _stop(double coeff) => [
  'max',
  kClusterMinRadiusPx,
  [
    '*',
    coeff,
    ['get', 'coverPx'],
  ],
];
