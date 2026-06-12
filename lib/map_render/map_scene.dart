import '../clustering/marker_cluster.dart';
import '../models/discovery_cell.dart';
import '../models/post.dart';

class MapScene {
  const MapScene({
    this.clusters = const [],
    this.discovery = const [],
    this.feedPins = const [],
    this.activePostId,
    this.absorptionR = 0,
  });

  final List<MarkerCluster> clusters;
  final List<DiscoveryCell> discovery;
  final List<Post> feedPins;
  final String? activePostId;
  final double absorptionR;

  static const empty = MapScene();
}
