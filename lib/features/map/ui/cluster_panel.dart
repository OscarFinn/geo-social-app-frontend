import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../map_focus_provider.dart';
import 'package:geo_social/core/navigation/panel_scaffold.dart';
import 'package:geo_social/core/navigation/panel_stack_provider.dart';
import 'package:geo_social/core/navigation/panel_ux_policy.dart';
import '../../posts/focal_post_provider.dart';
import '../../posts/paged_posts_provider.dart';
import '../../posts/ui/post_panel.dart';

/// Leading space [PostPanel]'s list needs to clear the floating chrome row
/// (back/close circles, each 40px plus an 8px inset) laid over its content.
const _kChromeClearance = 56.0;

/// Panel content for a drilled-into cluster: loads the member posts on mount
/// and renders them as a [PostPanel] list. Tapping an item pushes a
/// [PostDetailEntry] — post detail is a separate stack entry, not internal
/// list/card state.
///
/// Camera centring is wired via [mapFocusProvider]. Pagination for clusters >
/// [kPostsByIdsLimit] members is supported via the list's own trailing
/// "Load more" row (see [PostPanel.hasMore]); the full [memberIds] list is
/// passed to the notifier and paged client-side. A ∨ stepper floats over the
/// list advancing [focalPostProvider] post-by-post — see [_buildContent].
class ClusterPanel extends ConsumerStatefulWidget {
  const ClusterPanel({
    super.key,
    required this.memberIds,
    required this.lat,
    required this.lng,
    this.scrollController,
  });

  final List<String> memberIds;
  final double lat;
  final double lng;

  /// The enclosing sheet's controller, forwarded into [PostPanel] so the list
  /// participates in the scroll-edge handoff.
  final ScrollController? scrollController;

  @override
  ConsumerState<ClusterPanel> createState() => _ClusterPanelState();
}

class _ClusterPanelState extends ConsumerState<ClusterPanel> {
  /// Snapshot of "where the user last was" at mount, not watched — a fresh
  /// [ClusterPanel] State is created every time this becomes the top panel
  /// entry again (see [PanelRegion]), and this is only meaningful as a
  /// one-time restore target, not something that should re-fire the jump if
  /// [mapFocusProvider] changes later while this panel happens to stay
  /// mounted.
  late final String? _initialScrollPostId;

  @override
  void initState() {
    super.initState();
    _initialScrollPostId = ref.read(mapFocusProvider).primaryId;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      ref
          .read(pagedPostsProvider.notifier)
          .load(
            allMemberIds: widget.memberIds,
            lat: widget.lat,
            lng: widget.lng,
          );
    });
  }

  // X always collapses the whole stack — a cluster drill can sit under other
  // entries (e.g. tapping a cluster while browsing Friends), and closing it
  // must return to browse, not reveal what's under.
  void _dismiss() {
    ref.read(mapFocusProvider.notifier).clear();
    ref.read(panelStackProvider.notifier).collapse();
  }

  void _loadMore() => ref.read(pagedPostsProvider.notifier).loadMore();

  void _openPost(PagedPostsState s, int index) {
    final post = s.posts[index];
    ref
        .read(panelStackProvider.notifier)
        .push(
          PostDetailEntry(
            postId: post.id,
            siblingIds: [for (final p in s.posts) p.id],
            lat: post.lat,
            lng: post.lng,
            hasPhoto: post.image != null,
          ),
        );
  }

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(pagedPostsProvider);
    final depth = ref.watch(panelStackProvider.select((s) => s.length));
    final showsBack = ref.watch(panelUxPolicyProvider).showsBack(depth);
    return ColoredBox(
      color: Theme.of(context).colorScheme.surface,
      child: state.when(
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (_, _) => const Center(child: Text('Could not load posts')),
        data: (s) => s.posts.isEmpty
            ? const Center(child: Text('No posts here'))
            : _buildContent(s, showsBack: showsBack),
      ),
    );
  }

  void _requestStep(String postId) =>
      ref.read(postStepRequestProvider.notifier).request(postId);

  Widget _buildContent(PagedPostsState s, {required bool showsBack}) {
    // The post after the current focal — null (and the stepper disabled)
    // whenever focal is unset (not yet measured) or is already the last
    // loaded post, including the "landed on the load-more row" end state:
    // stepping resumes on its own once loadMore grows s.posts past it.
    final focalId = ref.watch(focalPostProvider);
    final focalIndex = focalId == null
        ? -1
        : s.posts.indexWhere((post) => post.id == focalId);
    final nextIndex = focalIndex + 1;
    final canStep = focalIndex != -1 && nextIndex < s.posts.length;

    return Stack(
      children: [
        Column(
          children: [
            Expanded(
              child: PostPanel(
                posts: s.posts,
                topPadding: _kChromeClearance,
                onTap: (index) => _openPost(s, index),
                scrollController: widget.scrollController,
                initialScrollPostId: _initialScrollPostId,
                onAuthorTap: (userId) => ref
                    .read(panelStackProvider.notifier)
                    .push(UserProfileEntry(userId)),
                hasMore: s.hasMore,
                isLoadingMore: s.isLoadingMore,
                onLoadMore: _loadMore,
              ),
            ),
          ],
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
            onPressed: _dismiss,
          ),
        ),
        // Hidden rather than disabled when there's nothing to ever step
        // through — a lone post (or an empty list, though that state never
        // reaches _buildContent).
        if (s.posts.length > 1)
          Positioned(
            right: 8,
            bottom: 8 + MediaQuery.of(context).padding.bottom,
            child: PanelChromeButton(
              key: const Key('post-stepper'),
              icon: Icons.expand_more,
              enabled: canStep,
              onPressed: canStep
                  ? () => _requestStep(s.posts[nextIndex].id)
                  : () {},
            ),
          ),
      ],
    );
  }
}
