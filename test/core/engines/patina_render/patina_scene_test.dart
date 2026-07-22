import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:geo_social/core/engines/patina_render/mercator_grid.dart';
import 'package:geo_social/core/engines/patina_render/oklch.dart';
import 'package:geo_social/core/engines/patina_render/patina_palette.dart';
import 'package:geo_social/core/engines/patina_render/patina_scene.dart';
import 'package:geo_social/core/engines/patina_render/tile_features.dart';
import 'package:geo_social/core/models/far_cell.dart';

// A 1°x1° box straddling the equator/prime-meridian, big enough that a
// cell's lat/lng ring projects to easily distinguishable bitmap px.
MercatorBox _box() => MercatorBox.forLatLngBox(
  minLat: -0.5,
  maxLat: 0.5,
  minLng: -0.5,
  maxLng: 0.5,
  bitmapSizePx: 1000,
);

FarCell _cell({
  required String id,
  required int patina,
  required double lat,
  required double lng,
  required Float64List boundary,
}) => FarCell(
  cellId: id,
  pulse: 0,
  patina: patina,
  friendIds: const [],
  lat: lat,
  lng: lng,
  boundary: boundary,
);

void main() {
  group('cell path projection', () {
    test('a boundary is projected into the box\'s bitmap px', () {
      // A small square ring centred on the box's own centre (0,0):
      // (lat, lng) pairs at ±0.1°.
      final cell = _cell(
        id: 'cell-1',
        patina: 50,
        lat: 0,
        lng: 0,
        boundary: Float64List.fromList([
          0.1, -0.1, // north-west
          0.1, 0.1, // north-east
          -0.1, 0.1, // south-east
          -0.1, -0.1, // south-west
        ]),
      );
      final scene = buildPatinaScene(
        cells: [cell],
        features: const ClassifiedTileFeatures(),
        box: _box(),
        palette: const PatinaPalette(),
        settledZoom: 16,
      );
      expect(scene.cells, hasLength(1));
      final path = scene.cells.first.cellPathPx;

      final box = _box();
      expect(path[0], closeTo(box.latLngPxX(-0.1), 1e-6));
      expect(path[1], closeTo(box.latLngPxY(0.1), 1e-6));
      expect(path[2], closeTo(box.latLngPxX(0.1), 1e-6));
      expect(path[3], closeTo(box.latLngPxY(0.1), 1e-6));
    });
  });

  group('drop logic', () {
    test('a cell entirely outside the box is dropped', () {
      final cell = _cell(
        id: 'far-away',
        patina: 10,
        lat: 40,
        lng: 40,
        boundary: Float64List.fromList([
          40.01,
          39.99,
          40.01,
          40.01,
          39.99,
          40.01,
          39.99,
          39.99,
        ]),
      );
      final scene = buildPatinaScene(
        cells: [cell],
        features: const ClassifiedTileFeatures(),
        box: _box(),
        palette: const PatinaPalette(),
        settledZoom: 16,
      );
      expect(scene.cells, isEmpty);
    });

    test('a cell straddling the box edge is retained', () {
      final cell = _cell(
        id: 'straddling',
        patina: 10,
        lat: 0,
        lng: 0.49,
        boundary: Float64List.fromList([
          0.1, 0.4,
          0.1, 0.6, // outside the box's maxLng=0.5
          -0.1, 0.6,
          -0.1, 0.4,
        ]),
      );
      final scene = buildPatinaScene(
        cells: [cell],
        features: const ClassifiedTileFeatures(),
        box: _box(),
        palette: const PatinaPalette(),
        settledZoom: 16,
      );
      expect(scene.cells, hasLength(1));
    });

    test('one dropped and one kept cell leaves only the kept one', () {
      final kept = _cell(
        id: 'kept',
        patina: 10,
        lat: 0,
        lng: 0,
        boundary: Float64List.fromList([
          0.1,
          -0.1,
          0.1,
          0.1,
          -0.1,
          0.1,
          -0.1,
          -0.1,
        ]),
      );
      final dropped = _cell(
        id: 'dropped',
        patina: 10,
        lat: 50,
        lng: 50,
        boundary: Float64List.fromList([
          50.01,
          49.99,
          50.01,
          50.01,
          49.99,
          50.01,
          49.99,
          49.99,
        ]),
      );
      final scene = buildPatinaScene(
        cells: [kept, dropped],
        features: const ClassifiedTileFeatures(),
        box: _box(),
        palette: const PatinaPalette(),
        settledZoom: 16,
      );
      expect(scene.cells.map((c) => c.cellId), ['kept']);
    });
  });

  group('per-cell paint resolution', () {
    const roadsRamp = PatinaRamp([
      PatinaRampStop(100, OklchColor(l: 0.7, c: 0.13, h: 150)),
      PatinaRampStop(255, OklchColor(l: 0.6, c: 0.19, h: 178)),
    ]);
    final palette = PatinaPalette(roadGate: 100, roads: roadsRamp);

    test('CellPaint matches the palette\'s own resolveCellPaint', () {
      final cell = _cell(
        id: 'paint-check',
        patina: 120,
        lat: 0,
        lng: 0,
        boundary: Float64List.fromList([
          0.1,
          -0.1,
          0.1,
          0.1,
          -0.1,
          0.1,
          -0.1,
          -0.1,
        ]),
      );
      final scene = buildPatinaScene(
        cells: [cell],
        features: const ClassifiedTileFeatures(),
        box: _box(),
        palette: palette,
        settledZoom: 16,
      );
      final resolved = scene.cells.first.paint;
      final expected = palette.resolveCellPaint(120);
      expect(resolved.ground, expected.ground);
      expect(resolved.water, expected.water);
      expect(
        (resolved.road as RampedPaint).color,
        (expected.road as RampedPaint).color,
      );
      expect(resolved.building, isA<OriginalPaint>());
    });
  });

  group('per-cell road widths', () {
    test('bakes a width entry for every road class present in features', () {
      const table = RoadWidthTable(
        stopsByClass: {
          'motorway': [RoadWidthStop(16, 8.0)],
        },
      );
      final cell = _cell(
        id: 'widths',
        patina: 10,
        lat: 0,
        lng: 0,
        boundary: Float64List.fromList([
          0.1,
          -0.1,
          0.1,
          0.1,
          -0.1,
          0.1,
          -0.1,
          -0.1,
        ]),
      );
      final features = ClassifiedTileFeatures(
        roadLinesByClass: {
          'motorway': [
            Float64List.fromList([0, 0, 10, 10]),
          ],
        },
      );
      final box = _box();
      final scene = buildPatinaScene(
        cells: [cell],
        features: features,
        box: box,
        palette: const PatinaPalette(),
        settledZoom: 16,
        roadWidths: table,
      );
      final widths = scene.cells.first.roadWidthsBitmapPx;
      expect(widths.keys, ['motorway']);
      final expected = table.bakedWidthBitmapPx(
        roadClass: 'motorway',
        zoom: 16,
        latDeg: cell.lat,
        quadWidthMetres: box.groundWidthMetres,
        bitmapSizePx: box.bitmapSizePx,
      );
      expect(widths['motorway'], closeTo(expected, 1e-9));
    });

    test('no road classes in features means no width entries', () {
      final cell = _cell(
        id: 'no-roads',
        patina: 10,
        lat: 0,
        lng: 0,
        boundary: Float64List.fromList([
          0.1,
          -0.1,
          0.1,
          0.1,
          -0.1,
          0.1,
          -0.1,
          -0.1,
        ]),
      );
      final scene = buildPatinaScene(
        cells: [cell],
        features: const ClassifiedTileFeatures(),
        box: _box(),
        palette: const PatinaPalette(),
        settledZoom: 16,
      );
      expect(scene.cells.first.roadWidthsBitmapPx, isEmpty);
    });
  });

  group('PatinaScene.features', () {
    test('the shared classified features are carried through unchanged', () {
      final features = ClassifiedTileFeatures(
        buildingRings: [
          Float64List.fromList([0, 0, 1, 0, 1, 1]),
        ],
      );
      final scene = buildPatinaScene(
        cells: const [],
        features: features,
        box: _box(),
        palette: const PatinaPalette(),
        settledZoom: 16,
      );
      expect(scene.features, same(features));
    });
  });
}
