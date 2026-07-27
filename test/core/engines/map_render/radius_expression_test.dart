import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:geo_social/core/engines/clustering/zoom_radius.dart';
import 'package:geo_social/core/engines/map_render/radius_expression.dart';

// Evaluates a stop's arithmetic (the Dart analogue of the MapLibre stop):
//   max(minPx, coeff * coverPx)
double _evalStop(double coeff, double coverPx) =>
    max(kClusterMinRadiusPx, coeff * coverPx);

// Ground truth the GeoJSON expression must reproduce: a marker covers
// kClusterCoverFactor of its catchment radius, in pixels at the current zoom,
// floored at the min tap-target radius. No upper cap — it grows with zoom.
double _groundTruthRadius(double radiusMetres, double zoom, double lat) => max(
  kClusterMinRadiusPx,
  kClusterCoverFactor * radiusMetres / metresPerPixel(zoom, lat),
);

void main() {
  const testLat = 51.5;

  group('clusterRadiusExpression', () {
    test('returns a non-empty interpolate expression', () {
      final expr = clusterRadiusExpression();
      expect(expr, isNotEmpty);
      expect(expr.first, 'interpolate');
    });

    test('expression references coverPx property', () {
      expect(clusterRadiusExpression().toString(), contains('coverPx'));
    });

    test('expression does not reference radius or spread properties', () {
      final asString = clusterRadiusExpression().toString();
      expect(asString, isNot(contains("'radius'")));
      expect(asString, isNot(contains("'spreadPx'")));
    });
  });

  group('clusterRingRadiusExpression', () {
    test('keeps zoom as the top-level interpolate input', () {
      // iOS rejects a "zoom" expression nested inside anything else at style
      // load ("may only be used as input to a top-level step or interpolate"),
      // and Android accepts it — so a regression here only breaks one platform.
      final expr = clusterRingRadiusExpression('ringScale1');
      expect(expr.first, 'interpolate');
      expect(expr[2], ['zoom']);
      expect(
        expr.sublist(3).toString(),
        isNot(contains('zoom')),
        reason: 'zoom must appear once, as the interpolate input',
      );
    });

    test('scales each stop by the named property', () {
      final expr = clusterRingRadiusExpression('ringScale2');
      for (final stop in [expr[4], expr[6]]) {
        expect((stop as List).first, '*');
        expect(stop.last, ['get', 'ringScale2']);
      }
    });

    test('scales outside the minimum-radius floor, not inside it', () {
      // Inside the floor every ring on a small marker would clamp to the same
      // radius and stack on the edge.
      final stop = clusterRingRadiusExpression('ringScale1')[4] as List;
      expect((stop[1] as List).first, 'max');
    });
  });

  group('stop formula matches ground-truth catchment sizing', () {
    // A few catchment radii spanning singleton-ish to large clusters.
    for (final radiusMetres in [50.0, 200.0, 800.0]) {
      test('at kMinZoom, radius=$radiusMetres', () {
        final coverPx = coverPxFromMetres(radiusMetres, testLat);
        expect(
          _evalStop(kCoverCoeffMin, coverPx),
          closeTo(_groundTruthRadius(radiusMetres, kMinZoom, testLat), 1e-9),
        );
      });

      test('at kMaxZoom, radius=$radiusMetres', () {
        // coverPx is normalised at kMinZoom; the top stop carries the zoom factor.
        final coverPx = coverPxFromMetres(radiusMetres, testLat);
        expect(
          _evalStop(kCoverCoeffMax, coverPx),
          closeTo(_groundTruthRadius(radiusMetres, kMaxZoom, testLat), 1e-9),
        );
      });
    }

    test('a tiny catchment is floored at the min radius', () {
      final coverPx = coverPxFromMetres(0.0, testLat);
      expect(_evalStop(kCoverCoeffMin, coverPx), kClusterMinRadiusPx);
    });
  });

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
