import 'package:flutter/material.dart';
import 'package:geo_social/core/models/post.dart';
import 'package:geo_social/widgets/posts/post_card.dart';

class CardStackController {
  _CardStackState? _state;

  void next() => _state?._next();
  void previous() => _state?._previous();
  void dismiss() => _state?._dismiss();
}

class CardStack extends StatefulWidget {
  const CardStack({
    super.key,
    required this.posts,
    required this.controller,
    required this.onDismiss,
    this.onCardChanged,
    this.onPostDeleted,
    this.onPostEdited,
    this.onAuthorTap,
    this.initialIndex = 0,
  });

  final List<Post> posts;
  final CardStackController controller;
  final int initialIndex;
  final VoidCallback onDismiss;
  final void Function(int index)? onCardChanged;
  final void Function(String postId)? onPostDeleted;
  final void Function(Post post)? onPostEdited;
  final void Function(String userId)? onAuthorTap;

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

  void _dismiss() => widget.onDismiss();

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onVerticalDragEnd: (details) {
        if (details.primaryVelocity != null && details.primaryVelocity! > 0) {
          _dismiss();
        }
      },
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
  });

  final List<Post> posts;
  final int index;
  final void Function(String postId)? onPostDeleted;
  final void Function(Post post)? onPostEdited;
  final void Function(String userId)? onAuthorTap;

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
            post: posts[index],
            onDeleted: onPostDeleted,
            onEdited: onPostEdited,
            onAuthorTap: onAuthorTap,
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
