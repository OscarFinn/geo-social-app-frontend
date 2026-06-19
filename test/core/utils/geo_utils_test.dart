import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:geo_social/core/utils/geo_utils.dart';

void main() {
  group('zoomForPixelRadius', () {
    test('inverts geoPixelRadius — round-trips back to the pixel radius', () {
      const lat = 51.5;
      for (final px in [80.0, 160.0, 200.0]) {
        final z = zoomForPixelRadius(50, px, lat);
        expect(geoPixelRadius(50, z, lat), closeTo(px, 0.001));
      }
    });

    test('larger target pixel radius ⇒ higher zoom', () {
      const lat = 51.5;
      expect(zoomForPixelRadius(50, 200, lat),
          greaterThan(zoomForPixelRadius(50, 100, lat)));
    });
  });

  group('latLngFromScreenOffset', () {
    const anchorLat = 51.5;
    const anchorLng = -0.1;
    // A zoom at which 50 m spans 150 px, so 1 px ≈ 1/3 m near the anchor.
    final zoom = zoomForPixelRadius(50, 150, anchorLat);

    test('zero offset returns the anchor', () {
      final p = latLngFromScreenOffset(
          anchorLat: anchorLat, anchorLng: anchorLng, zoom: zoom, dxPx: 0, dyPx: 0);
      expect(p.lat, closeTo(anchorLat, 1e-12));
      expect(p.lng, closeTo(anchorLng, 1e-12));
    });

    test('positive dx is east, positive dy (screen-down) is south', () {
      final p = latLngFromScreenOffset(
          anchorLat: anchorLat, anchorLng: anchorLng, zoom: zoom, dxPx: 60, dyPx: 60);
      expect(p.lng, greaterThan(anchorLng)); // east
      expect(p.lat, lessThan(anchorLat)); // south
    });

    test('a drop on the ring edge is ~50 m from the anchor', () {
      // 150 px east == the ring radius at this zoom == 50 m on the ground.
      final p = latLngFromScreenOffset(
          anchorLat: anchorLat, anchorLng: anchorLng, zoom: zoom, dxPx: 150, dyPx: 0);
      final d = _approxDistanceMetres(p.lat, p.lng, anchorLat, anchorLng);
      expect(d, closeTo(50, 0.5));
    });
  });

  group('clampLatLngToRadius', () {
    test('point within radius is returned unchanged', () {
      const anchorLat = 51.5;
      const anchorLng = -0.1;
      // ~10m north of anchor.
      final point = clampLatLngToRadius(51.50009, anchorLng, anchorLat, anchorLng, 50);
      expect(point.lat, 51.50009);
      expect(point.lng, anchorLng);
    });

    test('point outside radius is clamped to exactly the radius away', () {
      const anchorLat = 51.5;
      const anchorLng = -0.1;
      // ~200m north of anchor — well outside a 50m radius.
      final point = clampLatLngToRadius(51.502, anchorLng, anchorLat, anchorLng, 50);
      final distance = _approxDistanceMetres(point.lat, point.lng, anchorLat, anchorLng);
      expect(distance, closeTo(50, 0.5));
    });

    test('clamped point preserves bearing from the anchor', () {
      const anchorLat = 51.5;
      const anchorLng = -0.1;
      // East of anchor, well outside radius.
      final point = clampLatLngToRadius(anchorLat, -0.095, anchorLat, anchorLng, 50);
      // Still east (greater lng), and essentially same lat (bearing preserved).
      expect(point.lng, greaterThan(anchorLng));
      expect(point.lat, closeTo(anchorLat, 0.0001));
    });

    test('point exactly at the anchor is returned unchanged', () {
      const anchorLat = 51.5;
      const anchorLng = -0.1;
      final point = clampLatLngToRadius(anchorLat, anchorLng, anchorLat, anchorLng, 50);
      expect(point.lat, anchorLat);
      expect(point.lng, anchorLng);
    });
  });
}

// Equirectangular approximation, accurate at this scale — used only to assert
// on the function under test, kept independent of its implementation.
double _approxDistanceMetres(double lat1, double lng1, double lat2, double lng2) {
  const earthRadius = 6378137.0;
  const degToRad = pi / 180;
  final cosLat = cos(51.5 * degToRad); // fixed reference latitude for this test
  final dx = (lng1 - lng2) * degToRad * earthRadius * cosLat;
  final dy = (lat1 - lat2) * degToRad * earthRadius;
  return sqrt(dx * dx + dy * dy);
}
