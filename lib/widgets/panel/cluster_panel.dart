import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../providers/scene/panel_stack_provider.dart';
import '../../providers/sources/cluster_posts_provider.dart';
import '../posts/post_panel.dart';

/// Panel content for a drilled-into cluster: loads the member posts on mount and
/// renders them as a list ↔ card stack via [PostPanel].
///
/// Map-centring on the active post (the focus/highlight channel, §12 of
/// docs/panels_and_screens_plan.md) is not wired yet — `onCentreOnPost` /
/// `onReturnToDefault` are no-ops for this first cut.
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
    // Deferred to after the first frame — a provider can't be mutated during a
    // build lifecycle (initState).
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      ref.read(clusterPostsProvider.notifier).load(
            // /posts/by-ids caps at kPostsByIdsLimit — show the top-ranked
            // members (memberIds are sorted seed-first).
            ids: widget.memberIds.take(kPostsByIdsLimit).toList(),
            lat: widget.lat,
            lng: widget.lng,
          );
    });
  }

  void _dismiss() => ref.read(panelStackProvider.notifier).pop();

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(clusterPostsProvider);
    return ColoredBox(
      color: Theme.of(context).colorScheme.surface,
      child: state.when(
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (_, _) => const Center(child: Text('Could not load posts')),
        data: (posts) => posts.isEmpty
            ? const Center(child: Text('No posts here'))
            : PostPanel(
                posts: posts,
                onDismiss: _dismiss,
                onReturnToDefault: () {},
                onCentreOnPost: (_) {},
              ),
      ),
    );
  }
}
