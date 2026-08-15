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
/// No minimum-pixel floor — the ring must shrink to zero so it tracks
/// ground metres only.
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
