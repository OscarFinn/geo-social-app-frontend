import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:geo_social/core/engines/clustering/greedy_clusterer.dart';
import 'package:geo_social/core/engines/map_render/map_scene.dart';
import './cluster_index_provider.dart';
import './clusters_provider.dart';
import './discovery_provider.dart';
import './map_director_provider.dart';
import './zoom_bin_provider.dart';
import './cluster_snippets_provider.dart';

export 'package:geo_social/core/engines/map_render/map_scene.dart' show MapScene;

// ── mapSceneProvider ──────────────────────────────────────────────────────────

final mapSceneProvider = Provider<MapScene>(
  (ref) {
    final director = ref.watch(mapDirectorProvider);

    // During pin placement the pin, its 50 m ring, and the invalid-drop marker
    // are pixel overlays on the map screen (not map features), so the director
    // hides map content and the scene goes empty — clearing the clusters and
    // discovery dots to cut visual noise while placing.
    if (!director.contentVisible) {
      return const MapScene();
    }

    final int bin = director.clusterRenderBin ?? ref.watch(zoomBinProvider);
    final centerLat =
        ref.watch(clusterIndexProvider.select((idx) => idx?.centerLat)) ?? 0.0;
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
      highlightIds: director.highlightIds,
      primaryId: director.primaryId,
      seedSnippets: snippets,
    );
  },
  name: 'mapScene',
);
