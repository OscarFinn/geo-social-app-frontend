/// Cluster shapes onto the engine's layered shape surface (`setShapes`,
/// `package:map_patina`). [shapesFor]/[shapePushesFor] are pure — a
/// [MapScene] slice in, engine values out — so the mapping is testable
/// without a mounted engine. [ShapesBinding] adds the set-on-change push on
/// top, and keeps its last computed [ShapePush] list so `map_hit_test.dart`
/// can hit-test the exact shapes drawn rather than re-derive them.
library;

import 'dart:math' show Point, max, sqrt;

import 'package:map_patina/map_patina.dart'
    show
        Fill,
        GradientCurve,
        GradientHue,
        Length,
        LngLat,
        MapShape,
        Stroke,
        StrokeAlign,
        StyleStack;

import 'package:geo_social/core/engines/clustering/marker_cluster.dart';
import 'package:geo_social/core/engines/clustering/projection.dart'
    show LocalProjection;
import 'package:geo_social/core/engines/map_render/hull_rings.dart'
    show hullRingBandCount;
import 'package:geo_social/core/engines/map_render/map_scene.dart';
import 'package:geo_social/core/observability/marker_profile.dart';
import '../map_layer_style.dart';

/// Last-resort radius/half-width floor (metres) guarding a near-zero
/// catchment radius; the level fracs do the real sizing. Tunable.
const double kClusterCircleRadiusFloorMetres = 1.0;

/// Circle radius as a fraction of a cluster's `radiusMetres` (its level-aware
/// catchment) — the extent a cluster whose members all share one coordinate
/// draws at, since its own ring gives it none. Tunable.
const double kCircleLevelFrac = 0.35;

/// Capsule half-width as a fraction of `radiusMetres` — the same level-aware
/// idea as [kCircleLevelFrac], scaled down since a capsule's length already
/// carries most of its visual weight. Tunable.
const double kCapsuleLevelFrac = 0.1;

/// Width-to-diameter ratio below which a ≥3-vertex hull draws as a capsule
/// instead of a polygon — a sliver's inscribed pen is near-invisible, a
/// capsule guarantees width. Tunable.
const double kMinHullAspect = 0.2;

/// Hull diameter floor as a fraction of `radiusMetres`, inflating tiny
/// polygons for display only — the true ring drill framing uses is never
/// touched. Tunable.
const double kMinHullExtentFraction = 0.3;

/// Ceiling on [kMinHullExtentFraction] inflation; past it the scale clamps
/// rather than falling back to another shape. Tunable.
const double kMaxHullInflation = 4.0;

/// Whether polygons additionally need ≥4 significant vertices
/// ([_hasFourSignificantCorners]); failures classify as capsules. Off until
/// engine rounding of triangles is judged on device. Tunable.
const bool kHullCornerCountGateEnabled = false;

/// Corner-count-gate area threshold, as a fraction of the hull's own area —
/// see [kHullCornerCountGateEnabled].
const double kMinHullCornerAreaFraction = 0.05;

/// Polygon pen (the shape's brush) as a fraction of `radiusMetres` — one pen
/// per clustering level, sized off the level's ground quantum. Tunable.
const double kHullBrushLevelFrac = 0.15;

/// Perpendicular offset from the line between its neighbours, as a fraction
/// of the ring's own diameter, under which a vertex carries no shape and is
/// dropped before the push. Tunable.
const double kShapeCollinearFrac = 0.002;

/// Ring point ceiling, mirroring the engine's own cap. Tunable.
const int kShapeMaxRingPoints = 64;

/// One cluster's contribution to a push: the source [cluster], the
/// [MapShape] it was classified/sized/styled into, and whether it's ghost or
/// live. `map_hit_test.dart` hit-tests directly against [shape] — the drawn
/// geometry is the hit geometry by construction — rather than re-deriving a
/// shape from [cluster].
typedef ShapePush = ({MarkerCluster cluster, MapShape shape, bool isGhost});

/// This [scene]'s ghost and live clusters as ordered [ShapePush]es, ghosts
/// first so live clusters paint over them (painter's order = list order).
/// [opacity] is the master alpha every shape rides at.
///
/// A `count == 1` cluster pushes nothing on either layer: a lone post's
/// presence is its marker card and ground dot, and the card is its only tap
/// target.
List<ShapePush> shapePushesFor(MapScene scene, {double opacity = 1.0}) => [
  for (final c in scene.ghostClusters)
    if (c.count > 1)
      (
        cluster: c,
        shape: _shapeFor(c, isGhost: true, opacity: opacity),
        isGhost: true,
      ),
  for (final c in scene.clusters)
    if (c.count > 1)
      (
        cluster: c,
        shape: _shapeFor(c, isGhost: false, opacity: opacity),
        isGhost: false,
      ),
];

/// This [scene]'s ghost and live clusters as engine [MapShape]s — see
/// [shapePushesFor] for the (cluster, shape) pairing this is derived from.
List<MapShape> shapesFor(MapScene scene, {double opacity = 1.0}) => [
  for (final p in shapePushesFor(scene, opacity: opacity)) p.shape,
];

/// The layers a cluster of [count] members paints with. Live: the band's
/// gradient fill, a rim stroke, and one ring stroke per density band at equal
/// depth fractions. Ghost: a bare outline. Clusters in one band build equal
/// stacks, which share a single style row on the wire.
StyleStack clusterStyleStack({required int count, required bool isGhost}) {
  if (isGhost) {
    return StyleStack(
      strokes: [
        Stroke(
          width: const Length.pixels(kGhostRimStrokeWidthPx),
          color: kMapLayerStyle.ghostHullOutlineColor.withValues(
            alpha: kMapLayerStyle.ghostCircleOpacity,
          ),
          align: StrokeAlign.inside,
        ),
      ],
    );
  }

  final rings = hullRingBandCount(count);
  final rim = kMapLayerStyle.clusterRimColorForBand(rings);
  return StyleStack(
    fills: [
      Fill.gradient(
        edge: rim.withValues(alpha: kClusterFillEdgeAlpha),
        interior: kMapLayerStyle.clusterHullRingInnerColor.withValues(
          alpha: kClusterFillInteriorAlpha,
        ),
        curve: GradientCurve.linear,
        span: kClusterFillSpan,
        hue: GradientHue.shortest,
      ),
    ],
    strokes: [
      Stroke(
        width: const Length.pixels(kClusterRimStrokeWidthPx),
        color: rim,
        align: StrokeAlign.inside,
      ),
      for (var k = 1; k <= rings; k++)
        Stroke(
          width: const Length.pixels(kClusterRingStrokeWidthPx),
          color: rim.withValues(alpha: kClusterRingAlpha),
          offset: k / (rings + 1),
        ),
    ],
  );
}

/// Classifies and sizes [c]'s hull into one [MapShape], per vertex count.
/// Only ever called for a multi-member cluster — see [shapePushesFor].
///
/// - 1 vertex (every member on one coordinate) → an exact circle, level-aware
///   sized ([_circleRadiusMetres]).
/// - 2 vertices, or ≥3 but too elongated ([kMinHullAspect]) → a capsule along
///   the hull's diameter pair, level-aware half-width ([_capsuleRadiusMetres]).
/// - ≥3 vertices, fat enough → a rounded polygon, display-inflated
///   ([_polygonInflationScale]) if its diameter reads too small for
///   [c.radiusMetres], then trimmed to what the engine can carry
///   ([_preprocessRing]).
MapShape _shapeFor(
  MarkerCluster c, {
  required bool isGhost,
  required double opacity,
}) {
  final style = clusterStyleStack(count: c.count, isGhost: isGhost);
  MapShape dress(MapShape shape) =>
      shape.fills(style.fills).strokes(style.strokes).opacity(opacity);

  if (c.hull.length == 1) {
    return dress(
      MapShape.circle(
        LngLat(c.centroid.lng, c.centroid.lat),
        Length.metres(_circleRadiusMetres(c)),
      ),
    );
  }

  // Projected about the cluster's own centroid, so "scale about the
  // centroid" for display inflation is just "scale x/y" — no separate
  // translate.
  final proj = LocalProjection(c.centroid.lat, c.centroid.lng);
  final hullMetres = [for (final v in c.hull) proj.project(v.lat, v.lng)];
  final axis = _diameterAxis(hullMetres);

  if (_isPolygon(hullMetres, axis)) {
    final scale = _polygonInflationScale(axis.diameter, c.radiusMetres);
    final ring = scale == 1.0
        ? hullMetres
        : [for (final v in hullMetres) Point(v.x * scale, v.y * scale)];
    return dress(
      MapShape.polygon(
        _toLngLat(_preprocessRing(ring, axis.diameter * scale), proj),
      ).adjust(brush: Length.metres(kHullBrushLevelFrac * c.radiusMetres)),
    );
  }

  final ends = _toLngLat([axis.a, axis.b], proj);
  return dress(
    MapShape.capsule(
      start: ends[0],
      end: ends[1],
      radius: Length.metres(_capsuleRadiusMetres(axis.halfWidth, c)),
    ),
  );
}

/// The circle radius for a 1-vertex cluster: the larger of its catchment
/// spread, a fraction of its level-aware `radiusMetres`, and the absolute
/// floor — never a blend, so whichever guarantee is largest is the one the
/// shape gets.
double _circleRadiusMetres(MarkerCluster c) => max(
  c.spread,
  max(kCircleLevelFrac * c.radiusMetres, kClusterCircleRadiusFloorMetres),
);

/// The capsule half-width: the larger of the hull's true perpendicular
/// half-width, a fraction of [c]'s level-aware `radiusMetres`, and the
/// absolute floor.
double _capsuleRadiusMetres(double halfWidth, MarkerCluster c) => max(
  halfWidth,
  max(kCapsuleLevelFrac * c.radiusMetres, kClusterCircleRadiusFloorMetres),
);

/// True when [hullMetres] (with its precomputed [axis]) reads as a polygon
/// rather than a capsule: ≥3 vertices, a real (non-zero) diameter, a
/// width-to-diameter ratio clearing [kMinHullAspect], and — only if
/// [kHullCornerCountGateEnabled] — ≥4 significant corners.
bool _isPolygon(
  List<Point<double>> hullMetres,
  ({Point<double> a, Point<double> b, double diameter, double halfWidth}) axis,
) {
  if (hullMetres.length < 3 || axis.diameter <= 0) return false;
  if ((axis.halfWidth * 2) / axis.diameter < kMinHullAspect) return false;
  if (!kHullCornerCountGateEnabled) return true;
  if (hullMetres.length < 4) return false;
  final areaThreshold = kMinHullCornerAreaFraction * _shoelaceArea(hullMetres);
  return _hasFourSignificantCorners(hullMetres, areaThreshold);
}

/// The display scale a polygon hull of [diameter] should be drawn at: `1.0`
/// unless it sits below [kMinHullExtentFraction] of [radiusMetres], in which
/// case it's inflated up to that floor, clamped at [kMaxHullInflation].
double _polygonInflationScale(double diameter, double radiusMetres) {
  final floor = kMinHullExtentFraction * radiusMetres;
  if (diameter >= floor) return 1.0;
  final scale = floor / diameter;
  return scale < kMaxHullInflation ? scale : kMaxHullInflation;
}

/// [ring] trimmed to what the engine carries: vertices that add no shape go
/// first, then the least-consequential of what remains until the point cap
/// is met.
List<Point<double>> _preprocessRing(
  List<Point<double>> ring,
  double diameter,
) => capRing(dropNearCollinear(ring, diameter: diameter));

/// [ring] without the vertices lying within [kShapeCollinearFrac] of
/// [diameter] of the line between their neighbours — a straight run reduces
/// to its ends. Repeated to a fixed point, since dropping one vertex
/// straightens its neighbours' own corners. Never goes below three points:
/// a ring is the smallest polygon it can be.
List<Point<double>> dropNearCollinear(
  List<Point<double>> ring, {
  required double diameter,
}) {
  if (ring.length <= 3 || diameter <= 0) return ring;
  final epsilon = kShapeCollinearFrac * diameter;
  var kept = [...ring];
  var dropped = true;
  while (dropped && kept.length > 3) {
    dropped = false;
    for (var i = 0; i < kept.length; i++) {
      final prev = kept[(i + kept.length - 1) % kept.length];
      final v = kept[i];
      final next = kept[(i + 1) % kept.length];
      if (_perpendicularDistance(v, prev, next) > epsilon) continue;
      kept = [...kept]..removeAt(i);
      dropped = true;
      break;
    }
  }
  return kept;
}

/// [ring] cut down to [kShapeMaxRingPoints] by repeatedly dropping the vertex
/// whose removal changes the ring's area least, so the silhouette's corners
/// are what survives. Rings already at the cap come back untouched.
List<Point<double>> capRing(List<Point<double>> ring) {
  if (ring.length <= kShapeMaxRingPoints) return ring;
  final kept = [...ring];
  while (kept.length > kShapeMaxRingPoints) {
    kept.removeAt(_leastAreaVertex(kept).index);
  }
  return kept;
}

/// Perpendicular distance from [v] to the line through [a] and [b]; the
/// distance to [a] itself when the two collapse to one point.
double _perpendicularDistance(
  Point<double> v,
  Point<double> a,
  Point<double> b,
) {
  final dx = b.x - a.x, dy = b.y - a.y;
  final length = sqrt(dx * dx + dy * dy);
  if (length == 0) {
    final vx = v.x - a.x, vy = v.y - a.y;
    return sqrt(vx * vx + vy * vy);
  }
  return ((v.x - a.x) * dy - (v.y - a.y) * dx).abs() / length;
}

/// The vertex of [ring] whose removal changes the ring's area least — for a
/// convex ring, the triangle (prev, v, next) — ties breaking to the lowest
/// index.
({int index, double area}) _leastAreaVertex(List<Point<double>> ring) {
  var minIndex = 0;
  var minArea = double.infinity;
  for (var i = 0; i < ring.length; i++) {
    final prev = ring[(i + ring.length - 1) % ring.length];
    final v = ring[i];
    final next = ring[(i + 1) % ring.length];
    final area =
        ((v.x - prev.x) * (next.y - prev.y) -
                (v.y - prev.y) * (next.x - prev.x))
            .abs() /
        2;
    if (area < minArea) {
      minArea = area;
      minIndex = i;
    }
  }
  return (index: minIndex, area: minArea);
}

/// The farthest vertex pair in [hull] (found brute-force; hull vertex counts
/// don't warrant rotating calipers) plus the half-spread of every vertex's
/// signed perpendicular offset from that diameter line — the capsule
/// axis/width source, ported from the clusterer's former sliver-gate math.
/// For a 2-vertex hull this is exactly the two points and a zero half-width
/// (both endpoints sit on their own axis line).
({Point<double> a, Point<double> b, double diameter, double halfWidth})
_diameterAxis(List<Point<double>> hull) {
  var maxDSq = 0.0;
  var ai = 0, bi = hull.length > 1 ? 1 : 0;
  for (var i = 0; i < hull.length; i++) {
    for (var j = i + 1; j < hull.length; j++) {
      final dx = hull[i].x - hull[j].x;
      final dy = hull[i].y - hull[j].y;
      final dSq = dx * dx + dy * dy;
      if (dSq > maxDSq) {
        maxDSq = dSq;
        ai = i;
        bi = j;
      }
    }
  }
  final diameter = sqrt(maxDSq);
  final a = hull[ai], b = hull[bi];
  if (diameter <= 0) return (a: a, b: b, diameter: 0, halfWidth: 0);

  final ux = (b.x - a.x) / diameter;
  final uy = (b.y - a.y) / diameter;
  var minOffset = double.infinity;
  var maxOffset = -double.infinity;
  for (final v in hull) {
    // Signed perpendicular offset from the a→b line: (v - a) rotated onto
    // the line's normal.
    final offset = (v.x - a.x) * -uy + (v.y - a.y) * ux;
    if (offset < minOffset) minOffset = offset;
    if (offset > maxOffset) maxOffset = offset;
  }
  return (
    a: a,
    b: b,
    diameter: diameter,
    halfWidth: (maxOffset - minOffset) / 2,
  );
}

/// Twice [hull]'s shoelace area — `convexHull`'s CCW contract makes the raw
/// sum non-negative, so no `abs()` is needed.
double _shoelaceArea(List<Point<double>> hull) {
  var doubleArea = 0.0;
  for (var i = 0; i < hull.length; i++) {
    final p0 = hull[i];
    final p1 = hull[(i + 1) % hull.length];
    doubleArea += p0.x * p1.y - p1.x * p0.y;
  }
  return doubleArea / 2;
}

/// True when [hull] keeps at least four vertices under effective-area
/// simplification: repeatedly drops the vertex whose removal changes the
/// ring's area least while that change stays below [areaThreshold]. Stops
/// when the smallest change clears the threshold (true) or the ring would
/// drop below four vertices (false). O(h²) worst case, on hull vertex counts
/// that stay small. Only ever called with [kHullCornerCountGateEnabled] on
/// and `hull.length >= 4`.
bool _hasFourSignificantCorners(
  List<Point<double>> hull,
  double areaThreshold,
) {
  final ring = [...hull];
  while (true) {
    final least = _leastAreaVertex(ring);
    if (least.area >= areaThreshold) return true;
    if (ring.length == 4) return false;
    ring.removeAt(least.index);
  }
}

/// [pts] (metres about [proj]'s origin) unprojected to the engine's lng/lat
/// ring points; the ring convention never repeats the first vertex.
List<LngLat> _toLngLat(List<Point<double>> pts, LocalProjection proj) => [
  for (final p in pts)
    () {
      final ll = proj.unproject(p.x, p.y);
      return LngLat(ll.lng, ll.lat);
    }(),
];

/// Pushes a [MapScene]'s shapes to the engine — on scene change only, never
/// per frame, and never when the computed shape set is identical to the last
/// push. Opacity rides each shape, so a content fade is an ordinary push
/// with nothing restyled.
class ShapesBinding {
  List<MapShape> _lastShapes = const [];
  List<ShapePush> _lastPush = const [];

  /// The (cluster, shape) pairs behind the most recent [apply] call, in
  /// push order — what `map_hit_test.dart` hit-tests against. Refreshed on
  /// every [apply], independent of whether that call actually pushed
  /// (a scene rebuild with identical shapes still carries fresh
  /// [MarkerCluster] identities a tap must resolve against).
  List<ShapePush> get lastPush => _lastPush;

  /// Computes [scene]'s shapes at [opacity] and pushes them through
  /// [setShapes] — a plain callback rather than a `MapPatinaState` directly,
  /// so this stays testable with a recording closure and no mounted engine.
  void apply(
    MapScene scene, {
    required void Function(List<MapShape>) setShapes,
    double opacity = 1.0,
  }) {
    final stopwatch = markerProfiler.running ? (Stopwatch()..start()) : null;
    final pushes = shapePushesFor(scene, opacity: opacity);
    _lastPush = pushes;
    final shapes = [for (final p in pushes) p.shape];
    final changed = !_shapesEqual(shapes, _lastShapes);
    if (stopwatch != null) {
      markerProfiler.recordSpan(
        SpanName.hullsBuild,
        stopwatch.elapsedMicroseconds / 1000,
      );
    }
    if (!changed) return;
    setShapes(shapes);
    _lastShapes = shapes;
  }
}

bool _shapesEqual(List<MapShape> a, List<MapShape> b) {
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    final sa = a[i], sb = b[i];
    if (sa.brush != sb.brush ||
        sa.align != sb.align ||
        sa.fit != sb.fit ||
        sa.spread != sb.spread ||
        sa.alpha != sb.alpha ||
        sa.style != sb.style ||
        sa.points.length != sb.points.length) {
      return false;
    }
    for (var p = 0; p < sa.points.length; p++) {
      if (sa.points[p] != sb.points[p]) return false;
    }
  }
  return true;
}
