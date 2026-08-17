import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:geo_social/core/models/post.dart';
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
    // No drill list showing once this unmounts (drill closed, or a detail
    // panel covered it) — the signal must not point at a post nothing is
    // rendering as focal any more. Deferred a tick: Riverpod forbids
    // notifying providers synchronously from dispose (elements are torn
    // down inside Flutter's own build/finalize pass) — a fresh PostList
    // mounting in the same frame still publishes its own focal id right
    // after, since that happens on the next post-frame callback. Guarded:
    // the container itself can be gone by the time this runs (app/test
    // teardown racing the deferred clear), in which case there is nothing
    // left to clear.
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

    final top = widget.padding.resolve(TextDirection.ltr).top;
    final estimated = top + index * (_kEstimatedItemExtent + _kDividerHeight);
    controller.jumpTo(
      estimated.clamp(0.0, controller.position.maxScrollExtent),
    );
  }

  // Deferred to a post-frame callback: a scroll position change (like a
  // build) fires before the render tree's own layout pass has applied it —
  // reading item geometry synchronously here would see the previous frame's
  // positions.
  void _onScroll() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _updateFocalPost();
    });
  }

  // Scans the currently-attached items (in list order) for their position
  // relative to the viewport and publishes the topmost unoccluded one. Run
  // after every scroll notification and once per build (see build() below)
  // so a scroll gesture, initial layout, and a loadMore-grown list are all
  // covered without requiring an actual drag.
  void _updateFocalPost() {
    final viewportBox =
        _viewportKey.currentContext?.findRenderObject() as RenderBox?;
    if (viewportBox == null || !viewportBox.attached) return;

    final items = <PostItemGeometry>[];
    for (final post in widget.posts) {
      final itemBox =
          _itemKeys[post.id]?.currentContext?.findRenderObject()
              as RenderBox?;
      if (itemBox == null || !itemBox.attached) continue;
      final top = itemBox
          .localToGlobal(Offset.zero, ancestor: viewportBox)
          .dy;
      items.add((postId: post.id, top: top, height: itemBox.size.height));
    }

    final focalId = computeFocalPostId(
      items: items,
      occlusionThreshold: kFocalOcclusionFraction,
    );
    ref.read(focalPostProvider.notifier).publish(focalId);
  }

  @override
  Widget build(BuildContext context) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _updateFocalPost();
    });

    return ListView.separated(
      key: _viewportKey,
      controller: widget.scrollController,
      physics: widget.physics,
      padding: widget.padding,
      itemCount: widget.posts.length,
      separatorBuilder: (_, _) => const Divider(height: _kDividerHeight),
      itemBuilder: (context, index) {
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
