import 'package:flutter_test/flutter_test.dart';

import 'package:geo_social/core/engines/mercator.dart';

void main() {
  group('mercatorRadiusFraction', () {
    test('at the equator, the mercator radius is the ground radius over the '
        'circumference', () {
      const earthCircumferenceMetres = 40075016.686;
      expect(
        mercatorRadiusFraction(100.0, 0.0),
        closeTo(100.0 / earthCircumferenceMetres, 1e-15),
      );
    });

    test('at 60 degrees, where cos(lat) = 0.5, the mercator radius is '
        'exactly double the equatorial one for the same ground radius', () {
      final equatorial = mercatorRadiusFraction(250.0, 0.0);
      final at60 = mercatorRadiusFraction(250.0, 60.0);

      expect(at60, closeTo(equatorial * 2, 1e-12));
    });

    test(
      'is isotropic: only a function of latitude, not sign or hemisphere',
      () {
        expect(
          mercatorRadiusFraction(500.0, 60.0),
          closeTo(mercatorRadiusFraction(500.0, -60.0), 1e-15),
        );
      },
    );

    test('scales linearly with the ground radius', () {
      final one = mercatorRadiusFraction(1.0, 37.0);
      final fifty = mercatorRadiusFraction(50.0, 37.0);

      expect(fifty, closeTo(one * 50, 1e-15));
    });
  });
}
