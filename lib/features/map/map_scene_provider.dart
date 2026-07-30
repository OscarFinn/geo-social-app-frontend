import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:geo_social/core/engines/clustering/marker_cluster.dart';
import 'package:geo_social/core/engines/clustering/projection.dart';
import 'package:geo_social/core/engines/map_render/map_scene.dart';
import 'package:geo_social/core/engines/map_render/scene_marker.dart';
import 'package:geo_social/core/engines/map_render/view_quad.dart';
import 'package:geo_social/core/engines/map_render/viewport_cull.dart';
import 'package:geo_social/core/models/far_cell.dart';
import 'package:geo_social/core/models/post_type.dart';
import 'package:geo_social/core/observability/settle_profile.dart';
import './camera_viewport_provider.dart';
import './cluster_preview_images_provider.dart';
import './clusters_provider.dart';
import './drill_ghosts_provider.dart';
import './last_known_position_provider.dart';
import './map_debug.dart' show kMapDebug;
import './map_director_provider.dart';
import './map_fetch_provider.dart';
import './preview_selection_provider.dart';
import './settled_camera_pose_provider.dart';
import './ui/camera_control_glyphs.dart' show kPitchGlyphMaxTiltDegrees;
import './view_quad_provider.dart';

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
/// independent of [PreviewSelectionNotifier.candidacyQuadPaddingFactor] so
/// the two sites can be retuned apart later. Same numeric default as
/// [kDefaultCandidacyQuadPaddingFactor] today, but its own named constant
/// rather than a shared reference.
const double kSceneCullQuadPaddingFactor = kDefaultCandidacyQuadPaddingFactor;

// ── mapSceneProvider ──────────────────────────────────────────────────────────

final mapSceneProvider = Provider<MapScene>((ref) {
  final director = ref.watch(mapDirectorProvider);

  // During the create-post surface the director hides clusters to cut
  // visual noise. During placement the pin is a pixel overlay, so the
  // scene is fully empty. During compose the committed pin is a map feature
  // (pinLat/pinLng are non-null) so the renderer shows it above the cleared
  // cluster layer without the form needing a grey location header.
  if (!director.contentVisible) {
    return MapScene(pinLat: director.pinLat, pinLng: director.pinLng);
  }

  final origin = ref.watch(lastKnownPositionProvider);
  final far = ref.watch(mapDataProvider.select((s) => s.far));
  // No origin means no disc on screen yet, hence nothing to mask.
  final visibleFar = origin == null
      ? far
      : farBeyondDisc(
          far,
          originLat: origin.lat,
          originLng: origin.lng,
          radiusMetres: kNearRadius,
        );
  final selection = ref.watch(previewSelectionProvider);
  final sortCullStopwatch = settleProfiler.enabled
      ? (Stopwatch()..start())
      : null;
  // This renderer paints the first feature on top and ignores circleSortKey,
  // so order nearer clusters first — radius grows with depth, so a smaller
  // radius means nearer. Nearer, tighter clusters then occlude farther ones.
  var clusters = ref.watch(clustersProvider).toList()
    ..sort((a, b) => a.radiusMetres.compareTo(b.radiusMetres));
  final clustersBeforeCull = clusters.length;
  // Only while a drill is active — a stale ghost stack left over after the
  // drill closed must not leak back onto the scene.
  var ghostClusters = director.drillScope != null
      ? ref.watch(drillGhostTopLevelProvider)
      : const <MarkerCluster>[];
  // Null means pre-first-idle: nothing culled yet, so every cluster passes
  // through rather than the first frame rendering blank.
  final viewport = ref.watch(cameraViewportProvider);
  // Watched unconditionally (not gated behind kMapDebug) — the cull below
  // is production machinery, not a debug read; the debug-only offscreen
  // marking further down reuses this same value.
  final cornerPairs = ref.watch(viewQuadProvider);
  final quad = cornerPairs == null ? null : quadFromCornerPairs(cornerPairs);
  // Same per-settle cadence as viewQuadProvider (both publish from the one
  // _onCameraIdle), so this watch adds no reactivity the quad watch above
  // doesn't already carry.
  final tiltDegrees = ref.watch(settledCameraPoseProvider)?.tiltDegrees ?? 0.0;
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
  final selectionSlots = selection.slots;
  final slotImages = ref.watch(clusterPreviewImagesProvider);
  // Provenance gate: a slot whose registered bitmap was composed for a
  // different seed (a reassignment whose recomposition hasn't landed yet)
  // renders no preview on the new seed rather than the old seed's content.
  final previewSlots = {
    for (final e in selectionSlots.entries)
      if (slotImages[e.value]?.seedId == e.key) e.key: e.value,
  };
  final previewImages = {
    for (final e in slotImages.entries) e.key: e.value.bytes,
  };
  // Debug-only marking of which selected markers the camera can't actually
  // see (the unpadded quad, not the padded cull above) — the debug capture
  // freeze renders these translucent.
  final offscreenSeeds = !kMapDebug || quad == null
      ? const <String>{}
      : {
          for (final c in partitionClustersByQuad(
            selection.selected,
            quad,
          ).outside)
            c.seed.id,
        };
  // A text-only seed always renders — with its composed slot once
  // `ClusterPreviewImagesNotifier` has one, or null (the shared skeleton
  // frame) until then. A photo seed only renders once its slot is composed
  // (the previewSlots gate): unlike a text card, a photo has no static
  // fallback frame to show meanwhile.
  final markers = [
    for (final c in clusters)
      if (c.seed.postType == PostType.textOnly &&
          selectionSlots.containsKey(c.seed.id))
        SceneMarker(
          id: c.seed.id,
          centroidLat: c.centroid.lat,
          centroidLng: c.centroid.lng,
          seedLat: c.seed.lat,
          seedLng: c.seed.lng,
          form: TextMarker(previewSlots[c.seed.id]),
          offscreen: offscreenSeeds.contains(c.seed.id),
        )
      else if (c.seed.postType != PostType.textOnly &&
          previewSlots.containsKey(c.seed.id))
        SceneMarker(
          id: c.seed.id,
          centroidLat: c.centroid.lat,
          centroidLng: c.centroid.lng,
          seedLat: c.seed.lat,
          seedLng: c.seed.lng,
          form: PhotoMarker(previewSlots[c.seed.id]!),
          offscreen: offscreenSeeds.contains(c.seed.id),
        ),
  ];
  return MapScene(
    clusters: clusters,
    ghostClusters: ghostClusters,
    far: visibleFar,
    centerLat: origin?.lat ?? 0.0,
    highlightIds: director.highlightIds,
    primaryId: director.primaryId,
    markers: markers,
    previewImages: previewImages,
  );
}, name: 'mapScene');
