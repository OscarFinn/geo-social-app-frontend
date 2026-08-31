import 'package:flutter/foundation.dart' show listEquals, mapEquals;
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:geo_social/core/engines/clustering/marker_cluster.dart';
import 'package:geo_social/core/engines/clustering/projection.dart';
import 'package:geo_social/core/engines/map_render/map_scene.dart';
import 'package:geo_social/core/engines/map_render/scene_marker.dart';
import 'package:geo_social/core/engines/map_render/view_quad.dart';
import 'package:geo_social/core/engines/map_render/viewport_cull.dart';
import 'package:geo_social/core/models/far_cell.dart';
import 'package:geo_social/core/models/post_type.dart';
import 'package:geo_social/core/observability/marker_profile.dart';
import 'package:geo_social/core/observability/reload_probe.dart';
import 'package:geo_social/core/observability/settle_profile.dart';
import './camera_live_provider.dart';
import './camera_viewport_provider.dart';
import './cluster_card_bodies_provider.dart';
import './cluster_media_cache_provider.dart';
import './clusters_provider.dart';
import './drill_focal_provider.dart';
import './drill_ghosts_provider.dart';
import './location_last_known_provider.dart';
import './map_debug.dart' show kMapDebug;
import './map_director_provider.dart';
import './map_fetch_provider.dart';
import './cluster_preview_selection_provider.dart';
import './ui/camera_control_glyphs.dart' show kPitchGlyphMaxTiltDegrees;

export 'package:geo_social/core/engines/map_render/map_scene.dart'
    show MapScene;

/// Far cells whose centroid falls outside the readable disc. Inside it the
/// clusters already carry the story point-by-point, so the far aggregate
/// would only compete with them.
List<FarCell> farBeyondDisc(
  List<FarCell> far, {
  required double originLat,
  required double originLng,
  required double radiusMetres,
}) {
  final projection = LocalProjection(originLat, originLng);
  final radiusSq = radiusMetres * radiusMetres;
  return far.where((cell) {
    final p = projection.project(cell.lat, cell.lng);
    return p.x * p.x + p.y * p.y >= radiusSq;
  }).toList();
}

/// Padding factor for this scene's own quad-based candidacy cull —
/// independent of [ClusterPreviewSelectionNotifier.candidacyQuadPaddingFactor] so
/// the two sites can be retuned apart later. Same numeric default as
/// [kDefaultCandidacyQuadPaddingFactor] today, but its own named constant
/// rather than a shared reference.
const double kSceneCullQuadPaddingFactor = kDefaultCandidacyQuadPaddingFactor;

// ── mapSceneProvider ──────────────────────────────────────────────────────────

/// Wires all map state into a single [MapScene], and publishes one only when
/// that scene differs from the one consumers already hold. The camera writes
/// its viewport on most ticks of a move, and every write rebuilds this
/// provider — but the clusters, markers and content those inputs resolve to
/// are usually the ones already on screen, and a fresh [MapScene] around them
/// would rebuild the engine mount and the whole marker overlay for nothing.
class MapSceneNotifier extends Notifier<MapScene> {
  /// The scene consumers currently hold, and the director it was built
  /// against. The director is kept because `MapEngineHost` reads its
  /// `contentOpacity` off this same publish, so a director change has to go
  /// out even when nothing inside [MapScene] moved.
  MapScene? _published;
  MapDirector? _publishedDirector;

  /// The masked far slice and the two inputs it was derived from — masking
  /// projects every far cell, and the scene rebuilds far more often than
  /// either input moves.
  List<FarCell>? _farSource;
  ({double lat, double lng})? _farOrigin;
  List<FarCell> _visibleFar = const [];

  /// Whether [scene] describes what [published] already describes, so that
  /// instance can be handed back instead. Clusters match by instance, which
  /// is also what keeps `HullsBinding.lastPush` valid across a reuse: the
  /// scene handed back holds the very clusters a tap resolves against.
  bool _matchesPublished(
    MapScene scene,
    MapDirector director,
    MapScene published,
  ) =>
      director == _publishedDirector &&
      scene.centerLat == published.centerLat &&
      identical(scene.far, published.far) &&
      listEquals(scene.clusters, published.clusters) &&
      listEquals(scene.ghostClusters, published.ghostClusters) &&
      listEquals(scene.markers, published.markers) &&
      mapEquals(scene.photoImages, published.photoImages) &&
      mapEquals(scene.cardBodies, published.cardBodies);

  @override
  MapScene build() {
    // Times the scene's own construction, not the dedup check right after it
    // -- a republish that turns out identical is cheap; building the
    // candidate scene to compare against isn't.
    final buildStopwatch = markerProfiler.running
        ? (Stopwatch()..start())
        : null;
    final director = ref.watch(mapDirectorProvider);

    final origin = ref.watch(locationLastKnownProvider);
    final far = ref.watch(mapDataProvider.select((s) => s.far));
    // No origin means no disc on screen yet, hence nothing to mask.
    if (!identical(far, _farSource) || origin != _farOrigin) {
      _farSource = far;
      _farOrigin = origin;
      _visibleFar = origin == null
          ? far
          : farBeyondDisc(
              far,
              originLat: origin.lat,
              originLng: origin.lng,
              radiusMetres: kNearRadius,
            );
    }
    final visibleFar = _visibleFar;
    final selection = ref.watch(clusterPreviewSelectionProvider);
    final sortCullStopwatch = settleProfiler.enabled
        ? (Stopwatch()..start())
        : null;
    // This renderer paints the first feature on top and ignores
    // circleSortKey, so order nearer clusters first — radius grows with
    // depth, so a smaller radius means nearer. Nearer, tighter clusters then
    // occlude farther ones.
    final clusterSource = ref.watch(clustersProvider);
    var clusters = clusterSource.toList()
      ..sort((a, b) => a.radiusMetres.compareTo(b.radiusMetres));
    final clustersBeforeCull = clusters.length;
    // Only while a drill is active — a stale ghost stack left over after the
    // drill closed must not leak back onto the scene.
    final ghostSource = director.drillScope != null
        ? ref.watch(drillGhostTopLevelProvider)
        : const <MarkerCluster>[];
    var ghostClusters = ghostSource;
    // Null means pre-first-idle: nothing culled yet, so every cluster passes
    // through rather than the first frame rendering blank.
    final viewport = ref.watch(cameraViewportProvider);
    // Watched unconditionally (not gated behind kMapDebug) — the cull below
    // is production machinery, not a debug read; the debug-only offscreen
    // marking further down reuses this same value. Live rather than settled,
    // so a cluster preview selection admits mid-move isn't clipped back out
    // here until the next settle.
    final liveCamera = ref.watch(cameraLiveProvider);
    final cornerPairs = liveCamera.quad;
    final quad = cornerPairs == null ? null : quadFromCornerPairs(cornerPairs);
    final tiltDegrees = liveCamera.pose?.tiltDegrees ?? 0.0;
    clusters = cullClustersForScene(
      clusters,
      viewportBounds: viewport,
      quad: quad,
      paddingFactor: kSceneCullQuadPaddingFactor,
      tiltDegrees: tiltDegrees,
      maxTiltDegrees: kPitchGlyphMaxTiltDegrees,
    );
    ghostClusters = cullClustersForScene(
      ghostClusters,
      viewportBounds: viewport,
      quad: quad,
      paddingFactor: kSceneCullQuadPaddingFactor,
      tiltDegrees: tiltDegrees,
      maxTiltDegrees: kPitchGlyphMaxTiltDegrees,
    );
    if (sortCullStopwatch != null) {
      settleProfiler.recordSceneRebuild(
        sortCullMs: sortCullStopwatch.elapsedMicroseconds / 1000,
        clustersBeforeCull: clustersBeforeCull,
        clustersAfterCull: clusters.length,
      );
    }
    final selectedIds = {for (final c in selection) c.leader.id};
    final photoImages = ref.watch(
      clusterMediaCacheProvider.select((s) => s.previewImages),
    );
    final cardBodies = ref.watch(clusterCardBodiesProvider);
    final displayPosts = ref.watch(clusterDisplayPostsProvider);
    // Attribution for a republish that turns out to carry nothing new:
    // without it the probe can only say a scene rebuilt, never which input
    // made it.
    if (reloadProbe.enabled) {
      reloadProbe.recordSceneInputs({
        'director': director,
        'origin': origin,
        'far': far,
        'clusters': clusterSource,
        'ghostClusters': ghostSource,
        'selection': selection,
        'viewport': viewport,
        'liveCamera': liveCamera,
        'photoImages': photoImages,
        'cardBodies': cardBodies,
        'displayPosts': displayPosts,
      });
    }
    // Debug-only marking of which selected markers the camera can't actually
    // see (the unpadded quad, not the padded cull above) — the debug capture
    // freeze renders these translucent.
    final offscreenSeeds = !kMapDebug || quad == null
        ? const <String>{}
        : {
            for (final c in partitionClustersByQuad(selection, quad).outside)
              c.leader.id,
          };
    // A marker exists as soon as its seed is selected, for either form; its
    // card resolves real content vs. its own loading skeleton independently
    // (marker_card.dart), so a marker's existence never waits on decoded
    // bytes. Form and ground-dot position both follow the display post,
    // falling back to the seed's own until one resolves — a sticky leader's
    // card, connector and dot all move together, never just the card content.
    final markers = [
      for (final c in clusters)
        if (selectedIds.contains(c.leader.id))
          SceneMarker(
            id: c.leader.id,
            postId: displayPosts[c.leader.id]?.id ?? c.leader.id,
            centroidLat: c.centroid.lat,
            centroidLng: c.centroid.lng,
            leaderLat: displayPosts[c.leader.id]?.lat ?? c.leader.lat,
            leaderLng: displayPosts[c.leader.id]?.lng ?? c.leader.lng,
            form:
                (displayPosts[c.leader.id]?.postType ?? c.leader.postType) ==
                    PostType.textOnly
                ? const TextMarker()
                : const PhotoMarker(),
            offscreen: offscreenSeeds.contains(c.leader.id),
          ),
    ];
    final scene = MapScene(
      clusters: clusters,
      ghostClusters: ghostClusters,
      far: visibleFar,
      centerLat: origin?.lat ?? 0.0,
      highlightIds: director.highlightIds,
      primaryId: director.primaryId,
      markers: markers,
      photoImages: photoImages,
      cardBodies: cardBodies,
    );
    if (buildStopwatch != null) {
      markerProfiler.recordSpan(
        SpanName.sceneBuild,
        buildStopwatch.elapsedMicroseconds / 1000,
      );
    }
    final published = _published;
    if (published != null && _matchesPublished(scene, director, published)) {
      markerProfiler.recordPublish(fired: false);
      return published;
    }
    markerProfiler.recordPublish(fired: true);
    _published = scene;
    _publishedDirector = director;
    return scene;
  }
}

final mapSceneProvider = NotifierProvider<MapSceneNotifier, MapScene>(
  MapSceneNotifier.new,
  name: 'mapScene',
);
