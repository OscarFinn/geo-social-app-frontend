import '../clustering/zoom_radius.dart';

// Normalise a cluster's spread (metres) to zoom-15 pixels at the cluster's
// actual latitude. Shipping this value in the GeoJSON feature means the layer
// expression needs only zoom-relative (lat-independent) math.
double spreadPxFromMetres(double spread, double centerLat) =>
    spread / metresPerPixel(15.0, centerLat);

// Stop coefficients: (maxPx − minPx) / kClusterPx scaled by the Mercator zoom
// factor at each stop (2^(zoom−15), i.e. 1 at z15, 64 at z21).
//
// These are the multipliers applied to spreadPx inside each stop's arithmetic
// expression. Exported so the test suite can verify math equivalence against
// clusterMarkerRadius without running MapLibre.
const double kStopCoeff15 = (kClusterPx / 2 - kClusterMinRadiusPx) / kClusterPx;
const double kStopCoeff21 = kStopCoeff15 * 64.0; // 2^(21−15)

/// MapLibre `circleRadius` expression for cluster markers.
///
/// Features must carry a `spreadPx` property computed by [spreadPxFromMetres].
/// The expression interpolates with exponential base-2 (matching Mercator
/// metre-per-pixel doubling) between zoom 15 and 21, so pinch-zoom scales
/// markers continuously with zero bridge traffic.
List<dynamic> clusterRadiusExpression() => [
      'interpolate',
      ['exponential', 2],
      ['zoom'],
      15.0,
      _stop(kStopCoeff15),
      21.0,
      _stop(kStopCoeff21),
    ];

List<dynamic> _stop(double coeff) => [
      'min',
      kClusterPx / 2,
      [
        'max',
        kClusterMinRadiusPx,
        ['+', kClusterMinRadiusPx, ['*', coeff, ['get', 'spreadPx']]],
      ],
    ];
