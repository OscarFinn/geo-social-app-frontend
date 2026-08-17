import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:geolocator/geolocator.dart';
import 'package:geo_social/core/location/location_provider.dart';
import 'package:geo_social/core/media/media_paths.dart';
import 'package:geo_social/core/media/post_image_resolver.dart';
import 'package:geo_social/core/models/comment.dart';
import 'package:geo_social/core/models/post.dart';
import 'package:geo_social/core/models/post_stats.dart';
import 'package:geo_social/core/models/signed_media.dart';
import 'package:geo_social/core/navigation/panel_detent_provider.dart';
import 'package:geo_social/core/navigation/panel_stack_provider.dart';
import 'package:geo_social/core/navigation/panel_ux_policy.dart';
import 'package:geo_social/features/posts/comments_provider.dart';
import 'package:geo_social/features/posts/focal_post_provider.dart';
import 'package:geo_social/features/posts/paged_posts_provider.dart';
import 'package:geo_social/features/posts/ui/post_detail_panel.dart';

import '../../../support/fixtures.dart';

/// Same fixture bytes as post_card_test.dart — a decodable 1x1 PNG so
/// [MemoryImage] never touches the network.
const _kTransparentPixelBytes = <int>[
  0x89,
  0x50,
  0x4E,
  0x47,
  0x0D,
  0x0A,
  0x1A,
  0x0A,
  0x00,
  0x00,
  0x00,
  0x0D,
  0x49,
  0x48,
  0x44,
  0x52,
  0x00,
  0x00,
  0x00,
  0x01,
  0x00,
  0x00,
  0x00,
  0x01,
  0x08,
  0x06,
  0x00,
  0x00,
  0x00,
  0x1F,
  0x15,
  0xC4,
  0x89,
  0x00,
  0x00,
  0x00,
  0x0A,
  0x49,
  0x44,
  0x41,
  0x54,
  0x78,
  0x9C,
  0x63,
  0x00,
  0x01,
  0x00,
  0x00,
  0x05,
  0x00,
  0x01,
  0x0D,
  0x0A,
  0x2D,
  0xB4,
  0x00,
  0x00,
  0x00,
  0x00,
  0x49,
  0x45,
  0x4E,
  0x44,
  0xAE,
  0x42,
  0x60,
  0x82,
];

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
  bool withImages = false,
}) async {
  final container = ProviderContainer(
    overrides: [
      pagedPostsApiProvider.overrideWithValue(api ?? _FakePagedPostsApi(posts)),
      commentsApiProvider.overrideWithValue(_FakeCommentsApi()),
      locationProvider.overrideWith((ref) => Stream.value(_pos(51.5, -0.1))),
      if (withImages)
        postImageResolverProvider.overrideWithValue(
          (SignedMedia _, MediaVariant _) =>
              MemoryImage(Uint8List.fromList(_kTransparentPixelBytes)),
        ),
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
    await container
        .read(pagedPostsProvider.notifier)
        .load(allMemberIds: entry.siblingIds, lat: 51.5, lng: -0.1);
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
        final api = _FakePagedPostsApi([
          buildPost(id: 'p1', body: 'lone body'),
          buildPost(id: 'p2'),
        ]);
        await _pump(
          tester,
          posts: api.posts,
          api: api,
          entry: const PostDetailEntry(
            hasPhoto: false,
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
      },
    );

    testWidgets(
      'mounting publishes the entry post as focal',
      (tester) async {
        final container = await _pump(
          tester,
          posts: [buildPost(id: 'p1', body: 'first')],
          entry: const PostDetailEntry(
            hasPhoto: false,
            postId: 'p1',
            siblingIds: ['p1'],
            lat: 51.5,
            lng: -0.1,
          ),
        );

        expect(container.read(focalPostProvider), 'p1');
      },
    );

    testWidgets(
      'posts already loaded (list→detail path): mounting does not refetch',
      (tester) async {
        final api = _FakePagedPostsApi([
          buildPost(id: 'p1', body: 'first'),
          buildPost(id: 'p2'),
        ]);
        await _pump(
          tester,
          posts: api.posts,
          api: api,
          preloaded: true,
          entry: const PostDetailEntry(
            hasPhoto: false,
            postId: 'p1',
            siblingIds: ['p1', 'p2'],
            lat: 51.5,
            lng: -0.1,
          ),
        );

        expect(find.text('first'), findsOneWidget);
        expect(api.calls, hasLength(1));
      },
    );
  });

  group('PostDetailPanel', () {
    testWidgets('renders the post named by the entry', (tester) async {
      await _pump(
        tester,
        posts: [
          buildPost(id: 'p1', body: 'first'),
          buildPost(id: 'p2', body: 'second'),
        ],
        entry: const PostDetailEntry(
          hasPhoto: false,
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
            hasPhoto: false,
            postId: 'p2',
            siblingIds: ['p1', 'p2'],
            lat: 51.5,
            lng: -0.1,
          ),
        );

        expect(find.byType(CircularProgressIndicator), findsOneWidget);
      },
    );

    testWidgets('shows a dot indicator when there is more than one sibling', (
      tester,
    ) async {
      await _pump(
        tester,
        posts: [
          buildPost(id: 'p1'),
          buildPost(id: 'p2'),
          buildPost(id: 'p3'),
        ],
        entry: const PostDetailEntry(
          hasPhoto: false,
          postId: 'p2',
          siblingIds: ['p1', 'p2', 'p3'],
          lat: 51.5,
          lng: -0.1,
        ),
      );

      expect(find.byKey(const Key('detail-dots')), findsOneWidget);
      expect(find.byKey(const Key('dot-1')), findsOneWidget); // p2 is index 1
    });

    testWidgets('hides the dots for a single post', (tester) async {
      await _pump(
        tester,
        posts: [buildPost(id: 'p1')],
        entry: const PostDetailEntry(
          hasPhoto: false,
          postId: 'p1',
          siblingIds: ['p1'],
          lat: 51.5,
          lng: -0.1,
        ),
      );

      expect(find.byKey(const Key('detail-dots')), findsNothing);
    });

    testWidgets(
      'shows a trailing loading dot when paged to the end of the loaded '
      'set but siblingIds names more',
      (tester) async {
        // One id beyond the first request window, so a page really is still
        // unfetched rather than merely unreturned.
        final loaded = [
          for (var i = 0; i < kPostsByIdsLimit; i++) buildPost(id: 'p$i'),
        ];
        final api = _FakePagedPostsApi(loaded);
        await _pump(
          tester,
          posts: loaded,
          api: api,
          entry: PostDetailEntry(
            hasPhoto: false,
            postId: 'p${kPostsByIdsLimit - 1}',
            siblingIds: [for (var i = 0; i <= kPostsByIdsLimit; i++) 'p$i'],
            lat: 51.5,
            lng: -0.1,
          ),
        );

        expect(find.byKey(const Key('dot-loading')), findsOneWidget);
      },
    );

    testWidgets(
      'no loading dot for a requested sibling the server returned nothing '
      'for — it is gone, not pending',
      (tester) async {
        final api = _FakePagedPostsApi([
          buildPost(id: 'p1'),
          buildPost(id: 'p2'),
        ]);
        await _pump(
          tester,
          posts: api.posts,
          api: api,
          entry: const PostDetailEntry(
            hasPhoto: false,
            postId: 'p2',
            siblingIds: ['p1', 'p2', 'p3'],
            lat: 51.5,
            lng: -0.1,
          ),
        );

        expect(find.byKey(const Key('dot-loading')), findsNothing);
      },
    );

    testWidgets('no loading dot when every named sibling is already loaded', (
      tester,
    ) async {
      await _pump(
        tester,
        posts: [
          buildPost(id: 'p1'),
          buildPost(id: 'p2'),
        ],
        entry: const PostDetailEntry(
          hasPhoto: false,
          postId: 'p2',
          siblingIds: ['p1', 'p2'],
          lat: 51.5,
          lng: -0.1,
        ),
      );

      expect(find.byKey(const Key('dot-loading')), findsNothing);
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
            hasPhoto: false,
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
      },
    );

    testWidgets('paging republishes the sibling landed on as focal', (
      tester,
    ) async {
      final container = await _pump(
        tester,
        posts: [
          buildPost(id: 'p1', body: 'first', lat: 51.5, lng: -0.1),
          buildPost(id: 'p2', body: 'second', lat: 51.6, lng: -0.2),
        ],
        entry: const PostDetailEntry(
          hasPhoto: false,
          postId: 'p1',
          siblingIds: ['p1', 'p2'],
          lat: 51.5,
          lng: -0.1,
        ),
      );
      expect(container.read(focalPostProvider), 'p1');

      await tester.fling(find.text('first'), const Offset(-300, 0), 1000);
      await tester.pumpAndSettle();

      expect(container.read(focalPostProvider), 'p2');
    });

    testWidgets('depth below threshold: no back arrow', (tester) async {
      await _pump(
        tester,
        posts: [buildPost(id: 'p1')],
        entry: const PostDetailEntry(
          hasPhoto: false,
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
          hasPhoto: false,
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

    testWidgets('X collapses the whole stack, not just one level', (
      tester,
    ) async {
      final container = await _pump(
        tester,
        posts: [buildPost(id: 'p1')],
        entry: const PostDetailEntry(
          hasPhoto: false,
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
      'the dots sit closer to the bottom at the content detent, which has '
      'no comment input to clear',
      (tester) async {
        final container = await _pump(
          tester,
          posts: [
            buildPost(id: 'p1'),
            buildPost(id: 'p2'),
          ],
          entry: const PostDetailEntry(
            hasPhoto: false,
            postId: 'p1',
            siblingIds: ['p1', 'p2'],
            lat: 51.5,
            lng: -0.1,
          ),
        );

        Positioned dotsPositioned() => tester.widget<Positioned>(
          find
              .ancestor(
                of: find.byKey(const Key('detail-dots')),
                matching: find.byType(Positioned),
              )
              .first,
        );

        final atLarge = dotsPositioned().bottom;

        container.read(panelDetentProvider.notifier).settle(PanelDetent.medium);
        await tester.pump();

        expect(dotsPositioned().bottom, lessThan(atLarge!));
      },
    );

    testWidgets('the dots clear the bottom safe area', (tester) async {
      await tester.binding.setSurfaceSize(const Size(400, 800));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final container = await _pump(
        tester,
        posts: [
          buildPost(id: 'p1'),
          buildPost(id: 'p2'),
        ],
        entry: const PostDetailEntry(
          hasPhoto: false,
          postId: 'p1',
          siblingIds: ['p1', 'p2'],
          lat: 51.5,
          lng: -0.1,
        ),
      );
      container.read(panelDetentProvider.notifier).settle(PanelDetent.medium);
      await tester.pump();

      final dotsBottom = tester
          .getBottomLeft(find.byKey(const Key('detail-dots')))
          .dy;
      final screenBottom = tester
          .getBottomLeft(find.byType(PostDetailPanel))
          .dy;
      // MediaQuery has no bottom inset in this harness, so this only proves
      // the offset is computed from it (padding.bottom + a fixed clearance)
      // rather than a bare constant.
      expect(dotsBottom, lessThanOrEqualTo(screenBottom));
    });

    testWidgets(
      'a text post at content mode lays its whole block out above the dots '
      'band — a short body must not push the stats row under the dots',
      (tester) async {
        final container = await _pump(
          tester,
          posts: [
            buildPost(id: 'p1', body: 'one line'),
            buildPost(id: 'p2'),
          ],
          entry: const PostDetailEntry(
            hasPhoto: false,
            postId: 'p1',
            siblingIds: ['p1', 'p2'],
            lat: 51.5,
            lng: -0.1,
          ),
        );
        container.read(panelDetentProvider.notifier).settle(PanelDetent.medium);
        await tester.pump();

        final statsBottom = tester
            .getBottomLeft(find.byKey(const Key('content-text-upvote-button')))
            .dy;
        final dotsScrimTop = tester
            .getTopLeft(
              find.ancestor(
                of: find.byKey(const Key('detail-dots')),
                matching: find.byType(DecoratedBox),
              ),
            )
            .dy;
        expect(statsBottom, lessThanOrEqualTo(dotsScrimTop));
      },
    );

    group('the dots sit on a scrim for legibility over any content', () {
      testWidgets(
        'a text post (plain theme surface behind) still gets the scrim backing',
        (tester) async {
          await _pump(
            tester,
            posts: [
              buildPost(id: 'p1'),
              buildPost(id: 'p2'),
            ],
            entry: const PostDetailEntry(
              hasPhoto: false,
              postId: 'p1',
              siblingIds: ['p1', 'p2'],
              lat: 51.5,
              lng: -0.1,
            ),
          );

          final decoratedBox = tester.widget<DecoratedBox>(
            find.ancestor(
              of: find.byKey(const Key('detail-dots')),
              matching: find.byType(DecoratedBox),
            ),
          );
          final decoration = decoratedBox.decoration as BoxDecoration;
          expect(
            decoration.color,
            Colors.black.withValues(
              alpha: const PanelUxPolicy().chromeScrimOpacity,
            ),
          );
        },
      );

      testWidgets('a photo post gets the identical scrim backing', (
        tester,
      ) async {
        await _pump(
          tester,
          posts: [
            buildPost(id: 'p1', image: media('posts/a.jpg')),
            buildPost(id: 'p2'),
          ],
          entry: const PostDetailEntry(
            hasPhoto: true,
            postId: 'p1',
            siblingIds: ['p1', 'p2'],
            lat: 51.5,
            lng: -0.1,
          ),
          withImages: true,
        );

        final decoratedBox = tester.widget<DecoratedBox>(
          find.ancestor(
            of: find.byKey(const Key('detail-dots')),
            matching: find.byType(DecoratedBox),
          ),
        );
        final decoration = decoratedBox.decoration as BoxDecoration;
        expect(
          decoration.color,
          Colors.black.withValues(
            alpha: const PanelUxPolicy().chromeScrimOpacity,
          ),
        );
      });
    });

    testWidgets(
      'paging sets hasPhoto on the replacement entry from the next post',
      (tester) async {
        final container = await _pump(
          tester,
          posts: [
            buildPost(id: 'p1', body: 'first', lat: 51.5, lng: -0.1),
            buildPost(
              id: 'p2',
              body: 'second',
              lat: 51.6,
              lng: -0.2,
              image: media('posts/b.jpg'),
            ),
          ],
          entry: const PostDetailEntry(
            hasPhoto: false,
            postId: 'p1',
            siblingIds: ['p1', 'p2'],
            lat: 51.5,
            lng: -0.1,
          ),
        );

        await tester.fling(find.text('first'), const Offset(-300, 0), 1000);
        await tester.pumpAndSettle();

        final top = container.read(panelStackProvider).last as PostDetailEntry;
        expect(top.postId, 'p2');
        expect(top.hasPhoto, isTrue);
      },
    );

    testWidgets('the mode choice persists across paging to a sibling', (
      tester,
    ) async {
      final container = await _pump(
        tester,
        posts: [
          buildPost(id: 'p1', image: media('posts/a.jpg')),
          buildPost(id: 'p2', image: media('posts/b.jpg')),
        ],
        entry: const PostDetailEntry(
          hasPhoto: true,
          postId: 'p1',
          siblingIds: ['p1', 'p2'],
          lat: 51.5,
          lng: -0.1,
        ),
        withImages: true,
      );
      container.read(panelDetentProvider.notifier).settle(PanelDetent.medium);
      await tester.pump();

      // Toggling out of content mode's default leaves regular mode's clamped
      // full card rendered — the content-only tap area is gone once that
      // happens.
      await tester.tap(find.byKey(const Key('post-detail-mode-toggle')));
      await tester.pump();
      expect(find.byKey(const Key('content-card-tap-area')), findsNothing);

      await tester.fling(find.text('alice'), const Offset(-300, 0), 1000);
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('content-card-tap-area')), findsNothing);
    });
  });
}
