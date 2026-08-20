import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:geo_social/core/utils/geo_utils.dart';

void main() {
  group('zoomForPixelRadius', () {
    test(
      'returns the zoom at which the metres span the target pixel radius',
      () {
        const lat = 51.5;
        const earthCircumference = 40075016.686;
        for (final px in [80.0, 160.0, 200.0]) {
          final z = zoomForPixelRadius(50, px, lat);
          // Independent ground-truth inverse: metres → pixels at zoom z over
          // the engine's 512-point world (world = 512·2^z). Recomputing the
          // pixel span must return the target, which pins the 512 tile-size
          // constant.
          final metresPerPixel =
              earthCircumference * cos(lat * pi / 180) / (512 * pow(2, z));
          expect(50 / metresPerPixel, closeTo(px, 0.001));
        }
      },
    );

    test('larger target pixel radius ⇒ higher zoom', () {
      const lat = 51.5;
      expect(
        zoomForPixelRadius(50, 200, lat),
        greaterThan(zoomForPixelRadius(50, 100, lat)),
      );
    });
  });

  group('latLngForScreenOffset', () {
    test('offset equal to centre returns exactly the anchor', () {
      const anchorLat = 51.5;
      const anchorLng = -0.1;
      const centre = Offset(200, 400);
      final point = latLngForScreenOffset(
        offset: centre,
        centre: centre,
        anchorLat: anchorLat,
        anchorLng: anchorLng,
        zoom: 15,
        bearingDeg: 0,
      );
      expect(point.lat, anchorLat);
      expect(point.lng, anchorLng);
    });

    test('bearing 0: offset east of centre displaces due east', () {
      const anchorLat = 51.5;
      const anchorLng = -0.1;
      const zoom = 15.0;
      const r = 40.0;
      const centre = Offset(200, 400);
      final point = latLngForScreenOffset(
        offset: centre + const Offset(r, 0),
        centre: centre,
        anchorLat: anchorLat,
        anchorLng: anchorLng,
        zoom: zoom,
        bearingDeg: 0,
      );
      expect(point.lat, closeTo(anchorLat, 1e-9));
      expect(point.lng, greaterThan(anchorLng));
      final dist = _approxDistanceMetres(
        point.lat,
        point.lng,
        anchorLat,
        anchorLng,
      );
      expect(dist, closeTo(r * _metresPerPixel(zoom, anchorLat), 0.01));
    });

    test(
      'bearing 0: offset south of centre (positive dy) displaces due south',
      () {
        const anchorLat = 51.5;
        const anchorLng = -0.1;
        const zoom = 15.0;
        const r = 40.0;
        const centre = Offset(200, 400);
        final point = latLngForScreenOffset(
          offset: centre + const Offset(0, r),
          centre: centre,
          anchorLat: anchorLat,
          anchorLng: anchorLng,
          zoom: zoom,
          bearingDeg: 0,
        );
        expect(point.lng, closeTo(anchorLng, 1e-9));
        expect(point.lat, lessThan(anchorLat));
        final dist = _approxDistanceMetres(
          point.lat,
          point.lng,
          anchorLat,
          anchorLng,
        );
        expect(dist, closeTo(r * _metresPerPixel(zoom, anchorLat), 0.01));
      },
    );

    test(
      'bearing 90 (screen-up faces east): offset up-screen displaces due east',
      () {
        const anchorLat = 51.5;
        const anchorLng = -0.1;
        const zoom = 15.0;
        const r = 40.0;
        const centre = Offset(200, 400);
        // Upward on screen is negative dy.
        final point = latLngForScreenOffset(
          offset: centre + const Offset(0, -r),
          centre: centre,
          anchorLat: anchorLat,
          anchorLng: anchorLng,
          zoom: zoom,
          bearingDeg: 90,
        );
        expect(point.lat, closeTo(anchorLat, 1e-9));
        expect(point.lng, greaterThan(anchorLng));
        final dist = _approxDistanceMetres(
          point.lat,
          point.lng,
          anchorLat,
          anchorLng,
        );
        expect(dist, closeTo(r * _metresPerPixel(zoom, anchorLat), 0.01));
      },
    );

    test(
      'bearing 90 (screen-up faces east): offset right-screen displaces due south',
      () {
        const anchorLat = 51.5;
        const anchorLng = -0.1;
        const zoom = 15.0;
        const r = 40.0;
        const centre = Offset(200, 400);
        final point = latLngForScreenOffset(
          offset: centre + const Offset(r, 0),
          centre: centre,
          anchorLat: anchorLat,
          anchorLng: anchorLng,
          zoom: zoom,
          bearingDeg: 90,
        );
        expect(point.lng, closeTo(anchorLng, 1e-9));
        expect(point.lat, lessThan(anchorLat));
        final dist = _approxDistanceMetres(
          point.lat,
          point.lng,
          anchorLat,
          anchorLng,
        );
        expect(dist, closeTo(r * _metresPerPixel(zoom, anchorLat), 0.01));
      },
    );

    test('round-trips with zoomForPixelRadius: placing at the framed pixel '
        'radius recovers the target metres', () {
      const anchorLat = 51.5;
      const anchorLng = -0.1;
      const metres = 50.0;
      const px = 160.0;
      const centre = Offset(300, 600);
      final zoom = zoomForPixelRadius(metres, px, anchorLat);
      final point = latLngForScreenOffset(
        offset: centre + const Offset(px, 0),
        centre: centre,
        anchorLat: anchorLat,
        anchorLng: anchorLng,
        zoom: zoom,
        bearingDeg: 0,
      );
      final dist = _approxDistanceMetres(
        point.lat,
        point.lng,
        anchorLat,
        anchorLng,
      );
      expect(dist, closeTo(metres, 0.01));
    });

    test('extreme latitude: longitude displacement scales by 1/cos(lat)', () {
      const anchorLat = 60.0;
      const anchorLng = 10.0;
      const zoom = 15.0;
      const r = 50.0;
      const centre = Offset(250, 250);
      final point = latLngForScreenOffset(
        offset: centre + const Offset(r, 0),
        centre: centre,
        anchorLat: anchorLat,
        anchorLng: anchorLng,
        zoom: zoom,
        bearingDeg: 0,
      );
      const earthRadius = 6378137.0;
      const degToRad = pi / 180;
      final expectedDeltaLng =
          (r * _metresPerPixel(zoom, anchorLat)) /
          (degToRad * earthRadius * cos(anchorLat * degToRad));
      expect(point.lat, closeTo(anchorLat, 1e-9));
      expect(point.lng - anchorLng, closeTo(expectedDeltaLng, 1e-9));
    });
  });

  group('clampLatLngToRadius', () {
    test('point within radius is returned unchanged', () {
      const anchorLat = 51.5;
      const anchorLng = -0.1;
      // ~10m north of anchor.
      final point = clampLatLngToRadius(
        51.50009,
        anchorLng,
        anchorLat,
        anchorLng,
        50,
      );
      expect(point.lat, 51.50009);
      expect(point.lng, anchorLng);
    });

    test('point outside radius is clamped to exactly the radius away', () {
      const anchorLat = 51.5;
      const anchorLng = -0.1;
      // ~200m north of anchor — well outside a 50m radius.
      final point = clampLatLngToRadius(
        51.502,
        anchorLng,
        anchorLat,
        anchorLng,
        50,
      );
      final distance = _approxDistanceMetres(
        point.lat,
        point.lng,
        anchorLat,
        anchorLng,
      );
      expect(distance, closeTo(50, 0.5));
    });

    test('clamped point preserves bearing from the anchor', () {
      const anchorLat = 51.5;
      const anchorLng = -0.1;
      // East of anchor, well outside radius.
      final point = clampLatLngToRadius(
        anchorLat,
        -0.095,
        anchorLat,
        anchorLng,
        50,
      );
      // Still east (greater lng), and essentially same lat (bearing preserved).
      expect(point.lng, greaterThan(anchorLng));
      expect(point.lat, closeTo(anchorLat, 0.0001));
    });

    test('point exactly at the anchor is returned unchanged', () {
      const anchorLat = 51.5;
      const anchorLng = -0.1;
      final point = clampLatLngToRadius(
        anchorLat,
        anchorLng,
        anchorLat,
        anchorLng,
        50,
      );
      expect(point.lat, anchorLat);
      expect(point.lng, anchorLng);
    });
  });
}

// Equirectangular approximation, accurate at this scale — used only to assert
// on the function under test, kept independent of its implementation.
double _approxDistanceMetres(
  double lat1,
  double lng1,
  double lat2,
  double lng2,
) {
  const earthRadius = 6378137.0;
  const degToRad = pi / 180;
  final cosLat = cos(51.5 * degToRad); // fixed reference latitude for this test
  final dx = (lng1 - lng2) * degToRad * earthRadius * cosLat;
  final dy = (lat1 - lat2) * degToRad * earthRadius;
  return sqrt(dx * dx + dy * dy);
}

// Closed-form metres-per-logical-pixel at [zoom]/[lat] over the engine's
// 512-point tile world — the independent ground truth latLngForScreenOffset
// is expected to invert, kept separate from its implementation.
double _metresPerPixel(double zoom, double lat) {
  const earthCircumference = 40075016.686;
  return earthCircumference * cos(lat * pi / 180) / (512 * pow(2, zoom));
}
