import 'dart:math';

import 'package:flutter/material.dart';

// Converts a geographic radius in metres to pixels at a given zoom and latitude.
// Uses the standard Web Mercator ground resolution formula.
double geoPixelRadius(double metres, double zoom, double latDeg) {
  const earthCircumference = 40075016.686;
  final metersPerPixel =
      earthCircumference * cos(latDeg * pi / 180) / (256 * pow(2, zoom));
  return metres / metersPerPixel;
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
