import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';

import 'package:geo_social/core/engines/patina_render/cell_geometry_builder.dart'
    show kClassGeometryIds;
import 'package:geo_social/core/engines/patina_render/patina_layer_style.dart';
import 'package:geo_social/core/engines/patina_render/patina_paint.dart'
    show kDefaultRiverStrokeWidthPx;
import 'package:geo_social/core/engines/patina_render/patina_style_width_rewrite.dart';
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

/// The shard's own ordered member list [_strengths] resolves colour for —
/// a match arm's label is its cellId's position here (`cellA` -> `'0'`,
/// `cellB` -> `'1'`), never a position in [_strengths] or `cellColors`
/// themselves (both may omit a member the shard still carries).
const _memberOrder = ['cellA', 'cellB'];

const _threeMemberOrder = ['cellA', 'cellB', 'cellC'];
const _threeMemberStrengths = [
  (cellId: 'cellA', strength: 120),
  (cellId: 'cellB', strength: 200),
  (cellId: 'cellC', strength: 40),
];

String _hexOf(ui.Color color) {
  int channel(double v) => (v * 255).round().clamp(0, 255);
  final r = channel(color.r).toRadixString(16).padLeft(2, '0');
  final g = channel(color.g).toRadixString(16).padLeft(2, '0');
  final b = channel(color.b).toRadixString(16).padLeft(2, '0');
  return '#$r$g$b';
}

/// Unpacks a `["match", head, arm1key, arm1val, ..., fallback]` expression
/// into its arms map plus its own fallback, asserting the `match` head
/// shape along the way. `head` is `["id"]` for the outer per-member match
/// (`patina_layer_style.dart` matches a member's own feature id, never a
/// `get` read) or `["get", "class"]` for an inner one.
({Map<Object, Object> arms, Object fallback}) _unpackMatch(
  List<Object> expr,
  Object head,
) {
  expect(expr[0], 'match');
  expect(expr[1], head);
  final body = expr.sublist(2);
  final fallback = body.last;
  final pairs = body.sublist(0, body.length - 1);
  expect(pairs.length % 2, 0);
  return (
    arms: {for (var i = 0; i < pairs.length; i += 2) pairs[i]: pairs[i + 1]},
    fallback: fallback,
  );
}

/// The class->value map of the `["match", ["get","class"], ...]` output at
/// exactly [zoom] inside a baked `["interpolate", ["linear"], ["zoom"],
/// ...]` road-width expression — decodes int class ids back to names via
/// [kClassGeometryIds] for readable assertions. [zoom] must equal one of
/// the expression's own baked stops exactly.
Map<String, double> _classArmsAt(List<Object> bakedInterpolate, double zoom) {
  for (var i = 3; i < bakedInterpolate.length; i += 2) {
    if (bakedInterpolate[i] == zoom) {
      final unpacked = _unpackMatch(bakedInterpolate[i + 1] as List<Object>, [
        'get',
        'class',
      ]);
      return {
        for (final entry in unpacked.arms.entries)
          kClassGeometryIds.entries.firstWhere((e) => e.value == entry.key).key:
              (entry.value as num).toDouble(),
      };
    }
  }
  throw StateError('no baked stop at zoom $zoom');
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
    test('outer match carries every present member\'s own index exactly '
        'once', () {
      final expr = groundFillColorExpression(cellColors, _memberOrder);
      final unpacked = _unpackMatch(expr, ['id']);
      expect(unpacked.arms.keys, unorderedEquals(['0', '1']));
      expect(unpacked.fallback, kPatinaTransparentColor);
    });

    test('inner match uses int class ids and resolveCellPaint colours', () {
      final expr = groundFillColorExpression(cellColors, _memberOrder);
      final outer = _unpackMatch(expr, ['id']);
      // cellA is _memberOrder[0].
      final inner = _unpackMatch(outer.arms['0']! as List<Object>, [
        'get',
        'class',
      ]);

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
      final expr = groundFillColorExpression(cellColors, _memberOrder);
      final outer = _unpackMatch(expr, ['id']);
      final inner = _unpackMatch(outer.arms['0']! as List<Object>, [
        'get',
        'class',
      ]);
      for (final key in inner.arms.keys) {
        expect(key, isA<int>());
      }
      expect(inner.arms.keys, contains(kClassGeometryIds['background']));
    });

    test('omitting a member from cellColors drops just its own index, '
        'never another member\'s', () {
      final partial = {'cellA': cellColors['cellA']!};
      final expr = groundFillColorExpression(partial, _memberOrder);
      final outer = _unpackMatch(expr, ['id']);
      expect(outer.arms.keys, ['0']);
    });

    test('a class absent from the palette never gets an arm', () {
      // river is ground-stratum but a waterway line, not a ground fill
      // class, so it must never appear here even though it's in the
      // palette.
      final expr = groundFillColorExpression(cellColors, _memberOrder);
      final outer = _unpackMatch(expr, ['id']);
      final inner = _unpackMatch(outer.arms['0']! as List<Object>, [
        'get',
        'class',
      ]);
      expect(inner.arms.keys, isNot(contains(kClassGeometryIds['river'])));
    });

    test('un-crusting a MIDDLE member leaves every surviving member\'s own '
        'arm label and colour untouched, and the removed member simply has '
        'no arm — a label comes from a member\'s own index in the shard\'s '
        'ordered member list, never a position in any filtered/derived '
        'collection', () {
      final fullColors = resolvePatinaCellColors(
        palette: _palette,
        referenceHueDeg: _referenceHueDeg,
        cellStrengths: _threeMemberStrengths,
        transform: _transform,
      );
      final before = groundFillColorExpression(fullColors, _threeMemberOrder);
      final beforeOuter = _unpackMatch(before, ['id']);
      expect(beforeOuter.arms.keys, unorderedEquals(['0', '1', '2']));

      // cellB — the shard's middle member — drops out of the crusted set,
      // the same shape a recolour sees when a member un-crusts; the
      // shard's own member order (its geometry identity) never changes.
      final afterStrengths = [
        for (final s in _threeMemberStrengths)
          if (s.cellId != 'cellB') s,
      ];
      final afterColors = resolvePatinaCellColors(
        palette: _palette,
        referenceHueDeg: _referenceHueDeg,
        cellStrengths: afterStrengths,
        transform: _transform,
      );
      final after = groundFillColorExpression(afterColors, _threeMemberOrder);
      final afterOuter = _unpackMatch(after, ['id']);

      expect(afterOuter.arms.keys, unorderedEquals(['0', '2']));
      expect(afterOuter.arms['0'], beforeOuter.arms['0']);
      expect(afterOuter.arms['2'], beforeOuter.arms['2']);
    });
  });

  group('buildingFillColorExpression', () {
    test('only the building class gets an inner arm', () {
      final expr = buildingFillColorExpression(cellColors, _memberOrder);
      final outer = _unpackMatch(expr, ['id']);
      expect(outer.arms.keys, unorderedEquals(['0', '1']));
      // cellB is _memberOrder[1].
      final inner = _unpackMatch(outer.arms['1']! as List<Object>, [
        'get',
        'class',
      ]);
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
      final paint = roadLinePaint(cellColors, _memberOrder);
      final outer = _unpackMatch(paint.lineColor, ['id']);
      final inner = _unpackMatch(outer.arms['0']! as List<Object>, [
        'get',
        'class',
      ]);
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
        _memberOrder,
        roadWidths: roadWidths,
        overWidthFactor: 1.25,
      );
      expect(
        paint.lineWidth,
        roadLineWidthExpression(roadWidths: roadWidths, overWidthFactor: 1.25),
      );
    });

    test('always returns both a colour and a width', () {
      final paint = roadLinePaint(cellColors, _memberOrder);
      expect(paint.lineColor, isNotEmpty);
      expect(paint.lineWidth, isNotNull);
    });
  });

  group('waterwayLinePaint', () {
    test('lineColor is restricted to the river class', () {
      final paint = waterwayLinePaint(cellColors, _memberOrder);
      final outer = _unpackMatch(paint.lineColor, ['id']);
      // cellB is _memberOrder[1].
      final inner = _unpackMatch(outer.arms['1']! as List<Object>, [
        'get',
        'class',
      ]);
      expect(inner.arms.keys, [kClassGeometryIds['river']]);
      expect(
        inner.arms[kClassGeometryIds['river']],
        _hexOf(cellColors['cellB']!['river']!),
      );
    });

    test('lineWidth defaults to the compositor\'s waterway stroke width '
        'times the over-width factor', () {
      final paint = waterwayLinePaint(cellColors, _memberOrder);
      expect(
        paint.lineWidth,
        kDefaultRiverStrokeWidthPx * kDefaultPatinaRoadOverWidthFactor,
      );
    });

    test('strokeWidthPx and overWidthFactor are both parameter-settable '
        'and combine multiplicatively', () {
      final paint = waterwayLinePaint(
        cellColors,
        _memberOrder,
        strokeWidthPx: 5.0,
        overWidthFactor: 2.0,
      );
      expect(paint.lineWidth, 10.0);
    });

    test('always returns both a colour and a width', () {
      final paint = waterwayLinePaint(cellColors, _memberOrder);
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
      final minMatch = _unpackMatch(expr[4] as List<Object>, ['get', 'class']);
      final maxMatch = _unpackMatch(expr[6] as List<Object>, ['get', 'class']);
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
      final minMatch = _unpackMatch(expr[4] as List<Object>, ['get', 'class']);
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
      final minOne = _unpackMatch(atOne[4] as List<Object>, ['get', 'class']);
      final minTwo = _unpackMatch(atTwo[4] as List<Object>, ['get', 'class']);
      final motorwayId = kClassGeometryIds['motorway']!;
      expect(
        minTwo.arms[motorwayId],
        closeTo((minOne.arms[motorwayId]! as double) * 2, 1e-9),
      );

      final maxOne = _unpackMatch(atOne[6] as List<Object>, ['get', 'class']);
      final maxTwo = _unpackMatch(atTwo[6] as List<Object>, ['get', 'class']);
      expect(
        maxTwo.arms[motorwayId],
        closeTo((maxOne.arms[motorwayId]! as double) * 2, 1e-6),
      );
    });

    test('class keys are ints from kClassGeometryIds', () {
      final expr = roadLineWidthExpression(roadWidths: roadWidths);
      final minMatch = _unpackMatch(expr[4] as List<Object>, ['get', 'class']);
      for (final key in minMatch.arms.keys) {
        expect(key, isA<int>());
      }
    });

    test('with no styleLineWidths at all, the expression is exactly the '
        'ground-true interpolate — no outer match wrapper', () {
      final expr = roadLineWidthExpression();
      expect(expr[0], 'interpolate');
    });
  });

  group('roadLineWidthExpression styleLineWidths baking', () {
    const roadNetworkFixture = [
      'interpolate',
      ['linear', 1],
      ['zoom'],
      10,
      [
        'match',
        ['get', 'class'],
        'motorway',
        5,
        2,
      ],
    ];
    const pathFixture = [
      'interpolate',
      ['linear'],
      ['zoom'],
      14,
      1,
      18,
      3,
    ];
    const pathMinorFixture = {
      'stops': [
        [14, 2],
        [17, 4],
      ],
    };
    const railwayFixture = {
      'stops': [
        [13, 0.85],
        [17, 2],
      ],
    };
    final styleLineWidths = <String, Object>{
      'Road network': roadNetworkFixture,
      'Path': pathFixture,
      'Path minor': pathMinorFixture,
      'Railway': railwayFixture,
    };

    test('bakes one legal top-level interpolate — never an outer match of '
        'nested zoom curves', () {
      final expr = roadLineWidthExpression(styleLineWidths: styleLineWidths);
      expect(() => assertCameraExpressionLegal(expr), returnsNormally);
      expect(expr[0], 'interpolate');
      expect(expr[1], ['linear']);
      expect(expr[2], ['zoom']);
    });

    test('the baked stop zooms are the union of every contributing '
        'layer\'s own stops, densified to every integer zoom since the '
        'ground-true fallback is exponential', () {
      final expr = roadLineWidthExpression(styleLineWidths: styleLineWidths);
      final stopZooms = [for (var i = 3; i < expr.length; i += 2) expr[i]];
      expect(stopZooms, [
        10.0,
        13.0,
        14.0,
        14.5,
        15.0,
        16.0,
        17.0,
        18.0,
        19.0,
        20.0,
        21.0,
        22.0,
      ]);
    });

    test('motorway is the Road-network fixture\'s single-stop match value '
        'at any zoom (a one-stop interpolate is constant), scaled by '
        'overWidthFactor — every other Road-network class gets that same '
        'stop\'s fallback arm', () {
      final expr = roadLineWidthExpression(
        styleLineWidths: styleLineWidths,
        overWidthFactor: 2.0,
      );
      final armsAt10 = _classArmsAt(expr, 10.0);
      expect(armsAt10['motorway'], 10.0); // 5 * 2.0
      expect(armsAt10['trunk'], 4.0); // 2 (the match's own fallback) * 2.0
      final armsAt22 = _classArmsAt(expr, 22.0);
      expect(armsAt22['motorway'], 10.0);
    });

    test('path at z14.5 linearly interpolates the Path fixture between '
        'its z14/z18 stops, scaled by overWidthFactor', () {
      final expr = roadLineWidthExpression(
        styleLineWidths: styleLineWidths,
        overWidthFactor: 2.0,
      );
      final arms = _classArmsAt(expr, 14.5);
      // t = (14.5-14)/(18-14) = 0.125; 1 + (3-1)*0.125 = 1.25; *2.0 = 2.5
      expect(arms['path'], closeTo(2.5, 1e-9));
    });

    test('path_pedestrian at z17 is the Path-minor legacy fixture\'s own '
        'stop value exactly, scaled by overWidthFactor', () {
      final expr = roadLineWidthExpression(
        styleLineWidths: styleLineWidths,
        overWidthFactor: 2.0,
      );
      final arms = _classArmsAt(expr, 17.0);
      expect(
        arms['path_pedestrian'],
        8.0,
      ); // Path minor's own z17 stop (4) * 2.0
    });

    test('rail at z15 linearly interpolates the Railway legacy fixture '
        'between its z13/z17 stops, scaled by overWidthFactor', () {
      final expr = roadLineWidthExpression(
        styleLineWidths: styleLineWidths,
        overWidthFactor: 2.0,
      );
      final arms = _classArmsAt(expr, 15.0);
      // t = (15-13)/(17-13) = 0.5; 0.85 + (2-0.85)*0.5 = 1.425; *2.0 = 2.85
      expect(arms['rail'], closeTo(2.85, 1e-9));
    });

    test('a class whose layer has no style data falls back to the '
        'ground-true value at every baked stop, never a nested curve', () {
      final partial = <String, Object>{'Road network': roadNetworkFixture};
      final expr = roadLineWidthExpression(styleLineWidths: partial);
      expect(() => assertCameraExpressionLegal(expr), returnsNormally);
      final armsAtMin = _classArmsAt(expr, _kMinZoom);
      // at kMinZoom the ground-true curve is exactly its own base width.
      expect(
        armsAtMin['rail'],
        closeTo(
          const RoadWidthTable().roadWidthLogicalPx('rail', _kMinZoom) *
              kDefaultPatinaRoadOverWidthFactor,
          1e-9,
        ),
      );
    });

    test('an untranslatable field omits that layer\'s classes (they fall '
        'to ground truth) and reports the layer id and the field', () {
      const brunnelFixture = [
        'match',
        ['get', 'brunnel'],
        'tunnel',
        1.0,
        2.0,
      ];
      String? reportedLayerId;
      Set<String>? reportedFields;
      var reportCount = 0;
      final expr = roadLineWidthExpression(
        styleLineWidths: {
          'Road network': roadNetworkFixture,
          'Railway': brunnelFixture,
        },
        onUntranslatableWidth: (layerId, fields) {
          reportCount++;
          reportedLayerId = layerId;
          reportedFields = fields;
        },
      );
      expect(() => assertCameraExpressionLegal(expr), returnsNormally);
      final armsAtMin = _classArmsAt(expr, _kMinZoom);
      expect(
        armsAtMin['rail'],
        closeTo(
          const RoadWidthTable().roadWidthLogicalPx('rail', _kMinZoom) *
              kDefaultPatinaRoadOverWidthFactor,
          1e-9,
        ),
      );
      expect(armsAtMin['motorway'], isNot(0)); // the successful layer resolved
      expect(reportCount, 1);
      expect(reportedLayerId, 'Railway');
      expect(reportedFields, {'brunnel'});
    });

    test('an empty styleLineWidths still returns the ground-true '
        'expression unmodified — the style-fetch-entirely-absent case', () {
      expect(
        roadLineWidthExpression(styleLineWidths: const {}),
        roadLineWidthExpression(),
      );
    });

    test('a fully-untranslatable styleLineWidths also falls back to the '
        'ground-true expression unmodified', () {
      const brunnelFixture = [
        'match',
        ['get', 'brunnel'],
        'tunnel',
        1.0,
        2.0,
      ];
      expect(
        roadLineWidthExpression(
          styleLineWidths: {'Road network': brunnelFixture},
        ),
        roadLineWidthExpression(),
      );
    });

    test('roadLinePaint threads styleLineWidths through to the baked '
        'width expression', () {
      final paint = roadLinePaint(
        cellColors,
        _memberOrder,
        styleLineWidths: styleLineWidths,
      );
      expect(
        paint.lineWidth,
        roadLineWidthExpression(styleLineWidths: styleLineWidths),
      );
    });
  });

  group('waterwayLinePaint styleLineWidths baking', () {
    const riverFixture = [
      'interpolate',
      ['linear'],
      ['zoom'],
      12,
      1,
      15,
      1.5,
      20,
      3,
    ];

    test('bakes one legal top-level interpolate of plain numbers — no '
        'per-class match, since waterway is a single class', () {
      final paint = waterwayLinePaint(
        cellColors,
        _memberOrder,
        styleLineWidths: {'River': riverFixture},
      );
      final expr = paint.lineWidth as List<Object>;
      expect(() => assertCameraExpressionLegal(expr), returnsNormally);
      expect(expr, [
        'interpolate',
        ['linear'],
        ['zoom'],
        12.0,
        1.0,
        15.0,
        1.5,
        20.0,
        3.0,
      ]);
    });

    test('the baked stops are the River fixture\'s own — already linear, '
        'so no densify — each scaled by overWidthFactor', () {
      final paint = waterwayLinePaint(
        cellColors,
        _memberOrder,
        styleLineWidths: {'River': riverFixture},
        overWidthFactor: 2.0,
      );
      final expr = paint.lineWidth as List<Object>;
      expect(expr[6], 3.0); // z=15 stop: River's own 1.5 * 2.0
      expect(expr[8], 6.0); // z=20 stop: River's own 3 * 2.0
    });

    test('an untranslatable River field falls back to the flat default '
        'and reports it', () {
      const brunnelFixture = [
        'match',
        ['get', 'brunnel'],
        'tunnel',
        1.0,
        2.0,
      ];
      String? reportedLayer;
      Set<String>? reportedFields;
      final paint = waterwayLinePaint(
        cellColors,
        _memberOrder,
        styleLineWidths: {'River': brunnelFixture},
        onUntranslatableWidth: (layerId, fields) {
          reportedLayer = layerId;
          reportedFields = fields;
        },
      );
      expect(
        paint.lineWidth,
        kDefaultRiverStrokeWidthPx * kDefaultPatinaRoadOverWidthFactor,
      );
      expect(reportedLayer, 'River');
      expect(reportedFields, {'brunnel'});
    });
  });

  group('expression legality (assertCameraExpressionLegal)', () {
    test('the four colour expressions carry no zoom and pass trivially', () {
      expect(
        () => assertCameraExpressionLegal(
          groundFillColorExpression(cellColors, _memberOrder),
        ),
        returnsNormally,
      );
      expect(
        () => assertCameraExpressionLegal(
          buildingFillColorExpression(cellColors, _memberOrder),
        ),
        returnsNormally,
      );
      expect(
        () => assertCameraExpressionLegal(
          roadLinePaint(cellColors, _memberOrder).lineColor,
        ),
        returnsNormally,
      );
      expect(
        () => assertCameraExpressionLegal(
          waterwayLinePaint(cellColors, _memberOrder).lineColor,
        ),
        returnsNormally,
      );
    });

    test('the ground-true width fallback is legal on its own', () {
      expect(
        () => assertCameraExpressionLegal(roadLineWidthExpression()),
        returnsNormally,
      );
    });

    test('a baked road width expression mixing style and ground-true '
        'classes is legal', () {
      const roadNetworkFixture = [
        'interpolate',
        ['linear', 1],
        ['zoom'],
        10,
        [
          'match',
          ['get', 'class'],
          'motorway',
          5,
          2,
        ],
      ];
      final expr = roadLineWidthExpression(
        styleLineWidths: {'Road network': roadNetworkFixture},
      );
      expect(() => assertCameraExpressionLegal(expr), returnsNormally);
    });

    test('a baked waterway width expression is legal', () {
      const riverFixture = [
        'interpolate',
        ['linear'],
        ['zoom'],
        12,
        1,
        20,
        3,
      ];
      final paint = waterwayLinePaint(
        cellColors,
        _memberOrder,
        styleLineWidths: {'River': riverFixture},
      );
      expect(
        () => assertCameraExpressionLegal(paint.lineWidth),
        returnsNormally,
      );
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

  group('stratum filters', () {
    Set<int> idsOf(Set<String> classes) => {
      for (final cls in classes) kClassGeometryIds[cls]!,
    };

    /// Every arm's own third element — the class id an
    /// `["==", ["get","class"], id]` arm tests against.
    Set<int> armIdsOf(List<Object> filter) => {
      for (final arm in filter.sublist(1)) (arm as List<Object>)[2] as int,
    };

    void expectEqualityChain(List<Object> filter, Set<String> classes) {
      expect(filter[0], 'any');
      final arms = filter.sublist(1);
      for (final arm in arms) {
        final armList = arm as List<Object>;
        expect(armList[0], '==');
        expect(armList[1], ['get', 'class']);
        expect(armList[2], isA<int>());
      }
      final ids = armIdsOf(filter);
      expect(ids.length, arms.length, reason: 'no duplicate arms');
      expect(ids, idsOf(classes));
    }

    test('ground fill filter matches exactly its own class set', () {
      expectEqualityChain(kPatinaGroundFillFilter, kPatinaGroundFillClasses);
    });

    test('building fill filter matches exactly its own class set', () {
      expectEqualityChain(
        kPatinaBuildingFillFilter,
        kPatinaBuildingFillClasses,
      );
    });

    test('road line filter matches exactly its own class set', () {
      expectEqualityChain(kPatinaRoadLineFilter, kPatinaRoadLineClasses);
    });

    test('waterway line filter matches exactly its own class set', () {
      expectEqualityChain(
        kPatinaWaterwayLineFilter,
        kPatinaWaterwayLineClasses,
      );
    });

    test('the four filters are mutually exclusive over kClassGeometryIds', () {
      final idSets = [
        armIdsOf(kPatinaGroundFillFilter),
        armIdsOf(kPatinaBuildingFillFilter),
        armIdsOf(kPatinaRoadLineFilter),
        armIdsOf(kPatinaWaterwayLineFilter),
      ];
      for (var i = 0; i < idSets.length; i++) {
        for (var j = i + 1; j < idSets.length; j++) {
          expect(idSets[i].intersection(idSets[j]), isEmpty);
        }
      }
    });

    test('the four filters are jointly exhaustive over kClassGeometryIds', () {
      final union = <int>{
        ...armIdsOf(kPatinaGroundFillFilter),
        ...armIdsOf(kPatinaBuildingFillFilter),
        ...armIdsOf(kPatinaRoadLineFilter),
        ...armIdsOf(kPatinaWaterwayLineFilter),
      };
      expect(union, kClassGeometryIds.values.toSet());
    });

    test('every filter is legality-lint clean — no zoom dependence', () {
      for (final filter in [
        kPatinaGroundFillFilter,
        kPatinaBuildingFillFilter,
        kPatinaRoadLineFilter,
        kPatinaWaterwayLineFilter,
      ]) {
        expect(() => assertCameraExpressionLegal(filter), returnsNormally);
      }
    });
  });
}
