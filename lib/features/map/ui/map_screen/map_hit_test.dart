/// Pure, Riverpod-free hit-testing for a `MapPatina` tap: [hitTestMarkerCards]
/// against the card rects `marker_overlay.dart` last painted, and
/// [hitTestMapTap] against the shapes `shapes_binding.dart`'s `ShapesBinding`
/// most recently pushed to the engine. Every input is injected, so this tests
/// without a widget tree, a container, or a live engine.
///
/// Tests the drawn [MapShape] directly rather than re-deriving a shape from
/// [MarkerCluster] data: one source of truth for eye and finger, and any
/// future display-shape change (inflation policy, rounding alignment)
/// inherits tap correctness automatically.
library;

import 'dart:math' show sqrt;
import 'dart:ui' show Offset;

import 'package:map_patina/map_patina.dart' show LngLat, MapShape;

import 'package:geo_social/core/engines/clustering/marker_cluster.dart';
import 'package:geo_social/core/engines/clustering/projection.dart'
    show LocalProjection;
import 'package:geo_social/core/utils/geo_utils.dart' show distanceMetres;
import './marker_overlay.dart' show PaintedMarkerCard;
import './shapes_binding.dart' show ShapePush;

/// What a tap resolved to, in the priority a caller's dispatch switches on.
/// Carries the resolved [MarkerCluster] directly rather than an id — no id
/// exists to go stale between the tap and the dispatch.
sealed class MapTapHit {
  const MapTapHit();
}

/// The tap landed on a marker card's frame — the card grammar's "this post"
/// verb, as against a hull's "this place".
class MarkerCardHit extends MapTapHit {
  const MarkerCardHit({required this.cluster, required this.postId});

  /// The cluster the card stands for — its list is what a drill opens.
  final MarkerCluster cluster;

  /// The post the card was previewing when it painted, which is what the tap
  /// opens: a sticky leader for a multi-member cluster, the seed otherwise.
  final String postId;
}

/// The tap landed on a live (currently rendered) cluster.
class LiveClusterHit extends MapTapHit {
  const LiveClusterHit(this.cluster);
  final MarkerCluster cluster;
}

/// The tap landed on a ghost cluster — the dimmed prior level a drill left
/// behind.
class GhostClusterHit extends MapTapHit {
  const GhostClusterHit(this.cluster);
  final MarkerCluster cluster;
}

/// The tap hit neither — bare map.
class NoMapHit extends MapTapHit {
  const NoMapHit();
}

/// The card [painted] — [MarkerCardRegistry.painted] — whose frame contains
/// [localPosition], topmost first: paint order is reversed, so a card drawn
/// over another claims the tap the way it claims the pixels.
///
/// Rects are tested exactly as drawn, with no slop pad. Cards routinely sit
/// behind one another, and an inflated rect would answer for a neighbour's
/// frame; [Rect.contains] is half-open, so the left/top edges belong to the
/// card and the right/bottom edges to whatever is behind it. Only frames are
/// here at all — ground dots and connectors are never tap targets.
PaintedMarkerCard? hitTestMarkerCards({
  required Offset localPosition,
  required List<PaintedMarkerCard> painted,
}) {
  for (var i = painted.length - 1; i >= 0; i--) {
    if (painted[i].rect.contains(localPosition)) return painted[i];
  }
  return null;
}

/// Resolves a tap against [pushed] — [ShapesBinding.lastPush]'s ordered
/// (cluster, shape, isGhost) list — live entries taking priority over
/// ghosts.
/// [tapLat]/[tapLng] is the tap unprojected to ground coordinates.
///
/// Each entry is tested against its own pushed [MapShape] by point count —
/// the same dispatch the engine itself uses (see `map_patina`'s [MapShape]
/// doc): 1 → distance-to-centre, 2 → distance-to-segment, both against the
/// shape's brush; ≥3 → point-in-convex-ring alone, no radius pad. The
/// engine's own containment guarantee (inside align, adjusting fit, spread
/// ≤ 1.0 — what every polygon here is built with) means the drawn ink never
/// leaves the ring, so the ring itself is already the generous tap
/// boundary: the data extent doubles as the touch target, and a corner may
/// show less ink than the ring's true edge under adjusting fit without that
/// shrinking what a tap resolves against. Within one ghost/live tier, a
/// later entry wins over an earlier one it overlaps — the painter's-order
/// convention [ShapesBinding] itself pushes under.
MapTapHit hitTestMapTap({
  required double tapLat,
  required double tapLng,
  required List<ShapePush> pushed,
}) {
  final live = _topHit(pushed, isGhost: false, tapLat: tapLat, tapLng: tapLng);
  if (live != null) return LiveClusterHit(live);

  final ghost = _topHit(pushed, isGhost: true, tapLat: tapLat, tapLng: tapLng);
  if (ghost != null) return GhostClusterHit(ghost);

  return const NoMapHit();
}

MarkerCluster? _topHit(
  List<ShapePush> pushed, {
  required bool isGhost,
  required double tapLat,
  required double tapLng,
}) {
  MarkerCluster? hit;
  for (final p in pushed) {
    if (p.isGhost != isGhost) continue;
    if (_hits(p.shape, tapLat: tapLat, tapLng: tapLng)) hit = p.cluster;
  }
  return hit;
}

/// Dispatches on [shape]'s point count, exactly as the engine's own
/// [MapShape] contract does: one point is a circle and two a capsule, both
/// measured against the brush; three or more is a ring, tested alone, since
/// the engine's containment guarantee (see [hitTestMapTap]'s doc) means the
/// brush never paints past it. The brush is always a metre length.
bool _hits(MapShape shape, {required double tapLat, required double tapLng}) {
  final points = shape.points;
  final brushM = shape.brush.value;
  return switch (points.length) {
    1 => distanceMetres(points[0].lat, points[0].lng, tapLat, tapLng) <= brushM,
    2 =>
      _distanceToSegmentMetres(
            tapLat: tapLat,
            tapLng: tapLng,
            aLat: points[0].lat,
            aLng: points[0].lng,
            bLat: points[1].lat,
            bLng: points[1].lng,
          ) <=
          brushM,
    _ => _pointInConvexRing(points, lat: tapLat, lng: tapLng),
  };
}

/// Point-in-convex-polygon over [ring] (CCW — the engine's own ring
/// convention, matching `convexHull`'s). Treats lng as x and lat as y, valid
/// at the scale a single cluster spans (well under the readable disc's
/// 500 m).
bool _pointInConvexRing(
  List<LngLat> ring, {
  required double lat,
  required double lng,
}) {
  for (var i = 0; i < ring.length; i++) {
    final a = ring[i];
    final b = ring[(i + 1) % ring.length];
    final cross =
        (b.lng - a.lng) * (lat - a.lat) - (b.lat - a.lat) * (lng - a.lng);
    if (cross < 0) return false;
  }
  return true;
}

/// Ground distance in metres from ([tapLat], [tapLng]) to the segment
/// a→b — projected into a local metre plane about the tap itself (so the
/// tap projects trivially to the origin) via the same flat-earth
/// approximation the rest of the clustering/render code uses.
double _distanceToSegmentMetres({
  required double tapLat,
  required double tapLng,
  required double aLat,
  required double aLng,
  required double bLat,
  required double bLng,
}) {
  final proj = LocalProjection(tapLat, tapLng);
  final a = proj.project(aLat, aLng);
  final b = proj.project(bLat, bLng);
  final abx = b.x - a.x, aby = b.y - a.y;
  final abLenSq = abx * abx + aby * aby;
  if (abLenSq == 0) return sqrt(a.x * a.x + a.y * a.y);
  // Project the origin (the tap) onto the line, clamped to the segment.
  var t = (-a.x * abx + -a.y * aby) / abLenSq;
  t = t.clamp(0.0, 1.0);
  final cx = a.x + t * abx, cy = a.y + t * aby;
  return sqrt(cx * cx + cy * cy);
}
