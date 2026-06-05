import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:geo_social/clustering/kd_tree.dart';

void main() {
  group('KdTree.within', () {
    group('given an empty tree', () {
      test('when queried, then it returns no indices', () {
        final tree = KdTree(const []);
        expect(tree.within(0, 0, 100), isEmpty);
      });
    });

    group('given a single point', () {
      test('when the query covers it, then it is returned', () {
        final tree = KdTree(const [Point(10, 10)]);
        expect(tree.within(12, 12, 5), [0]);
      });

      test('when the query excludes it, then nothing is returned', () {
        final tree = KdTree(const [Point(10, 10)]);
        expect(tree.within(100, 100, 5), isEmpty);
      });
    });

    group('given several spread-out points', () {
      final pts = const [
        Point(0.0, 0.0),
        Point(10.0, 0.0),
        Point(0.0, 10.0),
        Point(100.0, 100.0),
        Point(5.0, 5.0),
      ];

      test('when queried, then only points within the radius come back', () {
        final tree = KdTree(pts);
        final got = tree.within(0, 0, 8)..sort();
        expect(got, [0, 4]); // (0,0) and (5,5); (5,5) is ~7.07 away
      });
    });

    group('given a point exactly at the query radius', () {
      test('when queried, then it is included (boundary is inclusive)', () {
        final tree = KdTree(const [Point(3.0, 4.0)]); // distance 5 from origin
        expect(tree.within(0, 0, 5), [0]);
      });
    });

    group('given two coincident points', () {
      test('when queried, then both are returned', () {
        final tree = KdTree(const [Point(7.0, 7.0), Point(7.0, 7.0)]);
        final got = tree.within(7, 7, 1)..sort();
        expect(got, [0, 1]);
      });
    });

    group('given random points and queries', () {
      test('when queried, then results match a brute-force scan', () {
        final rng = Random(42);
        final pts = List<Point<double>>.generate(
          1000,
          (_) => Point(rng.nextDouble() * 1000, rng.nextDouble() * 1000),
        );
        final tree = KdTree(pts);

        for (var q = 0; q < 50; q++) {
          final qx = rng.nextDouble() * 1000;
          final qy = rng.nextDouble() * 1000;
          final r = rng.nextDouble() * 200;
          final r2 = r * r;

          final expected = <int>[];
          for (var i = 0; i < pts.length; i++) {
            final dx = pts[i].x - qx;
            final dy = pts[i].y - qy;
            if (dx * dx + dy * dy <= r2) expected.add(i);
          }
          expected.sort();
          final got = tree.within(qx, qy, r)..sort();
          expect(got, expected, reason: 'query $q at ($qx,$qy) r=$r');
        }
      });
    });
  });
}
