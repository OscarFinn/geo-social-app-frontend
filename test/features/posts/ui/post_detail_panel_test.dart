import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:geolocator/geolocator.dart';
import 'package:geo_social/core/location/location_provider.dart';
import 'package:geo_social/core/models/comment.dart';
import 'package:geo_social/core/models/post.dart';
import 'package:geo_social/core/models/post_stats.dart';
import 'package:geo_social/core/navigation/panel_detent_provider.dart';
import 'package:geo_social/core/navigation/panel_stack_provider.dart';
import 'package:geo_social/core/navigation/panel_ux_policy.dart';
import 'package:geo_social/features/posts/comments_provider.dart';
import 'package:geo_social/features/posts/paged_posts_provider.dart';
import 'package:geo_social/features/posts/ui/post_detail_panel.dart';

import '../../../support/fixtures.dart';

class _FakePagedPostsApi implements PagedPostsApi {
  _FakePagedPostsApi(this.posts);
  final List<Post> posts;

  /// The ids of every getPostsByIds call, in order — lets tests assert the
  /// panel loads exactly once and with the right id set.
  final calls = <List<String>>[];

  @override
  Future<(List<Post>, Map<String, PostStats>)> getPostsByIds(
    List<String> ids, {
    required double lat,
    required double lng,
  }) async {
    calls.add(ids);
    return (posts, const <String, PostStats>{});
  }
}

Position _pos(double lat, double lng) => Position(
      latitude: lat,
      longitude: lng,
      timestamp: DateTime.now(),
      accuracy: 5,
      altitude: 0,
      altitudeAccuracy: 0,
      heading: 0,
      headingAccuracy: 0,
      speed: 0,
      speedAccuracy: 0,
    );

// PostCard watches commentsProvider, an AsyncNotifier that fetches over the
// network on build — fake it so widget pumps never touch a real socket.
class _FakeCommentsApi implements CommentsApi {
  @override
  Future<List<Comment>> getComments(String postId) async => [];
  @override
  Future<String> addComment(String postId, String body) async => '';
  @override
  Future<void> deleteComment(String commentId) async {}
}

Future<ProviderContainer> _pump(
  WidgetTester tester, {
  required List<Post> posts,
  required PostDetailEntry entry,
  List<PanelEntry> under = const [],
  _FakePagedPostsApi? api,
  // True mimics the list→detail path: the sibling posts are already in
  // pagedPostsProvider (loaded by the cluster list) before the panel mounts.
  // False mimics the lone-post flows, where nothing has loaded yet.
  bool preloaded = false,
}) async {
  final container = ProviderContainer(
    overrides: [
      pagedPostsApiProvider.overrideWithValue(api ?? _FakePagedPostsApi(posts)),
      commentsApiProvider.overrideWithValue(_FakeCommentsApi()),
      locationProvider.overrideWith((ref) => Stream.value(_pos(51.5, -0.1))),
    ],
  );
  addTearDown(container.dispose);
  // The live map watches location from startup, so a fix is always in by the
  // time a detail panel can mount — mirror that with a standing listener; the
  // stream's first event lands during the first pump. Awaiting the future
  // here instead deadlocks: the event needs pumped time, and the await blocks
  // the test body before any pump can run.
  container.listen(locationProvider, (_, _) {});

  if (preloaded) {
    // Hold the provider alive across the load→mount gap the way the cluster
    // list's own watch does in the real handoff (pagedPostsProvider is
    // autoDispose).
    container.listen(pagedPostsProvider, (_, _) {});
    await container.read(pagedPostsProvider.notifier).load(
          allMemberIds: entry.siblingIds,
          lat: 51.5,
          lng: -0.1,
        );
  }

  final notifier = container.read(panelStackProvider.notifier);
  for (final e in under) {
    notifier.push(e);
  }
  notifier.push(entry);

  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        home: Scaffold(body: PostDetailPanel(entry: entry)),
      ),
    ),
  );
  // Bounded pumps only — the not-yet-loaded states render a perpetual
  // CircularProgressIndicator, which pumpAndSettle can never settle over.
  // The fakes resolve in microtasks, so a couple of frames always suffice.
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 50));
  await tester.pump(const Duration(milliseconds: 50));
  return container;
}

void main() {
  group('PostDetailPanel load-on-mount', () {
    testWidgets(
        'nothing loaded (lone-post flow): mounting loads the siblings itself',
        (tester) async {
      final api = _FakePagedPostsApi(
        [buildPost(id: 'p1', body: 'lone body'), buildPost(id: 'p2')],
      );
      await _pump(
        tester,
        posts: api.posts,
        api: api,
        entry: const PostDetailEntry(
          postId: 'p1',
          siblingIds: ['p1', 'p2'],
          lat: 51.5,
          lng: -0.1,
        ),
      );

      expect(find.text('lone body'), findsOneWidget);
      expect(api.calls, [
        ['p1', 'p2'],
      ]);
    });

    testWidgets(
        'posts already loaded (list→detail path): mounting does not refetch',
        (tester) async {
      final api = _FakePagedPostsApi(
        [buildPost(id: 'p1', body: 'first'), buildPost(id: 'p2')],
      );
      await _pump(
        tester,
        posts: api.posts,
        api: api,
        preloaded: true,
        entry: const PostDetailEntry(
          postId: 'p1',
          siblingIds: ['p1', 'p2'],
          lat: 51.5,
          lng: -0.1,
        ),
      );

      expect(find.text('first'), findsOneWidget);
      expect(api.calls, hasLength(1));
    });
  });

  group('PostDetailPanel', () {
    testWidgets('renders the post named by the entry', (tester) async {
      await _pump(
        tester,
        posts: [buildPost(id: 'p1', body: 'first'), buildPost(id: 'p2', body: 'second')],
        entry: const PostDetailEntry(
          postId: 'p2',
          siblingIds: ['p1', 'p2'],
          lat: 51.5,
          lng: -0.1,
        ),
      );

      expect(find.text('second'), findsOneWidget);
      expect(find.text('first'), findsNothing);
    });

    testWidgets(
        'shows a loading indicator when the entry post id is not yet in the loaded set',
        (tester) async {
      await _pump(
        tester,
        posts: [buildPost(id: 'p1', body: 'first')],
        entry: const PostDetailEntry(
          postId: 'p2',
          siblingIds: ['p1', 'p2'],
          lat: 51.5,
          lng: -0.1,
        ),
      );

      expect(find.byType(CircularProgressIndicator), findsOneWidget);
    });

    testWidgets('shows a "n of m" counter when there is more than one sibling',
        (tester) async {
      await _pump(
        tester,
        posts: [buildPost(id: 'p1'), buildPost(id: 'p2'), buildPost(id: 'p3')],
        entry: const PostDetailEntry(
          postId: 'p2',
          siblingIds: ['p1', 'p2', 'p3'],
          lat: 51.5,
          lng: -0.1,
        ),
      );

      expect(find.byKey(const Key('detail-counter')), findsOneWidget);
      expect(
        find.descendant(
          of: find.byKey(const Key('detail-counter')),
          matching: find.text('2 / 3'),
        ),
        findsOneWidget,
      );
    });

    testWidgets('hides the counter for a single post', (tester) async {
      await _pump(
        tester,
        posts: [buildPost(id: 'p1')],
        entry: const PostDetailEntry(
          postId: 'p1',
          siblingIds: ['p1'],
          lat: 51.5,
          lng: -0.1,
        ),
      );

      expect(find.byKey(const Key('detail-counter')), findsNothing);
    });

    testWidgets(
        'paging fling replaces the top entry with the next sibling, keeping stack depth',
        (tester) async {
      final container = await _pump(
        tester,
        posts: [
          buildPost(id: 'p1', body: 'first', lat: 51.5, lng: -0.1),
          buildPost(id: 'p2', body: 'second', lat: 51.6, lng: -0.2),
        ],
        entry: const PostDetailEntry(
          postId: 'p1',
          siblingIds: ['p1', 'p2'],
          lat: 51.5,
          lng: -0.1,
        ),
      );
      expect(container.read(panelStackProvider).length, 1);

      await tester.fling(find.text('first'), const Offset(-300, 0), 1000);
      await tester.pumpAndSettle();

      expect(container.read(panelStackProvider).length, 1);
      final top = container.read(panelStackProvider).last as PostDetailEntry;
      expect(top.postId, 'p2');
      expect(top.lat, 51.6);
      expect(top.lng, -0.2);
      expect(find.text('second'), findsOneWidget);
    });

    testWidgets('depth below threshold: no back arrow', (tester) async {
      await _pump(
        tester,
        posts: [buildPost(id: 'p1')],
        entry: const PostDetailEntry(
          postId: 'p1',
          siblingIds: ['p1'],
          lat: 51.5,
          lng: -0.1,
        ),
      );

      expect(find.byKey(const Key('panel-chrome-back')), findsNothing);
    });

    testWidgets('back arrow pops one level when shown', (tester) async {
      final container = await _pump(
        tester,
        posts: [buildPost(id: 'p1')],
        entry: const PostDetailEntry(
          postId: 'p1',
          siblingIds: ['p1'],
          lat: 51.5,
          lng: -0.1,
        ),
        under: const [FriendsEntry()],
      );

      expect(find.byKey(const Key('panel-chrome-back')), findsOneWidget);
      await tester.tap(find.byKey(const Key('panel-chrome-back')));
      await tester.pumpAndSettle();

      expect(container.read(panelStackProvider), const [FriendsEntry()]);
    });

    testWidgets('X collapses the whole stack, not just one level',
        (tester) async {
      final container = await _pump(
        tester,
        posts: [buildPost(id: 'p1')],
        entry: const PostDetailEntry(
          postId: 'p1',
          siblingIds: ['p1'],
          lat: 51.5,
          lng: -0.1,
        ),
        under: const [FriendsEntry()],
      );

      await tester.tap(find.byKey(const Key('panel-chrome-close')));
      await tester.pumpAndSettle();

      expect(container.read(panelStackProvider), isEmpty);
    });

    testWidgets(
        'the counter pill sits closer to the bottom at the content detent, '
        'which has no comment input to clear', (tester) async {
      final container = await _pump(
        tester,
        posts: [buildPost(id: 'p1'), buildPost(id: 'p2')],
        entry: const PostDetailEntry(
          postId: 'p1',
          siblingIds: ['p1', 'p2'],
          lat: 51.5,
          lng: -0.1,
        ),
      );

      Positioned counterPositioned() => tester.widget<Positioned>(
            find
                .ancestor(
                  of: find.byKey(const Key('detail-counter')),
                  matching: find.byType(Positioned),
                )
                .first,
          );

      final atLarge = counterPositioned().bottom;

      container.read(panelDetentProvider.notifier).settle(PanelDetent.content);
      await tester.pump();

      expect(counterPositioned().bottom, lessThan(atLarge!));
    });
  });
}
