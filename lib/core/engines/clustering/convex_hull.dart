import 'dart:math';

/// Convex hull of [points] via Andrew's monotone chain, returned
/// counter-clockwise starting from the leftmost-lowest point. Duplicate and
/// collinear points are dropped from the boundary — a fully collinear input
/// hulls down to its two extreme endpoints. Fewer than 3 points can't bound
/// an area, so [points] is returned unchanged.
List<Point<double>> convexHull(List<Point<double>> points) {
  if (points.length < 3) return points;

  final sorted = [...points]
    ..sort((a, b) {
      final byX = a.x.compareTo(b.x);
      return byX != 0 ? byX : a.y.compareTo(b.y);
    });

  final lower = <Point<double>>[];
  for (final p in sorted) {
    while (lower.length >= 2 &&
        _cross(lower[lower.length - 2], lower[lower.length - 1], p) <= 0) {
      lower.removeLast();
    }
    lower.add(p);
  }

  final upper = <Point<double>>[];
  for (final p in sorted.reversed) {
    while (upper.length >= 2 &&
        _cross(upper[upper.length - 2], upper[upper.length - 1], p) <= 0) {
      upper.removeLast();
    }
    upper.add(p);
  }

  // Each chain's last point is the other chain's first, so dropping it once
  // both are built avoids double-counting the seam.
  lower.removeLast();
  upper.removeLast();
  return [...lower, ...upper];
}

/// Cross product of `O→A` and `O→B` — positive for a counter-clockwise turn,
/// negative for clockwise, zero when the three points are collinear.
double _cross(Point<double> o, Point<double> a, Point<double> b) =>
    (a.x - o.x) * (b.y - o.y) - (a.y - o.y) * (b.x - o.x);
