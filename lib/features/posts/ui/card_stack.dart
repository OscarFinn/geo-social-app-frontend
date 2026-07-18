import 'package:flutter/material.dart';
import 'package:geo_social/core/models/post.dart';
import './post_card.dart';

export './post_card.dart' show PostDetailMode;

class CardStackController {
  _CardStackState? _state;

  void next() => _state?._next();
  void previous() => _state?._previous();
}

class CardStack extends StatefulWidget {
  const CardStack({
    super.key,
    required this.posts,
    required this.controller,
    this.onCardChanged,
    this.onPostDeleted,
    this.onPostEdited,
    this.onAuthorTap,
    this.scrollController,
    this.physics,
    this.initialIndex = 0,
    this.mode = PostDetailMode.content,
    this.onModeChanged,
  });

  final List<Post> posts;
  final CardStackController controller;
  final int initialIndex;
  final void Function(int index)? onCardChanged;
  final void Function(String postId)? onPostDeleted;
  final void Function(Post post)? onPostEdited;
  final void Function(String userId)? onAuthorTap;

  /// Sheet controller for the scroll-edge handoff, attached to the visible
  /// card's body only — a controller must never hold two scroll positions,
  /// and the fan-out cards behind the top one are decorative and empty.
  final ScrollController? scrollController;
  final ScrollPhysics? physics;

  /// Medium's active mode, threaded straight through to [PostCard] — a
  /// controlled prop CardStack holds no state of its own for, so paging
  /// (which mounts a fresh [PostCard] per card id) never resets it. Owned by
  /// whatever hosts the stack (docs/ux-guidelines.md §3 paging session).
  final PostDetailMode mode;
  final ValueChanged<PostDetailMode>? onModeChanged;

  @override
  State<CardStack> createState() => _CardStackState();
}

class _CardStackState extends State<CardStack> {
  late int _index;

  @override
  void initState() {
    super.initState();
    _index = widget.initialIndex;
    widget.controller._state = this;
  }

  @override
  void didUpdateWidget(CardStack old) {
    super.didUpdateWidget(old);
    if (_index >= widget.posts.length && widget.posts.isNotEmpty) {
      _index = widget.posts.length - 1;
    }
  }

  @override
  void dispose() {
    widget.controller._state = null;
    super.dispose();
  }

  void _next() {
    if (_index < widget.posts.length - 1) {
      setState(() => _index++);
      widget.onCardChanged?.call(_index);
    }
  }

  void _previous() {
    if (_index > 0) {
      setState(() => _index--);
      widget.onCardChanged?.call(_index);
    }
  }

  @override
  Widget build(BuildContext context) {
    // Horizontal paging only: vertical drags belong to the card body's
    // scrollable, which hands top-edge drags to the enclosing sheet.
    return GestureDetector(
      onHorizontalDragEnd: (details) {
        if (details.primaryVelocity != null) {
          if (details.primaryVelocity! < 0) _next();
          if (details.primaryVelocity! > 0) _previous();
        }
      },
      child: _CardStackLayout(
        posts: widget.posts,
        index: _index,
        onPostDeleted: widget.onPostDeleted,
        onPostEdited: widget.onPostEdited,
        onAuthorTap: widget.onAuthorTap,
        scrollController: widget.scrollController,
        physics: widget.physics,
        mode: widget.mode,
        onModeChanged: widget.onModeChanged,
      ),
    );
  }
}

class _CardStackLayout extends StatelessWidget {
  const _CardStackLayout({
    required this.posts,
    required this.index,
    this.onPostDeleted,
    this.onPostEdited,
    this.onAuthorTap,
    this.scrollController,
    this.physics,
    this.mode = PostDetailMode.content,
    this.onModeChanged,
  });

  final List<Post> posts;
  final int index;
  final void Function(String postId)? onPostDeleted;
  final void Function(Post post)? onPostEdited;
  final void Function(String userId)? onAuthorTap;
  final ScrollController? scrollController;
  final ScrollPhysics? physics;
  final PostDetailMode mode;
  final ValueChanged<PostDetailMode>? onModeChanged;

  @override
  Widget build(BuildContext context) {
    final remaining = posts.length - index - 1;

    return Stack(
      children: [
        if (remaining >= 2)
          _fanCard(offset: const Offset(6, 6)),
        if (remaining >= 1)
          _fanCard(offset: const Offset(3, 3)),
        Card(
          margin: EdgeInsets.zero,
          child: PostCard(
            // Keyed by post id so paging mounts a fresh State rather than
            // updating the outgoing one — the content detent's per-card view
            // state (fullscreen toggle, tap-reveal) resets on paging because
            // of this, not because PostCard resets it itself.
            key: ValueKey(posts[index].id),
            post: posts[index],
            onDeleted: onPostDeleted,
            onEdited: onPostEdited,
            onAuthorTap: onAuthorTap,
            scrollController: scrollController,
            physics: physics,
            mode: mode,
            onModeChanged: onModeChanged,
          ),
        ),
      ],
    );
  }

  Widget _fanCard({required Offset offset}) => Transform.translate(
        offset: offset,
        child: const Card(margin: EdgeInsets.zero, child: SizedBox.expand()),
      );
}
