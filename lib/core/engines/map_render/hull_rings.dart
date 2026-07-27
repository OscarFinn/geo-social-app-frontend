/// Concentric rings inside a cluster hull, reading its member count as an
/// order of magnitude: one ring per power of ten reached, growing inward from
/// the hull edge.
///
/// Every ring but the leading one sits at a whole step. The leading one sits
/// at the log fraction of its own decade, so the count reads to better than
/// its magnitude — and because the position is logarithmic throughout, equal
/// ratios travel equal distances at every scale.
///
/// Rings are emitted as scaled copies of the hull ring rather than as offset
/// lines: the inset is then a fraction of the cell, so it can never exceed a
/// small cell's own width the way a fixed pixel offset does.
///
/// Band 1 is the hull itself, at scale 1.0.
library;

import 'dart:math';

/// Floor the innermost ring's scale holds at, so a cell deep enough to run out
/// of room crowds its rings rather than inverting them through the centroid.
//const double kMinHullRingScale = 0.05;

/// Fraction of a cell one whole step consumes. Tunable — the shipped value
/// lives on `MapLayerStyle` and reaches the builders through
/// `MapSceneRenderer`; this is the engine's own default.
const double kDefaultHullRingStepFraction = 0.04;

/// Bands the colour ramp spans before it saturates at the outer colour.
const int kDefaultHullRingSpanBands = 4;

/// Where [ring] sits on the colour ramp for a cell of [bands] rings: 1 at the
/// innermost ring of any cell, stepping toward 0 outward, one step per band.
///
/// Anchored at the inside rather than normalised across the cell, so the span
/// widens with the count — a one-band cell is entirely the inner colour, and
/// a deep cell's outline reaches the outer colour. Ring 0 is the cell's own
/// edge. Clamped, so a cell deeper than [spanBands] holds at the outer colour
/// instead of extrapolating past it.
double hullRingRampT({
  required int ring,
  required int bands,
  required int spanBands,
}) => (1.0 - (bands - ring) / spanBands).clamp(0.0, 1.0);

/// Rings a cell of [count] members draws: one per power of ten reached.
int hullRingBandCount(int count) =>
    count < 1 ? 0 : (log(count) / ln10).floor() + 1;

/// How far in [band] sits for [count], in whole-step units from the hull edge.
///
/// Clamped at the band's own step, so a completed ring holds its position
/// while the leading one keeps travelling inward.
double hullRingSteps({required int band, required int count}) {
  if (count < 1) return 0;
  final steps = (log(count) / ln10) - (band - 1);
  return steps.clamp(0.0, 1.0);
}

/// Scale [band]'s ring is drawn at, about the cell's centroid, where
/// [stepFraction] is how much of the cell one whole step consumes.
double hullRingScale({
  required int band,
  required int count,
  required double stepFraction,
}) {
  final double gapGrowth = 1.2;
  final steps = hullRingSteps(band: band, count: count);
  //should be 1 for a filled band
  final scale = steps * (1 - stepFraction * pow(band, gapGrowth));
  return scale;
}
