/// Picks the outer radius of the next band in a concentric-ring map fetch
/// sweep, aiming each fetch at a caller-supplied target round-trip time.
///
/// [record] ingests one band's measurements into the estimators; [planNext]
/// reads current estimator state to size the next band — the two are
/// separate so a sweep can ask "what's next?" before a fetch has happened
/// (the very first band of a sweep) as well as after one lands. Both take
/// the current health-endpoint rtt as a parameter rather than owning it
/// themselves — see `core/network/health.dart` — since it is a property of
/// the network, not of this place's band walk.
///
/// One instance is scoped to a single place: [throughput] and [serverTime]
/// describe the network/server and are safe to carry across sweeps at the
/// same place ([startSweep]); [density] and the band walk describe the
/// place itself and must be dropped on a teleport ([resetDensity]).
library;

import 'dart:math';
import 'dart:developer' as dev;

import 'package:geo_social/core/models/smoothed.dart';

class BandPlanner {
  BandPlanner({
    this.minOuter = 80.0,
    this.maxOuter = 500.0,
    double? coldStartOuter,
  }) : coldStartOuter = coldStartOuter ?? minOuter,
       throughput = Smoothed(0.25),
       density = Smoothed(0.3),
       serverTime = Smoothed(0.3);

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

  double minOuter;
  double maxOuter;

  /// [planNext]'s answer before [density] has a single sample to budget
  /// from — an optimistic guess rather than the shrink-to-[minOuter]
  /// fallback a missing estimator would otherwise produce. Defaults to
  /// [maxOuter] (production: try the whole disc in one call); a dense test
  /// rig can lower it to force banding deterministically.
  double coldStartOuter;

  double _prevOuter = 0.0;
  double? _prevArea;

  /// Outer radius of the last band this planner produced, in metres; 0
  /// before the first call.
  double get currentOuter => _prevOuter;

  /// Feeds one just-completed band's measurements into the estimators.
  /// Does not itself decide a radius — see [planNext]. [healthRttMs] is the
  /// current health-endpoint rtt (from `networkHealthProvider`), subtracted
  /// out of [rttMs] alongside [serverTimeMs] to isolate payload transfer
  /// time.
  void record({
    required int rttMs,
    required int serverTimeMs,
    required int payloadBytes,
    required double areaFetchedM2,
    required double healthRttMs,
  }) {
    final payloadTime = max(1.0, rttMs - serverTimeMs - healthRttMs);
    throughput.add(payloadBytes / payloadTime);
    dev.log('''
    rttMs: $rttMs, serverTimeMs: $serverTimeMs, healthRttMs: $healthRttMs, calculated payloadTime: ${rttMs - serverTimeMs - healthRttMs}
    Last Payload Time: $payloadTime, Last Payload Size: ${payloadBytes / 1000}KB
    Last Throughput: ${payloadBytes / payloadTime}KB/s
    Smoothed Throughput: ${throughput.value}KB/s
    ''', name: 'bandplanner-record');
    if (areaFetchedM2 > 0) {
      density.add(payloadBytes / areaFetchedM2);
    }

    serverTime.add(serverTimeMs.toDouble());
  }

  /// Computes the outer radius of the next band from current estimator
  /// state, targeting [targetRttMs] for that band's fetch. [healthRttMs] is
  /// the current health-endpoint rtt, subtracted out of the time budget
  /// alongside the predicted server time. Per-band targets (first band
  /// tight, later bands looser) are the caller's concern — this method
  /// holds no band-index logic of its own.
  ///
  /// Before [density] has a sample (a cold start, or right after
  /// [resetDensity]) this skips the budget formula entirely and returns
  /// [coldStartOuter], since there is nothing yet to budget from.
  double planNext(int targetRttMs, {required double healthRttMs}) {
    final currentDensity = density.value;

    if (currentDensity == null || currentDensity <= 0) {
      final outer = min(maxOuter, max(minOuter, coldStartOuter));
      _prevArea = pi * (outer * outer - _prevOuter * _prevOuter);
      _prevOuter = outer;
      return outer;
    }

    final predictedServerTime = serverTime.value!;

    final timeBudget = max(
      _minTimeBudgetMs,
      targetRttMs - healthRttMs - predictedServerTime,
    );
    final byteBudget = timeBudget * throughput.value!;

    var nextArea = byteBudget / currentDensity;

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

  /// Restarts the band walk ([currentOuter] and the growth-cap area) for a
  /// new sweep at the same place. Every estimator — including [density] —
  /// survives, since they all still describe this location and network.
  /// Call at the start of every sweep; call [resetDensity] as well first
  /// when the sweep is also a teleport to a different place.
  void startSweep() {
    _prevOuter = 0.0;
    _prevArea = null;
  }

  /// Drops the place-scoped state — [density] and the band walk — for a
  /// teleport or full refetch, since both describe the place just left, not
  /// the network or server. [throughput] and [serverTime] carry over
  /// unchanged.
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
    _prevOuter = 0.0;
    _prevArea = null;
  }
}
