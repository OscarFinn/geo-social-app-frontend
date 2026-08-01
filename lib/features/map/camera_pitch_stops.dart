import 'dart:math' as math;
import 'dart:ui' show lerpDouble;

/// How far below a stop a tilt still counts as sitting on it, so a tap from a
/// drag's resting place just short of a stop moves on rather than re-selecting
/// it. Tunable.
const double kPitchStopToleranceDegrees = 1.0;

/// The tilt stops a pitch tap steps through, ascending from flat to
/// [maxTiltDegrees] inclusive.
///
/// Spaced evenly in `cos(tilt)`, the ground plane's foreshortening factor and
/// so the quantity tilt visually changes, rather than in degrees — which is
/// why the degree steps narrow as tilt rises.
List<double> pitchStopsDegrees({
  required int count,
  required double maxTiltDegrees,
}) {
  assert(count >= 2, 'a stop list needs at least flat and the top of range');
  final cosMax = math.cos(maxTiltDegrees * math.pi / 180);
  return [
    // Stated, not derived: acos(cos(x)) drifts by a rounding step.
    0.0,
    for (var i = 1; i < count - 1; i++)
      math.acos(lerpDouble(1.0, cosMax, i / (count - 1))!) * 180 / math.pi,
    maxTiltDegrees,
  ];
}

/// The stop a tap from [tiltDegrees] lands on: the first of [stops] above it,
/// wrapping to the flat stop once there is nothing higher left.
double nextPitchStop(
  double tiltDegrees, {
  required List<double> stops,
  double toleranceDegrees = kPitchStopToleranceDegrees,
}) {
  for (final stop in stops) {
    if (stop > tiltDegrees + toleranceDegrees) return stop;
  }
  return stops.first;
}
