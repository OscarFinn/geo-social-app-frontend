import 'package:geo_social/core/engines/clustering/marker_cluster.dart';
import 'package:geo_social/core/engines/map_render/priority_window.dart';

/// Default preview image-slot pool size — [selectPreviewSlots]'s `budget`.
/// Headroom over the largest on-screen cluster count, not a visual selector:
/// every visible cluster should hold a preview, with field density governed
/// by cluster-bin coarsening. Each slot pins one registered style image for
/// the session, so keep this near the real on-screen ceiling rather than
/// generous. Tunable.
const int kDefaultPreviewBudget = 48;

/// Default stickiness margin — [selectPreviewSlots]'s `stickinessMargin`.
/// Tunable.
const int kDefaultStickinessMargin = 1;

/// The outcome of one [selectPreviewSlots] call: which clusters get a
/// preview, highest-ranked first, and the seed id → slot index map driving
/// each one's `addImage` registration.
typedef PreviewSlotAssignment = ({
  List<MarkerCluster> selected,
  Map<String, int> slots,
});

/// Chooses which of the viewport-culled [clusters] get a rendered preview,
/// and which fixed image slot (`0` until [budget], exclusive) each one's
/// seed occupies.
///
/// [tiers] ranks a seed by [PriorityWindow.classify]'s ordinal — inside
/// above partial above outside — before count, incumbency or score decide
/// anything: the candidate list is culled to a *padded* viewport, so without
/// this tier a large just-off-screen cluster could take a slot from a small
/// visible one whenever candidates outnumber [budget]. A seed absent from
/// [tiers] defaults to [WindowTier.inside] — a caller with no tier to offer
/// yet (no live pose reaching the call site) can pass nothing and every
/// candidate ranks as it would have with no tier distinction at all.
///
/// Within a tier, ranks by member count then [MarkerCluster.seed] score,
/// both descending, with seed id ascending as a final deterministic
/// tiebreak, capped at [budget]. A seed already holding a slot (a key of
/// [previousSlots]) gets a [stickinessMargin]-count boost before ranking, so
/// it keeps its preview against a challenger that has only marginally
/// overtaken it — the boundary would otherwise flicker every recluster a
/// count nudges past a neighbour, and each flicker is a discarded bitmap
/// and a fresh thumbnail fetch. A tie after the boost still favours the
/// incumbent. The tier still outranks all of this: an incumbent whose tier
/// has worsened loses its slot to a better-tiered newcomer regardless of the
/// stickiness boost.
///
/// Slot assignment keeps every surviving seed's prior slot number, frees the
/// slots of seeds no longer selected, and hands those freed slots to
/// newly-selected seeds in rank order — a slot number identifies a physical
/// `addImage` name, never a seed, across a reselection. Assumes
/// [previousSlots] holds at most [budget] entries with distinct values in
/// `[0, budget)`, which a caller only ever feeding back a prior result's
/// [PreviewSlotAssignment.slots] maintains.
PreviewSlotAssignment selectPreviewSlots({
  required List<MarkerCluster> clusters,
  required Map<String, int> previousSlots,
  Map<String, WindowTier> tiers = const {},
  int budget = kDefaultPreviewBudget,
  int stickinessMargin = kDefaultStickinessMargin,
}) {
  final incumbents = previousSlots.keys.toSet();
  final ranked = [...clusters]
    ..sort((a, b) => _compare(a, b, incumbents, tiers, stickinessMargin));
  final selected = ranked.take(budget).toList();

  final survivingIds = {for (final c in selected) c.seed.id};
  final keptSlots = {
    for (final entry in previousSlots.entries)
      if (survivingIds.contains(entry.key)) entry.key: entry.value,
  };
  final keptSlotValues = keptSlots.values.toSet();
  final freeSlots = [
    for (var i = 0; i < budget; i++)
      if (!keptSlotValues.contains(i)) i,
  ];

  final slots = {...keptSlots};
  var freeIndex = 0;
  for (final c in selected) {
    if (slots.containsKey(c.seed.id)) continue;
    slots[c.seed.id] = freeSlots[freeIndex];
    freeIndex++;
  }

  return (selected: selected, slots: slots);
}

int _compare(
  MarkerCluster a,
  MarkerCluster b,
  Set<String> incumbents,
  Map<String, WindowTier> tiers,
  int stickinessMargin,
) {
  final aTier = tiers[a.seed.id] ?? WindowTier.inside;
  final bTier = tiers[b.seed.id] ?? WindowTier.inside;
  if (aTier != bTier) return aTier.index.compareTo(bTier.index);
  final aIncumbent = incumbents.contains(a.seed.id);
  final bIncumbent = incumbents.contains(b.seed.id);
  final effectiveA = a.count + (aIncumbent ? stickinessMargin : 0);
  final effectiveB = b.count + (bIncumbent ? stickinessMargin : 0);
  if (effectiveA != effectiveB) return effectiveB.compareTo(effectiveA);
  if (aIncumbent != bIncumbent) return aIncumbent ? -1 : 1;
  if (a.count != b.count) return b.count.compareTo(a.count);
  if (a.seed.score != b.seed.score) return b.seed.score.compareTo(a.seed.score);
  return a.seed.id.compareTo(b.seed.id);
}
