/// Per-marker fade opacity derived from the screen priority window's
/// classification — a plain lookup table, no MapLibre expression syntax.
/// `features/map/ui/map_screen/marker_group.dart`'s sink wraps the table
/// into layer paint expressions; nothing here knows a layer exists.
library;

import 'priority_window.dart' show WindowClassification;

/// Default overhang distance, as a fraction of screen height, past which a
/// marker's fade reaches [kFadeFloorOpacity]. Tunable — hand-tuned on
/// device, so retuning it must not break a test: every test here pins an
/// explicit value instead of reading this constant.
const double kFadeFalloffScreenFraction = 0.15;

/// Default opacity floor a faded marker never drops below. Tunable, same
/// rule as [kFadeFalloffScreenFraction].
const double kFadeFloorOpacity = 0.15;

/// Seed id → opacity for every entry in [classifications]: 1.0 while a
/// marker's frame sits fully inside the priority window (zero overhang),
/// ramping linearly down to [floorOpacity] as overhang grows, reaching it
/// exactly at [falloffFraction] of [screenHeight] and staying there beyond.
/// A `null` classification — the frame never solved, e.g. past the horizon —
/// earns full opacity: the window never saw the marker, so it is not the
/// window's place to fade it.
Map<String, double> buildFadeTable(
  Map<String, WindowClassification?> classifications, {
  required double screenHeight,
  double falloffFraction = kFadeFalloffScreenFraction,
  double floorOpacity = kFadeFloorOpacity,
}) {
  final falloffPx = falloffFraction * screenHeight;
  return {
    for (final entry in classifications.entries)
      entry.key: _fadeOpacity(
        entry.value,
        falloffPx: falloffPx,
        floorOpacity: floorOpacity,
      ),
  };
}

double _fadeOpacity(
  WindowClassification? classification, {
  required double falloffPx,
  required double floorOpacity,
}) {
  if (classification == null) return 1.0;
  final overhang = classification.overhang;
  if (overhang <= 0) return 1.0;
  if (falloffPx <= 0 || overhang >= falloffPx) return floorOpacity;
  return 1.0 - (1.0 - floorOpacity) * (overhang / falloffPx);
}
