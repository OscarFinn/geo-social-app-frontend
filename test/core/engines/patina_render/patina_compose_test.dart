import 'dart:isolate';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:geo_social/core/engines/patina_render/mercator_grid.dart';
import 'package:geo_social/core/engines/patina_render/patina_compose.dart';
import 'package:geo_social/core/engines/patina_render/patina_palette.dart';
import 'package:geo_social/core/engines/patina_render/tile_features.dart';
import 'package:geo_social/core/models/far_cell.dart';
import 'package:vector_tile/vector_tile.dart';

import '../../../support/mvt_fixtures.dart';

/// A box exactly covering the whole Mercator-fraction plane, so at
/// `tileZoom: 0` tile (0,0) fills it entirely and tile-local coordinates
/// need no hand-derived offset to reason about.
MercatorBox _wholeWorldBox({double bitmapSizePx = 1000}) => MercatorBox(
  mxMin: 0,
  mxMax: 1,
  myMin: 0,
  myMax: 1,
  bitmapSizePx: bitmapSizePx,
);

FarCell _cellNearOrigin({int patina = 120}) => FarCell(
  cellId: 'cell-1',
  pulse: 0,
  patina: patina,
  friendIds: const [],
  lat: 0,
  lng: 0,
  boundary: Float64List.fromList([
    0.1, -0.1, // north-west
    0.1, 0.1, // north-east
    -0.1, 0.1, // south-east
    -0.1, -0.1, // south-west
  ]),
);

Uint8List _buildingAndRoadTileBytes() => buildMvtBytes([
  const MvtLayerSpec(
    name: 'building',
    features: [
      MvtFeatureSpec(
        type: VectorTileGeomType.POLYGON,
        points: [
          [100, 100],
          [200, 100],
          [200, 200],
          [100, 200],
        ],
      ),
    ],
  ),
  const MvtLayerSpec(
    name: 'transportation',
    features: [
      MvtFeatureSpec(
        type: VectorTileGeomType.LINESTRING,
        points: [
          [0, 0],
          [500, 500],
        ],
        properties: {'class': 'motorway'},
      ),
    ],
  ),
]);

void main() {
  group('composePatinaScene direct invocation', () {
    test('decodes and classifies one tile into the scene', () {
      final bytes = _buildingAndRoadTileBytes();
      final box = _wholeWorldBox();

      final input = PatinaComposeInput(
        tiles: [PatinaComposeTile(bytes: bytes, tileX: 0, tileY: 0)],
        tileZoom: 0,
        cells: [_cellNearOrigin()],
        box: box,
        palette: const PatinaPalette(),
        settledZoom: 16,
      );

      final scene = composePatinaScene(input);

      // Independently classify the same bytes through the same frame the
      // compose entry must build internally — pins "compose wires tile
      // decode into the scene" without re-deriving the projection math
      // tile_features_test.dart already owns.
      final expectedFrame = TileFrame(
        tileX: 0,
        tileY: 0,
        tileZoom: 0,
        extent: kPatinaMvtExtent,
        box: box,
      );
      final expected = classifyTile(
        VectorTile.fromBytes(bytes: bytes),
        expectedFrame,
      );

      expect(scene.features.buildingRings, hasLength(1));
      expect(scene.features.buildingRings.first, expected.buildingRings.first);
      expect(scene.features.roadLinesByClass['motorway'], hasLength(1));
      expect(
        scene.features.roadLinesByClass['motorway']!.first,
        expected.roadLinesByClass['motorway']!.first,
      );

      expect(scene.cells, hasLength(1));
      final cell = scene.cells.single;
      expect(cell.cellId, 'cell-1');
      expect(
        cell.paint.ground,
        const PatinaPalette().resolveCellPaint(120).ground,
      );
    });

    test('merges classified features across multiple tiles', () {
      final tileA = buildMvtBytes([
        const MvtLayerSpec(
          name: 'building',
          features: [
            MvtFeatureSpec(
              type: VectorTileGeomType.POLYGON,
              points: [
                [0, 0],
                [10, 0],
                [10, 10],
              ],
            ),
          ],
        ),
      ]);
      final tileB = buildMvtBytes([
        const MvtLayerSpec(
          name: 'building',
          features: [
            MvtFeatureSpec(
              type: VectorTileGeomType.POLYGON,
              points: [
                [20, 20],
                [30, 20],
                [30, 30],
              ],
            ),
          ],
        ),
      ]);

      final input = PatinaComposeInput(
        tiles: [
          PatinaComposeTile(bytes: tileA, tileX: 0, tileY: 0),
          PatinaComposeTile(bytes: tileB, tileX: 1, tileY: 0),
        ],
        tileZoom: 1,
        cells: const [],
        box: _wholeWorldBox(),
        palette: const PatinaPalette(),
        settledZoom: 16,
      );

      final scene = composePatinaScene(input);

      expect(scene.features.buildingRings, hasLength(2));
    });

    test('no far cells overlapping the box yields an empty cell list', () {
      final input = PatinaComposeInput(
        tiles: const [],
        tileZoom: 0,
        cells: const [],
        box: _wholeWorldBox(),
        palette: const PatinaPalette(),
        settledZoom: 16,
      );

      final scene = composePatinaScene(input);

      expect(scene.cells, isEmpty);
      expect(scene.features.buildingRings, isEmpty);
    });
  });

  group('composePatinaScene under Isolate.run', () {
    test('the whole input/output round-trips the isolate boundary', () async {
      final bytes = _buildingAndRoadTileBytes();
      final input = PatinaComposeInput(
        tiles: [PatinaComposeTile(bytes: bytes, tileX: 0, tileY: 0)],
        tileZoom: 0,
        cells: [_cellNearOrigin()],
        box: _wholeWorldBox(),
        palette: const PatinaPalette(),
        settledZoom: 16,
      );

      final scene = await Isolate.run(() => composePatinaScene(input));

      expect(scene.cells, hasLength(1));
      expect(scene.features.buildingRings, hasLength(1));
      expect(scene.features.roadLinesByClass['motorway'], hasLength(1));
    });
  });
}
