import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:geo_social/models/post.dart';
import 'package:geo_social/models/post_stats.dart';
import 'package:geo_social/widgets/posts/card_stack.dart';

List<Post> _posts(int count) => List.generate(
      count,
      (i) => Post(
        id: '$i',
        userId: 'u$i',
        username: 'user$i',
        body: 'post body $i',
        lat: 51.5074,
        lng: -0.1278,
        createdAt: DateTime(2026, 5, 23, 12, 0),
        mediaUrls: const [],
      ),
    );

Map<String, PostStats> _stats(int count) => {
      for (var i = 0; i < count; i++)
        '$i': PostStats(postId: '$i', upvotes: 0, downvotes: 0, commentCount: 0),
    };

Widget _wrap(Widget child) =>
    ProviderScope(child: MaterialApp(home: Scaffold(body: child)));

void main() {
  group('CardStack', () {
    group('given multiple posts', () {
      testWidgets('when rendered, then the first post is visible',
          (tester) async {
        final controller = CardStackController();
        await tester.pumpWidget(_wrap(CardStack(
            posts: _posts(3), stats: _stats(3), controller: controller, onDismiss: () {})));
        expect(find.text('post body 0'), findsOneWidget);
      });

      testWidgets('when navigated forward, then the next post is visible',
          (tester) async {
        final controller = CardStackController();
        await tester.pumpWidget(_wrap(CardStack(
            posts: _posts(3), stats: _stats(3), controller: controller, onDismiss: () {})));
        controller.next();
        await tester.pump();
        expect(find.text('post body 1'), findsOneWidget);
      });

      testWidgets(
          'when navigated forward then back, then the first post is visible',
          (tester) async {
        final controller = CardStackController();
        await tester.pumpWidget(_wrap(CardStack(
            posts: _posts(3), stats: _stats(3), controller: controller, onDismiss: () {})));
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
            posts: _posts(1), stats: _stats(1), controller: controller, onDismiss: () {})));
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
            posts: _posts(2), stats: _stats(2), controller: controller, onDismiss: () {})));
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
            posts: _posts(3), stats: _stats(3), controller: controller, onDismiss: () {})));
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
          stats: _stats(1),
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
