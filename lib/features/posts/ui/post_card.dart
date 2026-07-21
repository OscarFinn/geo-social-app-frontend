import 'dart:async';
import 'dart:math';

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

/// Which of medium's two layouts a post detail card shows (docs/ux-
/// guidelines.md §3) — irrelevant at [PanelDetent.large], which always
/// renders the one regular card with no mode of its own. Lives here (not in
/// post_detail_panel.dart, which owns the paging-session-scoped provider for
/// it) because [PostCard] and [CardStack] are its leaf consumers and both
/// sit below post_detail_panel.dart in the import graph.
enum PostDetailMode {
  /// Pure content glance. A photo fills a fixed-aspect window with nothing
  /// about the discussion until tapped (§6). A text post has no photo to
  /// hide anything behind, so its measured body renders alongside its full
  /// static info block instead — attribution, timestamp, and the
  /// vote/comment-count row, none of it tap-revealed (§3, §6).
  content,

  /// The standard card, clamped to guarantee the whole post (photo + footer,
  /// or header + body + numbers) fits medium's height.
  regular,
}

/// How long the content-mode action bar (username/votes/comment count)
/// stays up after a reveal (or a further interaction with it) before
/// auto-hiding.
const _kContentInfoRevealTimeout = Duration(seconds: 3);

/// Fixed height of the content-mode action bar's own zone — sized so it
/// never crowds the fixed-position mode toggle above it regardless of reveal
/// state (docs/ux-guidelines.md §6).
const _kContentActionBarHeight = 48.0;

/// Vertical clearance reserved at the top of a card render so the floating
/// back/close/mode-toggle chrome (drawn by post_detail_panel.dart, above the
/// card) never sits over the post's own attribution. A photo fills this
/// space naturally by bleeding under the chrome; any render with no photo —
/// a text post's regular-mode header or its content-mode attribution row —
/// reserves it explicitly. The mode toggle itself anchors here too (§6): one
/// fixed position for every mode/post-type combination, rather than a
/// position computed from photo height or reveal state.
const kFloatingChromeClearance = 56.0;

/// Padding around a text post's content-mode render (attribution row + body
/// together).
const kContentTextPadding = EdgeInsets.all(20);

/// Fixed height of the comment input's own row, excluding the hairline
/// divider above it and the bottom safe-area padding below it. The input
/// itself is pinned to this height and the scroll content's tail clearance
/// reserves the same constant (plus that divider and padding) below the
/// comments, so the two can never drift apart and the last comment always
/// scrolls fully clear of the floating bar.
const kCommentInputRowHeight = 56.0;

/// Fixed height of the attribution row above a text post's body — fixed
/// (rather than intrinsic) so map_screen.dart's content-fraction measurement
/// can reserve exactly this much space and never drift from the real render.
const kContentAttributionRowHeight = 24.0;

/// Gap between the attribution row and the body below it.
const kContentAttributionGap = 8.0;

/// Fixed height of a text post's static content-mode timestamp row — fixed
/// (rather than intrinsic) for the same reason [kContentAttributionRowHeight]
/// is: map_screen.dart's content-fraction measurement needs an exact number.
const kContentTimestampRowHeight = 20.0;

/// Fixed height of a text post's static content-mode upvote/downvote/
/// comment-count row — see [kContentTimestampRowHeight].
const kContentStatsRowHeight = 28.0;

/// Height of the band a text post's content-mode render keeps clear below
/// its stats row so the floating sibling-dots overlay never lands on the
/// block. Derived from where post_detail_panel.dart floats the dots at
/// medium: 12px above the bottom safe area plus the dots' scrimmed
/// footprint (an 8px active dot inside 6px vertical scrim padding) — retune
/// this alongside any change to that positioning or the two silently drift.
/// Reserved unconditionally: PostCard doesn't know the sibling count, and a
/// window whose height changed with it would defeat the fixed measured
/// sizing (see [contentTextFraction]). Photo posts reserve nothing — dots
/// over the photo is the accepted look.
const kContentDotsBandClearance = 32.0;

/// Fallback text style when the theme has no `bodyLarge` — keeps the render
/// and map_screen.dart's measurement using the same value if that ever
/// happens, rather than each guessing independently.
const kContentTextFallbackStyle = TextStyle(fontSize: 16);

/// Minimum height regular-medium mode guarantees the footer (header +
/// caption + action bar) below a photo — a tall photo shrinks before this
/// floor is crossed (docs/ux-guidelines.md §3, "regular-medium layout
/// guarantees the whole post").
const kRegularMediumFooterMinHeight = 140.0;

/// Minimum height regular-medium mode guarantees a photo — a long caption is
/// ellipsis-clamped before this floor is crossed.
const kRegularMediumPhotoMinHeight = 96.0;

/// Line clamp applied to the body/caption text at regular medium, so it can
/// never grow tall enough to crush the photo (or, for a text post, so the
/// numbers row stays reachable without scrolling).
const kRegularMediumBodyMaxLines = 2;

/// Natural (unconstrained-height) layout height of [text] at [style] wrapped
/// to [maxWidth] — the single measurement both the content-mode host sizing
/// (map_screen.dart) and this file's overflow-fade check build on, so the
/// two can never disagree about how tall a body "wants" to be.
double measureTextHeight(String text, TextStyle style, double maxWidth) {
  final painter = TextPainter(
    text: TextSpan(text: text, style: style),
    textDirection: TextDirection.ltr,
  )..layout(maxWidth: maxWidth);
  return painter.height;
}

/// The sheet fraction a text post's medium-content-mode window should snap
/// to: enough to show the body at its natural height (attribution row and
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
  final totalPx =
      kFloatingChromeClearance +
      kContentTextPadding.vertical +
      kContentAttributionRowHeight +
      kContentAttributionGap +
      kContentTimestampRowHeight +
      kContentStatsRowHeight +
      kContentDotsBandClearance +
      bodyHeight;
  return (totalPx / screenHeight).clamp(
    policy.contentTextMinFraction,
    photoFraction,
  );
}

/// A post's card, rendered differently depending on [panelDetentProvider]'s
/// settled value and, at medium, [mode]: [PanelDetent.large] always renders
/// today's full read (header, body, action bar, comments, comment input);
/// [PanelDetent.medium] renders either the pure content glance ([mode] ==
/// [PostDetailMode.content]) or the same full read clamped to guarantee the
/// whole post fits ([PostDetailMode.regular]) — docs/ux-guidelines.md §3.
class PostCard extends ConsumerStatefulWidget {
  const PostCard({
    super.key,
    required this.post,
    this.onDeleted,
    this.onEdited,
    this.onAuthorTap,
    this.scrollController,
    this.physics,
    this.mode = PostDetailMode.content,
    this.onModeChanged,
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

  /// Medium's active mode — a controlled prop (docs/ux-guidelines.md §3):
  /// PostCard holds no mode state of its own, so a host that keeps this
  /// value stable across paging (e.g. PostDetailPanel's paging-session
  /// state) gets a persistent mode choice for free. The toggle reports the
  /// flipped value via [onModeChanged] rather than mutating anything locally.
  final PostDetailMode mode;
  final ValueChanged<PostDetailMode>? onModeChanged;

  @override
  ConsumerState<PostCard> createState() => _PostCardState();
}

class _PostCardState extends ConsumerState<PostCard> {
  bool _infoRevealed = false;
  Timer? _infoRevealTimer;

  // Comments-visibility-driven comment input (docs/ux-guidelines.md §5):
  // the pinned input renders only while the comments section is actually
  // on screen inside the scrolled viewport, checked via these two render
  // object positions rather than a detent/mode rule.
  final _viewportKey = GlobalKey();
  final _commentsAnchorKey = GlobalKey();
  bool _commentInputVisible = false;

  @override
  void dispose() {
    _infoRevealTimer?.cancel();
    super.dispose();
  }

  void _switchMode(PostDetailMode mode) => widget.onModeChanged?.call(mode);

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

  // Deferred to a post-frame callback rather than read synchronously: a
  // scroll notification fires as soon as the position value changes, before
  // the render tree's own layout pass has applied that new offset — reading
  // render object geometry right away would see the *previous* frame's
  // positions.
  bool _handleScrollNotification(ScrollNotification notification) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _updateCommentInputVisibility();
    });
    return false;
  }

  // Whether the comments-section anchor currently intersects the visible
  // viewport — recomputed after every scroll notification and once per
  // build so late-arriving comments or an already-short list are picked up
  // without requiring an actual scroll gesture.
  //
  // Skipped while the keyboard is up: its viewport shrink reads as "anchor
  // scrolled out of view" and would unmount the input mid-type. View.of, not
  // MediaQuery — the Scaffold's keyboard resize consumes the inset before
  // descendants see it.
  void _updateCommentInputVisibility() {
    if (View.of(context).viewInsets.bottom > 0) return;
    final viewportBox =
        _viewportKey.currentContext?.findRenderObject() as RenderBox?;
    final anchorBox =
        _commentsAnchorKey.currentContext?.findRenderObject() as RenderBox?;
    // Scrolled far enough past the anchor that the list has recycled its
    // render object entirely (ListView only keeps children near the
    // viewport mounted) reads the same as "never built" — the input stays
    // hidden rather than guessing. In practice a comment thread long enough
    // to hit this is already well past the point of using the pinned input.
    var visible = false;
    if (viewportBox != null &&
        viewportBox.attached &&
        anchorBox != null &&
        anchorBox.attached) {
      final anchorTop = anchorBox
          .localToGlobal(Offset.zero, ancestor: viewportBox)
          .dy;
      visible =
          anchorTop < viewportBox.size.height &&
          anchorTop + anchorBox.size.height > 0;
    }
    if (visible == _commentInputVisible) return;
    setState(() => _commentInputVisible = visible);
  }

  @override
  Widget build(BuildContext context) {
    final detent = ref.watch(panelDetentProvider);
    if (detent == PanelDetent.medium && widget.mode == PostDetailMode.content) {
      return _buildContent(context, ref);
    }
    return _buildFull(context, ref, clamped: detent == PanelDetent.medium);
  }

  // Today's full read. At large ([clamped] false) this is unchanged. At
  // medium in regular mode ([clamped] true) the same structure renders with
  // two guarantees layered on (docs/ux-guidelines.md §3): a photo's height is
  // capped so the footer below it never drops under
  // [kRegularMediumFooterMinHeight], and the body/caption is ellipsis-clamped
  // to [kRegularMediumBodyMaxLines] so it can never crush the photo below
  // [kRegularMediumPhotoMinHeight]. Comments still sit below the footer in
  // the same scrollable — clamped medium's short height just means they
  // rarely scroll into view, which is what naturally keeps the comment input
  // (governed uniformly by comments-visibility, see [_updateCommentInputVisibility])
  // from showing there.
  Widget _buildFull(
    BuildContext context,
    WidgetRef ref, {
    required bool clamped,
  }) {
    final post = widget.post;
    final commentsState = ref.watch(commentsProvider(post.id));
    final currentUserId = ref.watch(authProvider)?.userId;
    final isOwnPost = post.userId == currentUserId;
    final hasPhoto = post.image != null;

    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _updateCommentInputVisibility();
    });

    // The comment input floats over the list rather than sitting beside it
    // as a Column sibling — its own visibility is driven by where the list
    // has scrolled to (see _updateCommentInputVisibility), and a sibling
    // row's appearing/disappearing would change the Expanded viewport's
    // height, which the visibility check reads: a feedback loop that never
    // settles. An overlay keeps the viewport's size — and so _viewportKey's
    // measurement — independent of the input's own visibility.
    return LayoutBuilder(
      builder: (context, constraints) {
        final photoHeight = clamped && hasPhoto
            ? max(
                kRegularMediumPhotoMinHeight,
                constraints.maxHeight - kRegularMediumFooterMinHeight,
              )
            : null;

        return NotificationListener<ScrollNotification>(
          onNotification: _handleScrollNotification,
          child: Stack(
            key: _viewportKey,
            children: [
              Positioned.fill(
                child: ListView(
                  controller: widget.scrollController,
                  physics: widget.physics,
                  padding: EdgeInsets.zero,
                  children: [
                    if (post.image case final image?)
                      // Flush against the top: the floating back/close
                      // chrome overlays the photo by design (§6).
                      Image(
                        image: ref.watch(postImageResolverProvider)(
                          image,
                          MediaVariant.postFull,
                        ),
                        fit: BoxFit.contain,
                        alignment: clamped
                            ? Alignment.topCenter
                            : Alignment.center,
                        width: double.infinity,
                        height: photoHeight,
                        errorBuilder: (context, error, stackTrace) {
                          // Loud in the console, invisible in the UI: a
                          // silently hidden photo is indistinguishable
                          // from "no photo", which makes media failures
                          // undiagnosable.
                          debugPrint(
                            '[media] post ${post.id} image failed: $error',
                          );
                          return const SizedBox.shrink();
                        },
                      )
                    else
                      // Text posts have no photo for the floating chrome
                      // to overlay, so reserve clearance instead of
                      // letting it sit on the avatar.
                      const SizedBox(height: kFloatingChromeClearance),
                    _Header(
                      displayName: post.displayName ?? post.username,
                      visibility: post.visibility,
                      isOwnPost: isOwnPost,
                      onAuthorTap: widget.onAuthorTap != null
                          ? () => widget.onAuthorTap!(post.userId)
                          : null,
                    ),
                    Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 16,
                        vertical: 8,
                      ),
                      child: Text(
                        post.body,
                        maxLines: clamped ? kRegularMediumBodyMaxLines : null,
                        overflow: clamped
                            ? TextOverflow.ellipsis
                            : TextOverflow.clip,
                      ),
                    ),
                    _Timestamp(
                      pinnedAt: post.pinnedAt,
                      publishedAt: post.publishedAt,
                    ),
                    PostActionBar(
                      post: post,
                      onDeleted: widget.onDeleted,
                      onEdited: widget.onEdited,
                    ),
                    Divider(key: _commentsAnchorKey),
                    ...commentsState.when(
                      loading: () => [
                        const Center(
                          child: Padding(
                            padding: EdgeInsets.all(16),
                            child: CircularProgressIndicator(),
                          ),
                        ),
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
                                  canDelete:
                                      isOwnPost || c.userId == currentUserId,
                                  onDelete: () => ref
                                      .read(commentsProvider(post.id).notifier)
                                      .deleteComment(c.id),
                                ),
                            ],
                    ),
                    // Tail clearance matching the floating input bar's own
                    // height (docs/ux-guidelines.md §5) — the bar sits over
                    // the list rather than beside it (see the class doc
                    // above), so without this the list's own scroll extent
                    // never accounts for it and the last comment can get
                    // stuck underneath, unreachable by scrolling.
                    if (_commentInputVisible)
                      SizedBox(
                        height:
                            kCommentInputRowHeight +
                            1 + // the divider above the input row
                            MediaQuery.of(context).padding.bottom,
                      ),
                  ],
                ),
              ),
              // The mode toggle only exists at medium — large's regular card
              // has no mode of its own. Fixed position regardless of photo
              // vs. text or mode (§6, defect: fix 5) — see
              // kFloatingChromeClearance.
              if (clamped)
                Positioned(
                  right: 8,
                  top: kFloatingChromeClearance,
                  child: PanelChromeButton(
                    key: const Key('post-detail-mode-toggle'),
                    icon: Icons.fullscreen_exit,
                    onPressed: () => _switchMode(PostDetailMode.content),
                  ),
                ),
              if (_commentInputVisible)
                Positioned(
                  left: 0,
                  right: 0,
                  bottom: 0,
                  child: Material(
                    key: const Key('comment-input-bar'),
                    color: Theme.of(context).colorScheme.surface,
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const Divider(height: 1),
                        Padding(
                          padding: EdgeInsets.only(
                            bottom: MediaQuery.of(context).padding.bottom,
                          ),
                          child: SizedBox(
                            height: kCommentInputRowHeight,
                            child: _CommentInput(
                              onSubmit: (body) async {
                                final ok = await requireAuth(
                                  ref,
                                  reason: 'comment on posts',
                                );
                                if (ok) {
                                  await ref
                                      .read(commentsProvider(post.id).notifier)
                                      .addComment(body);
                                }
                              },
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
            ],
          ),
        );
      },
    );
  }

  // The content mode's whole-window glance: a photo fills it edge to edge
  // (always cover — the per-user fit choice this used to carry died with
  // the fit concept, docs/ux-guidelines.md §3), nothing about the discussion
  // until tapped; a text post's body renders with its full static info block
  // instead (docs/ux-guidelines.md §3) — there's no photo to hide anything
  // behind, so nothing here is tap-revealed. The base layer is a
  // single-child ListView (docs/ux-guidelines.md §6): the child is sized to
  // exactly fill the window, so there's nothing to scroll and every drag
  // hands off to the enclosing sheet, exactly like _buildFull's ListView.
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
                    // Text posts show their info statically — nothing to
                    // reveal, so no tap handler and no auto-hide timer ever
                    // starts for them (defect: fix 3).
                    onTap: hasPhoto ? _revealInfo : null,
                    child: ColoredBox(
                      key: const Key('content-window-background'),
                      color: surface,
                      child: hasPhoto
                          ? Image(
                              image: ref.watch(postImageResolverProvider)(
                                post.image!,
                                MediaVariant.postFull,
                              ),
                              fit: BoxFit.cover,
                              alignment: Alignment.center,
                              width: double.infinity,
                              height: double.infinity,
                              errorBuilder: (context, error, stackTrace) {
                                debugPrint(
                                  '[media] post ${post.id} image failed: $error',
                                );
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
            // reveal. Both post types get the mode toggle now — content
            // mode is symmetric between photo and text (docs/ux-guidelines
            // §3), unlike the old fit toggle which was photo-only. Fixed
            // position regardless of photo vs. text (§6, defect: fix 5).
            Positioned(
              right: 8,
              top: kFloatingChromeClearance,
              child: PanelChromeButton(
                key: const Key('post-detail-mode-toggle'),
                icon: Icons.fullscreen,
                onPressed: () => _switchMode(PostDetailMode.regular),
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

/// A text post's content-mode render — the full info block, statically (§3,
/// defect: fix 2 + fix 3): top chrome clearance, a compact attribution row
/// (same look as list items), the body clamped to the window with a bottom
/// fade applied only when it doesn't fit, a timestamp, a stats row, and a
/// clear band below for the floating sibling dots
/// ([kContentDotsBandClearance]) — nothing tap-revealed, since nothing here
/// is hidden. map_screen.dart sizes the window to fit this exactly (see
/// [contentTextFraction]) except when a long body is clamped to the photo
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
    final nonBodyHeight =
        kFloatingChromeClearance +
        kContentTextPadding.vertical +
        kContentAttributionRowHeight +
        kContentAttributionGap +
        kContentTimestampRowHeight +
        kContentStatsRowHeight +
        kContentDotsBandClearance;
    final bodyHeight = measureTextHeight(post.body, style, bodyWidth);
    final overflows = bodyHeight > (availableHeight - nonBodyHeight);

    final bodyText = Text(
      post.body,
      maxLines: null,
      overflow: TextOverflow.clip,
      style: style,
    );

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // Reserves room for the floating back/close/mode-toggle chrome above
        // (docs/ux-guidelines.md §6) — mirrors _buildFull's text-post spacer.
        const SizedBox(height: kFloatingChromeClearance),
        Expanded(
          child: Padding(
            padding: kContentTextPadding,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                SizedBox(
                  key: const Key('content-text-attribution'),
                  height: kContentAttributionRowHeight,
                  child: Row(
                    children: [
                      const CircleAvatar(
                        radius: 12,
                        child: Icon(Icons.person, size: 12),
                      ),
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
                SizedBox(
                  height: kContentTimestampRowHeight,
                  child: Align(
                    alignment: Alignment.centerLeft,
                    child: Text(
                      formatRelative(post.pinnedAt),
                      style: TextStyle(
                        fontSize: 12,
                        color: Theme.of(context).colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ),
                ),
                SizedBox(
                  height: kContentStatsRowHeight,
                  child: _TextStatsRow(postId: post.id),
                ),
                // Keeps the whole block above the floating sibling-dots
                // overlay — see kContentDotsBandClearance.
                const SizedBox(height: kContentDotsBandClearance),
              ],
            ),
          ),
        ),
      ],
    );
  }
}

/// A text post's static content-mode stats row (docs/ux-guidelines.md §3,
/// defect: fix 3): upvote/downvote and comment count, themed rather than the
/// photo bar's white-on-scrim treatment — nothing here needs contrast
/// against a photo. Reuses [castVote] and [postStatsProvider], the same
/// mechanism [PostActionBar] and the photo content bar use, so a vote here
/// can never diverge from either.
class _TextStatsRow extends ConsumerWidget {
  const _TextStatsRow({required this.postId});

  final String postId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final stats = ref.watch(postStatsProvider(postId));
    final score = stats?.score ?? 0;
    final vote = stats?.userVote;
    final commentCount = stats?.commentCount ?? 0;

    return Row(
      children: [
        IconButton(
          key: const Key('content-text-upvote-button'),
          iconSize: 20,
          padding: EdgeInsets.zero,
          constraints: const BoxConstraints(),
          icon: Icon(
            Icons.arrow_upward,
            color: vote == 'up' ? Colors.orange : null,
          ),
          onPressed: () => castVote(ref, postId, 'up'),
        ),
        const SizedBox(width: 4),
        Text('$score'),
        const SizedBox(width: 12),
        IconButton(
          key: const Key('content-text-downvote-button'),
          iconSize: 20,
          padding: EdgeInsets.zero,
          constraints: const BoxConstraints(),
          icon: Icon(
            Icons.arrow_downward,
            color: vote == 'down' ? Colors.orange : null,
          ),
          onPressed: () => castVote(ref, postId, 'down'),
        ),
        const SizedBox(width: 16),
        const Icon(Icons.comment_outlined, size: 16),
        const SizedBox(width: 4),
        Text('$commentCount'),
      ],
    );
  }
}

/// The content mode's tap-revealed action bar (docs/ux-guidelines.md §6):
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
            onTap: () => ref
                .read(panelDetentRequestProvider.notifier)
                .request(PanelDetent.large),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Icon(
                  Icons.comment_outlined,
                  size: 16,
                  color: Colors.white,
                ),
                const SizedBox(width: 4),
                Text(
                  '$commentCount',
                  style: const TextStyle(color: Colors.white),
                ),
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
        child: Text(
          label,
          style: TextStyle(fontSize: 12, color: Colors.grey[600]),
        ),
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
              Text(
                comment.username,
                style: const TextStyle(
                  fontWeight: FontWeight.bold,
                  fontSize: 13,
                ),
              ),
              const SizedBox(width: 8),
              Text(
                formatRelative(comment.createdAt),
                style: TextStyle(fontSize: 12, color: Colors.grey[600]),
              ),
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
              : IconButton(icon: const Icon(Icons.send), onPressed: _submit),
        ],
      ),
    );
  }
}
