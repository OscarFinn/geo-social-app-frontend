import 'dart:isolate';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:geo_social/core/engines/patina_render/mercator_grid.dart';
import 'package:geo_social/core/engines/patina_render/patina_compose.dart';
import 'package:geo_social/core/engines/patina_render/patina_transform.dart';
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

// Paint resolution is `patina_transform_test.dart`'s job — every input here
// not specifically exercising paint wiring uses this minimal stand-in.
const _stubTransform = PatinaTransform();
const _stubOriginals = {'background': ui.Color(0xFFFFFFFF)};
const _stubReferenceHueDeg = 0.0;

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
    test('decodes and projects a raw tile into the scene', () {
      final bytes = _buildingAndRoadTileBytes();
      final box = _wholeWorldBox();

      final input = PatinaComposeInput(
        tiles: [PatinaComposeTile.raw(tileX: 0, tileY: 0, bytes: bytes)],
        tileZoom: 0,
        cells: [_cellNearOrigin()],
        box: box,
        transform: _stubTransform,
        originals: _stubOriginals,
        referenceHueDeg: _stubReferenceHueDeg,
        settledZoom: 16,
      );

      final output = composePatinaScene(input);
      final scene = output.scene;

      // Independently decode (mercator fraction) then project (bitmap px)
      // the same bytes through the same two-step path compose must run
      // internally — pins "compose wires tile decode+project into the
      // scene" without re-deriving the projection math
      // tile_features_test.dart already owns.
      final expectedMercator = decodeTileFeatures(
        VectorTile.fromBytes(bytes: bytes),
        TileFrame(tileX: 0, tileY: 0, tileZoom: 0, extent: kPatinaMvtExtent),
      );
      final expectedProjected = projectTileFeatures(expectedMercator, box);

      expect(scene.features.buildingRings, hasLength(1));
      expect(
        scene.features.buildingRings.first,
        expectedProjected.buildingRings.first,
      );
      expect(scene.features.roadLinesByClass['motorway'], hasLength(1));
      expect(
        scene.features.roadLinesByClass['motorway']!.first,
        expectedProjected.roadLinesByClass['motorway']!.first,
      );

      expect(scene.cells, hasLength(1));
      final cell = scene.cells.single;
      expect(cell.cellId, 'cell-1');
      expect(
        cell.groundColor,
        _stubTransform.resolveCellPaint(
          120,
          originals: _stubOriginals,
          referenceHueDeg: _stubReferenceHueDeg,
        )['background'],
      );

      // The one raw tile must show up as freshly decoded this pass.
      expect(output.decodedTiles.keys, [(tileX: 0, tileY: 0)]);
      expect(
        output.decodedTiles[(tileX: 0, tileY: 0)]!.buildingRings,
        hasLength(1),
      );
    });

    test('merges classified features across multiple raw tiles', () {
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
          PatinaComposeTile.raw(tileX: 0, tileY: 0, bytes: tileA),
          PatinaComposeTile.raw(tileX: 1, tileY: 0, bytes: tileB),
        ],
        tileZoom: 1,
        cells: const [],
        box: _wholeWorldBox(),
        transform: _stubTransform,
        originals: _stubOriginals,
        referenceHueDeg: _stubReferenceHueDeg,
        settledZoom: 16,
      );

      final output = composePatinaScene(input);

      expect(output.scene.features.buildingRings, hasLength(2));
      expect(output.decodedTiles.keys, hasLength(2));
    });

    test('no far cells overlapping the box yields an empty cell list', () {
      final input = PatinaComposeInput(
        tiles: const [],
        tileZoom: 0,
        cells: const [],
        box: _wholeWorldBox(),
        transform: _stubTransform,
        originals: _stubOriginals,
        referenceHueDeg: _stubReferenceHueDeg,
        settledZoom: 16,
      );

      final output = composePatinaScene(input);

      expect(output.scene.cells, isEmpty);
      expect(output.scene.features.buildingRings, isEmpty);
      expect(output.decodedTiles, isEmpty);
    });
  });

  group('decode cache', () {
    test('a pre-decoded tile is projected without being re-decoded', () {
      final box = _wholeWorldBox();
      final cachedFeatures = ClassifiedTileFeatures(
        buildingRings: [
          Float64List.fromList([0.1, 0.1, 0.2, 0.2]),
        ],
      );

      final input = PatinaComposeInput(
        tiles: [
          PatinaComposeTile.decoded(
            tileX: 5,
            tileY: 7,
            decoded: cachedFeatures,
          ),
        ],
        tileZoom: 3,
        cells: const [],
        box: box,
        transform: _stubTransform,
        originals: _stubOriginals,
        referenceHueDeg: _stubReferenceHueDeg,
        settledZoom: 16,
      );

      final output = composePatinaScene(input);

      expect(output.decodedTiles, isEmpty);
      expect(output.scene.features.buildingRings, hasLength(1));
      expect(
        output.scene.features.buildingRings.single,
        Float64List.fromList([
          box.pxX(0.1),
          box.pxY(0.1),
          box.pxX(0.2),
          box.pxY(0.2),
        ]),
      );
    });

    test('a mix of cached and raw tiles decodes only the raw one', () {
      final box = _wholeWorldBox();
      final cachedFeatures = ClassifiedTileFeatures(
        buildingRings: [
          Float64List.fromList([0.0, 0.0, 0.05, 0.05]),
        ],
      );
      final rawBytes = buildMvtBytes([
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

      final input = PatinaComposeInput(
        tiles: [
          PatinaComposeTile.decoded(
            tileX: 0,
            tileY: 0,
            decoded: cachedFeatures,
          ),
          PatinaComposeTile.raw(tileX: 1, tileY: 0, bytes: rawBytes),
        ],
        tileZoom: 1,
        cells: const [],
        box: box,
        transform: _stubTransform,
        originals: _stubOriginals,
        referenceHueDeg: _stubReferenceHueDeg,
        settledZoom: 16,
      );

      final output = composePatinaScene(input);

      expect(output.decodedTiles.keys, [(tileX: 1, tileY: 0)]);
      expect(output.scene.features.buildingRings, hasLength(2));
    });
  });

  group('composePatinaScene under Isolate.run', () {
    test('the whole input/output round-trips the isolate boundary', () async {
      final bytes = _buildingAndRoadTileBytes();
      final input = PatinaComposeInput(
        tiles: [PatinaComposeTile.raw(tileX: 0, tileY: 0, bytes: bytes)],
        tileZoom: 0,
        cells: [_cellNearOrigin()],
        box: _wholeWorldBox(),
        transform: _stubTransform,
        originals: _stubOriginals,
        referenceHueDeg: _stubReferenceHueDeg,
        settledZoom: 16,
      );

      final output = await Isolate.run(() => composePatinaScene(input));

      expect(output.scene.cells, hasLength(1));
      expect(output.scene.features.buildingRings, hasLength(1));
      expect(output.scene.features.roadLinesByClass['motorway'], hasLength(1));
      expect(output.decodedTiles.keys, [(tileX: 0, tileY: 0)]);
    });
  });
}
