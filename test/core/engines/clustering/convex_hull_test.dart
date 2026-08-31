import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:geo_social/core/engines/clustering/convex_hull.dart';

/// Flat interleaved (x, y) buffer for [points], addressed by the row indexes
/// `0 .. points.length - 1` — the shape the clustering pass already holds its
/// projected coordinates in.
Float64List _coords(List<(double, double)> points) {
  final buf = Float64List(points.length * 2);
  for (var i = 0; i < points.length; i++) {
    buf[2 * i] = points[i].$1;
    buf[2 * i + 1] = points[i].$2;
  }
  return buf;
}

List<int> _rows(List<(double, double)> points) => [
  for (var i = 0; i < points.length; i++) i,
];

/// [rows] in the ascending-(x, y, row-index) order `convexHull` now requires
/// its input pre-sorted into — derived from the coordinates themselves by
/// the same rule the sweep order applies, never hand-ordered.
List<int> _sortRowsBy(List<int> rows, Float64List coords) =>
    [...rows]..sort((a, b) {
      final byX = coords[2 * a].compareTo(coords[2 * b]);
      if (byX != 0) return byX;
      final byY = coords[2 * a + 1].compareTo(coords[2 * b + 1]);
      if (byY != 0) return byY;
      return a.compareTo(b);
    });

/// [_rows] pre-sorted for [points] — see [_sortRowsBy].
List<int> _sortedRows(List<(double, double)> points) =>
    _sortRowsBy(_rows(points), _coords(points));

/// The (x, y) pairs [rows] names, so an expectation reads as coordinates
/// rather than as indexes into a fixture.
List<(double, double)> _at(List<int> rows, Float64List coords) => [
  for (final r in rows) (coords[2 * r], coords[2 * r + 1]),
];

void main() {
  group('convexHull', () {
    group('given fewer than 3 points', () {
      test('given no points, then it returns the input unchanged', () {
        final points = <(double, double)>[];
        final rows = _rows(points);
        expect(convexHull(rows, _coords(points)), same(rows));
      });

      test('given one point, then it returns the input unchanged', () {
        final points = [(1.0, 2.0)];
        final rows = _rows(points);
        expect(convexHull(rows, _coords(points)), same(rows));
      });

      test('given two points, then it returns the input unchanged', () {
        final points = [(0.0, 0.0), (5.0, 5.0)];
        final rows = _rows(points);
        expect(convexHull(rows, _coords(points)), same(rows));
      });
    });

    group('given a known point set', () {
      test('when hulled, then it returns exactly the triangle, CCW', () {
        final points = [(0.0, 0.0), (4.0, 0.0), (0.0, 3.0)];
        final coords = _coords(points);
        expect(_at(convexHull(_sortedRows(points), coords), coords), [
          (0.0, 0.0),
          (4.0, 0.0),
          (0.0, 3.0),
        ]);
      });
    });

    group('given a square with interior points', () {
      test('when hulled, then only the four corners remain, CCW', () {
        final points = [
          (0.0, 0.0),
          (10.0, 0.0),
          (10.0, 10.0),
          (0.0, 10.0),
          (5.0, 5.0), // dead centre
          (5.0, 0.0), // edge midpoint
        ];
        final coords = _coords(points);
        expect(_at(convexHull(_sortedRows(points), coords), coords), [
          (0.0, 0.0),
          (10.0, 0.0),
          (10.0, 10.0),
          (0.0, 10.0),
        ]);
      });
    });

    group('given collinear points', () {
      test('when hulled, then only the two extreme endpoints remain', () {
        final points = [(0.0, 0.0), (1.0, 1.0), (2.0, 2.0), (3.0, 3.0)];
        final coords = _coords(points);
        expect(_at(convexHull(_sortedRows(points), coords), coords), [
          (0.0, 0.0),
          (3.0, 3.0),
        ]);
      });
    });

    group('given duplicate points', () {
      test('when hulled, then duplicates collapse out of the result', () {
        final points = [
          (0.0, 0.0),
          (0.0, 0.0),
          (10.0, 0.0),
          (10.0, 0.0),
          (5.0, 10.0),
        ];
        final coords = _coords(points);
        expect(_at(convexHull(_sortedRows(points), coords), coords), [
          (0.0, 0.0),
          (10.0, 0.0),
          (5.0, 10.0),
        ]);
      });
    });

    group('given rows that are not a whole buffer', () {
      test('when hulled, then rows outside the given subset are ignored and '
          'the result is still row indexes into the shared buffer', () {
        final points = [
          (0.0, 0.0),
          (100.0, 100.0), // out of the subset entirely
          (4.0, 0.0),
          (0.0, 3.0),
          (1.0, 1.0), // interior to the triangle
        ];
        final coords = _coords(points);
        final hull = convexHull(_sortRowsBy([0, 2, 3, 4], coords), coords);
        expect(hull, [0, 2, 3]);
        expect(_at(hull, coords), [(0.0, 0.0), (4.0, 0.0), (0.0, 3.0)]);
      });

      test('the input row list is left in its original order', () {
        final points = [(4.0, 0.0), (0.0, 3.0), (0.0, 0.0), (1.0, 1.0)];
        final rows = _sortRowsBy([0, 1, 2, 3], _coords(points));
        final before = [...rows];
        convexHull(rows, _coords(points));
        expect(rows, before);
      });
    });

    group('given a HullTimingSink', () {
      test('a sub-3-row call still counts toward calls/points, with no sort '
          'time charged', () {
        final points = [(0.0, 0.0), (5.0, 5.0)];
        final coords = _coords(points);
        final sink = HullTimingSink();

        convexHull(_rows(points), coords, sink);

        expect(sink.calls, 1);
        expect(sink.points, points.length);
        expect(sink.sortWatch.elapsedMicroseconds, 0);
      });

      test('a >=3-row call counts toward calls/points, with no sort time '
          'charged', () {
        final points = [(0.0, 0.0), (4.0, 0.0), (0.0, 3.0), (1.0, 1.0)];
        final coords = _coords(points);
        final sink = HullTimingSink();

        convexHull(_sortedRows(points), coords, sink);

        expect(sink.calls, 1);
        expect(sink.points, points.length);
        expect(sink.sortWatch.elapsedMicroseconds, 0);
      });

      test('repeated calls on the same sink accumulate rather than reset', () {
        final small = [(0.0, 0.0), (5.0, 5.0)];
        final big = [(0.0, 0.0), (4.0, 0.0), (0.0, 3.0), (1.0, 1.0)];
        final sink = HullTimingSink();

        convexHull(_rows(small), _coords(small), sink);
        convexHull(_sortedRows(big), _coords(big), sink);

        expect(sink.calls, 2);
        expect(sink.points, small.length + big.length);
      });

      test('omitting the sink changes nothing about the result', () {
        final points = [(0.0, 0.0), (4.0, 0.0), (0.0, 3.0), (1.0, 1.0)];
        final coords = _coords(points);
        expect(
          convexHull(_sortedRows(points), coords, HullTimingSink()),
          convexHull(_sortedRows(points), coords),
        );
      });
    });
  });

  group('polygonCentroid', () {
    test('a unit square → its centre', () {
      final square = [(0.0, 0.0), (1.0, 0.0), (1.0, 1.0), (0.0, 1.0)];
      final coords = _coords(square);
      final c = polygonCentroid(_rows(square), coords);
      expect(c.x, closeTo(0.5, 1e-9));
      expect(c.y, closeTo(0.5, 1e-9));
    });

    test('a triangle → the mean of its three vertices', () {
      final triangle = [(0.0, 0.0), (4.0, 0.0), (0.0, 3.0)];
      final coords = _coords(triangle);
      final c = polygonCentroid(_rows(triangle), coords);
      expect(c.x, closeTo((0.0 + 4.0 + 0.0) / 3, 1e-9));
      expect(c.y, closeTo((0.0 + 0.0 + 3.0) / 3, 1e-9));
    });

    test('an axis-offset rectangle → its known centre', () {
      final rect = [(10.0, 20.0), (16.0, 20.0), (16.0, 24.0), (10.0, 24.0)];
      final coords = _coords(rect);
      final c = polygonCentroid(_rows(rect), coords);
      expect(c.x, closeTo(13.0, 1e-9));
      expect(c.y, closeTo(22.0, 1e-9));
    });
  });
}
