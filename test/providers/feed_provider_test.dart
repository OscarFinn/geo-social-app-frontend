import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:geo_social/models/filter_state.dart';
import 'package:geo_social/models/post.dart';
import 'package:geo_social/models/post_stats.dart';
import 'package:geo_social/providers/sources/feed_provider.dart';
import 'package:geo_social/providers/sources/post_stats_provider.dart';

import '../support/fixtures.dart';

class FakeFeedApi implements FeedApi {
  FakeFeedApi({
    required (List<Post>, Map<String, PostStats>, String?) feedResult,
    (List<Post>, Map<String, PostStats>, String?)? refreshResult,
    ({int addedCount, List<String> statsChanged, DateTime nextSince})?
        changedResult,
    List<PostStats>? statsResult,
    this.feedError,
  })  : _feedResult = feedResult,
        _refreshResult = refreshResult,
        _changedResult = changedResult,
        _statsResult = statsResult ?? [];

  final (List<Post>, Map<String, PostStats>, String?) _feedResult;
  final (List<Post>, Map<String, PostStats>, String?)? _refreshResult;
  final ({int addedCount, List<String> statsChanged, DateTime nextSince})?
      _changedResult;
  final List<PostStats> _statsResult;

  // When set, getFeed throws this instead of returning — for the error path.
  final Object? feedError;

  int _feedCallCount = 0;

  @override
  Future<(List<Post>, Map<String, PostStats>, String?)> getFeed({
    required String cell,
    required int resolution,
    required double lat,
    required double lng,
    required FilterState filter,
    int limit = 50,
    String? cursor,
  }) async {
    if (feedError != null) throw feedError!;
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

Post _post(String id) => buildPost(id: id, body: 'body $id');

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

ProviderContainer _containerWith(FakeFeedApi api) => ProviderContainer(
      overrides: [feedApiProvider.overrideWithValue(api)],
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() => FlutterSecureStorage.setMockInitialValues({}));

  group('feedProvider', () {
    group('given a successful initial load', () {
      test('when loaded, then posts are in state and loading flag clears',
          () async {
        final posts = [_post('1'), _post('2')];
        final stats = {'1': _stats('1'), '2': _stats('2')};
        final container =
            _containerWith(FakeFeedApi(feedResult: (posts, stats, null)));
        addTearDown(container.dispose);

        // Before the load resolves, the panel can already render an empty,
        // explicitly-loading state (no AsyncLoading "no data" window).
        expect(container.read(feedProvider(_key)).isInitialLoading, true);

        await container.read(feedProvider(_key).notifier).whenLoaded;

        final state = container.read(feedProvider(_key));
        expect(state.posts.map((p) => p.id), ['1', '2']);
        expect(state.isInitialLoading, false);
        expect(state.newPostsAvailable, 0);
        expect(state.error, isNull);
      });

      test('when loaded, then postStatsProvider is seeded for each post',
          () async {
        final posts = [_post('1'), _post('2')];
        final stats = {'1': _stats('1'), '2': _stats('2')};
        final container =
            _containerWith(FakeFeedApi(feedResult: (posts, stats, null)));
        addTearDown(container.dispose);

        await container.read(feedProvider(_key).notifier).whenLoaded;

        expect(container.read(postStatsProvider('1'))?.upvotes, 2);
        expect(container.read(postStatsProvider('2'))?.upvotes, 2);
      });
    });

    group('given the initial load fails', () {
      test('when it throws, then error is set and loading clears', () async {
        final container = _containerWith(
          FakeFeedApi(
              feedResult: (const [], const {}, null), feedError: 'boom'),
        );
        addTearDown(container.dispose);

        await container.read(feedProvider(_key).notifier).whenLoaded;

        final state = container.read(feedProvider(_key));
        expect(state.error, isNotNull);
        expect(state.isInitialLoading, false);
        expect(state.posts, isEmpty);
      });
    });

    group('given a freshly created post is prepended', () {
      test('when prepended, then it shows immediately before the load resolves',
          () async {
        final posts = [_post('1'), _post('2')];
        final stats = {'1': _stats('1'), '2': _stats('2')};
        final container =
            _containerWith(FakeFeedApi(feedResult: (posts, stats, null)));
        addTearDown(container.dispose);

        final notifier = container.read(feedProvider(_key).notifier);
        notifier.prepend(_post('new'));

        // Synchronously visible, load still in flight.
        final mid = container.read(feedProvider(_key));
        expect(mid.posts.first.id, 'new');
        expect(mid.isInitialLoading, true);

        await notifier.whenLoaded;
      });

      test('when the load returns the same post, then it is not duplicated',
          () async {
        // Server returns the new post too (common on sort=new).
        final posts = [_post('new'), _post('1')];
        final stats = {'new': _stats('new'), '1': _stats('1')};
        final container =
            _containerWith(FakeFeedApi(feedResult: (posts, stats, null)));
        addTearDown(container.dispose);

        final notifier = container.read(feedProvider(_key).notifier);
        notifier.prepend(_post('new'));
        await notifier.whenLoaded;

        final state = container.read(feedProvider(_key));
        expect(state.posts.map((p) => p.id), ['new', '1']);
        expect(state.posts.where((p) => p.id == 'new').length, 1);
      });

      test('when merged, then index 0 is the same instance (no re-render)',
          () async {
        final posts = [_post('new'), _post('1')];
        final stats = {'new': _stats('new'), '1': _stats('1')};
        final container =
            _containerWith(FakeFeedApi(feedResult: (posts, stats, null)));
        addTearDown(container.dispose);

        final seeded = _post('new');
        final notifier = container.read(feedProvider(_key).notifier);
        notifier.prepend(seeded);
        await notifier.whenLoaded;

        final state = container.read(feedProvider(_key));
        expect(identical(state.posts.first, seeded), true);
      });
    });

    group('given a post is removed', () {
      test('when removed, then it is gone from state', () async {
        final posts = [_post('1'), _post('2')];
        final stats = {'1': _stats('1'), '2': _stats('2')};
        final container =
            _containerWith(FakeFeedApi(feedResult: (posts, stats, null)));
        addTearDown(container.dispose);

        final notifier = container.read(feedProvider(_key).notifier);
        await notifier.whenLoaded;

        notifier.removePost('1');

        final state = container.read(feedProvider(_key));
        expect(state.posts.map((p) => p.id), ['2']);
      });
    });

    group('given a post is updated', () {
      test('when updated, then the matching post is replaced', () async {
        final posts = [_post('1'), _post('2')];
        final stats = {'1': _stats('1'), '2': _stats('2')};
        final container =
            _containerWith(FakeFeedApi(feedResult: (posts, stats, null)));
        addTearDown(container.dispose);

        final notifier = container.read(feedProvider(_key).notifier);
        await notifier.whenLoaded;

        notifier.updatePost(buildPost(id: '1', body: 'updated body'));

        final state = container.read(feedProvider(_key));
        expect(state.posts[0].body, 'updated body');
        expect(state.posts[1].id, '2');
      });

      test('when updated, then sibling posts are the same instance', () async {
        final p2 = _post('2');
        final posts = [_post('1'), p2];
        final stats = {'1': _stats('1'), '2': _stats('2')};
        final container =
            _containerWith(FakeFeedApi(feedResult: (posts, stats, null)));
        addTearDown(container.dispose);

        final notifier = container.read(feedProvider(_key).notifier);
        await notifier.whenLoaded;

        notifier.updatePost(buildPost(id: '1', body: 'updated'));

        final state = container.read(feedProvider(_key));
        expect(identical(state.posts[1], p2), true);
      });

      test('when updated with the same instance, then state object is unchanged',
          () async {
        final posts = [_post('1'), _post('2')];
        final stats = {'1': _stats('1'), '2': _stats('2')};
        final container =
            _containerWith(FakeFeedApi(feedResult: (posts, stats, null)));
        addTearDown(container.dispose);

        final notifier = container.read(feedProvider(_key).notifier);
        await notifier.whenLoaded;

        final before = container.read(feedProvider(_key));
        notifier.updatePost(before.posts[0]);

        final after = container.read(feedProvider(_key));
        expect(identical(before, after), true);
      });

      test('when updated with unknown id, then state object is unchanged',
          () async {
        final posts = [_post('1')];
        final stats = {'1': _stats('1')};
        final container =
            _containerWith(FakeFeedApi(feedResult: (posts, stats, null)));
        addTearDown(container.dispose);

        final notifier = container.read(feedProvider(_key).notifier);
        await notifier.whenLoaded;

        final before = container.read(feedProvider(_key));
        notifier.updatePost(buildPost(id: 'unknown'));

        final after = container.read(feedProvider(_key));
        expect(identical(before, after), true);
      });
    });

    group('given a poll with new posts available', () {
      test('when polled, then newPostsAvailable reflects the count', () async {
        final posts = [_post('1')];
        final stats = {'1': _stats('1')};
        final container = _containerWith(FakeFeedApi(
          feedResult: (posts, stats, null),
          changedResult: (
            addedCount: 3,
            statsChanged: [],
            nextSince: DateTime(2026, 5, 26, 13)
          ),
        ));
        addTearDown(container.dispose);

        final notifier = container.read(feedProvider(_key).notifier);
        await notifier.whenLoaded;
        await notifier.poll();

        final state = container.read(feedProvider(_key));
        expect(state.newPostsAvailable, 3);
        expect(state.posts.length, 1); // posts unchanged until refresh
      });
    });

    group('given a poll with stats changes', () {
      test('when polled, then postStatsProvider is updated for changed posts',
          () async {
        final posts = [_post('1')];
        final stats = {'1': _stats('1')};
        final updatedStats = [
          PostStats(postId: '1', upvotes: 10, downvotes: 0, commentCount: 5)
        ];
        final container = _containerWith(FakeFeedApi(
          feedResult: (posts, stats, null),
          changedResult: (
            addedCount: 0,
            statsChanged: ['1'],
            nextSince: DateTime(2026, 5, 26, 13)
          ),
          statsResult: updatedStats,
        ));
        addTearDown(container.dispose);

        final notifier = container.read(feedProvider(_key).notifier);
        await notifier.whenLoaded;
        await notifier.poll();

        expect(container.read(postStatsProvider('1'))?.upvotes, 10);
      });
    });

    group('given a poll with no changes', () {
      test('when polled, then state is unchanged', () async {
        final posts = [_post('1')];
        final stats = {'1': _stats('1')};
        final container = _containerWith(FakeFeedApi(
          feedResult: (posts, stats, null),
          changedResult: (
            addedCount: 0,
            statsChanged: [],
            nextSince: DateTime(2026, 5, 26, 13)
          ),
        ));
        addTearDown(container.dispose);

        final notifier = container.read(feedProvider(_key).notifier);
        await notifier.whenLoaded;
        await notifier.poll();

        final state = container.read(feedProvider(_key));
        expect(state.posts.length, 1);
        expect(state.newPostsAvailable, 0);
      });
    });

    group('given new posts are available and the user refreshes', () {
      test('when refreshed, then newPostsAvailable resets and posts replace',
          () async {
        final posts = [_post('1')];
        final stats = {'1': _stats('1')};
        final newPosts = [_post('2'), _post('1')];
        final newStats = {'1': _stats('1'), '2': _stats('2')};
        final container = _containerWith(FakeFeedApi(
          feedResult: (posts, stats, null),
          changedResult: (
            addedCount: 1,
            statsChanged: [],
            nextSince: DateTime(2026, 5, 26, 13)
          ),
          refreshResult: (newPosts, newStats, null),
        ));
        addTearDown(container.dispose);

        final notifier = container.read(feedProvider(_key).notifier);
        await notifier.whenLoaded;
        await notifier.poll();

        expect(container.read(feedProvider(_key)).newPostsAvailable, 1);

        await notifier.refresh();

        final state = container.read(feedProvider(_key));
        expect(state.newPostsAvailable, 0);
        expect(state.posts.map((p) => p.id), ['2', '1']);
      });
    });
  });
}
