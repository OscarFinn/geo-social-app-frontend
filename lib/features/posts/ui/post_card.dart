import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:geo_social/core/models/comment.dart';
import 'package:geo_social/core/models/post.dart';
import 'package:geo_social/core/models/visibility.dart' as post_visibility;
import 'package:geo_social/core/auth/auth_provider.dart';
import 'package:geo_social/core/auth/guest_gate_helper.dart';
import 'package:geo_social/core/media/media_paths.dart';
import 'package:geo_social/core/media/post_image_resolver.dart';
import 'package:geo_social/core/navigation/panel_detent_provider.dart';
import 'package:geo_social/core/navigation/panel_scaffold.dart';
import 'package:geo_social/core/navigation/panel_ux_policy.dart';
import 'package:geo_social/core/stats/post_stats_provider.dart';
import '../comments_provider.dart';
import 'package:geo_social/core/utils/time_utils.dart';
import 'post_action_bar.dart';

/// How long the content-detent info bar (username/score/comment count) stays
/// up after a reveal tap before auto-hiding.
const _kContentInfoRevealTimeout = Duration(seconds: 3);

/// A post's card, rendered two ways depending on [panelDetentProvider]'s
/// settled value: today's full read (header, body, action bar, comments,
/// comment input) at every detent except [PanelDetent.content], where it
/// becomes a glanceable content window instead — the whole post, nothing
/// about the discussion (docs/ux-guidelines.md §3).
class PostCard extends ConsumerStatefulWidget {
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
  ConsumerState<PostCard> createState() => _PostCardState();
}

class _PostCardState extends ConsumerState<PostCard> {
  // Per-card view state (docs/ux-guidelines.md §3 content detent): reset by
  // paging to a sibling because `CardStack` keys each `PostCard` by post id,
  // which mounts a fresh State instance rather than updating this one.
  BoxFit _photoFit = BoxFit.cover;
  bool _infoRevealed = false;
  Timer? _infoRevealTimer;

  @override
  void dispose() {
    _infoRevealTimer?.cancel();
    super.dispose();
  }

  void _toggleFit() => setState(
        () => _photoFit =
            _photoFit == BoxFit.cover ? BoxFit.contain : BoxFit.cover,
      );

  // Reveals the info bar and (re)starts its auto-hide timeout — shared by
  // the first reveal and a tap while it's already shown, since both are
  // "the user just looked, extend the window" in the same way.
  void _revealInfo() {
    setState(() => _infoRevealed = true);
    _infoRevealTimer?.cancel();
    _infoRevealTimer = Timer(_kContentInfoRevealTimeout, () {
      if (mounted) setState(() => _infoRevealed = false);
    });
  }

  @override
  Widget build(BuildContext context) {
    final detent = ref.watch(panelDetentProvider);
    return detent == PanelDetent.content
        ? _buildContent(context, ref)
        : _buildFull(context, ref);
  }

  Widget _buildFull(BuildContext context, WidgetRef ref) {
    final post = widget.post;
    final commentsState = ref.watch(commentsProvider(post.id));
    final currentUserId = ref.watch(authProvider)?.userId;
    final isOwnPost = post.userId == currentUserId;

    return Column(
      children: [
        Expanded(
          child: ListView(
            controller: widget.scrollController,
            physics: widget.physics,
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
                onAuthorTap: widget.onAuthorTap != null
                    ? () => widget.onAuthorTap!(post.userId)
                    : null,
              ),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                child: Text(post.body),
              ),
              _Timestamp(pinnedAt: post.pinnedAt, publishedAt: post.publishedAt),
              PostActionBar(
                post: post,
                onDeleted: widget.onDeleted,
                onEdited: widget.onEdited,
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
            onSubmit: (body) async {
              final ok = await requireAuth(ref, reason: 'comment on posts');
              if (ok) await ref.read(commentsProvider(post.id).notifier).addComment(body);
            },
          ),
        ),
      ],
    );
  }

  // The content detent's whole-window glance: a photo fills it edge to edge
  // (toggleable fit) or a text post's body fills it clamped with a bottom
  // fade — either way nothing about the discussion renders, and a tap
  // reveals a transient info bar instead of a permanent header/action bar.
  Widget _buildContent(BuildContext context, WidgetRef ref) {
    final post = widget.post;
    final hasPhoto = post.image != null;
    final stats = ref.watch(postStatsProvider(post.id));
    final scrimOpacity = ref.watch(panelUxPolicyProvider).chromeScrimOpacity;

    return Stack(
      fit: StackFit.expand,
      children: [
        GestureDetector(
          key: const Key('content-card-tap-area'),
          behavior: HitTestBehavior.opaque,
          onTap: _revealInfo,
          child: ColoredBox(
            color: Colors.black,
            child: hasPhoto
                ? Image(
                    image: ref.watch(postImageResolverProvider)(
                        post.image!, MediaVariant.postFull),
                    fit: _photoFit,
                    width: double.infinity,
                    height: double.infinity,
                    errorBuilder: (context, error, stackTrace) {
                      debugPrint(
                          '[media] post ${post.id} image failed: $error');
                      return const SizedBox.shrink();
                    },
                  )
                : _ClampedBody(body: post.body),
          ),
        ),
        // Siblings of the tap area, not descendants: each hit-tests on its
        // own bounds, so tapping the toggle never also fires the reveal, and
        // a tap that lands on the (non-interactive) info bar falls through
        // to the tap area beneath it — which conveniently is the "reset the
        // timeout" behaviour for free.
        if (hasPhoto)
          Positioned(
            right: 8,
            bottom: 8,
            child: PanelChromeButton(
              key: const Key('content-fit-toggle'),
              icon: _photoFit == BoxFit.cover
                  ? Icons.fullscreen
                  : Icons.fullscreen_exit,
              onPressed: _toggleFit,
            ),
          ),
        if (_infoRevealed)
          Positioned(
            left: 0,
            right: 0,
            bottom: 0,
            // Display only: without this the bar's own box would absorb the
            // tap and stop the fall-through described above.
            child: IgnorePointer(
              child: _ContentInfoBar(
                key: const Key('content-info-bar'),
                username: post.displayName ?? post.username,
                score: stats?.score ?? 0,
                commentCount: stats?.commentCount ?? 0,
                scrimOpacity: scrimOpacity,
              ),
            ),
          ),
      ],
    );
  }
}

/// A text post's body at the content detent: fills the window, clipped to it
/// rather than scrollable, with a bottom fade standing in for the missing
/// "read more" — the detent is a glance, not a reading surface.
class _ClampedBody extends StatelessWidget {
  const _ClampedBody({required this.body});

  final String body;

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.all(20),
        child: ShaderMask(
          shaderCallback: (rect) => const LinearGradient(
            begin: Alignment.bottomCenter,
            end: Alignment(0, 0.4),
            colors: [Colors.transparent, Colors.black],
          ).createShader(rect),
          blendMode: BlendMode.dstIn,
          child: Text(
            body,
            overflow: TextOverflow.clip,
            style: Theme.of(context)
                .textTheme
                .bodyLarge
                ?.copyWith(color: Colors.white),
          ),
        ),
      );
}

/// The content detent's tap-reveal overlay — username, vote score and
/// comment count, the same figures [PostActionBar] shows, translucent black
/// at the policy's chrome scrim opacity (docs/ux-guidelines.md §6).
class _ContentInfoBar extends StatelessWidget {
  const _ContentInfoBar({
    super.key,
    required this.username,
    required this.score,
    required this.commentCount,
    required this.scrimOpacity,
  });

  final String username;
  final int score;
  final int commentCount;
  final double scrimOpacity;

  @override
  Widget build(BuildContext context) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
        color: Colors.black.withValues(alpha: scrimOpacity),
        child: Row(
          children: [
            Expanded(
              child: Text(
                username,
                style: const TextStyle(
                  color: Colors.white,
                  fontWeight: FontWeight.bold,
                ),
                overflow: TextOverflow.ellipsis,
              ),
            ),
            const Icon(Icons.arrow_upward, size: 16, color: Colors.white),
            const SizedBox(width: 4),
            Text('$score', style: const TextStyle(color: Colors.white)),
            const SizedBox(width: 12),
            const Icon(Icons.comment_outlined, size: 16, color: Colors.white),
            const SizedBox(width: 4),
            Text('$commentCount', style: const TextStyle(color: Colors.white)),
          ],
        ),
      );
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
