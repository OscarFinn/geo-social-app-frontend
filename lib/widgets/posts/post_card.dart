import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../models/comment.dart';
import '../../models/post.dart';
import '../../providers/auth_provider.dart';
import '../../providers/comments_provider.dart';
import '../../utils/time_utils.dart';
import 'post_action_bar.dart';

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
    final commentsState = ref.watch(commentsProvider(post.id));
    final currentUserId = ref.watch(authProvider)?.userId;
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
              PostActionBar(post: post, onDeleted: onDeleted),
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
