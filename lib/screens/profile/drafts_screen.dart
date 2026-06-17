import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:geo_social/core/models/post.dart';
import 'package:geo_social/core/navigation/panel_stack_provider.dart';
import '../../providers/sources/drafts_provider.dart';
import 'package:geo_social/core/utils/time_utils.dart';
import 'package:geo_social/core/navigation/panel_header.dart';
import 'package:geo_social/core/navigation/panel_scaffold.dart';
import '../../widgets/posts/edit_post_sheet.dart';

class DraftsScreen extends ConsumerWidget {
  const DraftsScreen({super.key, this.scrollController});

  final ScrollController? scrollController;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final state = ref.watch(draftsProvider);

    return PanelScaffold(
      scrollController: scrollController,
      header: PanelHeader(
        title: 'Drafts',
        onBack: () => ref.read(panelStackProvider.notifier).pop(),
      ),
      slivers: [
        state.when(
          loading: () => const SliverFillRemaining(
            hasScrollBody: false,
            child: Center(child: CircularProgressIndicator()),
          ),
          error: (_, _) => const SliverFillRemaining(
            hasScrollBody: false,
            child: Center(child: Text('Could not load drafts')),
          ),
          data: (drafts) => drafts.isEmpty
              ? const SliverFillRemaining(
                  hasScrollBody: false,
                  child: Center(child: Text('No drafts')),
                )
              : SliverList.separated(
                  itemCount: drafts.length,
                  separatorBuilder: (_, _) => const Divider(height: 1),
                  itemBuilder: (context, i) => _DraftItem(
                    post: drafts[i],
                    onPublish: () =>
                        ref.read(draftsProvider.notifier).publish(drafts[i].id),
                    onDelete: () =>
                        ref.read(draftsProvider.notifier).delete(drafts[i].id),
                    onEdited: (updated) =>
                        ref.read(draftsProvider.notifier).updateDraft(updated),
                  ),
                ),
        ),
      ],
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
                  final height = MediaQuery.of(context).size.height * 0.75;
                  showModalBottomSheet<void>(
                    context: context,
                    isScrollControlled: true,
                    constraints: BoxConstraints(maxHeight: height),
                    builder: (_) => EditPostSheet(post: post, onEdited: onEdited),
                  );
                },
                child: const Text('Edit'),
              ),
              TextButton(
                onPressed: onDelete,
                child: const Text('Delete'),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
