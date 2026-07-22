import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:geo_social/core/models/post.dart';
import 'package:geo_social/core/models/post_stats.dart';
import 'package:geo_social/features/profile/drafts_provider.dart';
import 'package:geo_social/features/profile/me_posts_provider.dart';
import 'package:geo_social/core/stats/post_stats_provider.dart';

import '../../support/fixtures.dart';

class _FakeDraftsApi implements DraftsApi {
  _FakeDraftsApi({required List<Post> drafts}) : _drafts = drafts;

  final List<Post> _drafts;

  @override
  Future<(List<Post>, Map<String, PostStats>)> getDrafts() async =>
      (_drafts, <String, PostStats>{});

  @override
  Future<String> publishPost(String id) async => id;

  @override
  Future<void> deletePost(String id) async {}
}

class _FailingDeleteDraftsApi implements DraftsApi {
  _FailingDeleteDraftsApi({required List<Post> drafts}) : _drafts = drafts;

  final List<Post> _drafts;

  @override
  Future<(List<Post>, Map<String, PostStats>)> getDrafts() async =>
      (_drafts, <String, PostStats>{});

  @override
  Future<String> publishPost(String id) async => id;

  @override
  Future<void> deletePost(String id) async => throw Exception('server error');
}

ProviderContainer _containerWith(_FakeDraftsApi api) =>
    ProviderContainer(overrides: [draftsApiProvider.overrideWithValue(api)]);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => FlutterSecureStorage.setMockInitialValues({}));

  group('draftsProvider', () {
    group('given a successful load', () {
      test('build loads drafts into state', () async {
        final drafts = [buildPost(id: 'd1'), buildPost(id: 'd2')];
        final container = _containerWith(_FakeDraftsApi(drafts: drafts));
        addTearDown(container.dispose);

        final posts = await container.read(draftsProvider.future);

        expect(posts.map((p) => p.id), ['d1', 'd2']);
      });

      test('build seeds postStatsProvider for each draft', () async {
        final container = ProviderContainer(
          overrides: [
            draftsApiProvider.overrideWith((_) => _FakeDraftsApiWithStats()),
          ],
        );
        addTearDown(container.dispose);

        await container.read(draftsProvider.future);

        expect(container.read(postStatsProvider('d1'))?.upvotes, 5);
      });
    });

    group('given publish is called', () {
      test('publish removes the draft from state', () async {
        final drafts = [buildPost(id: 'd1'), buildPost(id: 'd2')];
        final container = _containerWith(_FakeDraftsApi(drafts: drafts));
        addTearDown(container.dispose);

        await container.read(draftsProvider.future);
        await container.read(draftsProvider.notifier).publish('d1');

        final posts = container.read(draftsProvider).value!;
        expect(posts.map((p) => p.id), ['d2']);
      });

      test('publish invalidates mePostsProvider', () async {
        final drafts = [buildPost(id: 'd1')];
        final container = ProviderContainer(
          overrides: [
            draftsApiProvider.overrideWithValue(_FakeDraftsApi(drafts: drafts)),
            // mePostsProvider needs a seam too so it doesn't call Dio
            mePostsApiProvider.overrideWithValue(_FakeMePostsApi()),
          ],
        );
        addTearDown(container.dispose);

        // Prime mePostsProvider so invalidation is detectable
        await container.read(mePostsProvider.future);
        final beforeState = container.read(mePostsProvider);

        await container.read(draftsProvider.future);
        await container.read(draftsProvider.notifier).publish('d1');

        // After invalidation, mePostsProvider should be in loading state
        final afterState = container.read(mePostsProvider);
        expect(identical(beforeState, afterState), false);
      });
    });

    group('given removeDraft is called', () {
      test('removeDraft removes the draft from state', () async {
        final drafts = [buildPost(id: 'd1'), buildPost(id: 'd2')];
        final container = _containerWith(_FakeDraftsApi(drafts: drafts));
        addTearDown(container.dispose);

        await container.read(draftsProvider.future);
        container.read(draftsProvider.notifier).removeDraft('d1');

        final posts = container.read(draftsProvider).value!;
        expect(posts.map((p) => p.id), ['d2']);
      });
    });

    group('given delete is called', () {
      test('delete removes the draft from state on success', () async {
        final drafts = [buildPost(id: 'd1'), buildPost(id: 'd2')];
        final container = _containerWith(_FakeDraftsApi(drafts: drafts));
        addTearDown(container.dispose);

        await container.read(draftsProvider.future);
        await container.read(draftsProvider.notifier).delete('d1');

        final posts = container.read(draftsProvider).value!;
        expect(posts.map((p) => p.id), ['d2']);
      });

      test('delete leaves state unchanged if the API throws', () async {
        final drafts = [buildPost(id: 'd1'), buildPost(id: 'd2')];
        final container = ProviderContainer(
          overrides: [
            draftsApiProvider.overrideWithValue(
              _FailingDeleteDraftsApi(drafts: drafts),
            ),
          ],
        );
        addTearDown(container.dispose);

        await container.read(draftsProvider.future);
        await expectLater(
          container.read(draftsProvider.notifier).delete('d1'),
          throwsException,
        );

        final posts = container.read(draftsProvider).value!;
        expect(posts.map((p) => p.id), ['d1', 'd2']);
      });
    });
  });
}

// Returns stats so the seeding test can verify them.
class _FakeDraftsApiWithStats implements DraftsApi {
  @override
  Future<(List<Post>, Map<String, PostStats>)> getDrafts() async => (
    [buildPost(id: 'd1')],
    {'d1': PostStats(postId: 'd1', upvotes: 5, downvotes: 0, commentCount: 0)},
  );

  @override
  Future<String> publishPost(String id) async => id;

  @override
  Future<void> deletePost(String id) async {}
}

class _FakeMePostsApi implements MePostsApi {
  @override
  Future<(List<Post>, Map<String, PostStats>)> getMyPosts() async =>
      (<Post>[], <String, PostStats>{});
}
