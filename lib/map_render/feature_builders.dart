import '../clustering/marker_cluster.dart';
import '../models/discovery_cell.dart';
import '../models/post.dart';
import '../utils/geo_utils.dart';
import 'radius_expression.dart';

Map<String, dynamic> clusterFeature(MarkerCluster c, double centerLat) => {
      'type': 'Feature',
      'id': c.seed.id,
      'geometry': {
        'type': 'Point',
        'coordinates': [c.seed.lng, c.seed.lat],
      },
      'properties': {
        if (c.count > 1) 'count': c.count.toString(),
        'coverPx': coverPxFromMetres(c.radiusMetres, centerLat),
      },
    };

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

Map<String, dynamic> featureCollection(List<Map<String, dynamic>> features) => {
      'type': 'FeatureCollection',
      'features': features,
    };

const _kEmptyFc = {
  'type': 'FeatureCollection',
  'features': <Map<String, dynamic>>[],
};

Map<String, dynamic> emptyFc() => _kEmptyFc;
