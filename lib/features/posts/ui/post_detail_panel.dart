import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:geo_social/core/location/location_provider.dart';
import 'package:geo_social/core/models/post.dart';
import 'package:geo_social/core/navigation/panel_detent_provider.dart';
import 'package:geo_social/core/navigation/panel_scaffold.dart';
import 'package:geo_social/core/navigation/panel_stack_provider.dart';
import 'package:geo_social/core/navigation/panel_ux_policy.dart';
import '../../map/map_focus_provider.dart';
import '../paged_posts_provider.dart';
import 'card_stack.dart';
import 'detail_dots.dart';

/// Identifies one paging session for [photoFitProvider] — stable across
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

/// Content-detent photo fit for one paging session (docs/ux-guidelines.md
/// §3): defaults to cover per fresh session; paging within the same session
/// (same [PagingSession]) keeps whatever the user last chose. Scoped to
/// [PostDetailPanel] rather than living in its State because [PanelRegion]
/// keys panels by entry identity — a paging step's `replaceTop` changes the
/// postId, which remounts a fresh [PostDetailPanel] State every time, so
/// only provider state (not widget State) can actually survive it.
class PhotoFitNotifier extends Notifier<BoxFit> {
  @override
  BoxFit build() => BoxFit.cover;

  void set(BoxFit fit) => state = fit;
}

final photoFitProvider =
    NotifierProvider.autoDispose.family<PhotoFitNotifier, BoxFit, PagingSession>(
  (_) => PhotoFitNotifier(),
  name: 'photoFit',
);

/// Panel content for a single post opened from a cluster list — the shared
/// target of [PostDetailEntry]. Resolves its sibling posts from
/// [pagedPostsProvider] (the same state the cluster list panel loaded) and
/// hosts a [CardStack] positioned at the entry's post; paging replaces the
/// stack's top entry rather than pushing, so a different post is a fresh
/// panel (see docs/ux-guidelines.md §9).
class PostDetailPanel extends ConsumerStatefulWidget {
  const PostDetailPanel({
    super.key,
    required this.entry,
    this.scrollController,
  });

  final PostDetailEntry entry;

  /// The enclosing sheet's controller, forwarded into [CardStack] for the
  /// scroll-edge handoff.
  final ScrollController? scrollController;

  @override
  ConsumerState<PostDetailPanel> createState() => _PostDetailPanelState();
}

class _PostDetailPanelState extends ConsumerState<PostDetailPanel> {
  final _controller = CardStackController();

  @override
  void initState() {
    super.initState();
    // The lone-post flows push detail straight on top of the cluster entry,
    // so the cluster panel never mounts and nobody else loads the posts.
    // Awaiting the future (rather than reading state) lets the provider's
    // initial async build resolve first — at post-frame time it is still
    // AsyncLoading and a plain read could not tell that apart from a real
    // load in flight.
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      if (!mounted) return;
      final PagedPostsState loaded;
      try {
        loaded = await ref.read(pagedPostsProvider.future);
      } catch (_) {
        return; // Body already renders the error state.
      }
      if (!mounted) return;
      if (loaded.posts.any((p) => p.id == widget.entry.postId)) return;
      final pos = ref.read(locationProvider).value;
      if (pos == null) return;
      ref.read(pagedPostsProvider.notifier).load(
            allMemberIds: widget.entry.siblingIds,
            lat: pos.latitude,
            lng: pos.longitude,
          );
    });
  }

  void _onCardChanged(List<Post> siblings, int index) {
    final next = siblings[index];
    ref
        .read(panelStackProvider.notifier)
        .replaceTop(
          PostDetailEntry(
            postId: next.id,
            siblingIds: widget.entry.siblingIds,
            lat: next.lat,
            lng: next.lng,
            hasPhoto: next.image != null,
          ),
        );
    ref.read(mapFocusProvider.notifier).centreOnPosition(next.lat, next.lng);
  }

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(pagedPostsProvider);
    final depth = ref.watch(panelStackProvider.select((s) => s.length));
    final policy = ref.watch(panelUxPolicyProvider);
    final showsBack = policy.showsBack(depth);
    final detent = ref.watch(panelDetentProvider);

    return ColoredBox(
      color: Theme.of(context).colorScheme.surface,
      child: state.when(
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (_, _) => const Center(child: Text('Could not load posts')),
        data: (s) => _buildContent(
          s,
          showsBack: showsBack,
          detent: detent,
        ),
      ),
    );
  }

  Widget _buildContent(
    PagedPostsState s, {
    required bool showsBack,
    required PanelDetent detent,
  }) {
    final byId = {for (final p in s.posts) p.id: p};
    final siblings = widget.entry.siblingIds
        .map((id) => byId[id])
        .whereType<Post>()
        .toList();
    final index = siblings.indexWhere((p) => p.id == widget.entry.postId);
    // The paged-posts fetch triggered by the enclosing cluster list hasn't
    // resolved this post yet — a transient state, not an error.
    if (index == -1) {
      return const Center(child: CircularProgressIndicator());
    }

    final fitSession = pagingSessionFor(widget.entry);
    final photoFit = ref.watch(photoFitProvider(fitSession));

    return Stack(
      children: [
        // No top padding on the card (docs/ux-guidelines.md §6): the photo
        // bleeding under the floating chrome is the intended look.
        Positioned.fill(
          child: CardStack(
            posts: siblings,
            controller: _controller,
            initialIndex: index,
            onCardChanged: (i) => _onCardChanged(siblings, i),
            scrollController: widget.scrollController,
            physics: const AlwaysScrollableScrollPhysics(),
            photoFit: photoFit,
            onPhotoFitChanged: (fit) =>
                ref.read(photoFitProvider(fitSession).notifier).set(fit),
          ),
        ),
        if (showsBack)
          Positioned(
            top: 8,
            left: 8,
            child: PanelChromeButton(
              key: const Key('panel-chrome-back'),
              icon: Icons.arrow_back,
              onPressed: () => ref.read(panelStackProvider.notifier).pop(),
            ),
          ),
        Positioned(
          top: 8,
          right: 8,
          child: PanelChromeButton(
            key: const Key('panel-chrome-close'),
            icon: Icons.close,
            onPressed: () => ref.read(panelStackProvider.notifier).collapse(),
          ),
        ),
        if (siblings.length > 1)
          Positioned(
            // Clears the comment input row pinned to the card's bottom edge;
            // tuned by eye with the rest of the chrome. Content has no input
            // to clear, so the dots can sit closer to the edge there — both
            // also clear the bottom safe area.
            bottom: (detent == PanelDetent.content ? 12.0 : 72.0) +
                MediaQuery.of(context).padding.bottom,
            left: 0,
            right: 0,
            // Dots may sit behind the content-detent action bar when it's
            // revealed (docs/ux-guidelines.md §6) — both float over the card,
            // never intercepting its gestures (paging fling, comment input).
            child: Center(
              child: DetailDots(
                key: const Key('detail-dots'),
                total: siblings.length,
                activeIndex: index,
                showLoadingDot: index == siblings.length - 1 && s.hasMore,
              ),
            ),
          ),
      ],
    );
  }
}
