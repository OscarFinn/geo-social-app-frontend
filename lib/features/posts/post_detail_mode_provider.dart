import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:geo_social/core/navigation/panel_stack_provider.dart';
import 'ui/post_card.dart';

/// Identifies one paging session for [postDetailModeProvider] — stable across
/// paging (siblingIds is the same list the whole time) but distinct across
/// genuinely different detail panels. Deliberately not the full
/// [PostDetailEntry.siblingIds] list itself: that can run to tens of
/// thousands of ids for a large cluster, and a family key must be cheap to
/// hash/compare on every rebuild (mirrors [ClusterEntry.hashCode]'s same
/// avoidance).
typedef PagingSession = ({String? firstSiblingId, int siblingCount});

PagingSession pagingSessionFor(PostDetailEntry entry) => (
  firstSiblingId: entry.siblingIds.isEmpty ? null : entry.siblingIds.first,
  siblingCount: entry.siblingIds.length,
);

/// Post detail's mode for one paging session: defaults to
/// [PostDetailMode.content] per fresh session; paging within the same session
/// (same [PagingSession]) keeps whatever the user last chose. Held here rather
/// than in [PostDetailPanel]'s State because [PanelRegion] keys panels by
/// entry identity: a paging step's `replaceTop` changes the postId and
/// remounts a fresh State, which only provider state survives.
class PostDetailModeNotifier extends Notifier<PostDetailMode> {
  @override
  PostDetailMode build() => PostDetailMode.content;

  void set(PostDetailMode mode) => state = mode;
}

final postDetailModeProvider = NotifierProvider.autoDispose
    .family<PostDetailModeNotifier, PostDetailMode, PagingSession>(
      (_) => PostDetailModeNotifier(),
      name: 'postDetailMode',
    );
