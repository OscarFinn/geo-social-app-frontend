import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:geo_social/core/navigation/panel_scaffold.dart';

Widget _wrap(Widget child) => MaterialApp(home: child);

void main() {
  group('PanelScaffold', () {
    testWidgets('renders the header', (tester) async {
      await tester.pumpWidget(_wrap(
        PanelScaffold(
          header: const Text('Test Header'),
          slivers: const [],
        ),
      ));
      expect(find.text('Test Header'), findsOneWidget);
    });

    testWidgets('renders sliver content', (tester) async {
      await tester.pumpWidget(_wrap(
        PanelScaffold(
          header: const Text('H'),
          slivers: const [SliverToBoxAdapter(child: Text('Body'))],
        ),
      ));
      expect(find.text('Body'), findsOneWidget);
    });

    testWidgets('CustomScrollView uses AlwaysScrollableScrollPhysics',
        (tester) async {
      await tester.pumpWidget(_wrap(
        PanelScaffold(
          header: const Text('H'),
          slivers: const [],
        ),
      ));
      final csv = tester.widget<CustomScrollView>(find.byType(CustomScrollView));
      expect(csv.physics, isA<AlwaysScrollableScrollPhysics>());
    });

    testWidgets('attaches provided scrollController to the CustomScrollView',
        (tester) async {
      final controller = ScrollController();
      addTearDown(controller.dispose);

      await tester.pumpWidget(_wrap(
        PanelScaffold(
          header: const Text('H'),
          slivers: [
            SliverList.builder(
              itemCount: 30,
              itemBuilder: (_, i) => Text('Item $i'),
            ),
          ],
          scrollController: controller,
        ),
      ));

      expect(controller.hasClients, isTrue);
    });

    testWidgets('header stays visible after scrolling list (pinned)',
        (tester) async {
      await tester.pumpWidget(_wrap(
        PanelScaffold(
          header: const Text('Pinned Header'),
          slivers: [
            SliverList.builder(
              itemCount: 50,
              itemBuilder: (_, i) => SizedBox(height: 60, child: Text('Item $i')),
            ),
          ],
        ),
      ));

      await tester.drag(find.text('Item 0'), const Offset(0, -400));
      await tester.pumpAndSettle();

      expect(find.text('Pinned Header'), findsOneWidget);
    });
  });
}
