import '../clustering/marker_cluster.dart';
import '../models/discovery_cell.dart';
import '../models/post.dart';

class MapScene {
  const MapScene({
    this.clusters = const [],
    this.discovery = const [],
    this.feedPins = const [],
    this.activePostId,
    this.centerLat = 0,
  });

  final List<MarkerCluster> clusters;
  final List<DiscoveryCell> discovery;
  final List<Post> feedPins;
  final String? activePostId;

  // Latitude of the projection origin used when building the cluster index.
  // Passed to feature builders so spreadPx is lat-correct per cluster.
  final double centerLat;

  static const empty = MapScene();
}
