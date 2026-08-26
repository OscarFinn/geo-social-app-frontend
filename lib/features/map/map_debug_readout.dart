import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:geo_social/core/engines/map_render/view_quad.dart';
import 'package:geo_social/core/engines/map_render/viewport_cull.dart';
import './camera_settled_provider.dart';
import './map_debug.dart';
import './map_scene_provider.dart';
import './cluster_preview_selection_provider.dart';

/// How many of the cells actually being rendered, and of the selected
/// markers, fall inside the settle's view quad — and how many do not.
typedef CameraQuadSplit = ({
  int cellsOn,
  int cellsOff,
  int markersOn,
  int markersOff,
});

/// The debug HUD's on/off-screen readout, [kMapDebug] only. Null until the
/// first camera settle gives it a quad.
///
/// Both figures measure the same waste from different ends. `cellsOff` is
/// hull polygons, ring donuts and circle bands built, encoded and shipped
/// over the channel for ground the camera cannot see; `markersOff` is
/// composed bitmaps and fetched thumbnails spent the same way. Cells are
/// counted off the
/// scene's own cluster list — what the renderer is actually given — rather
/// than off `clustersProvider`, which is every cluster at the bin whether
/// rendered or not and so says nothing about render cost.
///
/// A derived provider rather than a computation in the map screen's `build`
/// so the walk runs when the scene, the selection or the camera change — not
/// on every unrelated rebuild of a screen that also watches the panel stack,
/// the director and the create-post surface.
final cameraQuadSplitProvider = Provider<CameraQuadSplit?>((ref) {
  if (!kMapDebug) return null;
  final pairs = ref.watch(cameraSettledProvider.select((s) => s.quad));
  if (pairs == null) return null;
  final quad = quadFromCornerPairs(pairs);
  final cells = partitionClustersByQuad(
    ref.watch(mapSceneProvider).clusters,
    quad,
  );
  final markers = partitionClustersByQuad(
    ref.watch(clusterPreviewSelectionProvider),
    quad,
  );
  return (
    cellsOn: cells.inside.length,
    cellsOff: cells.outside.length,
    markersOn: markers.inside.length,
    markersOff: markers.outside.length,
  );
}, name: 'cameraQuadSplit');
