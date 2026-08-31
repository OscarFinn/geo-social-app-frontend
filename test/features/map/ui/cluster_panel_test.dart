import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:geo_social/core/models/post.dart';
import 'package:geo_social/core/models/post_stats.dart';
import 'package:geo_social/core/navigation/panel_scaffold.dart';
import 'package:geo_social/core/navigation/panel_stack_provider.dart';
import 'package:geo_social/features/map/map_focus_provider.dart';
import 'package:geo_social/features/posts/focal_post_provider.dart';
import 'package:geo_social/features/posts/paged_posts_provider.dart';
import 'package:geo_social/features/map/ui/cluster_panel.dart';
import 'package:geo_social/features/posts/ui/post_panel.dart';

import '../../../support/fixtures.dart';

class _FakePagedPostsApi implements PostsPagedApi {
  _FakePagedPostsApi(this.posts);

  final List<Post> posts;
  List<String>? lastIds;

  @override
  Future<(List<Post>, Map<String, PostStats>)> getPostsByIds(
    List<String> ids, {
    required double lat,
    required double lng,
  }) async {
    lastIds = ids;
    return (posts, const <String, PostStats>{});
  }
}

/// Unlike [_FakePagedPostsApi] (which returns its whole fixed list for any
/// request), this filters by the requested ids — lets a test build a cluster
/// where a batch resolves to fewer posts than ids requested (the server-side
/// "some ids are deleted/invisible" case `_inRequestOrder` already handles),
/// so `hasMore` stays true past a short loaded list without needing 50 real
/// posts.
class _FilteringPagedPostsApi implements PostsPagedApi {
  _FilteringPagedPostsApi(this.posts);
  final List<Post> posts;

  @override
  Future<(List<Post>, Map<String, PostStats>)> getPostsByIds(
    List<String> ids, {
    required double lat,
    required double lng,
  }) async => (
    posts.where((p) => ids.contains(p.id)).toList(),
    const <String, PostStats>{},
  );
}

Future<ProviderContainer> _pump(
  WidgetTester tester,
  List<Post> posts, {
  List<String> memberIds = const ['p1', 'p2'],
  PostsPagedApi? api,
  ScrollController? scrollController,
}) async {
  final container = ProviderContainer(
    overrides: [
      postsPagedApiProvider.overrideWithValue(api ?? _FakePagedPostsApi(posts)),
    ],
  );
  addTearDown(container.dispose);
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        home: Scaffold(
          body: ClusterPanel(
            memberIds: memberIds,
            lat: 51.5,
            lng: -0.1,
            scrollController: scrollController,
          ),
        ),
      ),
    ),
  );
  return container;
}

void main() {
  setUp(() => FlutterSecureStorage.setMockInitialValues({}));

  group('ClusterPanel', () {
    testWidgets('loads its member posts on mount and renders a PostPanel', (
      tester,
    ) async {
      await _pump(tester, [buildPost(id: 'p1'), buildPost(id: 'p2')]);
      await tester.pumpAndSettle();
      expect(find.byType(PostPanel), findsOneWidget);
    });

    testWidgets(
      'threads a provided sheet controller through to the post list',
      (tester) async {
        final scrollController = ScrollController();
        addTearDown(scrollController.dispose);
        await _pump(tester, [
          buildPost(id: 'p1'),
          buildPost(id: 'p2'),
        ], scrollController: scrollController);
        await tester.pumpAndSettle();

        expect(scrollController.hasClients, isTrue);
      },
    );

    testWidgets('caps the load at 50 ids (server limit) for large clusters', (
      tester,
    ) async {
      final api = _FakePagedPostsApi([buildPost(id: 'id0')]);
      await _pump(
        tester,
        const [],
        memberIds: List.generate(60, (i) => 'id$i'),
        api: api,
      );
      await tester.pumpAndSettle();
      expect(api.lastIds, hasLength(50));
    });

    testWidgets(
      'large clusters render the list without a loaded/total count header',
      (tester) async {
        final api = _FakePagedPostsApi(
          List.generate(50, (i) => buildPost(id: 'id$i', body: 'body $i')),
        );
        final scrollController = ScrollController();
        addTearDown(scrollController.dispose);
        await _pump(
          tester,
          const [],
          memberIds: List.generate(60, (i) => 'id$i'),
          api: api,
          scrollController: scrollController,
        );
        await tester.pumpAndSettle();

        expect(find.textContaining('of 60'), findsNothing);
        expect(find.text('body 0'), findsOneWidget);

        // The load-more row is the list's own trailing row now (not a
        // permanent panel-bottom fixture) — reachable by scrolling to the
        // end of what's loaded, same as any other item.
        expect(find.text('Load more'), findsNothing);
        scrollController.jumpTo(scrollController.position.maxScrollExtent);
        await tester.pumpAndSettle();
        expect(find.text('Load more'), findsOneWidget);
      },
    );

    testWidgets('dismiss collapses the whole panel stack, not just one level', (
      tester,
    ) async {
      final c = await _pump(tester, [buildPost(id: 'p1')]);
      c.read(panelStackProvider.notifier)
        ..push(const FriendsEntry())
        ..push(
          const ClusterEntry(
            leaderId: 'p1',
            memberIds: ['p1'],
            lat: 51.5,
            lng: -0.1,
            leaderLat: 51.5,
            leaderLng: -0.1,
          ),
        );
      await tester.pumpAndSettle();

      await tester.tap(find.byIcon(Icons.close));
      await tester.pumpAndSettle();

      expect(c.read(panelStackProvider), isEmpty);
    });

    testWidgets('depth 1: no back arrow', (tester) async {
      final c = await _pump(tester, [buildPost(id: 'p1'), buildPost(id: 'p2')]);
      c
          .read(panelStackProvider.notifier)
          .push(
            const ClusterEntry(
              leaderId: 's',
              memberIds: ['p1', 'p2'],
              lat: 51.5,
              lng: -0.1,
              leaderLat: 51.5,
              leaderLng: -0.1,
            ),
          );
      await tester.pumpAndSettle();

      expect(find.byIcon(Icons.arrow_back), findsNothing);
    });

    testWidgets(
      'depth 2: back arrow shown and pops one level (stack stays non-empty)',
      (tester) async {
        final c = await _pump(tester, [
          buildPost(id: 'p1'),
          buildPost(id: 'p2'),
        ]);
        c.read(panelStackProvider.notifier)
          ..push(const FriendsEntry())
          ..push(
            const ClusterEntry(
              leaderId: 's',
              memberIds: ['p1', 'p2'],
              lat: 51.5,
              lng: -0.1,
              leaderLat: 51.5,
              leaderLng: -0.1,
            ),
          );
        await tester.pumpAndSettle();

        expect(find.byIcon(Icons.arrow_back), findsOneWidget);

        await tester.tap(find.byIcon(Icons.arrow_back));
        await tester.pumpAndSettle();

        expect(c.read(panelStackProvider), const [FriendsEntry()]);
      },
    );

    testWidgets('tapping a list item pushes a PostDetailEntry for that post', (
      tester,
    ) async {
      final c = await _pump(tester, [
        buildPost(id: 'p1', body: 'first', lat: 51.5, lng: -0.1),
        buildPost(id: 'p2', body: 'second', lat: 51.6, lng: -0.2),
      ]);
      await tester.pumpAndSettle();

      await tester.tap(find.text('second'));
      await tester.pumpAndSettle();

      final top = c.read(panelStackProvider).last;
      expect(top, isA<PostDetailEntry>());
      expect((top as PostDetailEntry).postId, 'p2');
      expect(top.siblingIds, ['p1', 'p2']);
      expect(top.lat, 51.6);
      expect(top.lng, -0.2);
    });

    testWidgets(
      'a mapFocusProvider primaryId set before mount is forwarded to PostPanel as the scroll target',
      (tester) async {
        final posts = List.generate(
          30,
          (i) => buildPost(id: 'id$i', body: 'body $i'),
        );
        final api = _FakePagedPostsApi(posts);
        final container = ProviderContainer(
          overrides: [postsPagedApiProvider.overrideWithValue(api)],
        );
        addTearDown(container.dispose);
        container
            .read(mapFocusProvider.notifier)
            .centreOnPosition(51.5, -0.1, postId: 'id10');

        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: const MaterialApp(
              home: Scaffold(
                body: ClusterPanel(memberIds: ['id10'], lat: 51.5, lng: -0.1),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        final panel = tester.widget<PostPanel>(find.byType(PostPanel));
        expect(panel.initialScrollPostId, 'id10');
      },
    );

    testWidgets(
      'no prior mapFocusProvider state: PostPanel gets a null scroll target',
      (tester) async {
        final c = await _pump(tester, [
          buildPost(id: 'p1'),
          buildPost(id: 'p2'),
        ]);
        await tester.pumpAndSettle();

        expect(c.read(mapFocusProvider).primaryId, isNull);
        final panel = tester.widget<PostPanel>(find.byType(PostPanel));
        expect(panel.initialScrollPostId, isNull);
      },
    );
  });

  group('the post stepper', () {
    bool stepperEnabled(WidgetTester tester) => tester
        .widget<PanelChromeButton>(find.byKey(const Key('post-stepper')))
        .enabled;

    testWidgets('hidden when the cluster has exactly one post', (tester) async {
      await _pump(tester, [buildPost(id: 'p1')], memberIds: ['p1']);
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('post-stepper')), findsNothing);
    });

    testWidgets('advances focal to the post after the current one on tap', (
      tester,
    ) async {
      // A tight viewport: the fixture posts must overflow it so a step has
      // scroll room to actually move the occlusion-based focal signal — a
      // short list fully visible at once could never demonstrate a step.
      await tester.binding.setSurfaceSize(const Size(400, 300));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final c = await _pump(
        tester,
        [
          buildPost(id: 'p1', body: 'first'),
          buildPost(id: 'p2', body: 'second'),
          buildPost(id: 'p3', body: 'third'),
        ],
        memberIds: ['p1', 'p2', 'p3'],
      );
      await tester.pumpAndSettle();
      expect(c.read(focalPostProvider).current, 'p1');
      expect(stepperEnabled(tester), isTrue);

      await tester.tap(find.byKey(const Key('post-stepper')));
      await tester.pumpAndSettle();

      expect(c.read(focalPostProvider).current, 'p2');
    });

    testWidgets(
      'disables at the end of what is loaded, resumes once loadMore grows '
      'the list past it, then disables again at the true end',
      (tester) async {
        // Tighter than the test above: this flow steps onto the cluster's
        // literal last post, and a list can only scroll an end item's top up
        // to (that item's own height + the landing gap) past the viewport's
        // bottom — nothing after it to scroll further into view. A viewport
        // much taller than one item would clamp before reaching the landing
        // offset and the occlusion-based focal signal would never hand off.
        await tester.binding.setSurfaceSize(const Size(400, 140));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        // First load's batch is the cluster's first 50 member ids (the
        // server request cap) — only 3 of them resolve to a post here, and
        // a 4th (id50) sits beyond that batch, resolved only by loadMore.
        final memberIds = List.generate(60, (i) => 'id$i');
        final api = _FilteringPagedPostsApi([
          buildPost(id: 'id0', body: 'zero'),
          buildPost(id: 'id1', body: 'one'),
          buildPost(id: 'id2', body: 'two'),
          buildPost(id: 'id50', body: 'fifty'),
        ]);
        final c = await _pump(tester, const [], memberIds: memberIds, api: api);
        await tester.pumpAndSettle();
        expect(c.read(focalPostProvider).current, 'id0');

        // Step to id1, then to id2 — the last of the first (short) batch.
        await tester.tap(find.byKey(const Key('post-stepper')));
        await tester.pumpAndSettle();
        expect(c.read(focalPostProvider).current, 'id1');

        await tester.tap(find.byKey(const Key('post-stepper')));
        await tester.pumpAndSettle();
        expect(c.read(focalPostProvider).current, 'id2');

        // At the last loaded post with more members to fetch: disabled, not
        // hidden — the load-more row is the next row in the list.
        expect(c.read(postsPagedProvider).value!.hasMore, isTrue);
        expect(stepperEnabled(tester), isFalse);

        // Loading more grows the list past the current (unchanged) focal —
        // the stepper resumes on its own, no re-tap needed to "notice".
        await c.read(postsPagedProvider.notifier).loadMore();
        await tester.pumpAndSettle();
        expect(c.read(focalPostProvider).current, 'id2');
        expect(c.read(postsPagedProvider).value!.hasMore, isFalse);
        expect(stepperEnabled(tester), isTrue);

        // Stepping onto the newly-loaded last post reaches the true end —
        // hasMore is false, so this time it stays disabled for good.
        await tester.tap(find.byKey(const Key('post-stepper')));
        await tester.pumpAndSettle();
        expect(c.read(focalPostProvider).current, 'id50');
        expect(stepperEnabled(tester), isFalse);
      },
    );
  });
}
