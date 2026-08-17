/// Builds the engine camera fit's inputs from a drill's clusters: the ground
/// box covering every hull and seed, and one screen-space box per card.
///
/// The two are separate because they behave differently under zoom -- ground
/// shrinks as the camera pulls back, a card doesn't -- which is what makes
/// the fit solvable in one pass (see `docs/map-patina/camera-fit-plan.md`).
library;

import 'dart:math' as math;

import 'package:flutter/widgets.dart' show Size;
import 'package:map_patina/map_patina.dart'
    show FitBounds, FitCardBox, Hull, HullAlign;

import 'package:geo_social/core/engines/clustering/marker_cluster.dart';
import 'package:geo_social/core/engines/map_render/scene_marker.dart'
    show PhotoMarker, TextMarker;
import 'package:geo_social/core/models/post_type.dart' show PostType;

import './marker_connector_path.dart' show cardFrameSizeFor;
import './marker_overlay.dart' show kMarkerCardFloatPx;

/// Metres per degree of latitude. Constant everywhere, unlike longitude,
/// whose degree shortens with `cos(lat)`.
const double _kMetresPerLatDegree = 111320.0;

/// Ring points below which a hull has no interior of its own, so its ink
/// spreads `brushM` outward from the ring rather than sitting on it: a
/// 1-point circle or a 2-point capsule. Mirrors `Hull`'s own assert.
const int _kMinRingPointsWithInterior = 3;

/// The box a marker card occupies for fit purposes: the card's frame plus
/// the gap it floats above its anchor, so the anchor itself stays inside.
/// Width is unchanged -- a card is centred on its anchor horizontally.
Size _cardBoxFor(PostType postType) {
  final frame = cardFrameSizeFor(
    postType == PostType.textOnly ? const TextMarker() : const PhotoMarker(),
  );
  return Size(frame.width, frame.height + kMarkerCardFloatPx);
}

/// The largest card box any post type can produce. Width and height come
/// from different forms -- a text card is the widest, a photo card the
/// tallest -- so this is a bound, not any real card.
Size get _widestTallestCardBox {
  var width = 0.0;
  var height = 0.0;
  for (final postType in PostType.values) {
    final box = _cardBoxFor(postType);
    width = math.max(width, box.width);
    height = math.max(height, box.height);
  }
  return Size(width, height);
}

/// Breathing room around a drill's framing, on top of whatever card boxes the
/// fit is given. Purely cosmetic -- anything the content needs is a card box.
/// Tunable.
const double kDrillPaddingPx = 12;

/// Stand-in card boxes for the drill's first move, which happens before the
/// sub-clusters (and so their real cards) exist.
///
/// One at each corner of [bounds], sized to the largest card any post type
/// can produce. That reserves a card's height above the box's top edge and
/// half a card's width off each side -- an approximation of the content the
/// second move will carry exactly, so that move tightens in rather than
/// backing out.
///
/// Cards, not padding: the fit already understands anchored screen boxes, and
/// deriving these from the same [cardFrameSizeFor] the real ones use is what
/// stops the two drifting apart.
List<FitCardBox> drillCaptureCards(FitBounds bounds) {
  final box = _widestTallestCardBox;
  return [
    for (final (lng, lat) in [
      (bounds.minLng, bounds.minLat),
      (bounds.maxLng, bounds.minLat),
      (bounds.maxLng, bounds.maxLat),
      (bounds.minLng, bounds.maxLat),
    ])
      FitCardBox(lng: lng, lat: lat, width: box.width, height: box.height),
  ];
}

/// One card box per cluster, anchored on its centroid.
///
/// Every cluster contributes one, even those whose card isn't on screen yet
/// (a photo still fetching its bytes). Framing for the card a cluster will
/// settle into keeps the fit stable as bytes land, and matches how
/// [cardFrameSizeFor] already routes connectors.
List<FitCardBox> drillFitCards(Iterable<MarkerCluster> clusters) => [
  for (final cluster in clusters)
    () {
      final box = _cardBoxFor(cluster.seed.postType);
      return FitCardBox(
        lng: cluster.centroid.lng,
        lat: cluster.centroid.lat,
        width: box.width,
        height: box.height,
      );
    }(),
];

/// The ground box covering every hull's **drawn** extent plus every seed dot,
/// or null when the lot has no span on either axis.
///
/// Taken off [hulls] rather than each cluster's own point list because
/// `hulls_binding.dart` sizes the drawn shape itself -- a circle for a single
/// vertex, a capsule for two, a display-inflated polygon beyond that. Reading
/// the same objects that cross to the engine means the box and the ink can't
/// disagree.
FitBounds? drillFitBounds({
  required Iterable<Hull> hulls,
  required Iterable<MarkerCluster> clusters,
}) {
  final points = <double>[];
  for (final hull in hulls) {
    _addHullExtent(hull, points);
  }
  for (final cluster in clusters) {
    points
      ..add(cluster.seed.lng)
      ..add(cluster.seed.lat);
  }
  return FitBounds.around(points);
}

/// Appends [hull]'s drawn extent to [into] as flat lng/lat pairs.
///
/// A ring of three or more points aligned inside already *is* the ink's outer
/// edge, so its points go in untouched. Anything else spreads outward by the
/// brush, which has no area of its own to sit against, so each ring point
/// contributes its four expanded corners instead.
void _addHullExtent(Hull hull, List<double> into) {
  final ringPoints = hull.ring.length ~/ 2;
  final spreadsOutward =
      ringPoints < _kMinRingPointsWithInterior || hull.align != HullAlign.inside;
  final reachM = spreadsOutward ? hull.brushM * hull.spread : 0.0;

  for (var i = 0; i < ringPoints; i++) {
    final lng = hull.ring[i * 2];
    final lat = hull.ring[i * 2 + 1];
    if (reachM <= 0) {
      into
        ..add(lng)
        ..add(lat);
      continue;
    }
    final dLat = reachM / _kMetresPerLatDegree;
    final cosLat = math.cos(lat * math.pi / 180.0).abs();
    // A pole-adjacent point would divide by ~0; this app never gets near one,
    // but an unguarded divide would poison the whole box with NaN.
    final dLng = cosLat < 1e-6 ? dLat : dLat / cosLat;
    into
      ..add(lng - dLng)
      ..add(lat - dLat)
      ..add(lng + dLng)
      ..add(lat + dLat);
  }
}
