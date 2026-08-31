import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:geo_social/core/engines/clustering/cluster_rows.dart';
import 'package:geo_social/core/engines/clustering/marker_cluster.dart';
import 'package:geo_social/core/navigation/panel_stack_provider.dart';

/// One ghost level: the full cluster list rendered at the moment its drill
/// was tapped, plus the seed currently excluded from view (the drill root
/// whose live subdivision replaces it on the map). The exclusion is mutable
/// via [DrillGhostsNotifier.retarget] — a ghost tap swaps which cluster in
/// this same captured list is "live" without re-capturing.
///
/// [rows] is the serve [clusters] came from — captured per level, since a
/// ghost tap lands after the provider has moved on. Null when nothing was
/// served at capture time.
typedef GhostLevel = ({
  List<MarkerCluster> clusters,
  String excludedSeedId,
  ServedClusterRows? rows,
});

/// Ghost context for an active cluster drill — a stack of levels, one per
/// [ClusterEntry] on [panelStackProvider], each the set of clusters that were
/// on screen the moment that level's drill was tapped.
///
/// Growth is imperative: only [pushLevel], called at the tap site, adds a
/// level. A reactive read of `clustersProvider` after the push can't work,
/// since a memo hit materializes the drilled subdivision synchronously and
/// would capture the "after" state rather than the "before" one the ghost
/// layer shows.
///
/// Shrinking is reactive: this notifier watches [panelStackProvider] and
/// truncates to the current [ClusterEntry] count whenever it drops, so a ghost
/// level never outlives its drill. A same-count replacement of the top
/// [ClusterEntry] is left untouched.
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

  /// Pushes a new ghost level — what the user was looking at just before
  /// the tap, with the drilled cluster ([excludingSeedId]) marked for
  /// exclusion. Called at the tap site, before the [ClusterEntry] push.
  void pushLevel(
    List<MarkerCluster> rendered, {
    required String excludingSeedId,
    ServedClusterRows? renderedRows,
  }) {
    state = [
      ...state,
      (clusters: rendered, excludedSeedId: excludingSeedId, rows: renderedRows),
    ];
  }

  /// The captured serve [ghost] belongs to and its position in that level,
  /// walking the stack top down — null when no level holds it, or when the
  /// level that does captured no source.
  ({ServedClusterRows rows, int index})? locate(MarkerCluster ghost) {
    for (final level in state.reversed) {
      final rows = level.rows;
      if (rows == null) continue;
      final index = level.clusters.indexOf(ghost);
      if (index != -1) return (rows: rows, index: index);
    }
    return null;
  }

  /// Retargets the top level's exclusion to [newExcludedSeedId] — a ghost tap
  /// transferring the drill root: the old root reappears as a ghost sibling in
  /// the same captured list, the new root's blob disappears while its
  /// subdivision renders live. The captured [GhostLevel.clusters] is
  /// untouched, only the exclusion moves. No-op on an empty ghost stack.
  void retarget(String newExcludedSeedId) {
    if (state.isEmpty) return;
    final top = state.last;
    state = [
      ...state.sublist(0, state.length - 1),
      (
        clusters: top.clusters,
        excludedSeedId: newExcludedSeedId,
        rows: top.rows,
      ),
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

/// The immediate parent context — the one ghost stratum a scene ever renders,
/// dimming a single level rather than every ancestor — with the top level's
/// excluded seed filtered out. Empty when no drill has pushed a level.
final drillGhostTopLevelProvider = Provider<List<MarkerCluster>>((ref) {
  final levels = ref.watch(drillGhostsProvider);
  if (levels.isEmpty) return const [];
  final top = levels.last;
  return [
    for (final c in top.clusters)
      if (c.leader.id != top.excludedSeedId) c,
  ];
}, name: 'drillGhostTopLevel');
