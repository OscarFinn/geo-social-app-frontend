/// Cluster hulls onto the engine's native hull surface (`setHulls`/
/// `setHullStyles`, `package:map_patina`). [hullsFor]/[defaultHullStyles]
/// are pure — a [MapScene] slice in, engine values out — so the mapping is
/// testable without a mounted engine. [HullsBinding] adds the set-on-change
/// push on top, and keeps its last computed [HullPush] list so
/// `map_hit_test.dart` can hit-test the exact shapes drawn rather than
/// re-derive them.
library;

import 'dart:math' show Point, max, sqrt;
import 'dart:typed_data' show Float64List;

import 'package:flutter/foundation.dart' show listEquals;
import 'package:map_patina/map_patina.dart' show Hull, HullStyle;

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

/// Polygon pen ([Hull.insideFit] `brushM`) as a fraction of `radiusMetres` —
/// one pen per clustering level, sized off the level's ground quantum.
/// Tunable.
const double kHullBrushLevelFrac = 0.2;

/// Style-table index a live (non-ghost) hull draws at — see
/// [defaultHullStyles].
const int kLiveHullStyle = 0;

/// Style-table index a ghost hull draws at — see [defaultHullStyles].
const int kGhostHullStyle = 1;

/// Edge alpha for style entry 0 — the style's master opacity (rim, rings and
/// border scale by it). High so the stroke work reads clearly. Tunable.
const double kHullEdgeAlpha = 0.6;

/// Interior alpha for style entry 0 — 0 fades the body to nothing past the
/// edge gradient. Tunable.
const double kHullInteriorAlpha = 0.1;

/// Fraction of the strip the edge→interior gradient runs over before the
/// interior colour holds. Tunable.
const double kHullStyleSpan = 0.5;

/// Default style table: entry 0 live, entry 1 ghost, hues from
/// [kMapLayerStyle] so the app keeps one colour authority. A parameter on
/// [HullsBinding.new] so a density-tier scheme can replace it wholesale.
List<HullStyle> defaultHullStyles() => [
  HullStyle(
    edge: kMapLayerStyle.clusterHullRingOuterColor.withValues(
      alpha: kHullEdgeAlpha,
    ),
    interior: kMapLayerStyle.clusterHullRingInnerColor.withValues(
      alpha: kHullInteriorAlpha,
    ),
    span: kHullStyleSpan,
  ),
  // Ghost: edge.alpha is the dim master — it scales rim, rings and border
  // together; interior defaults to edge-at-alpha-0 (fade to nothing).
  HullStyle(
    edge: kMapLayerStyle.ghostHullOutlineColor.withValues(
      alpha: kMapLayerStyle.ghostCircleOpacity,
    ),
  ),
];

/// One cluster's contribution to a push: the source [cluster], the engine
/// [Hull] it was classified/sized into, and whether it's ghost or live.
/// `map_hit_test.dart` hit-tests directly against [hull] — the drawn
/// geometry is the hit geometry by construction — rather than re-deriving a
/// shape from [cluster].
typedef HullPush = ({MarkerCluster cluster, Hull hull, bool isGhost});

/// This [scene]'s ghost and live clusters as ordered [HullPush]es, ghosts
/// first so live clusters paint over them (painter's order = list order).
///
/// A `count == 1` cluster pushes nothing on either layer: a lone post's
/// presence is its marker card and ground dot, and the card is its only tap
/// target.
List<HullPush> hullPushesFor(MapScene scene) => [
  for (final c in scene.ghostClusters)
    if (c.count > 1)
      (cluster: c, hull: _hullFor(c, style: kGhostHullStyle), isGhost: true),
  for (final c in scene.clusters)
    if (c.count > 1)
      (cluster: c, hull: _hullFor(c, style: kLiveHullStyle), isGhost: false),
];

/// This [scene]'s ghost and live clusters as engine [Hull]s — see
/// [hullPushesFor] for the (cluster, shape) pairing this is derived from.
List<Hull> hullsFor(MapScene scene) => [
  for (final p in hullPushesFor(scene)) p.hull,
];

/// Classifies and sizes [c]'s hull into one engine [Hull], per vertex count.
/// Only ever called for a multi-member cluster — see [hullPushesFor].
///
/// - 1 vertex (every member on one coordinate) → an exact circle, level-aware
///   sized ([_circleRadiusMetres]).
/// - 2 vertices, or ≥3 but too elongated ([kMinHullAspect]) → a capsule along
///   the hull's diameter pair, level-aware half-width ([_capsuleRadiusMetres]).
/// - ≥3 vertices, fat enough → a rounded polygon, display-inflated
///   ([_polygonInflationScale]) if its diameter reads too small for
///   [c.radiusMetres].
///
/// `rings` (the density telegraph) is unaffected by shape.
Hull _hullFor(MarkerCluster c, {required int style}) {
  final rings = hullRingBandCount(c.count).toDouble();
  if (c.hull.length == 1) {
    return Hull.circle(
      c.centroid.lng,
      c.centroid.lat,
      _circleRadiusMetres(c),
      rings: rings,
      style: style,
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
    return Hull.insideFit(
      ring: _flattenMetres(ring, proj),
      rings: rings,
      style: style,
      brushM: kHullBrushLevelFrac * c.radiusMetres,
    );
  }

  return Hull(
    ring: _flattenMetres([axis.a, axis.b], proj),
    rings: rings,
    style: style,
    brushM: _capsuleRadiusMetres(axis.halfWidth, c),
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
/// ring's area least — for a convex ring, the triangle (prev, v, next), ties
/// breaking to the lowest index — while that change stays below
/// [areaThreshold]. Stops when the smallest change clears the threshold
/// (true) or the ring would drop below four vertices (false). O(h²) worst
/// case, on hull vertex counts that stay small. Only ever called with
/// [kHullCornerCountGateEnabled] on and `hull.length >= 4`.
bool _hasFourSignificantCorners(
  List<Point<double>> hull,
  double areaThreshold,
) {
  final ring = [...hull];
  while (true) {
    var minIdx = 0;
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
        minIdx = i;
      }
    }
    if (minArea >= areaThreshold) return true;
    if (ring.length == 4) return false;
    ring.removeAt(minIdx);
  }
}

/// [pts] (metres about [proj]'s origin) unprojected and flattened to (lng,
/// lat) pairs — the engine's ring convention never repeats the first vertex.
Float64List _flattenMetres(List<Point<double>> pts, LocalProjection proj) {
  final flat = Float64List(pts.length * 2);
  for (var i = 0; i < pts.length; i++) {
    final ll = proj.unproject(pts[i].x, pts[i].y);
    flat[i * 2] = ll.lng;
    flat[i * 2 + 1] = ll.lat;
  }
  return flat;
}

/// Pushes a [MapScene]'s hulls to the engine — on scene change only, never
/// per frame, and never when the computed hull set is identical to the last
/// push. The style table goes once, lazily, on the first [apply]: [styles]
/// is fixed, and every `setHullStyles` re-bakes the engine's 256x256
/// gradient ramp.
class HullsBinding {
  HullsBinding({List<HullStyle>? styles})
    : styles = styles ?? defaultHullStyles();

  /// The style table this binding pushes once, on its first [apply].
  final List<HullStyle> styles;

  List<Hull> _lastHulls = const [];
  List<HullPush> _lastPush = const [];
  double? _pushedOpacity;

  /// The (cluster, shape) pairs behind the most recent [apply] call, in
  /// push order — what `map_hit_test.dart` hit-tests against. Refreshed on
  /// every [apply], independent of whether that call actually pushed a new
  /// `setHulls` (a scene rebuild with byte-identical hulls still carries
  /// fresh [MarkerCluster] identities a tap must resolve against).
  List<HullPush> get lastPush => _lastPush;

  /// Computes [scene]'s hulls and pushes them (and, on the first call, the
  /// style table) through [setHulls]/[setHullStyles] — plain callbacks
  /// rather than a `MapPatinaState` directly, so this stays testable with a
  /// recording closure and no mounted engine.
  void apply(
    MapScene scene, {
    required void Function(List<Hull>) setHulls,
    required void Function(List<HullStyle>) setHullStyles,
    double opacity = 1.0,
  }) {
    if (_pushedOpacity != opacity) {
      setHullStyles(
        opacity == 1.0 ? styles : [for (final s in styles) _fade(s, opacity)],
      );
      _pushedOpacity = opacity;
    }
    final stopwatch = markerProfiler.running ? (Stopwatch()..start()) : null;
    final pushes = hullPushesFor(scene);
    _lastPush = pushes;
    final hulls = [for (final p in pushes) p.hull];
    final changed = !_hullsEqual(hulls, _lastHulls);
    if (stopwatch != null) {
      markerProfiler.recordSpan(
        SpanName.hullsBuild,
        stopwatch.elapsedMicroseconds / 1000,
      );
    }
    if (!changed) return;
    setHulls(hulls);
    _lastHulls = hulls;
  }
}

/// [style] with every alpha scaled by [factor]. Edge alpha is the style's
/// master — rim, rings and border all scale by it — so fading both edge and
/// interior fades the whole shape evenly.
HullStyle _fade(HullStyle style, double factor) => HullStyle(
  edge: style.edge.withValues(alpha: style.edge.a * factor),
  interior: style.interior.withValues(alpha: style.interior.a * factor),
  curve: style.curve,
  hueDirection: style.hueDirection,
  span: style.span,
);

bool _hullsEqual(List<Hull> a, List<Hull> b) {
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    final ha = a[i], hb = b[i];
    if (ha.style != hb.style ||
        ha.rings != hb.rings ||
        ha.brushM != hb.brushM ||
        ha.align != hb.align ||
        ha.spread != hb.spread ||
        ha.fit != hb.fit ||
        !listEquals(ha.ring, hb.ring)) {
      return false;
    }
  }
  return true;
}
