import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../map_focus_provider.dart';
import 'package:geo_social/core/navigation/panel_scaffold.dart';
import 'package:geo_social/core/navigation/panel_stack_provider.dart';
import 'package:geo_social/core/navigation/panel_ux_policy.dart';
import '../../posts/paged_posts_provider.dart';
import '../../posts/ui/post_panel.dart';

/// Leading space [PostPanel]'s list needs to clear the floating chrome row
/// (back/close circles, each 40px plus an 8px inset) laid over its content.
const _kChromeClearance = 56.0;

/// Panel content for a drilled-into cluster: loads the member posts on mount
/// and renders them as a [PostPanel] list. Tapping an item pushes a
/// [PostDetailEntry] — post detail is a separate stack entry, not internal
/// list/card state (docs/ux-guidelines.md §9).
///
/// Camera centring is wired via [mapFocusProvider] (plan §12). Pagination
/// for clusters > [kPostsByIdsLimit] members is supported via a "Load more"
/// footer; the full [memberIds] list is passed to the notifier and paged
/// client-side.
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
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      ref.read(pagedPostsProvider.notifier).load(
            allMemberIds: widget.memberIds,
            lat: widget.lat,
            lng: widget.lng,
          );
    });
  }

  // X always collapses the whole stack (docs/ux-guidelines.md §5) — a cluster
  // drill can sit under other entries (e.g. tapping a cluster while browsing
  // Friends), and closing it must return to browse, not reveal what's under.
  void _dismiss() {
    ref.read(mapFocusProvider.notifier).clear();
    ref.read(panelStackProvider.notifier).collapse();
  }

  void _loadMore() =>
      ref.read(pagedPostsProvider.notifier).loadMore();

  void _openPost(PagedPostsState s, int index) {
    final post = s.posts[index];
    ref.read(panelStackProvider.notifier).push(
          PostDetailEntry(
            postId: post.id,
            siblingIds: [for (final p in s.posts) p.id],
            lat: post.lat,
            lng: post.lng,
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

  Widget _buildContent(PagedPostsState s, {required bool showsBack}) {
    final showHeader = s.totalCount > kPostsByIdsLimit;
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
                sectionHeader: showHeader
                    ? _CountHeader(loaded: s.posts.length, total: s.totalCount)
                    : null,
                onAuthorTap: (userId) => ref
                    .read(panelStackProvider.notifier)
                    .push(UserProfileEntry(userId)),
              ),
            ),
            if (s.hasMore)
              _LoadMoreFooter(loading: s.isLoadingMore, onTap: _loadMore),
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
      ],
    );
  }
}

class _CountHeader extends StatelessWidget {
  const _CountHeader({required this.loaded, required this.total});
  final int loaded;
  final int total;

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
        child: Text(
          'Top $loaded of $total',
          style: Theme.of(context).textTheme.bodySmall,
        ),
      );
}

class _LoadMoreFooter extends StatelessWidget {
  const _LoadMoreFooter({required this.loading, required this.onTap});
  final bool loading;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.only(bottom: 12),
        child: loading
            ? const SizedBox(
                height: 36,
                child: Center(
                    child: SizedBox.square(
                        dimension: 20,
                        child: CircularProgressIndicator(strokeWidth: 2))),
              )
            : TextButton(
                onPressed: onTap,
                child: const Text('Load more'),
              ),
      );
}
