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
