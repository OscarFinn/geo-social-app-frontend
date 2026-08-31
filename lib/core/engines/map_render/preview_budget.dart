import 'dart:math' as math;
import 'dart:ui' show Rect;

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

/// Tilt below which the spacing filter never runs — no perspective
/// compression to pile cards up yet. Tunable.
const double kSpacingMinTiltDegrees = 50.0;

/// Top fraction of the viewport spacing-tested as far field — screen
/// position is the zoom-independent measure of "far" on a tilted plane.
/// Tunable.
const double kSpacingFarFieldFraction = 0.3;

/// Overlap fraction (of the smaller rect) past which a spacing-tested
/// candidate is rejected. Tunable.
const double kSpacingMaxOverlapFraction = 0.20;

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
/// Within a tier, ranks by member count then [MarkerCluster.leader] score,
/// both descending, with seed id ascending as a final deterministic
/// tiebreak. A seed in [incumbents] — selected by the previous call — gets a
/// [stickinessMargin]-count boost before ranking, so it keeps its preview
/// against a challenger that has only marginally overtaken it: the boundary
/// would otherwise flicker every recluster a count nudges past a neighbour,
/// and each flicker is a discarded bitmap and a fresh thumbnail fetch. A tie
/// after the boost still favours the incumbent. The tier still outranks all
/// of this: an incumbent whose tier has worsened is dropped for a
/// better-tiered newcomer regardless of the stickiness boost.
///
/// [geometry] feeds the far-field spacing filter, which admits or rejects
/// but never re-ranks. A rejection shrinks the selection rather than
/// admitting ranks past the budget cutoff — those are dominated by
/// offscreen candidates, and refilling from them spends fetch and
/// composition on cards nobody can see. Spacing also overrides stickiness:
/// it is a hard constraint, not a ranking input.
List<MarkerCluster> selectPreviewSeeds({
  required List<MarkerCluster> clusters,
  required Set<String> incumbents,
  Map<String, WindowTier> tiers = const {},
  Map<String, Rect> geometry = const {},
  double? tiltDegrees,
  double? viewportHeight,
  int budget = kDefaultPreviewBudget,
  int stickinessMargin = kDefaultStickinessMargin,
}) {
  final ranked = [...clusters]
    ..sort((a, b) => _compare(a, b, incumbents, tiers, stickinessMargin));

  final spacingActive =
      tiltDegrees != null &&
      viewportHeight != null &&
      tiltDegrees >= kSpacingMinTiltDegrees;
  final farFieldBottom = spacingActive
      ? viewportHeight * kSpacingFarFieldFraction
      : 0.0;

  final accepted = <MarkerCluster>[];
  final acceptedRects = <Rect>[];
  for (final candidate in ranked.take(budget)) {
    final rect = geometry[candidate.leader.id];
    final tested =
        spacingActive && rect != null && rect.bottom <= farFieldBottom;
    final blocked =
        tested &&
        acceptedRects.any(
          (r) => _overlapFraction(rect, r) > kSpacingMaxOverlapFraction,
        );
    if (blocked) continue;
    accepted.add(candidate);
    if (rect != null) acceptedRects.add(rect);
  }
  return accepted;
}

/// [intersection] over the smaller of the two rects' own area — asymmetric
/// on purpose, so a small card fully swallowed by a big one still reads as
/// "too much" even though it barely dents the big one's own area.
double _overlapFraction(Rect a, Rect b) {
  final intersection = a.intersect(b);
  if (intersection.isEmpty) return 0.0;
  final smallerArea = math.min(a.width * a.height, b.width * b.height);
  if (smallerArea <= 0) return 0.0;
  return (intersection.width * intersection.height) / smallerArea;
}

int _compare(
  MarkerCluster a,
  MarkerCluster b,
  Set<String> incumbents,
  Map<String, WindowTier> tiers,
  int stickinessMargin,
) {
  final aTier = tiers[a.leader.id] ?? WindowTier.inside;
  final bTier = tiers[b.leader.id] ?? WindowTier.inside;
  if (aTier != bTier) return aTier.index.compareTo(bTier.index);
  final aIncumbent = incumbents.contains(a.leader.id);
  final bIncumbent = incumbents.contains(b.leader.id);
  final effectiveA = a.count + (aIncumbent ? stickinessMargin : 0);
  final effectiveB = b.count + (bIncumbent ? stickinessMargin : 0);
  if (effectiveA != effectiveB) return effectiveB.compareTo(effectiveA);
  if (aIncumbent != bIncumbent) return aIncumbent ? -1 : 1;
  if (a.count != b.count) return b.count.compareTo(a.count);
  if (a.leader.score != b.leader.score)
    return b.leader.score.compareTo(a.leader.score);
  return a.leader.id.compareTo(b.leader.id);
}
