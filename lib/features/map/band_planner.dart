/// Picks the outer radius of the next band in a concentric-ring map fetch
/// sweep, aiming each fetch at a caller-supplied target round-trip time.
///
/// One instance is scoped to a single sweep job (a full load or a
/// teleport/full-refetch). [throughput] and [serverTime] describe the
/// network/server and are safe to carry across jobs if an instance is
/// reused; [density] and the band walk ([resetDensity]) describe the place
/// being swept and must be dropped when the sweep restarts somewhere new.
library;

import 'dart:math';

import 'package:geo_social/core/models/smoothed.dart';

class BandPlanner {
  BandPlanner({this.minOuter = 80.0, this.maxOuter = 500.0})
    : throughput = Smoothed(0.25),
      density = Smoothed(0.3),
      serverTime = Smoothed(0.3),
      healthRtt = Smoothed(0.3) {
    healthRtt.add(_defaultHealthRttMs);
  }

  /// Until a health endpoint exists to measure it directly.
  static const double _defaultHealthRttMs = 20.0;

  /// A band may never grow past this multiple of the previous band's area —
  /// shrinking is uncapped, so a blown budget can correct in one step.
  static const double _growthCapFactor = 1.3;

  /// Keeps a spiking rtt/serverTime prediction from collapsing the next
  /// band's budget to (or below) zero.
  static const double _minTimeBudgetMs = 50.0;

  /// Bytes transferred per ms of payload time — a network property, not
  /// tied to any one place.
  final Smoothed throughput;

  /// Bytes fetched per square metre of swept area — a place property, stale
  /// after a teleport; see [resetDensity].
  final Smoothed density;

  /// Smoothed observed server processing time, used as the prediction for
  /// the next request's server time. Standing in for a future
  /// benchmark-derived curve.
  final Smoothed serverTime;

  /// Smoothed health-endpoint round-trip time. Seeded to
  /// [_defaultHealthRttMs] until opportunistic probes feed real samples via
  /// [feedHealthRttSample].
  final Smoothed healthRtt;

  double minOuter;
  double maxOuter;

  double _prevOuter = 0.0;
  double? _prevArea;

  /// Outer radius of the last band this planner produced, in metres; 0
  /// before the first call.
  double get currentOuter => _prevOuter;

  void feedHealthRttSample(double sampleMs) => healthRtt.add(sampleMs);

  /// Computes the outer radius of the next band from the just-completed
  /// band's measurements. Per-band targets (first band tight, later bands
  /// looser) are the caller's concern via [targetRttMs] — this method holds
  /// no band-index logic of its own.
  double nextOuter({
    required int rttMs,
    required int serverTimeMs,
    required int payloadBytes,
    required double areaFetchedM2,
    required int targetRttMs,
  }) {
    final health = healthRtt.value ?? _defaultHealthRttMs;

    final payloadTime = max(1.0, rttMs - serverTimeMs - health);
    throughput.add(payloadBytes / payloadTime);

    if (areaFetchedM2 > 0) {
      density.add(payloadBytes / areaFetchedM2);
    }

    serverTime.add(serverTimeMs.toDouble());
    final predictedServerTime = serverTime.value!;

    final timeBudget = max(
      _minTimeBudgetMs,
      targetRttMs - health - predictedServerTime,
    );
    final byteBudget = timeBudget * throughput.value!;

    final currentDensity = density.value;
    var nextArea = (currentDensity == null || currentDensity <= 0)
        ? 0.0
        : byteBudget / currentDensity;

    final growthCap = _prevArea;
    if (growthCap != null) {
      final maxGrowth = growthCap * _growthCapFactor;
      if (nextArea > maxGrowth) nextArea = maxGrowth;
    }

    final rawOuter = sqrt(_prevOuter * _prevOuter + nextArea / pi);
    final outer = min(maxOuter, max(minOuter, rawOuter));

    _prevArea = nextArea;
    _prevOuter = outer;

    return outer;
  }

  /// Drops the place-scoped state — [density] and the band walk — for a
  /// teleport or full refetch, since both describe the place just left, not
  /// the network or server. [throughput], [serverTime] and [healthRtt]
  /// carry over unchanged.
  void resetDensity() {
    density.reset();
    _prevOuter = 0.0;
    _prevArea = null;
  }

  /// Clears every stat back to construction-time defaults, as if this
  /// instance were freshly created. The planner is scoped per-job, so
  /// normally a new job just gets a new instance; this exists for callers
  /// that reuse one instance across jobs instead.
  void reset() {
    throughput.reset();
    density.reset();
    serverTime.reset();
    healthRtt.reset();
    healthRtt.add(_defaultHealthRttMs);
    _prevOuter = 0.0;
    _prevArea = null;
  }
}
