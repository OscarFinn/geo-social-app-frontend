import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../providers/scene/panel_stack_provider.dart';
import '../../providers/sources/deleted_posts_provider.dart';
import '../../widgets/panel/panel_header.dart';

class RecentlyDeletedScreen extends ConsumerWidget {
  const RecentlyDeletedScreen({super.key, this.scrollController});

  final ScrollController? scrollController;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final state = ref.watch(deletedPostsProvider);

    return Material(
      color: Theme.of(context).colorScheme.surface,
      child: Column(
        children: [
          PanelHeader(
            title: 'Recently Deleted',
            onBack: () => ref.read(panelStackProvider.notifier).pop(),
          ),
          Expanded(
            child: state.when(
              loading: () => const Center(child: CircularProgressIndicator()),
              error: (_, _) =>
                  const Center(child: Text('Could not load deleted posts')),
              data: (posts) => posts.isEmpty
                  ? const Center(child: Text('No recently deleted posts'))
                  : ListView.separated(
                      controller: scrollController,
                      itemCount: posts.length,
                      separatorBuilder: (_, _) => const Divider(height: 1),
                      itemBuilder: (context, i) {
                        final post = posts[i];
                        return ListTile(
                          title: Text(
                            post.preview,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                          ),
                          trailing: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              TextButton(
                                onPressed: () => ref
                                    .read(deletedPostsProvider.notifier)
                                    .restore(post.id),
                                child: const Text('Restore'),
                              ),
                              TextButton(
                                onPressed: () => ref
                                    .read(deletedPostsProvider.notifier)
                                    .permanentDelete(post.id),
                                child: const Text('Delete'),
                              ),
                            ],
                          ),
                        );
                      },
                    ),
            ),
          ),
        ],
      ),
    );
  }
}
