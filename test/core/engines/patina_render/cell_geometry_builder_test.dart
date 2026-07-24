import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';

import 'package:geo_social/core/engines/patina_render/cell_bounds.dart';
import 'package:geo_social/core/engines/patina_render/cell_geometry_builder.dart';
import 'package:geo_social/core/engines/patina_render/packed_cell_geometry.dart';
import 'package:geo_social/core/engines/patina_render/patina_transform.dart'
    show kBaseColorClasses;
import 'package:geo_social/core/engines/patina_render/tile_features.dart';
import 'package:geo_social/core/models/far_cell.dart';

/// Tile (zoom 1, x 0, y 0): mercator-fraction bounds `[0, 0.5] x [0, 0.5]`.
const _tileAZoom = 1;
const _tileAX = 0;
const _tileAY = 0;

/// Tile (zoom 1, x 1, y 0): mercator-fraction bounds `[0.5, 1.0] x [0, 0.5]`
/// — adjacent to tile A along the shared x=0.5 edge.
const _tileBX = 1;
const _tileBY = 0;

/// The cell hex stand-in for every test below: a convex square spanning
/// `[0.3, 0.6] x [0.1, 0.4]` — inside tile A's bounds on three edges but
/// reaching past tile A's own x=0.5 edge, so a feature can straddle either
/// the cell edge or the tile edge independently.
const _cellBoundary = [
  (mx: 0.3, my: 0.1),
  (mx: 0.6, my: 0.1),
  (mx: 0.6, my: 0.4),
  (mx: 0.3, my: 0.4),
];

/// [_cellBoundary] as the flat coordinate list every `buildCellGeometry`
/// ground container's undercoat ring (feature 0) now starts with.
final List<double> _cellBoundaryFlat = [
  for (final p in _cellBoundary) ...[p.mx, p.my],
];

Float64List _ring(List<(double, double)> points) => Float64List.fromList([
  for (final p in points) ...[p.$1, p.$2],
]);

/// Half a grid step, widened by a tiny relative margin: quantising then
/// dequantising a coordinate that lands exactly on a rounding tie carries
/// its own double-precision rounding error on top of the exact half-step
/// bound (a few parts in 1e16 of [scale] — nowhere near the step itself).
double _halfStepTolerance(double scale) => scale / 2 * (1 + 1e-6);

/// Asserts [packed]'s decoded coords equal [expected] within half a grid
/// step on each axis — the bound quantisation guarantees, computed from
/// [packed]'s own stored scale rather than a fixed epsilon.
void _expectCoordsClose(PackedPolygons packed, List<double> expected) {
  final decoded = packed.decodeCoords();
  expect(decoded.length, expected.length);
  final toleranceX = _halfStepTolerance(packed.scaleX);
  final toleranceY = _halfStepTolerance(packed.scaleY);
  for (var i = 0; i < expected.length; i += 2) {
    expect(decoded[i], closeTo(expected[i], toleranceX));
    expect(decoded[i + 1], closeTo(expected[i + 1], toleranceY));
  }
}

Float64List _fullyInside = _ring([
  (0.35, 0.15),
  (0.45, 0.15),
  (0.45, 0.25),
  (0.35, 0.25),
]);

Float64List _outsideCell = _ring([
  (0.05, 0.05),
  (0.15, 0.05),
  (0.15, 0.15),
  (0.05, 0.15),
]);

Float64List _straddlesCellEdge = _ring([
  (0.25, 0.15),
  (0.35, 0.15),
  (0.35, 0.25),
  (0.25, 0.25),
]);

/// Outside tile A's own `x<=0.5` bound but inside the cell — proves tile
/// clipping (buffer-zone exclusion) runs and is distinct from cell
/// clipping: if only the cell clip ran, this would survive clipped.
Float64List _tileBufferZone = _ring([
  (0.52, 0.15),
  (0.58, 0.15),
  (0.58, 0.25),
  (0.52, 0.25),
]);

void main() {
  group('kClassGeometryIds', () {
    test('follows kClassStrata\'s own key order', () {
      for (var i = 0; i < kBaseColorClasses.length; i++) {
        expect(kClassGeometryIds[kBaseColorClasses[i]], i);
      }
    });
  });

  group('buildCellGeometry', () {
    test('a polygon fully inside the cell survives with its class id', () {
      final geometry = buildCellGeometry(
        cellBoundary: _cellBoundary,
        tileZoom: _tileAZoom,
        tiles: [
          (
            tileX: _tileAX,
            tileY: _tileAY,
            features: ClassifiedTileFeatures(
              groundPolygonsByClass: {
                'grass': [_fullyInside],
              },
            ),
          ),
        ],
      );

      expect(geometry.ground.classIds, [
        kClassGeometryIds['background'],
        kClassGeometryIds['grass'],
      ]);
      _expectCoordsClose(geometry.ground, [
        ..._cellBoundaryFlat,
        0.35,
        0.15,
        0.45,
        0.15,
        0.45,
        0.25,
        0.35,
        0.25,
      ]);
      expect(geometry.buildings.isEmpty, isTrue);
      expect(geometry.roads.isEmpty, isTrue);
      expect(geometry.waterways.isEmpty, isTrue);
    });

    test('a polygon fully outside the cell is dropped, leaving only the '
        'ground undercoat', () {
      final geometry = buildCellGeometry(
        cellBoundary: _cellBoundary,
        tileZoom: _tileAZoom,
        tiles: [
          (
            tileX: _tileAX,
            tileY: _tileAY,
            features: ClassifiedTileFeatures(
              groundPolygonsByClass: {
                'wood': [_outsideCell],
              },
            ),
          ),
        ],
      );

      expect(geometry.ground.classIds, [kClassGeometryIds['background']]);
      _expectCoordsClose(geometry.ground, _cellBoundaryFlat);
      expect(geometry.buildings.isEmpty, isTrue);
      expect(geometry.roads.isEmpty, isTrue);
      expect(geometry.waterways.isEmpty, isTrue);
    });

    test('a polygon straddling the cell edge is clipped to it', () {
      final geometry = buildCellGeometry(
        cellBoundary: _cellBoundary,
        tileZoom: _tileAZoom,
        tiles: [
          (
            tileX: _tileAX,
            tileY: _tileAY,
            features: ClassifiedTileFeatures(
              groundPolygonsByClass: {
                'cemetery': [_straddlesCellEdge],
              },
            ),
          ),
        ],
      );

      expect(geometry.ground.classIds, [
        kClassGeometryIds['background'],
        kClassGeometryIds['cemetery'],
      ]);
      // Clipped to the cell's x=0.3 edge: half of the original square.
      _expectCoordsClose(geometry.ground, [
        ..._cellBoundaryFlat,
        0.3,
        0.15,
        0.35,
        0.15,
        0.35,
        0.25,
        0.3,
        0.25,
      ]);
    });

    test('a feature in the tile buffer zone is excluded, leaving only the '
        'ground undercoat', () {
      final geometry = buildCellGeometry(
        cellBoundary: _cellBoundary,
        tileZoom: _tileAZoom,
        tiles: [
          (
            tileX: _tileAX,
            tileY: _tileAY,
            features: ClassifiedTileFeatures(waterPolygons: [_tileBufferZone]),
          ),
        ],
      );

      expect(geometry.ground.classIds, [kClassGeometryIds['background']]);
      _expectCoordsClose(geometry.ground, _cellBoundaryFlat);
      expect(geometry.buildings.isEmpty, isTrue);
      expect(geometry.roads.isEmpty, isTrue);
      expect(geometry.waterways.isEmpty, isTrue);
    });

    test('water and road-surface polygons land in ground, waterway lines in '
        'waterways, roads in roads, buildings in buildings', () {
      final geometry = buildCellGeometry(
        cellBoundary: _cellBoundary,
        tileZoom: _tileAZoom,
        tiles: [
          (
            tileX: _tileAX,
            tileY: _tileAY,
            features: ClassifiedTileFeatures(
              waterPolygons: [_fullyInside],
              roadSurfacePolygonsByClass: {
                'bridge': [_straddlesCellEdge],
              },
              buildingRings: [_fullyInside],
              roadLinesByClass: {
                'motorway': [
                  _ring([(0.32, 0.2), (0.45, 0.2)]),
                ],
              },
              waterwayLines: [
                _ring([(0.32, 0.3), (0.45, 0.3)]),
              ],
            ),
          ),
        ],
      );

      expect(geometry.ground.classIds.toSet(), {
        kClassGeometryIds['background'],
        kClassGeometryIds['water'],
        kClassGeometryIds['bridge'],
      });
      expect(geometry.ground.classIds.first, kClassGeometryIds['background']);
      expect(geometry.buildings.classIds, [kClassGeometryIds['building']]);
      expect(geometry.roads.classIds, [kClassGeometryIds['motorway']]);
      expect(geometry.waterways.classIds, [kClassGeometryIds['river']]);
    });

    test(
      'a two-tile cell concatenates both tiles\' contributions in order',
      () {
        final tileBPolygon = _ring([
          (0.55, 0.15),
          (0.59, 0.15),
          (0.59, 0.25),
          (0.55, 0.25),
        ]);

        final geometry = buildCellGeometry(
          cellBoundary: _cellBoundary,
          tileZoom: _tileAZoom,
          tiles: [
            (
              tileX: _tileAX,
              tileY: _tileAY,
              features: ClassifiedTileFeatures(
                groundPolygonsByClass: {
                  'grass': [_fullyInside],
                },
              ),
            ),
            (
              tileX: _tileBX,
              tileY: _tileBY,
              features: ClassifiedTileFeatures(
                groundPolygonsByClass: {
                  'wood': [tileBPolygon],
                },
              ),
            ),
          ],
        );

        expect(geometry.ground.classIds, [
          kClassGeometryIds['background'],
          kClassGeometryIds['grass'],
          kClassGeometryIds['wood'],
        ]);
        // Ring starts are vertex indices (see PackedPolygons.coordAt): the
        // undercoat's 4 vertices put the first tile's ring at 4, and its
        // own 4 vertices put the second tile's ring at 8.
        expect(geometry.ground.ringStarts, [0, 4, 8]);
        _expectCoordsClose(geometry.ground, [
          ..._cellBoundaryFlat,
          0.35, 0.15, 0.45, 0.15, 0.45, 0.25, 0.35, 0.25, //
          0.55, 0.15, 0.59, 0.15, 0.59, 0.25, 0.55, 0.25,
        ]);
      },
    );

    test('byteSizeBytes is the sum of every container\'s bytes', () {
      final geometry = buildCellGeometry(
        cellBoundary: _cellBoundary,
        tileZoom: _tileAZoom,
        tiles: [
          (
            tileX: _tileAX,
            tileY: _tileAY,
            features: ClassifiedTileFeatures(
              groundPolygonsByClass: {
                'grass': [_fullyInside],
              },
              buildingRings: [_fullyInside],
              roadLinesByClass: {
                'motorway': [
                  _ring([(0.32, 0.2), (0.45, 0.2)]),
                ],
              },
              waterwayLines: [
                _ring([(0.32, 0.3), (0.45, 0.3)]),
              ],
            ),
          ),
        ],
      );

      expect(
        geometry.byteSizeBytes,
        geometry.ground.byteSizeBytes +
            geometry.buildings.byteSizeBytes +
            geometry.roads.byteSizeBytes +
            geometry.waterways.byteSizeBytes,
      );
    });

    test('a cell with no tile geometry still emits the ground undercoat as '
        'feature 0, exactly the cell boundary ring, at the background class '
        'id', () {
      final geometry = buildCellGeometry(
        cellBoundary: _cellBoundary,
        tileZoom: _tileAZoom,
        tiles: const [],
      );

      expect(geometry.isEmpty, isFalse);
      expect(geometry.ground.classIds, [kClassGeometryIds['background']]);
      expect(geometry.ground.featureRingStarts, [0]);
      expect(geometry.ground.ringStarts, [0]);
      _expectCoordsClose(geometry.ground, _cellBoundaryFlat);
      expect(geometry.buildings.isEmpty, isTrue);
      expect(geometry.roads.isEmpty, isTrue);
      expect(geometry.waterways.isEmpty, isTrue);
      // ground: 32-byte header + 4 vertices * 4 bytes (16) + ringStarts
      // (4) + featureRingStarts (4) + classIds (4) = 60; the other three
      // containers stay at their bare 32-byte header each.
      expect(geometry.ground.byteSizeBytes, 60);
      expect(geometry.byteSizeBytes, 60 + 32 + 32 + 32);
    });

    test('every container quantises against the same bbox, derived once '
        'from the cell boundary', () {
      final geometry = buildCellGeometry(
        cellBoundary: _cellBoundary,
        tileZoom: _tileAZoom,
        tiles: [
          (
            tileX: _tileAX,
            tileY: _tileAY,
            features: ClassifiedTileFeatures(
              groundPolygonsByClass: {
                'grass': [_fullyInside],
              },
              buildingRings: [_fullyInside],
              roadLinesByClass: {
                'motorway': [
                  _ring([(0.32, 0.2), (0.45, 0.2)]),
                ],
              },
              waterwayLines: [
                _ring([(0.32, 0.3), (0.45, 0.3)]),
              ],
            ),
          ),
        ],
      );

      // _cellBoundary spans x in [0.3, 0.6], y in [0.1, 0.4].
      expect(geometry.ground.originX, 0.3);
      expect(geometry.ground.originY, 0.1);
      expect(geometry.ground.scaleX, closeTo(0.3 / 65535, 1e-12));
      expect(geometry.ground.scaleY, closeTo(0.3 / 65535, 1e-12));

      void expectSameGrid(
        ({double originX, double originY, double scaleX, double scaleY}) other,
      ) {
        expect(other.originX, geometry.ground.originX);
        expect(other.originY, geometry.ground.originY);
        expect(other.scaleX, geometry.ground.scaleX);
        expect(other.scaleY, geometry.ground.scaleY);
      }

      expectSameGrid((
        originX: geometry.buildings.originX,
        originY: geometry.buildings.originY,
        scaleX: geometry.buildings.scaleX,
        scaleY: geometry.buildings.scaleY,
      ));
      expectSameGrid((
        originX: geometry.roads.originX,
        originY: geometry.roads.originY,
        scaleX: geometry.roads.scaleX,
        scaleY: geometry.roads.scaleY,
      ));
      expectSameGrid((
        originX: geometry.waterways.originX,
        originY: geometry.waterways.originY,
        scaleX: geometry.waterways.scaleX,
        scaleY: geometry.waterways.scaleY,
      ));
    });
  });

  group('buildCellGeometryFromTiles', () {
    test('calls the injected source once per enumerated tile and assembles '
        'the results', () async {
      final cell = FarCell(
        cellId: 'test-cell',
        pulse: 0,
        patina: 0,
        friendIds: const [],
        lat: 51.5074,
        lng: -0.1278,
        boundary: Float64List.fromList([
          51.5095886035796,
          -0.1261431452409738,
          51.50860833818007,
          -0.12823467913923992,
          51.50686121771753,
          -0.1278009411353196,
          51.50609438318915,
          -0.1252758259782638,
          51.50707462801023,
          -0.12318438649663221,
          51.50882172793672,
          -0.12361796775579137,
        ]),
      );

      const tileZoom = 18; // fine enough that this cell spans several tiles.
      final mercatorBoundary = cellBoundaryToMercator(cell.boundary);
      final expectedTiles = tilesForCellBoundary(
        mercatorBoundary,
        tileZoom: tileZoom,
      );
      expect(expectedTiles.length, greaterThan(1));

      final calls = <({int x, int y})>[];
      Future<ClassifiedTileFeatures> fetchTile(int tileX, int tileY) async {
        calls.add((x: tileX, y: tileY));
        final ring = tileBoundsRingForTest(tileZoom, tileX, tileY);
        return ClassifiedTileFeatures(
          groundPolygonsByClass: {
            'grass': [_shrunkRing(ring)],
          },
        );
      }

      final geometry = await buildCellGeometryFromTiles(
        cell: cell,
        tileZoom: tileZoom,
        fetchTile: fetchTile,
      );

      expect(calls.toSet(), expectedTiles.toSet());
      expect(calls.length, expectedTiles.length);

      final direct = buildCellGeometry(
        cellBoundary: mercatorBoundary,
        tileZoom: tileZoom,
        tiles: [
          for (final call in calls)
            (
              tileX: call.x,
              tileY: call.y,
              features: ClassifiedTileFeatures(
                groundPolygonsByClass: {
                  'grass': [
                    _shrunkRing(
                      tileBoundsRingForTest(tileZoom, call.x, call.y),
                    ),
                  ],
                },
              ),
            ),
        ],
      );

      expect(geometry.ground.classIds, direct.ground.classIds);
      expect(geometry.ground.coords, direct.ground.coords);
      expect(geometry.byteSizeBytes, direct.byteSizeBytes);
    });
  });
}

/// A tile's own bounds ring, duplicated here (rather than importing the
/// production `tileBoundsRing`) only to build a per-tile probe feature —
/// the fixture doesn't need to be MVT-real, only positioned inside its own
/// claimed tile.
List<(double, double)> tileBoundsRingForTest(int zoom, int x, int y) {
  final n = (1 << zoom).toDouble();
  return [
    (x / n, y / n),
    ((x + 1) / n, y / n),
    ((x + 1) / n, (y + 1) / n),
    (x / n, (y + 1) / n),
  ];
}

/// Shrinks a tile-bounds-shaped ring toward its own centre so the probe
/// feature sits safely inside the tile's exact bounds rather than exactly
/// on them (an on-the-edge ring risks landing outside after clip-epsilon
/// rounding).
Float64List _shrunkRing(List<(double, double)> ring) {
  final cx = (ring[0].$1 + ring[2].$1) / 2;
  final cy = (ring[0].$2 + ring[2].$2) / 2;
  return _ring([
    for (final p in ring) (cx + (p.$1 - cx) * 0.5, cy + (p.$2 - cy) * 0.5),
  ]);
}
