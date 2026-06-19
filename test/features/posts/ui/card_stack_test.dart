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
        await tester.pumpWidget(_wrap(CardStack(
            posts: _posts(3), controller: controller, onDismiss: () {})));
        expect(find.text('post body 0'), findsOneWidget);
      });

      testWidgets('when navigated forward, then the next post is visible',
          (tester) async {
        final controller = CardStackController();
        await tester.pumpWidget(_wrap(CardStack(
            posts: _posts(3), controller: controller, onDismiss: () {})));
        controller.next();
        await tester.pump();
        expect(find.text('post body 1'), findsOneWidget);
      });

      testWidgets(
          'when navigated forward then back, then the first post is visible',
          (tester) async {
        final controller = CardStackController();
        await tester.pumpWidget(_wrap(CardStack(
            posts: _posts(3), controller: controller, onDismiss: () {})));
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
        await tester.pumpWidget(_wrap(CardStack(
            posts: _posts(1), controller: controller, onDismiss: () {})));
        controller.next();
        await tester.pump();
        expect(find.text('post body 0'), findsOneWidget);
      });
    });

    group('given multiple posts when at the last post', () {
      testWidgets('when navigated forward, then the last post remains visible',
          (tester) async {
        final controller = CardStackController();
        await tester.pumpWidget(_wrap(CardStack(
            posts: _posts(2), controller: controller, onDismiss: () {})));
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
        await tester.pumpWidget(_wrap(CardStack(
            posts: _posts(3), controller: controller, onDismiss: () {})));
        controller.previous();
        await tester.pump();
        expect(find.text('post body 0'), findsOneWidget);
      });
    });

    group('given the stack is visible', () {
      testWidgets('when dismissed, then onDismiss is called', (tester) async {
        var dismissed = false;
        final controller = CardStackController();
        await tester.pumpWidget(_wrap(CardStack(
          posts: _posts(1),
          controller: controller,
          onDismiss: () => dismissed = true,
        )));
        controller.dismiss();
        await tester.pump();
        expect(dismissed, isTrue);
      });
    });
  });
}
