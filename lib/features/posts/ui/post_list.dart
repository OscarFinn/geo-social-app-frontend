import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:geo_social/core/models/post.dart';
import 'package:geo_social/core/navigation/panel_region.dart'
    show kGrabberPillFootprint;
import '../focal_post_provider.dart';
import 'post_list_item.dart';

/// Estimated rendered height of one [PostListItem] (author row + 2-line
/// clamped body + action bar + padding) — used only to compute the
/// [PostList.initialScrollPostId] jump offset, never for actual layout;
/// items stay intrinsic-height in the list itself.
const _kEstimatedItemExtent = 120.0;

/// Divider height between items — kept as a named constant so it stays in
/// sync between the [Divider] below and the jump-offset formula that
/// accounts for it.
const _kDividerHeight = 1.0;

/// Duration/curve for the ∨ stepper's animated scroll — matches the sheet
/// host's own programmatic-move tunables (map_screen.dart's
/// `_animateAndSettle`) so a step reads as the same class of motion.
const _kStepAnimationDuration = Duration(milliseconds: 250);
const _kStepAnimationCurve = Curves.easeOut;

/// Breathing room below the floating pull tab so a stepped-to post's top
/// edge doesn't land flush against it.
const kStepperLandingGap = 8.0;

/// Where a stepped-to post's top edge lands, in the list's own viewport
/// coordinates (0 = the list's top edge) — [kGrabberPillFootprint] plus
/// [kStepperLandingGap], since the pull tab floats in that same coordinate
/// frame directly above this list. The ceiling; see [kStepperLineClearancePx]
/// for the floor.
const kStepperLandingOffset = kGrabberPillFootprint + kStepperLandingGap;

/// Minimum gap kept between a stepped-to post's top edge and the reading
/// line ([kFocalLineFraction]) when [kStepperLandingOffset] would seat it
/// too high for the card's own height to still reach the line — the
/// landing floor for short cards.
const kStepperLineClearancePx = 12.0;

class PostList extends ConsumerStatefulWidget {
  const PostList({
    super.key,
    required this.posts,
    required this.scrollController,
    required this.onTap,
    this.physics,
    this.onPostDeleted,
    this.onPostEdited,
    this.onAuthorTap,
    this.padding = EdgeInsets.zero,
    this.initialScrollPostId,
    this.hasMore = false,
    this.isLoadingMore = false,
    this.onLoadMore,
  });

  final List<Post> posts;
  final ScrollController scrollController;
  final void Function(int index) onTap;
  final ScrollPhysics? physics;
  final void Function(String postId)? onPostDeleted;
  final void Function(Post post)? onPostEdited;
  final void Function(String userId)? onAuthorTap;

  /// Passed straight through to the underlying [ListView.separated] — kept on
  /// the scrollable itself (not a wrapper around it) so the whole padded area
  /// stays part of the list's own hit-test region for the scroll-edge handoff.
  final EdgeInsetsGeometry padding;

  /// Post id to jump-scroll to once, on first mount — an estimated-offset
  /// jump (target index × [_kEstimatedItemExtent]) used to restore roughly
  /// where the user left off when this list is remounted fresh after a
  /// post-detail pop. Null, not found, or already-first-item skips the jump.
  final String? initialScrollPostId;

  /// Whether more members remain beyond [posts] — renders the load-more row
  /// as the list's own trailing item, reachable only by scrolling (or
  /// stepping) to the end of what's already loaded.
  final bool hasMore;

  /// Whether a [onLoadMore] request is in flight — the row shows a spinner.
  final bool isLoadingMore;

  /// Fires on a manual tap of the load-more row. Required whenever [hasMore]
  /// is true.
  final VoidCallback? onLoadMore;

  @override
  ConsumerState<PostList> createState() => _PostListState();
}

class _PostListState extends ConsumerState<PostList> {
  /// Anchors [_updateFocalPost]'s geometry read — the list's own render
  /// object is the viewport every item's position is measured against.
  final _viewportKey = GlobalKey();

  /// One [GlobalKey] per post id, so each [PostListItem]'s render object can
  /// be found again after layout regardless of where [ListView.separated]
  /// happens to have it in the tree. Grows with the list; pruned in
  /// [didUpdateWidget] when a post drops out.
  final Map<String, GlobalKey> _itemKeys = {};

  GlobalKey _keyFor(String postId) =>
      _itemKeys.putIfAbsent(postId, () => GlobalKey());

  /// Grabbed once up front: `ref.read` is unsafe inside [dispose] (the
  /// element may already be unmounted), so the notifier itself — not `ref` —
  /// is what [dispose] calls into to clear the signal.
  late final FocalPostNotifier _focalPostNotifier;

  @override
  void initState() {
    super.initState();
    _focalPostNotifier = ref.read(focalPostProvider.notifier);
    widget.scrollController.addListener(_onScroll);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _jumpToInitialScrollTarget();
    });
  }

  @override
  void didUpdateWidget(covariant PostList oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.scrollController != widget.scrollController) {
      oldWidget.scrollController.removeListener(_onScroll);
      widget.scrollController.addListener(_onScroll);
    }
    final currentIds = {for (final post in widget.posts) post.id};
    _itemKeys.removeWhere((id, _) => !currentIds.contains(id));
  }

  @override
  void dispose() {
    widget.scrollController.removeListener(_onScroll);
    // Clears the focal signal so it doesn't keep pointing at a post nothing
    // renders as focal any more. Deferred: Riverpod forbids notifying
    // providers synchronously from dispose. Guarded: the container can
    // already be torn down by the time this runs (app/test teardown racing
    // the deferred clear).
    Future.microtask(() {
      try {
        _focalPostNotifier.publish(null);
      } on Exception {
        // ignore
      }
    });
    super.dispose();
  }

  void _jumpToInitialScrollTarget() {
    final targetId = widget.initialScrollPostId;
    if (targetId == null) return;

    final index = widget.posts.indexWhere((post) => post.id == targetId);
    if (index <= 0) return;

    final controller = widget.scrollController;
    if (!controller.hasClients || !controller.position.hasContentDimensions) {
      return;
    }

    controller.jumpTo(
      _estimatedTopFromStart(
        index,
      ).clamp(0.0, controller.position.maxScrollExtent),
    );
  }

  /// A post's estimated top, measured from the unscrolled start of the list
  /// content (offset 0) — the same estimate [_jumpToInitialScrollTarget]
  /// uses, factored out so the stepper can fall back to it for a post not
  /// currently laid out (just outside the list's cache extent).
  double _estimatedTopFromStart(int index) {
    final top = widget.padding.resolve(TextDirection.ltr).top;
    return top + index * (_kEstimatedItemExtent + _kDividerHeight);
  }

  /// Handles a [FocalPostState.requestedStep] bid: animates the list so
  /// [postId]'s top edge lands at [kStepperLandingOffset], or — if the card
  /// is too short to still reach the reading line from there — at
  /// [kStepperLineClearancePx] above the line instead. Never scrolls
  /// backward past the target's current position. Touches only the list's
  /// own [ScrollController], never sheet size (see the invariant on the
  /// stepper in cluster_panel.dart).
  void _stepTo(String postId) {
    final controller = widget.scrollController;
    if (!controller.hasClients || !controller.position.hasContentDimensions) {
      return;
    }
    final index = widget.posts.indexWhere((post) => post.id == postId);
    if (index == -1) return;

    final viewportBox =
        _viewportKey.currentContext?.findRenderObject() as RenderBox?;
    final itemBox =
        _itemKeys[postId]?.currentContext?.findRenderObject() as RenderBox?;
    final attached =
        viewportBox != null &&
        viewportBox.attached &&
        itemBox != null &&
        itemBox.attached;
    final currentTop = attached
        ? itemBox.localToGlobal(Offset.zero, ancestor: viewportBox).dy
        : _estimatedTopFromStart(index) - controller.offset;
    final itemHeight = attached ? itemBox.size.height : _kEstimatedItemExtent;

    final line = controller.position.viewportDimension * kFocalLineFraction;
    final fitsAtCeiling = kStepperLandingOffset + itemHeight > line;
    final targetTop = fitsAtCeiling
        ? kStepperLandingOffset
        : line - kStepperLineClearancePx;

    final target = (controller.offset + currentTop - targetTop).clamp(
      controller.offset,
      controller.position.maxScrollExtent,
    );
    controller.animateTo(
      target,
      duration: _kStepAnimationDuration,
      curve: _kStepAnimationCurve,
    );
  }

  /// Deferred to a post-frame callback: a scroll position change (like a
  /// build) fires before the render tree's own layout pass has applied it —
  /// reading item geometry synchronously here would see the previous
  /// frame's positions.
  void _onScroll() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _updateFocalPost();
    });
  }

  /// Scans the currently-attached items (in list order) for their position
  /// relative to the viewport and publishes the one the reading line rule
  /// picks out. Run after every scroll notification and once per build so a
  /// scroll gesture, initial layout, and a loadMore-grown list are all
  /// covered without requiring an actual drag.
  void _updateFocalPost() {
    final viewportBox =
        _viewportKey.currentContext?.findRenderObject() as RenderBox?;
    if (viewportBox == null || !viewportBox.attached) return;
    if (!widget.scrollController.hasClients) return;

    final items = <PostItemGeometry>[];
    for (final post in widget.posts) {
      final itemBox =
          _itemKeys[post.id]?.currentContext?.findRenderObject() as RenderBox?;
      if (itemBox == null || !itemBox.attached) continue;
      final top = itemBox.localToGlobal(Offset.zero, ancestor: viewportBox).dy;
      items.add((postId: post.id, top: top, height: itemBox.size.height));
    }

    final focalId = computeFocalPostId(
      items: items,
      viewportHeight: viewportBox.size.height,
      lineFraction: kFocalLineFraction,
      scrollOffset: widget.scrollController.offset,
      restScrollTolerance: kFocalRestScrollTolerancePx,
    );
    ref.read(focalPostProvider.notifier).publish(focalId);
  }

  @override
  Widget build(BuildContext context) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _updateFocalPost();
    });

    // A one-shot bid from the ∨ stepper (cluster_panel.dart) — cleared here
    // regardless of outcome so a stale/unresolvable id (e.g. a post that
    // dropped out of the list between the tap and this rebuild) can never
    // wedge the provider non-null.
    ref.listen(focalPostProvider.select((s) => s.requestedStep), (
      _,
      requested,
    ) {
      if (requested == null) return;
      ref.read(focalPostProvider.notifier).clearStepRequest();
      _stepTo(requested);
    });

    final itemCount = widget.posts.length + (widget.hasMore ? 1 : 0);
    return ListView.separated(
      key: _viewportKey,
      controller: widget.scrollController,
      physics: widget.physics,
      padding: widget.padding,
      itemCount: itemCount,
      separatorBuilder: (_, _) => const Divider(height: _kDividerHeight),
      itemBuilder: (context, index) {
        if (index >= widget.posts.length) {
          return _LoadMoreRow(
            loading: widget.isLoadingMore,
            onTap: widget.onLoadMore ?? () {},
          );
        }
        final post = widget.posts[index];
        return PostListItem(
          key: _keyFor(post.id),
          post: post,
          onTap: () => widget.onTap(index),
          onDeleted: widget.onPostDeleted,
          onEdited: widget.onPostEdited,
          onAuthorTap: widget.onAuthorTap,
        );
      },
    );
  }
}

/// The list's own trailing row while more members remain unloaded — rendered
/// only via [PostList.hasMore], so it's reachable by scrolling (or stepping)
/// to the end of what's already loaded, not a permanent panel-bottom
/// fixture. Manual tap only: no auto-load, by design.
class _LoadMoreRow extends StatelessWidget {
  const _LoadMoreRow({required this.loading, required this.onTap});
  final bool loading;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 12),
    child: loading
        ? const SizedBox(
            height: 36,
            child: Center(
              child: SizedBox.square(
                dimension: 20,
                child: CircularProgressIndicator(strokeWidth: 2),
              ),
            ),
          )
        : TextButton(onPressed: onTap, child: const Text('Load more')),
  );
}
