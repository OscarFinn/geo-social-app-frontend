import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../clustering/zoom_radius.dart';
import '../../map_render/map_scene.dart';
import '../derived/clusters_provider.dart';
import '../derived/discovery_provider.dart';
import '../sources/feed_provider.dart';
import 'map_mode_provider.dart';
import '../sources/me_posts_provider.dart';
import '../sources/readable_points_provider.dart';

export '../../map_render/map_scene.dart' show MapScene;

// ── mapSceneProvider ──────────────────────────────────────────────────────────

final mapSceneProvider = Provider<MapScene>(
  (ref) {
    final mode = ref.watch(mapModeProvider);
    switch (mode) {
      case BrowseMode():
        final bin = ref.watch(zoomBinProvider);
        final lat = ref.watch(
              readablePointsProvider.select((s) => s.lastFetchPosition?.latitude),
            ) ??
            51.5;
        return MapScene(
          clusters: ref.watch(clustersProvider(bin)),
          discovery: ref.watch(discoveryProvider).value ?? const [],
          absorptionR: absorptionRadiusForBin(bin, lat),
        );
      case CellPanelMode(:final feedKey, :final activePostId):
        return MapScene(
          feedPins: ref.watch(feedProvider(feedKey).select((s) => s.posts)),
          activePostId: activePostId,
        );
      case ProfilePanelMode(:final activePostId):
        return MapScene(
          feedPins: ref.watch(mePostsProvider).value ?? const [],
          activePostId: activePostId,
        );
    }
  },
  name: 'mapScene',
);
