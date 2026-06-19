import 'package:flutter/material.dart';

import 'package:geo_social/core/models/post.dart';
import 'package:geo_social/core/utils/time_utils.dart';
import 'post_action_bar.dart';

class PostListItem extends StatelessWidget {
  const PostListItem({
    super.key,
    required this.post,
    required this.onTap,
    this.onDeleted,
    this.onEdited,
    this.onAuthorTap,
  });

  final Post post;
  final VoidCallback onTap;
  final void Function(String postId)? onDeleted;
  final void Function(Post post)? onEdited;
  final void Function(String userId)? onAuthorTap;

  @override
  Widget build(BuildContext context) {
    final authorRow = Row(
      children: [
        const CircleAvatar(radius: 12, child: Icon(Icons.person, size: 12)),
        const SizedBox(width: 8),
        Text(
          post.displayName ?? post.username,
          style: const TextStyle(fontWeight: FontWeight.bold),
        ),
        const SizedBox(width: 8),
        Text(
          post.publishedAt != null && post.publishedAt != post.pinnedAt
              ? '${formatRelative(post.pinnedAt)} · published ${formatRelative(post.publishedAt!)}'
              : formatRelative(post.pinnedAt),
          style: TextStyle(fontSize: 12, color: Colors.grey[600]),
        ),
      ],
    );

    return GestureDetector(
      onTap: onTap,
      behavior: HitTestBehavior.opaque,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (onAuthorTap != null)
              GestureDetector(
                key: const Key('author-tap-area'),
                behavior: HitTestBehavior.opaque,
                onTap: () => onAuthorTap!(post.userId),
                child: authorRow,
              )
            else
              authorRow,
            const SizedBox(height: 6),
            Text(
              post.body,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
            ),
            const SizedBox(height: 4),
            PostActionBar(post: post, onDeleted: onDeleted, onEdited: onEdited),
          ],
        ),
      ),
    );
  }
}
