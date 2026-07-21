import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:geo_social/core/models/post.dart';
import 'package:geo_social/core/models/post_stats.dart';
import 'package:geo_social/features/profile/me_posts_provider.dart';

import '../../support/fixtures.dart';

class _FakeMePostsApi implements MePostsApi {
  _FakeMePostsApi(this._posts);
  final List<Post> _posts;

  @override
  Future<(List<Post>, Map<String, PostStats>)> getMyPosts() async =>
      (_posts, <String, PostStats>{});
}

ProviderContainer _containerWith(List<Post> posts) => ProviderContainer(
  overrides: [mePostsApiProvider.overrideWithValue(_FakeMePostsApi(posts))],
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => FlutterSecureStorage.setMockInitialValues({}));

  group('mePostsProvider', () {
    group('given a post is removed', () {
      test('when removed, then it is gone from state', () async {
        final container = _containerWith([
          buildPost(id: '1'),
          buildPost(id: '2'),
        ]);
        addTearDown(container.dispose);

        await container.read(mePostsProvider.future);
        container.read(mePostsProvider.notifier).removePost('1');

        final posts = container.read(mePostsProvider).value!;
        expect(posts.map((p) => p.id), ['2']);
      });
    });

    group('given a post is updated', () {
      test('when updated, then the matching post is replaced', () async {
        final container = _containerWith([
          buildPost(id: '1'),
          buildPost(id: '2'),
        ]);
        addTearDown(container.dispose);

        await container.read(mePostsProvider.future);
        container
            .read(mePostsProvider.notifier)
            .updatePost(buildPost(id: '1', body: 'edited body'));

        final posts = container.read(mePostsProvider).value!;
        expect(posts[0].body, 'edited body');
        expect(posts[1].id, '2');
      });

      test('when updated, then sibling posts are the same instance', () async {
        final p2 = buildPost(id: '2');
        final container = _containerWith([buildPost(id: '1'), p2]);
        addTearDown(container.dispose);

        await container.read(mePostsProvider.future);
        container
            .read(mePostsProvider.notifier)
            .updatePost(buildPost(id: '1', body: 'edited'));

        final posts = container.read(mePostsProvider).value!;
        expect(identical(posts[1], p2), true);
      });

      test(
        'when updated with same instance, then state list is unchanged',
        () async {
          final container = _containerWith([buildPost(id: '1')]);
          addTearDown(container.dispose);

          await container.read(mePostsProvider.future);
          final before = container.read(mePostsProvider).value!;
          container.read(mePostsProvider.notifier).updatePost(before[0]);

          final after = container.read(mePostsProvider).value!;
          expect(identical(before, after), true);
        },
      );

      test(
        'when updated with unknown id, then state list is unchanged',
        () async {
          final container = _containerWith([buildPost(id: '1')]);
          addTearDown(container.dispose);

          await container.read(mePostsProvider.future);
          final before = container.read(mePostsProvider).value!;
          container
              .read(mePostsProvider.notifier)
              .updatePost(buildPost(id: 'unknown'));

          final after = container.read(mePostsProvider).value!;
          expect(identical(before, after), true);
        },
      );
    });
  });
}
