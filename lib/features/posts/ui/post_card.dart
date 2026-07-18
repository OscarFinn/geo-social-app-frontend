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

/// How long the content-detent action bar (username/votes/comment count)
/// stays up after a reveal (or a further interaction with it) before
/// auto-hiding.
const _kContentInfoRevealTimeout = Duration(seconds: 3);

/// Fixed height of the content-detent action bar's own zone — the fit
/// toggle reserves clearance above this so the two can never overlap
/// regardless of reveal state (docs/ux-guidelines.md §6).
const _kContentActionBarHeight = 48.0;

/// Padding around a text post's content-detent render (attribution row +
/// body together).
const kContentTextPadding = EdgeInsets.all(20);

/// Fixed height of the attribution row above a text post's body — fixed
/// (rather than intrinsic) so map_screen.dart's content-fraction measurement
/// can reserve exactly this much space and never drift from the real render.
const kContentAttributionRowHeight = 24.0;

/// Gap between the attribution row and the body below it.
const kContentAttributionGap = 8.0;

/// Fallback text style when the theme has no `bodyLarge` — keeps the render
/// and map_screen.dart's measurement using the same value if that ever
/// happens, rather than each guessing independently.
const kContentTextFallbackStyle = TextStyle(fontSize: 16);

/// Natural (unconstrained-height) layout height of [text] at [style] wrapped
/// to [maxWidth] — the single measurement both the content-detent host
/// sizing (map_screen.dart) and this file's overflow-fade check build on, so
/// the two can never disagree about how tall a body "wants" to be.
double measureTextHeight(String text, TextStyle style, double maxWidth) {
  final painter = TextPainter(
    text: TextSpan(text: text, style: style),
    textDirection: TextDirection.ltr,
  )..layout(maxWidth: maxWidth);
  return painter.height;
}

/// The sheet fraction a text post's content-detent window should snap to:
/// enough to show the body at its natural height (attribution row and
/// padding included) without the reading apparatus, clamped so a very short
/// post doesn't collapse below [PanelUxPolicy.contentTextMinFraction] and a
/// long one never grows past the photo window's own fraction.
double contentTextFraction({
  required String body,
  required TextStyle style,
  required double screenWidth,
  required double screenHeight,
  required PanelUxPolicy policy,
  required double photoFraction,
}) {
  final bodyWidth = screenWidth - kContentTextPadding.horizontal;
  final bodyHeight = measureTextHeight(body, style, bodyWidth);
  final totalPx = kContentTextPadding.vertical +
      kContentAttributionRowHeight +
      kContentAttributionGap +
      bodyHeight;
  return (totalPx / screenHeight).clamp(policy.contentTextMinFraction, photoFraction);
}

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
    this.photoFit = BoxFit.cover,
    this.onPhotoFitChanged,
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

  /// Content-detent photo fit — a controlled prop (docs/ux-guidelines.md §3):
  /// PostCard holds no fit state of its own, so a host that keeps this value
  /// stable across paging (e.g. PostDetailPanel's paging-session state) gets
  /// a persistent fit choice for free. The toggle reports the flipped value
  /// via [onPhotoFitChanged] rather than mutating anything locally.
  final BoxFit photoFit;
  final ValueChanged<BoxFit>? onPhotoFitChanged;

  @override
  ConsumerState<PostCard> createState() => _PostCardState();
}

class _PostCardState extends ConsumerState<PostCard> {
  bool _infoRevealed = false;
  Timer? _infoRevealTimer;

  @override
  void dispose() {
    _infoRevealTimer?.cancel();
    super.dispose();
  }

  void _toggleFit() => widget.onPhotoFitChanged?.call(
        widget.photoFit == BoxFit.cover ? BoxFit.contain : BoxFit.cover,
      );

  // Reveals the action bar and (re)starts its auto-hide timeout — shared by
  // the first reveal and any interaction while it's already shown, since
  // both are "the user just looked, extend the window" in the same way.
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
  // fade — either way nothing about the discussion renders. The base layer
  // is a single-child ListView (docs/ux-guidelines.md §6): the child is
  // sized to exactly fill the window, so there's nothing to scroll and every
  // drag hands off to the enclosing sheet, exactly like _buildFull's ListView.
  Widget _buildContent(BuildContext context, WidgetRef ref) {
    final post = widget.post;
    final hasPhoto = post.image != null;
    final scrimOpacity = ref.watch(panelUxPolicyProvider).chromeScrimOpacity;
    final bottomInset = MediaQuery.of(context).padding.bottom;
    final surface = Theme.of(context).colorScheme.surface;

    return LayoutBuilder(
      builder: (context, constraints) {
        return Stack(
          fit: StackFit.expand,
          children: [
            ListView(
              controller: widget.scrollController,
              physics: widget.physics,
              padding: EdgeInsets.zero,
              children: [
                SizedBox(
                  height: constraints.maxHeight,
                  width: constraints.maxWidth,
                  child: GestureDetector(
                    key: const Key('content-card-tap-area'),
                    behavior: HitTestBehavior.opaque,
                    onTap: _revealInfo,
                    child: ColoredBox(
                      key: const Key('content-window-background'),
                      color: surface,
                      child: hasPhoto
                          ? Image(
                              image: ref.watch(postImageResolverProvider)(
                                  post.image!, MediaVariant.postFull),
                              fit: widget.photoFit,
                              // Contain rides the top edge rather than
                              // centring in the letterbox (docs/ux-
                              // guidelines.md §6); cover fills the frame so
                              // alignment is moot and stays the default.
                              alignment: widget.photoFit == BoxFit.contain
                                  ? Alignment.topCenter
                                  : Alignment.center,
                              width: double.infinity,
                              height: double.infinity,
                              errorBuilder: (context, error, stackTrace) {
                                debugPrint(
                                    '[media] post ${post.id} image failed: $error');
                                return const SizedBox.shrink();
                              },
                            )
                          : _TextContent(
                              post: post,
                              availableWidth: constraints.maxWidth,
                              availableHeight: constraints.maxHeight,
                            ),
                    ),
                  ),
                ),
              ],
            ),
            // Siblings of the ListView, not descendants: each hit-tests on
            // its own bounds, so tapping the toggle never also fires the
            // reveal.
            if (hasPhoto)
              Positioned(
                right: 8,
                bottom: bottomInset + _kContentActionBarHeight + 8,
                child: PanelChromeButton(
                  key: const Key('content-fit-toggle'),
                  icon: widget.photoFit == BoxFit.cover
                      ? Icons.fullscreen
                      : Icons.fullscreen_exit,
                  onPressed: _toggleFit,
                ),
              ),
            if (_infoRevealed)
              Positioned(
                left: 0,
                right: 0,
                bottom: bottomInset,
                // The bar is interactive — any touch within it, whether or
                // not it lands on one of its own controls,
                // extends the reveal window. Listener observes the pointer
                // without competing in the gesture arena, so it never
                // interferes with the bar's own buttons.
                child: Listener(
                  behavior: HitTestBehavior.translucent,
                  onPointerDown: (_) => _revealInfo(),
                  child: SizedBox(
                    height: _kContentActionBarHeight,
                    child: _ContentActionBar(
                      key: const Key('content-action-bar'),
                      post: post,
                      onAuthorTap: widget.onAuthorTap,
                      scrimOpacity: scrimOpacity,
                    ),
                  ),
                ),
              ),
          ],
        );
      },
    );
  }
}

/// A text post's content-detent render: a compact attribution row (same look
/// as list items) above the body, clamped to the window with a bottom fade
/// applied only when the body doesn't fit — map_screen.dart sizes the window
/// to fit it exactly except when a long body is clamped to the photo
/// window's own height ceiling.
class _TextContent extends StatelessWidget {
  const _TextContent({
    required this.post,
    required this.availableWidth,
    required this.availableHeight,
  });

  final Post post;
  final double availableWidth;
  final double availableHeight;

  @override
  Widget build(BuildContext context) {
    final style =
        Theme.of(context).textTheme.bodyLarge ?? kContentTextFallbackStyle;
    final bodyWidth = availableWidth - kContentTextPadding.horizontal;
    final nonBodyHeight = kContentTextPadding.vertical +
        kContentAttributionRowHeight +
        kContentAttributionGap;
    final bodyHeight = measureTextHeight(post.body, style, bodyWidth);
    final overflows = bodyHeight > (availableHeight - nonBodyHeight);

    final bodyText = Text(
      post.body,
      maxLines: null,
      overflow: TextOverflow.clip,
      style: style,
    );

    return Padding(
      padding: kContentTextPadding,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            key: const Key('content-text-attribution'),
            height: kContentAttributionRowHeight,
            child: Row(
              children: [
                const CircleAvatar(radius: 12, child: Icon(Icons.person, size: 12)),
                const SizedBox(width: 8),
                Flexible(
                  child: Text(
                    post.displayName ?? post.username,
                    style: const TextStyle(fontWeight: FontWeight.bold),
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: kContentAttributionGap),
          Expanded(
            child: ClipRect(
              child: Align(
                alignment: Alignment.topLeft,
                child: overflows
                    ? ShaderMask(
                        key: const Key('content-text-fade'),
                        shaderCallback: (rect) => const LinearGradient(
                          begin: Alignment.bottomCenter,
                          end: Alignment(0, 0.6),
                          colors: [Colors.transparent, Colors.black],
                        ).createShader(rect),
                        blendMode: BlendMode.dstIn,
                        child: bodyText,
                      )
                    : bodyText,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// The content detent's tap-revealed action bar (docs/ux-guidelines.md §6):
/// username tap routes through [onAuthorTap]; up/down vote and comment count
/// use the exact same mechanism as [PostActionBar] ([castVote],
/// [postStatsProvider]) — this bar is a different visual treatment of the
/// same actions, not a second implementation of them.
class _ContentActionBar extends ConsumerWidget {
  const _ContentActionBar({
    super.key,
    required this.post,
    required this.onAuthorTap,
    required this.scrimOpacity,
  });

  final Post post;
  final void Function(String userId)? onAuthorTap;
  final double scrimOpacity;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final stats = ref.watch(postStatsProvider(post.id));
    final score = stats?.score ?? 0;
    final vote = stats?.userVote;
    final commentCount = stats?.commentCount ?? 0;
    final username = post.displayName ?? post.username;

    final usernameText = Text(
      username,
      style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold),
      overflow: TextOverflow.ellipsis,
    );

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 16),
      color: Colors.black.withValues(alpha: scrimOpacity),
      child: Row(
        children: [
          Expanded(
            child: onAuthorTap != null
                ? GestureDetector(
                    key: const Key('content-author-tap-area'),
                    behavior: HitTestBehavior.opaque,
                    onTap: () => onAuthorTap!(post.userId),
                    child: usernameText,
                  )
                : usernameText,
          ),
          IconButton(
            key: const Key('content-upvote-button'),
            iconSize: 20,
            icon: Icon(
              Icons.arrow_upward,
              color: vote == 'up' ? Colors.orange : Colors.white,
            ),
            onPressed: () => castVote(ref, post.id, 'up'),
          ),
          Text('$score', style: const TextStyle(color: Colors.white)),
          IconButton(
            key: const Key('content-downvote-button'),
            iconSize: 20,
            icon: Icon(
              Icons.arrow_downward,
              color: vote == 'down' ? Colors.orange : Colors.white,
            ),
            onPressed: () => castVote(ref, post.id, 'down'),
          ),
          GestureDetector(
            key: const Key('content-comment-count-tap-area'),
            behavior: HitTestBehavior.opaque,
            onTap: () =>
                ref.read(panelDetentRequestProvider.notifier).request(PanelDetent.large),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Icon(Icons.comment_outlined, size: 16, color: Colors.white),
                const SizedBox(width: 4),
                Text('$commentCount', style: const TextStyle(color: Colors.white)),
              ],
            ),
          ),
        ],
      ),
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
