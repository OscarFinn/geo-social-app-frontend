import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:geo_social/core/engines/clustering/near_point_clusterer.dart';
import 'package:geo_social/features/map/map_sort_provider.dart';

ProviderContainer _setup() {
  final container = ProviderContainer();
  addTearDown(container.dispose);
  return container;
}

void main() {
  group('mapSortProvider', () {
    test('defaults to score', () {
      final c = _setup();
      expect(c.read(mapSortProvider), ClusterSort.score);
    });

    test('setSort updates state', () {
      final c = _setup();
      c.read(mapSortProvider.notifier).setSort(ClusterSort.recency);
      expect(c.read(mapSortProvider), ClusterSort.recency);
    });
  });
}
