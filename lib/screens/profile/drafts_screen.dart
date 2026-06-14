import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../api/posts_api.dart' as posts_api;
import '../../models/post.dart';
import '../../providers/scene/panel_stack_provider.dart';
import '../../providers/sources/drafts_provider.dart';
import '../../utils/time_utils.dart';
import '../../widgets/panel/panel_header.dart';
import '../../widgets/posts/edit_post_sheet.dart';

class DraftsScreen extends ConsumerWidget {
  const DraftsScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final state = ref.watch(draftsProvider);

    return Material(
      color: Theme.of(context).colorScheme.surface,
      child: Column(
        children: [
          PanelHeader(
            title: 'Drafts',
            onBack: () => ref.read(panelStackProvider.notifier).pop(),
          ),
          Expanded(
            child: state.when(
              loading: () => const Center(child: CircularProgressIndicator()),
              error: (_, _) =>
                  const Center(child: Text('Could not load drafts')),
              data: (drafts) => drafts.isEmpty
                  ? const Center(child: Text('No drafts'))
                  : ListView.separated(
                      itemCount: drafts.length,
                      separatorBuilder: (_, _) => const Divider(height: 1),
                      itemBuilder: (context, index) => _DraftItem(
                        post: drafts[index],
                        onPublish: () => ref
                            .read(draftsProvider.notifier)
                            .publish(drafts[index].id),
                        onDelete: () => ref
                            .read(draftsProvider.notifier)
                            .removeDraft(drafts[index].id),
                        onEdited: (updated) => ref
                            .read(draftsProvider.notifier)
                            .updateDraft(updated),
                      ),
                    ),
            ),
          ),
        ],
      ),
    );
  }
}

class _DraftItem extends StatelessWidget {
  const _DraftItem({
    required this.post,
    required this.onPublish,
    required this.onDelete,
    required this.onEdited,
  });

  final Post post;
  final VoidCallback onPublish;
  final VoidCallback onDelete;
  final void Function(Post updated) onEdited;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            formatRelative(post.pinnedAt),
            style: TextStyle(fontSize: 12, color: Colors.grey[600]),
          ),
          const SizedBox(height: 4),
          Text(
            post.body,
            maxLines: 3,
            overflow: TextOverflow.ellipsis,
          ),
          const SizedBox(height: 8),
          Row(
            children: [
              TextButton(
                onPressed: onPublish,
                child: const Text('Publish'),
              ),
              TextButton(
                onPressed: () {
                  final height =
                      MediaQuery.of(context).size.height * 0.75;
                  showModalBottomSheet<void>(
                    context: context,
                    isScrollControlled: true,
                    constraints: BoxConstraints(maxHeight: height),
                    builder: (_) => EditPostSheet(
                      post: post,
                      onEdited: onEdited,
                    ),
                  );
                },
                child: const Text('Edit'),
              ),
              TextButton(
                onPressed: () async {
                  try {
                    await posts_api.deletePost(post.id);
                    onDelete();
                  } catch (_) {
                    if (context.mounted) {
                      ScaffoldMessenger.of(context).showSnackBar(
                        const SnackBar(
                            content: Text('Failed to delete draft')),
                      );
                    }
                  }
                },
                child: const Text('Delete'),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
