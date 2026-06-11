import 'package:flutter_test/flutter_test.dart';
import 'package:geo_social/clustering/marker_cluster.dart';
import 'package:geo_social/models/discovery_cluster.dart';
import 'package:geo_social/models/post_point.dart';
import 'package:geo_social/models/post_type.dart';
import 'package:geo_social/models/visibility.dart';
import 'package:geo_social/screens/map/marker_send_guard.dart';

PostPoint _pp(String id) => PostPoint(
      id: id,
      lat: 51.5,
      lng: -0.1,
      cell: 'c',
      score: 0,
      publishedAt: DateTime.utc(2026),
      visibility: Visibility.public,
      isFriend: false,
      isOwn: false,
      postType: PostType.textOnly,
    );

MarkerCluster _mc(String id, {int count = 1, double spread = 0}) =>
    MarkerCluster(seed: _pp(id), count: count, spread: spread, memberIds: [id]);

DiscoveryCluster _dc(String cellId, {int postCount = 5}) =>
    DiscoveryCluster(cellId: cellId, postCount: postCount, friendCount: 0);

void main() {
  group('clustersSame', () {
    test('null previous → false (first send always goes through)', () {
      expect(clustersSame([_mc('a')], null), isFalse);
    });

    test('empty vs null → false', () {
      expect(clustersSame([], null), isFalse);
    });

    test('identical list → true', () {
      final list = [_mc('a'), _mc('b', count: 3, spread: 50.0)];
      expect(clustersSame(list, list), isTrue);
    });

    test('structurally equal new list → true', () {
      final a = [_mc('a', count: 2, spread: 30.0)];
      final b = [_mc('a', count: 2, spread: 30.0)];
      expect(clustersSame(a, b), isTrue);
    });

    test('different seed id → false', () {
      expect(clustersSame([_mc('b')], [_mc('a')]), isFalse);
    });

    test('different count → false', () {
      expect(clustersSame([_mc('a', count: 2)], [_mc('a', count: 3)]), isFalse);
    });

    test('different spread → false', () {
      expect(clustersSame([_mc('a', spread: 10.0)], [_mc('a', spread: 20.0)]), isFalse);
    });

    test('different lengths → false', () {
      expect(clustersSame([_mc('a'), _mc('b')], [_mc('a')]), isFalse);
    });
  });

  group('discoverySame', () {
    test('null previous → false', () {
      expect(discoverySame([_dc('cell1')], null), isFalse);
    });

    test('identical list → true', () {
      final list = [_dc('cell1'), _dc('cell2', postCount: 10)];
      expect(discoverySame(list, list), isTrue);
    });

    test('structurally equal new list → true', () {
      expect(
        discoverySame([_dc('cell1', postCount: 5)], [_dc('cell1', postCount: 5)]),
        isTrue,
      );
    });

    test('different cellId → false', () {
      expect(discoverySame([_dc('cell2')], [_dc('cell1')]), isFalse);
    });

    test('different postCount → false', () {
      expect(discoverySame([_dc('cell1', postCount: 6)], [_dc('cell1', postCount: 5)]), isFalse);
    });
  });
}
