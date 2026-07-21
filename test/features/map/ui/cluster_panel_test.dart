import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:geo_social/core/models/post.dart';
import 'package:geo_social/core/models/post_stats.dart';
import 'package:geo_social/core/navigation/panel_stack_provider.dart';
import 'package:geo_social/features/map/map_focus_provider.dart';
import 'package:geo_social/features/posts/paged_posts_provider.dart';
import 'package:geo_social/features/map/ui/cluster_panel.dart';
import 'package:geo_social/features/posts/ui/post_panel.dart';

import '../../../support/fixtures.dart';

class _FakePagedPostsApi implements PagedPostsApi {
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

Future<ProviderContainer> _pump(
  WidgetTester tester,
  List<Post> posts, {
  List<String> memberIds = const ['p1', 'p2'],
  _FakePagedPostsApi? api,
  ScrollController? scrollController,
}) async {
  final container = ProviderContainer(
    overrides: [
      pagedPostsApiProvider.overrideWithValue(api ?? _FakePagedPostsApi(posts)),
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
        await _pump(
          tester,
          const [],
          memberIds: List.generate(60, (i) => 'id$i'),
          api: api,
        );
        await tester.pumpAndSettle();

        expect(find.textContaining('of 60'), findsNothing);
        expect(find.text('body 0'), findsOneWidget);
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
            seedId: 'p1',
            memberIds: ['p1'],
            lat: 51.5,
            lng: -0.1,
            seedLat: 51.5,
            seedLng: -0.1,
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
              seedId: 's',
              memberIds: ['p1', 'p2'],
              lat: 51.5,
              lng: -0.1,
              seedLat: 51.5,
              seedLng: -0.1,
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
              seedId: 's',
              memberIds: ['p1', 'p2'],
              lat: 51.5,
              lng: -0.1,
              seedLat: 51.5,
              seedLng: -0.1,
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
          overrides: [pagedPostsApiProvider.overrideWithValue(api)],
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
}
