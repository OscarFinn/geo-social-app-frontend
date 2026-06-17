import 'dart:math';

import 'package:flutter/material.dart';

const double _kEarthCircumferenceMetres = 40075016.686;

// Web Mercator ground resolution: metres per screen pixel at [zoom]/[latDeg].
double _metresPerPixel(double zoom, double latDeg) =>
    _kEarthCircumferenceMetres * cos(latDeg * pi / 180) / (256 * pow(2, zoom));

// Converts a geographic radius in metres to pixels at a given zoom and latitude.
// Uses the standard Web Mercator ground resolution formula.
double geoPixelRadius(double metres, double zoom, double latDeg) =>
    metres / _metresPerPixel(zoom, latDeg);

/// The map zoom at which [metres] on the ground spans [pixelRadius] screen
/// pixels at [latDeg] — the inverse of [geoPixelRadius]. Used to frame the
/// create-post pin ring to a target on-screen size (≈ screen radius) so the
/// 50 m placement circle fills the view rather than sitting tiny in the middle.
double zoomForPixelRadius(double metres, double pixelRadius, double latDeg) {
  final twoPowZoom = pixelRadius *
      _kEarthCircumferenceMetres *
      cos(latDeg * pi / 180) /
      (metres * 256);
  return log(twoPowZoom) / ln2;
}

/// Converts a pixel offset from the placement-ring centre into a lat/lng,
/// using the frozen GPS [anchorLat]/[anchorLng] and the fixed placement [zoom].
/// Pure math (equirectangular, accurate at this scale) so a pin drop computes
/// its coordinate from known values rather than querying the moving map mid-
/// animation. Screen-down ([dyPx] positive) is south; [dxPx] positive is east.
({double lat, double lng}) latLngFromScreenOffset({
  required double anchorLat,
  required double anchorLng,
  required double zoom,
  required double dxPx,
  required double dyPx,
}) {
  final mpp = _metresPerPixel(zoom, anchorLat);
  final dxMetres = dxPx * mpp;
  final dyMetres = dyPx * mpp;
  return (
    lat: anchorLat - dyMetres / (_kDegToRad * _kEarthRadiusMetres),
    lng: anchorLng +
        dxMetres / (_kDegToRad * _kEarthRadiusMetres * cos(anchorLat * _kDegToRad)),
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
