import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../api/me_api.dart' as me_api;
import '../../api/posts_api.dart' as posts_api;
import '../../models/deleted_post_summary.dart';
import 'me_posts_provider.dart';

abstract class DeletedPostsApi {
  Future<List<DeletedPostSummary>> getDeletedPosts();
  Future<void> restorePost(String id);
  Future<void> permanentDeletePost(String id);
}

class _HttpDeletedPostsApi implements DeletedPostsApi {
  @override
  Future<List<DeletedPostSummary>> getDeletedPosts() =>
      me_api.getDeletedPosts();

  @override
  Future<void> restorePost(String id) => posts_api.restorePost(id);

  @override
  Future<void> permanentDeletePost(String id) =>
      posts_api.permanentDeletePost(id);
}

final deletedPostsApiProvider = Provider<DeletedPostsApi>(
  (ref) => _HttpDeletedPostsApi(),
  name: 'deletedPostsApi',
);

class DeletedPostsNotifier
    extends AsyncNotifier<List<DeletedPostSummary>> {
  @override
  Future<List<DeletedPostSummary>> build() =>
      ref.read(deletedPostsApiProvider).getDeletedPosts();

  Future<void> restore(String id) async {
    await ref.read(deletedPostsApiProvider).restorePost(id);
    _remove(id);
    ref.invalidate(mePostsProvider);
  }

  Future<void> permanentDelete(String id) async {
    await ref.read(deletedPostsApiProvider).permanentDeletePost(id);
    _remove(id);
  }

  void _remove(String id) {
    final current = state.value;
    if (current == null) return;
    state = AsyncValue.data(current.where((p) => p.id != id).toList());
  }
}

final deletedPostsProvider = AsyncNotifierProvider.autoDispose<
    DeletedPostsNotifier, List<DeletedPostSummary>>(
  DeletedPostsNotifier.new,
  name: 'deletedPosts',
);
