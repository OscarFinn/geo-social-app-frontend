import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:geo_social/features/profile/deleted_post_summary.dart';
import 'package:geo_social/core/models/post.dart';
import 'package:geo_social/core/models/post_stats.dart';
import 'package:geo_social/features/profile/deleted_posts_provider.dart';
import 'package:geo_social/features/profile/me_posts_provider.dart';

import '../../support/fixtures.dart';

class _FakeDeletedPostsApi implements DeletedPostsApi {
  _FakeDeletedPostsApi({required List<DeletedPostSummary> posts})
    : _posts = posts;

  final List<DeletedPostSummary> _posts;
  final List<String> restoredIds = [];
  final List<String> permanentlyDeletedIds = [];

  @override
  Future<List<DeletedPostSummary>> getDeletedPosts() async => _posts;

  @override
  Future<void> restorePost(String id) async => restoredIds.add(id);

  @override
  Future<void> permanentDeletePost(String id) async =>
      permanentlyDeletedIds.add(id);
}

class _FakeMePostsApi implements MePostsApi {
  @override
  Future<(List<Post>, Map<String, PostStats>)> getMyPosts() async =>
      (<Post>[], <String, PostStats>{});
}

ProviderContainer _containerWith(_FakeDeletedPostsApi api) => ProviderContainer(
  overrides: [deletedPostsApiProvider.overrideWithValue(api)],
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => FlutterSecureStorage.setMockInitialValues({}));

  group('deletedPostsProvider', () {
    group('given a successful load', () {
      test('build loads deleted posts into state', () async {
        final posts = [
          buildDeletedPostSummary(id: 'p1'),
          buildDeletedPostSummary(id: 'p2'),
        ];
        final container = _containerWith(_FakeDeletedPostsApi(posts: posts));
        addTearDown(container.dispose);

        final result = await container.read(deletedPostsProvider.future);

        expect(result.map((p) => p.id), ['p1', 'p2']);
      });
    });

    group('given restore is called', () {
      test('restore calls the api and removes the post from state', () async {
        final api = _FakeDeletedPostsApi(
          posts: [
            buildDeletedPostSummary(id: 'p1'),
            buildDeletedPostSummary(id: 'p2'),
          ],
        );
        final container = _containerWith(api);
        addTearDown(container.dispose);

        await container.read(deletedPostsProvider.future);
        await container.read(deletedPostsProvider.notifier).restore('p1');

        expect(api.restoredIds, ['p1']);
        final posts = container.read(deletedPostsProvider).value!;
        expect(posts.map((p) => p.id), ['p2']);
      });

      test('restore invalidates mePostsProvider', () async {
        final container = ProviderContainer(
          overrides: [
            deletedPostsApiProvider.overrideWithValue(
              _FakeDeletedPostsApi(posts: [buildDeletedPostSummary(id: 'p1')]),
            ),
            mePostsApiProvider.overrideWithValue(_FakeMePostsApi()),
          ],
        );
        addTearDown(container.dispose);

        await container.read(mePostsProvider.future);
        final beforeState = container.read(mePostsProvider);

        await container.read(deletedPostsProvider.future);
        await container.read(deletedPostsProvider.notifier).restore('p1');

        final afterState = container.read(mePostsProvider);
        expect(identical(beforeState, afterState), false);
      });
    });

    group('given permanentDelete is called', () {
      test(
        'permanentDelete calls the api and removes the post from state',
        () async {
          final api = _FakeDeletedPostsApi(
            posts: [
              buildDeletedPostSummary(id: 'p1'),
              buildDeletedPostSummary(id: 'p2'),
            ],
          );
          final container = _containerWith(api);
          addTearDown(container.dispose);

          await container.read(deletedPostsProvider.future);
          await container
              .read(deletedPostsProvider.notifier)
              .permanentDelete('p1');

          expect(api.permanentlyDeletedIds, ['p1']);
          final posts = container.read(deletedPostsProvider).value!;
          expect(posts.map((p) => p.id), ['p2']);
        },
      );
    });
  });
}
