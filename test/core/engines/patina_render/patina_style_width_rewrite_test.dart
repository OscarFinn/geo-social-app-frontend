import 'package:flutter_test/flutter_test.dart';

import 'package:geo_social/core/engines/patina_render/patina_style_width_rewrite.dart';
import 'package:geo_social/core/engines/patina_render/tile_features.dart'
    show kRoadAndRailClasses;

/// The live style's real "Road network" `line-width` expression (fetched
/// 2026-07-24 from the production MapTiler style) — the main data-driven-on-
/// class case, and deliberately irregular between zoom stops (z15 drops the
/// `trunk` grouping, z17 drops the `primary` arm) exactly as authored, so
/// the evaluator is proven against the real shape rather than an idealised
/// one.
const List<Object> _roadNetworkFixture = [
  'interpolate',
  ['linear', 1],
  ['zoom'],
  7,
  [
    'match',
    ['get', 'class'],
    ['motorway', 'trunk'],
    1,
    0,
  ],
  10,
  [
    'match',
    ['get', 'class'],
    ['motorway', 'trunk'],
    2,
    0,
  ],
  12,
  [
    'match',
    ['get', 'class'],
    ['motorway', 'trunk'],
    3.5,
    'primary',
    0.75,
    0,
  ],
  13,
  [
    'match',
    ['get', 'class'],
    ['motorway', 'trunk'],
    5,
    'primary',
    2.5,
    0.5,
  ],
  15,
  [
    'match',
    ['get', 'class'],
    'motorway',
    7,
    'primary',
    6,
    3,
  ],
  16,
  [
    'match',
    ['get', 'class'],
    ['motorway', 'trunk'],
    8,
    'primary',
    7,
    5,
  ],
  17,
  [
    'match',
    ['get', 'class'],
    ['motorway', 'trunk'],
    9,
    8,
  ],
];

/// The live style's real "River" `line-width` — camera-only, no field read
/// at all.
const List<Object> _riverFixture = [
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

/// The live style's real "Path minor" `line-width` — legacy stops, no
/// `base`.
const Map<String, dynamic> _pathMinorFixture = {
  'stops': [
    [14, 2],
    [17, 4],
  ],
};

/// The live style's real "Railway" `line-width` — legacy stops, no `base`.
const Map<String, dynamic> _railwayFixture = {
  'stops': [
    [13, 0.85],
    [17, 2],
  ],
};

void main() {
  group('legacyWidthStopsToInterpolateExpression', () {
    test('no base converts to a linear interpolate (Path minor fixture)', () {
      expect(legacyWidthStopsToInterpolateExpression(_pathMinorFixture), [
        'interpolate',
        const ['linear'],
        const ['zoom'],
        14.0,
        2.0,
        17.0,
        4.0,
      ]);
    });

    test('no base converts to a linear interpolate (Railway fixture)', () {
      expect(legacyWidthStopsToInterpolateExpression(_railwayFixture), [
        'interpolate',
        const ['linear'],
        const ['zoom'],
        13.0,
        0.85,
        17.0,
        2.0,
      ]);
    });

    test('a base other than 1 converts to an exponential interpolate', () {
      const withBase = {
        'stops': [
          [10, 1],
          [16, 5],
        ],
        'base': 1.5,
      };
      expect(legacyWidthStopsToInterpolateExpression(withBase), [
        'interpolate',
        ['exponential', 1.5],
        const ['zoom'],
        10.0,
        1.0,
        16.0,
        5.0,
      ]);
    });

    test('base 1 is treated the same as no base at all', () {
      const withBaseOne = {
        'stops': [
          [10, 1],
          [16, 5],
        ],
        'base': 1.0,
      };
      const withoutBase = {
        'stops': [
          [10, 1],
          [16, 5],
        ],
      };
      expect(
        legacyWidthStopsToInterpolateExpression(withBaseOne),
        legacyWidthStopsToInterpolateExpression(withoutBase),
      );
    });
  });

  group('unsupportedWidthTokens', () {
    test('the Road-network fixture is fully translatable', () {
      expect(unsupportedWidthTokens(_roadNetworkFixture), isEmpty);
    });

    test('a camera-only expression is fully translatable', () {
      expect(unsupportedWidthTokens(_riverFixture), isEmpty);
    });

    test('both legacy-stops fixtures are fully translatable', () {
      expect(unsupportedWidthTokens(_pathMinorFixture), isEmpty);
      expect(unsupportedWidthTokens(_railwayFixture), isEmpty);
    });

    test('finds a non-class match input field', () {
      const brunnelExpr = [
        'match',
        ['get', 'brunnel'],
        'tunnel',
        1.0,
        2.0,
      ];
      expect(unsupportedWidthTokens(brunnelExpr), {'brunnel'});
    });

    test('finds a bare non-class get read used as an output', () {
      const widthByField = [
        'interpolate',
        ['linear'],
        ['zoom'],
        12,
        ['get', 'widthPx'],
      ];
      expect(unsupportedWidthTokens(widthByField), {'widthPx'});
    });

    test('finds an unrecognised operator', () {
      const caseExpr = [
        'case',
        ['==', 1, 1],
        1.0,
        2.0,
      ];
      expect(unsupportedWidthTokens(caseExpr), {'case'});
    });

    test('a non-class field is found even inside an unreachable match arm', () {
      const mixedExpr = [
        'match',
        ['get', 'class'],
        'motorway',
        [
          'match',
          ['get', 'brunnel'],
          'tunnel',
          1.0,
          2.0,
        ],
        3.0,
      ];
      expect(unsupportedWidthTokens(mixedExpr), {'brunnel'});
    });
  });

  group('styleWidthCurveShape', () {
    test('the Road-network fixture: its own 7 stop zooms, linear', () {
      final shape = styleWidthCurveShape(_roadNetworkFixture);
      expect(shape.stopZooms, [7.0, 10.0, 12.0, 13.0, 15.0, 16.0, 17.0]);
      expect(shape.isLinear, isTrue);
    });

    test('the River fixture: its own 3 stop zooms, linear', () {
      final shape = styleWidthCurveShape(_riverFixture);
      expect(shape.stopZooms, [12.0, 15.0, 20.0]);
      expect(shape.isLinear, isTrue);
    });

    test('a legacy fixture converts before its shape is read', () {
      final shape = styleWidthCurveShape(_pathMinorFixture);
      expect(shape.stopZooms, [14.0, 17.0]);
      expect(shape.isLinear, isTrue);
    });

    test('an exponential interpolate reports non-linear', () {
      const expr = [
        'interpolate',
        ['exponential', 2],
        ['zoom'],
        14,
        1,
        20,
        10,
      ];
      expect(styleWidthCurveShape(expr).isLinear, isFalse);
    });

    test('a step expression reports non-linear', () {
      const expr = [
        'step',
        ['zoom'],
        1,
        14,
        2,
        18,
        3,
      ];
      final shape = styleWidthCurveShape(expr);
      expect(shape.stopZooms, [14.0, 18.0]);
      expect(shape.isLinear, isFalse);
    });

    test('a bare numeric literal has no stops and counts as linear', () {
      final shape = styleWidthCurveShape(3.0);
      expect(shape.stopZooms, isEmpty);
      expect(shape.isLinear, isTrue);
    });
  });

  group('evaluateStyleWidthExpression', () {
    test('a numeric literal ignores zoom and class entirely', () {
      expect(
        evaluateStyleWidthExpression(3.5, zoom: 20, classString: 'motorway'),
        3.5,
      );
    });

    test('the River fixture interpolates between its two nearest stops', () {
      // t = (17-15)/(20-15) = 0.4; 1.5 + (3-1.5)*0.4 = 2.1
      expect(
        evaluateStyleWidthExpression(
          _riverFixture,
          zoom: 17,
          classString: 'river',
        ),
        closeTo(2.1, 1e-9),
      );
    });

    test('the River fixture clamps outside its stop range', () {
      expect(
        evaluateStyleWidthExpression(
          _riverFixture,
          zoom: 5,
          classString: 'river',
        ),
        1.0,
      );
      expect(
        evaluateStyleWidthExpression(
          _riverFixture,
          zoom: 30,
          classString: 'river',
        ),
        3.0,
      );
    });

    test('the Railway legacy fixture interpolates linearly', () {
      // t = (15-13)/(17-13) = 0.5; 0.85 + (2-0.85)*0.5 = 1.425
      expect(
        evaluateStyleWidthExpression(
          _railwayFixture,
          zoom: 15,
          classString: 'rail',
        ),
        closeTo(1.425, 1e-9),
      );
    });

    test('an exponential-base interpolate matches the style-spec formula', () {
      const expr = [
        'interpolate',
        ['exponential', 2],
        ['zoom'],
        10,
        1,
        14,
        17,
      ];
      // t=0.5; 1 + (17-1)*(2^0.5-1)/(2-1) = 1 + 16*0.41421356... = 7.6274...
      expect(
        evaluateStyleWidthExpression(expr, zoom: 12, classString: 'x'),
        closeTo(7.627417, 1e-5),
      );
    });

    test('a step expression holds its plateau until the next breakpoint', () {
      const expr = [
        'step',
        ['zoom'],
        1,
        14,
        2,
        18,
        3,
      ];
      expect(evaluateStyleWidthExpression(expr, zoom: 10, classString: 'x'), 1);
      expect(evaluateStyleWidthExpression(expr, zoom: 14, classString: 'x'), 2);
      expect(
        evaluateStyleWidthExpression(expr, zoom: 17.9, classString: 'x'),
        2,
      );
      expect(evaluateStyleWidthExpression(expr, zoom: 18, classString: 'x'), 3);
      expect(
        evaluateStyleWidthExpression(expr, zoom: 100, classString: 'x'),
        3,
      );
    });

    test('the Road-network fixture: z15 drops the trunk grouping, matching '
        'only motorway', () {
      expect(
        evaluateStyleWidthExpression(
          _roadNetworkFixture,
          zoom: 15,
          classString: 'motorway',
        ),
        7,
      );
      expect(
        evaluateStyleWidthExpression(
          _roadNetworkFixture,
          zoom: 15,
          classString: 'trunk',
        ),
        3, // falls through motorway/primary to the fallback arm
      );
    });

    test('the Road-network fixture: z17 drops the primary arm, matching only '
        'the fallback', () {
      expect(
        evaluateStyleWidthExpression(
          _roadNetworkFixture,
          zoom: 17,
          classString: 'primary',
        ),
        8, // the fallback, since z17's match has no primary arm
      );
      expect(
        evaluateStyleWidthExpression(
          _roadNetworkFixture,
          zoom: 17,
          classString: 'motorway',
        ),
        9,
      );
    });

    test('the Road-network fixture interpolates a class between two stops '
        'whose own match arms both cover it', () {
      // z13->z15 for primary: 2.5 -> 6, t=(14-13)/(15-13)=0.5
      expect(
        evaluateStyleWidthExpression(
          _roadNetworkFixture,
          zoom: 14,
          classString: 'primary',
        ),
        closeTo(4.25, 1e-9),
      );
    });

    test('throws on an untranslatable field', () {
      const brunnelExpr = [
        'match',
        ['get', 'brunnel'],
        'tunnel',
        1.0,
        2.0,
      ];
      expect(
        () => evaluateStyleWidthExpression(
          brunnelExpr,
          zoom: 15,
          classString: 'motorway',
        ),
        throwsA(isA<UnsupportedWidthExpression>()),
      );
    });
  });

  group('assertCameraExpressionLegal', () {
    test('a plain baked road expression passes', () {
      const expr = [
        'interpolate',
        ['linear'],
        ['zoom'],
        14,
        [
          'match',
          ['get', 'class'],
          0,
          1.0,
          2.0,
        ],
        20,
        [
          'match',
          ['get', 'class'],
          0,
          2.0,
          4.0,
        ],
      ];
      expect(() => assertCameraExpressionLegal(expr), returnsNormally);
    });

    test('a step expression passes at the top level', () {
      const expr = [
        'step',
        ['zoom'],
        1.0,
        14,
        2.0,
      ];
      expect(() => assertCameraExpressionLegal(expr), returnsNormally);
    });

    test('a colour expression with no zoom at all passes trivially', () {
      const expr = [
        'match',
        ['get', 'cellId'],
        'a',
        '#ffffff',
        'rgba(0,0,0,0)',
      ];
      expect(() => assertCameraExpressionLegal(expr), returnsNormally);
    });

    test('a plain number passes trivially', () {
      expect(() => assertCameraExpressionLegal(3.0), returnsNormally);
    });

    test('rejects zoom nested inside an outer match arm', () {
      const illegal = [
        'match',
        ['get', 'class'],
        0,
        [
          'interpolate',
          ['linear'],
          ['zoom'],
          14,
          1.0,
          20,
          2.0,
        ],
        0.0,
      ];
      expect(() => assertCameraExpressionLegal(illegal), throwsStateError);
    });

    test('rejects two zoom curves in the same expression', () {
      const illegal = [
        '*',
        1.0,
        [
          'interpolate',
          ['linear'],
          ['zoom'],
          14,
          1.0,
          20,
          2.0,
        ],
      ];
      expect(() => assertCameraExpressionLegal(illegal), throwsStateError);
    });

    test('rejects a "*" wrap demoting an interpolate from top level', () {
      const illegal = [
        '*',
        1.5,
        [
          'interpolate',
          ['linear'],
          ['zoom'],
          14,
          1.0,
          20,
          2.0,
        ],
      ];
      expect(() => assertCameraExpressionLegal(illegal), throwsStateError);
    });
  });

  group('kPatinaWidthLayerClasses', () {
    test('covers every road/rail class exactly once', () {
      final covered = [
        for (final classes in kPatinaWidthLayerClasses.values) ...classes,
      ];
      expect(covered.toSet(), kRoadAndRailClasses);
      expect(covered.length, kRoadAndRailClasses.length);
    });

    test('never carries the waterway class — that is a single-layer '
        'dispatch of its own, not part of the road per-class match', () {
      expect(
        kPatinaWidthLayerClasses.values.expand((c) => c),
        isNot(contains('river')),
      );
    });
  });

  group('kPatinaWidthLayerIds', () {
    test('is every road/rail layer plus the waterway layer', () {
      expect(kPatinaWidthLayerIds, {
        ...kPatinaWidthLayerClasses.keys,
        kPatinaWaterwayWidthLayerId,
      });
    });
  });
}
