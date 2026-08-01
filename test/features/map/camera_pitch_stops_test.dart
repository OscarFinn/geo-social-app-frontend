import 'dart:math' as math;

import 'package:flutter_test/flutter_test.dart';
import 'package:geo_social/features/map/camera_pitch_stops.dart';

double _cosOf(double degrees) => math.cos(degrees * math.pi / 180);

void main() {
  group('pitchStopsDegrees', () {
    test('given three stops over a 60° range, then the middle stop is the '
        'tilt whose foreshortening sits halfway between flat and full', () {
      final stops = pitchStopsDegrees(count: 3, maxTiltDegrees: 60);

      expect(stops, hasLength(3));
      expect(stops[0], closeTo(0.0, 1e-9));
      expect(stops[1], closeTo(41.4096, 1e-3));
      expect(stops[2], closeTo(60.0, 1e-9));
    });

    test('given any stop count, then consecutive stops are evenly spaced in '
        'cos(tilt), not in degrees', () {
      for (final count in [2, 3, 4, 6]) {
        final stops = pitchStopsDegrees(count: count, maxTiltDegrees: 60);
        final cosSteps = [
          for (var i = 1; i < stops.length; i++)
            _cosOf(stops[i - 1]) - _cosOf(stops[i]),
        ];

        for (final step in cosSteps) {
          expect(step, closeTo(cosSteps.first, 1e-9), reason: 'count $count');
        }
      }
    });

    test('given more than two stops, then the degree steps narrow as tilt '
        'rises', () {
      final stops = pitchStopsDegrees(count: 4, maxTiltDegrees: 60);
      final degreeSteps = [
        for (var i = 1; i < stops.length; i++) stops[i] - stops[i - 1],
      ];

      expect(degreeSteps[1], lessThan(degreeSteps[0]));
      expect(degreeSteps[2], lessThan(degreeSteps[1]));
    });

    test('given any stop count, then the ends are exactly flat and the top '
        'of the range', () {
      for (final count in [2, 3, 5]) {
        final stops = pitchStopsDegrees(count: count, maxTiltDegrees: 55);

        expect(stops.first, 0.0, reason: 'count $count');
        expect(stops.last, 55.0, reason: 'count $count');
      }
    });
  });

  group('nextPitchStop', () {
    final stops = pitchStopsDegrees(count: 3, maxTiltDegrees: 60);

    test('given a tilt below a stop, then that stop is selected', () {
      expect(nextPitchStop(0, stops: stops), closeTo(41.4096, 1e-3));
      expect(nextPitchStop(30, stops: stops), closeTo(41.4096, 1e-3));
      expect(nextPitchStop(50, stops: stops), 60.0);
    });

    test('given a tilt at the top stop, then it wraps to flat', () {
      expect(nextPitchStop(60, stops: stops), 0.0);
    });

    test(
      // Without the tolerance a tap here re-selects the stop it is already on
      // and reads as a dead button.
      'given a tilt just short of a stop, then the stop after it is selected',
      () {
        expect(nextPitchStop(41.0, stops: stops), 60.0);
        expect(nextPitchStop(41.4, stops: stops), 60.0);
      },
    );

    test('given a tilt past the top of the range, then it wraps to flat', () {
      expect(nextPitchStop(75, stops: stops), 0.0);
    });
  });
}
