import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:geo_social/core/engines/clustering/hull_simplify.dart';
import 'package:geo_social/core/engines/clustering/zoom_radius.dart';

/// A CCW regular polygon of [n] vertices, radius [r] about the origin.
List<Point<double>> regularPolygon(int n, double r) => [
  for (var i = 0; i < n; i++)
    Point(r * cos(2 * pi * i / n), r * sin(2 * pi * i / n)),
];

/// A CCW long thin hull: two gently bowed flanks [halfWidth] either side of
/// the x axis, [sag] apart at the middle, closed by a short edge at each end.
/// The flanks meet those end edges almost in line, which is the shape whose
/// ends shoot far out when they are extended to meet.
List<Point<double>> sliver(int n, double a, double halfWidth, double sag) {
  final k = n ~/ 2;
  double bow(double x) => sag * (1 - (x / a) * (x / a));
  final xs = [for (var i = 0; i < k; i++) -a + 2 * a * i / (k - 1)];
  return [
    for (final x in xs) Point(x, -halfWidth - bow(x)),
    for (final x in xs.reversed) Point(x, halfWidth + bow(x)),
  ];
}

bool alwaysInside(Point<double> p) => true;

double signedArea(List<Point<double>> ring) {
  var twice = 0.0;
  for (var i = 0; i < ring.length; i++) {
    final p = ring[i];
    final q = ring[(i + 1) % ring.length];
    twice += p.x * q.y - q.x * p.y;
  }
  return twice / 2;
}

/// Every turn is a left turn and the ring winds counter-clockwise.
void expectConvexCcw(List<Point<double>> ring) {
  expect(signedArea(ring), greaterThan(0));
  for (var i = 0; i < ring.length; i++) {
    final a = ring[i];
    final b = ring[(i + 1) % ring.length];
    final c = ring[(i + 2) % ring.length];
    final cross = (b.x - a.x) * (c.y - a.y) - (b.y - a.y) * (c.x - a.x);
    expect(cross, greaterThan(0), reason: 'vertex ${(i + 1) % ring.length}');
  }
}

/// Point-in-convex-CCW-polygon, with [tolerance] metres of slack so a point
/// sitting on an edge counts as inside.
bool insideRing(List<Point<double>> ring, Point<double> p, double tolerance) {
  for (var i = 0; i < ring.length; i++) {
    final a = ring[i];
    final b = ring[(i + 1) % ring.length];
    final edge = sqrt((b.x - a.x) * (b.x - a.x) + (b.y - a.y) * (b.y - a.y));
    final cross = (b.x - a.x) * (p.y - a.y) - (b.y - a.y) * (p.x - a.x);
    if (cross < -tolerance * edge) return false;
  }
  return true;
}

void main() {
  final target = kHullSimplifyTargetPoints;
  // Well above the target however it is retuned, and no smaller than the
  // hulls the clustering pass actually produces.
  final bigCount = max(64, target * 4);

  group('simplifyHullOutward', () {
    test('a hull at or under the target comes back untouched', () {
      for (final n in {2, 3, target - 1, target}) {
        expect(
          simplifyHullOutward(
            regularPolygon(n, 100),
            alwaysInside,
            targetPoints: target,
            maxAddedAreaFrac: 1,
          ),
          regularPolygon(n, 100),
          reason: '$n vertices',
        );
      }
    });

    test('an unconstrained hull reaches the target and still encloses its '
        'input', () {
      final hull = regularPolygon(bigCount, 500);
      final out = simplifyHullOutward(
        hull,
        alwaysInside,
        targetPoints: target,
        maxAddedAreaFrac: double.infinity,
      );

      expect(out.length, target);
      expectConvexCcw(out);
      for (final v in hull) {
        expect(insideRing(out, v, 1e-6), isTrue);
      }
    });

    test('nothing is removed when the cell ends at the hull', () {
      final hull = regularPolygon(bigCount, 500);
      // Every meeting point of two extended edges lies outside the hull, so
      // this rejects every candidate.
      bool inside(Point<double> p) => insideRing(hull, p, 0);

      expect(
        simplifyHullOutward(
          hull,
          inside,
          targetPoints: target,
          maxAddedAreaFrac: double.infinity,
        ),
        hull,
      );
    });

    test('a half-plane cutting close to one side keeps that side', () {
      final hull = regularPolygon(bigCount, 500);
      final maxX = hull.map((p) => p.x).reduce(max);
      bool inside(Point<double> p) => p.x <= maxX;

      final out = simplifyHullOutward(
        hull,
        inside,
        targetPoints: target,
        maxAddedAreaFrac: double.infinity,
      );

      expect(out.length, lessThan(hull.length));
      expect(out.length, greaterThanOrEqualTo(target));
      for (final v in out) {
        expect(inside(v), isTrue);
      }
      expect(out, contains(hull.firstWhere((p) => p.x == maxX)));
      expectConvexCcw(out);
    });

    test('a long thin hull keeps its pointed ends', () {
      const halfLength = 2000.0;
      final hull = sliver(bigCount, halfLength, 20, 2);

      final out = simplifyHullOutward(
        hull,
        alwaysInside,
        targetPoints: target,
        maxAddedAreaFrac: kHullSimplifyMaxAddedAreaFrac,
      );

      // The ends are where the flanks run almost in line, so extending them
      // to meet is the most expensive removal there is and never wins.
      expect(out.map((p) => p.x.abs()).reduce(max), halfLength);
      for (final v in hull) {
        expect(insideRing(out, v, 1e-6), isTrue);
      }
      expectConvexCcw(out);
    });

    test('a removal that would add too much area is not taken', () {
      final hull = regularPolygon(bigCount, 500);
      // Small enough to stop the run before it reaches the target, whatever
      // the target is retuned to.
      const frac = 0.0001;

      final out = simplifyHullOutward(
        hull,
        alwaysInside,
        targetPoints: target,
        maxAddedAreaFrac: frac,
      );

      expect(out.length, greaterThan(target));
      expect(out.length, lessThan(hull.length));
      expect(
        signedArea(out),
        lessThanOrEqualTo(
          signedArea(hull) * pow(1 + frac, hull.length - out.length),
        ),
      );
      expectConvexCcw(out);
    });
  });
}
