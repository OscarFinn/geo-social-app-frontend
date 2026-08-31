import 'package:flutter_test/flutter_test.dart';
import 'package:geo_social/core/engines/clustering/marker_cluster.dart';
import 'package:geo_social/core/engines/mercator.dart';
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

MarkerCluster _cluster(({double lat, double lng}) centroid) => MarkerCluster(
  leader: _seed('a'),
  count: 1,
  radiusMetres: 100,
  spread: 0,
  memberIds: const ['a'],
  hull: const [],
  centroid: centroid,
);

void main() {
  group('MarkerCluster centroid mercator fields', () {
    test('centroidMx equals mercatorXFraction of the centroid lng', () {
      const centroid = (lat: 12.3, lng: -45.6);
      final cluster = _cluster(centroid);
      expect(cluster.centroidMx, mercatorXFraction(centroid.lng));
    });

    test('centroidMy equals mercatorYFraction of the centroid lat', () {
      const centroid = (lat: 12.3, lng: -45.6);
      final cluster = _cluster(centroid);
      expect(cluster.centroidMy, mercatorYFraction(centroid.lat));
    });

    test('a second cluster with a different centroid gets its own values', () {
      const centroidA = (lat: 0.0, lng: 0.0);
      const centroidB = (lat: 51.5, lng: -0.1);
      final a = _cluster(centroidA);
      final b = _cluster(centroidB);
      expect(a.centroidMx, mercatorXFraction(centroidA.lng));
      expect(a.centroidMy, mercatorYFraction(centroidA.lat));
      expect(b.centroidMx, mercatorXFraction(centroidB.lng));
      expect(b.centroidMy, mercatorYFraction(centroidB.lat));
    });
  });
}
