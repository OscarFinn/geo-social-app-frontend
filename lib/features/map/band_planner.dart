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
/// One instance is scoped to a single place: [throughput],
/// [firstBandServerTime], and [laterBandServerTime] describe the
/// network/server and are safe to carry across sweeps at the same place
/// ([startSweep]); [density] and the band walk describe the place itself
/// and must be dropped on a teleport ([resetDensity]).
library;

import 'dart:math';
import 'dart:developer' as dev;

import 'package:geo_social/core/models/smoothed.dart';

/// One band's measurements as ingested by [SweepStats.add], kept as raw
/// numbers rather than pre-formatted text so the fields stay queryable.
class _BandEntry {
  const _BandEntry({
    required this.rttMs,
    required this.serverTimeMs,
    required this.healthRttMs,
    required this.payloadTimeMs,
    required this.payloadBytes,
  });

  final double rttMs;
  final double serverTimeMs;
  final double healthRttMs;
  final double payloadTimeMs;
  final int payloadBytes;
}

/// Aggregate cost of one banded sweep, in units comparable against a single
/// full-disc fetch: how many bands it took, each band's own figures, and
/// the summed rtt, server, health-probe, and payload time alongside total
/// payload bytes. Only bands that reach [BandPlanner.record] — i.e. carried
/// a server-timing header — are counted; a sweep with no such band never
/// inflates the totals.
class SweepStats {
  final List<_BandEntry> _entries = [];

  int get bands => _entries.length;
  double get totalRttMs => _fold((e) => e.rttMs);
  double get totalServerTimeMs => _fold((e) => e.serverTimeMs);
  double get totalHealthRttMs => _fold((e) => e.healthRttMs);
  double get totalPayloadTimeMs => _fold((e) => e.payloadTimeMs);
  int get totalPayloadBytes =>
      _entries.fold(0, (sum, e) => sum + e.payloadBytes);

  double _fold(double Function(_BandEntry) pick) =>
      _entries.fold(0.0, (sum, e) => sum + pick(e));

  /// Feeds one band's measurements — the same figures [BandPlanner.record]
  /// receives — into the running sweep totals.
  void add({
    required double rttMs,
    required double serverTimeMs,
    required double healthRttMs,
    required double payloadTimeMs,
    required int payloadBytes,
  }) {
    _entries.add(
      _BandEntry(
        rttMs: rttMs,
        serverTimeMs: serverTimeMs,
        healthRttMs: healthRttMs,
        payloadTimeMs: payloadTimeMs,
        payloadBytes: payloadBytes,
      ),
    );
  }

  void reset() => _entries.clear();

  /// Compact multi-line report of the whole sweep: one numbered line per
  /// contributing band (in recorded order, the same figures the immediate
  /// `bandplanner-record` log prints), then the totals — band count, each
  /// timing total in seconds, total payload in KB, and the achieved
  /// end-to-end throughput (payload bytes / rtt ms, numerically KB/s). One
  /// log at sweep end tells the whole story, and the totals are the figure
  /// that weighs a banded sweep's aggregate cost against a single full-disc
  /// fetch.
  String get summary {
    final throughputKBs = totalRttMs > 0 ? totalPayloadBytes / totalRttMs : 0.0;
    final bandLines = StringBuffer();
    for (var i = 0; i < _entries.length; i++) {
      final e = _entries[i];
      bandLines.writeln(
        '  band ${i + 1}: rtt ${e.rttMs.toStringAsFixed(1)}ms  '
        'server ${e.serverTimeMs.toStringAsFixed(1)}ms  '
        'health ${e.healthRttMs.toStringAsFixed(1)}ms  '
        'payloadTime ${e.payloadTimeMs.toStringAsFixed(1)}ms  '
        '${(e.payloadBytes / 1000).toStringAsFixed(2)}KB  '
        '${(e.payloadBytes / e.payloadTimeMs).toStringAsFixed(2)}KB/s',
      );
    }
    return '''
Sweep: $bands bands
$bandLines'''
        '  totals: rtt ${(totalRttMs / 1000).toStringAsFixed(3)}s  server: ${(totalServerTimeMs / 1000).toStringAsFixed(3)}s  health: ${(totalHealthRttMs / 1000).toStringAsFixed(3)}s  payload: ${(totalPayloadTimeMs / 1000).toStringAsFixed(3)}s\n'
        '  payload: ${(totalPayloadBytes / 1000).toStringAsFixed(2)}KB  throughput: ${throughputKBs.toStringAsFixed(2)}KB/s';
  }
}

class BandPlanner {
  BandPlanner({
    this.minOuter = 80.0,
    this.maxOuter = 500.0,
    this.growthCapFactor = 2.0,
    double? coldStartOuter,
  }) : coldStartOuter = coldStartOuter ?? minOuter,
       throughput = Smoothed(0.25),
       density = Smoothed(0.3),
       firstBandServerTime = Smoothed(0.3),
       laterBandServerTime = Smoothed(0.3);

  /// Keeps a spiking rtt/serverTime prediction from collapsing the next
  /// band's budget to (or below) zero.
  static const double _minTimeBudgetMs = 50.0;

  /// Bytes transferred per ms of payload time — a network property, not
  /// tied to any one place.
  final Smoothed throughput;

  /// Bytes fetched per square metre of swept area — a place property, stale
  /// after a teleport; see [resetDensity].
  final Smoothed density;

  /// Smoothed observed server processing time for the first band of a
  /// sweep (`inner == 0`), used as the prediction for the next first
  /// band's server time. The first band bundles the far-cells section and,
  /// since sweeps land more than a minute apart, an almost-certain cold
  /// server start — costs later bands never see — so it never predicts
  /// [laterBandServerTime]'s regime and vice versa, hence the split rather
  /// than one shared estimator.
  final Smoothed firstBandServerTime;

  /// Smoothed observed server processing time for bands after the first
  /// one in a sweep (warm server, near-only payload), used as the
  /// prediction for the next later band's server time. See
  /// [firstBandServerTime] for why this is a separate estimator.
  final Smoothed laterBandServerTime;

  /// Aggregate cost totals for the sweep currently in progress; see
  /// [SweepStats]. Reset at each [startSweep] — the sweep is the comparable
  /// unit, not the planner's whole lifetime.
  final SweepStats sweepStats = SweepStats();

  double minOuter;
  double maxOuter;

  /// A band may never grow past this multiple of the previous band's area —
  /// shrinking is uncapped, so a blown budget can correct in one step.
  double growthCapFactor;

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
  /// time. [isFirstBand] routes [serverTimeMs] into [firstBandServerTime]
  /// or [laterBandServerTime] — the two never mix.
  void record({
    required double rttMs,
    required double serverTimeMs,
    required int payloadBytes,
    required double areaFetchedM2,
    required double healthRttMs,
    required bool isFirstBand,
  }) {
    final payloadTime = max(1.0, rttMs - serverTimeMs - healthRttMs);
    throughput.add(payloadBytes / payloadTime);
    dev.log(
      'rttMs: $rttMs, serverTimeMs: $serverTimeMs, healthRttMs: $healthRttMs, calculated payloadTime: ${rttMs - serverTimeMs - healthRttMs}\n'
      'Last Payload Time: $payloadTime, Last Payload Size: ${payloadBytes / 1000}KB\n'
      'Last Throughput: ${payloadBytes / payloadTime}KB/s\n'
      'Smoothed Throughput: ${throughput.value}KB/s',
      name: 'bandplanner-record',
    );
    if (areaFetchedM2 > 0) {
      density.add(payloadBytes / areaFetchedM2);
    }

    if (isFirstBand) {
      firstBandServerTime.add(serverTimeMs.toDouble());
    } else {
      laterBandServerTime.add(serverTimeMs.toDouble());
    }

    sweepStats.add(
      rttMs: rttMs,
      serverTimeMs: serverTimeMs,
      healthRttMs: healthRttMs,
      payloadTimeMs: payloadTime,
      payloadBytes: payloadBytes,
    );
    // currentOuter is the outer of the band this record() call reports on
    // (planNext set it before the fetch) — reaching maxOuter is what ends a
    // sweep, so that is the one record() call the aggregate summary is
    // logged from.
    if (currentOuter >= maxOuter) {
      dev.log(sweepStats.summary, name: 'bandplanner-sweep');
    }
  }

  /// Computes the outer radius of the next band from current estimator
  /// state, targeting [targetRttMs] for that band's fetch. [healthRttMs] is
  /// the current health-endpoint rtt, subtracted out of the time budget
  /// alongside the predicted server time. [isFirstBand] selects which
  /// server-time estimator predicts this band; per-band RTT targets (first
  /// band tight, later bands looser) stay the caller's concern — this
  /// method holds no other band-index logic of its own.
  ///
  /// Before [density] has a sample (a cold start, or right after
  /// [resetDensity]) this skips the budget formula entirely and returns
  /// [coldStartOuter], since there is nothing yet to budget from. Past that
  /// point at least one [record] has happened, so a first-band plan always
  /// finds [firstBandServerTime] populated. A later-band plan can still
  /// find [laterBandServerTime] empty — that happens exactly once, band 2
  /// of the app session's first sweep — so it falls back to
  /// [firstBandServerTime]: a real measurement from the wrong regime, it
  /// overestimates the budget once, [_minTimeBudgetMs] catches the
  /// resulting shrink, and band 2's own sample corrects
  /// [laterBandServerTime] from then on. There is deliberately no fallback
  /// the other way; if both estimators were empty here that would mean
  /// [density] had a sample with no [record] ever having run, which cannot
  /// happen.
  double planNext(
    int targetRttMs, {
    required double healthRttMs,
    required bool isFirstBand,
  }) {
    final currentDensity = density.value;

    if (currentDensity == null || currentDensity <= 0) {
      final outer = min(maxOuter, max(minOuter, coldStartOuter));
      _prevArea = pi * (outer * outer - _prevOuter * _prevOuter);
      _prevOuter = outer;
      return outer;
    }

    final predictedServerTime = isFirstBand
        ? firstBandServerTime.value!
        : laterBandServerTime.value ?? firstBandServerTime.value!;

    final timeBudget = max(
      _minTimeBudgetMs,
      targetRttMs - healthRttMs - predictedServerTime,
    );
    final byteBudget = timeBudget * throughput.value!;

    var nextArea = byteBudget / currentDensity;

    final growthCap = _prevArea;
    if (growthCap != null) {
      final maxGrowth = growthCap * growthCapFactor;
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
    sweepStats.reset();
  }

  /// Drops the place-scoped state — [density] and the band walk — for a
  /// teleport or full refetch, since both describe the place just left, not
  /// the network or server. [throughput], [firstBandServerTime], and
  /// [laterBandServerTime] carry over unchanged.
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
    firstBandServerTime.reset();
    laterBandServerTime.reset();
    _prevOuter = 0.0;
    _prevArea = null;
    sweepStats.reset();
  }
}
