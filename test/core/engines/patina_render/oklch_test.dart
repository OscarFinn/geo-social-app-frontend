import 'dart:math';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:geo_social/core/engines/patina_render/oklch.dart';

// Reference values from Björn Ottosson's OKLab model (the standard M1/M2
// matrices this file implements against) — same numbers widely cited by
// css-color-4 conversion code and oklch.com.
void main() {
  group('srgbToOklch', () {
    test('red converts to the reference OKLab coordinates', () {
      final oklch = srgbToOklch(const ui.Color(0xFFFF0000));
      final hRad = oklch.h * pi / 180;
      expect(oklch.l, closeTo(0.62796, 1e-4));
      expect(oklch.c * cos(hRad), closeTo(0.22486, 1e-4));
      expect(oklch.c * sin(hRad), closeTo(0.12585, 1e-4));
    });

    test('blue converts to the reference OKLab coordinates', () {
      final oklch = srgbToOklch(const ui.Color(0xFF0000FF));
      final hRad = oklch.h * pi / 180;
      expect(oklch.l, closeTo(0.45201, 1e-4));
      expect(oklch.c * cos(hRad), closeTo(-0.03246, 1e-4));
      expect(oklch.c * sin(hRad), closeTo(-0.31153, 1e-4));
    });

    test('white converts to L≈1, C≈0', () {
      final oklch = srgbToOklch(const ui.Color(0xFFFFFFFF));
      expect(oklch.l, closeTo(1.0, 1e-4));
      expect(oklch.c, closeTo(0.0, 1e-4));
    });
  });

  group('round trip', () {
    // A spread of in-gamut colours — pure primaries/secondaries plus a
    // couple of muted mid-tones, so the round trip covers more than one
    // hue sextant.
    const colors = [
      ui.Color(0xFFFF0000),
      ui.Color(0xFF00FF00),
      ui.Color(0xFF0000FF),
      ui.Color(0xFFFFFF00),
      ui.Color(0xFF00FFFF),
      ui.Color(0xFFFF00FF),
      ui.Color(0xFF808080),
      ui.Color(0xFFE4C0AC),
      ui.Color(0xFF2E6E60),
    ];

    for (final color in colors) {
      test('srgb->oklch->srgb recovers ${color.toString()} within 1e-4', () {
        final oklch = srgbToOklch(color);
        final back = oklchToSrgb(oklch);
        expect(back.r, closeTo(color.r, 1e-4));
        expect(back.g, closeTo(color.g, 1e-4));
        expect(back.b, closeTo(color.b, 1e-4));
      });
    }
  });

  group('oklchToSrgb chroma clamping', () {
    test(
      'an out-of-gamut colour is brought into gamut at constant L and H',
      () {
        const outOfGamut = OklchColor(l: 0.7, c: 0.5, h: 145);

        final clamped = oklchToSrgb(outOfGamut);
        expect(clamped.r, inClosedOpenRange(-1e-6, 1 + 1e-6));
        expect(clamped.g, inClosedOpenRange(-1e-6, 1 + 1e-6));
        expect(clamped.b, inClosedOpenRange(-1e-6, 1 + 1e-6));

        // Same L and H recovered from the clamped colour — only chroma moved.
        final recovered = srgbToOklch(clamped);
        expect(recovered.l, closeTo(outOfGamut.l, 1e-3));
        expect(recovered.h, closeTo(outOfGamut.h, 1e-1));
        expect(recovered.c, lessThan(outOfGamut.c));
      },
    );

    test('an in-gamut colour is returned unchanged by clamping', () {
      final oklch = srgbToOklch(const ui.Color(0xFF7FBFAE));
      final clamped = oklchToSrgb(oklch);
      final unclamped = oklchToSrgb(oklch, clampChroma: false);
      expect(clamped.r, closeTo(unclamped.r, 1e-6));
      expect(clamped.g, closeTo(unclamped.g, 1e-6));
      expect(clamped.b, closeTo(unclamped.b, 1e-6));
    });
  });

  group('lerpOklch', () {
    test('interpolates L and C linearly', () {
      const a = OklchColor(l: 0.2, c: 0.05, h: 30);
      const b = OklchColor(l: 0.8, c: 0.15, h: 30);
      final mid = lerpOklch(a, b, 0.5);
      expect(mid.l, closeTo(0.5, 1e-9));
      expect(mid.c, closeTo(0.10, 1e-9));
    });

    test('takes the short way across the 350°->10° seam', () {
      const a = OklchColor(l: 0.5, c: 0.1, h: 350);
      const b = OklchColor(l: 0.5, c: 0.1, h: 10);
      final mid = lerpOklch(a, b, 0.5);
      // Short way is 20° total (350->360/0->10); the long way through
      // 180° would land at 180, not 0 — this pins which one it took.
      expect(mid.h % 360, closeTo(0, 1e-9));
    });

    test('short-way hue lerp is direction-independent', () {
      const a = OklchColor(l: 0.5, c: 0.1, h: 10);
      const b = OklchColor(l: 0.5, c: 0.1, h: 350);
      final mid = lerpOklch(a, b, 0.5);
      expect(mid.h % 360, closeTo(0, 1e-9));
    });

    test('a plain (non-seam) hue interpolates directly', () {
      const a = OklchColor(l: 0.5, c: 0.1, h: 30);
      const b = OklchColor(l: 0.5, c: 0.1, h: 60);
      final mid = lerpOklch(a, b, 0.5);
      expect(mid.h, closeTo(45, 1e-9));
    });

    test('t=0 and t=1 return the endpoints', () {
      const a = OklchColor(l: 0.3, c: 0.08, h: 100);
      const b = OklchColor(l: 0.6, c: 0.12, h: 200);
      final start = lerpOklch(a, b, 0);
      final end = lerpOklch(a, b, 1);
      expect(start.l, closeTo(a.l, 1e-9));
      expect(start.c, closeTo(a.c, 1e-9));
      expect(start.h, closeTo(a.h, 1e-9));
      expect(end.l, closeTo(b.l, 1e-9));
      expect(end.c, closeTo(b.c, 1e-9));
      expect(end.h, closeTo(b.h, 1e-9));
    });
  });

  group('shortestArcDelta', () {
    test('a plain (non-seam) deviation is the direct difference', () {
      expect(shortestArcDelta(60, 30), closeTo(30, 1e-9));
      expect(shortestArcDelta(30, 60), closeTo(-30, 1e-9));
    });

    test('takes the short way across the 350°/10° seam', () {
      // 350 sits 20° short of 10 the short way round (through 0°), not
      // 340° the long way.
      expect(shortestArcDelta(350, 10), closeTo(-20, 1e-9));
      expect(shortestArcDelta(10, 350), closeTo(20, 1e-9));
    });

    test('zero deviation from itself', () {
      expect(shortestArcDelta(123, 123), closeTo(0, 1e-9));
    });

    test('a half-turn deviation resolves to +180, never -180', () {
      expect(shortestArcDelta(180, 0), closeTo(180, 1e-9));
    });
  });
}
