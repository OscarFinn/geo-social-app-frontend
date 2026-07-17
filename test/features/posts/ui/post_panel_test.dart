import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:geo_social/features/posts/ui/post_panel.dart';

import '../../../support/fixtures.dart';

Future<void> _pump(
  WidgetTester tester, {
  required List<dynamic> posts,
  VoidCallback? onBack,
  bool startInCardView = false,
}) =>
    tester.pumpWidget(
      ProviderScope(
        child: MaterialApp(
          home: Scaffold(
            body: PostPanel(
              posts: posts.cast(),
              onDismiss: () {},
              onReturnToDefault: () {},
              onCentreOnPost: (_) {},
              onBack: onBack,
              startInCardView: startInCardView,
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
}
