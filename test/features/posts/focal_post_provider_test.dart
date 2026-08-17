import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:geo_social/features/posts/focal_post_provider.dart';

/// A fixture item at [top]/[height] expressed as a fraction of [height]
/// hidden above the viewport's top edge — derives the raw [top] from
/// [kFocalOcclusionFraction] rather than a hardcoded pixel value, so the
/// fixtures track the tunable if it's ever retuned.
PostItemGeometry _item(
  String postId, {
  required double height,
  double hiddenFraction = 0,
}) => (postId: postId, top: -hiddenFraction * height, height: height);

void main() {
  group('computeFocalPostId', () {
    test('empty list has no focal post', () {
      expect(
        computeFocalPostId(items: const [], occlusionThreshold: kFocalOcclusionFraction),
        isNull,
      );
    });

    test('an unscrolled topmost item is focal', () {
      final items = [
        _item('p1', height: 120),
        _item('p2', height: 120),
      ];
      expect(
        computeFocalPostId(items: items, occlusionThreshold: kFocalOcclusionFraction),
        'p1',
      );
    });

    test(
      'hidden fraction exactly at the threshold is occlusion, not focal',
      () {
        final items = [
          _item('p1', height: 100, hiddenFraction: kFocalOcclusionFraction),
          _item('p2', height: 100, hiddenFraction: 0),
        ];
        expect(
          computeFocalPostId(
            items: items,
            occlusionThreshold: kFocalOcclusionFraction,
          ),
          'p2',
        );
      },
    );

    test('hidden fraction just under the threshold stays focal', () {
      final items = [
        _item(
          'p1',
          height: 100,
          hiddenFraction: kFocalOcclusionFraction - 0.01,
        ),
        _item('p2', height: 100, hiddenFraction: 0),
      ];
      expect(
        computeFocalPostId(
          items: items,
          occlusionThreshold: kFocalOcclusionFraction,
        ),
        'p1',
      );
    });

    test('crossing the threshold hands focus to the next item', () {
      final beforeCross = [
        _item(
          'p1',
          height: 100,
          hiddenFraction: kFocalOcclusionFraction - 0.01,
        ),
        _item('p2', height: 100, hiddenFraction: 0),
      ];
      final afterCross = [
        _item(
          'p1',
          height: 100,
          hiddenFraction: kFocalOcclusionFraction + 0.01,
        ),
        _item('p2', height: 100, hiddenFraction: 0),
      ];

      expect(
        computeFocalPostId(
          items: beforeCross,
          occlusionThreshold: kFocalOcclusionFraction,
        ),
        'p1',
      );
      expect(
        computeFocalPostId(
          items: afterCross,
          occlusionThreshold: kFocalOcclusionFraction,
        ),
        'p2',
      );
    });

    test('an item fully scrolled past is skipped entirely', () {
      final items = [
        _item('p1', height: 100, hiddenFraction: 1),
        _item('p2', height: 100, hiddenFraction: 0),
      ];
      expect(
        computeFocalPostId(
          items: items,
          occlusionThreshold: kFocalOcclusionFraction,
        ),
        'p2',
      );
    });

    test('every item occluded past the threshold has no focal post', () {
      final items = [
        _item('p1', height: 100, hiddenFraction: 1),
        _item('p2', height: 100, hiddenFraction: 1),
      ];
      expect(
        computeFocalPostId(
          items: items,
          occlusionThreshold: kFocalOcclusionFraction,
        ),
        isNull,
      );
    });

    test('a zero-height item is skipped rather than dividing by zero', () {
      final items = [
        (postId: 'p1', top: 0.0, height: 0.0),
        _item('p2', height: 100, hiddenFraction: 0),
      ];
      expect(
        computeFocalPostId(
          items: items,
          occlusionThreshold: kFocalOcclusionFraction,
        ),
        'p2',
      );
    });
  });

  group('focalPostProvider', () {
    test('starts null', () {
      final container = ProviderContainer();
      addTearDown(container.dispose);
      expect(container.read(focalPostProvider), isNull);
    });

    test('publish sets the value', () {
      final container = ProviderContainer();
      addTearDown(container.dispose);
      container.read(focalPostProvider.notifier).publish('p1');
      expect(container.read(focalPostProvider), 'p1');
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
      expect(container.read(focalPostProvider), 'p2');
    });

    test('publish(null) clears the focal post', () {
      final container = ProviderContainer();
      addTearDown(container.dispose);
      container.read(focalPostProvider.notifier).publish('p1');

      container.read(focalPostProvider.notifier).publish(null);

      expect(container.read(focalPostProvider), isNull);
    });
  });
}
