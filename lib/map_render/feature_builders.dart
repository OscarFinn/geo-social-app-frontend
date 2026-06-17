import '../clustering/marker_cluster.dart';
import '../models/discovery_cell.dart';
import '../models/post.dart';
import '../utils/geo_utils.dart';
import 'radius_expression.dart';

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

Map<String, dynamic> feedPinFeature(Post p, {required bool isActive}) => {
      'type': 'Feature',
      'id': p.id,
      'geometry': {
        'type': 'Point',
        'coordinates': [p.lng, p.lat],
      },
      'properties': {
        'active': isActive,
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
