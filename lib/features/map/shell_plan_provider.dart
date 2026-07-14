import 'dart:math';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:geo_social/core/engines/clustering/depth_shells.dart';
import 'package:geo_social/core/engines/clustering/greedy_clusterer.dart'
    show ClusterIndexGeometry;
import './camera_pose_provider.dart';
import './cluster_index_provider.dart';
import './map_director_provider.dart';

/// The current depth-shell [DepthPlan] — camera-to-map distance, pose, and cull
/// depth — derived from the observed camera pose, or a synthesised top-down pose
/// while a cluster panel is open (`clusterRenderBin` set). `null` until an index
/// and a real viewport exist.
///
/// Single source of truth for the plan: `clustersProvider` clusters against it
/// and the debug HUD reads its distance, so neither recomputes the geometry.
final shellPlanProvider = Provider<DepthPlan?>((ref) {
  final index = ref.watch(clusterIndexProvider);
  if (index == null) return null;

  final clusterRenderBin = ref.watch(
    mapDirectorProvider.select((d) => d.clusterRenderBin),
  );
  final live = ref.watch(cameraPoseProvider);
  final reading = clusterRenderBin != null
      ? CameraReading(
          zoom: clusterRenderBin + 0.5,
          pitchDeg: 0,
          bearingDeg: 0,
          targetLat: live.targetLat,
          targetLng: live.targetLng,
          viewportHeightPx: live.viewportHeightPx,
        )
      : live;

  if (reading.viewportHeightPx <= 0) return null;

  final target = index.projection.project(reading.targetLat, reading.targetLng);
  return buildDepthPlan(
    zoom: reading.zoom,
    pitchRad: reading.pitchDeg * pi / 180,
    bearingRad: reading.bearingDeg * pi / 180,
    targetX: target.x,
    targetY: target.y,
    viewportHeightPx: reading.viewportHeightPx,
    latDeg: index.centerLat,
  );
}, name: 'shellPlan');
