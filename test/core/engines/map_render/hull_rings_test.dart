import 'package:flutter_test/flutter_test.dart';

import 'package:geo_social/core/engines/map_render/hull_rings.dart';

const _step = kDefaultHullRingStepFraction;

void main() {
  group('hullRingBandCount', () {
    test('a band per power of ten reached', () {
      expect(hullRingBandCount(1), 1);
      expect(hullRingBandCount(9), 1);
      expect(hullRingBandCount(10), 2);
      expect(hullRingBandCount(1500), 4);
      expect(hullRingBandCount(50000), 5);
    });

    test('an empty cell draws no band', () {
      expect(hullRingBandCount(0), 0);
    });
  });

  group('hullRingSteps', () {
    test('is the fraction of its own decade the count has reached', () {
      // Band 1 spans 1..10, so ten members completes it.
      expect(hullRingSteps(band: 1, count: 1), 0.0);
      expect(hullRingSteps(band: 1, count: 10), 1.0);
      // Band 2 spans 10..100, and is untouched below its own decade.
      expect(hullRingSteps(band: 2, count: 10), 0.0);
      expect(hullRingSteps(band: 2, count: 100), 1.0);
    });

    test('a band already passed stays complete', () {
      expect(hullRingSteps(band: 1, count: 50000), 1.0);
      expect(hullRingSteps(band: 2, count: 50000), 1.0);
    });

    test('only the leading band is mid-travel', () {
      // 1500 completes bands 1-3; band 4 is the one still moving.
      expect(hullRingSteps(band: 3, count: 1500), 1.0);
      expect(hullRingSteps(band: 4, count: 1500), closeTo(0.176, 0.001));
    });

    test('equal ratios travel equal fractions at every scale', () {
      final a =
          hullRingSteps(band: 1, count: 5) - hullRingSteps(band: 1, count: 2);
      final b =
          hullRingSteps(band: 2, count: 50) - hullRingSteps(band: 2, count: 20);
      expect(a, closeTo(b, 1e-9));
    });
  });

  group('hullRingScale', () {
    test('a band is born at the centroid', () {
      expect(hullRingScale(band: 2, count: 10, stepFraction: _step), 0.0);
    });

    test('a completed band holds its resting scale however high the count '
        'climbs after it', () {
      final atCompletion = hullRingScale(
        band: 1,
        count: 10,
        stepFraction: _step,
      );
      final muchLater = hullRingScale(
        band: 1,
        count: 900000,
        stepFraction: _step,
      );
      expect(muchLater, closeTo(atCompletion, 1e-9));
    });

    test('the leading band is a ratio of where it will come to rest', () {
      final resting = hullRingScale(band: 4, count: 10000, stepFraction: _step);
      final travelling = hullRingScale(
        band: 4,
        count: 1500,
        stepFraction: _step,
      );
      expect(travelling, lessThan(resting));
      expect(
        travelling,
        closeTo(resting * hullRingSteps(band: 4, count: 1500), 1e-9),
      );
    });

    test('completed bands nest inward in band order', () {
      const count = 50000; // completes bands 1-4
      final scales = [
        for (var band = 1; band <= 4; band++)
          hullRingScale(band: band, count: count, stepFraction: _step),
      ];
      for (var i = 1; i < scales.length; i++) {
        expect(
          scales[i],
          lessThan(scales[i - 1]),
          reason: 'band ${i + 1} must sit inside band $i',
        );
      }
    });

    test(
      'gaps widen toward the centroid, so deeper bands read as more area',
      () {
        const count = 50000;
        final scales = [
          for (var band = 1; band <= 4; band++)
            hullRingScale(band: band, count: count, stepFraction: _step),
        ];
        final gaps = [
          for (var i = 1; i < scales.length; i++) scales[i - 1] - scales[i],
        ];
        for (var i = 1; i < gaps.length; i++) {
          expect(gaps[i], greaterThan(gaps[i - 1]));
        }
      },
    );
  });
}
