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
import './ui/marker/marker_style.dart';
import './camera_viewport_provider.dart';
import './cluster_preview_images_provider.dart';
import './clusters_provider.dart';
import './drill_ghosts_provider.dart';
import './last_known_position_provider.dart';
import './map_debug.dart' show kMapDebug;
import './map_director_provider.dart';
import './map_fetch_provider.dart';
import './cluster_snippets_provider.dart';
import './preview_selection_provider.dart';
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
  final textMarkerSeeds = {
    for (final c in selection.selected)
      if (c.seed.postType == PostType.textOnly) c.seed.id,
  };
  final previews = ref.watch(clusterSnippetsProvider).value ?? const {};
  // Only ever computed for a selected text-only seed — a resolved photo
  // post's body is never needed, and breaking it would be wasted work.
  final seedSnippets = {
    for (final id in textMarkerSeeds)
      if (previews[id] != null) id: kMarkerStyle.breakBody(previews[id]!.body),
  };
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
  if (viewport != null) {
    clusters = cullClustersToBounds(clusters, viewport);
    ghostClusters = cullClustersToBounds(ghostClusters, viewport);
  }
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
  // Observational only — the selection above still culls to a lat/lng box.
  // This marks which of the markers that box admitted the camera cannot
  // actually see, which the debug capture freeze renders translucent.
  final quadPairs = kMapDebug ? ref.watch(viewQuadProvider) : null;
  final offscreenSeeds = quadPairs == null
      ? const <String>{}
      : {
          for (final c in partitionClustersByQuad(
            selection.selected,
            quadFromCornerPairs(quadPairs),
          ).outside)
            c.seed.id,
        };
  // A photo-form marker takes precedence over a text-form one on the same
  // seed — never emitted together, since composition skips text-only seeds
  // (see ClusterPreviewImagesNotifier), but the if/else keeps that a real
  // guarantee rather than an assumption a stale/synthetic slot could break.
  final markers = [
    for (final c in clusters)
      if (previewSlots.containsKey(c.seed.id))
        SceneMarker(
          id: c.seed.id,
          centroidLat: c.centroid.lat,
          centroidLng: c.centroid.lng,
          seedLat: c.seed.lat,
          seedLng: c.seed.lng,
          form: PhotoMarker(previewSlots[c.seed.id]!),
          offscreen: offscreenSeeds.contains(c.seed.id),
        )
      else if (textMarkerSeeds.contains(c.seed.id))
        SceneMarker(
          id: c.seed.id,
          centroidLat: c.centroid.lat,
          centroidLng: c.centroid.lng,
          seedLat: c.seed.lat,
          seedLng: c.seed.lng,
          form: TextMarker(seedSnippets[c.seed.id]),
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
