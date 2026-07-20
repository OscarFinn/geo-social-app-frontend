import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:geo_social/core/engines/clustering/convex_hull.dart';

void main() {
  group('convexHull', () {
    group('given fewer than 3 points', () {
      test('given no points, then it returns the input unchanged', () {
        final points = <Point<double>>[];
        expect(convexHull(points), same(points));
      });

      test('given one point, then it returns the input unchanged', () {
        final points = [const Point(1.0, 2.0)];
        expect(convexHull(points), same(points));
      });

      test('given two points, then it returns the input unchanged', () {
        final points = [const Point(0.0, 0.0), const Point(5.0, 5.0)];
        expect(convexHull(points), same(points));
      });
    });

    group('given a known point set', () {
      test('when hulled, then it returns exactly the triangle, CCW', () {
        final points = [
          const Point(0.0, 0.0),
          const Point(4.0, 0.0),
          const Point(0.0, 3.0),
        ];
        expect(convexHull(points), [
          const Point(0.0, 0.0),
          const Point(4.0, 0.0),
          const Point(0.0, 3.0),
        ]);
      });
    });

    group('given a square with interior points', () {
      test('when hulled, then only the four corners remain, CCW', () {
        final points = [
          const Point(0.0, 0.0),
          const Point(10.0, 0.0),
          const Point(10.0, 10.0),
          const Point(0.0, 10.0),
          const Point(5.0, 5.0), // dead centre
          const Point(5.0, 0.0), // edge midpoint
        ];
        expect(convexHull(points), [
          const Point(0.0, 0.0),
          const Point(10.0, 0.0),
          const Point(10.0, 10.0),
          const Point(0.0, 10.0),
        ]);
      });
    });

    group('given collinear points', () {
      test('when hulled, then only the two extreme endpoints remain', () {
        final points = [
          const Point(0.0, 0.0),
          const Point(1.0, 1.0),
          const Point(2.0, 2.0),
          const Point(3.0, 3.0),
        ];
        expect(convexHull(points), [
          const Point(0.0, 0.0),
          const Point(3.0, 3.0),
        ]);
      });
    });

    group('given duplicate points', () {
      test('when hulled, then duplicates collapse out of the result', () {
        final points = [
          const Point(0.0, 0.0),
          const Point(0.0, 0.0),
          const Point(10.0, 0.0),
          const Point(10.0, 0.0),
          const Point(5.0, 10.0),
        ];
        expect(convexHull(points), [
          const Point(0.0, 0.0),
          const Point(10.0, 0.0),
          const Point(5.0, 10.0),
        ]);
      });
    });
  });
}
