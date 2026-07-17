import 'package:flutter/material.dart';

import 'package:geo_social/core/models/post.dart';
import 'post_list.dart';

/// A cluster's member posts as a scrollable list. Opening one is a
/// navigational decision the caller owns — see [onTap].
class PostPanel extends StatefulWidget {
  const PostPanel({
    super.key,
    required this.posts,
    required this.onDismiss,
    required this.onTap,
    this.onBack,
    this.onPostDeleted,
    this.onPostEdited,
    this.onAuthorTap,
    this.sectionHeader,
    this.scrollController,
  });

  final List<Post> posts;
  final VoidCallback onDismiss;

  /// Fires with the tapped item's index — the caller decides what opening a
  /// post means (pushing a detail panel entry).
  final void Function(int index) onTap;

  /// Pops one level of the panel stack — the stack-back affordance (rendered
  /// as [Icons.arrow_back]). Null hides it (depth doesn't warrant a back
  /// arrow).
  final VoidCallback? onBack;

  final void Function(String postId)? onPostDeleted;
  final void Function(Post post)? onPostEdited;
  final void Function(String userId)? onAuthorTap;
  final Widget? sectionHeader;

  /// The enclosing sheet's controller (scroll-edge handoff): dragging the
  /// list at its top edge moves the sheet. Null when the panel is not hosted
  /// in a sheet.
  final ScrollController? scrollController;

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
          _PanelHeader(onDismiss: widget.onDismiss, onBack: widget.onBack),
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
                    onTap: widget.onTap,
                    onPostDeleted: widget.onPostDeleted,
                    onPostEdited: widget.onPostEdited,
                    onAuthorTap: widget.onAuthorTap,
                  ),
          ),
        ],
      ),
    );
  }
}

class _PanelHeader extends StatelessWidget {
  const _PanelHeader({required this.onDismiss, this.onBack});

  final VoidCallback onDismiss;
  final VoidCallback? onBack;

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        if (onBack != null)
          IconButton(icon: const Icon(Icons.arrow_back), onPressed: onBack)
        else
          const SizedBox(width: 48),
        const Spacer(),
        IconButton(icon: const Icon(Icons.close), onPressed: onDismiss),
      ],
    );
  }
}
