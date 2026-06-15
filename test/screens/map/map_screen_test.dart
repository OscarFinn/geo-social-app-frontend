import 'package:flutter/material.dart';
import 'package:flutter_dotenv/flutter_dotenv.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maplibre_gl/maplibre_gl.dart';
import 'package:geo_social/providers/scene/panel_stack_provider.dart';
import 'package:geo_social/screens/map/map_screen.dart';

void main() {
  setUpAll(() async {
    await dotenv.load(fileName: '.env');
  });

  group('MapScreen', () {
    group('given the map screen is shown', () {
      testWidgets(
        'when rendered, then the map widget is present',
        (tester) async {
          await tester.pumpWidget(
            const ProviderScope(
              child: MaterialApp(home: MapScreen()),
            ),
          );
          await tester.pump();
          expect(find.byType(MapLibreMap), findsOneWidget);
        },
      );

      testWidgets(
        'when rendered, then the create-post FAB is present',
        (tester) async {
          await tester.pumpWidget(
            const ProviderScope(
              child: MaterialApp(home: MapScreen()),
            ),
          );
          await tester.pump();
          expect(find.byKey(const Key('fab-create')), findsOneWidget);
        },
      );

      testWidgets(
        'when rendered, then the profile FAB is present',
        (tester) async {
          await tester.pumpWidget(
            const ProviderScope(
              child: MaterialApp(home: MapScreen()),
            ),
          );
          await tester.pump();
          expect(find.byKey(const Key('fab-profile')), findsOneWidget);
        },
      );

      testWidgets(
        'when a panel entry is pushed, then the FABs are hidden',
        (tester) async {
          final container = ProviderContainer();
          addTearDown(container.dispose);
          await tester.pumpWidget(
            UncontrolledProviderScope(
              container: container,
              child: const MaterialApp(home: MapScreen()),
            ),
          );
          await tester.pump();
          expect(find.byKey(const Key('fab-create')), findsOneWidget);

          // UserSearchEntry returns [] immediately for an empty query
          // (no network), so this asserts the integration — a pushed entry
          // locks the surface.
          container
              .read(panelStackProvider.notifier)
              .push(const UserSearchEntry());
          await tester.pump();

          expect(find.byKey(const Key('fab-create')), findsNothing);
        },
      );
    });
  });
}
