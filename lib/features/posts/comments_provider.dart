import 'package:flutter_riverpod/flutter_riverpod.dart';

import './comments_api.dart' as comments_api;
import 'package:geo_social/core/models/comment.dart';
import 'package:geo_social/core/stats/post_stats_provider.dart';

abstract class CommentsApi {
  Future<List<Comment>> getComments(String postId);
  Future<String> addComment(String postId, String body);
  Future<void> deleteComment(String commentId);
}

class _HttpCommentsApi implements CommentsApi {
  @override
  Future<List<Comment>> getComments(String postId) =>
      comments_api.getComments(postId);

  @override
  Future<String> addComment(String postId, String body) =>
      comments_api.addComment(postId, body);

  @override
  Future<void> deleteComment(String commentId) =>
      comments_api.deleteComment(commentId);
}

final commentsApiProvider = Provider<CommentsApi>(
  (ref) => _HttpCommentsApi(),
  name: 'commentsApi',
);

class CommentsNotifier extends AsyncNotifier<List<Comment>> {
  CommentsNotifier(this._postId);
  final String _postId;

  static const _tempId = '_optimistic';

  @override
  Future<List<Comment>> build() =>
      ref.read(commentsApiProvider).getComments(_postId);

  Future<void> addComment(String body) async {
    final current = state.value ?? [];
    final optimistic = Comment(
      id: _tempId,
      postId: _postId,
      userId: '',
      username: '',
      body: body,
      createdAt: DateTime.now().toUtc(),
    );

    state = AsyncValue.data([optimistic, ...current]);
    _adjustCommentCount(1);

    try {
      final id = await ref.read(commentsApiProvider).addComment(_postId, body);
      final updated = state.value ?? [];
      state = AsyncValue.data([
        for (final c in updated)
          if (c.id == _tempId)
            Comment(
              id: id,
              postId: c.postId,
              userId: c.userId,
              username: c.username,
              body: c.body,
              createdAt: c.createdAt,
            )
          else
            c,
      ]);
    } catch (_) {
      state = AsyncValue.data(
        (state.value ?? []).where((c) => c.id != _tempId).toList(),
      );
      _adjustCommentCount(-1);
    }
  }

  Future<void> deleteComment(String commentId) async {
    final current = state.value ?? [];
    state = AsyncValue.data(current.where((c) => c.id != commentId).toList());
    _adjustCommentCount(-1);

    try {
      await ref.read(commentsApiProvider).deleteComment(commentId);
    } catch (_) {
      state = AsyncValue.data(current);
      _adjustCommentCount(1);
    }
  }

  void _adjustCommentCount(int delta) {
    final stats = ref.read(postStatsProvider(_postId));
    if (stats == null) return;
    ref
        .read(postStatsProvider(_postId).notifier)
        .seed(stats.copyWith(commentCount: stats.commentCount + delta));
  }
}

final commentsProvider =
    AsyncNotifierProvider.family<CommentsNotifier, List<Comment>, String>(
      (postId) => CommentsNotifier(postId),
      name: 'comments',
    );
