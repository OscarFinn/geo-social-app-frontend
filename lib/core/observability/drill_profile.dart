/// Numeric per-drill instrumentation: how long a cluster drill takes to get
/// from opening to having its subdivided clusters on screen. Kept apart from
/// `settle_profile.dart` because a drill trip is not a camera-idle settle —
/// it opens on a panel push and can straddle several settles.
library;

import 'dart:convert';

import 'package:flutter/foundation.dart' show debugPrint;

/// Enable via `--dart-define=DRILL_PROFILING=true`. Seeds [DrillProfiler]'s
/// default `enabled` only — call sites check [DrillProfiler.enabled] on the
/// shared [drillProfiler] instance, so a test can force instrumentation on
/// without the compile-time define.
const kDrillProfiling = bool.fromEnvironment('DRILL_PROFILING');

/// Trips kept before the oldest is dropped from [DrillProfiler.records].
/// Tunable.
const kDefaultMaxDrillHistory = 128;

/// One cluster drill's timings, from the drill becoming desired to its
/// clusters reaching state. Every duration is milliseconds on one stopwatch
/// started at open, so they read as a single timeline rather than as
/// independent spans.
class DrillTripSample {
  const DrillTripSample({
    required this.index,
    required this.startedAtEpochMs,
    required this.memberCount,
    required this.scopeRows,
    required this.queueWaitMs,
    required this.idMapMs,
    required this.idMapEntries,
    required this.resolveRowsMs,
    required this.resolveLoopMs,
    required this.radiusMs,
    required this.radiusWalkMs,
    required this.dispatchMs,
    required this.workerMs,
    required this.workerComputeMs,
    required this.projectTreeMs,
    required this.sortMs,
    required this.greedyMs,
    required this.readyMs,
    required this.clustersOut,
    required this.memoHit,
  });

  /// Sequence number in trip order, starting at 0 for the run.
  final int index;

  /// Wall clock at trip open.
  final int startedAtEpochMs;

  /// Members named by the drilled scope, before any filter intersection.
  final int memberCount;

  /// Rows the drill actually swept, after intersecting the active filter.
  /// Null when the trip never dispatched (a memo hit).
  final int? scopeRows;

  /// Open to the dispatch path starting — the drill sitting behind a worker
  /// call already in flight, since only one runs at a time.
  final double? queueWaitMs;

  /// Building the id-to-row index over the whole resident point set. Zero
  /// when a prior drill's index was still valid; the cost lands on the first
  /// drill after any point-set change.
  final double? idMapMs;

  /// Entries the id-to-row index was built over, i.e. the whole resident
  /// point set. Null when no build happened.
  final int? idMapEntries;

  /// Looking the scope's member ids up in the index, intersecting the active
  /// filter, and sorting — [idMapMs] excluded. Derived from stamps taken
  /// either side of the resolve call.
  final double? resolveRowsMs;

  /// [resolveRowsMs] again, but timed at the call site.
  final double? resolveLoopMs;

  /// The subdivision-radius pass over the resolved rows. Derived from stamps
  /// taken either side of the call.
  final double? radiusMs;

  /// [radiusMs] again, but timed at the call site.
  final double? radiusWalkMs;

  /// Open to request sent, the four phases above plus request construction.
  /// Null on a memo hit.
  final double? dispatchMs;

  /// Request sent to reply received — the isolate round trip, transport
  /// included. Null on a memo hit.
  final double? workerMs;

  /// Clustering time the worker reported for itself, its three phases summed.
  /// [workerMs] minus this is transport plus isolate scheduling, which no
  /// faster algorithm can reach.
  final double? workerComputeMs;

  /// Building the projected kd-tree. Zero on the worker's index cache hit.
  final double? projectTreeMs;

  /// Ranking rows for the greedy sweep. Zero on the worker's rank cache hit.
  final double? sortMs;

  /// The greedy pass — site selection plus nearest-site assignment. Never
  /// cached, so it is the one phase every request pays in full.
  final double? greedyMs;

  /// Open to the new cluster list reaching state — the number the drill
  /// camera's sequencing hangs on. Whatever it exceeds [dispatchMs] plus
  /// [workerMs] by is materialize plus the state write.
  final double readyMs;

  final int clustersOut;

  /// Whether the clusters came from the memo rather than the worker, which
  /// makes the trip instant and leaves the dispatch/worker fields null.
  final bool memoHit;

  Map<String, Object?> toJson() => {
    'index': index,
    'startedAtEpochMs': startedAtEpochMs,
    'memberCount': memberCount,
    'scopeRows': scopeRows,
    'queueWaitMs': queueWaitMs,
    'idMapMs': idMapMs,
    'idMapEntries': idMapEntries,
    'resolveRowsMs': resolveRowsMs,
    'resolveLoopMs': resolveLoopMs,
    'radiusMs': radiusMs,
    'radiusWalkMs': radiusWalkMs,
    'dispatchMs': dispatchMs,
    'workerMs': workerMs,
    'workerComputeMs': workerComputeMs,
    'projectTreeMs': projectTreeMs,
    'sortMs': sortMs,
    'greedyMs': greedyMs,
    'readyMs': readyMs,
    'clustersOut': clustersOut,
    'memoHit': memoHit,
  };
}

/// Mutable counterpart to [DrillTripSample] while its trip is still open.
class _TripAccumulator {
  _TripAccumulator(this.index, {required this.memberCount})
    : startedAtEpochMs = DateTime.now().millisecondsSinceEpoch,
      _stopwatch = Stopwatch()..start();

  final int index;
  final int memberCount;
  final int startedAtEpochMs;

  /// The one clock every duration on this trip is read off.
  final Stopwatch _stopwatch;
  double get elapsedMs => _stopwatch.elapsedMicroseconds / 1000;

  int? scopeRows;
  double? workerMs;
  double? projectTreeMs;
  double? sortMs;
  double? greedyMs;

  /// Elapsed at each dispatch-phase boundary, so the phases are differences
  /// on one clock rather than separate stopwatches that could drift apart.
  double? queueWaitMs;
  double? rowsResolvedAtMs;
  double? dispatchMs;

  /// Zero rather than null once dispatch runs: a drill that reused a valid
  /// index genuinely spent no time building one, which is the distinction
  /// the field exists to show.
  double idMapMs = 0.0;
  int? idMapEntries;

  /// Call-site timings for the resolve loop and the radius walk.
  double? resolveLoopMs;
  double? radiusWalkMs;

  DrillTripSample toSample({required int clustersOut, required bool memoHit}) {
    final queueWait = queueWaitMs;
    final rowsResolvedAt = rowsResolvedAtMs;
    final dispatch = dispatchMs;
    return DrillTripSample(
      index: index,
      startedAtEpochMs: startedAtEpochMs,
      memberCount: memberCount,
      scopeRows: scopeRows,
      queueWaitMs: queueWait,
      idMapMs: queueWait == null ? null : idMapMs,
      idMapEntries: idMapEntries,
      resolveRowsMs: queueWait == null || rowsResolvedAt == null
          ? null
          : rowsResolvedAt - queueWait - idMapMs,
      resolveLoopMs: resolveLoopMs,
      radiusMs: rowsResolvedAt == null || dispatch == null
          ? null
          : dispatch - rowsResolvedAt,
      radiusWalkMs: radiusWalkMs,
      dispatchMs: dispatch,
      workerMs: workerMs,
      workerComputeMs: greedyMs == null
          ? null
          : projectTreeMs! + sortMs! + greedyMs!,
      projectTreeMs: projectTreeMs,
      sortMs: sortMs,
      greedyMs: greedyMs,
      readyMs: elapsedMs,
      clustersOut: clustersOut,
      memoHit: memoHit,
    );
  }
}

/// Per-drill recorder. [beginTrip] opens a trip when a drill scope becomes
/// desired; [recordDispatch]/[recordReply] stamp the worker round trip;
/// [completeTrip] closes it with the clusters that reached state. Every
/// method no-ops when [enabled] is false, so call sites need no guard of
/// their own.
class DrillProfiler {
  DrillProfiler({
    this.enabled = kDrillProfiling,
    this.maxHistory = kDefaultMaxDrillHistory,
  });

  final bool enabled;
  final int maxHistory;

  /// Log line prefix a driver script greps for — mirrors this codebase's
  /// other profiling markers (`[PROFILING]`, `[SETTLE_PROFILE]`).
  static const logPrefix = '[DRILL_PROFILE]';

  /// Called from [completeTrip] with each closed trip, after the log line
  /// prints — the file channel's attach point (see `drill_log_file.dart`).
  void Function(DrillTripSample)? onTripClosed;

  final _history = <DrillTripSample>[];
  _TripAccumulator? _current;
  int _nextIndex = 0;

  /// Every closed trip, oldest first.
  List<DrillTripSample> get records => List.unmodifiable(_history);

  /// Opens a trip. A trip already open is dropped rather than closed: the
  /// drill it was measuring was superseded before it landed, so its timings
  /// describe nothing that reached the screen.
  void beginTrip({required int memberCount}) {
    if (!enabled) return;
    _current = _TripAccumulator(_nextIndex++, memberCount: memberCount);
  }

  /// Stamps the dispatch path starting, closing the queue wait. Ignored with
  /// no trip open, which is every non-drill dispatch.
  void beginDispatch() {
    final current = _dispatchable();
    if (current == null) return;
    current.queueWaitMs = current.elapsedMs;
  }

  /// Records an id-to-row index build. Not called at all when a prior drill's
  /// index was still valid, which is what leaves [DrillTripSample.idMapMs] at
  /// zero.
  void recordIdMapBuild({required double durationMs, required int entries}) {
    final current = _dispatchable();
    if (current == null) return;
    current.idMapMs = durationMs;
    current.idMapEntries = entries;
  }

  /// Stamps the scope's rows being resolved, closing the resolve phase.
  void recordRowsResolved() {
    final current = _dispatchable();
    if (current == null) return;
    current.rowsResolvedAtMs = current.elapsedMs;
  }

  /// Records the resolve loop's wall time, measured at its call site.
  void recordRowsResolveLoop({required double durationMs}) {
    final current = _dispatchable();
    if (current == null) return;
    current.resolveLoopMs = durationMs;
  }

  /// Records the radius walk's wall time, measured at its call site.
  void recordRadiusWalk({required double durationMs}) {
    final current = _dispatchable();
    if (current == null) return;
    current.radiusWalkMs = durationMs;
  }

  /// Stamps the request leaving for the worker, closing the dispatch path.
  void recordDispatch({required int scopeRows}) {
    final current = _dispatchable();
    if (current == null) return;
    current.scopeRows = scopeRows;
    current.dispatchMs = current.elapsedMs;
  }

  /// Stamps the reply landing, with the worker's own per-phase costs. Ignored
  /// unless this trip dispatched and hasn't already been replied to, so
  /// neither a reply for some earlier request nor a second reply can be
  /// attributed to it.
  void recordReply({
    required double projectTreeMs,
    required double sortMs,
    required double greedyMs,
  }) {
    if (!enabled) return;
    final current = _current;
    final dispatchMs = current?.dispatchMs;
    if (current == null || dispatchMs == null) return;
    if (current.workerMs != null) return;
    current.workerMs = current.elapsedMs - dispatchMs;
    current.projectTreeMs = projectTreeMs;
    current.sortMs = sortMs;
    current.greedyMs = greedyMs;
  }

  /// The open trip, or null when there is none or it has already dispatched.
  /// A drill's key can be re-sent by the coalescing drain; letting that
  /// restamp the dispatch clock would measure the round trip from a send the
  /// landed reply didn't come from.
  _TripAccumulator? _dispatchable() {
    if (!enabled) return null;
    final current = _current;
    if (current == null || current.dispatchMs != null) return null;
    return current;
  }

  /// Closes the open trip with the clusters that reached state, printing it
  /// and handing it to [onTripClosed].
  void completeTrip({required int clustersOut, required bool memoHit}) {
    if (!enabled) return;
    final current = _current;
    if (current == null) return;
    _current = null;

    final sample = current.toSample(clustersOut: clustersOut, memoHit: memoHit);
    _history.add(sample);
    if (_history.length > maxHistory) _history.removeAt(0);
    debugPrint('$logPrefix ${jsonEncode(sample.toJson())}');
    onTripClosed?.call(sample);
  }

  /// Drops the open trip without recording it — the drill closed before its
  /// clusters landed, so there is no trip to time.
  void abandonTrip() {
    if (!enabled) return;
    _current = null;
  }

  /// Prints one `[DRILL_PROFILE] <json>` line per recorded trip — the call a
  /// driver script makes at the end of a run.
  void dump() {
    if (!enabled) return;
    for (final sample in _history) {
      debugPrint('$logPrefix ${jsonEncode(sample.toJson())}');
    }
  }

  /// Clears every recorded trip and restarts indexing from zero — tests use
  /// this between scenarios rather than constructing a fresh instance.
  void reset() {
    _history.clear();
    _current = null;
    _nextIndex = 0;
  }
}

/// Shared instance every instrumented call site feeds. Deliberately mutable,
/// like `settleProfiler`: a test swaps in its own `DrillProfiler(enabled:
/// true)` for call sites it can't inject one into, then restores it.
DrillProfiler drillProfiler = DrillProfiler();
