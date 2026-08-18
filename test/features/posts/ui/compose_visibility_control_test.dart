import 'package:flutter/material.dart' hide Visibility;
import 'package:flutter_test/flutter_test.dart';
import 'package:geo_social/core/models/visibility.dart';
import 'package:geo_social/features/posts/ui/compose_visibility_control.dart';

Future<void> _pump(
  WidgetTester tester, {
  Visibility value = Visibility.public,
  ValueChanged<Visibility>? onChanged,
}) {
  return tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: Align(
          alignment: Alignment.bottomLeft,
          child: ComposeVisibilityControl(
            value: value,
            onChanged: onChanged ?? (_) {},
          ),
        ),
      ),
    ),
  );
}

void main() {
  group('ComposeVisibilityControl', () {
    testWidgets('collapsed shows only the current setting\'s name', (
      tester,
    ) async {
      await _pump(tester, value: Visibility.friends);
      expect(find.text('Friends'), findsOneWidget);
      expect(find.text('Public'), findsNothing);
      expect(find.text('Private'), findsNothing);
    });

    testWidgets('tapping the collapsed button reveals all three choices', (
      tester,
    ) async {
      await _pump(tester, value: Visibility.public);
      await tester.tap(find.text('Public'));
      await tester.pumpAndSettle();

      // "Public" appears twice: the collapsed button (still showing the
      // current setting) and its own entry in the newly-opened stack.
      expect(find.text('Public'), findsNWidgets(2));
      expect(find.text('Friends'), findsOneWidget);
      expect(find.text('Private'), findsOneWidget);
    });

    testWidgets('the stacked choices sit above the collapsed button, sharing '
        'its left edge', (tester) async {
      await _pump(tester, value: Visibility.public);
      final buttonRect = tester.getRect(find.text('Public'));

      await tester.tap(find.text('Public'));
      await tester.pumpAndSettle();

      final friendsRect = tester.getRect(find.text('Friends'));
      final privateRect = tester.getRect(find.text('Private'));
      expect(friendsRect.bottom, lessThanOrEqualTo(buttonRect.top));
      expect(privateRect.bottom, lessThanOrEqualTo(buttonRect.top));
      expect(friendsRect.left, closeTo(buttonRect.left, 1));
      expect(privateRect.left, closeTo(buttonRect.left, 1));
    });

    testWidgets('picking a choice calls onChanged and closes the stack', (
      tester,
    ) async {
      Visibility? picked;
      await _pump(
        tester,
        value: Visibility.public,
        onChanged: (v) => picked = v,
      );
      await tester.tap(find.text('Public'));
      await tester.pumpAndSettle();

      await tester.tap(find.text('Private'));
      await tester.pumpAndSettle();

      expect(picked, Visibility.private);
      // Closed: the widget doesn't relabel itself (the caller re-renders it
      // with the new value) — the stack is just gone, so "Friends" is no
      // longer present at all now that the collapsed button still reads its
      // original "Public".
      expect(find.text('Friends'), findsNothing);
      expect(find.text('Private'), findsNothing);
    });

    testWidgets('tapping outside closes the stack unchanged', (tester) async {
      var changed = false;
      await _pump(
        tester,
        value: Visibility.public,
        onChanged: (_) => changed = true,
      );
      await tester.tap(find.text('Public'));
      await tester.pumpAndSettle();
      expect(find.text('Friends'), findsOneWidget);

      // Tap far away from the stack/button.
      await tester.tapAt(const Offset(10, 10));
      await tester.pumpAndSettle();

      expect(find.text('Friends'), findsNothing);
      expect(changed, isFalse);
    });

    testWidgets('opening the stack does not resize the control itself', (
      tester,
    ) async {
      await _pump(tester, value: Visibility.public);
      final before = tester.getSize(find.byType(ComposeVisibilityControl));

      await tester.tap(find.text('Public'));
      await tester.pumpAndSettle();

      final after = tester.getSize(find.byType(ComposeVisibilityControl));
      expect(after, before);
    });
  });
}
