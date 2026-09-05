import 'dart:math';

/// Cuts the convex, counter-clockwise ring [hull] down towards [targetPoints]
/// by growing it, never by cutting corners off, so everything it enclosed
/// stays enclosed. Each step replaces one edge with the meeting point of its
/// two neighbours, cheapest added area first, and only where that point
/// passes [inside] and adds under [maxAddedAreaFrac] of the current area.
List<Point<double>> simplifyHullOutward(
  List<Point<double>> hull,
  bool Function(Point<double>) inside, {
  required int targetPoints,
  required double maxAddedAreaFrac,
}) {
  if (hull.length <= targetPoints || hull.length <= 3) return hull;

  var ring = hull;
  while (ring.length > targetPoints && ring.length > 3) {
    final area = _ringArea(ring);
    final areaBudget = maxAddedAreaFrac * area;

    var bestEdge = -1;
    var bestAdded = double.infinity;
    Point<double>? bestMeet;
    for (var i = 0; i < ring.length; i++) {
      final n = ring.length;
      final a = ring[(i - 1 + n) % n];
      final b = ring[i];
      final c = ring[(i + 1) % n];
      final d = ring[(i + 2) % n];

      final m = _meet(a, b, d, c);
      if (m == null) continue;
      final added = _triangleArea(b, m, c);
      if (added > areaBudget || added >= bestAdded) continue;
      if (!inside(m)) continue;

      bestEdge = i;
      bestAdded = added;
      bestMeet = m;
    }
    if (bestEdge < 0) break;

    final next = <Point<double>>[];
    for (var i = 0; i < ring.length; i++) {
      if (i == (bestEdge + 1) % ring.length) continue;
      next.add(i == bestEdge ? bestMeet! : ring[i]);
    }
    ring = next;
  }
  return ring;
}

/// Where ray `a → b` extended past [b] crosses ray `d → c` extended past [c],
/// or null when the two are parallel or would only meet behind one of them —
/// a meeting point that lies back inside the ring is no simplification.
Point<double>? _meet(
  Point<double> a,
  Point<double> b,
  Point<double> d,
  Point<double> c,
) {
  final ux = b.x - a.x;
  final uy = b.y - a.y;
  final vx = c.x - d.x;
  final vy = c.y - d.y;
  final denom = ux * vy - uy * vx;
  if (denom == 0) return null;

  final wx = c.x - b.x;
  final wy = c.y - b.y;
  final t = (wx * vy - wy * vx) / denom;
  final s = (wx * uy - wy * ux) / denom;
  if (t <= 0 || s <= 0) return null;
  return Point(b.x + t * ux, b.y + t * uy);
}

double _triangleArea(Point<double> a, Point<double> b, Point<double> c) =>
    ((b.x - a.x) * (c.y - a.y) - (b.y - a.y) * (c.x - a.x)).abs() / 2;

double _ringArea(List<Point<double>> ring) {
  var twice = 0.0;
  for (var i = 0; i < ring.length; i++) {
    final p = ring[i];
    final q = ring[(i + 1) % ring.length];
    twice += p.x * q.y - q.x * p.y;
  }
  return twice.abs() / 2;
}
