import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:geo_social/core/models/comment.dart';
import 'package:geo_social/core/models/post.dart';
import 'package:geo_social/core/models/visibility.dart' as post_visibility;
import 'package:geo_social/core/auth/auth_provider.dart';
import 'package:geo_social/core/auth/guest_gate_helper.dart';
import 'package:geo_social/core/media/media_paths.dart';
import 'package:geo_social/core/media/post_image_resolver.dart';
import '../comments_provider.dart';
import 'package:geo_social/core/utils/time_utils.dart';
import 'post_action_bar.dart';

class PostCard extends ConsumerWidget {
  const PostCard({
    super.key,
    required this.post,
    this.onDeleted,
    this.onEdited,
    this.onAuthorTap,
    this.scrollController,
    this.physics,
  });

  final Post post;
  final void Function(String postId)? onDeleted;
  final void Function(Post post)? onEdited;
  final void Function(String userId)? onAuthorTap;

  /// Sheet controller for the scroll-edge handoff: the card body scrolls with
  /// it so a drag at the top edge moves the enclosing sheet. Null when the
  /// card is not hosted in a draggable sheet.
  final ScrollController? scrollController;
  final ScrollPhysics? physics;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final commentsState = ref.watch(commentsProvider(post.id));
    final currentUserId = ref.watch(authProvider)?.userId;
    final isOwnPost = post.userId == currentUserId;

    return Column(
      children: [
        Expanded(
          child: ListView(
            controller: scrollController,
            physics: physics,
            padding: EdgeInsets.zero,
            children: [
              if (post.image case final image?)
                // Flush against the top: the floating back/close chrome
                // overlays the photo by design (§6).
                Image(
                  image: ref.watch(postImageResolverProvider)(
                      image, MediaVariant.postFull),
                  fit: BoxFit.contain,
                  width: double.infinity,
                  errorBuilder: (context, error, stackTrace) {
                    // Loud in the console, invisible in the UI: a silently
                    // hidden photo is indistinguishable from "no photo",
                    // which makes media failures undiagnosable.
                    debugPrint('[media] post ${post.id} image failed: $error');
                    return const SizedBox.shrink();
                  },
                )
              else
                // Text posts have no photo for the floating chrome to overlay,
                // so reserve clearance instead of letting it sit on the avatar.
                const SizedBox(height: 56),
              _Header(
                displayName: post.displayName ?? post.username,
                visibility: post.visibility,
                isOwnPost: isOwnPost,
                onAuthorTap: onAuthorTap != null ? () => onAuthorTap!(post.userId) : null,
              ),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                child: Text(post.body),
              ),
              _Timestamp(pinnedAt: post.pinnedAt, publishedAt: post.publishedAt),
              PostActionBar(post: post, onDeleted: onDeleted, onEdited: onEdited),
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
            onSubmit: (body) async {
              final ok = await requireAuth(ref, reason: 'comment on posts');
              if (ok) await ref.read(commentsProvider(post.id).notifier).addComment(body);
            },
          ),
        ),
      ],
    );
  }
}

class _Header extends StatelessWidget {
  const _Header({
    required this.displayName,
    required this.visibility,
    required this.isOwnPost,
    this.onAuthorTap,
  });

  final String displayName;
  final post_visibility.Visibility visibility;
  final bool isOwnPost;
  final VoidCallback? onAuthorTap;

  IconData get _visibilityIcon => switch (visibility) {
        post_visibility.Visibility.public => Icons.public,
        post_visibility.Visibility.friends => Icons.group,
        post_visibility.Visibility.private => Icons.lock,
      };

  @override
  Widget build(BuildContext context) {
    final authorContent = Row(
      children: [
        const CircleAvatar(radius: 16, child: Icon(Icons.person, size: 16)),
        const SizedBox(width: 8),
        Text(displayName, style: const TextStyle(fontWeight: FontWeight.bold)),
        if (isOwnPost) ...[
          const SizedBox(width: 6),
          Icon(_visibilityIcon, size: 14, color: Colors.grey[600]),
        ],
      ],
    );

    return Padding(
      padding: const EdgeInsets.all(16),
      child: onAuthorTap != null
          ? GestureDetector(
              key: const Key('author-tap-area'),
              behavior: HitTestBehavior.opaque,
              onTap: onAuthorTap,
              child: authorContent,
            )
          : authorContent,
    );
  }
}

class _Timestamp extends StatefulWidget {
  const _Timestamp({required this.pinnedAt, this.publishedAt});

  final DateTime pinnedAt;
  final DateTime? publishedAt;

  @override
  State<_Timestamp> createState() => _TimestampState();
}

class _TimestampState extends State<_Timestamp> {
  bool _showAbsolute = false;

  bool get _hasTwoStamps =>
      widget.publishedAt != null && widget.publishedAt != widget.pinnedAt;

  @override
  Widget build(BuildContext context) {
    final pinned = _showAbsolute
        ? formatAbsolute(widget.pinnedAt)
        : formatRelative(widget.pinnedAt);

    final label = _hasTwoStamps
        ? '$pinned · published ${_showAbsolute ? formatAbsolute(widget.publishedAt!) : formatRelative(widget.publishedAt!)}'
        : pinned;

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
