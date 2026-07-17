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
  void Function(int index)? onTap,
  ScrollController? scrollController,
}) =>
    tester.pumpWidget(
      ProviderScope(
        child: MaterialApp(
          home: Scaffold(
            body: PostPanel(
              posts: posts.cast(),
              onDismiss: onDismiss ?? () {},
              onTap: onTap ?? (_) {},
              onBack: onBack,
              scrollController: scrollController,
            ),
          ),
        ),
      ),
    );

void main() {
  group('PostPanel header', () {
    testWidgets('null onBack: no back arrow', (tester) async {
      await _pump(tester, posts: [buildPost(id: 'p1'), buildPost(id: 'p2')]);
      expect(find.byIcon(Icons.arrow_back), findsNothing);
    });

    testWidgets('non-null onBack: back arrow shown and fires on tap',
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
  });

  group('PostPanel tap', () {
    testWidgets('tapping a list item calls onTap with its index',
        (tester) async {
      int? tapped;
      await _pump(
        tester,
        posts: [buildPost(id: 'p1', body: 'first'), buildPost(id: 'p2', body: 'second')],
        onTap: (index) => tapped = index,
      );

      await tester.tap(find.text('second'));
      expect(tapped, 1);
    });
  });

  group('PostPanel retired drag gestures', () {
    testWidgets('dragging down on the list does not dismiss the panel',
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
    testWidgets('a provided sheet controller drives the list', (tester) async {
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
