import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:geo_social/core/media/media_paths.dart';
import 'package:geo_social/core/media/post_image_resolver.dart';
import 'package:geo_social/core/models/post.dart';
import 'package:geo_social/core/models/signed_media.dart';
import 'package:geo_social/core/navigation/panel_ux_policy.dart';
import 'package:geo_social/features/posts/focal_post_provider.dart';
import 'package:geo_social/features/posts/ui/post_list.dart';
import 'package:geo_social/features/posts/ui/post_list_item.dart';

import '../../../support/fixtures.dart';

List<Post> _posts(int n) =>
    List.generate(n, (i) => buildPost(id: 'p$i', body: 'body $i'));

/// Same as [_posts], but the item at [photoIndex] carries an image — a
/// stand-in for a tall photo card among otherwise plain text-run posts.
List<Post> _postsWithPhotoAt(int n, int photoIndex) => List.generate(
  n,
  (i) => buildPost(
    id: 'p$i',
    body: 'body $i',
    image: i == photoIndex ? media('posts/photo.jpg') : null,
  ),
);

/// The smallest possible valid PNG: a 1x1 transparent pixel — real bytes for
/// [MemoryImage] to decode without touching the network (mirrors
/// post_list_item_test.dart's fixture for the same purpose).
const _kTransparentPixelBytes = <int>[
  0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, //
  0x00, 0x00, 0x00, 0x0D, 0x49, 0x48, 0x44, 0x52, //
  0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x01, //
  0x08, 0x06, 0x00, 0x00, 0x00, 0x1F, 0x15, 0xC4, //
  0x89, 0x00, 0x00, 0x00, 0x0A, 0x49, 0x44, 0x41, //
  0x54, 0x78, 0x9C, 0x63, 0x00, 0x01, 0x00, 0x00, //
  0x05, 0x00, 0x01, 0x0D, 0x0A, 0x2D, 0xB4, 0x00, //
  0x00, 0x00, 0x00, 0x49, 0x45, 0x4E, 0x44, 0xAE, //
  0x42, 0x60, 0x82, //
];

ImageProvider _fakeImage(SignedMedia media, MediaVariant variant) =>
    MemoryImage(Uint8List.fromList(_kTransparentPixelBytes));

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

/// Same as [_pump], but fakes the image resolver (so a photo post's [Image]
/// decodes without touching the network) and pins the test surface's own
/// size, since a photo card's height is driven by [MediaQuery]'s screen
/// height, not the [PostList] viewport's own — see
/// [PostListItem._photoHeight].
Future<ProviderContainer> _pumpWithPhotoSupport(
  WidgetTester tester, {
  required List<Post> posts,
  required ScrollController scrollController,
  required double height,
  required Size surfaceSize,
}) async {
  tester.view.physicalSize = surfaceSize;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);

  final container = ProviderContainer(
    overrides: [postImageResolverProvider.overrideWithValue(_fakeImage)],
  );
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
              scrollController: scrollController,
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
      'a tall card seats at the ceiling: its top edge lands at '
      'kStepperLandingOffset, tall enough that it still contains the line '
      'from there',
      (tester) async {
        final controller = ScrollController();
        addTearDown(controller.dispose);
        // A very tall screen exaggerates the photo block's derived height
        // (MediaQuery height × mediumFraction × kListPhotoViewportFraction)
        // so it comfortably clears the ceiling-to-line distance regardless
        // of exact policy/fraction values — the point under test is the
        // landing formula, not the photo sizing rule.
        const surfaceSize = Size(400, 2400);
        final container = await _pumpWithPhotoSupport(
          tester,
          posts: _postsWithPhotoAt(10, 3),
          scrollController: controller,
          height: 400,
          surfaceSize: surfaceSize,
        );
        await tester.pumpAndSettle();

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
      'a short card seats at the line clearance: landing it at the ceiling '
      "would push its bottom above the line, so it stops kStepperLineClearancePx "
      'short of the ceiling instead',
      (tester) async {
        final controller = ScrollController();
        addTearDown(controller.dispose);
        // A tall list viewport pushes the reading line far enough down that
        // an ordinary (2-line-clamped) text card can never reach it from
        // kStepperLandingOffset — the floor branch is the only one that can
        // apply here, for any plausible card height. The test surface itself
        // is sized to match so the SizedBox below isn't clipped by the
        // default (much shorter) test window.
        const viewportHeight = 1800.0;
        tester.view.physicalSize = const Size(400, viewportHeight + 200);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        final container = await _pump(
          tester,
          posts: _posts(20),
          scrollController: controller,
          height: viewportHeight,
        );
        await tester.pumpAndSettle();

        container.read(postStepRequestProvider.notifier).request('p8');
        await tester.pumpAndSettle();

        final viewportTop = tester.getTopLeft(find.byType(PostList)).dy;
        final itemTop = tester
            .getTopLeft(
              find.ancestor(
                of: find.text('body 8'),
                matching: find.byType(PostListItem),
              ),
            )
            .dy;
        final line = viewportHeight * kFocalLineFraction;
        expect(
          itemTop - viewportTop,
          moreOrLessEquals(line - kStepperLineClearancePx),
        );
      },
    );

    group('only-upward invariant', () {
      /// Scrolls forward, requests a step to an already-passed post (so its
      /// computed landing spot sits below where it currently is — the
      /// scroll delta needed to reach that spot is negative), and asserts
      /// the list is left where it was rather than scrolling backward to
      /// push the post down to it.
      Future<void> expectNoBackwardScroll(
        WidgetTester tester,
        double viewportHeight,
      ) async {
        final controller = ScrollController();
        addTearDown(controller.dispose);
        final container = await _pump(
          tester,
          posts: _posts(30),
          scrollController: controller,
          height: viewportHeight,
        );
        await tester.pumpAndSettle();

        controller.jumpTo(controller.position.maxScrollExtent * 0.6);
        await tester.pump();
        await tester.pump();
        final offsetBeforeStep = controller.offset;

        container.read(postStepRequestProvider.notifier).request('p0');
        await tester.pumpAndSettle();

        expect(controller.offset, greaterThanOrEqualTo(offsetBeforeStep));
      }

      const policy = PanelUxPolicy();
      const screenHeight = 800.0;

      testWidgets('never scrolls backward at the medium detent', (
        tester,
      ) async {
        await expectNoBackwardScroll(
          tester,
          screenHeight * policy.mediumFraction,
        );
      });

      testWidgets('never scrolls backward at the large detent', (
        tester,
      ) async {
        await expectNoBackwardScroll(
          tester,
          screenHeight * policy.largeFraction,
        );
      });
    });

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
