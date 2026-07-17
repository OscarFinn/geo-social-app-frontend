import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:geo_social/core/navigation/panel_scaffold.dart';
import 'package:geo_social/core/navigation/panel_stack_provider.dart';

Future<ProviderContainer> _pump(
  WidgetTester tester,
  Widget scaffold, {
  List<PanelEntry> seedStack = const [],
}) async {
  final container = ProviderContainer();
  addTearDown(container.dispose);
  for (final entry in seedStack) {
    container.read(panelStackProvider.notifier).push(entry);
  }
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: MaterialApp(home: scaffold),
    ),
  );
  return container;
}

void main() {
  group('PanelScaffold', () {
    testWidgets('renders the title', (tester) async {
      await _pump(
        tester,
        const PanelScaffold(title: 'Test Header', slivers: []),
      );
      expect(find.text('Test Header'), findsOneWidget);
    });

    testWidgets('renders sliver content', (tester) async {
      await _pump(
        tester,
        const PanelScaffold(
          slivers: [SliverToBoxAdapter(child: Text('Body'))],
        ),
      );
      expect(find.text('Body'), findsOneWidget);
    });

    testWidgets('renders the trailing widget', (tester) async {
      await _pump(
        tester,
        const PanelScaffold(
          trailing: Icon(Icons.person_search),
          slivers: [],
        ),
      );
      expect(find.byIcon(Icons.person_search), findsOneWidget);
    });

    testWidgets('CustomScrollView uses AlwaysScrollableScrollPhysics',
        (tester) async {
      await _pump(tester, const PanelScaffold(slivers: []));
      final csv = tester.widget<CustomScrollView>(find.byType(CustomScrollView));
      expect(csv.physics, isA<AlwaysScrollableScrollPhysics>());
    });

    testWidgets('attaches provided scrollController to the CustomScrollView',
        (tester) async {
      final controller = ScrollController();
      addTearDown(controller.dispose);

      await _pump(
        tester,
        PanelScaffold(
          slivers: [
            SliverList.builder(
              itemCount: 30,
              itemBuilder: (_, i) => Text('Item $i'),
            ),
          ],
          scrollController: controller,
        ),
      );

      expect(controller.hasClients, isTrue);
    });

    testWidgets('header stays visible after scrolling list (pinned)',
        (tester) async {
      await _pump(
        tester,
        PanelScaffold(
          title: 'Pinned Header',
          slivers: [
            SliverList.builder(
              itemCount: 50,
              itemBuilder: (_, i) => SizedBox(height: 60, child: Text('Item $i')),
            ),
          ],
        ),
      );

      await tester.drag(find.text('Item 0'), const Offset(0, -400));
      await tester.pumpAndSettle();

      expect(find.text('Pinned Header'), findsOneWidget);
    });

    // ── Chrome derivation (docs/ux-guidelines.md §5) ──────────────────────────

    testWidgets('depth 1: only X shown; tapping it empties the stack',
        (tester) async {
      final c = await _pump(
        tester,
        const PanelScaffold(slivers: []),
        seedStack: const [FriendsEntry()],
      );

      expect(find.byIcon(Icons.close), findsOneWidget);
      expect(find.byIcon(Icons.arrow_back), findsNothing);

      await tester.tap(find.byIcon(Icons.close));
      await tester.pump();

      expect(c.read(panelStackProvider), isEmpty);
    });

    testWidgets('depth 2: back is shown and pops one level', (tester) async {
      final c = await _pump(
        tester,
        const PanelScaffold(slivers: []),
        seedStack: const [FriendsEntry(), UserSearchEntry()],
      );

      expect(find.byIcon(Icons.arrow_back), findsOneWidget);

      await tester.tap(find.byIcon(Icons.arrow_back));
      await tester.pump();

      expect(c.read(panelStackProvider), const [FriendsEntry()]);
    });

    testWidgets('depth 2: X still empties the whole stack', (tester) async {
      final c = await _pump(
        tester,
        const PanelScaffold(slivers: []),
        seedStack: const [FriendsEntry(), UserSearchEntry()],
      );

      await tester.tap(find.byIcon(Icons.close));
      await tester.pump();

      expect(c.read(panelStackProvider), isEmpty);
    });

    testWidgets('onClose override replaces the derived collapse behaviour',
        (tester) async {
      var intercepted = false;
      final c = await _pump(
        tester,
        PanelScaffold(onClose: () => intercepted = true, slivers: const []),
        seedStack: const [FriendsEntry()],
      );

      await tester.tap(find.byIcon(Icons.close));
      await tester.pump();

      expect(intercepted, isTrue);
      // The override takes over the navigation action entirely — the stack
      // is untouched unless the override itself clears it.
      expect(c.read(panelStackProvider), const [FriendsEntry()]);
    });
  });
}
