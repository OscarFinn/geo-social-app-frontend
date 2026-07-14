import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:geo_social/core/engines/clustering/greedy_clusterer.dart'
    show ClusterIndexGeometry;
import 'package:geo_social/core/engines/map_render/map_scene.dart';
import './cluster_index_provider.dart';
import './clusters_provider.dart';
import './map_director_provider.dart';
import './cluster_snippets_provider.dart';

export 'package:geo_social/core/engines/map_render/map_scene.dart' show MapScene;

// ── mapSceneProvider ──────────────────────────────────────────────────────────

final mapSceneProvider = Provider<MapScene>(
  (ref) {
    final director = ref.watch(mapDirectorProvider);

    // During the create-post surface the director hides clusters to cut
    // visual noise. During placement the pin is a pixel overlay, so the
    // scene is fully empty. During compose the committed pin is a map feature
    // (pinLat/pinLng are non-null) so the renderer shows it above the cleared
    // cluster layer without the form needing a grey location header.
    if (!director.contentVisible) {
      return MapScene(pinLat: director.pinLat, pinLng: director.pinLng);
    }

    final centerLat =
        ref.watch(clusterIndexProvider.select((idx) => idx?.centerLat)) ?? 0.0;
    final previews = ref.watch(clusterSnippetsProvider).value ?? const {};
    final snippets = {
      for (final e in previews.entries)
        e.key: e.value.body.length > 50
            ? '${e.value.body.substring(0, 50)}…'
            : e.value.body,
    };
    // This renderer paints the first feature on top and ignores circleSortKey,
    // so order nearer clusters first — radius grows with depth, so a smaller
    // radius means nearer. Nearer, tighter clusters then occlude farther ones.
    final clusters = ref.watch(clustersProvider).toList()
      ..sort((a, b) => a.radiusMetres.compareTo(b.radiusMetres));
    return MapScene(
      clusters: clusters,
      centerLat: centerLat,
      highlightIds: director.highlightIds,
      primaryId: director.primaryId,
      seedSnippets: snippets,
    );
  },
  name: 'mapScene',
);
