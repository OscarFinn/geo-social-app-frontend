import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:geo_social/models/filter_state.dart';
import 'package:geo_social/models/post.dart';
import 'package:geo_social/models/post_stats.dart';
import 'package:geo_social/providers/feed_provider.dart';
import 'package:geo_social/providers/post_stats_provider.dart';

class FakeFeedApi implements FeedApi {
  FakeFeedApi({
    required (List<Post>, Map<String, PostStats>) feedResult,
    (List<Post>, Map<String, PostStats>)? refreshResult,
    ({int addedCount, List<String> statsChanged, DateTime nextSince})?
        changedResult,
    List<PostStats>? statsResult,
  })  : _feedResult = feedResult,
        _refreshResult = refreshResult,
        _changedResult = changedResult,
        _statsResult = statsResult ?? [];

  final (List<Post>, Map<String, PostStats>) _feedResult;
  final (List<Post>, Map<String, PostStats>)? _refreshResult;
  final ({int addedCount, List<String> statsChanged, DateTime nextSince})?
      _changedResult;
  final List<PostStats> _statsResult;
  int _feedCallCount = 0;

  @override
  Future<(List<Post>, Map<String, PostStats>)> getFeed({
    required String cell,
    required int resolution,
    required double lat,
    required double lng,
    required FilterState filter,
    int limit = 50,
    int offset = 0,
  }) async {
    _feedCallCount++;
    final refresh = _refreshResult;
    if (_feedCallCount > 1 && refresh != null) return refresh;
    return _feedResult;
  }

  @override
  Future<({int addedCount, List<String> statsChanged, DateTime nextSince})>
      getFeedChanged({
    required String cell,
    required int resolution,
    required double lat,
    required double lng,
    required DateTime since,
  }) async =>
          _changedResult ??
          (addedCount: 0, statsChanged: <String>[], nextSince: DateTime.now());

  @override
  Future<List<PostStats>> getStats(List<String> ids) async => _statsResult;
}

// Minimal fake posts for use across tests
Post _post(String id) => Post(
      id: id,
      userId: 'u1',
      username: 'alice',
      body: 'body $id',
      lat: 51.5,
      lng: -0.1,
      createdAt: DateTime(2026, 5, 26, 12),
      mediaUrls: const [],
    );

PostStats _stats(String id) => PostStats(
      postId: id,
      upvotes: 2,
      downvotes: 0,
      commentCount: 1,
    );

// The family key used in all tests
const _key = (
  cell: 'test-cell',
  resolution: 12,
  lat: 51.5,
  lng: -0.1,
  filter: FilterState(sort: 'new'),
);


void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() => FlutterSecureStorage.setMockInitialValues({}));

  group('feedProvider', () {
    group('given a successful initial load', () {
      test('when built, then posts are in state', () async {
        final posts = [_post('1'), _post('2')];
        final stats = {'1': _stats('1'), '2': _stats('2')};

        final container = ProviderContainer(overrides: [
          feedApiProvider.overrideWithValue(FakeFeedApi(
            feedResult: (posts, stats),
          )),
        ]);
        addTearDown(container.dispose);

        await container.read(feedProvider(_key).future);

        final state = container.read(feedProvider(_key)).value!;
        expect(state.posts.map((p) => p.id), ['1', '2']);
        expect(state.addedCount, 0);
      });

      test('when built, then postStatsProvider is seeded for each post', () async {
        final posts = [_post('1'), _post('2')];
        final stats = {'1': _stats('1'), '2': _stats('2')};

        final container = ProviderContainer(overrides: [
          feedApiProvider.overrideWithValue(FakeFeedApi(
            feedResult: (posts, stats),
          )),
        ]);
        addTearDown(container.dispose);

        await container.read(feedProvider(_key).future);

        expect(container.read(postStatsProvider('1'))?.upvotes, 2);
        expect(container.read(postStatsProvider('2'))?.upvotes, 2);
      });
    });

    group('given a poll with new posts available', () {
      test('when polled, then addedCount reflects the number of new posts', () async {
        final posts = [_post('1')];
        final stats = {'1': _stats('1')};

        final container = ProviderContainer(overrides: [
          feedApiProvider.overrideWithValue(FakeFeedApi(
            feedResult: (posts, stats),
            changedResult: (addedCount: 3, statsChanged: [], nextSince: DateTime(2026, 5, 26, 13)),
          )),
        ]);
        addTearDown(container.dispose);

        await container.read(feedProvider(_key).future);
        await container.read(feedProvider(_key).notifier).poll();

        final state = container.read(feedProvider(_key)).value!;
        expect(state.addedCount, 3);
        expect(state.posts.length, 1); // posts unchanged until refresh
      });
    });

    group('given a poll with stats changes', () {
      test('when polled, then postStatsProvider is updated for changed posts', () async {
        final posts = [_post('1')];
        final stats = {'1': _stats('1')};
        final updatedStats = [PostStats(postId: '1', upvotes: 10, downvotes: 0, commentCount: 5)];

        final container = ProviderContainer(overrides: [
          feedApiProvider.overrideWithValue(FakeFeedApi(
            feedResult: (posts, stats),
            changedResult: (addedCount: 0, statsChanged: ['1'], nextSince: DateTime(2026, 5, 26, 13)),
            statsResult: updatedStats,
          )),
        ]);
        addTearDown(container.dispose);

        await container.read(feedProvider(_key).future);
        await container.read(feedProvider(_key).notifier).poll();

        expect(container.read(postStatsProvider('1'))?.upvotes, 10);
      });
    });

    group('given a poll with no changes', () {
      test('when polled, then state is unchanged', () async {
        final posts = [_post('1')];
        final stats = {'1': _stats('1')};

        final container = ProviderContainer(overrides: [
          feedApiProvider.overrideWithValue(FakeFeedApi(
            feedResult: (posts, stats),
            changedResult: (addedCount: 0, statsChanged: [], nextSince: DateTime(2026, 5, 26, 13)),
          )),
        ]);
        addTearDown(container.dispose);

        await container.read(feedProvider(_key).future);
        await container.read(feedProvider(_key).notifier).poll();

        final state = container.read(feedProvider(_key)).value!;
        expect(state.posts.length, 1);
        expect(state.addedCount, 0);
      });
    });

    group('given new posts are available and the user refreshes', () {
      test('when refreshed, then addedCount resets to 0', () async {
        final posts = [_post('1')];
        final stats = {'1': _stats('1')};
        final newPosts = [_post('2'), _post('1')];
        final newStats = {'1': _stats('1'), '2': _stats('2')};

        final container = ProviderContainer(overrides: [
          feedApiProvider.overrideWithValue(FakeFeedApi(
            feedResult: (posts, stats),
            changedResult: (addedCount: 1, statsChanged: [], nextSince: DateTime(2026, 5, 26, 13)),
            refreshResult: (newPosts, newStats),
          )),
        ]);
        addTearDown(container.dispose);

        await container.read(feedProvider(_key).future);
        await container.read(feedProvider(_key).notifier).poll();

        expect(container.read(feedProvider(_key)).value!.addedCount, 1);

        await container.read(feedProvider(_key).notifier).refresh();

        final state = container.read(feedProvider(_key)).value!;
        expect(state.addedCount, 0);
        expect(state.posts.map((p) => p.id), ['2', '1']);
      });
    });
  });
}
