/// Ground-plane -> screen perspective mapping, fitted per camera settle from
/// the four screen-corner unprojections (`toLatLng` on each corner). First
/// piece of the view-quad module shared by the patina needed-set and,
/// later, the cluster viewport cull.
library;

import 'dart:math';

typedef GroundPoint = ({double mx, double my});
typedef ScreenPoint = ({double sx, double sy});
typedef CornerPair = ({GroundPoint ground, ScreenPoint screen});

/// A flat plane seen by a perspective camera maps to the screen by a 3x3
/// projective transform: three linear formulas in the ground coordinates,
/// the first two divided by the third — the point's camera depth. Four
/// point pairs pin the transform's eight meaningful coefficients, so
/// fitting to the settle's corner unprojections bakes in whatever the
/// native camera did (fov, insets, pixel density) and the mapping cannot
/// drift from the renderer that answered the corners.
///
/// Only meaningful where camera depth is positive: ground points behind
/// the camera cross the depth-zero line and project to garbage. Callers
/// clip queries to the visible quad, where depth always is.
class GroundToScreen {
  GroundToScreen._(this._h, this._ground, this._screen);

  /// The nine fitted coefficients, three formula rows of three: numerator
  /// x, numerator y, denominator (depth). Expressed in the normalised
  /// frames below, with the depth constant pinned to 1.
  final List<double> _h;

  final _AxisNorm _ground;
  final _AxisNorm _screen;

  /// Fits the mapping to exactly 4 pairs. Null when the pairs are
  /// degenerate (e.g. duplicated corners): the system goes singular and no
  /// usable pivot survives. A pair count other than 4 is a caller bug.
  static GroundToScreen? fromPairs(List<CornerPair> pairs) {
    if (pairs.length != 4) {
      throw ArgumentError(
        '4 corner pairs are required, ${pairs.length} were supplied.',
      );
    }

    // Both sides get shifted/scaled into [0, 1] before solving: mercator
    // fractions at city scale differ only in the 4th decimal, and a system
    // built on the raw values loses most of the double-precision budget.
    final ground = _AxisNorm.forPoints([
      for (final p in pairs) (p.ground.mx, p.ground.my),
    ]);
    final screen = _AxisNorm.forPoints([
      for (final p in pairs) (p.screen.sx, p.screen.sy),
    ]);
    if (ground == null || screen == null) return null;

    // Per pair, the two linearised constraints (multiplied through by the
    // depth, depth constant pinned to 1), as rows over the unknowns
    // [a1 b1 c1 a2 b2 c2 a3 b3] with the right-hand side as element 8:
    //   a1*mx + b1*my + c1 - sx*mx*a3 - sx*my*b3 = sx
    //   a2*mx + b2*my + c2 - sy*mx*a3 - sy*my*b3 = sy
    final rowMatrix = <List<double>>[];
    for (final pair in pairs) {
      final (mx, my) = ground.apply(pair.ground.mx, pair.ground.my);
      final (sx, sy) = screen.apply(pair.screen.sx, pair.screen.sy);
      rowMatrix.add([mx, my, 1, 0, 0, 0, -sx * mx, -sx * my, sx]);
      rowMatrix.add([0, 0, 0, mx, my, 1, -sy * mx, -sy * my, sy]);
    }

    for (var col = 0; col < 8; col++) {
      // Partial pivoting: the largest remaining magnitude in this column
      // both keeps the arithmetic stable and is the degeneracy detector —
      // a singular system leaves nothing usable to pivot on.
      var best = col;
      for (var row = col + 1; row < 8; row++) {
        if (rowMatrix[row][col].abs() > rowMatrix[best][col].abs()) best = row;
      }
      // Normalisation put every initial entry in [-1, 1], so "effectively
      // zero" is safely far below any genuine pivot.
      if (rowMatrix[best][col].abs() < 1e-9) return null;
      if (best != col) {
        final swapped = rowMatrix[col];
        rowMatrix[col] = rowMatrix[best];
        rowMatrix[best] = swapped;
      }

      for (var row = col + 1; row < 8; row++) {
        final elimCoeff = rowMatrix[row][col] / rowMatrix[col][col];
        if (elimCoeff == 0) continue;
        for (var k = col; k < 9; k++) {
          rowMatrix[row][k] -= elimCoeff * rowMatrix[col][k];
        }
      }
    }

    // Back-substitution, bottom row up: subtract the already-known
    // unknowns' contributions from the right-hand side, then divide by the
    // diagonal. hVals[8] is the pinned depth constant.
    final hVals = List<double>.filled(9, 0)..[8] = 1;
    for (var row = 7; row >= 0; row--) {
      var acc = rowMatrix[row][8];
      for (var col = row + 1; col < 8; col++) {
        acc -= rowMatrix[row][col] * hVals[col];
      }
      hVals[row] = acc / rowMatrix[row][row];
    }

    return GroundToScreen._(hVals, ground, screen);
  }

  /// Screen position of one arbitrary ground point: normalise, run the
  /// three formulas, divide by depth, denormalise.
  ScreenPoint project(double mx, double my) {
    final (u, v) = _ground.apply(mx, my);
    final w = _h[6] * u + _h[7] * v + _h[8];
    final nx = (_h[0] * u + _h[1] * v + _h[2]) / w;
    final ny = (_h[3] * u + _h[4] * v + _h[5]) / w;
    final (sx, sy) = _screen.unapply(nx, ny);
    return (sx: sx, sy: sy);
  }
}

/// The view quad as every consumer here wants it — four ground corners in
/// perimeter order — from the Z-ordered [pairs] a settle capture produces
/// (top-left, top-right, bottom-left, bottom-right, the order the screen
/// corners are unprojected in).
///
/// The reorder is a named step rather than an index swap at each call site
/// because a quad built in Z order is a bowtie: every half-plane test below
/// silently returns nonsense for it instead of failing.
List<GroundPoint> quadFromCornerPairs(List<CornerPair> pairs) {
  if (pairs.length != 4) {
    throw ArgumentError.value(
      pairs.length,
      'pairs',
      'a view quad is exactly four corners',
    );
  }
  return [pairs[0].ground, pairs[1].ground, pairs[3].ground, pairs[2].ground];
}

/// [quad] (from [quadFromCornerPairs]) cut into [bands] slices running from
/// its near edge to its far edge, each a four-corner ring in perimeter
/// order, nearest first. Adjacent slices share an edge exactly, so the set
/// tiles the quad with no seam.
///
/// Equidistant on the **ground**, not on screen: each slice spans the same
/// fraction of the quad's own depth, so under pitch the near slices cover
/// most of the screen and the far ones compress into a sliver at the top.
/// That compression is the thing worth looking at — it is what makes a
/// priority zone expressed as a fraction of the quad mean something.
List<List<GroundPoint>> quadBands(List<GroundPoint> quad, int bands) {
  if (bands < 1) {
    throw ArgumentError.value(bands, 'bands', 'must be at least one');
  }
  // Perimeter order is TL, TR, BR, BL, and screen-top is the far edge under
  // pitch — so the near edge is BL->BR and depth runs along BL->TL / BR->TR.
  final (farLeft, farRight, nearRight, nearLeft) = (
    quad[0],
    quad[1],
    quad[2],
    quad[3],
  );
  GroundPoint lerp(GroundPoint a, GroundPoint b, double t) =>
      (mx: a.mx + (b.mx - a.mx) * t, my: a.my + (b.my - a.my) * t);

  return [
    for (var k = 0; k < bands; k++)
      [
        lerp(nearLeft, farLeft, k / bands),
        lerp(nearRight, farRight, k / bands),
        lerp(nearRight, farRight, (k + 1) / bands),
        lerp(nearLeft, farLeft, (k + 1) / bands),
      ],
  ];
}

/// True if [p] falls inside convex [convex] (perimeter order, either
/// winding), boundary inclusive.
///
/// Tests [p] against each edge's half-plane, signed by the ring's own
/// shoelace winding so the caller does not have to promise a direction —
/// the same convention `clipRingToConvex` clips by, since a point this
/// answers `true` for must be a point that clipping would keep.
bool pointInConvex(GroundPoint p, List<GroundPoint> convex) {
  final sign = _windingSign(convex);
  for (var i = 0; i < convex.length; i++) {
    final a = convex[i];
    final b = convex[(i + 1) % convex.length];
    final side =
        sign * ((b.mx - a.mx) * (p.my - a.my) - (b.my - a.my) * (p.mx - a.mx));
    if (side < 0) return false;
  }
  return true;
}

/// Shoelace winding sign of [ring] — `+1` counter-clockwise, `-1` clockwise
/// in mercator-fraction axes.
double _windingSign(List<GroundPoint> ring) {
  var area2 = 0.0;
  for (var i = 0; i < ring.length; i++) {
    final a = ring[i];
    final b = ring[(i + 1) % ring.length];
    area2 += a.mx * b.my - b.mx * a.my;
  }
  return area2 >= 0 ? 1.0 : -1.0;
}

/// Every tile at [zoom] with any visible overlap against [quad] (mercator
/// fractions, perimeter order) — quad-exact via [clipTileToQuad], so a
/// rotated or pitched quad drops tiles a plain axis-aligned bbox enumeration
/// would keep.
List<({int x, int y})> tileCoverForQuad({
  required List<GroundPoint> quad,
  required int zoom,
}) {
  final tilesPerSide = (1 << zoom).toDouble();

  final westmost = quad.map((p) => p.mx).reduce(min);
  final eastmost = quad.map((p) => p.mx).reduce(max);
  final northmost = quad.map((p) => p.my).reduce(min);
  final southmost = quad.map((p) => p.my).reduce(max);

  final xMin = (westmost * tilesPerSide).floor();
  final xMax = (eastmost * tilesPerSide).floor();
  final yMin = (northmost * tilesPerSide).floor();
  final yMax = (southmost * tilesPerSide).floor();

  final tiles = <({int x, int y})>[];
  for (var x = xMin; x <= xMax; x++) {
    for (var y = yMin; y <= yMax; y++) {
      if (clipTileToQuad(zoom, x, y, quad).length >= 3) {
        tiles.add((x: x, y: y));
      }
    }
  }
  return tiles;
}

/// The tile square `(z, x, y)` clipped to the convex [quad] (4 vertices in
/// perimeter order, either winding), all in mercator fractions. Fewer than
/// 3 returned vertices means no visible overlap. Clipping before measuring
/// keeps every projected point at positive camera depth and sizes an
/// edge-straddling tile by its visible sliver, not its full square.
List<GroundPoint> clipTileToQuad(int z, int x, int y, List<GroundPoint> quad) {
  final n = (1 << z).toDouble();
  var poly = <GroundPoint>[
    (mx: x / n, my: y / n),
    (mx: (x + 1) / n, my: y / n),
    (mx: (x + 1) / n, my: (y + 1) / n),
    (mx: x / n, my: (y + 1) / n),
  ];

  // Shoelace sign of the quad's winding, so the inside test below works
  // whichever way round the caller's vertices run.
  var area2 = 0.0;
  for (var i = 0; i < 4; i++) {
    final a = quad[i];
    final b = quad[(i + 1) % 4];
    area2 += a.mx * b.my - b.mx * a.my;
  }
  final sign = area2 >= 0 ? 1.0 : -1.0;

  // Sutherland–Hodgman: cut the polygon against each quad edge in turn.
  for (var i = 0; i < 4 && poly.isNotEmpty; i++) {
    final a = quad[i];
    final b = quad[(i + 1) % 4];
    double side(GroundPoint p) =>
        sign * ((b.mx - a.mx) * (p.my - a.my) - (b.my - a.my) * (p.mx - a.mx));

    final input = poly;
    poly = <GroundPoint>[];
    for (var j = 0; j < input.length; j++) {
      final prev = input[(j + input.length - 1) % input.length];
      final cur = input[j];
      final dPrev = side(prev);
      final dCur = side(cur);
      // The edge crossing, found by where the signed side-distance hits 0
      // along prev->cur. Only evaluated when the signs differ, so the
      // denominator can't vanish.
      GroundPoint cut() {
        final t = dPrev / (dPrev - dCur);
        return (
          mx: prev.mx + t * (cur.mx - prev.mx),
          my: prev.my + t * (cur.my - prev.my),
        );
      }

      if (dCur >= 0) {
        if (dPrev < 0) poly.add(cut());
        poly.add(cur);
      } else if (dPrev >= 0) {
        poly.add(cut());
      }
    }
  }
  return poly;
}

/// Shift/scale of one coordinate pair's axes onto [0, 1], from the bounding
/// box of the points it was built for.
class _AxisNorm {
  _AxisNorm._(this._minX, this._minY, this._spanX, this._spanY);

  final double _minX;
  final double _minY;
  final double _spanX;
  final double _spanY;

  /// Null when either axis has zero extent — four such points are collinear
  /// (or worse), which is degenerate for the fit anyway.
  static _AxisNorm? forPoints(List<(double, double)> points) {
    var minX = points.first.$1, maxX = points.first.$1;
    var minY = points.first.$2, maxY = points.first.$2;
    for (final (x, y) in points) {
      if (x < minX) minX = x;
      if (x > maxX) maxX = x;
      if (y < minY) minY = y;
      if (y > maxY) maxY = y;
    }
    if (maxX - minX <= 0 || maxY - minY <= 0) return null;
    return _AxisNorm._(minX, minY, maxX - minX, maxY - minY);
  }

  (double, double) apply(double x, double y) =>
      ((x - _minX) / _spanX, (y - _minY) / _spanY);

  (double, double) unapply(double x, double y) =>
      (x * _spanX + _minX, y * _spanY + _minY);
}
