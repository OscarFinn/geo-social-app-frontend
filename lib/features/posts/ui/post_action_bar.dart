import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../posts_api.dart' as posts_api;
import 'package:geo_social/core/models/post.dart';
import 'package:geo_social/core/auth/auth_provider.dart';
import 'package:geo_social/core/auth/guest_gate_helper.dart';
import 'package:geo_social/core/stats/post_stats_provider.dart';
import 'edit_post_sheet.dart';

/// Casts (or retracts, on a repeat tap of the same direction) a vote via
/// [postStatsProvider], gated behind [requireAuth] — the one vote mechanism
/// shared by [PostActionBar] and the content-detent action bar, so the two
/// surfaces can never diverge on what a vote tap does.
Future<void> castVote(WidgetRef ref, String postId, String direction) async {
  final ok = await requireAuth(ref, reason: 'vote on posts');
  if (ok) ref.read(postStatsProvider(postId).notifier).vote(direction);
}

class PostActionBar extends ConsumerWidget {
  const PostActionBar({
    super.key,
    required this.post,
    this.onDeleted,
    this.onEdited,
  });

  final Post post;
  final void Function(String postId)? onDeleted;
  final void Function(Post post)? onEdited;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final stats = ref.watch(postStatsProvider(post.id));
    final score = stats?.score ?? 0;
    final vote = stats?.userVote;
    final commentCount = stats?.commentCount ?? 0;
    final currentUserId = ref.watch(
      authProvider.select((s) => s.account?.userId),
    );
    final isOwnPost = post.userId == currentUserId;

    return Row(
      children: [
        const Spacer(),
        if (isOwnPost) ...[
          IconButton(
            iconSize: 16,
            padding: EdgeInsets.zero,
            constraints: const BoxConstraints(),
            icon: const Icon(Icons.edit_outlined),
            onPressed: () {
              final height = MediaQuery.of(context).size.height * 0.75;
              showModalBottomSheet<void>(
                context: context,
                isScrollControlled: true,
                constraints: BoxConstraints(maxHeight: height),
                builder: (_) => EditPostSheet(
                  post: post,
                  onEdited: (updated) => onEdited?.call(updated),
                ),
              );
            },
          ),
          const SizedBox(width: 8),
          IconButton(
            iconSize: 16,
            padding: EdgeInsets.zero,
            constraints: const BoxConstraints(),
            icon: const Icon(Icons.delete_outline),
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
          const SizedBox(width: 8),
        ],
        const Icon(Icons.comment_outlined, size: 16),
        const SizedBox(width: 4),
        Text('$commentCount'),
        const SizedBox(width: 8),
        IconButton(
          key: const Key('upvote-button'),
          iconSize: 16,
          padding: EdgeInsets.zero,
          constraints: const BoxConstraints(),
          icon: Icon(
            Icons.arrow_upward,
            color: vote == 'up' ? Colors.orange : null,
          ),
          onPressed: () => castVote(ref, post.id, 'up'),
        ),
        Text('$score'),
        IconButton(
          key: const Key('downvote-button'),
          iconSize: 16,
          padding: EdgeInsets.zero,
          constraints: const BoxConstraints(),
          icon: Icon(
            Icons.arrow_downward,
            color: vote == 'down' ? Colors.orange : null,
          ),
          onPressed: () => castVote(ref, post.id, 'down'),
        ),
      ],
    );
  }
}
