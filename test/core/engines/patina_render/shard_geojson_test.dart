import 'dart:math' show max;
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';

import 'package:geo_social/core/engines/patina_render/cell_geometry_builder.dart';
import 'package:geo_social/core/engines/patina_render/mercator_grid.dart'
    show latDegFromMercatorYFraction;
import 'package:geo_social/core/engines/patina_render/packed_cell_geometry.dart';
import 'package:geo_social/core/engines/patina_render/shard_geojson.dart';
import 'package:geo_social/core/engines/patina_render/tile_features.dart';

const _emptyBbox = (minX: 0.0, minY: 0.0, maxX: 1.0, maxY: 1.0);

PackedPolygons _emptyPolygons() =>
    PackedPolygons.fromFeatures(const [], bbox: _emptyBbox);
PackedLines _emptyLines() => PackedLines.fromLines(const [], bbox: _emptyBbox);

CellGeometry _emptyCellGeometry() => CellGeometry(
  ground: _emptyPolygons(),
  buildings: _emptyPolygons(),
  roads: _emptyLines(),
  waterways: _emptyLines(),
);

const _squareRing = [
  (mx: 0.2, my: 0.2),
  (mx: 0.4, my: 0.2),
  (mx: 0.4, my: 0.4),
  (mx: 0.2, my: 0.4),
];
const _squareBbox = (minX: 0.2, minY: 0.2, maxX: 0.4, maxY: 0.4);

const _twoPointLine = [(mx: 0.1, my: 0.1), (mx: 0.3, my: 0.3)];
const _lineBbox = (minX: 0.1, minY: 0.1, maxX: 0.3, maxY: 0.3);

Float64List _flatRing(List<({double mx, double my})> points) =>
    Float64List.fromList([
      for (final p in points) ...[p.mx, p.my],
    ]);

List<Map<String, Object?>> _features(Map<String, Object?> collection) =>
    (collection['features'] as List).cast<Map<String, Object?>>();

CellGeometry _groundOnly(PackedPolygons ground) => CellGeometry(
  ground: ground,
  buildings: _emptyPolygons(),
  roads: _emptyLines(),
  waterways: _emptyLines(),
);

void main() {
  group('assembleShardGeoJson', () {
    group('FeatureCollection structure', () {
      test('no members produces one empty, structurally valid collection', () {
        final result = assembleShardGeoJson(const []);

        expect(result, {'type': 'FeatureCollection', 'features': const []});
      });

      test('a member with every container empty still yields an empty '
          'collection', () {
        final result = assembleShardGeoJson([('cell-a', _emptyCellGeometry())]);

        expect(result['type'], 'FeatureCollection');
        expect(_features(result), isEmpty);
      });
    });

    test('routes every container into the one collection, tagged by class, '
        'in ground -> road -> building -> waterway order', () {
      final geometry = CellGeometry(
        ground: PackedPolygons.fromFeatures([
          (classId: kClassGeometryIds['grass']!, rings: [_squareRing]),
        ], bbox: _squareBbox),
        buildings: PackedPolygons.fromFeatures([
          (classId: kClassGeometryIds['building']!, rings: [_squareRing]),
        ], bbox: _squareBbox),
        roads: PackedLines.fromLines([
          (classId: kClassGeometryIds['motorway']!, points: _twoPointLine),
        ], bbox: _lineBbox),
        waterways: PackedLines.fromLines([
          (classId: kClassGeometryIds['river']!, points: _twoPointLine),
        ], bbox: _lineBbox),
      );

      final result = assembleShardGeoJson([('cell-a', geometry)]);
      final features = _features(result);
      expect(features, hasLength(4));

      final ground = features[0];
      expect(ground['properties'], {
        'cellId': 'cell-a',
        'class': kClassGeometryIds['grass'],
      });
      expect((ground['geometry'] as Map)['type'], 'Polygon');

      final road = features[1];
      expect(road['properties'], {
        'cellId': 'cell-a',
        'class': kClassGeometryIds['motorway'],
      });
      expect((road['geometry'] as Map)['type'], 'LineString');

      final building = features[2];
      expect(building['properties'], {
        'cellId': 'cell-a',
        'class': kClassGeometryIds['building'],
      });

      final waterway = features[3];
      expect(waterway['properties'], {
        'cellId': 'cell-a',
        'class': kClassGeometryIds['river'],
      });
    });

    test('the ground block keeps the undercoat as its own feature 0 even '
        'when the cell carries other ground features too', () {
      final geometry = CellGeometry(
        ground: PackedPolygons.fromFeatures([
          (classId: kClassGeometryIds['background']!, rings: [_squareRing]),
          (classId: kClassGeometryIds['grass']!, rings: [_squareRing]),
        ], bbox: _squareBbox),
        buildings: _emptyPolygons(),
        roads: _emptyLines(),
        waterways: _emptyLines(),
      );

      final result = assembleShardGeoJson([('cell-a', geometry)]);
      final features = _features(result);

      expect(features, hasLength(2));
      expect(features[0]['properties'], {
        'cellId': 'cell-a',
        'class': kClassGeometryIds['background'],
      });
      expect(features[1]['properties'], {
        'cellId': 'cell-a',
        'class': kClassGeometryIds['grass'],
      });
    });

    test('feature properties are exactly cellId and the int class id', () {
      final packed = PackedPolygons.fromFeatures([
        (classId: kClassGeometryIds['wood']!, rings: [_squareRing]),
      ], bbox: _squareBbox);

      final result = assembleShardGeoJson([('cell-xyz', _groundOnly(packed))]);
      final properties = _features(result).single['properties'] as Map;

      expect(properties.keys.toSet(), {'cellId', 'class'});
      expect(properties['cellId'], 'cell-xyz');
      expect(properties['cellId'], isA<String>());
      expect(properties['class'], kClassGeometryIds['wood']);
      expect(properties['class'], isA<int>());
    });

    group('ring closure', () {
      test('closes the outer ring without mutating the unclosed input', () {
        final inputRing = [
          (mx: 0.2, my: 0.2),
          (mx: 0.4, my: 0.2),
          (mx: 0.4, my: 0.4),
          (mx: 0.2, my: 0.4),
        ];
        final packed = PackedPolygons.fromFeatures([
          (classId: kClassGeometryIds['grass']!, rings: [inputRing]),
        ], bbox: _squareBbox);

        final result = assembleShardGeoJson([('cell-a', _groundOnly(packed))]);
        final ring =
            ((_features(result).single['geometry'] as Map)['coordinates']
                        as List)
                    .first
                as List;

        expect(ring.length, inputRing.length + 1);
        expect(ring.first, ring.last);

        expect(inputRing.length, 4);
        expect(inputRing.first, (mx: 0.2, my: 0.2));
        expect(inputRing.last, (mx: 0.2, my: 0.4));
      });

      test(
        'preserves holes as additional closed rings on the same feature',
        () {
          const outer = [
            (mx: 0.2, my: 0.2),
            (mx: 0.6, my: 0.2),
            (mx: 0.6, my: 0.6),
            (mx: 0.2, my: 0.6),
          ];
          const hole = [
            (mx: 0.3, my: 0.3),
            (mx: 0.4, my: 0.3),
            (mx: 0.4, my: 0.4),
            (mx: 0.3, my: 0.4),
          ];
          const bbox = (minX: 0.2, minY: 0.2, maxX: 0.6, maxY: 0.6);

          final packed = PackedPolygons.fromFeatures([
            (classId: kClassGeometryIds['grass']!, rings: [outer, hole]),
          ], bbox: bbox);

          final result = assembleShardGeoJson([
            ('cell-a', _groundOnly(packed)),
          ]);
          final rings =
              ((_features(result).single['geometry'] as Map)['coordinates']
                      as List)
                  .cast<List>();

          expect(rings.length, 2);
          expect(rings[0].length, outer.length + 1);
          expect(rings[1].length, hole.length + 1);
          expect(rings[0].first, rings[0].last);
          expect(rings[1].first, rings[1].last);

          final lngTolerance = packed.scaleX / 2 * (1 + 1e-6) * 360;
          for (var i = 0; i < hole.length; i++) {
            final expectedLng = hole[i].mx * 360 - 180;
            expect(
              (rings[1][i] as List)[0],
              closeTo(expectedLng, lngTolerance),
            );
          }
        },
      );
    });

    test('mercator fraction converts to [lng, lat] against a hand-computed '
        'fixture point', () {
      // Quantised exactly against its own bbox corner, so the decoded
      // mercator fraction equals the input with zero rounding error.
      final packed = PackedLines.fromLines(
        [
          (
            classId: kClassGeometryIds['motorway']!,
            points: const [(mx: 0.75, my: 0.25), (mx: 0.9, my: 0.6)],
          ),
        ],
        bbox: (minX: 0.75, minY: 0.25, maxX: 0.9, maxY: 0.6),
      );

      final geometry = CellGeometry(
        ground: _emptyPolygons(),
        buildings: _emptyPolygons(),
        roads: packed,
        waterways: _emptyLines(),
      );

      final result = assembleShardGeoJson([('cell-a', geometry)]);
      final points =
          ((_features(result).single['geometry'] as Map)['coordinates'] as List)
              .cast<List>();
      final first = points.first;

      // Independently derived, not via latDegFromMercatorYFraction: lng is
      // the exact linear inverse of mx * 360 - 180; lat at my=0.25 is the
      // closed form atan(sinh(pi - 2*pi*my)), computed to full precision
      // out-of-band (python's math.atan/math.sinh) rather than by calling
      // the code under test.
      expect(first[0], 90.0);
      expect(first[1], closeTo(66.51326044311186, 1e-6));
    });

    test('round-trips a known ring through the real builders within the '
        'quantisation half-step', () {
      const cellBoundary = [
        (mx: 0.3, my: 0.1),
        (mx: 0.6, my: 0.1),
        (mx: 0.6, my: 0.4),
        (mx: 0.3, my: 0.4),
      ];
      const knownRing = [
        (mx: 0.35, my: 0.15),
        (mx: 0.45, my: 0.15),
        (mx: 0.45, my: 0.25),
        (mx: 0.35, my: 0.25),
      ];

      final geometry = buildCellGeometry(
        cellBoundary: cellBoundary,
        tileZoom: 1,
        tiles: [
          (
            tileX: 0,
            tileY: 0,
            features: ClassifiedTileFeatures(
              groundPolygonsByClass: {
                'grass': [_flatRing(knownRing)],
              },
            ),
          ),
        ],
      );

      final result = assembleShardGeoJson([('cell-a', geometry)]);
      // Ground feature 0 is the builder's own background undercoat (the
      // cell boundary, not knownRing) — the grass feature under test is
      // feature 1.
      final grassFeature = _features(result).firstWhere(
        (f) => (f['properties'] as Map)['class'] == kClassGeometryIds['grass'],
      );
      final ring =
          ((grassFeature['geometry'] as Map)['coordinates'] as List).first
              as List;

      expect(ring.length, knownRing.length + 1);

      final halfStepX = geometry.ground.scaleX / 2 * (1 + 1e-6);
      final halfStepY = geometry.ground.scaleY / 2 * (1 + 1e-6);
      final lngTolerance = halfStepX * 360;

      for (var i = 0; i < knownRing.length; i++) {
        final known = knownRing[i];
        final expectedLng = known.mx * 360 - 180;
        final expectedLat = latDegFromMercatorYFraction(known.my);
        // The half-step bound in mercator-fraction space, carried through
        // the same (nonlinear) y -> lat inverse to bound quantisation
        // noise — not to derive the expected value, which comes straight
        // from the known input ring.
        final latTolerance = max(
          (latDegFromMercatorYFraction(known.my + halfStepY) - expectedLat)
              .abs(),
          (latDegFromMercatorYFraction(known.my - halfStepY) - expectedLat)
              .abs(),
        );

        final point = ring[i] as List;
        expect(point[0], closeTo(expectedLng, lngTolerance));
        expect(point[1], closeTo(expectedLat, latTolerance));
      }
    });

    test('concatenates two cells\' same-stratum features in member order', () {
      final geometryA = _groundOnly(
        PackedPolygons.fromFeatures([
          (classId: kClassGeometryIds['grass']!, rings: [_squareRing]),
        ], bbox: _squareBbox),
      );
      final geometryB = _groundOnly(
        PackedPolygons.fromFeatures([
          (classId: kClassGeometryIds['wood']!, rings: [_squareRing]),
        ], bbox: _squareBbox),
      );

      final result = assembleShardGeoJson([
        ('cell-a', geometryA),
        ('cell-b', geometryB),
      ]);

      final cellIds = _features(
        result,
      ).map((f) => (f['properties'] as Map)['cellId']).toList();
      expect(cellIds, ['cell-a', 'cell-b']);
    });
  });
}
