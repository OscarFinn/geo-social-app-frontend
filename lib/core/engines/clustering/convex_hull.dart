import 'dart:typed_data';

/// Profiling sink for [convexHull]: [calls] and [points] count every
/// invocation and its input size. [sortWatch] is reported but never runs —
/// kept so timing schemas stay comparable across runs.
class HullTimingSink {
  final Stopwatch sortWatch = Stopwatch();
  int calls = 0;
  int points = 0;
}

/// Convex hull of the points [rows] names (monotone chain), CCW from the
/// leftmost-lowest point; a collinear input hulls to its two extremes, fewer
/// than 3 points return unchanged. [rows] and the returned ring are row
/// indexes into [coords], a flat (x, y) buffer. [rows] must already be
/// sorted ascending by (x, y) — an unchecked caller precondition.
List<int> convexHull(
  List<int> rows,
  Float64List coords, [
  HullTimingSink? sink,
]) {
  sink?.calls++;
  sink?.points += rows.length;
  if (rows.length < 3) return rows;

  final lower = <int>[];
  for (final p in rows) {
    while (lower.length >= 2 &&
        _cross(lower[lower.length - 2], lower[lower.length - 1], p, coords) <=
            0) {
      lower.removeLast();
    }
    lower.add(p);
  }

  final upper = <int>[];
  for (var i = rows.length - 1; i >= 0; i--) {
    final p = rows[i];
    while (upper.length >= 2 &&
        _cross(upper[upper.length - 2], upper[upper.length - 1], p, coords) <=
            0) {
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
double _cross(int o, int a, int b, Float64List coords) {
  final ox = coords[2 * o];
  final oy = coords[2 * o + 1];
  return (coords[2 * a] - ox) * (coords[2 * b + 1] - oy) -
      (coords[2 * a + 1] - oy) * (coords[2 * b] - ox);
}

/// Area centroid of the simple polygon [ring] names (vertices in order, not
/// closed — the last vertex is joined back to the first). Requires a
/// non-degenerate polygon (≥ 3 vertices enclosing non-zero area), which
/// `convexHull` guarantees when it returns ≥ 3 points. [ring] and [coords]
/// carry the same row-index/flat-buffer pairing [convexHull] uses.
({double x, double y}) polygonCentroid(List<int> ring, Float64List coords) {
  var doubleArea = 0.0;
  var cx = 0.0;
  var cy = 0.0;
  for (var i = 0; i < ring.length; i++) {
    final p0 = ring[i];
    final p1 = ring[(i + 1) % ring.length];
    final p0x = coords[2 * p0];
    final p0y = coords[2 * p0 + 1];
    final p1x = coords[2 * p1];
    final p1y = coords[2 * p1 + 1];
    final cross = p0x * p1y - p1x * p0y;
    doubleArea += cross;
    cx += (p0x + p1x) * cross;
    cy += (p0y + p1y) * cross;
  }
  final sixArea = 3 * doubleArea; // 6A, with A = doubleArea / 2
  return (x: cx / sixArea, y: cy / sixArea);
}
