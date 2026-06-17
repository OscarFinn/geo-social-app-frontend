import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:geo_social/core/navigation/panel_stack_provider.dart';
import 'package:geo_social/core/navigation/panel_region.dart';

// Renders each entry as a distinguishable label so tests can assert the top.
Widget _testBuilder(BuildContext context, PanelEntry entry, ScrollController? scrollController) {
  final label = switch (entry) {
    ProfileEntry() => 'profile',
    FriendsEntry() => 'friends',
    UserProfileEntry(:final userId) => 'user:$userId',
    _ => 'other',
  };
  return Scaffold(body: Center(child: Text(label)));
}

Future<ProviderContainer> _pump(WidgetTester tester) async {
  final container = ProviderContainer();
  addTearDown(container.dispose);
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: MaterialApp(home: PanelRegion(builder: _testBuilder)),
    ),
  );
  return container;
}

void main() {
  group('PanelRegion', () {
    testWidgets('renders nothing when the stack is empty (browse)',
        (tester) async {
      await _pump(tester);
      expect(find.text('profile'), findsNothing);
      expect(find.byType(PopScope), findsNothing);
    });

    testWidgets('renders the top entry', (tester) async {
      final c = await _pump(tester);
      c.read(panelStackProvider.notifier).push(const ProfileEntry());
      await tester.pumpAndSettle();
      expect(find.text('profile'), findsOneWidget);
    });

    testWidgets('renders the new top after a push', (tester) async {
      final c = await _pump(tester);
      final n = c.read(panelStackProvider.notifier);
      n.push(const ProfileEntry());
      n.push(const FriendsEntry());
      await tester.pumpAndSettle();
      expect(find.text('friends'), findsOneWidget);
      expect(find.text('profile'), findsNothing);
    });

    testWidgets('system back pops one entry', (tester) async {
      final c = await _pump(tester);
      final n = c.read(panelStackProvider.notifier);
      n.push(const ProfileEntry());
      n.push(const FriendsEntry());
      await tester.pumpAndSettle();

      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();

      expect(c.read(panelStackProvider), const [ProfileEntry()]);
      expect(find.text('profile'), findsOneWidget);
    });

    testWidgets('system back on the last entry collapses to browse',
        (tester) async {
      final c = await _pump(tester);
      c.read(panelStackProvider.notifier).push(const ProfileEntry());
      await tester.pumpAndSettle();

      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();

      expect(c.read(panelStackProvider), isEmpty);
      expect(find.text('profile'), findsNothing);
    });
  });
}
