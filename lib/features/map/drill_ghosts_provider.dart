import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:geo_social/core/engines/clustering/marker_cluster.dart';
import 'package:geo_social/core/navigation/panel_stack_provider.dart';

/// Ghost context for an active cluster drill (docs/ux-guidelines.md §8) — a
/// stack of levels, one per [ClusterEntry] on [panelStackProvider], each the
/// set of clusters that were on screen the moment that level's drill was
/// tapped.
///
/// A level is captured imperatively via [pushLevel] at the tap site, not read
/// back reactively from `clustersProvider` after the push: on a memo hit the
/// drilled subdivision materializes synchronously, so a reactive read would
/// already see the "after" state instead of the "before" one the ghost layer
/// is supposed to show. Growth is therefore never automatic — only [pushLevel]
/// adds a level. Shrinking is reactive: this notifier watches
/// [panelStackProvider] and truncates down to the current [ClusterEntry]
/// count whenever it drops (a pop, a collapse), so a ghost level never
/// outlives the drill it belongs to. It never grows on its own, and a same-
/// count replacement of the top [ClusterEntry] is left untouched — both are
/// out of scope for this layer.
class DrillGhostsNotifier extends Notifier<List<List<MarkerCluster>>> {
  @override
  List<List<MarkerCluster>> build() {
    ref.listen(panelStackProvider.select(_clusterEntryCount), (_, count) {
      if (count < state.length) {
        state = count == 0 ? const [] : state.sublist(0, count);
      }
    });
    return const [];
  }

  /// Pushes a new ghost level: [rendered] minus the cluster being drilled
  /// into ([excludingSeedId]) — what the user was looking at just before the
  /// tap. Called at the tap site, before/as the corresponding [ClusterEntry]
  /// push (see class doc).
  void pushLevel(
    List<MarkerCluster> rendered, {
    required String excludingSeedId,
  }) {
    state = [
      ...state,
      [for (final c in rendered) if (c.seed.id != excludingSeedId) c],
    ];
  }
}

int _clusterEntryCount(List<PanelEntry> stack) =>
    stack.whereType<ClusterEntry>().length;

final drillGhostsProvider =
    NotifierProvider<DrillGhostsNotifier, List<List<MarkerCluster>>>(
      DrillGhostsNotifier.new,
      name: 'drillGhosts',
    );

/// The immediate parent context — the one ghost stratum a scene ever renders
/// (docs/ux-guidelines.md §8: one level of dimming, not every ancestor).
/// Empty when no drill has pushed a level.
final drillGhostTopLevelProvider = Provider<List<MarkerCluster>>(
  (ref) {
    final levels = ref.watch(drillGhostsProvider);
    return levels.isEmpty ? const [] : levels.last;
  },
  name: 'drillGhostTopLevel',
);
