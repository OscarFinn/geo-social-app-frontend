import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:geo_social/features/posts/ui/post_panel.dart';

import '../../../support/fixtures.dart';

Future<void> _pump(
  WidgetTester tester, {
  required List<dynamic> posts,
  void Function(int index)? onTap,
  ScrollController? scrollController,
  double topPadding = 0,
}) =>
    tester.pumpWidget(
      ProviderScope(
        child: MaterialApp(
          home: Scaffold(
            body: PostPanel(
              posts: posts.cast(),
              onTap: onTap ?? (_) {},
              scrollController: scrollController,
              topPadding: topPadding,
            ),
          ),
        ),
      ),
    );

void main() {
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

  group('PostPanel topPadding', () {
    testWidgets(
        'pushes the first list item down by exactly the given amount',
        (tester) async {
      await _pump(tester, posts: [buildPost(id: 'p1', body: 'first')]);
      final baseline = tester.getTopLeft(find.text('first')).dy;

      await _pump(
        tester,
        posts: [buildPost(id: 'p1', body: 'first')],
        topPadding: 56,
      );
      final padded = tester.getTopLeft(find.text('first')).dy;

      expect(padded - baseline, 56);
    });
  });
}
