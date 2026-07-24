import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';

import 'package:geo_social/core/engines/patina_render/cell_geometry_builder.dart'
    show kClassGeometryIds;
import 'package:geo_social/core/engines/patina_render/patina_layer_style.dart';
import 'package:geo_social/core/engines/patina_render/patina_paint.dart'
    show kDefaultRiverStrokeWidthPx;
import 'package:geo_social/core/engines/patina_render/patina_transform.dart';
import 'package:geo_social/core/engines/patina_render/tile_features.dart';

const double _kMinZoom = 14.5;
const double _kMaxZoom = 22.0;

// A fixture palette, deliberately independent of kDefaultBaseColors: one
// class per publish group (plain ground, road-surface-in-ground, building,
// road line, waterway line).
const _palette = {
  'background': ui.Color(0xFFE4C2AF),
  'grass': ui.Color(0xFFB5D6A0),
  'bridge': ui.Color(0xFFD9B08C),
  'building': ui.Color(0xFFE3A292),
  'motorway': ui.Color(0xFFD69595),
  'river': ui.Color(0xFF9FC7D9),
};
const _referenceHueDeg = 205.0;
const _transform = PatinaTransform(
  hueByLightness: LightnessCurve([(l: 0.0, value: 180.0)]),
  chromaByLightness: LightnessCurve([(l: 0.0, value: 0.12)]),
  hueContrastGain: 1.0,
  groundOnset: 0,
  roadOnset: 90,
  buildingOnset: 170,
);
const _strengths = [
  (cellId: 'cellA', strength: 120),
  (cellId: 'cellB', strength: 200),
];

String _hexOf(ui.Color color) {
  int channel(double v) => (v * 255).round().clamp(0, 255);
  final r = channel(color.r).toRadixString(16).padLeft(2, '0');
  final g = channel(color.g).toRadixString(16).padLeft(2, '0');
  final b = channel(color.b).toRadixString(16).padLeft(2, '0');
  return '#$r$g$b';
}

/// Unpacks a `["match", ["get", key], arm1key, arm1val, ..., fallback]`
/// expression into its arms map plus its own fallback, asserting the
/// `match`/`get` head shape along the way.
({Map<Object, Object> arms, Object fallback}) _unpackMatch(
  List<Object> expr,
  String getKey,
) {
  expect(expr[0], 'match');
  expect(expr[1], ['get', getKey]);
  final body = expr.sublist(2);
  final fallback = body.last;
  final pairs = body.sublist(0, body.length - 1);
  expect(pairs.length % 2, 0);
  return (
    arms: {for (var i = 0; i < pairs.length; i += 2) pairs[i]: pairs[i + 1]},
    fallback: fallback,
  );
}

void main() {
  late Map<String, Map<String, ui.Color>> cellColors;

  setUp(() {
    cellColors = resolvePatinaCellColors(
      palette: _palette,
      referenceHueDeg: _referenceHueDeg,
      cellStrengths: _strengths,
      transform: _transform,
    );
  });

  group('resolvePatinaCellColors', () {
    test('every cell resolves to resolveCellPaint\'s own output', () {
      for (final cs in _strengths) {
        final expected = _transform.resolveCellPaint(
          cs.strength,
          originals: _palette,
          referenceHueDeg: _referenceHueDeg,
        );
        expect(cellColors[cs.cellId], expected);
      }
    });

    test('output is keyed exactly by the supplied cellIds', () {
      expect(cellColors.keys, unorderedEquals(['cellA', 'cellB']));
    });
  });

  group('groundFillColorExpression', () {
    test('outer match carries every supplied cellId exactly once', () {
      final expr = groundFillColorExpression(cellColors);
      final unpacked = _unpackMatch(expr, 'cellId');
      expect(unpacked.arms.keys, unorderedEquals(['cellA', 'cellB']));
      expect(unpacked.fallback, kPatinaTransparentColor);
    });

    test('inner match uses int class ids and resolveCellPaint colours', () {
      final expr = groundFillColorExpression(cellColors);
      final outer = _unpackMatch(expr, 'cellId');
      final inner = _unpackMatch(outer.arms['cellA']! as List<Object>, 'class');

      // background/grass (ground stratum) + bridge (road-surface-in-ground)
      // are the only palette classes in kPatinaGroundFillClasses.
      final expectedClasses = {'background', 'grass', 'bridge'};
      expect(inner.arms.length, expectedClasses.length);
      for (final cls in expectedClasses) {
        final id = kClassGeometryIds[cls]!;
        expect(inner.arms[id], isNotNull, reason: 'missing class $cls');
        expect(inner.arms[id], _hexOf(cellColors['cellA']![cls]!));
      }
      expect(inner.fallback, kPatinaTransparentColor);
    });

    test('class keys are ints from kClassGeometryIds, not class names', () {
      final expr = groundFillColorExpression(cellColors);
      final outer = _unpackMatch(expr, 'cellId');
      final inner = _unpackMatch(outer.arms['cellA']! as List<Object>, 'class');
      for (final key in inner.arms.keys) {
        expect(key, isA<int>());
      }
      expect(inner.arms.keys, contains(kClassGeometryIds['background']));
    });

    test('omitting a cell drops it from the expression', () {
      final partial = {'cellA': cellColors['cellA']!};
      final expr = groundFillColorExpression(partial);
      final outer = _unpackMatch(expr, 'cellId');
      expect(outer.arms.keys, ['cellA']);
    });

    test('a class absent from the palette never gets an arm', () {
      // river is ground-stratum but a waterway line, not a ground fill
      // class, so it must never appear here even though it's in the
      // palette.
      final expr = groundFillColorExpression(cellColors);
      final outer = _unpackMatch(expr, 'cellId');
      final inner = _unpackMatch(outer.arms['cellA']! as List<Object>, 'class');
      expect(inner.arms.keys, isNot(contains(kClassGeometryIds['river'])));
    });
  });

  group('buildingFillColorExpression', () {
    test('only the building class gets an inner arm', () {
      final expr = buildingFillColorExpression(cellColors);
      final outer = _unpackMatch(expr, 'cellId');
      expect(outer.arms.keys, unorderedEquals(['cellA', 'cellB']));
      final inner = _unpackMatch(outer.arms['cellB']! as List<Object>, 'class');
      expect(inner.arms.keys, [kClassGeometryIds['building']]);
      expect(
        inner.arms[kClassGeometryIds['building']],
        _hexOf(cellColors['cellB']!['building']!),
      );
      expect(inner.fallback, kPatinaTransparentColor);
    });
  });

  group('roadLinePaint', () {
    test('lineColor is restricted to road/rail classes', () {
      final paint = roadLinePaint(cellColors);
      final outer = _unpackMatch(paint.lineColor, 'cellId');
      final inner = _unpackMatch(outer.arms['cellA']! as List<Object>, 'class');
      // motorway is the only road/rail class in the fixture palette.
      expect(inner.arms.keys, [kClassGeometryIds['motorway']]);
      expect(
        inner.arms[kClassGeometryIds['motorway']],
        _hexOf(cellColors['cellA']!['motorway']!),
      );
    });

    test('lineWidth matches roadLineWidthExpression at the same tunables', () {
      const roadWidths = RoadWidthTable(
        stopsByClass: {
          'motorway': [RoadWidthStop(14, 4.0)],
        },
      );
      final paint = roadLinePaint(
        cellColors,
        roadWidths: roadWidths,
        overWidthFactor: 1.25,
      );
      expect(
        paint.lineWidth,
        roadLineWidthExpression(roadWidths: roadWidths, overWidthFactor: 1.25),
      );
    });

    test('always returns both a colour and a width', () {
      final paint = roadLinePaint(cellColors);
      expect(paint.lineColor, isNotEmpty);
      expect(paint.lineWidth, isNotNull);
    });
  });

  group('waterwayLinePaint', () {
    test('lineColor is restricted to the river class', () {
      final paint = waterwayLinePaint(cellColors);
      final outer = _unpackMatch(paint.lineColor, 'cellId');
      final inner = _unpackMatch(outer.arms['cellB']! as List<Object>, 'class');
      expect(inner.arms.keys, [kClassGeometryIds['river']]);
      expect(
        inner.arms[kClassGeometryIds['river']],
        _hexOf(cellColors['cellB']!['river']!),
      );
    });

    test('lineWidth defaults to the compositor\'s waterway stroke width '
        'times the over-width factor', () {
      final paint = waterwayLinePaint(cellColors);
      expect(
        paint.lineWidth,
        kDefaultRiverStrokeWidthPx * kDefaultPatinaRoadOverWidthFactor,
      );
    });

    test('strokeWidthPx and overWidthFactor are both parameter-settable '
        'and combine multiplicatively', () {
      final paint = waterwayLinePaint(
        cellColors,
        strokeWidthPx: 5.0,
        overWidthFactor: 2.0,
      );
      expect(paint.lineWidth, 10.0);
    });

    test('always returns both a colour and a width', () {
      final paint = waterwayLinePaint(cellColors);
      expect(paint.lineColor, isNotEmpty);
      expect(paint.lineWidth, isNotNull);
    });
  });

  group('roadLineWidthExpression', () {
    const roadWidths = RoadWidthTable(
      stopsByClass: {
        'motorway': [RoadWidthStop(14, 4.0)],
        'primary': [RoadWidthStop(14, 2.0)],
      },
    );

    test(
      'is an exponential-2 zoom interpolation between kMinZoom/kMaxZoom',
      () {
        final expr = roadLineWidthExpression(roadWidths: roadWidths);
        expect(expr[0], 'interpolate');
        expect(expr[1], ['exponential', 2]);
        expect(expr[2], ['zoom']);
        expect(expr[3], _kMinZoom);
        expect(expr[5], _kMaxZoom);
      },
    );

    test('the max-zoom stop is exactly the min-zoom stop doubled per zoom '
        'step (2^(kMaxZoom - kMinZoom))', () {
      final expr = roadLineWidthExpression(
        roadWidths: roadWidths,
        overWidthFactor: 1.0,
      );
      final minMatch = _unpackMatch(expr[4] as List<Object>, 'class');
      final maxMatch = _unpackMatch(expr[6] as List<Object>, 'class');
      final scale = math.pow(2, _kMaxZoom - _kMinZoom);

      final motorwayId = kClassGeometryIds['motorway']!;
      final minWidth = minMatch.arms[motorwayId]! as double;
      final maxWidth = maxMatch.arms[motorwayId]! as double;
      expect(minWidth, closeTo(4.0, 1e-9));
      expect(maxWidth, closeTo(minWidth * scale, 1e-6));
    });

    test('base width at kMinZoom is the RoadWidthTable value', () {
      final expr = roadLineWidthExpression(
        roadWidths: roadWidths,
        overWidthFactor: 1.0,
      );
      final minMatch = _unpackMatch(expr[4] as List<Object>, 'class');
      expect(minMatch.arms[kClassGeometryIds['motorway']], closeTo(4.0, 1e-9));
      expect(minMatch.arms[kClassGeometryIds['primary']], closeTo(2.0, 1e-9));
    });

    test('overWidthFactor scales every stop linearly', () {
      final atOne = roadLineWidthExpression(
        roadWidths: roadWidths,
        overWidthFactor: 1.0,
      );
      final atTwo = roadLineWidthExpression(
        roadWidths: roadWidths,
        overWidthFactor: 2.0,
      );
      final minOne = _unpackMatch(atOne[4] as List<Object>, 'class');
      final minTwo = _unpackMatch(atTwo[4] as List<Object>, 'class');
      final motorwayId = kClassGeometryIds['motorway']!;
      expect(
        minTwo.arms[motorwayId],
        closeTo((minOne.arms[motorwayId]! as double) * 2, 1e-9),
      );

      final maxOne = _unpackMatch(atOne[6] as List<Object>, 'class');
      final maxTwo = _unpackMatch(atTwo[6] as List<Object>, 'class');
      expect(
        maxTwo.arms[motorwayId],
        closeTo((maxOne.arms[motorwayId]! as double) * 2, 1e-6),
      );
    });

    test('class keys are ints from kClassGeometryIds', () {
      final expr = roadLineWidthExpression(roadWidths: roadWidths);
      final minMatch = _unpackMatch(expr[4] as List<Object>, 'class');
      for (final key in minMatch.arms.keys) {
        expect(key, isA<int>());
      }
    });
  });

  group('layer class sets', () {
    test('ground fill excludes river but includes road-surface classes', () {
      expect(kPatinaGroundFillClasses, isNot(contains('river')));
      expect(kPatinaGroundFillClasses, containsAll(['bridge', 'pier']));
      expect(kPatinaGroundFillClasses, contains('background'));
    });

    test('road line classes exclude the road-surface fill classes', () {
      expect(kPatinaRoadLineClasses, isNot(contains('bridge')));
      expect(kPatinaRoadLineClasses, isNot(contains('pier')));
      expect(kPatinaRoadLineClasses, contains('motorway'));
    });

    test('waterway line classes hold only river', () {
      expect(kPatinaWaterwayLineClasses, ['river']);
    });

    test('building fill classes hold only building', () {
      expect(kPatinaBuildingFillClasses, ['building']);
    });
  });
}
