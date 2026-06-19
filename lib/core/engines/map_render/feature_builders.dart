import 'package:geo_social/core/engines/clustering/marker_cluster.dart';
import 'package:geo_social/core/models/discovery_cell.dart';
import 'package:geo_social/core/utils/geo_utils.dart';
import 'package:geo_social/core/engines/map_render/radius_expression.dart';

/// hl values for the clusters/pins layer `circleColor` match expression.
/// 0 = default, 1 = in list, 2 = primary (current card).
const int hlDefault = 0;
const int hlInList = 1;
const int hlPrimary = 2;

Map<String, dynamic> clusterFeature(
  MarkerCluster c,
  double centerLat, {
  Set<String> highlightIds = const {},
  String? primaryId,
}) {
  final id = c.seed.id;
  final hl = id == primaryId
      ? hlPrimary
      : highlightIds.contains(id)
          ? hlInList
          : hlDefault;
  return {
    'type': 'Feature',
    'id': id,
    'geometry': {
      'type': 'Point',
      'coordinates': [c.seed.lng, c.seed.lat],
    },
    'properties': {
      if (c.count > 1) 'count': c.count.toString(),
      'coverPx': coverPxFromMetres(c.spread, centerLat),
      'hl': hl,
      'postType': c.seed.postType.toJson(),
    },
  };
}

Map<String, dynamic> discoveryFeature(DiscoveryCell c) => {
      'type': 'Feature',
      'id': c.cellId,
      'geometry': {
        'type': 'Point',
        'coordinates': [c.lng, c.lat],
      },
      'properties': {
        'postCount': c.postCount,
        'range': discoveryCountRange(c.postCount),
      },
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

Map<String, dynamic> featureCollection(List<Map<String, dynamic>> features) => {
      'type': 'FeatureCollection',
      'features': features,
    };

const _kEmptyFc = {
  'type': 'FeatureCollection',
  'features': <Map<String, dynamic>>[],
};

Map<String, dynamic> emptyFc() => _kEmptyFc;
