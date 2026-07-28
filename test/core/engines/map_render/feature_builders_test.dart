import 'dart:math';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:geo_social/core/engines/clustering/marker_cluster.dart';
import 'package:geo_social/core/engines/map_render/feature_builders.dart';
import 'package:geo_social/core/engines/map_render/map_sources.dart';
import 'package:geo_social/core/engines/map_render/scene_marker.dart';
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

const _kRampOuter = ui.Color(0xFF0000FF);
const _kRampInner = ui.Color(0xFF00FF00);

SceneMarker _marker(
  String id, {
  ({double lat, double lng}) centroid = const (lat: 51.5, lng: -0.1),
  ({double lat, double lng}) seed = const (lat: 51.5, lng: -0.1),
  required MarkerForm form,
  bool offscreen = false,
}) => SceneMarker(
  id: id,
  centroidLat: centroid.lat,
  centroidLng: centroid.lng,
  seedLat: seed.lat,
  seedLng: seed.lng,
  form: form,
  offscreen: offscreen,
);

void main() {
  group('clusterFeature', () {
    test('geometry is the centroid, not the seed', () {
      final c = _cluster('a', centroid: const (lat: 52.0, lng: -0.2));
      final f = clusterFeature(
        c,
        51.5,
        outerColor: _kRampOuter,
        innerColor: _kRampInner,
        spanBands: 4,
      );
      expect(f['geometry'], {
        'type': 'Point',
        'coordinates': [-0.2, 52.0],
      });
    });

    test('hulled is true when the cluster carries a hull', () {
      final c = _cluster('a', hull: _kTriangleHull);
      final f = clusterFeature(
        c,
        51.5,
        outerColor: _kRampOuter,
        innerColor: _kRampInner,
        spanBands: 4,
      );
      expect(f['properties']['hulled'], isTrue);
    });

    List<Map<String, dynamic>> ringsFor(int count, {int spanBands = 4}) =>
        clusterHullRingFeatures(
          _cluster('a', hull: _kTriangleHull, count: count),
          stepFraction: 0.08,
          outerColor: _kRampOuter,
          innerColor: _kRampInner,
          spanBands: spanBands,
        );

    test('the innermost ring is the inner colour whatever the count', () {
      for (final count in [4, 90, 1500, 50000]) {
        expect(
          ringsFor(count).last['properties']['ringColor'],
          '#00FF00',
          reason: 'count $count',
        );
      }
    });

    test('a deeper cell carries its outermost ring further toward the outer '
        'colour, so hue reads as count before the rings are counted', () {
      // The ramp is anchored at the inside, so depth widens the span rather
      // than renormalising it.
      int blueOf(Map<String, dynamic> f) => int.parse(
        (f['properties']['ringColor'] as String).substring(5),
        radix: 16,
      );

      final shallow = blueOf(ringsFor(90).first); // 2 bands
      final deep = blueOf(ringsFor(50000).first); // 5 bands
      expect(deep, greaterThan(shallow));
    });

    test('a single-band cell is entirely the inner colour', () {
      expect(ringsFor(4).single['properties']['ringColor'], '#00FF00');
    });

    test('bands sit one ramp step apart, so a deeper cell reuses the same '
        'steps and simply starts further out', () {
      final shallow =
          ringsFor(1500) // 4 bands
              .map((f) => f['properties']['ringColor'])
              .toList();
      final deep =
          ringsFor(50000) // 5 bands
              .map((f) => f['properties']['ringColor'])
              .toList();
      expect(
        deep.sublist(1),
        shallow,
        reason: 'the ramp is anchored at the inside, not renormalised',
      );
    });

    test('a hull-less cell carries a ring scale per band it reaches', () {
      final c = _cluster('a', count: 11);
      final f = clusterFeature(
        c,
        51.5,
        outerColor: _kRampOuter,
        innerColor: _kRampInner,
        spanBands: 4,
      );
      expect(f['properties']['ringScale1'], isA<double>());
      expect(f['properties']['ringScale2'], isA<double>());
      expect(
        f['properties'].containsKey('ringScale3'),
        isFalse,
        reason: '11 members reaches two bands, not three',
      );
    });

    test('ring scales shrink inward, matching the hull model', () {
      final c = _cluster('a', count: 11);
      final f = clusterFeature(
        c,
        51.5,
        outerColor: _kRampOuter,
        innerColor: _kRampInner,
        spanBands: 4,
      );
      expect(
        f['properties']['ringScale2'],
        lessThan(f['properties']['ringScale1'] as double),
      );
    });

    test('a hulled cell carries no ring scales — its rings are polygons', () {
      final c = _cluster('a', count: 11, hull: _kTriangleHull);
      final f = clusterFeature(
        c,
        51.5,
        outerColor: _kRampOuter,
        innerColor: _kRampInner,
        spanBands: 4,
      );
      expect(f['properties'].containsKey('ringScale1'), isFalse);
    });

    test('hulled is false for a degenerate/fallback cluster', () {
      final c = _cluster('a');
      final f = clusterFeature(
        c,
        51.5,
        outerColor: _kRampOuter,
        innerColor: _kRampInner,
        spanBands: 4,
      );
      expect(f['properties']['hulled'], isFalse);
    });

    test('hl and id are preserved unchanged', () {
      final c = _cluster('a', count: 3);
      final f = clusterFeature(
        c,
        51.5,
        outerColor: _kRampOuter,
        innerColor: _kRampInner,
        spanBands: 4,
        highlightIds: {'a'},
      );
      expect(f['id'], 'a');
      expect(f['properties']['hl'], hlInList);
    });

    test('carries neither count nor postType — the label layers they fed '
        'are gone', () {
      final c = _cluster('a', count: 3);
      final f = clusterFeature(
        c,
        51.5,
        outerColor: _kRampOuter,
        innerColor: _kRampInner,
        spanBands: 4,
      );
      expect(f['properties'].containsKey('count'), isFalse);
      expect(f['properties'].containsKey('postType'), isFalse);
    });
  });

  group('clusterHullFeature', () {
    test(
      'emits a closed Polygon ring from the hull, vertex order preserved',
      () {
        final c = _cluster('a', hull: _kTriangleHull);
        final f = clusterHullFeature(
          c,
          outerColor: _kRampOuter,
          innerColor: _kRampInner,
          spanBands: 4,
        );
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
      expect(
        clusterHullFeature(
          c,
          outerColor: _kRampOuter,
          innerColor: _kRampInner,
          spanBands: 4,
        )['id'],
        'xyz',
      );
    });

    test('a cell under ten members emits its first, still-growing ring', () {
      final c = _cluster('a', hull: _kTriangleHull, count: 4);
      expect(
        clusterHullRingFeatures(
          c,
          stepFraction: 0.08,
          outerColor: _kRampOuter,
          innerColor: _kRampInner,
          spanBands: 4,
        ),
        hasLength(1),
      );
    });

    test('one ring per power of ten reached', () {
      final c = _cluster('a', hull: _kTriangleHull, count: 1500);
      expect(
        clusterHullRingFeatures(
          c,
          stepFraction: 0.08,
          outerColor: _kRampOuter,
          innerColor: _kRampInner,
          spanBands: 4,
        ),
        hasLength(4),
      );
    });

    test('ring features carry their band and shrink inward in order', () {
      final c = _cluster('a', hull: _kTriangleHull, count: 1500);
      final rings = clusterHullRingFeatures(
        c,
        stepFraction: 0.08,
        outerColor: _kRampOuter,
        innerColor: _kRampInner,
        spanBands: 4,
      );

      expect(
        rings.map((f) => f['properties']['ring']),
        [1, 2, 3, 4],
        reason: 'the outline is the cell edge; every band is a real ring',
      );

      double spanOf(Map<String, dynamic> f) {
        final ring = (f['geometry']['coordinates'] as List).first as List;
        final lngs = [for (final p in ring) (p as List)[0] as double];
        return lngs.reduce(max) - lngs.reduce(min);
      }

      final spans = rings.map(spanOf).toList();
      expect(
        spans[1],
        lessThan(spans[0]),
        reason: 'each band sits inside the one before it',
      );
      expect(spans[2], lessThan(spans[1]));
    });

    test('ring features share the seed id and highlight of their cell', () {
      final c = _cluster('a', hull: _kTriangleHull, count: 1500);
      final rings = clusterHullRingFeatures(
        c,
        stepFraction: 0.08,
        outerColor: _kRampOuter,
        innerColor: _kRampInner,
        spanBands: 4,
        primaryId: 'a',
      );
      expect(rings.every((f) => f['id'] == 'a'), isTrue);
      expect(rings.every((f) => f['properties']['hl'] == hlPrimary), isTrue);
    });

    test(
      'the cell own feature carries no band, so a fill can exclude rings',
      () {
        final c = _cluster('a', hull: _kTriangleHull, count: 1500);
        expect(
          clusterHullFeature(
            c,
            outerColor: _kRampOuter,
            innerColor: _kRampInner,
            spanBands: 4,
          )['properties'].containsKey('band'),
          isFalse,
        );
      },
    );

    test('count is numeric and present for a single-member cell', () {
      final c = _cluster('a', hull: _kTriangleHull);
      expect(
        clusterHullFeature(
          c,
          outerColor: _kRampOuter,
          innerColor: _kRampInner,
          spanBands: 4,
        )['properties']['count'],
        isA<int>(),
      );
      expect(
        clusterHullFeature(
          c,
          outerColor: _kRampOuter,
          innerColor: _kRampInner,
          spanBands: 4,
        )['properties']['count'],
        c.count,
      );
    });

    test('hl reflects primary/highlight state', () {
      final c = _cluster('a', hull: _kTriangleHull);
      expect(
        clusterHullFeature(
          c,
          outerColor: _kRampOuter,
          innerColor: _kRampInner,
          spanBands: 4,
        )['properties']['hl'],
        hlDefault,
      );
      expect(
        clusterHullFeature(
          c,
          outerColor: _kRampOuter,
          innerColor: _kRampInner,
          spanBands: 4,
          highlightIds: {'a'},
        )['properties']['hl'],
        hlInList,
      );
      expect(
        clusterHullFeature(
          c,
          outerColor: _kRampOuter,
          innerColor: _kRampInner,
          spanBands: 4,
          primaryId: 'a',
        )['properties']['hl'],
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
          (clusterHullFeature(
                        c,
                        outerColor: _kRampOuter,
                        innerColor: _kRampInner,
                        spanBands: 4,
                      )['geometry']['coordinates']
                      as List)
                  .first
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

      final pointFeature = clusterFeature(
        c,
        51.5,
        outerColor: _kRampOuter,
        innerColor: _kRampInner,
        spanBands: 4,
      );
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

  group('cardFeature', () {
    test('photo form sits at the centroid and carries its slot name as '
        'iconImage, with the card part tag and no text property', () {
      final m = _marker(
        'a',
        centroid: const (lat: 52.0, lng: -0.2),
        form: const PhotoMarker(3),
      );
      final f = cardFeature(m);

      expect(f['id'], 'a');
      expect(f['geometry'], {
        'type': 'Point',
        'coordinates': [-0.2, 52.0],
      });
      expect(f['properties'], {
        'iconImage': 'preview-3',
        'part': 'card',
        'offscreen': false,
      });
    });

    test('photo form carries the offscreen flag it is given', () {
      final m = _marker('a', form: const PhotoMarker(3), offscreen: true);
      final f = cardFeature(m);

      expect(f['properties']['offscreen'], isTrue);
    });

    test('resolved text form (a composed slot) sits at the centroid and '
        "carries its slot's preview name, like a photo card", () {
      final m = _marker(
        'a',
        centroid: const (lat: 52.0, lng: -0.2),
        form: const TextMarker(5),
      );
      final f = cardFeature(m);

      expect(f['id'], 'a');
      expect(f['geometry'], {
        'type': 'Point',
        'coordinates': [-0.2, 52.0],
      });
      expect(f['properties'], {
        'iconImage': 'preview-5',
        'part': 'card',
        'offscreen': false,
      });
    });

    test('loading text form (null slot) carries the shared skeleton frame '
        'image, not a preview slot name', () {
      final m = _marker('a', form: const TextMarker(null));
      final f = cardFeature(m);

      expect(f['properties'], {
        'iconImage': kMarkerFrameTextSkeletonImage,
        'part': 'card',
        'offscreen': false,
      });
    });

    test('text form carries the offscreen flag it is given', () {
      final m = _marker('a', form: const TextMarker(5), offscreen: true);
      final f = cardFeature(m);

      expect(f['properties']['offscreen'], isTrue);
    });
  });

  group('viewQuadFeature', () {
    test('closes the ring back to the first corner, in lng/lat order', () {
      final quad = [
        (mx: 0.50, my: 0.30),
        (mx: 0.51, my: 0.30),
        (mx: 0.51, my: 0.31),
        (mx: 0.50, my: 0.31),
      ];

      final ring =
          (viewQuadFeature(quad)['geometry']
                  as Map<String, dynamic>)['coordinates']
              as List<List<List<double>>>;

      expect(ring.single.length, 5);
      expect(ring.single.first, ring.single.last);
      expect(
        ring.single[0][0],
        closeTo(lngDegFromMercatorXFraction(0.50), 1e-9),
      );
      expect(
        ring.single[0][1],
        closeTo(latDegFromMercatorYFraction(0.30), 1e-9),
      );
    });
  });

  group('viewQuadBandFeatures', () {
    final quad = [
      (mx: 0.0, my: 0.0),
      (mx: 1.0, my: 0.0),
      (mx: 1.0, my: 1.0),
      (mx: 0.0, my: 1.0),
    ];
    const near = ui.Color(0xFF00FF00);
    const far = ui.Color(0xFF0000FF);

    test('one closed polygon per band, nearest first', () {
      final features = viewQuadBandFeatures(
        quad,
        bands: 10,
        nearColor: near,
        farColor: far,
      );

      expect(features.length, 10);
      for (final f in features) {
        final ring =
            ((f['geometry'] as Map<String, dynamic>)['coordinates']
                    as List<List<List<double>>>)
                .single;
        expect(ring.length, 5);
        expect(ring.first, ring.last);
      }
      expect(features.first['properties']['band'], 0);
      expect(features.last['properties']['band'], 9);
    });

    test('walks the ramp near to far, a distinct colour per band', () {
      final features = viewQuadBandFeatures(
        quad,
        bands: 10,
        nearColor: near,
        farColor: far,
      );
      final colours = [
        for (final f in features) f['properties']['bandColor'] as String,
      ];

      // Endpoints aren't asserted exactly: a saturated colour doesn't survive
      // the OKLCH round-trip unchanged (gamut clamp), so the contract is the
      // direction of travel, not the literal hex.
      expect(colours.toSet().length, 10);
      expect(
        _channelDistance(colours.first, near),
        lessThan(_channelDistance(colours.last, near)),
      );
    });
  });

  group('dotFeature', () {
    test('sits at the marker\'s seed coordinate, not the centroid, and '
        'carries the dot part tag', () {
      final m = _marker(
        'a',
        centroid: const (lat: 52.0, lng: -0.2),
        seed: const (lat: 51.5, lng: -0.1),
        form: const PhotoMarker(0),
      );
      final f = dotFeature(m);

      expect(f['id'], 'a');
      expect(f['geometry'], {
        'type': 'Point',
        'coordinates': [-0.1, 51.5],
      });
      expect(f['properties'], {'part': 'dot'});
    });
  });
}

/// Straight-line RGB distance between a `#RRGGBB` string and a colour — used
/// to assert which end of a ramp a band sits nearer, without pinning a hex
/// that the OKLCH round-trip is free to nudge.
double _channelDistance(String hex, ui.Color colour) {
  final value = int.parse(hex.substring(1), radix: 16);
  final dr = ((value >> 16) & 0xFF) - (colour.r * 255).round();
  final dg = ((value >> 8) & 0xFF) - (colour.g * 255).round();
  final db = (value & 0xFF) - (colour.b * 255).round();
  return sqrt((dr * dr + dg * dg + db * db).toDouble());
}
