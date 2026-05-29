import 'package:flutter/material.dart';

import '../../models/post.dart';
import 'card_stack.dart';
import 'post_list.dart';

enum _PanelMode { list, card }

class PostPanel extends StatefulWidget {
  const PostPanel({
    super.key,
    required this.posts,
    required this.onDismiss,
    required this.onCentreOnCell,
    required this.onCentreOnPost,
  });

  final List<Post> posts;
  final VoidCallback onDismiss;
  final VoidCallback onCentreOnCell;
  final void Function(Post post) onCentreOnPost;

  @override
  State<PostPanel> createState() => _PostPanelState();
}

class _PostPanelState extends State<PostPanel> {
  _PanelMode _mode = _PanelMode.list;
  int _cardIndex = 0;
  final _scrollController = ScrollController();
  final _stackController = CardStackController();

  static const _estimatedItemHeight = 72.0;

  @override
  void dispose() {
    _scrollController.dispose();
    super.dispose();
  }

  void _openCard(int index) {
    setState(() {
      _mode = _PanelMode.card;
      _cardIndex = index;
    });
    widget.onCentreOnPost(widget.posts[index]);
  }

  void _backToList() {
    setState(() => _mode = _PanelMode.list);
    widget.onCentreOnCell();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_scrollController.hasClients) {
        _scrollController.jumpTo(
          (_cardIndex * _estimatedItemHeight)
              .clamp(0, _scrollController.position.maxScrollExtent),
        );
      }
    });
  }

  void _onCardChanged(int index) {
    setState(() => _cardIndex = index);
    widget.onCentreOnPost(widget.posts[index]);
  }

  @override
  Widget build(BuildContext context) {
    return ColoredBox(
      color: Theme.of(context).colorScheme.surface,
      child: Column(
      children: [
        _Header(
          mode: _mode,
          postCount: widget.posts.length,
          cardIndex: _cardIndex,
          onBackToList: _backToList,
          onDismiss: widget.onDismiss,
        ),
        Expanded(
          child: _mode == _PanelMode.list
              ? GestureDetector(
                  onVerticalDragEnd: (details) {
                    if (details.primaryVelocity != null &&
                        details.primaryVelocity! > 0) {
                      widget.onDismiss();
                    }
                  },
                  child: PostList(
                    posts: widget.posts,
                    scrollController: _scrollController,
                    onTap: _openCard,
                  ),
                )
              : CardStack(
                  posts: widget.posts,
                  controller: _stackController,
                  initialIndex: _cardIndex,
                  onDismiss: _backToList,
                  onCardChanged: _onCardChanged,
                ),
        ),
      ],
      ),
    );
  }
}

class _Header extends StatelessWidget {
  const _Header({
    required this.mode,
    required this.postCount,
    required this.cardIndex,
    required this.onBackToList,
    required this.onDismiss,
  });

  final _PanelMode mode;
  final int postCount;
  final int cardIndex;
  final VoidCallback onBackToList;
  final VoidCallback onDismiss;

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        if (mode == _PanelMode.card)
          IconButton(
            icon: const Icon(Icons.list),
            onPressed: onBackToList,
          )
        else
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: Text('$postCount posts',
                style: const TextStyle(fontWeight: FontWeight.bold)),
          ),
        const Spacer(),
        if (mode == _PanelMode.card)
          Text('${cardIndex + 1} / $postCount'),
        const Spacer(),
        IconButton(
          icon: const Icon(Icons.close),
          onPressed: onDismiss,
        ),
      ],
    );
  }
}
