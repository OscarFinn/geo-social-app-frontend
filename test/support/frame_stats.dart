/// Pure statistics helpers for summarising a series of millisecond
/// durations — frame build/raster times off `binding.addTimingsCallback`,
/// or per-iteration `Stopwatch` samples in the pipeline benchmark. Kept
/// dependency-free (no `dart:ui`) so the same functions serve both the
/// on-device perf test and the pure-Dart benchmark.
library;

/// Percentile [p] (in `[0, 100]`) of [values] via linear interpolation
/// between the two nearest ranks — e.g. p50 of an even-length list lands
/// between the two middle values rather than snapping to one of them. Does
/// not mutate [values].
double percentile(List<double> values, double p) {
  if (values.isEmpty) {
    throw ArgumentError.value(values, 'values', 'must not be empty');
  }
  if (p < 0 || p > 100) {
    throw ArgumentError.value(p, 'p', 'must be within [0, 100]');
  }
  final sorted = [...values]..sort();
  if (sorted.length == 1) return sorted.first;

  final rank = (p / 100) * (sorted.length - 1);
  final lower = rank.floor();
  final upper = rank.ceil();
  if (lower == upper) return sorted[lower];
  final frac = rank - lower;
  return sorted[lower] + (sorted[upper] - sorted[lower]) * frac;
}

/// p50/p90/p99/max of [valuesMs], computed together so callers don't re-sort
/// per percentile.
typedef FrameStatSummary = ({double p50, double p90, double p99, double max});

FrameStatSummary summarizeMs(List<double> valuesMs) => (
  p50: percentile(valuesMs, 50),
  p90: percentile(valuesMs, 90),
  p99: percentile(valuesMs, 99),
  max: valuesMs.reduce((a, b) => a > b ? a : b),
);

/// How many frames a [windowMs]-long window should have produced at
/// [refreshHz], and how far short [frameCount] fell (floored at zero — a
/// window can't miss a negative number of frames). Only meaningful when
/// something drives continuous repaints for the whole window (the perf
/// test's frame-driver widget): a blocked UI thread then shows up as frames
/// that were never produced, which per-frame durations alone can't see.
({double expectedFrames, int missedFrames}) missedFrameEstimate({
  required double windowMs,
  required int frameCount,
  double refreshHz = 60,
}) {
  final expected = windowMs * refreshHz / 1000;
  final missed = expected.round() - frameCount;
  return (expectedFrames: expected, missedFrames: missed < 0 ? 0 : missed);
}

/// Counts of frames whose span strictly exceeds one (16 ms) or two (32 ms)
/// 60 fps frame budgets — the standard "janky" / "very janky" cut points.
/// `SchedulerBinding`'s own jank heuristic uses the same `totalSpan` signal
/// (vsync to frame completion) this is meant to be called with, rather than
/// build or raster duration alone, since either can hide latency the other
/// absorbs.
({int over16ms, int over32ms}) jankCounts(List<double> totalSpanMs) => (
  over16ms: totalSpanMs.where((v) => v > 16).length,
  over32ms: totalSpanMs.where((v) => v > 32).length,
);
