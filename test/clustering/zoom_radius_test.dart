import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:geo_social/clustering/zoom_radius.dart';

void main() {
  group('metresPerPixel', () {
    group('given zoom 0 at the equator', () {
      test('when computed, then it is the full ground resolution constant', () {
        // earthCircumference / 256 = 40075016.686 / 256 ≈ 156543.03 m/px.
        expect(metresPerPixel(0, 0), closeTo(156543.03, 0.01));
      });
    });

    group('given each zoom level increase', () {
      test('when computed, then ground resolution halves', () {
        expect(metresPerPixel(11, 0), closeTo(metresPerPixel(10, 0) / 2, 1e-6));
      });
    });

    group('given a non-equatorial latitude', () {
      test('when computed, then it is scaled by cos(lat)', () {
        const lat = 51.5;
        expect(
          metresPerPixel(10, lat),
          closeTo(metresPerPixel(10, 0) * cos(lat * pi / 180), 1e-6),
        );
      });
    });
  });

  group('absorptionRadiusMetres', () {
    group('given a pixel radius at a zoom and latitude', () {
      test('when computed, then it is pixels times metres-per-pixel', () {
        expect(
          absorptionRadiusMetres(64, 14, 51.5),
          closeTo(64 * metresPerPixel(14, 51.5), 1e-6),
        );
      });
    });
  });
}
