import 'dart:typed_data';

/// Static, flat (array-backed) 2D kd-tree for radius queries over a fixed
/// point set — the kdbush layout used by Mapbox/supercluster.
///
/// Build-once, query-many: the tree is rebuilt only when point *positions*
/// change (the fingerprint guard in ClusterIndexNotifier enforces this).
/// Coordinates are expected in a flat metric space (see `LocalProjection`),
/// so [within] is a plain Euclidean radius query.
class KdTree {
  /// Builds the index over [coords], a flat Float64List of interleaved (x, y)
  /// pairs. Length must be even; indices returned by [within] are point
  /// indices (0 … coords.length/2 − 1), aligned with the caller's own arrays.
  KdTree(Float64List coords, {this.nodeSize = 64})
      : _n = coords.length ~/ 2,
        _ids = Int32List(coords.length ~/ 2),
        _coords = coords {
    for (var i = 0; i < _n; i++) {
      _ids[i] = i;
    }
    if (_n > 1) _build(0, _n - 1, 0);
  }

  final int nodeSize;
  final int _n;
  final Int32List _ids;

  /// Flat (x, y) pairs keyed by *original* point index — never reordered,
  /// addressed via `_ids`.
  final Float64List _coords;

  double _axisVal(int slot, int axis) => _coords[2 * _ids[slot] + axis];

  void _swap(int a, int b) {
    final t = _ids[a];
    _ids[a] = _ids[b];
    _ids[b] = t;
  }

  void _build(int left, int right, int axis) {
    if (right - left <= nodeSize) return;
    final m = left + ((right - left) >> 1);
    _select(m, left, right, axis);
    _build(left, m - 1, 1 - axis);
    _build(m + 1, right, 1 - axis);
  }

  void _select(int k, int left, int right, int axis) {
    while (right > left) {
      final pivot = _axisVal(left + ((right - left) >> 1), axis);
      var i = left;
      var j = right;
      do {
        while (_axisVal(i, axis) < pivot) { i++; }
        while (_axisVal(j, axis) > pivot) { j--; }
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
  ///
  /// [claimed] is an optional filter: if supplied, points whose index is
  /// `claimed[i] == true` are excluded from the result without being added
  /// to the return list — avoiding result-list churn in dense bins where most
  /// kd-tree hits are already claimed.
  List<int> within(double qx, double qy, double r, [List<bool>? claimed]) {
    final result = <int>[];
    if (_n == 0) return result;
    final r2 = r * r;
    final stack = <int>[0, _n - 1, 0];
    while (stack.isNotEmpty) {
      final axis = stack.removeLast();
      final right = stack.removeLast();
      final left = stack.removeLast();

      if (right - left <= nodeSize) {
        for (var i = left; i <= right; i++) {
          final id = _ids[i];
          if (claimed != null && claimed[id]) continue;
          if (_sqDist(_coords[2 * id], _coords[2 * id + 1], qx, qy) <= r2) {
            result.add(id);
          }
        }
        continue;
      }

      final m = left + ((right - left) >> 1);
      final id = _ids[m];
      if ((claimed == null || !claimed[id]) &&
          _sqDist(_coords[2 * id], _coords[2 * id + 1], qx, qy) <= r2) {
        result.add(id);
      }

      final nextAxis = 1 - axis;
      final coord = axis == 0 ? qx : qy;
      final split = _coords[2 * id + axis];
      if (coord - r <= split) stack..add(left)..add(m - 1)..add(nextAxis);
      if (coord + r >= split) stack..add(m + 1)..add(right)..add(nextAxis);
    }
    return result;
  }

  static double _sqDist(double ax, double ay, double bx, double by) {
    final dx = ax - bx;
    final dy = ay - by;
    return dx * dx + dy * dy;
  }
}
