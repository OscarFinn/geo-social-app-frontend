/// Pure, Riverpod-free hit-testing for a `MapPatina` tap against the app's
/// own cluster/ghost state — the app-owned replacement for the old plugin's
/// per-layer feature callback (`docs/map-engine-requirements.md`:
/// "hit-testing owned by the app"). Every input is injected, so this tests
/// without a widget tree, a container, or a live engine.
library;

import 'dart:math' show Point, pow;

import 'package:geo_social/core/engines/clustering/marker_cluster.dart';
import 'package:geo_social/core/engines/clustering/zoom_radius.dart'
    show kClusterMinRadiusPx, kMaxZoom, kMinZoom;
import 'package:geo_social/core/engines/map_render/camera_projection.dart';
import 'package:geo_social/core/engines/map_render/radius_expression.dart'
    show coverPxFromMetres, kCoverCoeffMax, kCoverCoeffMin;
import 'package:geo_social/core/engines/map_render/view_quad.dart'
    show ScreenPoint;

/// What a tap resolved to, in the priority a caller's dispatch switches on —
/// mirrors the old callback's `layerId` branch, now carrying the resolved
/// [MarkerCluster] directly rather than an id the caller looked back up (so
/// there is no id left to go stale between the tap and the lookup).
sealed class MapTapHit {
  const MapTapHit();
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

/// Resolves a tap against [liveClusters] then [ghostClusters], in that
/// priority order — a live cell always wins over a ghost sitting underneath
/// it, matching the old plugin's implicit layer-declaration order stated
/// explicitly here. [tapLat]/[tapLng] is the tap unprojected to ground
/// coordinates; [tapScreen] is the same tap in screen space, needed only for
/// a hull-less cell's circle fallback. [projection]/[centerLat] feed that
/// fallback's radius the same inputs the layer expression it replaces drew
/// with.
///
/// Each cluster is tested by its hull when it has one — scaled by
/// [MarkerCluster.hullScale] about the centroid, the same inflation
/// `feature_builders.dart`'s `clusterHullFeature` draws, so a tap lands
/// exactly where the display ring visibly is rather than on the true
/// (unscaled) membership boundary — or by its catchment circle otherwise.
/// Within one list, a later entry wins over an earlier one it overlaps: the
/// draw-order convention the renderer's own feature list follows (last
/// feature on top).
MapTapHit hitTestMapTap({
  required double tapLat,
  required double tapLng,
  required ScreenPoint tapScreen,
  required CameraProjection projection,
  required double centerLat,
  required List<MarkerCluster> liveClusters,
  required List<MarkerCluster> ghostClusters,
}) {
  final live = _topHit(
    liveClusters,
    tapLat: tapLat,
    tapLng: tapLng,
    tapScreen: tapScreen,
    projection: projection,
    centerLat: centerLat,
  );
  if (live != null) return LiveClusterHit(live);

  final ghost = _topHit(
    ghostClusters,
    tapLat: tapLat,
    tapLng: tapLng,
    tapScreen: tapScreen,
    projection: projection,
    centerLat: centerLat,
  );
  if (ghost != null) return GhostClusterHit(ghost);

  return const NoMapHit();
}

MarkerCluster? _topHit(
  List<MarkerCluster> clusters, {
  required double tapLat,
  required double tapLng,
  required ScreenPoint tapScreen,
  required CameraProjection projection,
  required double centerLat,
}) {
  MarkerCluster? hit;
  for (final c in clusters) {
    final hits = c.hull.isNotEmpty
        ? _pointInInflatedHull(c, lat: tapLat, lng: tapLng)
        : _pointInCatchmentCircle(
            c,
            tapScreen: tapScreen,
            projection: projection,
            centerLat: centerLat,
          );
    if (hits) hit = c;
  }
  return hit;
}

/// Point-in-convex-polygon over [c.hull], scaled about [c.centroid] by
/// [MarkerCluster.hullScale] (a no-op at the default `1.0`). Treats lng as x
/// and lat as y, matching `convex_hull.dart`'s own convention — valid at the
/// scale a single cluster spans (well under the readable disc's 500 m).
bool _pointInInflatedHull(
  MarkerCluster c, {
  required double lat,
  required double lng,
}) {
  if (c.hull.length < 3) return false;
  final scale = c.hullScale;
  final cx = c.centroid.lng;
  final cy = c.centroid.lat;
  final ring = [
    for (final v in c.hull)
      Point<double>(cx + scale * (v.lng - cx), cy + scale * (v.lat - cy)),
  ];
  final p = Point<double>(lng, lat);
  // convexHull returns a CCW ring; inside iff p is never right of an edge.
  for (var i = 0; i < ring.length; i++) {
    final a = ring[i];
    final b = ring[(i + 1) % ring.length];
    final cross = (b.x - a.x) * (p.y - a.y) - (b.y - a.y) * (p.x - a.x);
    if (cross < 0) return false;
  }
  return true;
}

bool _pointInCatchmentCircle(
  MarkerCluster c, {
  required ScreenPoint tapScreen,
  required CameraProjection projection,
  required double centerLat,
}) {
  final screen = projection.project(c.centroid.lat, c.centroid.lng);
  if (screen == null) return false; // past the horizon — can't have been tapped
  final dx = screen.sx - tapScreen.sx;
  final dy = screen.sy - tapScreen.sy;
  final r = _circleRadiusPx(c, projection.zoom, centerLat);
  return dx * dx + dy * dy <= r * r;
}

/// Mirrors `radius_expression.dart`'s `clusterRadiusExpression` — the
/// zoom-interpolated pixel radius a hull-less cell's catchment circle draws
/// at (MapLibre's `interpolate`/`exponential` base-2 formula between the
/// [kMinZoom]/[kMaxZoom] stops), evaluated directly since app-side hit
/// testing has no layer expression to ask.
double _circleRadiusPx(MarkerCluster c, double zoom, double centerLat) {
  final coverPx = coverPxFromMetres(c.spread, centerLat);
  final factor =
      (pow(2, zoom - kMinZoom) - 1) / (pow(2, kMaxZoom - kMinZoom) - 1);
  final coeff = kCoverCoeffMin + (kCoverCoeffMax - kCoverCoeffMin) * factor;
  final r = coeff * coverPx;
  return r < kClusterMinRadiusPx ? kClusterMinRadiusPx : r;
}
