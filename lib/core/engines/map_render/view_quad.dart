/// Ground-plane -> screen perspective mapping, fitted per camera settle from
/// the four screen-corner unprojections (`toLatLng` on each corner). First
/// piece of the view-quad module shared by the patina needed-set and the
/// cluster viewport cull.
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
  GroundToScreen._(this._h, this._ground, this._screen, this._pairs);

  /// The nine fitted coefficients, three formula rows of three: numerator
  /// x, numerator y, denominator (depth). Expressed in the normalised
  /// frames below, with the depth constant pinned to 1.
  final List<double> _h;

  final _AxisNorm _ground;
  final _AxisNorm _screen;

  /// The exact 4 pairs this was fitted from -- kept (rather than discarded
  /// once solved) because [unproject] and [groundTranslatedProject] both
  /// derive further quantities straight from these same corners, with no
  /// separate camera figure needed.
  final List<CornerPair> _pairs;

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

    return GroundToScreen._(hVals, ground, screen, pairs);
  }

  /// Fits the mapping from the engine's own ground [quad] -- topLeft,
  /// topRight, bottomLeft, bottomRight, the Z order `MapPatinaState.view`
  /// publishes and [quadFromCornerPairs] expects -- against the known
  /// screen rectangle `(0, 0)`-`([width], [height])`. Null under the same
  /// degeneracy [fromPairs] guards against.
  static GroundToScreen? fromViewQuad(
    List<GroundPoint> quad, {
    required double width,
    required double height,
  }) {
    if (quad.length != 4) {
      throw ArgumentError.value(
        quad.length,
        'quad',
        'a view quad is exactly four corners',
      );
    }
    return fromPairs([
      (ground: quad[0], screen: (sx: 0, sy: 0)),
      (ground: quad[1], screen: (sx: width, sy: 0)),
      (ground: quad[2], screen: (sx: 0, sy: height)),
      (ground: quad[3], screen: (sx: width, sy: height)),
    ]);
  }

  /// The fitted denominator (depth, up to the fit's own arbitrary scale) at
  /// normalised ground coordinates [u]/[v].
  double _denominatorAt(double u, double v) => _h[6] * u + _h[7] * v + _h[8];

  /// The smallest denominator across the 4 fitted corners -- every one of
  /// them is on-screen by definition, so this is a known-positive depth
  /// reference for [project]'s behind-camera guard.
  late final double _minCornerDenominator = _pairs
      .map((p) {
        final (u, v) = _ground.apply(p.ground.mx, p.ground.my);
        return _denominatorAt(u, v);
      })
      .reduce(min);

  /// Screen position of one arbitrary ground point, or null once its own
  /// depth has crossed zero relative to [_minCornerDenominator] -- behind
  /// the camera or past the horizon, where the perspective divide answers
  /// garbage rather than merely a distant point.
  ScreenPoint? project(double mx, double my) {
    final (u, v) = _ground.apply(mx, my);
    final w = _denominatorAt(u, v);
    if (w <= _minCornerDenominator * 0.01) return null;
    final nx = (_h[0] * u + _h[1] * v + _h[2]) / w;
    final ny = (_h[3] * u + _h[4] * v + _h[5]) / w;
    final (sx, sy) = _screen.unapply(nx, ny);
    return (sx: sx, sy: sy);
  }

  /// The exact inverse fit -- built once, lazily, by re-solving the same 4
  /// corners with ground and screen swapped: a projective transform pinned
  /// by 4 correspondences is exactly as well pinned read backwards, so this
  /// needs no separate matrix inversion.
  late final GroundToScreen? _inverse = fromPairs([
    for (final pair in _pairs)
      (
        ground: (mx: pair.screen.sx, my: pair.screen.sy),
        screen: (sx: pair.ground.mx, sy: pair.ground.my),
      ),
  ]);

  /// The ground point under screen position [sx]/[sy] -- the exact inverse
  /// of [project], via [_inverse]. Null past that fit's own horizon, or if
  /// the 4 corners were too degenerate to invert (the same case [fromPairs]
  /// itself answers null for).
  GroundPoint? unproject(double sx, double sy) {
    final point = _inverse?.project(sx, sy);
    if (point == null) return null;
    return (mx: point.sx, my: point.sy);
  }

  /// Ground displacement equal to one screen pixel moved horizontally,
  /// respectively vertically -- the average rate carried by the fitted
  /// quad's own opposite edges (left/right for a horizontal step, top/
  /// bottom for a vertical one), divided by the screen span between them.
  /// No separate camera figure (bearing, zoom, mercator scale) is needed to
  /// know either: the quad's own 4 corners already are that figure.
  late final GroundPoint _groundPerScreenX = _groundPerScreenAxis(
    horizontal: true,
  );
  late final GroundPoint _groundPerScreenY = _groundPerScreenAxis(
    horizontal: false,
  );

  GroundPoint _groundPerScreenAxis({required bool horizontal}) {
    final topLeft = _pairs[0].ground;
    final topRight = _pairs[1].ground;
    final bottomLeft = _pairs[2].ground;
    final bottomRight = _pairs[3].ground;
    final width = _pairs[1].screen.sx - _pairs[0].screen.sx;
    final height = _pairs[2].screen.sy - _pairs[0].screen.sy;
    if (horizontal) {
      return (
        mx:
            ((topRight.mx - topLeft.mx) + (bottomRight.mx - bottomLeft.mx)) /
            (2 * width),
        my:
            ((topRight.my - topLeft.my) + (bottomRight.my - bottomLeft.my)) /
            (2 * width),
      );
    }
    return (
      mx:
          ((bottomLeft.mx - topLeft.mx) + (bottomRight.mx - topRight.mx)) /
          (2 * height),
      my:
          ((bottomLeft.my - topLeft.my) + (bottomRight.my - topRight.my)) /
          (2 * height),
    );
  }

  /// [mx]/[my] once a [dxPx]/[dyPx] viewport pixel offset (y down) has been
  /// folded in as a ground displacement -- not a screen-space shift, which
  /// would read at a constant pixel count regardless of depth instead of
  /// foreshortening under tilt like a real ground-plane offset does. The
  /// displacement is [_groundPerScreenX]/[_groundPerScreenY] scaled by
  /// [dxPx]/[dyPx]; the actual foreshortening still comes from [project]'s
  /// own perspective divide at the shifted point, exactly as for any other
  /// ground coordinate. Returns the shifted ground point alongside its
  /// screen position, since a caller (the card depth-scale curve) needs to
  /// query that exact point's own depth afterwards.
  ({ScreenPoint screen, GroundPoint ground})? groundTranslatedProject(
    double mx,
    double my, {
    required double dxPx,
    required double dyPx,
  }) {
    final gx = _groundPerScreenX;
    final gy = _groundPerScreenY;
    final ground = (
      mx: mx + gx.mx * dxPx + gy.mx * dyPx,
      my: my + gx.my * dxPx + gy.my * dyPx,
    );
    final screen = project(ground.mx, ground.my);
    if (screen == null) return null;
    return (screen: screen, ground: ground);
  }

  /// Depth at the camera's ground target ([targetMx]/[targetMy]) over depth
  /// at [mx]/[my] -- the perspective factor the marker depth-scale curve
  /// feeds on. Usable despite the fit's arbitrary scale, which cancels out
  /// of a ratio between two of its own denominators. Answers 1.0 (neutral)
  /// once the query's depth goes non-positive -- the same floor [project]
  /// guards with, so a caller past the horizon reads no wild scale.
  double depthRatio({
    required double targetMx,
    required double targetMy,
    required double mx,
    required double my,
  }) {
    final (tu, tv) = _ground.apply(targetMx, targetMy);
    final (qu, qv) = _ground.apply(mx, my);
    final queryDenominator = _denominatorAt(qu, qv);
    if (queryDenominator <= _minCornerDenominator * 0.01) return 1.0;
    return _denominatorAt(tu, tv) / queryDenominator;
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

/// Default candidacy-quad padding factor — [paddedCandidacyQuad]'s `factor`.
/// Tunable.
const double kDefaultCandidacyQuadPaddingFactor = 1.8;

/// [quad] (perimeter order from [quadFromCornerPairs]) with both edges
/// padded by [_paddedEdge]: the near edge (`quad[2]`, `quad[3]`) gets the
/// full treatment — lateral widening about its own midpoint plus the
/// outward-normal translation — always at the full [factor]; the far edge
/// (`quad[0]`, `quad[1]`) gets the lateral widening only, at its own factor,
/// linearly interpolated in [tiltDegrees] from [factor] at tilt 0 down to an
/// exact 1.0 (no-op, far corners pinned) once [tiltDegrees] reaches
/// [maxTiltDegrees]. `t` (the interpolation fraction) is clamped to [0, 1],
/// so a tilt past the cap holds at the pinned far edge rather than
/// overshooting into a shrink.
///
/// At pitch 0 the view quad is screen-shaped, so a near-only lateral pad is a
/// lopsided trapezium; the far edge needs the same sideways widening there.
/// The outward push is different: the far edge already compresses toward the
/// horizon as pitch rises, so pushing it further out along its own normal
/// would shove it past ground the camera can plausibly reach — that push
/// stays near-edge-only, and ramping the far lateral factor back down to a
/// no-op as pitch climbs avoids compounding the compression with widening
/// either.
///
/// No named max-tilt constant lives anywhere `core/` can reach: the
/// camera's own hold-adjust clamp is an inline `ClampedRange(0, 60)` in
/// `features/map/ui/map_screen/map_screen.dart`, and the one named constant
/// at that value, `kPitchGlyphMaxTiltDegrees`, lives in a UI file. Rather
/// than mint a duplicate literal here, [maxTiltDegrees] is required with no
/// default — every caller states its own value.
List<GroundPoint> paddedCandidacyQuad(
  List<GroundPoint> quad, {
  required double factor,
  required double tiltDegrees,
  required double maxTiltDegrees,
}) {
  if (quad.length != 4) {
    throw ArgumentError.value(
      quad.length,
      'quad',
      'a view quad is exactly four corners',
    );
  }
  final farLeft = quad[0];
  final farRight = quad[1];
  final nearRight = quad[2];
  final nearLeft = quad[3];

  final nearMid = (
    mx: (nearLeft.mx + nearRight.mx) / 2,
    my: (nearLeft.my + nearRight.my) / 2,
  );
  final farMid = (
    mx: (farLeft.mx + farRight.mx) / 2,
    my: (farLeft.my + farRight.my) / 2,
  );

  final (paddedNearLeft, paddedNearRight) = _paddedEdge(
    nearLeft,
    nearRight,
    farMid,
    factor,
  );

  final t = (tiltDegrees / maxTiltDegrees).clamp(0.0, 1.0);
  // t == 1.0 goes through the literal rather than the lerp: the far corners
  // must come back bit-identical to the pin, not whatever the arithmetic
  // happens to round to.
  final farFactor = t >= 1.0 ? 1.0 : factor + (1.0 - factor) * t;
  final (paddedFarLeft, paddedFarRight) = _paddedEdge(
    farLeft,
    farRight,
    nearMid,
    farFactor,
    translate: false,
  );

  return [paddedFarLeft, paddedFarRight, paddedNearRight, paddedNearLeft];
}

/// Scales the edge `a`-`b` about its own midpoint by [factor] and, when
/// [translate] is true, also translates the pair, as one rigid step, along
/// the edge's own outward normal (away from [oppositeMidpoint]) by the same
/// distance the scaling moved each corner laterally: `d = (factor − 1) / 2 ×
/// |a − b|`. [factor] exactly 1.0 short-circuits to `(a, b)` unchanged —
/// every term mathematically vanishes, but computing them anyway risks
/// rounding an edge that a caller (e.g. the far edge at max tilt) needs
/// pinned bit-for-bit.
///
/// Scaling about the midpoint alone only widens the edge sideways — ground
/// beyond the frustum plane the edge stands in for sits further along the
/// normal, not off to either side, so lateral padding alone never reaches
/// it. The translation covers that ground too, growing at the same rate as
/// the lateral pad so one [factor] drives both — but only where a caller
/// asks for it: the far edge widens laterally without it, since compressing
/// toward the horizon under pitch already does what a further outward push
/// would only overshoot.
(GroundPoint, GroundPoint) _paddedEdge(
  GroundPoint a,
  GroundPoint b,
  GroundPoint oppositeMidpoint,
  double factor, {
  bool translate = true,
}) {
  if (factor == 1.0) return (a, b);

  final mid = (mx: (a.mx + b.mx) / 2, my: (a.my + b.my) / 2);
  GroundPoint scaleAboutMid(GroundPoint p) => (
    mx: mid.mx + (p.mx - mid.mx) * factor,
    my: mid.my + (p.my - mid.my) * factor,
  );

  if (!translate) return (scaleAboutMid(a), scaleAboutMid(b));

  final edge = (mx: b.mx - a.mx, my: b.my - a.my);
  final edgeLength = sqrt(edge.mx * edge.mx + edge.my * edge.my);
  final d = (factor - 1) * edgeLength / 2;

  // Perpendicular to the edge, oriented by which side the opposite edge's
  // midpoint sits on rather than assumed from vertex order — a reversed
  // winding must still push away from the opposite edge, never toward it.
  final towardSelf = (
    mx: mid.mx - oppositeMidpoint.mx,
    my: mid.my - oppositeMidpoint.my,
  );
  var normal = (mx: -edge.my, my: edge.mx);
  if (normal.mx * towardSelf.mx + normal.my * towardSelf.my < 0) {
    normal = (mx: -normal.mx, my: -normal.my);
  }
  final normalLength = sqrt(normal.mx * normal.mx + normal.my * normal.my);
  final normalOffset = normalLength == 0
      ? (mx: 0.0, my: 0.0)
      : (mx: normal.mx / normalLength * d, my: normal.my / normalLength * d);

  GroundPoint pad(GroundPoint p) {
    final scaled = scaleAboutMid(p);
    return (mx: scaled.mx + normalOffset.mx, my: scaled.my + normalOffset.my);
  }

  return (pad(a), pad(b));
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

/// True if a circle centred at [center] with radius [radiusMx] (both in
/// mercator fractions) overlaps convex [convex] (perimeter order, either
/// winding).
///
/// A centre inside [convex] overlaps at any radius, including zero —
/// [pointInConvex] answers that case at the same cost a bare centroid check
/// already paid, so it stays the short-circuit. Only when the centre falls
/// outside does this fall through to the 4 edges, each as a segment rather
/// than an infinite line — a circle facing a corner region is nearest to
/// that corner, and a line test alone would underestimate the distance
/// there and reject ground the circle actually reaches.
bool circleOverlapsConvex(
  GroundPoint center,
  double radiusMx,
  List<GroundPoint> convex,
) {
  if (pointInConvex(center, convex)) return true;
  final radiusSq = radiusMx * radiusMx;
  for (var i = 0; i < convex.length; i++) {
    final a = convex[i];
    final b = convex[(i + 1) % convex.length];
    if (_squaredDistanceToSegment(center, a, b) <= radiusSq) return true;
  }
  return false;
}

/// Squared distance from [p] to the closest point on segment `a`-`b`
/// (clamped to the segment, not the infinite line through it). Left squared
/// since every caller only ever compares it against another squared
/// distance — no caller needs the actual root.
double _squaredDistanceToSegment(GroundPoint p, GroundPoint a, GroundPoint b) {
  final abx = b.mx - a.mx;
  final aby = b.my - a.my;
  final apx = p.mx - a.mx;
  final apy = p.my - a.my;
  final abLenSq = abx * abx + aby * aby;
  final t = abLenSq == 0
      ? 0.0
      : ((apx * abx + apy * aby) / abLenSq).clamp(0.0, 1.0);
  final dx = p.mx - (a.mx + abx * t);
  final dy = p.my - (a.my + aby * t);
  return dx * dx + dy * dy;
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
