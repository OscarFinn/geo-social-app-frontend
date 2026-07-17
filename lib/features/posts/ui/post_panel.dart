import 'package:flutter/material.dart';

import 'package:geo_social/core/models/post.dart';
import 'card_stack.dart';
import 'post_list.dart';

enum _PanelMode { list, card }

class PostPanel extends StatefulWidget {
  const PostPanel({
    super.key,
    required this.posts,
    required this.onDismiss,
    required this.onReturnToDefault,
    required this.onCentreOnPost,
    this.onBack,
    this.onPostDeleted,
    this.onPostEdited,
    this.onAuthorTap,
    this.sectionHeader,
    this.startInCardView = false,
    this.scrollController,
  });

  final List<Post> posts;
  final VoidCallback onDismiss;
  final VoidCallback onReturnToDefault;
  final void Function(Post post) onCentreOnPost;

  /// Pops one level of the panel stack — the stack-back affordance (rendered
  /// as [Icons.arrow_back]), distinct from the list⇄card toggle's own
  /// back-to-list button. Null hides it (depth doesn't warrant a back arrow).
  final VoidCallback? onBack;

  final void Function(String postId)? onPostDeleted;
  final void Function(Post post)? onPostEdited;
  final void Function(String userId)? onAuthorTap;
  final Widget? sectionHeader;

  // Open straight into the card view (used after creating a post, which lands
  // on the new post at index 0) instead of the default list view.
  final bool startInCardView;

  /// The enclosing sheet's controller (scroll-edge handoff): whichever mode is
  /// visible drives its scrollable with it, so dragging content at its top
  /// edge moves the sheet. Null when the panel is not hosted in a sheet.
  final ScrollController? scrollController;

  @override
  State<PostPanel> createState() => _PostPanelState();
}

class _PostPanelState extends State<PostPanel> {
  late _PanelMode _mode =
      widget.startInCardView ? _PanelMode.card : _PanelMode.list;
  int _cardIndex = 0;
  final _fallbackController = ScrollController();
  final _stackController = CardStackController();

  static const _kEstimatedItemHeight = 72.0;

  /// List and card modes swap in the tree, so sharing one controller between
  /// them never double-attaches it.
  ScrollController get _scrollController =>
      widget.scrollController ?? _fallbackController;

  @override
  void didUpdateWidget(PostPanel old) {
    super.didUpdateWidget(old);
    if (widget.posts.length < old.posts.length) {
      if (widget.posts.isEmpty) {
        _mode = _PanelMode.list;
      } else {
        _cardIndex = _cardIndex.clamp(0, widget.posts.length - 1);
      }
    }
  }

  @override
  void dispose() {
    _fallbackController.dispose();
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
          (_cardIndex * _kEstimatedItemHeight)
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
            onBack: widget.onBack,
          ),
          if (widget.sectionHeader != null) ...[
            widget.sectionHeader!,
            const Divider(height: 1),
          ],
          Expanded(
            child: _mode == _PanelMode.list
                ? widget.posts.isEmpty
                    // Even the empty state is a scrollable so the sheet stays
                    // draggable through the scroll-edge handoff.
                    ? CustomScrollView(
                        controller: _scrollController,
                        physics: const AlwaysScrollableScrollPhysics(),
                        slivers: const [
                          SliverFillRemaining(
                            hasScrollBody: false,
                            child: Center(child: Text('No posts here')),
                          ),
                        ],
                      )
                    : PostList(
                        posts: widget.posts,
                        scrollController: _scrollController,
                        physics: const AlwaysScrollableScrollPhysics(),
                        onTap: _openCard,
                        onPostDeleted: widget.onPostDeleted,
                        onPostEdited: widget.onPostEdited,
                        onAuthorTap: widget.onAuthorTap,
                      )
                : CardStack(
                    posts: widget.posts,
                    controller: _stackController,
                    initialIndex: _cardIndex,
                    onCardChanged: _onCardChanged,
                    onPostDeleted: widget.onPostDeleted,
                    onPostEdited: widget.onPostEdited,
                    onAuthorTap: widget.onAuthorTap,
                    scrollController: _scrollController,
                    physics: const AlwaysScrollableScrollPhysics(),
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
    this.onBack,
  });

  final _PanelMode mode;
  final int cardIndex;
  final int total;
  final VoidCallback onBackToList;
  final VoidCallback onDismiss;
  final VoidCallback? onBack;

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        // No list to return to when there's a single post (e.g. a lone post or
        // the post-publish landing), so the list button and counter are hidden.
        // That leading slot is then free for the stack-back arrow, when shown.
        if (mode == _PanelMode.card && total > 1)
          IconButton(
            icon: const Icon(Icons.list),
            onPressed: onBackToList,
          )
        else if (onBack != null)
          IconButton(
            icon: const Icon(Icons.arrow_back),
            onPressed: onBack,
          )
        else
          const SizedBox(width: 48),
        const Spacer(),
        if (mode == _PanelMode.card && total > 1)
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
