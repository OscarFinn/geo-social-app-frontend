import 'package:maplibre_gl/maplibre_gl.dart';

import '../../clustering/marker_cluster.dart';
import '../../clustering/zoom_radius.dart';
import '../../instrumentation.dart';
import '../../models/discovery_cluster.dart';
import '../../utils/geo_utils.dart';
import '../../utils/h3_utils.dart';
import 'marker_send_guard.dart';

abstract interface class GeoJsonSink {
  Future<void> sendClusters(List<MarkerCluster> clusters, {required double absorptionR});
  Future<void> sendDiscovery(List<DiscoveryCluster> clusters);
  Future<void> clearAll();
}

/// Production adapter: wraps [MapLibreMapController], owns the diff-guard and
/// GeoJSON payload construction for cluster and discovery markers.
///
/// A3 in the architecture plan grows this into the full MapSceneRenderer.
class ControllerGeoJsonSink implements GeoJsonSink {
  ControllerGeoJsonSink(this._controller);

  final MapLibreMapController _controller;
  List<MarkerCluster>? _lastClusters;
  List<DiscoveryCluster>? _lastDiscovery;

  @override
  Future<void> sendClusters(
    List<MarkerCluster> clusters, {
    required double absorptionR,
  }) async {
    if (clustersSame(clusters, _lastClusters)) return;
    _lastClusters = clusters;
    await span(
      'send.markers',
      () => _controller.setGeoJsonSource('markers-source', {
        'type': 'FeatureCollection',
        'features': [
          for (final c in clusters) _clusterFeature(c, absorptionR),
        ],
      }),
    );
  }

  @override
  Future<void> sendDiscovery(List<DiscoveryCluster> clusters) async {
    if (discoverySame(clusters, _lastDiscovery)) return;
    _lastDiscovery = clusters;
    await _controller.setGeoJsonSource('discovery-source', {
      'type': 'FeatureCollection',
      'features': [
        for (final c in clusters) _discoveryFeature(c),
      ],
    });
  }

  @override
  Future<void> clearAll() async {
    _lastClusters = null;
    _lastDiscovery = null;
    const empty = {
      'type': 'FeatureCollection',
      'features': <Map<String, dynamic>>[],
    };
    await Future.wait([
      _controller.setGeoJsonSource('markers-source', empty),
      _controller.setGeoJsonSource('discovery-source', empty),
    ]);
  }
}

Map<String, dynamic> _clusterFeature(MarkerCluster c, double absorptionR) => {
      'type': 'Feature',
      'id': c.seed.id,
      'geometry': {
        'type': 'Point',
        'coordinates': [c.seed.lng, c.seed.lat],
      },
      'properties': {
        if (c.count > 1) 'count': c.count.toString(),
        'radius': clusterMarkerRadius(spread: c.spread, absorptionRadius: absorptionR),
      },
    };

Map<String, dynamic> _discoveryFeature(DiscoveryCluster c) {
  final center = cellCenter(c.cellId);
  return {
    'type': 'Feature',
    'id': c.cellId,
    'geometry': {
      'type': 'Point',
      'coordinates': [center.longitude, center.latitude],
    },
    'properties': {
      'postCount': c.postCount,
      'range': discoveryCountRange(c.postCount),
    },
  };
}
