import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:geo_social/features/posts/focal_post_provider.dart';

/// A fixture item at [top]/[height] — a thin wrapper only so call sites read
/// as "an item at this position" rather than raw record literals.
PostItemGeometry _item(
  String postId, {
  required double top,
  required double height,
}) => (postId: postId, top: top, height: height);

/// Well clear of [kFocalRestScrollTolerancePx] — a scroll offset for tests
/// exercising the line rule itself, not the rest-at-top exception.
const _kScrolledPastRest = 10000.0;

void main() {
  group('computeFocalPostId — line rule', () {
    test('empty list has no focal post', () {
      expect(
        computeFocalPostId(
          items: const [],
          viewportHeight: 600,
          lineFraction: kFocalLineFraction,
          scrollOffset: _kScrolledPastRest,
          restScrollTolerance: kFocalRestScrollTolerancePx,
        ),
        isNull,
      );
    });

    test('text runs: the item whose body straddles the line wins over its '
        'neighbours', () {
      const viewportHeight = 600.0;
      final line = viewportHeight * kFocalLineFraction;
      final items = [
        _item('p0', top: 0, height: line - 20), // ends just above the line
        _item('p1', top: line - 20, height: 80), // straddles the line
        _item('p2', top: line + 60, height: 120), // starts below the line
      ];

      expect(
        computeFocalPostId(
          items: items,
          viewportHeight: viewportHeight,
          lineFraction: kFocalLineFraction,
          scrollOffset: _kScrolledPastRest,
          restScrollTolerance: kFocalRestScrollTolerancePx,
        ),
        'p1',
      );
    });

    test('photo pairs: a tall photo card containing the line wins over a '
        'peeking neighbour below it', () {
      const viewportHeight = 700.0;
      final line = viewportHeight * kFocalLineFraction;
      final items = [
        _item('photo1', top: -50, height: line + 250), // tall, spans the line
        _item('photo2', top: line + 200, height: 300), // peeking below
      ];

      expect(
        computeFocalPostId(
          items: items,
          viewportHeight: viewportHeight,
          lineFraction: kFocalLineFraction,
          scrollOffset: _kScrolledPastRest,
          restScrollTolerance: kFocalRestScrollTolerancePx,
        ),
        'photo1',
      );
    });

    test('mixed heights: a short card above a tall card does not steal focus '
        'once the line has moved into the tall card', () {
      const viewportHeight = 800.0;
      final line = viewportHeight * kFocalLineFraction;
      final items = [
        _item('short', top: line - 200, height: 60), // well above the line
        _item('tall', top: line - 100, height: 400), // straddles the line
      ];

      expect(
        computeFocalPostId(
          items: items,
          viewportHeight: viewportHeight,
          lineFraction: kFocalLineFraction,
          scrollOffset: _kScrolledPastRest,
          restScrollTolerance: kFocalRestScrollTolerancePx,
        ),
        'tall',
      );
    });

    test(
      'an item fully above the line is skipped in favour of one below it',
      () {
        const viewportHeight = 600.0;
        final line = viewportHeight * kFocalLineFraction;
        final items = [
          _item('p0', top: -500, height: 100), // fully scrolled past
          _item('p1', top: line - 10, height: 100), // straddles the line
        ];

        expect(
          computeFocalPostId(
            items: items,
            viewportHeight: viewportHeight,
            lineFraction: kFocalLineFraction,
            scrollOffset: _kScrolledPastRest,
            restScrollTolerance: kFocalRestScrollTolerancePx,
          ),
          'p1',
        );
      },
    );

    test(
      'a zero-height item never claims the line or blocks the item behind it',
      () {
        const viewportHeight = 600.0;
        final line = viewportHeight * kFocalLineFraction;
        final items = [
          _item('zero', top: 0, height: 0),
          _item('p1', top: 0, height: line + 100),
        ];

        expect(
          computeFocalPostId(
            items: items,
            viewportHeight: viewportHeight,
            lineFraction: kFocalLineFraction,
            scrollOffset: _kScrolledPastRest,
            restScrollTolerance: kFocalRestScrollTolerancePx,
          ),
          'p1',
        );
      },
    );

    group('fallbacks', () {
      test('no item contains the line: the nearest one above it wins', () {
        const viewportHeight = 600.0;
        final line = viewportHeight * kFocalLineFraction;
        final items = [
          _item('p0', top: 0, height: line - 100), // ends well above the line
          _item('p1', top: line + 50, height: 100), // starts well below it
        ];

        expect(
          computeFocalPostId(
            items: items,
            viewportHeight: viewportHeight,
            lineFraction: kFocalLineFraction,
            scrollOffset: _kScrolledPastRest,
            restScrollTolerance: kFocalRestScrollTolerancePx,
          ),
          'p0',
        );
      });

      test(
        'the nearest-above fallback picks the closest of several candidates',
        () {
          const viewportHeight = 600.0;
          final line = viewportHeight * kFocalLineFraction;
          final items = [
            _item('far', top: 0, height: line - 200),
            _item(
              'near',
              top: line - 150,
              height: 100,
            ), // ends 50px above the line
            _item('below', top: line + 40, height: 100),
          ];

          expect(
            computeFocalPostId(
              items: items,
              viewportHeight: viewportHeight,
              lineFraction: kFocalLineFraction,
              scrollOffset: _kScrolledPastRest,
              restScrollTolerance: kFocalRestScrollTolerancePx,
            ),
            'near',
          );
        },
      );

      test(
        'nothing is above the line either: the first item in the list wins',
        () {
          const viewportHeight = 600.0;
          final line = viewportHeight * kFocalLineFraction;
          final items = [
            _item('p0', top: line + 20, height: 100),
            _item('p1', top: line + 130, height: 100),
          ];

          expect(
            computeFocalPostId(
              items: items,
              viewportHeight: viewportHeight,
              lineFraction: kFocalLineFraction,
              scrollOffset: _kScrolledPastRest,
              restScrollTolerance: kFocalRestScrollTolerancePx,
            ),
            'p0',
          );
        },
      );
    });

    group('rest-at-top exception', () {
      test('at scroll offset zero the first item is focal even though the line '
          'sits over a later one', () {
        const viewportHeight = 600.0;
        final line = viewportHeight * kFocalLineFraction;
        final items = [
          _item('p0', top: 0, height: 40), // short: line is not inside it
          _item('p1', top: 40, height: line + 200), // contains the line
        ];

        expect(
          computeFocalPostId(
            items: items,
            viewportHeight: viewportHeight,
            lineFraction: kFocalLineFraction,
            scrollOffset: 0,
            restScrollTolerance: kFocalRestScrollTolerancePx,
          ),
          'p0',
        );
      });

      test('holds up to and including the tolerance boundary', () {
        const viewportHeight = 600.0;
        final line = viewportHeight * kFocalLineFraction;
        final items = [
          _item('p0', top: 0, height: 40),
          _item('p1', top: 40, height: line + 200),
        ];

        expect(
          computeFocalPostId(
            items: items,
            viewportHeight: viewportHeight,
            lineFraction: kFocalLineFraction,
            scrollOffset: kFocalRestScrollTolerancePx,
            restScrollTolerance: kFocalRestScrollTolerancePx,
          ),
          'p0',
        );
      });

      test('releases the instant the offset exceeds the tolerance', () {
        const viewportHeight = 600.0;
        final line = viewportHeight * kFocalLineFraction;
        final items = [
          _item('p0', top: 0, height: 40),
          _item('p1', top: 40, height: line + 200),
        ];

        expect(
          computeFocalPostId(
            items: items,
            viewportHeight: viewportHeight,
            lineFraction: kFocalLineFraction,
            scrollOffset: kFocalRestScrollTolerancePx + 0.01,
            restScrollTolerance: kFocalRestScrollTolerancePx,
          ),
          'p1',
        );
      });
    });
  });

  group('focalPostProvider', () {
    test('starts null', () {
      final container = ProviderContainer();
      addTearDown(container.dispose);
      expect(container.read(focalPostProvider).current, isNull);
    });

    test('publish sets the value', () {
      final container = ProviderContainer();
      addTearDown(container.dispose);
      container.read(focalPostProvider.notifier).publish('p1');
      expect(container.read(focalPostProvider).current, 'p1');
    });

    test('publishing the same value again does not notify listeners', () {
      final container = ProviderContainer();
      addTearDown(container.dispose);
      container.read(focalPostProvider.notifier).publish('p1');

      var notifications = 0;
      container.listen(focalPostProvider, (_, _) => notifications++);
      container.read(focalPostProvider.notifier).publish('p1');

      expect(notifications, 0);
    });

    test('publishing a different value notifies listeners once', () {
      final container = ProviderContainer();
      addTearDown(container.dispose);
      container.read(focalPostProvider.notifier).publish('p1');

      var notifications = 0;
      container.listen(focalPostProvider, (_, _) => notifications++);
      container.read(focalPostProvider.notifier).publish('p2');

      expect(notifications, 1);
      expect(container.read(focalPostProvider).current, 'p2');
    });

    test('publish(null) clears the focal post', () {
      final container = ProviderContainer();
      addTearDown(container.dispose);
      container.read(focalPostProvider.notifier).publish('p1');

      container.read(focalPostProvider.notifier).publish(null);

      expect(container.read(focalPostProvider).current, isNull);
    });
  });

  group('focalPostProvider — step requests', () {
    test('starts null', () {
      final container = ProviderContainer();
      addTearDown(container.dispose);
      expect(container.read(focalPostProvider).requestedStep, isNull);
    });

    test('requestStep sets the bid, independent of the current focal post', () {
      final container = ProviderContainer();
      addTearDown(container.dispose);
      container.read(focalPostProvider.notifier).publish('p1');

      container.read(focalPostProvider.notifier).requestStep('p9');

      expect(container.read(focalPostProvider).current, 'p1');
      expect(container.read(focalPostProvider).requestedStep, 'p9');
    });

    test('clearStepRequest resets the bid without touching current', () {
      final container = ProviderContainer();
      addTearDown(container.dispose);
      container.read(focalPostProvider.notifier).publish('p1');
      container.read(focalPostProvider.notifier).requestStep('p9');

      container.read(focalPostProvider.notifier).clearStepRequest();

      expect(container.read(focalPostProvider).requestedStep, isNull);
      expect(container.read(focalPostProvider).current, 'p1');
    });
  });
}
