import 'dart:math';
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

  // ── nearest() scratch state ──────────────────────────────────────────────
  // Per-call query state lives on the instance rather than as recursion
  // parameters or a captured closure, so a hot per-point caller (~150k
  // calls/pass) pays zero heap allocation per query — only call-stack frames
  // for the O(log n) recursion. Not reentrant: a call must finish before the
  // same tree is queried again, which holds for every current caller
  // (single-threaded, sequential per-point loop).
  double _nqx = 0;
  double _nqy = 0;
  Int32List? _nTieBreak;
  int _nBestIndex = -1;
  double _nBestDistSq = 0;

  /// Returns the index of the point nearest ([qx], [qy]) within [r], or `-1`
  /// if none. Boundary is inclusive (distance == r is a hit), matching
  /// [within]. Ties (equal squared distance) are broken by [tieBreak] — the
  /// smaller value wins — falling back to the smaller point index when
  /// [tieBreak] is omitted, so the result is always a deterministic total
  /// order over the caller's domain.
  ///
  /// Allocation-free: unlike [within], this never builds a result list or a
  /// traversal stack — it recurses the tree directly, shrinking the search
  /// radius as a better candidate is found so most of the tree is pruned.
  int nearest(double qx, double qy, double r, {Int32List? tieBreak}) {
    if (_n == 0) return -1;
    _nqx = qx;
    _nqy = qy;
    _nTieBreak = tieBreak;
    _nBestIndex = -1;
    _nBestDistSq = r * r;
    _nearestVisit(0, _n - 1, 0);
    return _nBestIndex;
  }

  void _nearestVisit(int left, int right, int axis) {
    if (right - left <= nodeSize) {
      for (var i = left; i <= right; i++) {
        _considerNearest(_ids[i]);
      }
      return;
    }

    final m = left + ((right - left) >> 1);
    final id = _ids[m];
    _considerNearest(id);

    final nextAxis = 1 - axis;
    final coord = axis == 0 ? _nqx : _nqy;
    final split = _coords[2 * id + axis];

    // Descend the side containing the query first so `_nBestDistSq` shrinks
    // before the far side's prune test runs — the pruning win over `within`,
    // which must explore both sides unconditionally for a full radius query.
    if (coord <= split) {
      if (left <= m - 1) _nearestVisit(left, m - 1, nextAxis);
      if (m + 1 <= right && coord + sqrt(_nBestDistSq) >= split) {
        _nearestVisit(m + 1, right, nextAxis);
      }
    } else {
      if (m + 1 <= right) _nearestVisit(m + 1, right, nextAxis);
      if (left <= m - 1 && coord - sqrt(_nBestDistSq) <= split) {
        _nearestVisit(left, m - 1, nextAxis);
      }
    }
  }

  // Inclusive far-side prune (`<=`/`>=`, mirroring [within]'s boundary) is
  // load-bearing: a point sitting exactly at the current best distance on
  // the far side must still be reachable, or a closer-tied candidate could
  // be pruned away and the deterministic tie-break would pick the wrong one.
  void _considerNearest(int id) {
    final dSq = _sqDist(_coords[2 * id], _coords[2 * id + 1], _nqx, _nqy);
    if (dSq > _nBestDistSq) return;
    if (_nBestIndex == -1 || dSq < _nBestDistSq) {
      _nBestIndex = id;
      _nBestDistSq = dSq;
      return;
    }
    // dSq == _nBestDistSq: equidistant, so the total order breaks the tie.
    final tieBreak = _nTieBreak;
    final candKey = tieBreak != null ? tieBreak[id] : id;
    final bestKey = tieBreak != null ? tieBreak[_nBestIndex] : _nBestIndex;
    if (candKey < bestKey) _nBestIndex = id;
  }
}
