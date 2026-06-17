import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:geo_social/core/models/post.dart';
import '../../providers/scene/focus_channel_provider.dart';
import 'package:geo_social/core/navigation/panel_stack_provider.dart';
import '../../providers/sources/cluster_posts_provider.dart';
import '../posts/post_panel.dart';

/// Panel content for a drilled-into cluster: loads the member posts on mount
/// and renders them as a list ↔ card stack via [PostPanel].
///
/// Camera centring is wired via [focusChannelProvider] (plan §12). Pagination
/// for clusters > [kPostsByIdsLimit] members is supported via a "Load more"
/// footer; the full [memberIds] list is passed to the notifier and paged
/// client-side.
class ClusterPanel extends ConsumerStatefulWidget {
  const ClusterPanel({
    super.key,
    required this.memberIds,
    required this.lat,
    required this.lng,
  });

  final List<String> memberIds;
  final double lat;
  final double lng;

  @override
  ConsumerState<ClusterPanel> createState() => _ClusterPanelState();
}

class _ClusterPanelState extends ConsumerState<ClusterPanel> {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      ref.read(clusterPostsProvider.notifier).load(
            allMemberIds: widget.memberIds,
            lat: widget.lat,
            lng: widget.lng,
          );
    });
  }

  void _dismiss() {
    ref.read(focusChannelProvider.notifier).clear();
    ref.read(panelStackProvider.notifier).pop();
  }

  void _centreOnPost(Post post) =>
      ref.read(focusChannelProvider.notifier).centreOnPost(post);

  void _returnToDefault() =>
      ref.read(focusChannelProvider.notifier).clear();

  void _loadMore() =>
      ref.read(clusterPostsProvider.notifier).loadMore();

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(clusterPostsProvider);
    return ColoredBox(
      color: Theme.of(context).colorScheme.surface,
      child: state.when(
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (_, _) => const Center(child: Text('Could not load posts')),
        data: (s) => s.posts.isEmpty
            ? const Center(child: Text('No posts here'))
            : _buildContent(s),
      ),
    );
  }

  Widget _buildContent(ClusterPostsState s) {
    final showHeader = s.totalCount > kPostsByIdsLimit;
    return Column(
      children: [
        Expanded(
          child: PostPanel(
            posts: s.posts,
            onDismiss: _dismiss,
            onReturnToDefault: _returnToDefault,
            onCentreOnPost: _centreOnPost,
            sectionHeader: showHeader
                ? _CountHeader(loaded: s.posts.length, total: s.totalCount)
                : null,
            onAuthorTap: (userId) =>
                ref.read(panelStackProvider.notifier).push(UserProfileEntry(userId)),
          ),
        ),
        if (s.hasMore) _LoadMoreFooter(loading: s.isLoadingMore, onTap: _loadMore),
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
