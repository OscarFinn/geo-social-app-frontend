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
    this.highlightIds = const {},
    this.primaryId,
    this.seedSnippets = const {},
    this.pinLat,
    this.pinLng,
    this.pinAnchorLat,
    this.pinAnchorLng,
  });

  final List<MarkerCluster> clusters;
  final List<DiscoveryCell> discovery;
  final List<Post> feedPins;
  final String? activePostId;

  // Create-post pin capture — the draggable pin and the fixed-anchor radius
  // circle it can't leave. Both null when pin capture is inactive.
  final double? pinLat;
  final double? pinLng;
  final double? pinAnchorLat;
  final double? pinAnchorLng;

  // Latitude of the projection origin used when building the cluster index.
  // Passed to feature builders so coverPx is lat-correct per cluster.
  final double centerLat;

  /// Post ids visible in the panel list — rendered with hl=1 on the map.
  final Set<String> highlightIds;

  /// The single post currently shown in card mode — rendered with hl=2.
  final String? primaryId;

  /// Seed body snippets keyed by seed post id, shown as a label on markers.
  final Map<String, String> seedSnippets;

  static const empty = MapScene();
}
