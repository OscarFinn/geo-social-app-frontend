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

    final result = selectPreviewSlots(
      clusters: clusters,
      previousSlots: const {},
      budget: 10,
      stickinessMargin: 1,
    );

    expect(_ids(result.selected), unorderedEquals(['a', 'b', 'c']));
  });

  test('over-budget returns exactly budget clusters', () {
    final clusters = [
      for (var i = 0; i < 8; i++) _cluster('c$i', count: 8 - i),
    ];

    final result = selectPreviewSlots(
      clusters: clusters,
      previousSlots: const {},
      budget: 3,
      stickinessMargin: 1,
    );

    expect(result.selected, hasLength(3));
  });

  test('orders by count desc, then seed score desc', () {
    final clusters = [
      _cluster('a', count: 5, score: 10),
      _cluster('b', count: 5, score: 20),
      _cluster('c', count: 8, score: 1),
    ];

    final result = selectPreviewSlots(
      clusters: clusters,
      previousSlots: const {},
      budget: 10,
      stickinessMargin: 1,
    );

    expect(_ids(result.selected), ['c', 'b', 'a']);
  });

  test(
    'an incumbent within the stickiness margin displaces a marginal newcomer, '
    'but not a challenger beyond the margin',
    () {
      final withinMargin = selectPreviewSlots(
        clusters: [
          _cluster('incumbent', count: 5),
          _cluster('newcomer', count: 6),
        ],
        previousSlots: const {'incumbent': 0},
        budget: 1,
        stickinessMargin: 1,
      );
      expect(_ids(withinMargin.selected), ['incumbent']);

      final beyondMargin = selectPreviewSlots(
        clusters: [
          _cluster('incumbent', count: 5),
          _cluster('newcomer', count: 7),
        ],
        previousSlots: const {'incumbent': 0},
        budget: 1,
        stickinessMargin: 1,
      );
      expect(_ids(beyondMargin.selected), ['newcomer']);
    },
  );

  test('an inside seed takes a slot before a higher-count outside seed', () {
    final result = selectPreviewSlots(
      clusters: [_cluster('pad', count: 9), _cluster('vis', count: 2)],
      previousSlots: const {},
      tiers: const {'pad': WindowTier.outside},
      budget: 1,
      stickinessMargin: 1,
    );

    expect(_ids(result.selected), ['vis']);
  });

  test('an outside seed fills the slot an inside seed leaves', () {
    final result = selectPreviewSlots(
      clusters: [_cluster('pad', count: 9), _cluster('vis', count: 2)],
      previousSlots: const {},
      tiers: const {'pad': WindowTier.outside},
      budget: 2,
      stickinessMargin: 1,
    );

    expect(_ids(result.selected), ['vis', 'pad']);
  });

  test('an inside newcomer displaces an outside incumbent', () {
    final result = selectPreviewSlots(
      clusters: [_cluster('pad', count: 9), _cluster('vis', count: 2)],
      previousSlots: const {'pad': 0},
      tiers: const {'pad': WindowTier.outside},
      budget: 1,
      stickinessMargin: 1,
    );

    expect(_ids(result.selected), ['vis']);
  });

  test('a partial seed ranks between an inside and an outside one, '
      'regardless of count', () {
    final result = selectPreviewSlots(
      clusters: [
        _cluster('inside', count: 1),
        _cluster('partial', count: 100),
        _cluster('outside', count: 100),
      ],
      previousSlots: const {},
      tiers: const {
        'partial': WindowTier.partial,
        'outside': WindowTier.outside,
      },
      budget: 10,
      stickinessMargin: 1,
    );

    expect(_ids(result.selected), ['inside', 'partial', 'outside']);
  });

  test('a seed absent from tiers defaults to inside', () {
    final result = selectPreviewSlots(
      clusters: [
        _cluster('unclassified', count: 1),
        _cluster('outside', count: 100),
      ],
      previousSlots: const {},
      tiers: const {'outside': WindowTier.outside},
      budget: 1,
      stickinessMargin: 1,
    );

    expect(_ids(result.selected), ['unclassified']);
  });

  test('tier outranks incumbency stickiness: an outside incumbent still '
      'loses its slot to an inside newcomer it would otherwise out-stick', () {
    final result = selectPreviewSlots(
      clusters: [
        _cluster('incumbent', count: 5),
        _cluster('newcomer', count: 5),
      ],
      previousSlots: const {'incumbent': 0},
      tiers: const {'incumbent': WindowTier.outside},
      budget: 1,
      stickinessMargin: 1,
    );

    expect(_ids(result.selected), ['newcomer']);
  });

  test('surviving seeds keep their slot numbers across a reselection', () {
    final first = selectPreviewSlots(
      clusters: [_cluster('a', count: 5), _cluster('b', count: 3)],
      previousSlots: const {},
      budget: 5,
      stickinessMargin: 1,
    );

    final second = selectPreviewSlots(
      clusters: [
        _cluster('a', count: 6),
        _cluster('b', count: 4),
        _cluster('c', count: 1),
      ],
      previousSlots: first.slots,
      budget: 5,
      stickinessMargin: 1,
    );

    expect(second.slots['a'], first.slots['a']);
    expect(second.slots['b'], first.slots['b']);
  });

  test("a departed seed's slot is reused by a new selection", () {
    final first = selectPreviewSlots(
      clusters: [
        _cluster('a', count: 5),
        _cluster('b', count: 4),
        _cluster('c', count: 3),
      ],
      previousSlots: const {},
      budget: 3,
      stickinessMargin: 1,
    );
    final departedSlot = first.slots['c'];

    final second = selectPreviewSlots(
      clusters: [
        _cluster('a', count: 5),
        _cluster('b', count: 4),
        _cluster('d', count: 10),
      ],
      previousSlots: first.slots,
      budget: 3,
      stickinessMargin: 1,
    );

    expect(second.slots.containsKey('c'), isFalse);
    expect(second.slots['d'], departedSlot);
    expect(second.slots['a'], first.slots['a']);
    expect(second.slots['b'], first.slots['b']);
  });
}
