import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:geo_social/core/engines/patina_render/patina_paint.dart';
import 'package:geo_social/core/engines/patina_render/patina_scene.dart';
import 'package:geo_social/core/engines/patina_render/tile_features.dart';

const _bitmapSizePx = 100.0;

/// A single square cell path (bitmap px [10,10]..[90,90]) — big enough that
/// sampled probe points sit well clear of clip/stroke edge anti-aliasing.
final _squareCellPathPx = Float64List.fromList([
  10,
  10,
  90,
  10,
  90,
  90,
  10,
  90,
]);

PatinaCellPaint _cell({
  required ui.Color groundColor,
  Map<String, ui.Color> classColors = const {},
  Map<String, double> roadWidthsBitmapPx = const {},
  ClassifiedTileFeatures features = const ClassifiedTileFeatures(),
}) => PatinaCellPaint(
  cellId: 'cell',
  cellPathPx: _squareCellPathPx,
  groundColor: groundColor,
  classColors: classColors,
  roadWidthsBitmapPx: roadWidthsBitmapPx,
  features: features,
);

Future<ByteData> _rasterize(ui.Picture picture) async {
  final image = await picture.toImage(
    _bitmapSizePx.toInt(),
    _bitmapSizePx.toInt(),
  );
  try {
    final data = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
    return data!;
  } finally {
    image.dispose();
  }
}

List<int> _pixelAt(ByteData raw, int x, int y) {
  final offset = (y * _bitmapSizePx.toInt() + x) * 4;
  return [
    raw.getUint8(offset),
    raw.getUint8(offset + 1),
    raw.getUint8(offset + 2),
    raw.getUint8(offset + 3),
  ];
}

int _channel(double v) => (v * 255.0).round().clamp(0, 255);

List<int> _rgba(ui.Color c) => [
  _channel(c.r),
  _channel(c.g),
  _channel(c.b),
  _channel(c.a),
];

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'a cell interior paints its ground colour; outside every cell stays transparent',
    () async {
      const ground = ui.Color(0xFF112233);
      final scene = PatinaScene(
        cells: [_cell(groundColor: ground)],
        features: const ClassifiedTileFeatures(),
      );

      final raw = await _rasterize(
        paintPatinaScene(scene, bitmapSizePx: _bitmapSizePx),
      );

      expect(_pixelAt(raw, 50, 50), _rgba(ground));
      expect(_pixelAt(raw, 5, 5), [0, 0, 0, 0]);
    },
  );

  test(
    'a road paints its own resolved class colour, at any patina — below-'
    'onset is exactly the original class colour under the v2 transform, '
    'and above-onset is whatever colour resolveCellPaint already blended in',
    () async {
      const roadColor = ui.Color(0xFF00AA00);
      final features = ClassifiedTileFeatures(
        roadLinesByClass: {
          'motorway': [
            Float64List.fromList([10, 50, 90, 50]),
          ],
        },
      );
      final scene = PatinaScene(
        cells: [
          _cell(
            groundColor: const ui.Color(0xFFEEEEEE),
            classColors: const {'motorway': roadColor},
            roadWidthsBitmapPx: const {'motorway': 12.0},
            features: features,
          ),
        ],
        features: features,
      );

      final raw = await _rasterize(
        paintPatinaScene(scene, bitmapSizePx: _bitmapSizePx),
      );

      expect(_pixelAt(raw, 50, 50), _rgba(roadColor));
    },
  );

  test('a road class missing from classColors (e.g. no original for it) is '
      'skipped rather than painted', () async {
    const ground = ui.Color(0xFFEEEEEE);
    final features = ClassifiedTileFeatures(
      roadLinesByClass: {
        'motorway': [
          Float64List.fromList([10, 50, 90, 50]),
        ],
      },
    );
    final scene = PatinaScene(
      cells: [
        _cell(
          groundColor: ground,
          roadWidthsBitmapPx: const {'motorway': 12.0},
          features: features,
        ),
      ],
      features: features,
    );

    final raw = await _rasterize(
      paintPatinaScene(scene, bitmapSizePx: _bitmapSizePx),
    );

    expect(_pixelAt(raw, 50, 50), _rgba(ground));
  });

  test('buildings paint last, over a road occupying the same point', () async {
    const road = ui.Color(0xFFAA00AA);
    const building = ui.Color(0xFF3344AA);
    final features = ClassifiedTileFeatures(
      roadLinesByClass: {
        'motorway': [
          Float64List.fromList([10, 50, 90, 50]),
        ],
      },
      buildingRings: [
        Float64List.fromList([20, 20, 80, 20, 80, 80, 20, 80]),
      ],
    );
    final scene = PatinaScene(
      cells: [
        _cell(
          groundColor: const ui.Color(0xFFEEEEEE),
          classColors: const {'motorway': road, 'building': building},
          roadWidthsBitmapPx: const {'motorway': 12.0},
          features: features,
        ),
      ],
      features: features,
    );

    final raw = await _rasterize(
      paintPatinaScene(scene, bitmapSizePx: _bitmapSizePx),
    );

    expect(_pixelAt(raw, 50, 50), _rgba(building));
  });

  group('ground-class polygons', () {
    test('a park (grass) polygon paints its own transformed colour, distinct '
        'from the transformed ground/background fill', () async {
      const ground = ui.Color(0xFFEEEEEE);
      const grassColor = ui.Color(0xFF2E8B57);
      final features = ClassifiedTileFeatures(
        groundPolygonsByClass: {
          'grass': [
            Float64List.fromList([30, 30, 70, 30, 70, 70, 30, 70]),
          ],
        },
      );
      final scene = PatinaScene(
        cells: [
          _cell(
            groundColor: ground,
            classColors: const {'grass': grassColor},
            features: features,
          ),
        ],
        features: features,
      );

      final raw = await _rasterize(
        paintPatinaScene(scene, bitmapSizePx: _bitmapSizePx),
      );

      expect(_pixelAt(raw, 50, 50), _rgba(grassColor));
      expect(_pixelAt(raw, 50, 50), isNot(_rgba(ground)));
      expect(_pixelAt(raw, 15, 15), _rgba(ground));
    });

    test(
      'a ground-class bucket with no resolved colour stays the plain ground fill',
      () async {
        const ground = ui.Color(0xFFEEEEEE);
        final features = ClassifiedTileFeatures(
          groundPolygonsByClass: {
            'wood': [
              Float64List.fromList([30, 30, 70, 30, 70, 70, 30, 70]),
            ],
          },
        );
        final scene = PatinaScene(
          cells: [_cell(groundColor: ground, features: features)],
          features: features,
        );

        final raw = await _rasterize(
          paintPatinaScene(scene, bitmapSizePx: _bitmapSizePx),
        );

        expect(_pixelAt(raw, 50, 50), _rgba(ground));
      },
    );

    test('ground-class polygons paint after ground but before water', () async {
      const ground = ui.Color(0xFFEEEEEE);
      const grassColor = ui.Color(0xFF2E8B57);
      const waterColor = ui.Color(0xFF0000AA);
      final features = ClassifiedTileFeatures(
        groundPolygonsByClass: {
          'grass': [
            Float64List.fromList([30, 30, 70, 30, 70, 70, 30, 70]),
          ],
        },
        waterPolygons: [
          Float64List.fromList([40, 40, 60, 40, 60, 60, 40, 60]),
        ],
      );
      final scene = PatinaScene(
        cells: [
          _cell(
            groundColor: ground,
            classColors: const {'grass': grassColor, 'water': waterColor},
            features: features,
          ),
        ],
        features: features,
      );

      final raw = await _rasterize(
        paintPatinaScene(scene, bitmapSizePx: _bitmapSizePx),
      );

      // Inside the water ring (which overlaps the grass ring): water wins.
      expect(_pixelAt(raw, 50, 50), _rgba(waterColor));
      // Inside the grass ring but outside water: grass wins over ground.
      expect(_pixelAt(raw, 35, 35), _rgba(grassColor));
    });
  });

  group('water vs waterway (river) class separation', () {
    test(
      'a water polygon and a waterway line resolve independent colours',
      () async {
        const ground = ui.Color(0xFFEEEEEE);
        const waterColor = ui.Color(0xFF0000AA);
        const riverColor = ui.Color(0xFF3366CC);
        final features = ClassifiedTileFeatures(
          waterPolygons: [
            Float64List.fromList([20, 20, 40, 20, 40, 40, 20, 40]),
          ],
          waterwayLines: [
            Float64List.fromList([60, 10, 60, 90]),
          ],
        );
        final scene = PatinaScene(
          cells: [
            _cell(
              groundColor: ground,
              classColors: const {'water': waterColor, 'river': riverColor},
              features: features,
            ),
          ],
          features: features,
        );

        final raw = await _rasterize(
          paintPatinaScene(scene, bitmapSizePx: _bitmapSizePx),
        );

        expect(_pixelAt(raw, 30, 30), _rgba(waterColor));
        expect(_pixelAt(raw, 60, 50), _rgba(riverColor));
      },
    );
  });
}
