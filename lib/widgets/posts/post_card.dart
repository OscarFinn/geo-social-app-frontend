import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../api/posts_api.dart' as posts_api;
import '../../models/comment.dart';
import '../../models/post.dart';
import '../../providers/auth_provider.dart';
import '../../providers/comments_provider.dart';
import '../../providers/post_stats_provider.dart';
import '../../utils/time_utils.dart';

class PostCard extends ConsumerWidget {
  const PostCard({
    super.key,
    required this.post,
    this.onDeleted,
  });

  final Post post;
  final void Function(String postId)? onDeleted;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final stats = ref.watch(postStatsProvider(post.id));
    final commentsState = ref.watch(commentsProvider(post.id));
    final currentUserId = ref.watch(authProvider)?.userId;
    final score = stats?.score ?? 0;
    final vote = stats?.userVote;
    final commentCount = stats?.commentCount ?? 0;
    final isOwnPost = post.userId == currentUserId;

    return Column(
      children: [
        Expanded(
          child: ListView(
            padding: EdgeInsets.zero,
            children: [
              _Header(username: post.username),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                child: Text(post.body),
              ),
              _Timestamp(createdAt: post.createdAt),
              _VoteRow(
                score: score,
                vote: vote,
                commentCount: commentCount,
                onVote: (direction) =>
                    ref.read(postStatsProvider(post.id).notifier).vote(direction),
                canDelete: isOwnPost,
                onDelete: isOwnPost ? () async {
                  try {
                    await posts_api.deletePost(post.id);
                    if (context.mounted) {
                      ScaffoldMessenger.of(context).showSnackBar(
                        const SnackBar(content: Text('Post deleted')),
                      );
                    }
                    onDeleted?.call(post.id);
                  } catch (_) {
                    if (context.mounted) {
                      ScaffoldMessenger.of(context).showSnackBar(
                        const SnackBar(content: Text('Failed to delete post')),
                      );
                    }
                  }
                } : null,
              ),
              const Divider(),
              ...commentsState.when(
                loading: () => [
                  const Center(child: Padding(
                    padding: EdgeInsets.all(16),
                    child: CircularProgressIndicator(),
                  )),
                ],
                error: (_, _) => [
                  const Padding(
                    padding: EdgeInsets.all(16),
                    child: Text('Could not load comments'),
                  ),
                ],
                data: (comments) => comments.isEmpty
                    ? [
                        const Padding(
                          padding: EdgeInsets.all(16),
                          child: Text('No comments yet'),
                        ),
                      ]
                    : [
                        for (final c in comments)
                          _CommentItem(
                            comment: c,
                            canDelete: isOwnPost || c.userId == currentUserId,
                            onDelete: () => ref
                                .read(commentsProvider(post.id).notifier)
                                .deleteComment(c.id),
                          ),
                      ],
              ),
            ],
          ),
        ),
        const Divider(height: 1),
        Padding(
          padding: EdgeInsets.only(bottom: MediaQuery.of(context).padding.bottom),
          child: _CommentInput(
            onSubmit: (body) =>
                ref.read(commentsProvider(post.id).notifier).addComment(body),
          ),
        ),
      ],
    );
  }
}

class _Header extends StatelessWidget {
  const _Header({required this.username});

  final String username;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.all(16),
      child: Row(
        children: [
          const CircleAvatar(radius: 16, child: Icon(Icons.person, size: 16)),
          const SizedBox(width: 8),
          Text(username, style: const TextStyle(fontWeight: FontWeight.bold)),
        ],
      ),
    );
  }
}

class _Timestamp extends StatefulWidget {
  const _Timestamp({required this.createdAt});

  final DateTime createdAt;

  @override
  State<_Timestamp> createState() => _TimestampState();
}

class _TimestampState extends State<_Timestamp> {
  bool _showAbsolute = false;

  @override
  Widget build(BuildContext context) {
    final label = _showAbsolute
        ? formatAbsolute(widget.createdAt)
        : formatRelative(widget.createdAt);

    return GestureDetector(
      onTap: () => setState(() => _showAbsolute = !_showAbsolute),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
        child: Text(label,
            style: TextStyle(fontSize: 12, color: Colors.grey[600])),
      ),
    );
  }
}

class _VoteRow extends StatelessWidget {
  const _VoteRow({
    required this.score,
    required this.vote,
    required this.commentCount,
    required this.onVote,
    required this.canDelete,
    this.onDelete,
  });

  final int score;
  final String? vote;
  final int commentCount;
  final void Function(String direction) onVote;
  final bool canDelete;
  final VoidCallback? onDelete;

  @override
  Widget build(BuildContext context) {
    final activeColor = Theme.of(context).colorScheme.primary;

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 8),
      child: Row(
        children: [
          IconButton(
            key: const Key('upvote-button'),
            icon: Icon(
              Icons.arrow_upward,
              color: vote == 'up' ? activeColor : null,
            ),
            onPressed: () => onVote('up'),
          ),
          Text('$score'),
          IconButton(
            key: const Key('downvote-button'),
            icon: Icon(
              Icons.arrow_downward,
              color: vote == 'down' ? activeColor : null,
            ),
            onPressed: () => onVote('down'),
          ),
          const Spacer(),
          Icon(Icons.comment_outlined, size: 16, color: Colors.grey[600]),
          const SizedBox(width: 4),
          Text('$commentCount',
              style: TextStyle(fontSize: 12, color: Colors.grey[600])),
          const SizedBox(width: 8),
          if (canDelete)
            IconButton(
              icon: Icon(Icons.delete_outline, color: Colors.grey[600]),
              onPressed: onDelete,
            ),
        ],
      ),
    );
  }
}

class _CommentItem extends StatelessWidget {
  const _CommentItem({
    required this.comment,
    required this.canDelete,
    required this.onDelete,
  });

  final Comment comment;
  final bool canDelete;
  final VoidCallback onDelete;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Text(comment.username,
                  style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 13)),
              const SizedBox(width: 8),
              Text(formatRelative(comment.createdAt),
                  style: TextStyle(fontSize: 12, color: Colors.grey[600])),
              const Spacer(),
              if (canDelete) _buildDeleteButton(),
            ],
          ),
          const SizedBox(height: 2),
          Text(comment.body),
        ],
      ),
    );
  }

  Widget _buildDeleteButton() => IconButton(
        padding: EdgeInsets.zero,
        constraints: const BoxConstraints(),
        iconSize: 16,
        icon: Icon(Icons.delete_outline, color: Colors.grey[600]),
        onPressed: onDelete,
      );
}

class _CommentInput extends StatefulWidget {
  const _CommentInput({required this.onSubmit});

  final Future<void> Function(String body) onSubmit;

  @override
  State<_CommentInput> createState() => _CommentInputState();
}

class _CommentInputState extends State<_CommentInput> {
  final _controller = TextEditingController();
  bool _submitting = false;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    final body = _controller.text.trim();
    if (body.isEmpty || _submitting) return;
    setState(() => _submitting = true);
    _controller.clear();
    await widget.onSubmit(body);
    if (mounted) setState(() => _submitting = false);
  }

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      child: Row(
        children: [
          Expanded(
            child: TextField(
              controller: _controller,
              decoration: const InputDecoration(
                hintText: 'Add a comment…',
                border: InputBorder.none,
              ),
              textInputAction: TextInputAction.send,
              onSubmitted: (_) => _submit(),
            ),
          ),
          _submitting
              ? const Padding(
                  padding: EdgeInsets.all(12),
                  child: SizedBox(
                    width: 20,
                    height: 20,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  ),
                )
              : IconButton(
                  icon: const Icon(Icons.send),
                  onPressed: _submit,
                ),
        ],
      ),
    );
  }
}
