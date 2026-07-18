import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:geo_social/core/media/media_paths.dart';
import 'package:geo_social/core/media/post_image_resolver.dart';
import 'package:geo_social/core/models/post.dart';
import 'package:geo_social/core/models/signed_media.dart';
import 'package:geo_social/core/navigation/panel_detent_provider.dart';
import 'package:geo_social/core/navigation/panel_ux_policy.dart';
import 'package:geo_social/features/posts/ui/card_stack.dart';

import '../../../support/fixtures.dart';

List<Post> _posts(int count) => List.generate(
      count,
      (i) => buildPost(
        id: '$i',
        userId: 'u$i',
        username: 'user$i',
        body: 'post body $i',
        lat: 51.5074,
        lng: -0.1278,
      ),
    );

/// Same fixture bytes as post_card_test.dart — a decodable 1x1 PNG so
/// [MemoryImage] never touches the network.
const _kTransparentPixelBytes = <int>[
  0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x00, 0x00, 0x00, 0x0D,
  0x49, 0x48, 0x44, 0x52, 0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x01,
  0x08, 0x06, 0x00, 0x00, 0x00, 0x1F, 0x15, 0xC4, 0x89, 0x00, 0x00, 0x00,
  0x0A, 0x49, 0x44, 0x41, 0x54, 0x78, 0x9C, 0x63, 0x00, 0x01, 0x00, 0x00,
  0x05, 0x00, 0x01, 0x0D, 0x0A, 0x2D, 0xB4, 0x00, 0x00, 0x00, 0x00, 0x49,
  0x45, 0x4E, 0x44, 0xAE, 0x42, 0x60, 0x82,
];

Widget _wrap(Widget child) =>
    ProviderScope(child: MaterialApp(home: Scaffold(body: child)));

void main() {
  group('CardStack', () {
    group('given multiple posts', () {
      testWidgets('when rendered, then the first post is visible',
          (tester) async {
        final controller = CardStackController();
        await tester.pumpWidget(
            _wrap(CardStack(posts: _posts(3), controller: controller)));
        expect(find.text('post body 0'), findsOneWidget);
      });

      testWidgets('when navigated forward, then the next post is visible',
          (tester) async {
        final controller = CardStackController();
        await tester.pumpWidget(
            _wrap(CardStack(posts: _posts(3), controller: controller)));
        controller.next();
        await tester.pump();
        expect(find.text('post body 1'), findsOneWidget);
      });

      testWidgets(
          'when navigated forward then back, then the first post is visible',
          (tester) async {
        final controller = CardStackController();
        await tester.pumpWidget(
            _wrap(CardStack(posts: _posts(3), controller: controller)));
        controller.next();
        await tester.pump();
        controller.previous();
        await tester.pump();
        expect(find.text('post body 0'), findsOneWidget);
      });
    });

    group('given a single post', () {
      testWidgets('when navigated forward, then the same post remains visible',
          (tester) async {
        final controller = CardStackController();
        await tester.pumpWidget(
            _wrap(CardStack(posts: _posts(1), controller: controller)));
        controller.next();
        await tester.pump();
        expect(find.text('post body 0'), findsOneWidget);
      });
    });

    group('given multiple posts when at the last post', () {
      testWidgets('when navigated forward, then the last post remains visible',
          (tester) async {
        final controller = CardStackController();
        await tester.pumpWidget(
            _wrap(CardStack(posts: _posts(2), controller: controller)));
        controller.next();
        await tester.pump();
        controller.next();
        await tester.pump();
        expect(find.text('post body 1'), findsOneWidget);
      });
    });

    group('given multiple posts when at the first post', () {
      testWidgets('when navigated back, then the first post remains visible',
          (tester) async {
        final controller = CardStackController();
        await tester.pumpWidget(
            _wrap(CardStack(posts: _posts(3), controller: controller)));
        controller.previous();
        await tester.pump();
        expect(find.text('post body 0'), findsOneWidget);
      });
    });

    group('given a horizontal swipe', () {
      testWidgets('when flung left, then the next post is visible',
          (tester) async {
        final controller = CardStackController();
        await tester.pumpWidget(
            _wrap(CardStack(posts: _posts(3), controller: controller)));
        await tester.fling(
            find.text('post body 0'), const Offset(-300, 0), 1000);
        await tester.pump();
        expect(find.text('post body 1'), findsOneWidget);
      });
    });

    group('given a vertical swipe down', () {
      testWidgets('when flung down, then the current post stays visible',
          (tester) async {
        final controller = CardStackController();
        await tester.pumpWidget(
            _wrap(CardStack(posts: _posts(2), controller: controller)));
        await tester.fling(
            find.byIcon(Icons.send), const Offset(0, 300), 1000);
        await tester.pump();
        expect(find.text('post body 0'), findsOneWidget);
      });
    });

    group('given a shared sheet scroll controller', () {
      testWidgets('it attaches to the visible card body only', (tester) async {
        final controller = CardStackController();
        final sheetController = ScrollController();
        addTearDown(sheetController.dispose);
        await tester.pumpWidget(_wrap(CardStack(
          posts: _posts(3),
          controller: controller,
          scrollController: sheetController,
        )));
        expect(sheetController.hasClients, isTrue);
        expect(sheetController.positions, hasLength(1));
      });
    });

    group('given the content detent with photo posts', () {
      testWidgets(
          'photoFit is an external prop: paging to a new sibling leaves it '
          'untouched — CardStack holds no fit state of its own', (tester) async {
        final container = ProviderContainer(overrides: [
          postImageResolverProvider.overrideWithValue(
            (SignedMedia _, MediaVariant _) =>
                MemoryImage(Uint8List.fromList(_kTransparentPixelBytes)),
          ),
        ]);
        addTearDown(container.dispose);
        container.read(panelDetentProvider.notifier).settle(PanelDetent.content);

        final posts = [
          buildPost(id: 'p0', image: media('posts/a.jpg')),
          buildPost(id: 'p1', image: media('posts/b.jpg')),
        ];
        final controller = CardStackController();
        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: MaterialApp(
              home: Scaffold(
                body: CardStack(
                  posts: posts,
                  controller: controller,
                  photoFit: BoxFit.contain,
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(tester.widget<Image>(find.byType(Image)).fit, BoxFit.contain);

        controller.next();
        await tester.pumpAndSettle();

        expect(tester.widget<Image>(find.byType(Image)).fit, BoxFit.contain);
      });

      testWidgets(
          'tapping the fullscreen toggle calls onPhotoFitChanged with the '
          'flipped fit rather than mutating any internal state', (tester) async {
        final container = ProviderContainer(overrides: [
          postImageResolverProvider.overrideWithValue(
            (SignedMedia _, MediaVariant _) =>
                MemoryImage(Uint8List.fromList(_kTransparentPixelBytes)),
          ),
        ]);
        addTearDown(container.dispose);
        container.read(panelDetentProvider.notifier).settle(PanelDetent.content);

        BoxFit? notified;
        final controller = CardStackController();
        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: MaterialApp(
              home: Scaffold(
                body: CardStack(
                  posts: [buildPost(id: 'p0', image: media('posts/a.jpg'))],
                  controller: controller,
                  photoFit: BoxFit.cover,
                  onPhotoFitChanged: (fit) => notified = fit,
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        await tester.tap(find.byKey(const Key('content-fit-toggle')));
        await tester.pump();

        expect(notified, BoxFit.contain);
        // Unchanged: CardStack/PostCard don't self-manage the value.
        expect(tester.widget<Image>(find.byType(Image)).fit, BoxFit.cover);
      });
    });
  });
}
