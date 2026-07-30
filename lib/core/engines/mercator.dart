/// Web Mercator coordinate conversions, shared by every engine that works in
/// the `[0, 1]` ground fraction space — `map_render`'s view quad and
/// `patina_render`'s cell/tile geometry alike. Lives at the engines root
/// rather than inside either one because both depend on it and neither owns
/// it; anything built *on* the fraction space (tile enumeration, compositor
/// boxes, MVT frames) stays with the engine that uses it.
library;

import 'dart:math';

/// Normalised global Web Mercator fraction in `[0, 1]` for a longitude —
/// linear, no projection needed on this axis.
double mercatorXFraction(double lngDeg) => (lngDeg + 180) / 360;

/// Normalised global Web Mercator fraction in `[0, 1]` for a latitude —
/// the standard log-tan projection, monotonic increasing southward so it
/// composes directly with image-space (y-down) pixel rows.
double mercatorYFraction(double latDeg) {
  final latRad = latDeg * pi / 180;
  return (1 - log(tan(latRad) + 1 / cos(latRad)) / pi) / 2;
}

/// Inverse of [mercatorYFraction]: a Mercator y-fraction back to latitude.
double latDegFromMercatorYFraction(double my) {
  final n = pi - 2 * pi * my;
  return atan(0.5 * (exp(n) - exp(-n))) * 180 / pi; // atan(sinh(n))
}

/// Inverse of [mercatorXFraction]: a Mercator x-fraction back to longitude.
double lngDegFromMercatorXFraction(double mx) => mx * 360 - 180;

/// Earth circumference in metres — the equatorial reference the whole
/// `[0, 1]` fraction space is scaled against.
const double _kEarthCircumferenceMetres = 40075016.686;

/// A ground radius of [radiusMetres] at [latDeg], converted to mercator
/// fraction units — isotropic, so it applies equally along the x and y
/// fraction axes and a circle in ground metres stays a circle here.
///
/// The mercator projection is conformal: locally it stretches x and y by the
/// same factor, `sec(latDeg)`, which is what keeps it angle-preserving and
/// is exactly why one scalar suffices instead of a per-axis conversion. At
/// higher latitude the projection has stretched more to compensate for the
/// ground circles of latitude shrinking, so the same ground radius reaches
/// further in fraction space — e.g. doubling at 60°, where `cos(60°) = 0.5`.
double mercatorRadiusFraction(double radiusMetres, double latDeg) {
  final cosLat = cos(latDeg * pi / 180);
  return radiusMetres / (_kEarthCircumferenceMetres * cosLat);
}
