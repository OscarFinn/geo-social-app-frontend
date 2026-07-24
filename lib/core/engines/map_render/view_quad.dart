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

/// One tile of a mixed-zoom LoD cover: grid coordinates plus the measured
/// screen extent of its visible part — the longest dimension, in px, of the
/// screen bounding box of the clipped tile's projected vertices. Carried so
/// the scheduler can order composes biggest-first without re-measuring.
typedef LodTile = ({int z, int x, int y, double screenExtentPx});

/// The mixed-zoom tile cover of [quad]: quadtree descent from
/// `fullZoom - maxDrop` (clamped below by [minZoom]), splitting any tile
/// still coarser than [fullZoom] whose full-tile screen extent — the tile
/// size scaled by its densest visible texel density — exceeds
/// [splitThresholdPx]; tiles with no visible overlap are dropped. Covers
/// the quad exactly — every visible point in exactly one tile.
List<LodTile> lodTileCover({
  required List<GroundPoint> quad,
  required GroundToScreen groundToScreen,
  required int fullZoom,
  required int maxDrop,
  required int minZoom,
  required double splitThresholdPx,
}) {
  final startZoom = (fullZoom - maxDrop).clamp(minZoom, fullZoom);
  final tilesPerSide = (1 << startZoom).toDouble();

  final westmost = quad.map((p) => p.mx).reduce(min);
  final eastmost = quad.map((p) => p.mx).reduce(max);
  final northmost = quad.map((p) => p.my).reduce(min);
  final southmost = quad.map((p) => p.my).reduce(max);

  final xMin = (westmost * tilesPerSide).floor();
  final xMax = (eastmost * tilesPerSide).floor();
  final yMin = (northmost * tilesPerSide).floor();
  final yMax = (southmost * tilesPerSide).floor();

  final tiles = <LodTile>[];

  void visit(int z, int x, int y) {
    final clippedTile = clipTileToQuad(z, x, y, quad);
    if (clippedTile.length < 3) return;
    List<ScreenPoint> screenPoints = [];
    for (GroundPoint point in clippedTile) {
      screenPoints.add(groundToScreen.project(point.mx, point.my));
    }
    final xMinScreen = screenPoints.map((p) => p.sx).reduce(min);
    final xMaxScreen = screenPoints.map((p) => p.sx).reduce(max);
    final yMinScreen = screenPoints.map((p) => p.sy).reduce(min);
    final yMaxScreen = screenPoints.map((p) => p.sy).reduce(max);
    final extent = max(xMaxScreen - xMinScreen, yMaxScreen - yMinScreen);

    // The split decision cannot use [extent] directly: every clip lies
    // inside the quad, so the visible measurement saturates at the viewport
    // and a tile far larger than the screen still measures screen-sized.
    final tileSize = 1.0 / (1 << z);
    final groundSpanX =
        clippedTile.map((p) => p.mx).reduce(max) -
        clippedTile.map((p) => p.mx).reduce(min);
    final groundSpanY =
        clippedTile.map((p) => p.my).reduce(max) -
        clippedTile.map((p) => p.my).reduce(min);
    if (groundSpanX <= 0 || groundSpanY <= 0) return;

    // Sharpness is texel density at the WORST visible point, not the
    // average over the clip: averaging lets a tile spanning near and far
    // ground pass on the strength of its cheap far half while its near rows
    // still render under-resolved. The densest point of a convex clip is
    // always one of its vertices, because camera depth (and so density)
    // varies linearly over the ground plane — a linear function over a
    // convex region peaks on the boundary, and the clip's boundary vertices
    // are exactly where two such linear edges meet. Density is measured per
    // ground axis by finite difference through the fitted projection: the
    // screen distance covered by a small step in that axis, divided by the
    // step.
    final eps = tileSize * 1e-3;
    var maxDensityX = 0.0;
    var maxDensityY = 0.0;
    for (final point in clippedTile) {
      final base = groundToScreen.project(point.mx, point.my);
      final steppedX = groundToScreen.project(point.mx + eps, point.my);
      final steppedY = groundToScreen.project(point.mx, point.my + eps);
      final densityX =
          sqrt(
            (steppedX.sx - base.sx) * (steppedX.sx - base.sx) +
                (steppedX.sy - base.sy) * (steppedX.sy - base.sy),
          ) /
          eps;
      final densityY =
          sqrt(
            (steppedY.sx - base.sx) * (steppedY.sx - base.sx) +
                (steppedY.sy - base.sy) * (steppedY.sy - base.sy),
          ) /
          eps;
      if (densityX > maxDensityX) maxDensityX = densityX;
      if (densityY > maxDensityY) maxDensityY = densityY;
    }
    final fullTileExtent = tileSize * max(maxDensityX, maxDensityY);

    if (fullTileExtent > splitThresholdPx && z < fullZoom) {
      visit(z + 1, 2 * x, 2 * y);
      visit(z + 1, 2 * x + 1, 2 * y);
      visit(z + 1, 2 * x, 2 * y + 1);
      visit(z + 1, 2 * x + 1, 2 * y + 1);
    } else {
      tiles.add((z: z, x: x, y: y, screenExtentPx: extent));
    }
  }

  for (var x = xMin; x <= xMax; x++) {
    for (var y = yMin; y <= yMax; y++) {
      visit(startZoom, x, y);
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
