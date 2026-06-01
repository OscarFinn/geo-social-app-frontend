import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../api/posts_api.dart' as posts_api;
import '../../models/post.dart';
import '../../providers/auth_provider.dart';
import '../../providers/post_stats_provider.dart';
import '../../utils/time_utils.dart';

class PostListItem extends ConsumerWidget {
  const PostListItem({
    super.key,
    required this.post,
    required this.onTap,
    this.onDeleted,
  });

  final Post post;
  final VoidCallback onTap;
  final void Function(String postId)? onDeleted;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final stats = ref.watch(postStatsProvider(post.id));
    final score = stats?.score ?? 0;
    final vote = stats?.userVote;
    final commentCount = stats?.commentCount ?? 0;
    final currentUserId = ref.watch(authProvider)?.userId;
    final isOwnPost = post.userId == currentUserId;
    final activeColor = Theme.of(context).colorScheme.primary;
    final mutedStyle = TextStyle(fontSize: 12, color: Colors.grey[600]);

    return GestureDetector(
      onTap: onTap,
      behavior: HitTestBehavior.opaque,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              post.body,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
            ),
            const SizedBox(height: 6),
            Row(
              children: [
                Text(formatRelative(post.createdAt), style: mutedStyle),
                const Spacer(),
                IconButton(
                  padding: EdgeInsets.zero,
                  constraints: const BoxConstraints(),
                  iconSize: 16,
                  icon: Icon(Icons.arrow_upward,
                      color: vote == 'up' ? activeColor : Colors.grey[600]),
                  onPressed: () =>
                      ref.read(postStatsProvider(post.id).notifier).vote('up'),
                ),
                const SizedBox(width: 4),
                Text('$score', style: mutedStyle),
                const SizedBox(width: 4),
                IconButton(
                  padding: EdgeInsets.zero,
                  constraints: const BoxConstraints(),
                  iconSize: 16,
                  icon: Icon(Icons.arrow_downward,
                      color: vote == 'down' ? activeColor : Colors.grey[600]),
                  onPressed: () =>
                      ref.read(postStatsProvider(post.id).notifier).vote('down'),
                ),
                const SizedBox(width: 12),
                Icon(Icons.comment_outlined, size: 14, color: Colors.grey[600]),
                const SizedBox(width: 4),
                Text('$commentCount', style: mutedStyle),
                if (isOwnPost) ...[
                  const SizedBox(width: 8),
                  IconButton(
                    padding: EdgeInsets.zero,
                    constraints: const BoxConstraints(),
                    iconSize: 16,
                    icon: Icon(Icons.delete_outline, color: Colors.grey[600]),
                    onPressed: () async {
                      try {
                        await posts_api.deletePost(post.id);
                        onDeleted?.call(post.id);
                      } catch (_) {
                        if (context.mounted) {
                          ScaffoldMessenger.of(context).showSnackBar(
                            const SnackBar(content: Text('Failed to delete post')),
                          );
                        }
                      }
                    },
                  ),
                ],
              ],
            ),
          ],
        ),
      ),
    );
  }
}
