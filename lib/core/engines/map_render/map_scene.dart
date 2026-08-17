import 'dart:ui' as ui;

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
    this.photoImages = const {},
    this.cardBodies = const {},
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
  /// entry per seed the preview selection admitted (a photo seed only once
  /// its bytes exist). A seed absent here draws no card.
  final List<SceneMarker> markers;

  /// Decoded photo bitmaps, keyed by post id. A [PhotoMarker] card resolves
  /// its own content out of here by its [SceneMarker.id]; entries for posts
  /// with no marker this frame are retained content, not a mismatch.
  final Map<String, ui.Image> photoImages;

  /// Resolved body text for [TextMarker] cards, keyed by post id — unbroken;
  /// wrapping and truncation are the card widget's own layout job.
  final Map<String, String> cardBodies;

  static const empty = MapScene();
}
