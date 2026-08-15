import 'dart:ui' show Rect;

import 'package:flutter_test/flutter_test.dart';
import 'package:geo_social/core/engines/clustering/marker_cluster.dart';
import 'package:geo_social/core/engines/map_render/preview_budget.dart';
import 'package:geo_social/core/engines/map_render/priority_window.dart';
import 'package:geo_social/core/models/near_point.dart';
import 'package:geo_social/core/models/post_type.dart';
import 'package:geo_social/core/models/visibility.dart';

NearPoint _seed(String id, {int score = 0}) => NearPoint(
  id: id,
  lat: 0,
  lng: 0,
  score: score,
  publishedAt: DateTime.utc(2026, 1, 1),
  visibility: Visibility.public,
  isFriend: false,
  isOwn: false,
  postType: PostType.textOnly,
);

MarkerCluster _cluster(String id, {required int count, int score = 0}) =>
    MarkerCluster(
      seed: _seed(id, score: score),
      count: count,
      radiusMetres: 100,
      spread: 0,
      memberIds: [id],
      hull: const [],
      centroid: (lat: 0, lng: 0),
    );

List<String> _ids(List<MarkerCluster> clusters) => [
  for (final c in clusters) c.seed.id,
];

void main() {
  test('under-budget returns all clusters', () {
    final clusters = [
      _cluster('a', count: 5),
      _cluster('b', count: 3),
      _cluster('c', count: 1),
    ];

    final selected = selectPreviewSeeds(
      clusters: clusters,
      incumbents: const {},
      budget: 10,
      stickinessMargin: 1,
    );

    expect(_ids(selected), unorderedEquals(['a', 'b', 'c']));
  });

  test('over-budget returns exactly budget clusters', () {
    final clusters = [
      for (var i = 0; i < 8; i++) _cluster('c$i', count: 8 - i),
    ];

    final selected = selectPreviewSeeds(
      clusters: clusters,
      incumbents: const {},
      budget: 3,
      stickinessMargin: 1,
    );

    expect(selected, hasLength(3));
  });

  test('orders by count desc, then seed score desc', () {
    final clusters = [
      _cluster('a', count: 5, score: 10),
      _cluster('b', count: 5, score: 20),
      _cluster('c', count: 8, score: 1),
    ];

    final selected = selectPreviewSeeds(
      clusters: clusters,
      incumbents: const {},
      budget: 10,
      stickinessMargin: 1,
    );

    expect(_ids(selected), ['c', 'b', 'a']);
  });

  test(
    'an incumbent within the stickiness margin displaces a marginal newcomer, '
    'but not a challenger beyond the margin',
    () {
      final withinMargin = selectPreviewSeeds(
        clusters: [
          _cluster('incumbent', count: 5),
          _cluster('newcomer', count: 6),
        ],
        incumbents: const {'incumbent'},
        budget: 1,
        stickinessMargin: 1,
      );
      expect(_ids(withinMargin), ['incumbent']);

      final beyondMargin = selectPreviewSeeds(
        clusters: [
          _cluster('incumbent', count: 5),
          _cluster('newcomer', count: 7),
        ],
        incumbents: const {'incumbent'},
        budget: 1,
        stickinessMargin: 1,
      );
      expect(_ids(beyondMargin), ['newcomer']);
    },
  );

  test('an inside seed is admitted before a higher-count outside seed', () {
    final selected = selectPreviewSeeds(
      clusters: [_cluster('pad', count: 9), _cluster('vis', count: 2)],
      incumbents: const {},
      tiers: const {'pad': WindowTier.outside},
      budget: 1,
      stickinessMargin: 1,
    );

    expect(_ids(selected), ['vis']);
  });

  test('an outside seed takes the room an inside seed leaves', () {
    final selected = selectPreviewSeeds(
      clusters: [_cluster('pad', count: 9), _cluster('vis', count: 2)],
      incumbents: const {},
      tiers: const {'pad': WindowTier.outside},
      budget: 2,
      stickinessMargin: 1,
    );

    expect(_ids(selected), ['vis', 'pad']);
  });

  test('an inside newcomer displaces an outside incumbent', () {
    final selected = selectPreviewSeeds(
      clusters: [_cluster('pad', count: 9), _cluster('vis', count: 2)],
      incumbents: const {'pad'},
      tiers: const {'pad': WindowTier.outside},
      budget: 1,
      stickinessMargin: 1,
    );

    expect(_ids(selected), ['vis']);
  });

  test('a partial seed ranks between an inside and an outside one, '
      'regardless of count', () {
    final selected = selectPreviewSeeds(
      clusters: [
        _cluster('inside', count: 1),
        _cluster('partial', count: 100),
        _cluster('outside', count: 100),
      ],
      incumbents: const {},
      tiers: const {
        'partial': WindowTier.partial,
        'outside': WindowTier.outside,
      },
      budget: 10,
      stickinessMargin: 1,
    );

    expect(_ids(selected), ['inside', 'partial', 'outside']);
  });

  test('a seed absent from tiers defaults to inside', () {
    final selected = selectPreviewSeeds(
      clusters: [
        _cluster('unclassified', count: 1),
        _cluster('outside', count: 100),
      ],
      incumbents: const {},
      tiers: const {'outside': WindowTier.outside},
      budget: 1,
      stickinessMargin: 1,
    );

    expect(_ids(selected), ['unclassified']);
  });

  test('tier outranks incumbency stickiness: an outside incumbent is still '
      'dropped for an inside newcomer it would otherwise out-stick', () {
    final selected = selectPreviewSeeds(
      clusters: [
        _cluster('incumbent', count: 5),
        _cluster('newcomer', count: 5),
      ],
      incumbents: const {'incumbent'},
      tiers: const {'incumbent': WindowTier.outside},
      budget: 1,
      stickinessMargin: 1,
    );

    expect(_ids(selected), ['newcomer']);
  });

  group('spacing filter', () {
    const viewportH = 800.0;
    // Every fixture below derives from the three spacing tunables, so
    // retuning them — an expected, ongoing activity — reshapes these tests
    // instead of breaking them. Margins of 5 degrees / 10 percentage points
    // keep each case decisively on its side of the line.
    const activeTilt = kSpacingMinTiltDegrees + 5.0;
    const inactiveTilt = kSpacingMinTiltDegrees - 5.0;
    final farLine = viewportH * kSpacingFarFieldFraction;
    // A 100px-square card whose bottom sits exactly on the far-field line —
    // the deepest screen position that is still spacing-tested.
    final farA = Rect.fromLTWH(0, farLine - 100, 100, 100);
    // Equal-size cards shifted up by dy overlap farA by (100 - dy) percent.
    final tooMuchOverlap = farA.translate(
      0,
      -(100 * (1 - kSpacingMaxOverlapFraction) - 10),
    );
    final acceptableOverlap = farA.translate(
      0,
      -(100 * (1 - kSpacingMaxOverlapFraction) + 10),
    );

    test(
      'two far-field candidates past the overlap limit: the lower-ranked '
      'one is rejected',
      () {
        final selected = selectPreviewSeeds(
          clusters: [
            _cluster('a', count: 5),
            _cluster('b', count: 3),
          ],
          incumbents: const {},
          geometry: {'a': farA, 'b': tooMuchOverlap},
          tiltDegrees: activeTilt,
          viewportHeight: viewportH,
          budget: 2,
          stickinessMargin: 1,
        );

        expect(_ids(selected), ['a']);
      },
    );

    test(
      'two far-field candidates within the overlap limit: both accepted',
      () {
        final selected = selectPreviewSeeds(
          clusters: [
            _cluster('a', count: 5),
            _cluster('b', count: 3),
          ],
          incumbents: const {},
          geometry: {'a': farA, 'b': acceptableOverlap},
          tiltDegrees: activeTilt,
          viewportHeight: viewportH,
          budget: 2,
          stickinessMargin: 1,
        );

        expect(_ids(selected), unorderedEquals(['a', 'b']));
      },
    );

    test(
      'a near-field candidate overlapping a far one heavily: both accepted '
      '(near-field exemption)',
      () {
        final selected = selectPreviewSeeds(
          clusters: [
            _cluster('far', count: 5),
            _cluster('near', count: 3),
          ],
          incumbents: const {},
          geometry: {
            'far': farA,
            // Overlaps most of farA, but its bottom reaches past the
            // far-field line, so it is never spacing-tested.
            'near': Rect.fromLTWH(0, farA.top + 10, 100, 200),
          },
          tiltDegrees: activeTilt,
          viewportHeight: viewportH,
          budget: 2,
          stickinessMargin: 1,
        );

        expect(_ids(selected), unorderedEquals(['far', 'near']));
      },
    );

    test('tilt below the threshold: no rejections regardless of overlap', () {
      final selected = selectPreviewSeeds(
        clusters: [
          _cluster('a', count: 5),
          _cluster('b', count: 3),
        ],
        incumbents: const {},
        geometry: {'a': farA, 'b': tooMuchOverlap},
        tiltDegrees: inactiveTilt,
        viewportHeight: viewportH,
        budget: 2,
        stickinessMargin: 1,
      );

      expect(_ids(selected), unorderedEquals(['a', 'b']));
    });

    test(
      'a rejected candidate shrinks the selection rather than pulling in '
      'a candidate ranked past the budget cutoff',
      () {
        final selected = selectPreviewSeeds(
          clusters: [
            _cluster('a', count: 5),
            _cluster('b', count: 4),
            _cluster('c', count: 3),
          ],
          incumbents: const {},
          geometry: {
            'a': farA,
            // Past the overlap limit against 'a' — rejected.
            'b': tooMuchOverlap,
            // Disjoint from 'a', but ranked past the budget-2 cutoff: 'b's
            // rejection must not reach down the ranking and admit it.
            'c': farA.translate(200, 0),
          },
          tiltDegrees: activeTilt,
          viewportHeight: viewportH,
          budget: 2,
          stickinessMargin: 1,
        );

        expect(_ids(selected), ['a']);
      },
    );

    test(
      'spacing beats stickiness: an incumbent that fails spacing is '
      'rejected even though the budget has room for it',
      () {
        final selected = selectPreviewSeeds(
          clusters: [
            _cluster('blocker', count: 10),
            _cluster('incumbent', count: 1),
          ],
          incumbents: const {'incumbent'},
          geometry: {
            'blocker': farA,
            // Past the overlap limit against 'blocker'. Budget 2 fits both
            // — without spacing, stickiness alone would never have dropped
            // this incumbent — so its rejection here is spacing, not
            // ranking.
            'incumbent': tooMuchOverlap,
          },
          tiltDegrees: activeTilt,
          viewportHeight: viewportH,
          budget: 2,
          stickinessMargin: 1,
        );

        expect(_ids(selected), ['blocker']);
      },
    );

    test(
      'no geometry map, tilt or viewport height: identical output to a '
      'plain budget cut',
      () {
        final clusters = [
          for (var i = 0; i < 5; i++) _cluster('c$i', count: 5 - i),
        ];

        final selected = selectPreviewSeeds(
          clusters: clusters,
          incumbents: const {},
          budget: 3,
          stickinessMargin: 1,
        );

        expect(_ids(selected), ['c0', 'c1', 'c2']);
      },
    );
  });
}
