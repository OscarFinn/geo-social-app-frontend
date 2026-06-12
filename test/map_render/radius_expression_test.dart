import 'package:flutter_test/flutter_test.dart';
import 'package:geo_social/clustering/zoom_radius.dart';
import 'package:geo_social/map_render/radius_expression.dart';

// Evaluates the stop formula (the Dart analogue of each MapLibre stop expression)
// at a given coefficient and spreadPx value.
//
// The MapLibre expression at each stop is:
//   min(maxPx, max(minPx, minPx + coeff * spreadPx))
// where coeff = kStopCoeff15 or kStopCoeff21.
double _evalStop(double coeff, double spreadPx) =>
    (kClusterMinRadiusPx + coeff * spreadPx)
        .clamp(kClusterMinRadiusPx, kClusterPx / 2);

void main() {
  const testLat = 51.5;

  group('clusterRadiusExpression', () {
    test('returns a non-empty list expression', () {
      final expr = clusterRadiusExpression();
      expect(expr, isNotEmpty);
      expect(expr.first, 'interpolate');
    });

    test('expression references spreadPx property', () {
      final expr = clusterRadiusExpression();
      final asString = expr.toString();
      expect(asString, contains('spreadPx'));
    });

    test('expression does not reference radius property', () {
      final expr = clusterRadiusExpression();
      expect(expr.toString(), isNot(contains("'radius'")));
      expect(expr.toString(), isNot(contains('"radius"')));
    });
  });

  group('stop formula at zoom 15 matches clusterMarkerRadius', () {
    final mPP = metresPerPixel(15.0, testLat);
    final absorptionMetres = absorptionRadiusMetres(kClusterPx, 15.0, testLat);

    for (final spread in [0.0, absorptionMetres / 4, absorptionMetres / 2, absorptionMetres]) {
      test('spread=$spread', () {
        final spreadPx = spread / mPP;
        final fromExpr = _evalStop(kStopCoeff15, spreadPx);
        final fromDart = clusterMarkerRadius(
          spread: spread,
          absorptionRadius: absorptionMetres,
        );
        expect(fromExpr, closeTo(fromDart, 1e-9));
      });
    }

    test('spread beyond absorptionMetres is clamped to maxPx', () {
      final spreadPx = (absorptionMetres * 2) / mPP;
      expect(_evalStop(kStopCoeff15, spreadPx), closeTo(kClusterPx / 2, 1e-9));
    });
  });

  group('stop formula at zoom 21 matches clusterMarkerRadius', () {
    final mPP15 = metresPerPixel(15.0, testLat);
    final absorptionMetres21 = absorptionRadiusMetres(kClusterPx, 21.0, testLat);

    for (final spread in [0.0, absorptionMetres21 / 2, absorptionMetres21]) {
      test('spread=$spread', () {
        // spreadPx is always normalised at zoom 15
        final spreadPx = spread / mPP15;
        final fromExpr = _evalStop(kStopCoeff21, spreadPx);
        final fromDart = clusterMarkerRadius(
          spread: spread,
          absorptionRadius: absorptionMetres21,
        );
        expect(fromExpr, closeTo(fromDart, 1e-9));
      });
    }
  });

  group('spreadPx formula', () {
    test('singleton (spread=0) gives spreadPx=0', () {
      expect(spreadPxFromMetres(0, testLat), equals(0.0));
    });

    test('spread equal to absorptionR at zoom 15 gives spreadPx = kClusterPx', () {
      final absorptionMetres = absorptionRadiusMetres(kClusterPx, 15.0, testLat);
      expect(
        spreadPxFromMetres(absorptionMetres, testLat),
        closeTo(kClusterPx, 1e-9),
      );
    });

    test('result is lat-dependent (equatorial gives smaller spreadPx than London)', () {
      const spread = 50.0;
      final atLondon = spreadPxFromMetres(spread, 51.5);
      final atEquator = spreadPxFromMetres(spread, 0.0);
      // At the equator, metresPerPixel is larger → spreadPx is smaller.
      expect(atEquator, lessThan(atLondon));
    });
  });
}
