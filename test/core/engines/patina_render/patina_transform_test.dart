import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:geo_social/core/engines/patina_render/oklch.dart';
import 'package:geo_social/core/engines/patina_render/patina_transform.dart';

void main() {
  group('LightnessCurve', () {
    const curve = LightnessCurve([
      (l: 0.2, value: 10.0),
      (l: 0.5, value: 40.0),
      (l: 0.9, value: 100.0),
    ]);

    test('evaluates exactly at a stop', () {
      expect(curve.valueAt(0.5), closeTo(40.0, 1e-9));
    });

    test('evaluates at the first and last stops', () {
      expect(curve.valueAt(0.2), closeTo(10.0, 1e-9));
      expect(curve.valueAt(0.9), closeTo(100.0, 1e-9));
    });

    test('interpolates between two stops', () {
      final mid = curve.valueAt(0.35); // halfway between 0.2 and 0.5
      expect(mid, closeTo(25.0, 1e-9));
    });

    test('clamps below the first stop and above the last', () {
      expect(curve.valueAt(0.0), closeTo(10.0, 1e-9));
      expect(curve.valueAt(1.0), closeTo(100.0, 1e-9));
    });

    test('a single-stop curve is flat everywhere', () {
      const flat = LightnessCurve([(l: 0.5, value: 7.0)]);
      expect(flat.valueAt(0.0), closeTo(7.0, 1e-9));
      expect(flat.valueAt(1.0), closeTo(7.0, 1e-9));
    });
  });

  group('PatinaTransform.transform', () {
    const hueCurve = LightnessCurve([
      (l: 0.3, value: 200.0),
      (l: 0.8, value: 120.0),
    ]);
    const chromaCurve = LightnessCurve([
      (l: 0.3, value: 0.20),
      (l: 0.8, value: 0.15),
    ]);
    // Identity remap pinned explicitly — this group's assertions depend on
    // L passing through, and the default remap curve is a live tunable.
    const identityL = LightnessCurve([
      (l: 0.0, value: 0.0),
      (l: 1.0, value: 1.0),
    ]);
    const transform = PatinaTransform(
      hueByLightness: hueCurve,
      chromaByLightness: chromaCurve,
      lightnessByLightness: identityL,
      hueContrastGain: 1.25,
      groundOnset: 0,
      roadOnset: 90,
      buildingOnset: 170,
    );
    // A warm light swatch in the basemap's register — explicit test input,
    // deliberately independent of whatever the shipped defaults currently say.
    const original = ui.Color(0xFFE4C2AF);
    const referenceHueDeg = 205.0;

    test('patina at the onset returns exactly the original colour', () {
      final result = transform.transform(
        original,
        patina: 90,
        onset: 90,
        referenceHueDeg: referenceHueDeg,
      );
      expect(result.r, closeTo(original.r, 1e-4));
      expect(result.g, closeTo(original.g, 1e-4));
      expect(result.b, closeTo(original.b, 1e-4));
    });

    test('patina below the onset returns exactly the original colour', () {
      final result = transform.transform(
        original,
        patina: 10,
        onset: 90,
        referenceHueDeg: referenceHueDeg,
      );
      expect(result.r, closeTo(original.r, 1e-4));
      expect(result.g, closeTo(original.g, 1e-4));
      expect(result.b, closeTo(original.b, 1e-4));
    });

    test('an explicit lightness remap curve moves L at full strength and '
        'leaves it original at the onset', () {
      const remapped = PatinaTransform(
        hueByLightness: hueCurve,
        chromaByLightness: chromaCurve,
        // Darkens the whole authored band by ~0.10 — stops chosen around
        // this test's swatch (L≈0.83) so the expectation is mid-curve, not
        // a clamp.
        lightnessByLightness: LightnessCurve([
          (l: 0.70, value: 0.60),
          (l: 0.90, value: 0.80),
        ]),
        hueContrastGain: 1.0,
        groundOnset: 0,
      );
      final originalOklch = srgbToOklch(original);

      final atOnset = srgbToOklch(
        remapped.transform(
          original,
          patina: 0,
          onset: 0,
          referenceHueDeg: referenceHueDeg,
        ),
      );
      expect(atOnset.l, closeTo(originalOklch.l, 1e-4));

      final full = srgbToOklch(
        remapped.transform(
          original,
          patina: 255,
          onset: 0,
          referenceHueDeg: referenceHueDeg,
        ),
      );
      final expectedL = 0.60 + (originalOklch.l - 0.70) / 0.20 * 0.20;
      expect(full.l, closeTo(expectedL, 1e-3));
    });

    test('patina at 255 preserves L within 1e-3 and lands hue/chroma on the '
        'curve + gain', () {
      final originalOklch = srgbToOklch(original);
      final result = transform.transform(
        original,
        patina: 255,
        onset: 0,
        referenceHueDeg: referenceHueDeg,
      );
      final resultOklch = srgbToOklch(result);

      expect(resultOklch.l, closeTo(originalOklch.l, 1e-3));

      final expectedHue =
          hueCurve.valueAt(originalOklch.l) +
          1.25 * shortestArcDelta(originalOklch.h, referenceHueDeg);
      final expectedChroma = chromaCurve.valueAt(originalOklch.l);
      final expected = oklchToSrgb(
        OklchColor(l: originalOklch.l, c: expectedChroma, h: expectedHue),
      );
      expect(result.r, closeTo(expected.r, 1e-6));
      expect(result.g, closeTo(expected.g, 1e-6));
      expect(result.b, closeTo(expected.b, 1e-6));
    });

    test('chroma blends monotonically toward the target between onset and '
        '255', () {
      // A dedicated same-hue-as-reference scenario (zero gain contribution,
      // mid lightness, modest chroma target) rather than the group's own
      // real-swatch/big-hue-swing setup above — that combination pushes the
      // target outside the sRGB gamut at this lightness, and gamut clamping
      // is separately known (and accepted) to bend an otherwise-monotonic
      // blend; this test isolates the chroma blend from that.
      const monotonicHueCurve = LightnessCurve([(l: 0.5, value: 150.0)]);
      // Chosen (and probed) to stay inside the sRGB gamut at l=0.5/h=150 for
      // the whole 0.03->0.12 climb — the gamut boundary there sits at
      // c≈0.138, so this test's own target never triggers the clamp.
      const monotonicChromaCurve = LightnessCurve([(l: 0.5, value: 0.12)]);
      const monotonicTransform = PatinaTransform(
        hueByLightness: monotonicHueCurve,
        chromaByLightness: monotonicChromaCurve,
        hueContrastGain: 1.0,
        groundOnset: 0,
        roadOnset: 90,
      );
      final sameHueOriginal = oklchToSrgb(
        const OklchColor(l: 0.5, c: 0.03, h: 150),
      );
      const monotonicReferenceHueDeg = 150.0;

      final originalOklch = srgbToOklch(sameHueOriginal);
      final targetChroma = monotonicChromaCurve.valueAt(originalOklch.l);
      expect(originalOklch.c, lessThan(targetChroma));

      final atOnset = srgbToOklch(
        monotonicTransform.transform(
          sameHueOriginal,
          patina: 90,
          onset: 90,
          referenceHueDeg: monotonicReferenceHueDeg,
        ),
      ).c;
      final mid = srgbToOklch(
        monotonicTransform.transform(
          sameHueOriginal,
          patina: 170,
          onset: 90,
          referenceHueDeg: monotonicReferenceHueDeg,
        ),
      ).c;
      final full = srgbToOklch(
        monotonicTransform.transform(
          sameHueOriginal,
          patina: 255,
          onset: 90,
          referenceHueDeg: monotonicReferenceHueDeg,
        ),
      ).c;

      expect(atOnset, closeTo(originalOklch.c, 1e-6));
      expect(mid, greaterThan(atOnset));
      expect(full, greaterThan(mid));
      expect(full, closeTo(targetChroma, 1e-3));
    });

    test('gain amplifies hue separation between two originals, seam-crossing '
        'case included', () {
      const gain = 1.25;
      const flatTransform = PatinaTransform(
        // A flat hue baseline isolates the gain term: any separation
        // between the two results comes entirely from each original's
        // own deviation from the reference hue.
        hueByLightness: LightnessCurve([(l: 0.5, value: 0.0)]),
        chromaByLightness: LightnessCurve([(l: 0.5, value: 0.1)]),
        hueContrastGain: gain,
        groundOnset: 0,
      );
      const flatReferenceHueDeg = 0.0;
      // 350deg and 10deg straddle the 0deg seam — 20deg apart the short
      // way, not 340deg the long way.
      final colorA = oklchToSrgb(const OklchColor(l: 0.5, c: 0.1, h: 350));
      final colorB = oklchToSrgb(const OklchColor(l: 0.5, c: 0.1, h: 10));

      final resultA = srgbToOklch(
        flatTransform.transform(
          colorA,
          patina: 255,
          onset: 0,
          referenceHueDeg: flatReferenceHueDeg,
        ),
      );
      final resultB = srgbToOklch(
        flatTransform.transform(
          colorB,
          patina: 255,
          onset: 0,
          referenceHueDeg: flatReferenceHueDeg,
        ),
      );

      final originalSeparation = shortestArcDelta(10, 350).abs();
      final resultSeparation = shortestArcDelta(resultB.h, resultA.h).abs();

      expect(originalSeparation, closeTo(20, 1e-6));
      expect(resultSeparation, closeTo(originalSeparation * gain, 1e-3));
    });
  });

  group('PatinaTransform.referenceHueDeg override', () {
    test(
      'a non-null constructor override wins over the resolve-time value',
      () {
        const withOverride = PatinaTransform(
          hueByLightness: LightnessCurve([(l: 0.5, value: 0.0)]),
          chromaByLightness: LightnessCurve([(l: 0.5, value: 0.1)]),
          hueContrastGain: 1.0,
          referenceHueDeg: 90.0,
          groundOnset: 0,
        );
        const noOverride = PatinaTransform(
          hueByLightness: LightnessCurve([(l: 0.5, value: 0.0)]),
          chromaByLightness: LightnessCurve([(l: 0.5, value: 0.1)]),
          hueContrastGain: 1.0,
          groundOnset: 0,
        );
        final original = oklchToSrgb(const OklchColor(l: 0.5, c: 0.1, h: 100));

        final withOverrideResult = srgbToOklch(
          withOverride.transform(
            original,
            patina: 255,
            onset: 0,
            referenceHueDeg: 0.0, // ignored — the constructor override wins
          ),
        );
        final noOverrideResult = srgbToOklch(
          noOverride.transform(
            original,
            patina: 255,
            onset: 0,
            referenceHueDeg: 90.0, // now matches what the override pinned
          ),
        );

        expect(withOverrideResult.h, closeTo(noOverrideResult.h, 1e-6));
      },
    );
  });

  group('PatinaStratum / kClassStrata', () {
    test('every base colour class is assigned exactly one stratum', () {
      for (final cls in kBaseColorClasses) {
        expect(
          kClassStrata.containsKey(cls),
          isTrue,
          reason: 'missing stratum for $cls',
        );
      }
    });

    test('ground/road/building classes land in their own stratum', () {
      expect(kClassStrata['background'], PatinaStratum.ground);
      expect(kClassStrata['grass'], PatinaStratum.ground);
      expect(kClassStrata['wood'], PatinaStratum.ground);
      expect(kClassStrata['cemetery'], PatinaStratum.ground);
      expect(kClassStrata['water'], PatinaStratum.ground);
      expect(kClassStrata['river'], PatinaStratum.ground);
      expect(kClassStrata['motorway'], PatinaStratum.road);
      expect(kClassStrata['trunk'], PatinaStratum.road);
      expect(kClassStrata['primary'], PatinaStratum.road);
      expect(kClassStrata['secondary'], PatinaStratum.road);
      expect(kClassStrata['tertiary'], PatinaStratum.road);
      expect(kClassStrata['minor'], PatinaStratum.road);
      expect(kClassStrata['service'], PatinaStratum.road);
      expect(kClassStrata['path'], PatinaStratum.road);
      expect(kClassStrata['path_pedestrian'], PatinaStratum.road);
      expect(kClassStrata['rail'], PatinaStratum.road);
      expect(kClassStrata['bridge'], PatinaStratum.road);
      expect(kClassStrata['pier'], PatinaStratum.road);
      expect(kClassStrata['building'], PatinaStratum.building);
    });
  });

  group('PatinaTransform.resolveCellPaint', () {
    const roadsOnly = LightnessCurve([(l: 0.0, value: 180.0)]);
    const chromaFlat = LightnessCurve([(l: 0.0, value: 0.15)]);
    final transform = PatinaTransform(
      hueByLightness: roadsOnly,
      chromaByLightness: chromaFlat,
      hueContrastGain: 1.0,
      groundOnset: 0,
      roadOnset: 90,
      buildingOnset: 170,
    );
    final originals = {
      'background': const ui.Color(0xFFE4C2AF),
      'motorway': const ui.Color(0xFFD69595),
      'building': const ui.Color(0xFFE3A292),
    };

    test('every original class resolves to a colour', () {
      final resolved = transform.resolveCellPaint(
        120,
        originals: originals,
        referenceHueDeg: 205,
      );
      expect(resolved.keys, unorderedEquals(originals.keys));
    });

    test('ground class transforms from patina 0 (onset 0)', () {
      final resolved = transform.resolveCellPaint(
        1,
        originals: originals,
        referenceHueDeg: 205,
      );
      final expected = transform.transform(
        originals['background']!,
        patina: 1,
        onset: 0,
        referenceHueDeg: 205,
      );
      expect(resolved['background'], expected);
    });

    test('road class stays original below its onset (90)', () {
      final resolved = transform.resolveCellPaint(
        89,
        originals: originals,
        referenceHueDeg: 205,
      );
      final original = originals['motorway']!;
      final result = resolved['motorway']!;
      // Round-trip (sRGB -> OKLCH -> sRGB) tolerance, not exact equality —
      // strength 0 lands back on the original within float precision.
      expect(result.r, closeTo(original.r, 1e-4));
      expect(result.g, closeTo(original.g, 1e-4));
      expect(result.b, closeTo(original.b, 1e-4));
    });

    test('road class starts transforming at its onset (90)', () {
      final resolved = transform.resolveCellPaint(
        90,
        originals: originals,
        referenceHueDeg: 205,
      );
      final expected = transform.transform(
        originals['motorway']!,
        patina: 90,
        onset: 90,
        referenceHueDeg: 205,
      );
      expect(resolved['motorway'], expected);
    });

    test('building class stays original below its onset (170)', () {
      final resolved = transform.resolveCellPaint(
        169,
        originals: originals,
        referenceHueDeg: 205,
      );
      final original = originals['building']!;
      final result = resolved['building']!;
      expect(result.r, closeTo(original.r, 1e-4));
      expect(result.g, closeTo(original.g, 1e-4));
      expect(result.b, closeTo(original.b, 1e-4));
    });

    test('building class starts transforming at its onset (170)', () {
      final resolved = transform.resolveCellPaint(
        170,
        originals: originals,
        referenceHueDeg: 205,
      );
      final expected = transform.transform(
        originals['building']!,
        patina: 170,
        onset: 170,
        referenceHueDeg: 205,
      );
      expect(resolved['building'], expected);
    });
  });

  // Deliberately no tests pinning default onsets, gain, or curve stops —
  // they are live tunables, and retuning a tunable must break zero tests.
  group('PatinaTransform production defaults', () {
    test('the referenceHueDeg override is null by default', () {
      const transform = PatinaTransform();
      expect(transform.referenceHueDeg, isNull);
    });

    test('every base class has a base colour', () {
      for (final cls in kBaseColorClasses) {
        expect(
          kDefaultBaseColors.containsKey(cls),
          isTrue,
          reason: 'missing base colour for $cls',
        );
      }
    });
  });
}
