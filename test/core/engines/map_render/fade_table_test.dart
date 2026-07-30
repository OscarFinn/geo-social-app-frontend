import 'package:flutter_test/flutter_test.dart';
import 'package:geo_social/core/engines/map_render/fade_table.dart';
import 'package:geo_social/core/engines/map_render/priority_window.dart';

void main() {
  // Every test states its own falloff/floor; the shipped defaults are a
  // tunable and no assertion here may depend on them.
  const falloffFraction = 0.2;
  const floorOpacity = 0.4;
  const screenHeight = 1000.0;

  group('buildFadeTable', () {
    test('a marker fully inside the window earns full opacity', () {
      final table = buildFadeTable(
        const {'a': (tier: WindowTier.inside, overhang: 0.0)},
        screenHeight: screenHeight,
        falloffFraction: falloffFraction,
        floorOpacity: floorOpacity,
      );
      expect(table['a'], 1.0);
    });

    test('overhang at half the falloff distance is the exact midpoint '
        'between full opacity and the floor', () {
      // falloffPx = 0.2 * 1000 = 200; half of that is 100.
      final table = buildFadeTable(
        const {'a': (tier: WindowTier.partial, overhang: 100.0)},
        screenHeight: screenHeight,
        falloffFraction: falloffFraction,
        floorOpacity: floorOpacity,
      );
      expect(table['a'], closeTo((1.0 + floorOpacity) / 2, 1e-9));
    });

    test('overhang at the falloff distance is exactly the floor', () {
      final table = buildFadeTable(
        const {'a': (tier: WindowTier.outside, overhang: 200.0)},
        screenHeight: screenHeight,
        falloffFraction: falloffFraction,
        floorOpacity: floorOpacity,
      );
      expect(table['a'], floorOpacity);
    });

    test('overhang beyond the falloff distance is still exactly the floor', () {
      final table = buildFadeTable(
        const {'a': (tier: WindowTier.outside, overhang: 5000.0)},
        screenHeight: screenHeight,
        falloffFraction: falloffFraction,
        floorOpacity: floorOpacity,
      );
      expect(table['a'], floorOpacity);
    });

    test('a marker with no classification (the frame never solved) defaults '
        'to full opacity rather than being faded', () {
      final table = buildFadeTable(
        const {'a': null},
        screenHeight: screenHeight,
        falloffFraction: falloffFraction,
        floorOpacity: floorOpacity,
      );
      expect(table['a'], 1.0);
    });

    test('every seed id in the input carries an entry in the output, one '
        'entry each', () {
      final table = buildFadeTable(
        const {
          'a': (tier: WindowTier.inside, overhang: 0.0),
          'b': null,
          'c': (tier: WindowTier.outside, overhang: 9999.0),
        },
        screenHeight: screenHeight,
        falloffFraction: falloffFraction,
        floorOpacity: floorOpacity,
      );
      expect(table.keys.toSet(), {'a', 'b', 'c'});
      expect(table['a'], 1.0);
      expect(table['b'], 1.0);
      expect(table['c'], floorOpacity);
    });
  });
}
