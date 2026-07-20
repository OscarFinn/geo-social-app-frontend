import 'package:flutter_test/flutter_test.dart';
import 'package:geo_social/core/engines/clustering/greedy_clusterer.dart'
    show ClusterSort;
import 'package:geo_social/core/engines/clustering/marker_cluster.dart';
import 'package:geo_social/core/models/near_point.dart';
import 'package:geo_social/core/models/post_type.dart';
import 'package:geo_social/core/models/visibility.dart';
import 'package:geo_social/features/map/top_cluster.dart';

NearPoint _point(String id, {int score = 0, DateTime? publishedAt}) =>
    NearPoint(
      id: id,
      lat: 51.5,
      lng: -0.1,
      score: score,
      publishedAt: publishedAt ?? DateTime.utc(2026, 1, 1),
      visibility: Visibility.public,
      isFriend: false,
      isOwn: false,
      postType: PostType.textOnly,
    );

MarkerCluster _cluster(NearPoint seed) => MarkerCluster(
      seed: seed,
      count: 1,
      radiusMetres: 100,
      spread: 0,
      memberIds: [seed.id],
      hull: const [],
      centroid: (lat: seed.lat, lng: seed.lng),
    );

MarkerCluster _clusterN(String id, int count) => MarkerCluster(
      seed: _point(id),
      count: count,
      radiusMetres: 100,
      spread: 0,
      memberIds: [for (var i = 0; i < count; i++) '$id-$i'],
      hull: const [],
      centroid: const (lat: 51.5, lng: -0.1),
    );

void main() {
  group('topRankedCluster', () {
    test('given an empty list, then it returns null', () {
      expect(topRankedCluster(const [], ClusterSort.score), isNull);
    });

    test('given a single cluster, then it is returned regardless of sort', () {
      final clusters = [_cluster(_point('solo'))];
      expect(topRankedCluster(clusters, ClusterSort.score)!.seed.id, 'solo');
      expect(topRankedCluster(clusters, ClusterSort.recency)!.seed.id, 'solo');
    });

    group('given ClusterSort.score', () {
      test(
        'when scores differ, then the highest-score cluster wins',
        () {
          final clusters = [
            _cluster(_point('a', score: 10)),
            _cluster(_point('b', score: 50)),
            _cluster(_point('c', score: 30)),
          ];
          expect(
            topRankedCluster(clusters, ClusterSort.score)!.seed.id,
            'b',
          );
        },
      );

      test(
        'when scores tie, then the most recently published cluster wins',
        () {
          final clusters = [
            _cluster(
              _point('a', score: 10, publishedAt: DateTime.utc(2026, 1, 1)),
            ),
            _cluster(
              _point('b', score: 10, publishedAt: DateTime.utc(2026, 1, 3)),
            ),
            _cluster(
              _point('c', score: 10, publishedAt: DateTime.utc(2026, 1, 2)),
            ),
          ];
          expect(
            topRankedCluster(clusters, ClusterSort.score)!.seed.id,
            'b',
          );
        },
      );

      test(
        'when score and publishedAt both tie, then the lowest id wins',
        () {
          final ts = DateTime.utc(2026, 1, 1);
          final clusters = [
            _cluster(_point('charlie', score: 10, publishedAt: ts)),
            _cluster(_point('alpha', score: 10, publishedAt: ts)),
            _cluster(_point('bravo', score: 10, publishedAt: ts)),
          ];
          expect(
            topRankedCluster(clusters, ClusterSort.score)!.seed.id,
            'alpha',
          );
        },
      );
    });

    group('given ClusterSort.recency', () {
      test(
        'when publishedAt differs, then the most recent cluster wins',
        () {
          final clusters = [
            _cluster(_point('a', publishedAt: DateTime.utc(2026, 1, 1))),
            _cluster(_point('b', publishedAt: DateTime.utc(2026, 1, 5))),
            _cluster(_point('c', publishedAt: DateTime.utc(2026, 1, 3))),
          ];
          expect(
            topRankedCluster(clusters, ClusterSort.recency)!.seed.id,
            'b',
          );
        },
      );

      test(
        'when publishedAt ties, then the lowest id wins regardless of score',
        () {
          final ts = DateTime.utc(2026, 1, 1);
          final clusters = [
            _cluster(_point('charlie', score: 99, publishedAt: ts)),
            _cluster(_point('alpha', score: 1, publishedAt: ts)),
          ];
          expect(
            topRankedCluster(clusters, ClusterSort.recency)!.seed.id,
            'alpha',
          );
        },
      );
    });
  });

  group('rankSpreadClusters', () {
    test('excludes clusters below minMembers', () {
      final clusters = [
        _clusterN('a', 20),
        _clusterN('b', 3),
        _clusterN('c', 15),
        _clusterN('d', 1),
        _clusterN('e', 12),
      ];
      final picked = rankSpreadClusters(clusters, count: 4, minMembers: 10);
      expect([for (final c in picked) c.seed.id], ['a', 'c', 'e']);
    });

    test('returns all qualifying when fewer than count qualify', () {
      final clusters = [_clusterN('a', 20), _clusterN('b', 15)];
      final picked = rankSpreadClusters(clusters, count: 4, minMembers: 10);
      expect([for (final c in picked) c.seed.id], ['a', 'b']);
    });

    test('samples evenly-spaced rank positions, both ends included', () {
      final clusters = [for (var i = 0; i < 7; i++) _clusterN('$i', 20)];
      final picked = rankSpreadClusters(clusters, count: 4, minMembers: 10);
      expect([for (final c in picked) c.seed.id], ['0', '2', '4', '6']);
    });

    test('preserves rank order — highest-ranked first, lowest last', () {
      final clusters = [for (var i = 0; i < 10; i++) _clusterN('$i', 20)];
      final picked = rankSpreadClusters(clusters, count: 4, minMembers: 10);
      expect(picked.first.seed.id, '0');
      expect(picked.last.seed.id, '9');
    });
  });
}
