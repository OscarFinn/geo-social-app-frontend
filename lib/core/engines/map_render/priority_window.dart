/// The screen-space zone a marker's drawn frame earns full priority and
/// full opacity in — full width, an inset band clear at the bottom (the
/// on-screen controls) and the top (the info bar), height the remainder.
///
/// Carries no camera, pitch or renderer term: a marker is classified after
/// its frame is projected to screen space, so the window's ground-space
/// footprint shifting with pitch and bearing comes free, and the whole
/// system ports to an owned renderer unchanged.
library;

import 'dart:math' as math;
import 'dart:ui' show Rect, Size;

/// Default bottom inset — [PriorityWindow.bottomInsetFraction]. Tunable.
const double kDefaultPriorityWindowBottomInsetFraction = 0.15;

/// Default top inset — [PriorityWindow.topInsetFraction]. Tunable.
const double kDefaultPriorityWindowTopInsetFraction = 0.1;

/// Where a frame rect's vertical extent sits against the window's top/
/// bottom band, best first: a marker drawn fully inside earns full
/// priority, one straddling the top or bottom edge is next, one entirely
/// above or below last. A frame's horizontal position never enters this —
/// the window spans full screen width, so only a top/bottom excursion is
/// ever overhang.
enum WindowTier { inside, partial, outside }

/// One [PriorityWindow.classify] result: the [tier] a frame falls into, and
/// how far past the window's top or bottom edge it reaches vertically —
/// zero while [tier] is [WindowTier.inside]. A frame poking past the
/// screen's left or right edge contributes nothing here.
typedef WindowClassification = ({WindowTier tier, double overhang});

class PriorityWindow {
  const PriorityWindow({
    this.bottomInsetFraction = kDefaultPriorityWindowBottomInsetFraction,
    this.topInsetFraction = kDefaultPriorityWindowTopInsetFraction,
  });

  /// Fraction of screen height cleared at the bottom, for the on-screen
  /// controls.
  final double bottomInsetFraction;

  /// Fraction of screen height cleared at the top, for the info bar.
  final double topInsetFraction;

  /// The window rect for a [screenSize]: full width, [topInsetFraction] clear
  /// at the top, [bottomInsetFraction] clear at the bottom.
  Rect rectFor(Size screenSize) => Rect.fromLTRB(
    0,
    screenSize.height * topInsetFraction,
    screenSize.width,
    screenSize.height * (1 - bottomInsetFraction),
  );

  /// Classifies [frameRect] — a marker's drawn frame, in the same screen
  /// space — against this window's rect for [screenSize], by vertical
  /// interval overlap alone. A frame reaching past the screen's left or
  /// right edge is neither penalised nor excused by it: only its top and
  /// bottom against the window's band decide the tier and the overhang.
  WindowClassification classify(Rect frameRect, Size screenSize) {
    final window = rectFor(screenSize);
    if (frameRect.top >= window.top && frameRect.bottom <= window.bottom) {
      return (tier: WindowTier.inside, overhang: 0.0);
    }
    final overhang = _verticalOverhang(frameRect, window);
    final tier = frameRect.top < window.bottom && frameRect.bottom > window.top
        ? WindowTier.partial
        : WindowTier.outside;
    return (tier: tier, overhang: overhang);
  }
}

/// How far [frame]'s furthest edge on whichever side it protrudes reaches
/// past [window]'s top or bottom — the larger of the two excursions, so a
/// frame poking out one side alone is not diluted by the side it doesn't
/// cross. Horizontal excursion never contributes.
double _verticalOverhang(Rect frame, Rect window) {
  final excursions = [window.top - frame.top, frame.bottom - window.bottom];
  return excursions.fold(0.0, math.max);
}
