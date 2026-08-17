import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:geo_social/core/models/post.dart';
import 'package:geo_social/features/posts/focal_post_provider.dart';
import 'package:geo_social/features/posts/ui/post_list.dart';
import 'package:geo_social/features/posts/ui/post_list_item.dart';

import '../../../support/fixtures.dart';

List<Post> _posts(int n) =>
    List.generate(n, (i) => buildPost(id: 'p$i', body: 'body $i'));

Future<ProviderContainer> _pump(
  WidgetTester tester, {
  required List<Post> posts,
  ScrollController? scrollController,
  double height = 400,
  bool hasMore = false,
  bool isLoadingMore = false,
  VoidCallback? onLoadMore,
}) async {
  final container = ProviderContainer();
  addTearDown(container.dispose);
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        home: Scaffold(
          body: SizedBox(
            height: height,
            child: PostList(
              posts: posts,
              scrollController: scrollController ?? ScrollController(),
              onTap: (_) {},
              hasMore: hasMore,
              isLoadingMore: isLoadingMore,
              onLoadMore: onLoadMore,
            ),
          ),
        ),
      ),
    ),
  );
  return container;
}

/// Toggles [PostList] on/off in place — a stand-in for the real drill-close
/// path (a [PanelRegion] child swap driven by a provider change), so its
/// [PostList.dispose] runs mid-frame from a genuine widget-tree rebuild,
/// not from a fresh [WidgetTester.pumpWidget] root replacement.
class _ToggleHost extends StatefulWidget {
  const _ToggleHost({required this.controller, required this.posts});

  final ScrollController controller;
  final List<Post> posts;

  @override
  State<_ToggleHost> createState() => _ToggleHostState();
}

class _ToggleHostState extends State<_ToggleHost> {
  bool _showList = true;

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        TextButton(
          key: const Key('toggle-post-list'),
          onPressed: () => setState(() => _showList = !_showList),
          child: const Text('toggle'),
        ),
        SizedBox(
          height: 400,
          child: _showList
              ? PostList(
                  posts: widget.posts,
                  scrollController: widget.controller,
                  onTap: (_) {},
                )
              : const SizedBox.shrink(),
        ),
      ],
    );
  }
}

void main() {
  setUp(() => FlutterSecureStorage.setMockInitialValues({}));

  group('focal post wiring', () {
    testWidgets('an unscrolled list starts focal on the first post', (
      tester,
    ) async {
      final container = await _pump(tester, posts: _posts(10));
      await tester.pumpAndSettle();

      expect(container.read(focalPostProvider), 'p0');
    });

    testWidgets('scrolling far enough moves focal off the first post', (
      tester,
    ) async {
      final controller = ScrollController();
      addTearDown(controller.dispose);
      final container = await _pump(
        tester,
        posts: _posts(30),
        scrollController: controller,
      );
      await tester.pumpAndSettle();
      expect(container.read(focalPostProvider), 'p0');

      // Scroll well past several items' worth of height — the exact item
      // height is intrinsic (text layout), so this asserts the qualitative
      // handoff rather than a pixel-precise index.
      controller.jumpTo(controller.position.maxScrollExtent * 0.3);
      await tester.pump();
      await tester.pump();

      final focal = container.read(focalPostProvider);
      expect(focal, isNotNull);
      expect(focal, isNot('p0'));
    });

    testWidgets(
      'appending posts to the same running list leaves an unchanged focal '
      'post untouched (survives loadMore growth)',
      (tester) async {
        final controller = ScrollController();
        addTearDown(controller.dispose);
        final container = ProviderContainer();
        addTearDown(container.dispose);

        Widget build(List<Post> posts) => UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            home: Scaffold(
              body: SizedBox(
                height: 400,
                child: PostList(
                  posts: posts,
                  scrollController: controller,
                  onTap: (_) {},
                ),
              ),
            ),
          ),
        );

        await tester.pumpWidget(build(_posts(10)));
        await tester.pumpAndSettle();
        expect(container.read(focalPostProvider), 'p0');

        await tester.pumpWidget(build(_posts(20)));
        await tester.pumpAndSettle();

        expect(container.read(focalPostProvider), 'p0');
      },
    );

    testWidgets('unmounting the list clears the focal post to null', (
      tester,
    ) async {
      // Toggled by a button tap rather than a second pumpWidget call: a
      // fresh pumpWidget re-attaches the whole root, which Riverpod's
      // UncontrolledProviderScope treats as still "building" through the
      // old tree's teardown — an artefact of that call, not of removing a
      // list from a live tree the way the real drill-close path does (a
      // PanelRegion child swap driven by a provider change, i.e. exactly
      // this pattern: an in-place rebuild, not a new root).
      final container = ProviderContainer();
      addTearDown(container.dispose);
      final controller = ScrollController();
      addTearDown(controller.dispose);

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            home: Scaffold(
              body: _ToggleHost(
                controller: controller,
                posts: _posts(5),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(container.read(focalPostProvider), isNotNull);

      await tester.tap(find.byKey(const Key('toggle-post-list')));
      await tester.pumpAndSettle();

      expect(container.read(focalPostProvider), isNull);
    });

    testWidgets('an empty post list publishes no focal post', (tester) async {
      final container = await _pump(tester, posts: const []);
      await tester.pumpAndSettle();

      expect(container.read(focalPostProvider), isNull);
    });
  });

  group('load-more row', () {
    testWidgets('absent when hasMore is false', (tester) async {
      await _pump(tester, posts: _posts(3));
      await tester.pumpAndSettle();

      expect(find.text('Load more'), findsNothing);
    });

    testWidgets(
      "renders as the list's own trailing row, after the last post",
      (tester) async {
        await _pump(
          tester,
          posts: _posts(3),
          hasMore: true,
          onLoadMore: () {},
          height: 600,
        );
        await tester.pumpAndSettle();

        final lastPostBottom = tester.getBottomLeft(find.text('body 2')).dy;
        final loadMoreTop = tester.getTopLeft(find.text('Load more')).dy;
        expect(loadMoreTop, greaterThanOrEqualTo(lastPostBottom));
      },
    );

    testWidgets('shows a spinner instead of the button while loading', (
      tester,
    ) async {
      await _pump(
        tester,
        posts: _posts(3),
        hasMore: true,
        isLoadingMore: true,
        onLoadMore: () {},
        height: 600,
      );
      // Not pumpAndSettle: CircularProgressIndicator animates indefinitely.
      await tester.pump();

      expect(find.text('Load more'), findsNothing);
      expect(find.byType(CircularProgressIndicator), findsOneWidget);
    });

    testWidgets('tapping the row calls onLoadMore', (tester) async {
      var loadMoreCalls = 0;
      await _pump(
        tester,
        posts: _posts(3),
        hasMore: true,
        onLoadMore: () => loadMoreCalls++,
        height: 600,
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text('Load more'));

      expect(loadMoreCalls, 1);
    });
  });

  group('post stepper (postStepRequestProvider)', () {
    testWidgets(
      "a step request scrolls the list so the target post's top edge lands "
      'at kStepperLandingOffset',
      (tester) async {
        final controller = ScrollController();
        addTearDown(controller.dispose);
        final container = await _pump(
          tester,
          posts: _posts(10),
          scrollController: controller,
        );
        await tester.pumpAndSettle();

        // p3's estimated top (3 item-heights down) sits within the default
        // 400px viewport, so it's already laid out — the step below takes
        // the measured-geometry path, landing exactly on the constant
        // rather than an index-estimated approximation.
        container.read(postStepRequestProvider.notifier).request('p3');
        await tester.pumpAndSettle();

        final viewportTop = tester.getTopLeft(find.byType(PostList)).dy;
        final itemTop = tester
            .getTopLeft(
              find.ancestor(
                of: find.text('body 3'),
                matching: find.byType(PostListItem),
              ),
            )
            .dy;
        expect(itemTop - viewportTop, moreOrLessEquals(kStepperLandingOffset));
      },
    );

    testWidgets(
      'clears the request even when the target id is not in the list',
      (tester) async {
        final container = await _pump(tester, posts: _posts(5));
        await tester.pumpAndSettle();

        container.read(postStepRequestProvider.notifier).request('not-a-post');
        await tester.pump();

        expect(container.read(postStepRequestProvider), isNull);
      },
    );
  });
}
