import 'package:flutter/material.dart';

import 'package:geo_social/core/models/post.dart';
import 'post_list_item.dart';

class PostList extends StatelessWidget {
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

  @override
  Widget build(BuildContext context) {
    return ListView.separated(
      controller: scrollController,
      physics: physics,
      padding: padding,
      itemCount: posts.length,
      separatorBuilder: (_, _) => const Divider(height: 1),
      itemBuilder: (context, index) => PostListItem(
        post: posts[index],
        onTap: () => onTap(index),
        onDeleted: onPostDeleted,
        onEdited: onPostEdited,
        onAuthorTap: onAuthorTap,
      ),
    );
  }
}
