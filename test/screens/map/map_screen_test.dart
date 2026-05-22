import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:geo_social/screens/map/map_screen.dart';

Widget buildMapScreen() {
  return const ProviderScope(
    child: MaterialApp(home: MapScreen()),
  );
}

void main() {
  group('MapScreen', () {
    group('given the map screen is shown', () {
      testWidgets(
        'when rendered, then the map widget is present',
        (tester) async {
          await tester.pumpWidget(buildMapScreen());
          await tester.pump();
          expect(find.byType(FlutterMap), findsOneWidget);
        },
      );
    });
  });
}
