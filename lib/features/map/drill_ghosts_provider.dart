import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:geo_social/core/engines/clustering/marker_cluster.dart';
import 'package:geo_social/core/navigation/panel_stack_provider.dart';

/// One ghost level: the full cluster list rendered at the moment its drill
/// was tapped, plus the seed currently excluded from view (the drill root
/// whose live subdivision replaces it on the map). The exclusion is mutable
/// via [DrillGhostsNotifier.retarget] — a ghost tap swaps which cluster in
/// this same captured list is "live" without re-capturing.
typedef GhostLevel = ({List<MarkerCluster> clusters, String excludedSeedId});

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
class DrillGhostsNotifier extends Notifier<List<GhostLevel>> {
  @override
  List<GhostLevel> build() {
    ref.listen(panelStackProvider.select(_clusterEntryCount), (_, count) {
      if (count < state.length) {
        state = count == 0 ? const [] : state.sublist(0, count);
      }
    });
    return const [];
  }

  /// Pushes a new ghost level: the full [rendered] cluster list, with the
  /// cluster being drilled into ([excludingSeedId]) marked for exclusion —
  /// what the user was looking at just before the tap. Called at the tap
  /// site, before/as the corresponding [ClusterEntry] push (see class doc).
  void pushLevel(
    List<MarkerCluster> rendered, {
    required String excludingSeedId,
  }) {
    state = [
      ...state,
      (clusters: rendered, excludedSeedId: excludingSeedId),
    ];
  }

  /// Retargets the top level's exclusion to [newExcludedSeedId] — a ghost tap
  /// transferring the drill root (docs/ux-guidelines.md §4, §8 open question
  /// 3): the old root reappears as a ghost sibling in the same captured list,
  /// the new root's blob disappears while its subdivision renders live. The
  /// captured [GhostLevel.clusters] is untouched, only the exclusion moves.
  /// No-op on an empty ghost stack.
  void retarget(String newExcludedSeedId) {
    if (state.isEmpty) return;
    final top = state.last;
    state = [
      ...state.sublist(0, state.length - 1),
      (clusters: top.clusters, excludedSeedId: newExcludedSeedId),
    ];
  }
}

int _clusterEntryCount(List<PanelEntry> stack) =>
    stack.whereType<ClusterEntry>().length;

final drillGhostsProvider =
    NotifierProvider<DrillGhostsNotifier, List<GhostLevel>>(
      DrillGhostsNotifier.new,
      name: 'drillGhosts',
    );

/// The immediate parent context — the one ghost stratum a scene ever renders
/// (docs/ux-guidelines.md §8: one level of dimming, not every ancestor) —
/// with the top level's excluded seed filtered out. Empty when no drill has
/// pushed a level.
final drillGhostTopLevelProvider = Provider<List<MarkerCluster>>(
  (ref) {
    final levels = ref.watch(drillGhostsProvider);
    if (levels.isEmpty) return const [];
    final top = levels.last;
    return [
      for (final c in top.clusters) if (c.seed.id != top.excludedSeedId) c,
    ];
  },
  name: 'drillGhostTopLevel',
);
