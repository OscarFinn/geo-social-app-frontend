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
