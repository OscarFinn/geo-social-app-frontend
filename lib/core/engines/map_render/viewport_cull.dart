import 'dart:math';

import 'package:geo_social/core/engines/clustering/marker_cluster.dart';
import 'package:geo_social/core/engines/map_render/view_quad.dart';
import 'package:geo_social/core/engines/mercator.dart';

/// A lat/lng bounding box in plain degrees — no maplibre types, so the cull
/// stays testable without native plugins (per architecture rules).
typedef ViewportBounds = ({
  double minLat,
  double maxLat,
  double minLng,
  double maxLng,
});

/// Synthesizes where the viewport is *now* without a fresh
/// `getVisibleRegion` round trip: recentres [lastRegion]'s span on
/// [curTarget] and scales that span by `2^(zoomAtFetch − curZoom)` — zooming
/// in since the last fetch shrinks it, zooming out grows it. Bearing/tilt
/// changes aren't modelled; at a 500 m disc the error is small and the
/// re-cull trigger margin absorbs it.
ViewportBounds approximateLiveBounds(
  ViewportBounds lastRegion,
  double zoomAtFetch,
  ({double lat, double lng}) curTarget,
  double curZoom,
) {
  final scale = pow(2, zoomAtFetch - curZoom).toDouble();
  final halfLat = (lastRegion.maxLat - lastRegion.minLat) * scale / 2;
  final halfLng = (lastRegion.maxLng - lastRegion.minLng) * scale / 2;
  return (
    minLat: curTarget.lat - halfLat,
    maxLat: curTarget.lat + halfLat,
    minLng: curTarget.lng - halfLng,
    maxLng: curTarget.lng + halfLng,
  );
}

/// True if [inner] falls entirely inside [outer], boundary inclusive — the
/// re-cull gate's containment check.
bool boundsContains(ViewportBounds outer, ViewportBounds inner) {
  return inner.minLat >= outer.minLat &&
      inner.maxLat <= outer.maxLat &&
      inner.minLng >= outer.minLng &&
      inner.maxLng <= outer.maxLng;
}

/// Expands [b] by [fraction] × span on each side, per axis, so the pad scales
/// with the current view rather than a fixed metre distance.
ViewportBounds padBounds(ViewportBounds b, double fraction) {
  final latPad = (b.maxLat - b.minLat) * fraction;
  final lngPad = (b.maxLng - b.minLng) * fraction;
  return (
    minLat: b.minLat - latPad,
    maxLat: b.maxLat + latPad,
    minLng: b.minLng - lngPad,
    maxLng: b.maxLng + lngPad,
  );
}

/// Clusters split by whether their centroid is on screen, each side in input
/// order — see [partitionClustersByQuad].
typedef QuadPartition = ({
  List<MarkerCluster> inside,
  List<MarkerCluster> outside,
});

/// Splits [clusters] on whether each centroid falls inside the view [quad]
/// (mercator fractions, perimeter order — build it with
/// [quadFromCornerPairs]), boundary counting as inside.
///
/// Unlike [cullClustersToBounds] this is the true visible shape rather than a
/// box around it, so under bearing or pitch it rejects the ground a box
/// admits but the camera cannot see. Both sides are returned because the
/// rejected count is the measurement — how much of the marker budget a box
/// cull spends off screen.
///
/// Centroids only, matching [cullClustersToBounds]: a cell straddling the
/// edge is a pad concern, not a geometry one.
QuadPartition partitionClustersByQuad(
  List<MarkerCluster> clusters,
  List<GroundPoint> quad,
) {
  final inside = <MarkerCluster>[];
  final outside = <MarkerCluster>[];
  for (final c in clusters) {
    final ground = (
      mx: mercatorXFraction(c.centroid.lng),
      my: mercatorYFraction(c.centroid.lat),
    );
    (pointInConvex(ground, quad) ? inside : outside).add(c);
  }
  return (inside: inside, outside: outside);
}

/// Keeps clusters whose centroid falls inside [b] (inclusive); order
/// preserved. The pad already absorbs cells straddling the edge, so a
/// centroid check is enough — no per-hull geometry needed.
List<MarkerCluster> cullClustersToBounds(
  List<MarkerCluster> clusters,
  ViewportBounds b,
) {
  return [
    for (final c in clusters)
      if (c.centroid.lat >= b.minLat &&
          c.centroid.lat <= b.maxLat &&
          c.centroid.lng >= b.minLng &&
          c.centroid.lng <= b.maxLng)
        c,
  ];
}

/// Earth radius in metres — the same reference `core/utils/geo_utils.dart`
/// and `clustering/projection.dart` use for their own ground-plane
/// conversions, kept independent here rather than imported.
const double _kEarthRadiusMetres = 6378137.0;
const double _kDegToRad = pi / 180;

/// Metres per degree of latitude — constant on a sphere (unlike the
/// longitude conversion, a north-south step never shrinks toward the
/// poles).
const double _kMetresPerDegreeLat = _kEarthRadiusMetres * _kDegToRad;

/// [clusters] whose ground extent could still reach [b]: the same
/// centroid-in-box test as [cullClustersToBounds], but [b] is expanded per
/// cluster by its own [MarkerCluster.radiusMetres] converted to degrees at
/// [cosLat] first. The wider of the lat/lng conversions is applied on both
/// axes — conservative over precise, since this is only the broad phase: an
/// over-wide admit costs the refine one extra circle test, while an
/// under-wide reject drops a cluster the refine could have kept, which
/// [cullClustersForScene] must never do.
///
/// [cosLat] is computed once by the caller from a single reference latitude
/// for the whole cull rather than per cluster — the same shortcut
/// `LocalProjection` takes for its flat-plane approximation, valid at this
/// app's sub-kilometre cluster radii.
List<MarkerCluster> _sceneBroadPhase(
  List<MarkerCluster> clusters,
  ViewportBounds b,
  double cosLat,
) {
  return [
    for (final c in clusters)
      if (_clusterMayReach(c, b, cosLat)) c,
  ];
}

bool _clusterMayReach(MarkerCluster c, ViewportBounds b, double cosLat) {
  final latExpansionDeg = c.radiusMetres / _kMetresPerDegreeLat;
  final lngExpansionDeg = latExpansionDeg / cosLat;
  final expansionDeg = max(latExpansionDeg, lngExpansionDeg);
  return c.centroid.lat >= b.minLat - expansionDeg &&
      c.centroid.lat <= b.maxLat + expansionDeg &&
      c.centroid.lng >= b.minLng - expansionDeg &&
      c.centroid.lng <= b.maxLng + expansionDeg;
}

/// [clusters] whose ground extent — a circle of [MarkerCluster.radiusMetres]
/// around its own centroid, converted to mercator fraction at the cluster's
/// own latitude — overlaps [paddedQuad]. Unlike [_sceneBroadPhase] this runs
/// per cluster at its true latitude: by the refine there are few enough
/// candidates left that the precision is affordable, and it is precision
/// that catches a hull straddling the padded quad's edge without its
/// centroid ever crossing in.
List<MarkerCluster> _sceneRefine(
  List<MarkerCluster> clusters,
  List<GroundPoint> paddedQuad,
) {
  return [
    for (final c in clusters)
      if (circleOverlapsConvex(
        (
          mx: mercatorXFraction(c.centroid.lng),
          my: mercatorYFraction(c.centroid.lat),
        ),
        mercatorRadiusFraction(c.radiusMetres, c.centroid.lat),
        paddedQuad,
      ))
        c,
  ];
}

/// Clusters admitted to the scene: a radius-expanded AABB test against
/// [viewportBounds] first ([_sceneBroadPhase] — cheap, and kept current
/// mid-gesture by the camera's predictive motion pad), then refined by a
/// circle-vs-quad test against [quad] padded by [paddingFactor] (see
/// [paddedCandidacyQuad] and [_sceneRefine]) once a settle has published one.
/// Both phases test each cluster's own ground extent
/// ([MarkerCluster.radiusMetres]), not just its centroid: the pad is
/// screen-proportional while a hull's reach is ground-metres, so a centroid
/// just outside a tightly-padded quad can still have hull area the camera
/// can see, and a bare centroid test would drop it until the pad or the
/// cluster's own motion caught up.
///
/// [quad] lags the AABB during a gesture (it only advances on settle), which
/// is accepted here: the refine only ever narrows what the broad-phase
/// already passed, never widens it. [quad] null (pre-first-settle) skips the
/// refine outright, so startup stays identical to the broad-phase-only cull;
/// [viewportBounds] null (pre-first-settle too, same trigger) skips the
/// broad-phase the same way.
///
/// [tiltDegrees] and [maxTiltDegrees] pass straight through to
/// [paddedCandidacyQuad] for its far-edge ramp; both are required (no
/// default) since neither has a value this core module can name without
/// either duplicating a literal or reaching into `features/`.
List<MarkerCluster> cullClustersForScene(
  List<MarkerCluster> clusters, {
  required ViewportBounds? viewportBounds,
  required List<GroundPoint>? quad,
  required double tiltDegrees,
  required double maxTiltDegrees,
  double paddingFactor = kDefaultCandidacyQuadPaddingFactor,
}) {
  List<MarkerCluster> broad;
  if (viewportBounds == null) {
    broad = clusters;
  } else {
    final cosLat = cos(
      (viewportBounds.minLat + viewportBounds.maxLat) / 2 * _kDegToRad,
    );
    broad = _sceneBroadPhase(clusters, viewportBounds, cosLat);
  }
  if (quad == null) return broad;
  return _sceneRefine(
    broad,
    paddedCandidacyQuad(
      quad,
      factor: paddingFactor,
      tiltDegrees: tiltDegrees,
      maxTiltDegrees: maxTiltDegrees,
    ),
  );
}
