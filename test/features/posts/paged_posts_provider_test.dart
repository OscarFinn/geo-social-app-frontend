import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:geo_social/core/models/post.dart';
import 'package:geo_social/core/models/post_stats.dart';
import 'package:geo_social/features/posts/paged_posts_provider.dart';
import 'package:geo_social/core/stats/post_stats_provider.dart';

import '../../support/fixtures.dart';

class _FakeApi implements PagedPostsApi {
  _FakeApi({required this.posts, Map<String, PostStats>? stats})
    : stats = stats ?? {};

  final List<Post> posts;
  final Map<String, PostStats> stats;
  final List<({List<String> ids, double lat, double lng})> calls = [];

  @override
  Future<(List<Post>, Map<String, PostStats>)> getPostsByIds(
    List<String> ids, {
    required double lat,
    required double lng,
  }) async {
    calls.add((ids: ids, lat: lat, lng: lng));
    // Return only the posts whose ids were requested, in request order.
    final byId = {for (final p in posts) p.id: p};
    return (
      [
        for (final id in ids)
          if (byId.containsKey(id)) byId[id]!,
      ],
      stats,
    );
  }
}

/// Returns the requested posts in reverse request order, standing in for a
/// server that gives no ordering guarantee. Ids in [missing] resolve to no
/// post at all — deleted, or no longer visible to this viewer.
class _ReversingApi implements PagedPostsApi {
  _ReversingApi({required this.posts, this.missing = const {}});

  final List<Post> posts;
  final Set<String> missing;
  final List<({List<String> ids, double lat, double lng})> calls = [];

  @override
  Future<(List<Post>, Map<String, PostStats>)> getPostsByIds(
    List<String> ids, {
    required double lat,
    required double lng,
  }) async {
    calls.add((ids: ids, lat: lat, lng: lng));
    final byId = {for (final p in posts) p.id: p};
    return (
      [
        for (final id in ids.reversed)
          if (!missing.contains(id)) ?byId[id],
      ],
      const <String, PostStats>{},
    );
  }
}

ProviderContainer _container(PagedPostsApi api) => ProviderContainer(
  overrides: [pagedPostsApiProvider.overrideWithValue(api)],
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => FlutterSecureStorage.setMockInitialValues({}));

  group('pagedPostsProvider — initial state', () {
    test('build returns empty state', () async {
      final container = _container(_FakeApi(posts: []));
      addTearDown(container.dispose);

      final state = await container.read(pagedPostsProvider.future);

      expect(state.posts, isEmpty);
      expect(state.totalCount, 0);
      expect(state.hasMore, isFalse);
    });
  });

  group('pagedPostsProvider — load()', () {
    test('load fetches first page and sets state', () async {
      final p1 = buildPost(id: 'p1');
      final p2 = buildPost(id: 'p2');
      final api = _FakeApi(posts: [p1, p2]);
      final container = _container(api);
      addTearDown(container.dispose);

      await container.read(pagedPostsProvider.future);
      await container
          .read(pagedPostsProvider.notifier)
          .load(allMemberIds: ['p1', 'p2'], lat: 51.5, lng: -0.1);

      final state = container.read(pagedPostsProvider).value!;
      expect(state.posts.map((p) => p.id), ['p1', 'p2']);
      expect(state.totalCount, 2);
      expect(state.hasMore, isFalse);
      expect(api.calls, hasLength(1));
      expect(api.calls.first.ids, ['p1', 'p2']);
    });

    test('load caps first request at kPostsByIdsLimit', () async {
      final allIds = List.generate(70, (i) => 'p$i');
      final allPosts = allIds.map((id) => buildPost(id: id)).toList();
      final api = _FakeApi(posts: allPosts);
      final container = _container(api);
      addTearDown(container.dispose);

      await container.read(pagedPostsProvider.future);
      await container
          .read(pagedPostsProvider.notifier)
          .load(allMemberIds: allIds, lat: 51.5, lng: -0.1);

      final state = container.read(pagedPostsProvider).value!;
      expect(state.posts.length, kPostsByIdsLimit);
      expect(state.totalCount, 70);
      expect(state.hasMore, isTrue);
      expect(api.calls.first.ids, hasLength(kPostsByIdsLimit));
    });

    test('load seeds postStatsProvider for returned posts', () async {
      final p1 = buildPost(id: 'p1');
      final stats = {
        'p1': PostStats(
          postId: 'p1',
          upvotes: 3,
          downvotes: 0,
          commentCount: 0,
        ),
      };
      final container = _container(_FakeApi(posts: [p1], stats: stats));
      addTearDown(container.dispose);

      await container.read(pagedPostsProvider.future);
      await container
          .read(pagedPostsProvider.notifier)
          .load(allMemberIds: ['p1'], lat: 51.5, lng: -0.1);

      expect(container.read(postStatsProvider('p1'))?.upvotes, 3);
    });

    test('load with empty ids skips api and clears state', () async {
      final api = _FakeApi(posts: [buildPost()]);
      final container = _container(api);
      addTearDown(container.dispose);

      await container.read(pagedPostsProvider.future);
      await container
          .read(pagedPostsProvider.notifier)
          .load(allMemberIds: [], lat: 51.5, lng: -0.1);

      expect(api.calls, isEmpty);
      expect(container.read(pagedPostsProvider).value!.posts, isEmpty);
    });
  });

  group('pagedPostsProvider — loadMore()', () {
    test('loadMore appends next page', () async {
      final allIds = List.generate(70, (i) => 'p$i');
      final allPosts = allIds.map((id) => buildPost(id: id)).toList();
      final api = _FakeApi(posts: allPosts);
      final container = _container(api);
      addTearDown(container.dispose);

      await container.read(pagedPostsProvider.future);
      await container
          .read(pagedPostsProvider.notifier)
          .load(allMemberIds: allIds, lat: 51.5, lng: -0.1);
      await container.read(pagedPostsProvider.notifier).loadMore();

      final state = container.read(pagedPostsProvider).value!;
      expect(state.posts.length, 70);
      expect(state.hasMore, isFalse);
      // First call = 50, second call = 20
      expect(api.calls, hasLength(2));
      expect(api.calls[1].ids, hasLength(20));
    });

    test('loadMore requests the correct next-page ids', () async {
      final allIds = List.generate(60, (i) => 'p$i');
      final allPosts = allIds.map((id) => buildPost(id: id)).toList();
      final api = _FakeApi(posts: allPosts);
      final container = _container(api);
      addTearDown(container.dispose);

      await container.read(pagedPostsProvider.future);
      await container
          .read(pagedPostsProvider.notifier)
          .load(allMemberIds: allIds, lat: 51.5, lng: -0.1);
      await container.read(pagedPostsProvider.notifier).loadMore();

      // Second call must start where the first left off (index 50).
      expect(api.calls[1].ids, allIds.sublist(50));
    });

    test('loadMore is no-op when hasMore is false', () async {
      final api = _FakeApi(posts: [buildPost(id: 'p1')]);
      final container = _container(api);
      addTearDown(container.dispose);

      await container.read(pagedPostsProvider.future);
      await container
          .read(pagedPostsProvider.notifier)
          .load(allMemberIds: ['p1'], lat: 51.5, lng: -0.1);
      await container.read(pagedPostsProvider.notifier).loadMore();

      expect(api.calls, hasLength(1));
    });

    test('loadMore seeds postStatsProvider for new posts', () async {
      final p2Stats = {
        'p2': PostStats(
          postId: 'p2',
          upvotes: 5,
          downvotes: 0,
          commentCount: 0,
        ),
      };
      final ids = [...List.generate(kPostsByIdsLimit, (i) => 'x$i'), 'p2'];
      final container = ProviderContainer(
        overrides: [
          pagedPostsApiProvider.overrideWith(
            (_) => _SequentialApi([
              (
                [
                  for (var i = 0; i < kPostsByIdsLimit; i++)
                    buildPost(id: 'x$i'),
                ],
                {},
              ),
              ([buildPost(id: 'p2')], p2Stats),
            ]),
          ),
        ],
      );
      addTearDown(container.dispose);

      await container.read(pagedPostsProvider.future);
      await container
          .read(pagedPostsProvider.notifier)
          .load(allMemberIds: ids, lat: 51.5, lng: -0.1);
      await container.read(pagedPostsProvider.notifier).loadMore();

      expect(container.read(postStatsProvider('p2'))?.upvotes, 5);
    });
  });

  group('pagedPostsProvider — loadWithPinned()', () {
    test('pins the post at the top with no api call for it', () async {
      final pinned = buildPost(id: 'new');
      final m1 = buildPost(id: 'm1');
      final api = _FakeApi(posts: [m1]);
      final container = _container(api);
      addTearDown(container.dispose);

      await container.read(pagedPostsProvider.future);
      await container
          .read(pagedPostsProvider.notifier)
          .loadWithPinned(
            pinned: pinned,
            allMemberIds: ['m1', 'new'],
            lat: 51.5,
            lng: -0.1,
          );

      final state = container.read(pagedPostsProvider).value!;
      expect(state.posts.map((p) => p.id), ['new', 'm1']);
      expect(api.calls, hasLength(1));
      expect(api.calls.single.ids, ['m1']);
    });

    test('totalCount counts the pinned post as a member', () async {
      final pinned = buildPost(id: 'new');
      final api = _FakeApi(posts: [buildPost(id: 'm1')]);
      final container = _container(api);
      addTearDown(container.dispose);

      await container.read(pagedPostsProvider.future);
      await container
          .read(pagedPostsProvider.notifier)
          .loadWithPinned(
            pinned: pinned,
            allMemberIds: ['m1', 'new'],
            lat: 51.5,
            lng: -0.1,
          );

      final state = container.read(pagedPostsProvider).value!;
      expect(state.totalCount, 2);
      expect(state.hasMore, isFalse);
    });

    test(
      'skips members ahead of the pinned post in rank order, not just appended ones',
      () async {
        final pinned = buildPost(id: 'new');
        final m1 = buildPost(id: 'm1');
        final m2 = buildPost(id: 'm2');
        final api = _FakeApi(posts: [m1, m2]);
        final container = _container(api);
        addTearDown(container.dispose);

        await container.read(pagedPostsProvider.future);
        // 'new' ranks in the middle of the cluster's member order.
        await container
            .read(pagedPostsProvider.notifier)
            .loadWithPinned(
              pinned: pinned,
              allMemberIds: ['m1', 'new', 'm2'],
              lat: 51.5,
              lng: -0.1,
            );

        final state = container.read(pagedPostsProvider).value!;
        expect(state.posts.map((p) => p.id), ['new', 'm1', 'm2']);
        expect(api.calls.single.ids, ['m1', 'm2']);
      },
    );

    test('no other members: skips the api call entirely', () async {
      final pinned = buildPost(id: 'new');
      final api = _FakeApi(posts: []);
      final container = _container(api);
      addTearDown(container.dispose);

      await container.read(pagedPostsProvider.future);
      await container
          .read(pagedPostsProvider.notifier)
          .loadWithPinned(
            pinned: pinned,
            allMemberIds: ['new'],
            lat: 51.5,
            lng: -0.1,
          );

      final state = container.read(pagedPostsProvider).value!;
      expect(state.posts.map((p) => p.id), ['new']);
      expect(state.totalCount, 1);
      expect(api.calls, isEmpty);
    });

    test('caps the forward window at kPostsByIdsLimit', () async {
      final pinned = buildPost(id: 'new');
      final otherIds = List.generate(60, (i) => 'm$i');
      final api = _FakeApi(
        posts: otherIds.map((id) => buildPost(id: id)).toList(),
      );
      final container = _container(api);
      addTearDown(container.dispose);

      await container.read(pagedPostsProvider.future);
      await container
          .read(pagedPostsProvider.notifier)
          .loadWithPinned(
            pinned: pinned,
            allMemberIds: ['new', ...otherIds],
            lat: 51.5,
            lng: -0.1,
          );

      final state = container.read(pagedPostsProvider).value!;
      expect(state.posts.length, kPostsByIdsLimit + 1); // pinned + 50
      expect(state.hasMore, isTrue);
      expect(api.calls.single.ids, hasLength(kPostsByIdsLimit));
    });

    test('seeds zero stats for the pinned post', () async {
      final pinned = buildPost(id: 'new');
      final api = _FakeApi(posts: []);
      final container = _container(api);
      addTearDown(container.dispose);

      await container.read(pagedPostsProvider.future);
      await container
          .read(pagedPostsProvider.notifier)
          .loadWithPinned(
            pinned: pinned,
            allMemberIds: ['new'],
            lat: 51.5,
            lng: -0.1,
          );

      final stats = container.read(postStatsProvider('new'));
      expect(stats?.upvotes, 0);
      expect(stats?.downvotes, 0);
      expect(stats?.commentCount, 0);
      expect(stats?.userVote, null);
    });

    test('still seeds postStatsProvider for fetched members', () async {
      final pinned = buildPost(id: 'new');
      final m1Stats = {
        'm1': PostStats(
          postId: 'm1',
          upvotes: 4,
          downvotes: 1,
          commentCount: 0,
        ),
      };
      final api = _FakeApi(
        posts: [buildPost(id: 'm1')],
        stats: m1Stats,
      );
      final container = _container(api);
      addTearDown(container.dispose);

      await container.read(pagedPostsProvider.future);
      await container
          .read(pagedPostsProvider.notifier)
          .loadWithPinned(
            pinned: pinned,
            allMemberIds: ['m1', 'new'],
            lat: 51.5,
            lng: -0.1,
          );

      expect(container.read(postStatsProvider('m1'))?.upvotes, 4);
    });

    test(
      'loadMore after loadWithPinned continues from the forward window correctly',
      () async {
        final pinned = buildPost(id: 'new');
        final otherIds = List.generate(60, (i) => 'm$i');
        final api = _FakeApi(
          posts: otherIds.map((id) => buildPost(id: id)).toList(),
        );
        final container = _container(api);
        addTearDown(container.dispose);

        await container.read(pagedPostsProvider.future);
        await container
            .read(pagedPostsProvider.notifier)
            .loadWithPinned(
              pinned: pinned,
              allMemberIds: ['new', ...otherIds],
              lat: 51.5,
              lng: -0.1,
            );
        await container.read(pagedPostsProvider.notifier).loadMore();

        final state = container.read(pagedPostsProvider).value!;
        expect(state.posts.length, 61); // pinned + all 60 others
        expect(state.hasMore, isFalse);
        expect(api.calls, hasLength(2));
        // Second call picks up exactly where the forward window left off.
        expect(api.calls[1].ids, otherIds.sublist(kPostsByIdsLimit));
      },
    );
  });

  group('pagedPostsProvider — response ordering', () {
    test(
      'load renders posts in requested id order, not response order',
      () async {
        final ids = ['p1', 'p2', 'p3'];
        final api = _ReversingApi(
          posts: ids.map((id) => buildPost(id: id)).toList(),
        );
        final container = _container(api);
        addTearDown(container.dispose);

        await container.read(pagedPostsProvider.future);
        await container
            .read(pagedPostsProvider.notifier)
            .load(allMemberIds: ids, lat: 51.5, lng: -0.1);

        expect(
          container.read(pagedPostsProvider).value!.posts.map((p) => p.id),
          ['p1', 'p2', 'p3'],
        );
      },
    );

    test('loadMore appends its page in requested id order', () async {
      final allIds = List.generate(55, (i) => 'p$i');
      final api = _ReversingApi(
        posts: allIds.map((id) => buildPost(id: id)).toList(),
      );
      final container = _container(api);
      addTearDown(container.dispose);

      await container.read(pagedPostsProvider.future);
      await container
          .read(pagedPostsProvider.notifier)
          .load(allMemberIds: allIds, lat: 51.5, lng: -0.1);
      await container.read(pagedPostsProvider.notifier).loadMore();

      final state = container.read(pagedPostsProvider).value!;
      expect(state.posts.map((p) => p.id), allIds);
    });

    test(
      'loadWithPinned keeps the pinned post first and orders the rest',
      () async {
        final pinned = buildPost(id: 'new');
        final memberIds = ['m1', 'new', 'm2', 'm3'];
        final api = _ReversingApi(
          posts: [
            for (final id in ['m1', 'm2', 'm3']) buildPost(id: id),
          ],
        );
        final container = _container(api);
        addTearDown(container.dispose);

        await container.read(pagedPostsProvider.future);
        await container
            .read(pagedPostsProvider.notifier)
            .loadWithPinned(
              pinned: pinned,
              allMemberIds: memberIds,
              lat: 51.5,
              lng: -0.1,
            );

        expect(
          container.read(pagedPostsProvider).value!.posts.map((p) => p.id),
          ['new', 'm1', 'm2', 'm3'],
        );
      },
    );

    test('ids that resolve to no post drop out of the list', () async {
      final ids = ['p1', 'p2', 'p3'];
      final api = _ReversingApi(
        posts: ids.map((id) => buildPost(id: id)).toList(),
        missing: {'p2'},
      );
      final container = _container(api);
      addTearDown(container.dispose);

      await container.read(pagedPostsProvider.future);
      await container
          .read(pagedPostsProvider.notifier)
          .load(allMemberIds: ids, lat: 51.5, lng: -0.1);

      expect(container.read(pagedPostsProvider).value!.posts.map((p) => p.id), [
        'p1',
        'p3',
      ]);
    });

    test(
      'paging advances past dropped ids instead of re-requesting them',
      () async {
        final allIds = List.generate(60, (i) => 'p$i');
        final api = _ReversingApi(
          posts: allIds.map((id) => buildPost(id: id)).toList(),
          missing: {'p0', 'p1'},
        );
        final container = _container(api);
        addTearDown(container.dispose);

        await container.read(pagedPostsProvider.future);
        await container
            .read(pagedPostsProvider.notifier)
            .load(allMemberIds: allIds, lat: 51.5, lng: -0.1);

        // Two of the first window's 50 ids resolved to nothing, so the list is
        // short — but the window itself was fully consumed.
        expect(container.read(pagedPostsProvider).value!.posts, hasLength(48));
        expect(container.read(pagedPostsProvider).value!.hasMore, isTrue);

        await container.read(pagedPostsProvider.notifier).loadMore();

        expect(api.calls[1].ids, allIds.sublist(kPostsByIdsLimit));
        final state = container.read(pagedPostsProvider).value!;
        expect(state.posts, hasLength(58));
        expect(state.hasMore, isFalse);
      },
    );
  });
}

// Helper: returns successive responses for each API call.
class _SequentialApi implements PagedPostsApi {
  _SequentialApi(this._responses);
  final List<(List<Post>, Map<String, PostStats>)> _responses;
  int _i = 0;

  @override
  Future<(List<Post>, Map<String, PostStats>)> getPostsByIds(
    List<String> ids, {
    required double lat,
    required double lng,
  }) async => _responses[_i++];
}
