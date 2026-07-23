import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:geo_social/core/engines/patina_render/oklch.dart';
import 'package:geo_social/core/engines/patina_render/patina_palette.dart';

void main() {
  group('PatinaRamp', () {
    const ramp = PatinaRamp([
      PatinaRampStop(0, OklchColor(l: 0.9, c: 0.04, h: 90)),
      PatinaRampStop(128, OklchColor(l: 0.8, c: 0.08, h: 140)),
      PatinaRampStop(255, OklchColor(l: 0.7, c: 0.12, h: 180)),
    ]);

    test('evaluates exactly at a stop', () {
      final c = ramp.colorAt(128);
      expect(c.l, closeTo(0.8, 1e-9));
      expect(c.c, closeTo(0.08, 1e-9));
      expect(c.h, closeTo(140, 1e-9));
    });

    test('evaluates at the first and last stops', () {
      final first = ramp.colorAt(0);
      expect(first.l, closeTo(0.9, 1e-9));
      final last = ramp.colorAt(255);
      expect(last.l, closeTo(0.7, 1e-9));
    });

    test('interpolates between two stops', () {
      final mid = ramp.colorAt(64); // halfway between stops 0 and 128
      final expected = lerpOklch(
        const OklchColor(l: 0.9, c: 0.04, h: 90),
        const OklchColor(l: 0.8, c: 0.08, h: 140),
        0.5,
      );
      expect(mid.l, closeTo(expected.l, 1e-9));
      expect(mid.c, closeTo(expected.c, 1e-9));
      expect(mid.h, closeTo(expected.h, 1e-9));
    });

    test('clamps below the first stop and above the last', () {
      final below = ramp.colorAt(-10);
      expect(below.l, closeTo(0.9, 1e-9));
      // int patina is u8 so this can't happen in practice, but the ramp
      // itself should still clamp rather than throw.
      final above = ramp.colorAt(300);
      expect(above.l, closeTo(0.7, 1e-9));
    });

    test('a single-stop ramp is flat everywhere', () {
      const flat = PatinaRamp([
        PatinaRampStop(0, OklchColor(l: 0.5, c: 0.1, h: 200)),
      ]);
      expect(flat.colorAt(0).l, closeTo(0.5, 1e-9));
      expect(flat.colorAt(255).l, closeTo(0.5, 1e-9));
    });
  });

  group('PatinaPalette gates', () {
    const roadsRamp = PatinaRamp([
      PatinaRampStop(100, OklchColor(l: 0.7, c: 0.13, h: 150)),
      PatinaRampStop(255, OklchColor(l: 0.6, c: 0.19, h: 178)),
    ]);
    const buildingsRamp = PatinaRamp([
      PatinaRampStop(200, OklchColor(l: 0.65, c: 0.16, h: 155)),
      PatinaRampStop(255, OklchColor(l: 0.55, c: 0.22, h: 182)),
    ]);
    const groundRamp = PatinaRamp([
      PatinaRampStop(0, OklchColor(l: 0.92, c: 0.045, h: 95)),
      PatinaRampStop(255, OklchColor(l: 0.78, c: 0.09, h: 175)),
    ]);
    const waterRamp = PatinaRamp([
      PatinaRampStop(0, OklchColor(l: 0.90, c: 0.05, h: 100)),
      PatinaRampStop(255, OklchColor(l: 0.76, c: 0.10, h: 178)),
    ]);

    final palette = PatinaPalette(
      ground: groundRamp,
      water: waterRamp,
      roads: roadsRamp,
      buildings: buildingsRamp,
      roadGate: 100,
      buildingGate: 200,
    );

    test('road paint is original one below the gate', () {
      final paint = palette.resolveCellPaint(99);
      expect(paint.road, isA<OriginalPaint>());
    });

    test('road paint is ramped exactly at the gate', () {
      final paint = palette.resolveCellPaint(100);
      final road = paint.road;
      expect(road, isA<RampedPaint>());
      final expected = oklchToSrgb(roadsRamp.colorAt(100));
      expect((road as RampedPaint).color.r, closeTo(expected.r, 1e-9));
      expect(road.color.g, closeTo(expected.g, 1e-9));
      expect(road.color.b, closeTo(expected.b, 1e-9));
    });

    test('building paint is original one below the gate', () {
      final paint = palette.resolveCellPaint(199);
      expect(paint.building, isA<OriginalPaint>());
    });

    test('building paint is ramped exactly at the gate', () {
      final paint = palette.resolveCellPaint(200);
      expect(paint.building, isA<RampedPaint>());
    });

    test('road paint above the gate ramps with patina', () {
      final low = palette.resolveCellPaint(120).road as RampedPaint;
      final high = palette.resolveCellPaint(250).road as RampedPaint;
      final expectedLow = oklchToSrgb(roadsRamp.colorAt(120));
      final expectedHigh = oklchToSrgb(roadsRamp.colorAt(250));
      expect(low.color.r, closeTo(expectedLow.r, 1e-9));
      expect(high.color.r, closeTo(expectedHigh.r, 1e-9));
    });

    test('groundClassColors offsets the resolved ground colour per class', () {
      const offsets = {
        'grass': OklchOffset(deltaL: -0.04, deltaC: 0.015),
        'wood': OklchOffset(deltaL: -0.07, deltaC: 0.02),
      };
      final offsetPalette = PatinaPalette(
        ground: groundRamp,
        water: waterRamp,
        roads: roadsRamp,
        buildings: buildingsRamp,
        roadGate: 100,
        buildingGate: 200,
        groundClassOffsets: offsets,
      );

      final paint = offsetPalette.resolveCellPaint(50);
      final groundOklch = groundRamp.colorAt(50);

      expect(paint.groundClassColors.keys, unorderedEquals(['grass', 'wood']));
      expect(
        paint.groundClassColors['grass'],
        oklchToSrgb(applyOklchOffset(groundOklch, offsets['grass']!)),
      );
      expect(
        paint.groundClassColors['wood'],
        oklchToSrgb(applyOklchOffset(groundOklch, offsets['wood']!)),
      );
    });

    test('ground and water are always ramped, at every patina', () {
      for (final patina in [0, 1, 99, 100, 199, 200, 255]) {
        final paint = palette.resolveCellPaint(patina);
        final expectedGround = oklchToSrgb(groundRamp.colorAt(patina));
        final expectedWater = oklchToSrgb(waterRamp.colorAt(patina));
        expect(paint.ground.r, closeTo(expectedGround.r, 1e-9));
        expect(paint.ground.g, closeTo(expectedGround.g, 1e-9));
        expect(paint.ground.b, closeTo(expectedGround.b, 1e-9));
        expect(paint.water.r, closeTo(expectedWater.r, 1e-9));
        expect(paint.water.g, closeTo(expectedWater.g, 1e-9));
        expect(paint.water.b, closeTo(expectedWater.b, 1e-9));
      }
    });
  });

  group('PatinaPalette production defaults', () {
    test('default gates match the locked seeds', () {
      const palette = PatinaPalette();
      expect(palette.roadGate, kPatinaRoadGate);
      expect(palette.buildingGate, kPatinaBuildingGate);
      expect(kPatinaRoadGate, 90);
      expect(kPatinaBuildingGate, 170);
    });

    test('every base class has a base colour', () {
      const palette = PatinaPalette();
      for (final cls in kBaseColorClasses) {
        expect(
          palette.baseColors.containsKey(cls),
          isTrue,
          reason: 'missing base colour for $cls',
        );
      }
    });

    test('every grass/wood/cemetery ground class has a default offset', () {
      const palette = PatinaPalette();
      expect(
        palette.groundClassOffsets.keys,
        unorderedEquals(['grass', 'wood', 'cemetery']),
      );
      expect(kDefaultGroundClassOffsets['grass']!.deltaL, closeTo(-0.04, 1e-9));
      expect(kDefaultGroundClassOffsets['grass']!.deltaC, closeTo(0.015, 1e-9));
      expect(kDefaultGroundClassOffsets['wood']!.deltaL, closeTo(-0.07, 1e-9));
      expect(kDefaultGroundClassOffsets['wood']!.deltaC, closeTo(0.02, 1e-9));
      expect(
        kDefaultGroundClassOffsets['cemetery']!.deltaL,
        closeTo(-0.03, 1e-9),
      );
    });

    test('base colours match the style hsl conversions', () {
      const palette = PatinaPalette();
      // hsl(22,50%,79%) — background.
      expect(palette.baseColors['background']!.toARGB32(), 0xFFE4C2AF);
      // hsl(0,44%,71%) — road (shared by motorway/trunk/.../service).
      expect(palette.baseColors['motorway']!.toARGB32(), 0xFFD69595);
      expect(palette.baseColors['service']!.toARGB32(), 0xFFD69595);
      // hsl(353,44%,69%) — water.
      expect(palette.baseColors['water']!.toARGB32(), 0xFFD38D95);
    });
  });

  group('PatinaPalette constructor injection', () {
    test('a custom base colour map overrides the default', () {
      const custom = {'road': ui.Color(0xFF123456)};
      final palette = PatinaPalette(baseColors: custom);
      expect(palette.baseColors, custom);
    });
  });
}
