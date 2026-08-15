import 'package:geo_social/core/engines/clustering/marker_cluster.dart';
import 'package:geo_social/core/engines/map_render/priority_window.dart';

/// Default cap on how many clusters hold a preview at once —
/// [selectPreviewSeeds]'s `budget`. Headroom over the largest on-screen
/// cluster count, not a visual selector: every visible cluster should hold a
/// preview, with field density governed by cluster-bin coarsening. Each
/// admitted seed costs a composed bitmap, so keep this near the real
/// on-screen ceiling rather than generous. Tunable.
const int kDefaultPreviewBudget = 48;

/// Default stickiness margin — [selectPreviewSeeds]'s `stickinessMargin`.
/// Tunable.
const int kDefaultStickinessMargin = 1;

/// Chooses which of the viewport-culled [clusters] get a rendered preview,
/// highest-ranked first and capped at [budget].
///
/// [tiers] ranks a seed by [PriorityWindow.classify]'s ordinal — inside
/// above partial above outside — before count, incumbency or score decide
/// anything: the candidate list is culled to a *padded* viewport, so without
/// this tier a large just-off-screen cluster could displace a small visible
/// one whenever candidates outnumber [budget]. A seed absent from [tiers]
/// defaults to [WindowTier.inside] — a caller with no tier to offer yet (no
/// live pose reaching the call site) can pass nothing and every candidate
/// ranks as it would have with no tier distinction at all.
///
/// Within a tier, ranks by member count then [MarkerCluster.seed] score,
/// both descending, with seed id ascending as a final deterministic
/// tiebreak. A seed in [incumbents] — selected by the previous call — gets a
/// [stickinessMargin]-count boost before ranking, so it keeps its preview
/// against a challenger that has only marginally overtaken it: the boundary
/// would otherwise flicker every recluster a count nudges past a neighbour,
/// and each flicker is a discarded bitmap and a fresh thumbnail fetch. A tie
/// after the boost still favours the incumbent. The tier still outranks all
/// of this: an incumbent whose tier has worsened is dropped for a
/// better-tiered newcomer regardless of the stickiness boost.
List<MarkerCluster> selectPreviewSeeds({
  required List<MarkerCluster> clusters,
  required Set<String> incumbents,
  Map<String, WindowTier> tiers = const {},
  int budget = kDefaultPreviewBudget,
  int stickinessMargin = kDefaultStickinessMargin,
}) {
  final ranked = [...clusters]
    ..sort((a, b) => _compare(a, b, incumbents, tiers, stickinessMargin));
  return ranked.take(budget).toList();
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
