import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:geo_social/features/posts/ui/post_panel.dart';

import '../../../support/fixtures.dart';

Future<void> _pump(
  WidgetTester tester, {
  required List<dynamic> posts,
  VoidCallback? onBack,
  VoidCallback? onDismiss,
  bool startInCardView = false,
  ScrollController? scrollController,
}) =>
    tester.pumpWidget(
      ProviderScope(
        child: MaterialApp(
          home: Scaffold(
            body: PostPanel(
              posts: posts.cast(),
              onDismiss: onDismiss ?? () {},
              onReturnToDefault: () {},
              onCentreOnPost: (_) {},
              onBack: onBack,
              startInCardView: startInCardView,
              scrollController: scrollController,
            ),
          ),
        ),
      ),
    );

void main() {
  group('PostPanel onBack', () {
    testWidgets('null onBack: no back arrow in list mode', (tester) async {
      await _pump(tester, posts: [buildPost(id: 'p1'), buildPost(id: 'p2')]);
      expect(find.byIcon(Icons.arrow_back), findsNothing);
    });

    testWidgets('non-null onBack: back arrow shown in list mode and fires on tap',
        (tester) async {
      var called = false;
      await _pump(
        tester,
        posts: [buildPost(id: 'p1'), buildPost(id: 'p2')],
        onBack: () => called = true,
      );

      expect(find.byIcon(Icons.arrow_back), findsOneWidget);
      await tester.tap(find.byIcon(Icons.arrow_back));
      expect(called, isTrue);
    });

    testWidgets(
        'non-null onBack in card mode with multiple posts: list toggle wins, no back arrow',
        (tester) async {
      await _pump(
        tester,
        posts: [buildPost(id: 'p1'), buildPost(id: 'p2')],
        onBack: () {},
        startInCardView: true,
      );

      expect(find.byIcon(Icons.list), findsOneWidget);
      expect(find.byIcon(Icons.arrow_back), findsNothing);
    });

    testWidgets(
        'non-null onBack in card mode with a single post: back arrow shown (no list to return to)',
        (tester) async {
      var called = false;
      await _pump(
        tester,
        posts: [buildPost(id: 'p1')],
        onBack: () => called = true,
        startInCardView: true,
      );

      expect(find.byIcon(Icons.list), findsNothing);
      expect(find.byIcon(Icons.arrow_back), findsOneWidget);
      await tester.tap(find.byIcon(Icons.arrow_back));
      expect(called, isTrue);
    });
  });

  group('PostPanel retired drag gestures', () {
    testWidgets(
        'card mode: dragging down on the card body does not return to the list',
        (tester) async {
      await _pump(
        tester,
        posts: [buildPost(id: 'p1'), buildPost(id: 'p2')],
        startInCardView: true,
      );

      // Flung from the comment-input row: card regions outside the body
      // scrollable were the only ones the old gesture could still claim.
      await tester.fling(find.byIcon(Icons.send), const Offset(0, 300), 1000);
      await tester.pump();

      expect(find.byIcon(Icons.list), findsOneWidget);
      expect(find.text('1 / 2'), findsOneWidget);
    });

    testWidgets('list mode: dragging down on the list does not dismiss the panel',
        (tester) async {
      var dismissed = false;
      await _pump(
        tester,
        posts: [buildPost(id: 'p1'), buildPost(id: 'p2')],
        onDismiss: () => dismissed = true,
      );

      await tester.fling(find.byType(ListView), const Offset(0, 300), 1000);
      await tester.pump();

      expect(dismissed, isFalse);
    });
  });

  group('PostPanel scroll-edge handoff', () {
    testWidgets('list mode: a provided sheet controller drives the list',
        (tester) async {
      final controller = ScrollController();
      addTearDown(controller.dispose);
      await _pump(
        tester,
        posts: [buildPost(id: 'p1'), buildPost(id: 'p2')],
        scrollController: controller,
      );

      expect(controller.hasClients, isTrue);
      final list = tester.widget<ListView>(find.byType(ListView));
      expect(list.physics, isA<AlwaysScrollableScrollPhysics>());
    });

    testWidgets(
        'card mode: the provided controller attaches to the visible card body only',
        (tester) async {
      final controller = ScrollController();
      addTearDown(controller.dispose);
      await _pump(
        tester,
        posts: [buildPost(id: 'p1'), buildPost(id: 'p2'), buildPost(id: 'p3')],
        startInCardView: true,
        scrollController: controller,
      );

      expect(controller.hasClients, isTrue);
      expect(controller.positions, hasLength(1));
    });

    testWidgets(
        'empty list: the provided controller still attaches (sheet stays draggable)',
        (tester) async {
      final controller = ScrollController();
      addTearDown(controller.dispose);
      await _pump(tester, posts: [], scrollController: controller);

      expect(controller.hasClients, isTrue);
      expect(find.text('No posts here'), findsOneWidget);
    });
  });
}
