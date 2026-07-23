import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:geo_social/core/engines/patina_render/mercator_grid.dart';
import 'package:geo_social/core/engines/patina_render/patina_scene.dart';
import 'package:geo_social/core/engines/patina_render/patina_transform.dart';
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

// Paint resolution itself is `patina_transform_test.dart`'s job — every
// `buildPatinaScene` call not specifically exercising paint resolution uses
// this minimal stand-in so the transform/originals/referenceHueDeg wiring
// doesn't have to be re-justified at every call site.
const _stubTransform = PatinaTransform();
const _stubOriginals = {'background': ui.Color(0xFFFFFFFF)};
const _stubReferenceHueDeg = 0.0;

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
        transform: _stubTransform,
        originals: _stubOriginals,
        referenceHueDeg: _stubReferenceHueDeg,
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
        transform: _stubTransform,
        originals: _stubOriginals,
        referenceHueDeg: _stubReferenceHueDeg,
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
        transform: _stubTransform,
        originals: _stubOriginals,
        referenceHueDeg: _stubReferenceHueDeg,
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
        transform: _stubTransform,
        originals: _stubOriginals,
        referenceHueDeg: _stubReferenceHueDeg,
        settledZoom: 16,
      );
      expect(scene.cells.map((c) => c.cellId), ['kept']);
    });
  });

  group('per-cell paint resolution', () {
    const hueCurve = LightnessCurve([(l: 0.0, value: 180.0)]);
    const chromaCurve = LightnessCurve([(l: 0.0, value: 0.15)]);
    const transform = PatinaTransform(
      hueByLightness: hueCurve,
      chromaByLightness: chromaCurve,
      hueContrastGain: 1.0,
      roadOnset: 100,
    );
    const originals = {
      'background': ui.Color(0xFFE4C2AF),
      'motorway': ui.Color(0xFFD69595),
    };
    const referenceHueDeg = 205.0;

    test('PatinaCellPaint matches the transform\'s own resolveCellPaint', () {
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
        transform: transform,
        originals: originals,
        referenceHueDeg: referenceHueDeg,
        settledZoom: 16,
      );
      final resolvedCell = scene.cells.first;
      final expected = transform.resolveCellPaint(
        120,
        originals: originals,
        referenceHueDeg: referenceHueDeg,
      );
      expect(resolvedCell.classColors, expected);
      expect(resolvedCell.groundColor, expected['background']);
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
        transform: _stubTransform,
        originals: _stubOriginals,
        referenceHueDeg: _stubReferenceHueDeg,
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
        transform: _stubTransform,
        originals: _stubOriginals,
        referenceHueDeg: _stubReferenceHueDeg,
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
        transform: _stubTransform,
        originals: _stubOriginals,
        referenceHueDeg: _stubReferenceHueDeg,
        settledZoom: 16,
      );
      expect(scene.features, same(features));
    });
  });

  group('per-cell feature bucketing', () {
    // Two cells on opposite sides of the box with a gap between them, so a
    // feature's own bbox can land in exactly one, both (straddling), or
    // neither, unambiguously.
    final box = _box();
    final cellA = _cell(
      id: 'cell-a',
      patina: 10,
      lat: 0,
      lng: -0.2,
      boundary: Float64List.fromList([
        0.05,
        -0.25,
        0.05,
        -0.15,
        -0.05,
        -0.15,
        -0.05,
        -0.25,
      ]),
    );
    final cellB = _cell(
      id: 'cell-b',
      patina: 10,
      lat: 0,
      lng: 0.2,
      boundary: Float64List.fromList([
        0.05,
        0.15,
        0.05,
        0.25,
        -0.05,
        0.25,
        -0.05,
        0.15,
      ]),
    );

    Float64List squareAt(double minLng, double maxLng) => Float64List.fromList([
      box.latLngPxX(minLng),
      box.latLngPxY(0.02),
      box.latLngPxX(maxLng),
      box.latLngPxY(0.02),
      box.latLngPxX(maxLng),
      box.latLngPxY(-0.02),
      box.latLngPxX(minLng),
      box.latLngPxY(-0.02),
    ]);

    test(
      'a feature inside only one cell lands in only that cell\'s bucket',
      () {
        final inA = squareAt(-0.22, -0.18); // fully inside cell A's lng span
        final scene = buildPatinaScene(
          cells: [cellA, cellB],
          features: ClassifiedTileFeatures(buildingRings: [inA]),
          box: box,
          transform: _stubTransform,
          originals: _stubOriginals,
          referenceHueDeg: _stubReferenceHueDeg,
          settledZoom: 16,
        );
        final a = scene.cells.firstWhere((c) => c.cellId == 'cell-a');
        final b = scene.cells.firstWhere((c) => c.cellId == 'cell-b');
        expect(a.features.buildingRings, hasLength(1));
        expect(a.features.buildingRings.single, same(inA));
        expect(b.features.buildingRings, isEmpty);
      },
    );

    test('a feature spanning both cells lands in both buckets', () {
      final spanning = squareAt(-0.2, 0.2); // bbox crosses both cells
      final scene = buildPatinaScene(
        cells: [cellA, cellB],
        features: ClassifiedTileFeatures(buildingRings: [spanning]),
        box: box,
        transform: _stubTransform,
        originals: _stubOriginals,
        referenceHueDeg: _stubReferenceHueDeg,
        settledZoom: 16,
      );
      final a = scene.cells.firstWhere((c) => c.cellId == 'cell-a');
      final b = scene.cells.firstWhere((c) => c.cellId == 'cell-b');
      expect(a.features.buildingRings.single, same(spanning));
      expect(b.features.buildingRings.single, same(spanning));
    });

    test('a feature overlapping neither cell lands in no bucket, but stays '
        'on the scene\'s whole features', () {
      final between = squareAt(-0.02, 0.02); // sits in the A-B gap
      final scene = buildPatinaScene(
        cells: [cellA, cellB],
        features: ClassifiedTileFeatures(buildingRings: [between]),
        box: box,
        transform: _stubTransform,
        originals: _stubOriginals,
        referenceHueDeg: _stubReferenceHueDeg,
        settledZoom: 16,
      );
      final a = scene.cells.firstWhere((c) => c.cellId == 'cell-a');
      final b = scene.cells.firstWhere((c) => c.cellId == 'cell-b');
      expect(a.features.buildingRings, isEmpty);
      expect(b.features.buildingRings, isEmpty);
      expect(scene.features.buildingRings.single, same(between));
    });

    test(
      'map-keyed buckets (e.g. road classes) bucket independently per class',
      () {
        final insideLine = squareAt(-0.22, -0.18);
        final outsideLine = squareAt(-0.02, 0.02);
        final scene = buildPatinaScene(
          cells: [cellA],
          features: ClassifiedTileFeatures(
            roadLinesByClass: {
              'inside': [insideLine],
              'outside': [outsideLine],
            },
          ),
          box: box,
          transform: _stubTransform,
          originals: _stubOriginals,
          referenceHueDeg: _stubReferenceHueDeg,
          settledZoom: 16,
        );
        final a = scene.cells.single;
        expect(a.features.roadLinesByClass['inside']!.single, same(insideLine));
        expect(a.features.roadLinesByClass.containsKey('outside'), isFalse);
      },
    );
  });
}
