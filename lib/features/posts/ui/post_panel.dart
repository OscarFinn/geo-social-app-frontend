import 'package:flutter/material.dart';

import 'package:geo_social/core/models/post.dart';
import 'post_list.dart';

/// A cluster's member posts as a scrollable list. Opening one is a
/// navigational decision the caller owns — see [onTap]. Stack semantics
/// (dismiss/back) belong to the enclosing panel's floating chrome
/// (docs/ux-guidelines.md §6) — this widget renders content only.
class PostPanel extends StatefulWidget {
  const PostPanel({
    super.key,
    required this.posts,
    required this.onTap,
    this.onPostDeleted,
    this.onPostEdited,
    this.onAuthorTap,
    this.sectionHeader,
    this.scrollController,
    this.topPadding = 0,
  });

  final List<Post> posts;

  /// Fires with the tapped item's index — the caller decides what opening a
  /// post means (pushing a detail panel entry).
  final void Function(int index) onTap;

  final void Function(String postId)? onPostDeleted;
  final void Function(Post post)? onPostEdited;
  final void Function(String userId)? onAuthorTap;
  final Widget? sectionHeader;

  /// The enclosing sheet's controller (scroll-edge handoff): dragging the
  /// list at its top edge moves the sheet. Null when the panel is not hosted
  /// in a sheet.
  final ScrollController? scrollController;

  /// Leading space above the list (or the empty-state placeholder), so
  /// content can clear a host's floating chrome (docs/ux-guidelines.md §6)
  /// instead of starting flush under it.
  final double topPadding;

  @override
  State<PostPanel> createState() => _PostPanelState();
}

class _PostPanelState extends State<PostPanel> {
  final _fallbackController = ScrollController();

  ScrollController get _scrollController =>
      widget.scrollController ?? _fallbackController;

  @override
  void dispose() {
    _fallbackController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return ColoredBox(
      color: Theme.of(context).colorScheme.surface,
      child: Column(
        children: [
          if (widget.sectionHeader != null) ...[
            widget.sectionHeader!,
            const Divider(height: 1),
          ],
          Expanded(
            child: widget.posts.isEmpty
                // Even the empty state is a scrollable so the sheet stays
                // draggable through the scroll-edge handoff.
                ? CustomScrollView(
                    controller: _scrollController,
                    physics: const AlwaysScrollableScrollPhysics(),
                    slivers: [
                      SliverPadding(
                        padding: EdgeInsets.only(top: widget.topPadding),
                        sliver: const SliverFillRemaining(
                          hasScrollBody: false,
                          child: Center(child: Text('No posts here')),
                        ),
                      ),
                    ],
                  )
                : Padding(
                    padding: EdgeInsets.only(top: widget.topPadding),
                    child: PostList(
                      posts: widget.posts,
                      scrollController: _scrollController,
                      physics: const AlwaysScrollableScrollPhysics(),
                      onTap: widget.onTap,
                      onPostDeleted: widget.onPostDeleted,
                      onPostEdited: widget.onPostEdited,
                      onAuthorTap: widget.onAuthorTap,
                    ),
                  ),
          ),
        ],
      ),
    );
  }
}
