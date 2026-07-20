import 'package:flutter_test/flutter_test.dart';
import 'package:geo_social/core/engines/clustering/marker_cluster.dart';
import 'package:geo_social/core/engines/map_render/viewport_cull.dart';
import 'package:geo_social/core/models/near_point.dart';
import 'package:geo_social/core/models/post_type.dart';
import 'package:geo_social/core/models/visibility.dart';

NearPoint _seed(String id) => NearPoint(
      id: id,
      lat: 51.5,
      lng: -0.1,
      score: 0,
      publishedAt: DateTime.utc(2026, 1, 1),
      visibility: Visibility.public,
      isFriend: false,
      isOwn: false,
      postType: PostType.textOnly,
    );

MarkerCluster _cluster(
  String id, {
  ({double lat, double lng}) centroid = const (lat: 0.0, lng: 0.0),
}) =>
    MarkerCluster(
      seed: _seed(id),
      count: 1,
      radiusMetres: 100,
      spread: 0,
      memberIds: [id],
      hull: const [],
      centroid: centroid,
    );

void main() {
  group('padBounds', () {
    test('expands each side by half the span at fraction 0.5', () {
      const b = (minLat: 10.0, maxLat: 20.0, minLng: 100.0, maxLng: 110.0);
      final padded = padBounds(b, 0.5);
      expect(padded.minLat, 5.0);
      expect(padded.maxLat, 25.0);
      expect(padded.minLng, 95.0);
      expect(padded.maxLng, 115.0);
    });

    test('fraction 0 is a no-op', () {
      const b = (minLat: 10.0, maxLat: 20.0, minLng: 100.0, maxLng: 110.0);
      final padded = padBounds(b, 0);
      expect(padded, b);
    });
  });

  group('cullClustersToBounds', () {
    const b = (minLat: 0.0, maxLat: 10.0, minLng: 0.0, maxLng: 10.0);

    test('keeps clusters inside, drops clusters outside', () {
      final inside = _cluster('in', centroid: const (lat: 5.0, lng: 5.0));
      final outside = _cluster('out', centroid: const (lat: 50.0, lng: 50.0));
      final result = cullClustersToBounds([inside, outside], b);
      expect(result.map((c) => c.seed.id), ['in']);
    });

    test('keeps a centroid exactly on the boundary', () {
      final onMin = _cluster('onMin', centroid: const (lat: 0.0, lng: 0.0));
      final onMax = _cluster('onMax', centroid: const (lat: 10.0, lng: 10.0));
      final result = cullClustersToBounds([onMin, onMax], b);
      expect(result.map((c) => c.seed.id), ['onMin', 'onMax']);
    });

    test('preserves input order', () {
      final a = _cluster('a', centroid: const (lat: 1.0, lng: 1.0));
      final b2 = _cluster('b', centroid: const (lat: 2.0, lng: 2.0));
      final c = _cluster('c', centroid: const (lat: 3.0, lng: 3.0));
      final result = cullClustersToBounds([c, a, b2], b);
      expect(result.map((cl) => cl.seed.id), ['c', 'a', 'b']);
    });

    test('empty cluster list does not throw', () {
      expect(cullClustersToBounds(const [], b), isEmpty);
    });

    test('a degenerate (min == max) box does not throw', () {
      const degenerate = (minLat: 5.0, maxLat: 5.0, minLng: 5.0, maxLng: 5.0);
      final onPoint = _cluster('on', centroid: const (lat: 5.0, lng: 5.0));
      final off = _cluster('off', centroid: const (lat: 5.0001, lng: 5.0));
      final result = cullClustersToBounds([onPoint, off], degenerate);
      expect(result.map((c) => c.seed.id), ['on']);
    });
  });
}
