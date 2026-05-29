import 'package:flutter/material.dart';

import '../../models/post.dart';
import 'card_stack.dart';
import 'post_list.dart';

enum _PanelMode { list, card }

class ContentPanel extends StatefulWidget {
  const ContentPanel({
    super.key,
    required this.posts,
    required this.onDismiss,
    required this.onReturnToDefault,
    required this.onCentreOnPost,
    this.sectionHeader,
  });

  final List<Post> posts;
  final VoidCallback onDismiss;
  final VoidCallback onReturnToDefault;
  final void Function(Post post) onCentreOnPost;
  final Widget? sectionHeader;

  @override
  State<ContentPanel> createState() => _ContentPanelState();
}

class _ContentPanelState extends State<ContentPanel> {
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
    widget.onReturnToDefault();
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
          _PanelHeader(
            mode: _mode,
            cardIndex: _cardIndex,
            total: widget.posts.length,
            onBackToList: _backToList,
            onDismiss: widget.onDismiss,
          ),
          if (widget.sectionHeader != null) ...[
            widget.sectionHeader!,
            const Divider(height: 1),
          ],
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

class _PanelHeader extends StatelessWidget {
  const _PanelHeader({
    required this.mode,
    required this.cardIndex,
    required this.total,
    required this.onBackToList,
    required this.onDismiss,
  });

  final _PanelMode mode;
  final int cardIndex;
  final int total;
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
          const SizedBox(width: 48),
        const Spacer(),
        if (mode == _PanelMode.card)
          Text('${cardIndex + 1} / $total'),
        const Spacer(),
        IconButton(
          icon: const Icon(Icons.close),
          onPressed: onDismiss,
        ),
      ],
    );
  }
}
