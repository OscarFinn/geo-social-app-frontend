import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../clustering/greedy_clusterer.dart';
import '../../map_render/map_scene.dart';
import '../derived/clusters_provider.dart';
import '../derived/discovery_provider.dart';
import '../sources/feed_provider.dart';
import 'focus_channel_provider.dart';
import 'map_mode_provider.dart';
import '../sources/pin_capture_provider.dart';
import '../sources/seed_previews_provider.dart';

export '../../map_render/map_scene.dart' show MapScene;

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

    final mode = ref.watch(mapModeProvider);
    switch (mode) {
      case BrowseMode():
        final bin = ref.watch(zoomBinProvider);
        final centerLat =
            ref.watch(clusterIndexProvider.select((idx) => idx?.centerLat)) ??
                0.0;
        final focus = ref.watch(focusChannelProvider);
        final previews = ref.watch(seedPreviewsProvider).value ?? const {};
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
      case CellPanelMode(:final feedKey, :final activePostId):
        return MapScene(
          feedPins: ref.watch(feedProvider(feedKey).select((s) => s.posts)),
          activePostId: activePostId,
        );
    }
  },
  name: 'mapScene',
);
