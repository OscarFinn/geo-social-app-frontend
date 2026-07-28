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
