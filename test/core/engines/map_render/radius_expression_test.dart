import 'package:flutter_test/flutter_test.dart';
import 'package:geo_social/core/engines/clustering/zoom_radius.dart';
import 'package:geo_social/core/engines/map_render/radius_expression.dart';

void main() {
  const testLat = 51.5;

  group('coverPx formula', () {
    test('zero radius gives coverPx=0', () {
      expect(coverPxFromMetres(0, testLat), equals(0.0));
    });

    test('catchment radius normalises to pixels at kMinZoom', () {
      const radiusMetres = 300.0;
      expect(
        coverPxFromMetres(radiusMetres, testLat),
        closeTo(radiusMetres / metresPerPixel(kMinZoom, testLat), 1e-9),
      );
    });

    test(
      'result is lat-dependent (equatorial gives smaller coverPx than London)',
      () {
        const radiusMetres = 300.0;
        expect(
          coverPxFromMetres(radiusMetres, 0.0),
          lessThan(coverPxFromMetres(radiusMetres, 51.5)),
        );
      },
    );
  });
}
