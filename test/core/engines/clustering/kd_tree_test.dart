import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:geo_social/core/engines/clustering/kd_tree.dart';

Float64List _flat(List<(double, double)> pts) {
  final c = Float64List(pts.length * 2);
  for (var i = 0; i < pts.length; i++) {
    c[2 * i] = pts[i].$1;
    c[2 * i + 1] = pts[i].$2;
  }
  return c;
}

void main() {
  group('KdTree.within', () {
    group('given an empty tree', () {
      test('when queried, then it returns no indices', () {
        final tree = KdTree(Float64List(0));
        expect(tree.within(0, 0, 100), isEmpty);
      });
    });

    group('given a single point', () {
      test('when the query covers it, then it is returned', () {
        final tree = KdTree(_flat([(10, 10)]));
        expect(tree.within(12, 12, 5), [0]);
      });

      test('when the query excludes it, then nothing is returned', () {
        final tree = KdTree(_flat([(10, 10)]));
        expect(tree.within(100, 100, 5), isEmpty);
      });
    });

    group('given several spread-out points', () {
      // indices: 0=(0,0) 1=(10,0) 2=(0,10) 3=(100,100) 4=(5,5)
      final coords = _flat([(0, 0), (10, 0), (0, 10), (100, 100), (5, 5)]);

      test('when queried, then only points within the radius come back', () {
        final tree = KdTree(coords);
        final got = tree.within(0, 0, 8)..sort();
        expect(got, [0, 4]); // (0,0) and (5,5); (5,5) is ~7.07 away
      });
    });

    group('given a point exactly at the query radius', () {
      test('when queried, then it is included (boundary is inclusive)', () {
        final tree = KdTree(_flat([(3.0, 4.0)])); // distance 5 from origin
        expect(tree.within(0, 0, 5), [0]);
      });
    });

    group('given two coincident points', () {
      test('when queried, then both are returned', () {
        final tree = KdTree(_flat([(7.0, 7.0), (7.0, 7.0)]));
        final got = tree.within(7, 7, 1)..sort();
        expect(got, [0, 1]);
      });
    });

    group('claimed filter', () {
      // Three collinear points at x=0,5,10; all within r=20 of origin.
      late KdTree tree;
      setUp(() => tree = KdTree(_flat([(0, 0), (5, 0), (10, 0)])));

      test('claimed points are excluded from results', () {
        final claimed = [false, true, false];
        final got = tree.within(0, 0, 20, claimed)..sort();
        expect(got, [0, 2]);
      });

      test('all claimed → empty result', () {
        expect(tree.within(0, 0, 20, [true, true, true]), isEmpty);
      });

      test('null claimed (default) returns all points in range', () {
        expect(tree.within(0, 0, 20)..sort(), [0, 1, 2]);
      });
    });

    group('given random points and queries', () {
      test('when queried, then results match a brute-force scan', () {
        final rng = Random(42);
        const n = 1000;
        final xs = List.generate(n, (_) => rng.nextDouble() * 1000);
        final ys = List.generate(n, (_) => rng.nextDouble() * 1000);
        final coords = Float64List(n * 2);
        for (var i = 0; i < n; i++) {
          coords[2 * i] = xs[i];
          coords[2 * i + 1] = ys[i];
        }
        final tree = KdTree(coords);

        for (var q = 0; q < 50; q++) {
          final qx = rng.nextDouble() * 1000;
          final qy = rng.nextDouble() * 1000;
          final r = rng.nextDouble() * 200;
          final r2 = r * r;

          final expected = [
            for (var i = 0; i < n; i++)
              if ((xs[i] - qx) * (xs[i] - qx) + (ys[i] - qy) * (ys[i] - qy) <= r2) i,
          ]..sort();
          final got = tree.within(qx, qy, r)..sort();
          expect(got, expected, reason: 'query $q at ($qx,$qy) r=$r');
        }
      });
    });
  });
}
