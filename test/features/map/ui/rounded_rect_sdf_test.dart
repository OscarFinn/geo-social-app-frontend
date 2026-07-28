import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:geo_social/features/map/ui/marker/rounded_rect_sdf.dart';

void main() {
  group('roundedRectSignedDistance', () {
    const size = Size(80, 80);

    test('centre of an unrounded box is negative by the half-extent', () {
      final d = roundedRectSignedDistance(const Offset(40, 40), size, 0);
      expect(d, closeTo(-40, 1e-9));
    });

    test('a point on a flat edge is zero regardless of corner radius', () {
      // (80, 40) sits on the right edge, far from any corner — rounding a
      // corner never moves a flat edge.
      final unrounded = roundedRectSignedDistance(
        const Offset(80, 40),
        size,
        0,
      );
      final rounded = roundedRectSignedDistance(const Offset(80, 40), size, 16);
      expect(unrounded, closeTo(0, 1e-9));
      expect(rounded, closeTo(0, 1e-9));
    });

    test('a point outside the box is positive by its distance to the edge', () {
      final d = roundedRectSignedDistance(const Offset(100, 40), size, 0);
      expect(d, closeTo(20, 1e-9));
    });

    test('rounding pushes the sharp corner outside the shape', () {
      // The box corner (80, 80) is inside an unrounded box (distance 0) but
      // outside once that corner is rounded off.
      final unrounded = roundedRectSignedDistance(
        const Offset(80, 80),
        size,
        0,
      );
      final rounded = roundedRectSignedDistance(const Offset(80, 80), size, 16);
      expect(unrounded, closeTo(0, 1e-9));
      expect(rounded, greaterThan(0));
      // Closed form: at the box corner, q = (radius, radius), so distance is
      // radius*sqrt(2) - radius.
      expect(rounded, closeTo(16 * (Offset(1, 1).distance - 1), 1e-9));
    });

    test(
      'deep inside a rounded box is still negative by roughly the half-extent',
      () {
        final d = roundedRectSignedDistance(const Offset(40, 40), size, 16);
        expect(d, lessThan(-30));
      },
    );
  });

  group('encodeSdfAlpha', () {
    test('distance zero is exactly the edge byte', () {
      expect(encodeSdfAlpha(0), kSdfEdgeByte);
    });

    test('deep inside (at or past -spread) saturates to 255', () {
      expect(encodeSdfAlpha(-6, spreadPx: 6), 255);
      expect(encodeSdfAlpha(-100, spreadPx: 6), 255);
    });

    test('deep outside (at or past +spread) saturates to 0', () {
      expect(encodeSdfAlpha(6, spreadPx: 6), 0);
      expect(encodeSdfAlpha(100, spreadPx: 6), 0);
    });

    test('ramps linearly toward each saturation point', () {
      // Halfway inside: halfway between the edge byte and 255.
      final halfInside = encodeSdfAlpha(-3, spreadPx: 6);
      expect(halfInside, ((kSdfEdgeByte + 255) / 2).round());

      // Halfway outside: halfway between the edge byte and 0.
      final halfOutside = encodeSdfAlpha(3, spreadPx: 6);
      expect(halfOutside, (kSdfEdgeByte / 2).round());
    });

    test(
      'the split around the edge is asymmetric, not a plain midpoint ramp',
      () {
        // A naive symmetric encoder would centre on 128; this one doesn't.
        expect(kSdfEdgeByte, isNot(128));
        expect(encodeSdfAlpha(0), greaterThan(128));
      },
    );
  });
}
