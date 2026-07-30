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
const double kDefaultPriorityWindowTopInsetFraction = 0.05;

/// Where a frame rect sits against the window rect, best first: a marker
/// drawn fully inside earns full priority, one straddling an edge is next,
/// one fully outside last.
enum WindowTier { inside, partial, outside }

/// One [PriorityWindow.classify] result: the [tier] a frame falls into, and
/// how far past the window's own rect it reaches — zero while [tier] is
/// [WindowTier.inside].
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
  /// space — against this window's rect for [screenSize].
  WindowClassification classify(Rect frameRect, Size screenSize) {
    final window = rectFor(screenSize);
    if (_containsRect(window, frameRect)) {
      return (tier: WindowTier.inside, overhang: 0.0);
    }
    final overhang = _overhang(frameRect, window);
    final tier = frameRect.overlaps(window)
        ? WindowTier.partial
        : WindowTier.outside;
    return (tier: tier, overhang: overhang);
  }
}

bool _containsRect(Rect outer, Rect inner) =>
    inner.left >= outer.left &&
    inner.top >= outer.top &&
    inner.right <= outer.right &&
    inner.bottom <= outer.bottom;

/// How far [frame]'s furthest edge on whichever side it protrudes reaches
/// past [window] — the single largest excursion across all four sides, so a
/// frame poking out on one side alone is not diluted by the sides it
/// doesn't cross.
double _overhang(Rect frame, Rect window) {
  final excursions = [
    window.top - frame.top,
    frame.bottom - window.bottom,
    window.left - frame.left,
    frame.right - window.right,
  ];
  return excursions.fold(0.0, math.max);
}
