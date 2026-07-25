import 'package:flutter_test/flutter_test.dart';
import 'package:geo_social/core/engines/clustering/marker_cluster.dart';
import 'package:geo_social/core/engines/map_render/feature_builders.dart';
import 'package:geo_social/core/engines/map_render/map_sources.dart';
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

const _kTriangleHull = [
  (lat: 51.0, lng: -0.1),
  (lat: 51.1, lng: -0.1),
  (lat: 51.1, lng: 0.0),
];

MarkerCluster _cluster(
  String id, {
  int count = 1,
  double spread = 0,
  List<({double lat, double lng})> hull = const [],
  ({double lat, double lng}) centroid = const (lat: 52.0, lng: -0.2),
  double hullScale = 1.0,
}) => MarkerCluster(
  seed: _seed(id),
  count: count,
  radiusMetres: 100,
  spread: spread,
  memberIds: [id],
  hull: hull,
  centroid: centroid,
  hullScale: hullScale,
);

void main() {
  group('clusterFeature', () {
    test('geometry is the centroid, not the seed', () {
      final c = _cluster('a', centroid: const (lat: 52.0, lng: -0.2));
      final f = clusterFeature(c, 51.5);
      expect(f['geometry'], {
        'type': 'Point',
        'coordinates': [-0.2, 52.0],
      });
    });

    test('hulled is true when the cluster carries a hull', () {
      final c = _cluster('a', hull: _kTriangleHull);
      final f = clusterFeature(c, 51.5);
      expect(f['properties']['hulled'], isTrue);
    });

    test('hulled is false for a degenerate/fallback cluster', () {
      final c = _cluster('a');
      final f = clusterFeature(c, 51.5);
      expect(f['properties']['hulled'], isFalse);
    });

    test('count, postType, hl and id are preserved unchanged', () {
      final c = _cluster('a', count: 3);
      final f = clusterFeature(c, 51.5, highlightIds: {'a'});
      expect(f['id'], 'a');
      expect(f['properties']['count'], '3');
      expect(f['properties']['postType'], 'text_only');
      expect(f['properties']['hl'], hlInList);
    });
  });

  group('clusterHullFeature', () {
    test(
      'emits a closed Polygon ring from the hull, vertex order preserved',
      () {
        final c = _cluster('a', hull: _kTriangleHull);
        final f = clusterHullFeature(c);
        expect(f['geometry']['type'], 'Polygon');
        final ring = (f['geometry']['coordinates'] as List).first as List;
        expect(ring, [
          [-0.1, 51.0],
          [-0.1, 51.1],
          [0.0, 51.1],
          [-0.1, 51.0], // closed — first vertex repeated
        ]);
      },
    );

    test('id is the seed id', () {
      final c = _cluster('xyz', hull: _kTriangleHull);
      expect(clusterHullFeature(c)['id'], 'xyz');
    });

    test('hl reflects primary/highlight state', () {
      final c = _cluster('a', hull: _kTriangleHull);
      expect(clusterHullFeature(c)['properties']['hl'], hlDefault);
      expect(
        clusterHullFeature(c, highlightIds: {'a'})['properties']['hl'],
        hlInList,
      );
      expect(
        clusterHullFeature(c, primaryId: 'a')['properties']['hl'],
        hlPrimary,
      );
    });

    test('hullScale > 1 scales the ring about the centroid; '
        "clusterFeature's point stays at the centroid", () {
      const centroid = (lat: 51.05, lng: -0.05);
      final c = _cluster(
        'a',
        hull: _kTriangleHull,
        centroid: centroid,
        hullScale: 2.0,
      );

      final ring =
          (clusterHullFeature(c)['geometry']['coordinates'] as List).first
              as List;
      for (var i = 0; i < _kTriangleHull.length; i++) {
        final v = _kTriangleHull[i];
        final vertex = ring[i] as List;
        expect(
          vertex[0],
          closeTo(centroid.lng + 2.0 * (v.lng - centroid.lng), 1e-9),
        );
        expect(
          vertex[1],
          closeTo(centroid.lat + 2.0 * (v.lat - centroid.lat), 1e-9),
        );
      }
      // Closed ring — the closing vertex repeats the (scaled) first one.
      expect(ring.last[0], closeTo(ring.first[0] as double, 1e-9));
      expect(ring.last[1], closeTo(ring.first[1] as double, 1e-9));

      final pointFeature = clusterFeature(c, 51.5);
      expect(pointFeature['geometry'], {
        'type': 'Point',
        'coordinates': [centroid.lng, centroid.lat],
      });
    });
  });

  group('previewSlotName', () {
    test('names a slot by its index', () {
      expect(previewSlotName(0), 'preview-0');
      expect(previewSlotName(7), 'preview-7');
    });
  });

  group('previewFeature', () {
    test('sits at the centroid and carries its slot name as iconImage', () {
      final c = _cluster('a', centroid: const (lat: 52.0, lng: -0.2));
      final f = previewFeature(c, 3);

      expect(f['id'], 'a');
      expect(f['geometry'], {
        'type': 'Point',
        'coordinates': [-0.2, 52.0],
      });
      expect(f['properties'], {'iconImage': 'preview-3'});
    });
  });

  group('textMarkerFeature', () {
    test('sits at the centroid, matching previewFeature', () {
      final c = _cluster('a', centroid: const (lat: 52.0, lng: -0.2));
      final f = textMarkerFeature(c, resolved: true, text: 'hello');

      expect(f['id'], 'a');
      expect(f['geometry'], {
        'type': 'Point',
        'coordinates': [-0.2, 52.0],
      });
    });

    test('resolved carries the real text and the resolved frame image', () {
      final c = _cluster('a');
      final f = textMarkerFeature(c, resolved: true, text: 'hello world');

      expect(f['properties'], {
        'iconImage': kMarkerFrameTextImage,
        'text': 'hello world',
      });
    });

    test('loading carries an empty string and the skeleton frame image, '
        'ignoring any text passed in', () {
      final c = _cluster('a');
      final f = textMarkerFeature(c, resolved: false, text: 'hello world');

      expect(f['properties'], {
        'iconImage': kMarkerFrameTextSkeletonImage,
        'text': '',
      });
    });
  });

  group('dotFeature', () {
    test('sits at the seed\'s real GPS coordinate, not the centroid', () {
      final c = _cluster('a', centroid: const (lat: 52.0, lng: -0.2));
      final f = dotFeature(c);

      expect(f['id'], 'a');
      expect(f['geometry'], {
        'type': 'Point',
        'coordinates': [-0.1, 51.5],
      });
    });
  });

  group('stemFeature', () {
    test('runs straight from the seed to the centroid once separation '
        'clears the threshold', () {
      final c = _cluster('a', centroid: const (lat: 51.6, lng: -0.1));
      final f = stemFeature(c, minSeparationMetres: 5.0);

      expect(f, isNotNull);
      expect(f!['id'], 'a');
      expect(f['geometry'], {
        'type': 'LineString',
        'coordinates': [
          [-0.1, 51.5],
          [-0.1, 51.6],
        ],
      });
    });

    test('a degenerate stem (seed and centroid coincide) is omitted', () {
      final c = _cluster('a', centroid: const (lat: 51.5, lng: -0.1));

      expect(stemFeature(c, minSeparationMetres: 5.0), isNull);
    });

    test('a small but nonzero separation under the threshold is omitted', () {
      // ~4.4 m north of the seed at this latitude (0.00004deg lat ~ 4.4m).
      final c = _cluster('a', centroid: const (lat: 51.50004, lng: -0.1));

      expect(stemFeature(c, minSeparationMetres: 10.0), isNull);
    });
  });
}
