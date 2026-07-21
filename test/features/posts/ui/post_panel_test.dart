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
  String? initialScrollPostId,
}) => tester.pumpWidget(
  ProviderScope(
    child: MaterialApp(
      home: Scaffold(
        body: PostPanel(
          posts: posts.cast(),
          onTap: onTap ?? (_) {},
          scrollController: scrollController,
          topPadding: topPadding,
          initialScrollPostId: initialScrollPostId,
        ),
      ),
    ),
  ),
);

void main() {
  group('PostPanel tap', () {
    testWidgets('tapping a list item calls onTap with its index', (
      tester,
    ) async {
      int? tapped;
      await _pump(
        tester,
        posts: [
          buildPost(id: 'p1', body: 'first'),
          buildPost(id: 'p2', body: 'second'),
        ],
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
        posts: [
          buildPost(id: 'p1'),
          buildPost(id: 'p2'),
        ],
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
      },
    );
  });

  group('PostPanel topPadding', () {
    testWidgets('pushes the first list item down by exactly the given amount', (
      tester,
    ) async {
      await _pump(
        tester,
        posts: [buildPost(id: 'p1', body: 'first')],
      );
      final baseline = tester.getTopLeft(find.text('first')).dy;

      await _pump(
        tester,
        posts: [buildPost(id: 'p1', body: 'first')],
        topPadding: 56,
      );
      final padded = tester.getTopLeft(find.text('first')).dy;

      expect(padded - baseline, 56);
    });

    testWidgets(
      'the padding lives on the ListView itself, not a wrapper outside it',
      (tester) async {
        await _pump(
          tester,
          posts: [buildPost(id: 'p1', body: 'first')],
          topPadding: 56,
        );

        // A Padding wrapper sits outside the scrollable's hit-test area, which
        // would dead-zone drags started in the padded strip (see the drag test
        // below) — the fix moves the padding onto the ListView's own layout.
        expect(
          find.ancestor(
            of: find.byType(ListView),
            matching: find.byType(Padding),
          ),
          findsNothing,
        );
        final list = tester.widget<ListView>(find.byType(ListView));
        expect(list.padding, const EdgeInsets.only(top: 56));
      },
    );

    testWidgets(
      'a drag started within the top padding strip reaches the scrollable',
      (tester) async {
        final controller = ScrollController();
        addTearDown(controller.dispose);
        await _pump(
          tester,
          posts: List.generate(
            20,
            (i) => buildPost(id: 'p$i', body: 'post $i'),
          ),
          scrollController: controller,
          topPadding: 56,
        );

        // A point 20px from the panel's top edge: inside the 56px padded strip
        // where no list item paints, but — once the padding lives on the
        // ListView — still inside its hit-test area.
        final panelTop = tester.getTopLeft(find.byType(PostPanel));
        await tester.dragFrom(
          panelTop + const Offset(20, 20),
          const Offset(0, -300),
        );
        await tester.pump();

        expect(controller.offset, greaterThan(0));
      },
    );
  });

  group('PostPanel initial scroll target', () {
    testWidgets('a target beyond the visible window jumps the list forward', (
      tester,
    ) async {
      await tester.binding.setSurfaceSize(const Size(400, 800));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final controller = ScrollController();
      addTearDown(controller.dispose);

      await _pump(
        tester,
        posts: List.generate(30, (i) => buildPost(id: 'id$i', body: 'body $i')),
        scrollController: controller,
        initialScrollPostId: 'id15',
      );
      await tester.pump();

      expect(controller.offset, greaterThan(0));
    });

    testWidgets('a target naming the first post leaves the offset at 0', (
      tester,
    ) async {
      final controller = ScrollController();
      addTearDown(controller.dispose);

      await _pump(
        tester,
        posts: List.generate(30, (i) => buildPost(id: 'id$i', body: 'body $i')),
        scrollController: controller,
        initialScrollPostId: 'id0',
      );
      await tester.pump();

      expect(controller.offset, 0);
    });

    testWidgets('a target id absent from posts leaves the offset at 0', (
      tester,
    ) async {
      final controller = ScrollController();
      addTearDown(controller.dispose);

      await _pump(
        tester,
        posts: List.generate(30, (i) => buildPost(id: 'id$i', body: 'body $i')),
        scrollController: controller,
        initialScrollPostId: 'not-a-real-id',
      );
      await tester.pump();

      expect(controller.offset, 0);
    });
  });
}
