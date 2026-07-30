import 'dart:ui' show Rect, Size;

import 'package:flutter_test/flutter_test.dart';
import 'package:geo_social/core/engines/map_render/priority_window.dart';

void main() {
  // Every test states its own insets; the defaults are a tunable and no
  // assertion here may depend on them.
  const window = PriorityWindow(
    bottomInsetFraction: 0.2,
    topInsetFraction: 0.1,
  );
  const screen = Size(400, 800);

  group('rectFor', () {
    test('full width, insets scaled off screen height', () {
      // 800 * 0.1 = 80 clear at the top, 800 * (1 - 0.2) = 640 is where the
      // bottom inset starts.
      expect(window.rectFor(screen), const Rect.fromLTRB(0, 80, 400, 640));
    });
  });

  group('classify', () {
    test('a frame entirely within the window rect is inside, no overhang', () {
      final result = window.classify(
        const Rect.fromLTRB(100, 200, 200, 300),
        screen,
      );
      expect(result.tier, WindowTier.inside);
      expect(result.overhang, 0.0);
    });

    test('a frame exactly matching the window rect is inside', () {
      final result = window.classify(window.rectFor(screen), screen);
      expect(result.tier, WindowTier.inside);
      expect(result.overhang, 0.0);
    });

    test('a frame straddling the top edge is partial, overhang is the '
        'amount above the edge', () {
      // Window top is 80; a frame from 60 to 150 pokes 20px above it.
      final result = window.classify(
        const Rect.fromLTRB(100, 60, 200, 150),
        screen,
      );
      expect(result.tier, WindowTier.partial);
      expect(result.overhang, closeTo(20, 1e-9));
    });

    test('a frame straddling the bottom edge is partial, overhang is the '
        'amount below the edge', () {
      // Window bottom is 640; a frame from 600 to 660 pokes 20px below it.
      final result = window.classify(
        const Rect.fromLTRB(100, 600, 200, 660),
        screen,
      );
      expect(result.tier, WindowTier.partial);
      expect(result.overhang, closeTo(20, 1e-9));
    });

    test('a frame entirely above the window is outside, overhang is the '
        'full excursion of its far edge', () {
      // Window top is 80; a frame from 10 to 50 has no overlap with the
      // window at all.
      final result = window.classify(
        const Rect.fromLTRB(100, 10, 200, 50),
        screen,
      );
      expect(result.tier, WindowTier.outside);
      expect(result.overhang, closeTo(70, 1e-9));
    });

    test('a frame entirely below the window is outside', () {
      // Window bottom is 640; a frame from 700 to 750.
      final result = window.classify(
        const Rect.fromLTRB(100, 700, 200, 750),
        screen,
      );
      expect(result.tier, WindowTier.outside);
      expect(result.overhang, closeTo(110, 1e-9));
    });

    test('a frame only touching the window edge, with no shared area, is '
        'outside rather than partial — and its overhang is continuous with '
        'the partial side, not a jump back to zero', () {
      // Frame's bottom edge lands exactly on the window's top edge (80) —
      // an empty intersection, so this pins the strict-overlap boundary
      // rather than leaving it to whichever way floating point falls.
      // Overhang is measured off the frame's far edge (its top, at 30), so
      // it reads as the frame's own 50px height here — the value a frame
      // straddling the same edge approaches in the limit as it finishes
      // crossing out, not a reset to zero the instant overlap ends.
      final result = window.classify(
        const Rect.fromLTRB(100, 30, 200, 80),
        screen,
      );
      expect(result.tier, WindowTier.outside);
      expect(result.overhang, closeTo(50, 1e-9));
    });

    test('a frame past the left edge of the screen, but within the '
        "window's vertical band, is inside with zero overhang — "
        'classification is vertical-only', () {
      final result = window.classify(
        const Rect.fromLTRB(-30, 200, 50, 300),
        screen,
      );
      expect(result.tier, WindowTier.inside);
      expect(result.overhang, 0.0);
    });

    test('a frame past the right edge of the screen, but within the '
        "window's vertical band, is inside with zero overhang", () {
      final result = window.classify(
        const Rect.fromLTRB(370, 200, 440, 300),
        screen,
      );
      expect(result.tier, WindowTier.inside);
      expect(result.overhang, 0.0);
    });

    test('a frame straddling the top edge and also poking past a side edge '
        "counts only the vertical excursion — the side overhang doesn't "
        'inflate it', () {
      // Same vertical straddle as the top-edge case above (20px overhang),
      // but shifted 100px past the right edge of a 400-wide screen — a
      // horizontal excursion five times larger than the vertical one.
      final result = window.classify(
        const Rect.fromLTRB(400, 60, 500, 150),
        screen,
      );
      expect(result.tier, WindowTier.partial);
      expect(result.overhang, closeTo(20, 1e-9));
    });
  });

  group('tier ordering', () {
    test('inside ranks above partial ranks above outside', () {
      expect(WindowTier.inside.index, lessThan(WindowTier.partial.index));
      expect(WindowTier.partial.index, lessThan(WindowTier.outside.index));
    });
  });
}
