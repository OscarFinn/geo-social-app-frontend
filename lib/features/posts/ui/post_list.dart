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
  });

  final List<Post> posts;
  final ScrollController scrollController;
  final void Function(int index) onTap;
  final ScrollPhysics? physics;
  final void Function(String postId)? onPostDeleted;
  final void Function(Post post)? onPostEdited;
  final void Function(String userId)? onAuthorTap;

  @override
  Widget build(BuildContext context) {
    return ListView.separated(
      controller: scrollController,
      physics: physics,
      padding: EdgeInsets.zero,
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
