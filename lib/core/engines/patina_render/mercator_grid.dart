/// Web Mercator grid math, lifted from the repaint spike
/// (`patina_repaint_spike.dart`) and productionised: fraction conversions,
/// tile enumeration for a lat/lng box at a fixed tile zoom, and the tile-
/// local → bitmap-px transform that keeps decoded MVT geometry aligned with
/// the box a compositor bitmap is anchored to.
library;

import 'dart:math';

/// Web Mercator ground resolution constant: metres per pixel at the
/// equator, zoom 0, on a 256px tile. Kept as a 256px-tile figure
/// deliberately in quad sizing and tile enumeration, where it doubles as a
/// built-in coverage margin rather than a metres conversion — see
/// [kMetresPerPixelEquatorZoom0Tile512] for the true per-pixel figure.
const double kMetresPerPixelEquatorZoom0 = 156543.03392;

/// Web Mercator ground resolution constant on a 512px tile — half of
/// [kMetresPerPixelEquatorZoom0], since MapLibre's own zoom levels are
/// defined against a 512px tile. This is the correct metres-per-logical-px
/// conversion for baking a *style* pixel measurement (e.g. a `line-width`)
/// into ground metres; use [kMetresPerPixelEquatorZoom0] instead only where
/// the 256px-tile figure's built-in 2x margin is wanted on purpose.
const double kMetresPerPixelEquatorZoom0Tile512 = 78271.51696;

const double kEarthRadiusMetres = 6378137.0;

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

int tileXAt(double lngDeg, int tileZoom) =>
    (mercatorXFraction(lngDeg) * (1 << tileZoom)).floor();

int tileYAt(double latDeg, int tileZoom) =>
    (mercatorYFraction(latDeg) * (1 << tileZoom)).floor();

/// Every tile at [tileZoom] whose bounds intersect the lat/lng box
/// [minLat]..[maxLat] × [minLng]..[maxLng] — a point exactly on a tile
/// boundary belongs to the tile east/south of it ([tileXAt]/[tileYAt] floor).
List<({int x, int y})> tilesForBox({
  required double minLat,
  required double maxLat,
  required double minLng,
  required double maxLng,
  required int tileZoom,
}) {
  final xMin = tileXAt(minLng, tileZoom);
  final xMax = tileXAt(maxLng, tileZoom);
  // Latitude increases northward but Mercator y (and so tile y) increases
  // southward, so the box's maxLat gives the smaller tile y.
  final yMin = tileYAt(maxLat, tileZoom);
  final yMax = tileYAt(minLat, tileZoom);
  return [
    for (var x = xMin; x <= xMax; x++)
      for (var y = yMin; y <= yMax; y++) (x: x, y: y),
  ];
}

/// Maps Mercator-fraction coordinates linearly onto a fixed-size square
/// bitmap for one quad. Both the quad's own lat/lng corners and MVT tile-
/// local coordinates (via [TileFrame]) go through this same normalisation
/// once converted to Mercator fraction, which is what keeps repainted
/// geometry aligned with the box the compositor bitmap is anchored to.
class MercatorBox {
  const MercatorBox({
    required this.mxMin,
    required this.mxMax,
    required this.myMin,
    required this.myMax,
    required this.bitmapSizePx,
  });

  factory MercatorBox.forLatLngBox({
    required double minLat,
    required double maxLat,
    required double minLng,
    required double maxLng,
    required double bitmapSizePx,
  }) => MercatorBox(
    mxMin: mercatorXFraction(minLng),
    mxMax: mercatorXFraction(maxLng),
    myMin: mercatorYFraction(maxLat),
    myMax: mercatorYFraction(minLat),
    bitmapSizePx: bitmapSizePx,
  );

  final double mxMin;
  final double mxMax;
  final double myMin;
  final double myMax;
  final double bitmapSizePx;

  double pxX(double mx) => (mx - mxMin) / (mxMax - mxMin) * bitmapSizePx;
  double pxY(double my) => (my - myMin) / (myMax - myMin) * bitmapSizePx;

  double latLngPxX(double lngDeg) => pxX(mercatorXFraction(lngDeg));
  double latLngPxY(double latDeg) => pxY(mercatorYFraction(latDeg));

  /// This box's centre latitude, recovered from its own `my` bounds —
  /// the reference latitude [groundWidthMetres] (and per-cell road-width
  /// baking) uses.
  double get centerLatDeg => latDegFromMercatorYFraction((myMin + myMax) / 2);

  /// This box's real ground width in metres at [centerLatDeg] — the
  /// equirectangular conversion of its longitude span, standing in for the
  /// quad's tracked real-world width so road-width baking doesn't need a
  /// separately threaded metres value.
  double get groundWidthMetres {
    final lngSpanDeg = (mxMax - mxMin) * 360;
    return lngSpanDeg *
        pi /
        180 *
        kEarthRadiusMetres *
        cos(centerLatDeg * pi / 180);
  }
}

/// Lat/lng bounds of one grid tile `(zoom, x, y)` — a tile's four corners
/// are always an axis-aligned lat/lng rect, so no quad/rotation type is
/// needed. Longitude is linear ([mercatorXFraction]'s own inverse);
/// latitude goes through [latDegFromMercatorYFraction]. Used both to size a
/// compose tile's [MercatorBox] and, via [tilesForBox], to find which data
/// tiles cover it.
typedef TileLatLngBounds = ({
  double minLat,
  double maxLat,
  double minLng,
  double maxLng,
});

TileLatLngBounds tileLatLngBounds({
  required int zoom,
  required int x,
  required int y,
}) {
  final tilesPerSide = (1 << zoom).toDouble();
  final minLng = x / tilesPerSide * 360 - 180;
  final maxLng = (x + 1) / tilesPerSide * 360 - 180;
  // Mercator y increases southward, so the tile's smaller y (north edge)
  // is the larger latitude.
  final maxLat = latDegFromMercatorYFraction(y / tilesPerSide);
  final minLat = latDegFromMercatorYFraction((y + 1) / tilesPerSide);
  return (minLat: minLat, maxLat: maxLat, minLng: minLng, maxLng: maxLng);
}

/// A projector from one MVT tile's local coordinates (0..extent) to global
/// Web Mercator fraction, closing over the tile's grid placement
/// ([tileX]/[tileY]/[tileZoom]) and its [extent] — so decoding a tile's
/// geometry can project every vertex without re-deriving the tile's
/// placement each call. Deliberately box-independent: a decoded tile's
/// mercator-fraction geometry doesn't depend on which compositor bitmap it
/// ends up drawn into, which is what makes it cacheable across composes —
/// see [MercatorBox.pxX]/[MercatorBox.pxY] for the later box-specific step.
class TileFrame {
  TileFrame({
    required this.tileX,
    required this.tileY,
    required this.tileZoom,
    required this.extent,
  }) : _tilesPerSide = (1 << tileZoom).toDouble();

  final int tileX;
  final int tileY;
  final int tileZoom;
  final int extent;
  final double _tilesPerSide;

  double mxFraction(double localX) => (tileX + localX / extent) / _tilesPerSide;
  double myFraction(double localY) => (tileY + localY / extent) / _tilesPerSide;
}
