import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:geo_social/features/posts/ui/detail_dots.dart';

Future<void> _pump(
  WidgetTester tester, {
  required int total,
  required int activeIndex,
  bool showLoadingDot = false,
}) => tester.pumpWidget(
  MaterialApp(
    home: Scaffold(
      body: DetailDots(
        key: const Key('detail-dots'),
        total: total,
        activeIndex: activeIndex,
        showLoadingDot: showLoadingDot,
      ),
    ),
  ),
);

Finder _dot(int i) => find.byKey(ValueKey('dot-$i'));

Size _sizeOf(WidgetTester tester, Finder finder) => tester.getSize(finder);

void main() {
  group('DetailDots', () {
    testWidgets(
      'renders one dot per sibling when at or below the window threshold',
      (tester) async {
        await _pump(tester, total: 3, activeIndex: 1);

        expect(_dot(0), findsOneWidget);
        expect(_dot(1), findsOneWidget);
        expect(_dot(2), findsOneWidget);
        expect(_dot(3), findsNothing);
      },
    );

    testWidgets('is display-only — wrapped in a blocking IgnorePointer', (
      tester,
    ) async {
      await _pump(tester, total: 3, activeIndex: 0);

      final blockingIgnorePointer = find.byWidgetPredicate(
        (w) => w is IgnorePointer && w.ignoring,
      );
      expect(
        find.ancestor(of: _dot(0), matching: blockingIgnorePointer),
        findsOneWidget,
      );
    });

    testWidgets('the active dot is larger than an inactive one', (
      tester,
    ) async {
      await _pump(tester, total: 3, activeIndex: 1);

      final activeSize = _sizeOf(tester, _dot(1));
      final inactiveSize = _sizeOf(tester, _dot(0));
      expect(activeSize.width, greaterThan(inactiveSize.width));
    });

    testWidgets('a single sibling still renders its one dot', (tester) async {
      await _pump(tester, total: 1, activeIndex: 0);
      expect(_dot(0), findsOneWidget);
    });

    group('sliding window beyond ~7 siblings', () {
      testWidgets('renders a window, not every dot', (tester) async {
        await _pump(tester, total: 20, activeIndex: 10);

        final rendered = tester.widgetList(
          find.byWidgetPredicate(
            (w) =>
                w.key is ValueKey<String> &&
                (w.key! as ValueKey<String>).value.startsWith('dot-'),
          ),
        );
        expect(rendered.length, lessThan(20));
      });

      testWidgets('the window centres on the active dot away from either end', (
        tester,
      ) async {
        await _pump(tester, total: 20, activeIndex: 10);

        for (final i in [7, 8, 9, 10, 11, 12, 13]) {
          expect(
            _dot(i),
            findsOneWidget,
            reason: 'dot-$i should be in the window',
          );
        }
        expect(_dot(6), findsNothing);
        expect(_dot(14), findsNothing);
      });

      testWidgets('the window clamps at the start near the first sibling', (
        tester,
      ) async {
        await _pump(tester, total: 20, activeIndex: 1);

        for (final i in [0, 1, 2, 3, 4, 5, 6]) {
          expect(_dot(i), findsOneWidget);
        }
        expect(_dot(7), findsNothing);
      });

      testWidgets('the window clamps at the end near the last sibling', (
        tester,
      ) async {
        await _pump(tester, total: 20, activeIndex: 18);

        for (final i in [13, 14, 15, 16, 17, 18, 19]) {
          expect(_dot(i), findsOneWidget);
        }
        expect(_dot(12), findsNothing);
      });

      testWidgets(
        'a window edge that is not the true first/last sibling shrinks',
        (tester) async {
          await _pump(tester, total: 20, activeIndex: 10);

          final edgeSize = _sizeOf(
            tester,
            _dot(7),
          ); // window start, real start is 0
          final middleSize = _sizeOf(tester, _dot(9));
          expect(edgeSize.width, lessThan(middleSize.width));
        },
      );

      testWidgets('the true first sibling does not shrink just for being at '
          "the window's edge", (tester) async {
        await _pump(tester, total: 20, activeIndex: 1);

        final firstSize = _sizeOf(tester, _dot(0));
        final middleSize = _sizeOf(tester, _dot(3));
        expect(firstSize.width, middleSize.width);
      });

      testWidgets('the true last sibling does not shrink just for being at '
          "the window's edge", (tester) async {
        await _pump(tester, total: 20, activeIndex: 18);

        final lastSize = _sizeOf(tester, _dot(19));
        final middleSize = _sizeOf(tester, _dot(16));
        expect(lastSize.width, middleSize.width);
      });
    });

    group('trailing loading dot', () {
      testWidgets('absent by default', (tester) async {
        await _pump(tester, total: 3, activeIndex: 2);
        expect(find.byKey(const Key('dot-loading')), findsNothing);
      });

      testWidgets('shown when requested, after the last loaded dot', (
        tester,
      ) async {
        await _pump(tester, total: 3, activeIndex: 2, showLoadingDot: true);

        expect(find.byKey(const Key('dot-loading')), findsOneWidget);
        final lastDotX = tester.getCenter(_dot(2)).dx;
        final loadingX = tester
            .getCenter(find.byKey(const Key('dot-loading')))
            .dx;
        expect(loadingX, greaterThan(lastDotX));
      });
    });
  });
}
