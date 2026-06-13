import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:geo_social/models/post.dart';
import 'package:geo_social/models/post_stats.dart';
import 'package:geo_social/providers/sources/cluster_posts_provider.dart';
import 'package:geo_social/providers/sources/post_stats_provider.dart';

import '../support/fixtures.dart';

class _FakeClusterPostsApi implements ClusterPostsApi {
  _FakeClusterPostsApi({required List<Post> posts, Map<String, PostStats>? stats})
      : _posts = posts,
        _stats = stats ?? {};

  final List<Post> _posts;
  final Map<String, PostStats> _stats;
  final List<({List<String> ids, double lat, double lng})> calls = [];

  @override
  Future<(List<Post>, Map<String, PostStats>)> getPostsByIds(
    List<String> ids, {
    required double lat,
    required double lng,
  }) async {
    calls.add((ids: ids, lat: lat, lng: lng));
    return (_posts, _stats);
  }
}

ProviderContainer _container(_FakeClusterPostsApi api) => ProviderContainer(
      overrides: [clusterPostsApiProvider.overrideWithValue(api)],
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => FlutterSecureStorage.setMockInitialValues({}));

  group('clusterPostsProvider', () {
    test('build returns empty list', () async {
      final container = _container(_FakeClusterPostsApi(posts: []));
      addTearDown(container.dispose);

      final posts = await container.read(clusterPostsProvider.future);

      expect(posts, isEmpty);
    });

    test('load fetches posts and updates state', () async {
      final p1 = buildPost(id: 'p1');
      final p2 = buildPost(id: 'p2');
      final api = _FakeClusterPostsApi(posts: [p1, p2]);
      final container = _container(api);
      addTearDown(container.dispose);

      await container.read(clusterPostsProvider.future);
      await container.read(clusterPostsProvider.notifier).load(
            ids: ['p1', 'p2'],
            lat: 51.5,
            lng: -0.1,
          );

      final posts = container.read(clusterPostsProvider).value!;
      expect(posts.map((p) => p.id), ['p1', 'p2']);
      expect(api.calls, hasLength(1));
      expect(api.calls.first.ids, ['p1', 'p2']);
    });

    test('load seeds postStatsProvider for each post', () async {
      final p1 = buildPost(id: 'p1');
      final stats = {
        'p1': PostStats(postId: 'p1', upvotes: 3, downvotes: 0, commentCount: 0),
      };
      final container = _container(_FakeClusterPostsApi(posts: [p1], stats: stats));
      addTearDown(container.dispose);

      await container.read(clusterPostsProvider.future);
      await container.read(clusterPostsProvider.notifier).load(
            ids: ['p1'],
            lat: 51.5,
            lng: -0.1,
          );

      expect(container.read(postStatsProvider('p1'))?.upvotes, 3);
    });

    test('load with empty ids skips the api call and clears state', () async {
      final api = _FakeClusterPostsApi(posts: [buildPost()]);
      final container = _container(api);
      addTearDown(container.dispose);

      await container.read(clusterPostsProvider.future);
      await container
          .read(clusterPostsProvider.notifier)
          .load(ids: [], lat: 51.5, lng: -0.1);

      expect(api.calls, isEmpty);
      expect(container.read(clusterPostsProvider).value!, isEmpty);
    });
  });
}
