import 'package:flutter_riverpod/flutter_riverpod.dart';

import './me_api.dart' as me_api;
// seam: profile→posts — restore/permanent-delete are posts vocabulary.
import '../posts/posts_api.dart' as posts_api;
import './deleted_post_summary.dart';
import './me_posts_provider.dart';

abstract class MeDeletedPostsApi {
  Future<List<DeletedPostSummary>> getDeletedPosts();
  Future<void> restorePost(String id);
  Future<void> permanentDeletePost(String id);
}

class _HttpMeDeletedPostsApi implements MeDeletedPostsApi {
  @override
  Future<List<DeletedPostSummary>> getDeletedPosts() =>
      me_api.getDeletedPosts();

  @override
  Future<void> restorePost(String id) => posts_api.restorePost(id);

  @override
  Future<void> permanentDeletePost(String id) =>
      posts_api.permanentDeletePost(id);
}

final meDeletedPostsApiProvider = Provider<MeDeletedPostsApi>(
  (ref) => _HttpMeDeletedPostsApi(),
  name: 'meDeletedPostsApi',
);

class MeDeletedPostsNotifier extends AsyncNotifier<List<DeletedPostSummary>> {
  @override
  Future<List<DeletedPostSummary>> build() =>
      ref.read(meDeletedPostsApiProvider).getDeletedPosts();

  Future<void> restore(String id) async {
    await ref.read(meDeletedPostsApiProvider).restorePost(id);
    _remove(id);
    ref.invalidate(mePostsProvider);
  }

  Future<void> permanentDelete(String id) async {
    await ref.read(meDeletedPostsApiProvider).permanentDeletePost(id);
    _remove(id);
  }

  void _remove(String id) {
    final current = state.value;
    if (current == null) return;
    state = AsyncValue.data(current.where((p) => p.id != id).toList());
  }
}

final meDeletedPostsProvider =
    AsyncNotifierProvider.autoDispose<
      MeDeletedPostsNotifier,
      List<DeletedPostSummary>
    >(MeDeletedPostsNotifier.new, name: 'meDeletedPosts');
