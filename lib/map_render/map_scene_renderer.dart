import '../models/post.dart';
import '../clustering/marker_cluster.dart';
import '../models/discovery_cell.dart';
import 'feature_builders.dart';
import 'map_scene.dart';
import 'map_sources.dart';
import 'scene_diff.dart';

// ── GeoJsonSink ───────────────────────────────────────────────────────────────

abstract interface class GeoJsonSink {
  Future<void> setGeoJson(String sourceId, Map<String, dynamic> fc);
}

// ── MapSceneRenderer ──────────────────────────────────────────────────────────

class MapSceneRenderer {
  MapSceneRenderer(this._sink);

  final GeoJsonSink _sink;

  // Per-source applied state — updated after each successful send so a
  // partial failure leaves the next diff correct for the sources that did land.
  List<MarkerCluster> _appliedClusters = const [];
  List<DiscoveryCell> _appliedDiscovery = const [];
  List<Post> _appliedFeedPins = const [];
  String? _appliedActivePostId;
  String? _appliedPrimaryId;
  Set<String> _appliedHighlightIds = const {};
  double? _appliedPinLat;
  double? _appliedPinLng;
  double? _appliedPinAnchorLat;
  double? _appliedPinAnchorLng;

  // Latest-wins queue — a second apply() arriving mid-send is held in
  // _pending and dispatched after the in-flight send finishes.
  MapScene? _pending;
  bool _busy = false;

  Future<void> apply(MapScene next) async {
    _pending = next;
    if (_busy) return;
    _busy = true;
    try {
      while (_pending != null) {
        final scene = _pending!;
        _pending = null;
        await _send(scene);
      }
    } finally {
      _busy = false;
    }
  }

  Future<void> _send(MapScene scene) async {
    final clustersChanged = !clustersSame(scene.clusters, _appliedClusters);
    final highlightChanged = !highlightSame(
      scene.primaryId,
      _appliedPrimaryId,
      scene.highlightIds,
      _appliedHighlightIds,
    );

    if (clustersChanged || highlightChanged) {
      await _sink.setGeoJson(
        kClustersSource,
        scene.clusters.isEmpty
            ? emptyFc()
            : featureCollection([
                for (final c in scene.clusters)
                  clusterFeature(
                    c,
                    scene.centerLat,
                    highlightIds: scene.highlightIds,
                    primaryId: scene.primaryId,
                  ),
              ]),
      );
      _appliedClusters = scene.clusters;
      _appliedPrimaryId = scene.primaryId;
      _appliedHighlightIds = scene.highlightIds;
    }

    if (!discoverySame(scene.discovery, _appliedDiscovery)) {
      await _sink.setGeoJson(
        kDiscoverySource,
        scene.discovery.isEmpty
            ? emptyFc()
            : featureCollection([
                for (final c in scene.discovery) discoveryFeature(c),
              ]),
      );
      _appliedDiscovery = scene.discovery;
    }

    if (!feedSame(scene.feedPins, _appliedFeedPins, scene.activePostId, _appliedActivePostId)) {
      await _sink.setGeoJson(
        kFeedSource,
        scene.feedPins.isEmpty
            ? emptyFc()
            : featureCollection([
                for (final p in scene.feedPins)
                  feedPinFeature(p, isActive: p.id == scene.activePostId),
              ]),
      );
      _appliedFeedPins = scene.feedPins;
      _appliedActivePostId = scene.activePostId;
    }

    if (scene.pinLat != _appliedPinLat || scene.pinLng != _appliedPinLng) {
      await _sink.setGeoJson(
        kPinSource,
        scene.pinLat == null || scene.pinLng == null
            ? emptyFc()
            : featureCollection([pinFeature(scene.pinLat!, scene.pinLng!)]),
      );
      _appliedPinLat = scene.pinLat;
      _appliedPinLng = scene.pinLng;
    }

    if (scene.pinAnchorLat != _appliedPinAnchorLat ||
        scene.pinAnchorLng != _appliedPinAnchorLng) {
      await _sink.setGeoJson(
        kPinRadiusSource,
        scene.pinAnchorLat == null || scene.pinAnchorLng == null
            ? emptyFc()
            : featureCollection(
                [pinRadiusFeature(scene.pinAnchorLat!, scene.pinAnchorLng!)]),
      );
      _appliedPinAnchorLat = scene.pinAnchorLat;
      _appliedPinAnchorLng = scene.pinAnchorLng;
    }
  }
}
