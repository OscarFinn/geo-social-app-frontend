import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:geo_social/core/engines/clustering/greedy_clusterer.dart';
import 'package:geo_social/core/engines/map_render/map_scene.dart';
import './cluster_index_provider.dart';
import './clusters_provider.dart';
import './discovery_provider.dart';
import './map_focus_provider.dart';
import './zoom_bin_provider.dart';
import '../posts/pin_capture_provider.dart';
import './cluster_snippets_provider.dart';

export 'package:geo_social/core/engines/map_render/map_scene.dart' show MapScene;

// ── mapSceneProvider ──────────────────────────────────────────────────────────

final mapSceneProvider = Provider<MapScene>(
  (ref) {
    // While a pin interaction is active the pin, its 50 m ring, and the
    // invalid-drop marker are pixel overlays on the map screen (not map
    // features), so the scene goes empty — which also hides the clusters and
    // discovery dots to cut visual noise during placement.
    if (ref.watch(pinCaptureProvider.select((p) => p.active))) {
      return const MapScene();
    }

    final bin = ref.watch(zoomBinProvider);
    final centerLat =
        ref.watch(clusterIndexProvider.select((idx) => idx?.centerLat)) ?? 0.0;
    final focus = ref.watch(mapFocusProvider);
    final previews = ref.watch(clusterSnippetsProvider).value ?? const {};
    final snippets = {
      for (final e in previews.entries)
        e.key: e.value.body.length > 50
            ? '${e.value.body.substring(0, 50)}…'
            : e.value.body,
    };
    return MapScene(
      clusters: ref.watch(clustersProvider(bin)),
      discovery: ref.watch(discoveryProvider).value ?? const [],
      centerLat: centerLat,
      highlightIds: focus.highlightIds,
      primaryId: focus.primaryId,
      seedSnippets: snippets,
    );
  },
  name: 'mapScene',
);
