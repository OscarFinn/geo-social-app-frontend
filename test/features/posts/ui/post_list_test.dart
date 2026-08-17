import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:geo_social/core/models/post.dart';
import 'package:geo_social/features/posts/focal_post_provider.dart';
import 'package:geo_social/features/posts/ui/post_list.dart';

import '../../../support/fixtures.dart';

List<Post> _posts(int n) =>
    List.generate(n, (i) => buildPost(id: 'p$i', body: 'body $i'));

Future<ProviderContainer> _pump(
  WidgetTester tester, {
  required List<Post> posts,
  ScrollController? scrollController,
  double height = 400,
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
}
