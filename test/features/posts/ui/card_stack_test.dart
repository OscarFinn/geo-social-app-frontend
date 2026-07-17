import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:geo_social/core/models/post.dart';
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
  });
}
