import 'dart:math';

import 'package:flutter/material.dart';

const double _kEarthCircumferenceMetres = 40075016.686;

/// The map zoom at which [metres] on the ground spans [pixelRadius] logical
/// pixels at [latDeg]. Frames the create-post pin ring to a target on-screen
/// size (≈ screen radius) so the 50 m placement circle fills the view rather
/// than sitting tiny in the middle. MapLibre Native uses 512-point tiles
/// (world = 512·2^zoom logical points), hence the 512 divisor. This only
/// sizes the framing — [latLngForScreenOffset] inverts the same formula to
/// place the pin.
double zoomForPixelRadius(double metres, double pixelRadius, double latDeg) {
  final twoPowZoom =
      pixelRadius *
      _kEarthCircumferenceMetres *
      cos(latDeg * pi / 180) /
      (metres * 512);
  return log(twoPowZoom) / ln2;
}

/// Inverts [zoomForPixelRadius]: metres spanned by one logical pixel at
/// [zoom]/[latDeg] over MapLibre's 512-point tile world.
double _metresPerPixel(double zoom, double latDeg) {
  return _kEarthCircumferenceMetres *
      cos(latDeg * pi / 180) /
      (512 * pow(2, zoom));
}

/// The ground point under [offset] during pin placement, computed from camera
/// state the app itself set (anchor/zoom/bearing) rather than a plugin
/// projection call — so it doesn't depend on the platform's pixel convention.
/// [offset] and [centre] are logical pixels; [bearingDeg] is degrees clockwise
/// from north for the screen-up direction.
({double lat, double lng}) latLngForScreenOffset({
  required Offset offset,
  required Offset centre,
  required double anchorLat,
  required double anchorLng,
  required double zoom,
  required double bearingDeg,
}) {
  final sx = offset.dx - centre.dx;
  final sy = offset.dy - centre.dy;
  final bearingRad = bearingDeg * _kDegToRad;
  final cosB = cos(bearingRad);
  final sinB = sin(bearingRad);
  // Screen-up points along compass bearing bearingDeg, screen-right along
  // bearingDeg + 90; project the screen delta onto world east/north.
  final eastPx = sx * cosB - sy * sinB;
  final northPx = -sx * sinB - sy * cosB;

  final metresPerPixel = _metresPerPixel(zoom, anchorLat);
  final eastM = eastPx * metresPerPixel;
  final northM = northPx * metresPerPixel;

  final cosLat = cos(anchorLat * _kDegToRad);
  return (
    lat: anchorLat + northM / (_kDegToRad * _kEarthRadiusMetres),
    lng: anchorLng + eastM / (_kDegToRad * _kEarthRadiusMetres * cosLat),
  );
}

/// Formats a discovery cell post count as a 10x logarithmic range label.
/// e.g. 1→"1-10", 11→"11-100", 101→"101-1000", 1001→"1001-10000", …
String discoveryCountRange(int count) {
  var lower = 1;
  var upper = 10;
  while (upper < count) {
    lower = upper + 1;
    upper *= 10;
  }
  return '$lower-$upper';
}

// Clamps [offset] to within [radius] pixels of [center].
// Returns [offset] unchanged if already inside; otherwise returns the nearest
// point on the circle boundary in the same direction.
Offset clampToCircle(Offset offset, Offset center, double radius) {
  final delta = offset - center;
  final distance = delta.distance;
  if (distance <= radius) return offset;
  return center + delta / distance * radius;
}

// Earth radius (metres) — matches the circumference constant used above
// (2πr = 40075016.686) and clustering/projection.dart's LocalProjection.
const _kEarthRadiusMetres = 6378137.0;
const _kDegToRad = pi / 180;

/// The pin's maximum distance from its capture anchor — the create-post pin
/// can be dragged up to this far from where it was first placed.
const double kMaxPinDistanceMetres = 50.0;

/// Clamps (lat, lng) to within [radiusMetres] of (anchorLat, anchorLng).
/// Projects to a local flat plane in metres (equirectangular — accurate at
/// this scale, see LocalProjection), clamps there via [clampToCircle], then
/// unprojects back to lat/lng. Returns the point unchanged if already inside.
({double lat, double lng}) clampLatLngToRadius(
  double lat,
  double lng,
  double anchorLat,
  double anchorLng,
  double radiusMetres,
) {
  final cosLat = cos(anchorLat * _kDegToRad);
  final dx = (lng - anchorLng) * _kDegToRad * _kEarthRadiusMetres * cosLat;
  final dy = (lat - anchorLat) * _kDegToRad * _kEarthRadiusMetres;

  final clamped = clampToCircle(Offset(dx, dy), Offset.zero, radiusMetres);
  if (clamped.dx == dx && clamped.dy == dy) return (lat: lat, lng: lng);

  return (
    lat: anchorLat + clamped.dy / (_kDegToRad * _kEarthRadiusMetres),
    lng: anchorLng + clamped.dx / (_kDegToRad * _kEarthRadiusMetres * cosLat),
  );
}

/// Ground distance in metres between two lat/lng points, via the same local
/// equirectangular approximation as `LocalProjection` — accurate at the
/// sub-kilometre scales the map clusters and frames over.
double distanceMetres(double lat1, double lng1, double lat2, double lng2) {
  final cosLat = cos(lat1 * _kDegToRad);
  final dx = (lng2 - lng1) * _kDegToRad * _kEarthRadiusMetres * cosLat;
  final dy = (lat2 - lat1) * _kDegToRad * _kEarthRadiusMetres;
  return sqrt(dx * dx + dy * dy);
}
