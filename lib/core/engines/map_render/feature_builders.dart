import 'package:geo_social/core/engines/clustering/marker_cluster.dart';
import 'package:geo_social/core/models/far_cell.dart';
import 'package:geo_social/core/utils/geo_utils.dart';
import 'package:geo_social/core/engines/map_render/map_sources.dart';
import 'package:geo_social/core/engines/map_render/radius_expression.dart';

/// hl values for the clusters/pins layer `circleColor` match expression.
/// 0 = default, 1 = in list, 2 = primary (current card).
const int hlDefault = 0;
const int hlInList = 1;
const int hlPrimary = 2;

int _hlFor(String id, Set<String> highlightIds, String? primaryId) =>
    id == primaryId
    ? hlPrimary
    : highlightIds.contains(id)
    ? hlInList
    : hlDefault;

/// The label feature (count + post-type letter, and the fallback circle for
/// a degenerate/hull-less cell) — drawn at the hull's centroid, not the
/// seed, so it stays centred over the marker regardless of which member led.
Map<String, dynamic> clusterFeature(
  MarkerCluster c,
  double centerLat, {
  Set<String> highlightIds = const {},
  String? primaryId,
}) {
  final id = c.seed.id;
  final hl = _hlFor(id, highlightIds, primaryId);
  return {
    'type': 'Feature',
    'id': id,
    'geometry': {
      'type': 'Point',
      'coordinates': [c.centroid.lng, c.centroid.lat],
    },
    'properties': {
      if (c.count > 1) 'count': c.count.toString(),
      'coverPx': coverPxFromMetres(c.spread, centerLat),
      'hl': hl,
      'postType': c.seed.postType.toJson(),
      'hulled': c.hull.isNotEmpty,
    },
  };
}

/// The hull-fill marker itself — a closed `Polygon` from [c]'s hull ring,
/// inflated about [MarkerCluster.centroid] by [MarkerCluster.hullScale]
/// (a no-op at the default `1.0`). Only ever called for a cell with a
/// non-empty hull; a degenerate cell has no polygon to draw and falls back
/// to [clusterFeature]'s circle instead.
Map<String, dynamic> clusterHullFeature(
  MarkerCluster c, {
  Set<String> highlightIds = const {},
  String? primaryId,
}) {
  final id = c.seed.id;
  List<double> lngLat(({double lat, double lng}) v) => [
    c.centroid.lng + c.hullScale * (v.lng - c.centroid.lng),
    c.centroid.lat + c.hullScale * (v.lat - c.centroid.lat),
  ];
  final ring = [for (final v in c.hull) lngLat(v), lngLat(c.hull.first)];
  return {
    'type': 'Feature',
    'id': id,
    'geometry': {
      'type': 'Polygon',
      'coordinates': [ring],
    },
    'properties': {'hl': _hlFor(id, highlightIds, primaryId)},
  };
}

Map<String, dynamic> farFeature(FarCell c) => {
  'type': 'Feature',
  'id': c.cellId,
  'geometry': {
    'type': 'Point',
    'coordinates': [c.lng, c.lat],
  },
  'properties': {'patina': c.patina, 'pulse': c.pulse},
};

Map<String, dynamic> pinFeature(double lat, double lng) => {
  'type': 'Feature',
  'geometry': {
    'type': 'Point',
    'coordinates': [lng, lat],
  },
  'properties': const {},
};

Map<String, dynamic> pinRadiusFeature(double anchorLat, double anchorLng) => {
  'type': 'Feature',
  'geometry': {
    'type': 'Point',
    'coordinates': [anchorLng, anchorLat],
  },
  'properties': {
    'coverPx': coverPxFromMetres(kMaxPinDistanceMetres, anchorLat),
  },
};

/// The pooled `addImage` name for preview image [slot] — stable across
/// reclusters; only the bytes registered under it change (see
/// `MapSceneRenderer`).
String previewSlotName(int slot) => 'preview-$slot';

/// The preview symbol feature for a cluster holding [slot] — drawn at its
/// centroid (matching [clusterFeature], not the seed), `iconImage` naming
/// the pooled bitmap the renderer registered for that slot.
Map<String, dynamic> previewFeature(MarkerCluster c, int slot) => {
  'type': 'Feature',
  'id': c.seed.id,
  'geometry': {
    'type': 'Point',
    'coordinates': [c.centroid.lng, c.centroid.lat],
  },
  'properties': {'iconImage': previewSlotName(slot)},
};

/// The native text-marker feature for a text-only cluster holding a preview
/// slot this frame — drawn at its centroid, matching [previewFeature].
/// [resolved] selects the blank frame (with [text] rendered over it via the
/// layer's own `textField`) versus the loading skeleton frame, whose baked-in
/// placeholder bars must never have real [text] drawn across them, so the
/// feature carries an empty string while loading rather than the real body.
Map<String, dynamic> textMarkerFeature(
  MarkerCluster c, {
  required bool resolved,
  required String text,
}) => {
  'type': 'Feature',
  'id': c.seed.id,
  'geometry': {
    'type': 'Point',
    'coordinates': [c.centroid.lng, c.centroid.lat],
  },
  'properties': {
    'iconImage': resolved
        ? kMarkerFrameTextImage
        : kMarkerFrameTextSkeletonImage,
    'text': resolved ? text : '',
  },
};

/// The ground-tie dot at [c]'s seed's real GPS coordinate — shown for every
/// cluster regardless of whether it holds a preview.
Map<String, dynamic> dotFeature(MarkerCluster c) => {
  'type': 'Feature',
  'id': c.seed.id,
  'geometry': {
    'type': 'Point',
    'coordinates': [c.seed.lng, c.seed.lat],
  },
  'properties': const {},
};

Map<String, dynamic> featureCollection(List<Map<String, dynamic>> features) => {
  'type': 'FeatureCollection',
  'features': features,
};

const _kEmptyFc = {
  'type': 'FeatureCollection',
  'features': <Map<String, dynamic>>[],
};

Map<String, dynamic> emptyFc() => _kEmptyFc;
