import 'dart:typed_data';

import 'package:geo_social/core/engines/clustering/marker_cluster.dart';
import 'package:geo_social/core/engines/map_render/scene_marker.dart';
import 'package:geo_social/core/models/far_cell.dart';

class MapScene {
  const MapScene({
    this.clusters = const [],
    this.ghostClusters = const [],
    this.far = const [],
    this.centerLat = 0,
    this.highlightIds = const {},
    this.primaryId,
    this.markers = const [],
    this.previewImages = const {},
    this.pinLat,
    this.pinLng,
    this.pinAnchorLat,
    this.pinAnchorLng,
  });

  final List<MarkerCluster> clusters;

  /// The level above the active drill — dimmed, non-interactive context
  /// rendered beneath [clusters]. Empty outside a drill.
  final List<MarkerCluster> ghostClusters;

  final List<FarCell> far;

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

  /// This frame's photo/text-form markers — a subset of [clusters], one
  /// entry per seed holding a preview slot or resolving as a text-only card.
  /// Feature builders cross-reference each against [clusters] by id to place
  /// its symbol feature; a seed absent here still gets a ground dot, just no
  /// card.
  final List<SceneMarker> markers;

  /// Composed preview bitmaps, keyed by post id — already-PNG bytes assembled
  /// upstream from thumbnail bytes and post metadata. A card resolves its own
  /// content out of here by its [SceneMarker.id]; entries for posts with no
  /// marker this frame are retained content, not a mismatch.
  final Map<String, Uint8List> previewImages;

  static const empty = MapScene();
}
