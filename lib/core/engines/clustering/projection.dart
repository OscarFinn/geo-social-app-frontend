import 'dart:math';
import 'dart:typed_data';

/// Equirectangular projection of lat/lng onto a flat local plane in metres,
/// centred on a fixed origin (the current GPS position).
///
/// Distance math can't run on raw lat/lng, since a degree of longitude shrinks
/// toward the poles. Projecting into metres about the disc centre lets the
/// rest of the engine treat the world as flat, accurate to centimetres across
/// the 500 m readable disc.
class LocalProjection {
  LocalProjection(this.centerLat, this.centerLng)
    : _cosLat = cos(centerLat * pi / 180);

  final double centerLat;
  final double centerLng;
  final double _cosLat;

  /// Equatorial Earth radius (metres) — matches the circumference constant in
  /// `geo_utils.dart` (2πr = 40075016.686).
  static const double _kEarthRadiusMetres = 6378137.0;
  static const double _kDegToRad = pi / 180;

  /// Projects [lat]/[lng] to metres east (x) / north (y) of the centre.
  Point<double> project(double lat, double lng) {
    final x = (lng - centerLng) * _kDegToRad * _kEarthRadiusMetres * _cosLat;
    final y = (lat - centerLat) * _kDegToRad * _kEarthRadiusMetres;
    return Point<double>(x, y);
  }

  /// Non-boxing [project]: writes x/y into [out] at [offset] / `offset + 1`
  /// instead of allocating a [Point], so `buildClusterIndexXY` can project a
  /// whole point column without per-point allocation.
  void projectInto(double lat, double lng, Float64List out, int offset) {
    out[offset] =
        (lng - centerLng) * _kDegToRad * _kEarthRadiusMetres * _cosLat;
    out[offset + 1] = (lat - centerLat) * _kDegToRad * _kEarthRadiusMetres;
  }

  /// Inverse of [project]: metres east ([x]) / north ([y]) back to lat/lng.
  ({double lat, double lng}) unproject(double x, double y) => (
    lat: centerLat + y / (_kDegToRad * _kEarthRadiusMetres),
    lng: centerLng + x / (_kDegToRad * _kEarthRadiusMetres * _cosLat),
  );
}
