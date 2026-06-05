import 'dart:math';
import 'dart:typed_data';

/// Static, flat (array-backed) 2D kd-tree for radius queries over a fixed point
/// set — the kdbush layout used by Mapbox/supercluster.
///
/// Build-once, query-many: the tree is rebuilt only when point *positions*
/// change (score/sort changes don't touch it). Coordinates are expected in a
/// flat metric space (see `LocalProjection`), so [within] is a plain Euclidean
/// radius query. Scales to hundreds of thousands of points where an O(n²)
/// pairwise scan would not.
class KdTree {
  /// Builds the index over [points] (index-aligned with the caller's own list).
  /// The returned indices from [within] are positions into [points].
  KdTree(List<Point<double>> points, {this.nodeSize = 64})
      : _ids = Int32List(points.length),
        _coords = Float64List(points.length * 2) {
    for (var i = 0; i < points.length; i++) {
      _ids[i] = i;
      _coords[2 * i] = points[i].x;
      _coords[2 * i + 1] = points[i].y;
    }
    if (points.length > 1) _build(0, points.length - 1, 0);
  }

  final int nodeSize;

  /// Point indices, reordered in place by the kd-tree build.
  final Int32List _ids;

  /// Flattened (x, y) pairs keyed by *original* point index — never reordered,
  /// so it is addressed via `_ids`.
  final Float64List _coords;

  double _axisVal(int slot, int axis) => _coords[2 * _ids[slot] + axis];

  void _swap(int a, int b) {
    final t = _ids[a];
    _ids[a] = _ids[b];
    _ids[b] = t;
  }

  /// Recursively partitions [left, right] so each split node holds the median on
  /// the current [axis], with children on alternating axes.
  void _build(int left, int right, int axis) {
    if (right - left <= nodeSize) return;
    final m = left + ((right - left) >> 1);
    _select(m, left, right, axis);
    _build(left, m - 1, 1 - axis);
    _build(m + 1, right, 1 - axis);
  }

  /// Hoare-partition quickselect: arranges `_ids[left..right]` so the element at
  /// [k] sits in its sorted position on [axis]. Strict comparisons keep
  /// coincident points (equal coordinates) correct.
  void _select(int k, int left, int right, int axis) {
    while (right > left) {
      final pivot = _axisVal(left + ((right - left) >> 1), axis);
      var i = left;
      var j = right;
      do {
        while (_axisVal(i, axis) < pivot) {
          i++;
        }
        while (_axisVal(j, axis) > pivot) {
          j--;
        }
        if (i <= j) {
          _swap(i, j);
          i++;
          j--;
        }
      } while (i <= j);
      if (k <= j) {
        right = j;
      } else if (k >= i) {
        left = i;
      } else {
        break;
      }
    }
  }

  /// Returns the original indices of every point within [r] of ([qx], [qy]).
  /// Boundary is inclusive (distance == r is a hit).
  List<int> within(double qx, double qy, double r) {
    final result = <int>[];
    if (_ids.isEmpty) return result;
    final r2 = r * r;
    // Stack of [left, right, axis] node ranges to visit.
    final stack = <int>[0, _ids.length - 1, 0];
    while (stack.isNotEmpty) {
      final axis = stack.removeLast();
      final right = stack.removeLast();
      final left = stack.removeLast();

      if (right - left <= nodeSize) {
        for (var i = left; i <= right; i++) {
          final id = _ids[i];
          if (_sqDist(_coords[2 * id], _coords[2 * id + 1], qx, qy) <= r2) {
            result.add(id);
          }
        }
        continue;
      }

      final m = left + ((right - left) >> 1);
      final id = _ids[m];
      final x = _coords[2 * id];
      final y = _coords[2 * id + 1];
      if (_sqDist(x, y, qx, qy) <= r2) result.add(id);

      final nextAxis = 1 - axis;
      final coord = axis == 0 ? qx : qy;
      final split = axis == 0 ? x : y;
      if (coord - r <= split) {
        stack
          ..add(left)
          ..add(m - 1)
          ..add(nextAxis);
      }
      if (coord + r >= split) {
        stack
          ..add(m + 1)
          ..add(right)
          ..add(nextAxis);
      }
    }
    return result;
  }

  static double _sqDist(double ax, double ay, double bx, double by) {
    final dx = ax - bx;
    final dy = ay - by;
    return dx * dx + dy * dy;
  }
}
