/// Numeric per-settle instrumentation — the counterpart to `span()`
/// (`instrumentation.dart`) for a headless `flutter drive` run, which cannot
/// read a DevTools Timeline back off a log. A "settle" is one camera-idle
/// pass: recluster, rebuild the map scene, republish geojson sources. Every
/// duration/count/payload/frame sample any of that work produces is fed in
/// from wherever it actually runs, via [settleProfiler], and read back with
/// [SettleProfiler.records] or [SettleProfiler.dump].
library;

import 'dart:convert';

import 'package:flutter/foundation.dart' show debugPrint;

/// Enable via `--dart-define=SETTLE_PROFILING=true`. Seeds [SettleProfiler]'s
/// default `enabled` only — call sites (and [SettleProfiler] itself) check
/// [SettleProfiler.enabled] on the shared [settleProfiler] instance rather
/// than this constant, so a test can force instrumentation on
/// (`SettleProfiler(enabled: true)`) without the compile-time define.
const kSettleProfiling = bool.fromEnvironment('SETTLE_PROFILING');

/// Settles kept before the oldest is dropped from [SettleProfiler.records].
/// Tunable.
const kDefaultMaxSettleHistory = 256;

/// Samples kept per list within one settle before the oldest is dropped —
/// bounds a settle that never closes (camera never idles again) rather than
/// growing it without limit. Tunable.
const kDefaultMaxSamplesPerSettle = 4096;

/// What one projections publish did to the marker overlay's painted pair:
/// [stepped] — its source matched the model just handed down, so the painted
/// model moved forward; [tracked] — its source matched the model already
/// painted, so positions refreshed under the same entries; [dropped] —
/// matched neither, so nothing on screen moved. [dropped] is the frozen
/// frame the mint counters are read against.
enum ProjectionPairing { stepped, tracked, dropped }

// ── Per-call samples ─────────────────────────────────────────────────────────

/// One `materializeClusters` call within a settle. [memoHit] distinguishes a
/// cached-rows rematerialize (`ClustersNotifier.build`'s memo path) from a
/// fresh worker reply — the split the "memo hits re-pay the full O(N)
/// materialize cost" finding turns on.
class MaterializeSample {
  const MaterializeSample({
    required this.pointsIn,
    required this.clustersOut,
    required this.durationMs,
    required this.memoHit,
  });

  final int pointsIn;
  final int clustersOut;
  final double durationMs;
  final bool memoHit;

  Map<String, Object?> toJson() => {
    'pointsIn': pointsIn,
    'clustersOut': clustersOut,
    'durationMs': durationMs,
    'memoHit': memoHit,
  };
}

/// One `mapSceneProvider` rebuild: the sort over the full disc and the
/// viewport cull, timed as a single span since nothing meaningful separates
/// them in the source.
class SceneRebuildSample {
  const SceneRebuildSample({
    required this.sortCullMs,
    required this.clustersBeforeCull,
    required this.clustersAfterCull,
  });

  final double sortCullMs;
  final int clustersBeforeCull;
  final int clustersAfterCull;

  Map<String, Object?> toJson() => {
    'sortCullMs': sortCullMs,
    'clustersBeforeCull': clustersBeforeCull,
    'clustersAfterCull': clustersAfterCull,
  };
}

/// One source's feature-map construction inside `MapSceneRenderer._send` —
/// the list comprehension plus `featureCollection` wrap, before the sink ever
/// sees the result.
class FeatureBuildSample {
  const FeatureBuildSample({required this.sourceId, required this.durationMs});

  final String sourceId;
  final double durationMs;

  Map<String, Object?> toJson() => {
    'sourceId': sourceId,
    'durationMs': durationMs,
  };
}

/// One `setGeoJson` call as seen from the sink. [encodeMs] is a measurement-
/// only re-encode: the plugin's own `setGeoJsonSource` re-encodes its own
/// copy internally rather than taking pre-encoded bytes, so this is an
/// estimate of that cost rather than the exact call it pays, kept apart from
/// [channelAwaitMs] — the platform round-trip the doc calls out as the fork
/// every other decision hangs off — so it's visible on its own.
class SourcePublishSample {
  const SourcePublishSample({
    required this.sourceId,
    required this.encodeMs,
    required this.channelAwaitMs,
    required this.bytes,
    required this.featureCount,
  });

  final String sourceId;
  final double encodeMs;
  final double channelAwaitMs;
  final int bytes;
  final int featureCount;

  Map<String, Object?> toJson() => {
    'sourceId': sourceId,
    'encodeMs': encodeMs,
    'channelAwaitMs': channelAwaitMs,
    'bytes': bytes,
    'featureCount': featureCount,
  };
}

/// One frame's build/raster split off `SchedulerBinding.addTimingsCallback`,
/// attributed to whichever settle was open when it landed. Kept separate
/// because raster-thread cost is invisible to a Dart-side stopwatch. [atMs]
/// is elapsed time since the settle opened, on the settle's own stopwatch —
/// the common clock [PairingSample.atMs] shares, so frame cadence can be
/// read against projection-pairing cadence.
class FrameSample {
  const FrameSample({
    required this.buildMs,
    required this.rasterMs,
    required this.atMs,
  });

  final double buildMs;
  final double rasterMs;
  final int atMs;

  Map<String, Object?> toJson() => {
    'buildMs': buildMs,
    'rasterMs': rasterMs,
    'atMs': atMs,
  };
}

/// One `recordProjectionPairing` call's outcome, stamped with elapsed time
/// since the settle opened on the same stopwatch [FrameSample.atMs] uses —
/// together the two answer whether projection publishes arrive stale, late,
/// or stop arriving relative to frames. Full record only; the unbounded
/// `pairingStepped`/`pairingTracked`/`pairingDropped` counters on
/// [SettleRecord] are the ones [SettleRecord.summary] reads, so a settle
/// that overflows this list still counts correctly.
class PairingSample {
  const PairingSample({required this.outcome, required this.atMs});

  final ProjectionPairing outcome;
  final int atMs;

  Map<String, Object?> toJson() => {'outcome': outcome.name, 'atMs': atMs};
}

// ── Aggregates ───────────────────────────────────────────────────────────────

/// One settle's samples folded to scalars — see [SettleRecord.summary].
/// Durations are totals over the settle; [maxPointsIn] is the largest single
/// materialize input, which is the figure the "O(N) work for O(C) markers"
/// finding is read against.
typedef SettleSummary = ({
  int index,
  int? sincePrevSettleMs,
  double? zoom,
  int materializeCount,
  int materializeMemoHits,
  double materializeMs,
  int maxPointsIn,
  int clustersOut,
  int sceneRebuilds,
  double sortCullMs,
  int clustersBeforeCull,
  int clustersAfterCull,
  double featureBuildMs,
  int publishes,
  double encodeMs,
  double channelAwaitMs,
  int publishBytes,
  int publishFeatures,
  int compositionsStarted,
  int compositionsCompleted,
  double compositionMs,
  int pngEncodes,
  double pngEncodeMs,
  int thumbnailFetches,
  int frames,
  int modelMints,
  int modelMintsUnchanged,
  int pairingStepped,
  int pairingTracked,
  int pairingDropped,
});

/// A record has no `toJson` of its own, and this shape is what the per-settle
/// log line carries — see [SettleProfiler.beginSettle].
extension SettleSummaryJson on SettleSummary {
  Map<String, Object?> toJson() => {
    'index': index,
    'sincePrevSettleMs': sincePrevSettleMs,
    'zoom': zoom,
    'materializeCount': materializeCount,
    'materializeMemoHits': materializeMemoHits,
    'materializeMs': materializeMs,
    'maxPointsIn': maxPointsIn,
    'clustersOut': clustersOut,
    'sceneRebuilds': sceneRebuilds,
    'sortCullMs': sortCullMs,
    'clustersBeforeCull': clustersBeforeCull,
    'clustersAfterCull': clustersAfterCull,
    'featureBuildMs': featureBuildMs,
    'publishes': publishes,
    'encodeMs': encodeMs,
    'channelAwaitMs': channelAwaitMs,
    'publishBytes': publishBytes,
    'publishFeatures': publishFeatures,
    'compositionsStarted': compositionsStarted,
    'compositionsCompleted': compositionsCompleted,
    'compositionMs': compositionMs,
    'pngEncodes': pngEncodes,
    'pngEncodeMs': pngEncodeMs,
    'thumbnailFetches': thumbnailFetches,
    'frames': frames,
    'modelMints': modelMints,
    'modelMintsUnchanged': modelMintsUnchanged,
    'pairingStepped': pairingStepped,
    'pairingTracked': pairingTracked,
    'pairingDropped': pairingDropped,
  };
}

/// One source's publish cost across every republish in a settle — see
/// [SettleRecord.sourceTotals].
typedef SourceTotals = ({
  String sourceId,
  int publishes,
  double encodeMs,
  double channelAwaitMs,
  int bytes,
  int featureCount,
});

// ── SettleRecord ─────────────────────────────────────────────────────────────

/// One camera-idle-driven settle's accumulated numeric record — every sample
/// gathered between one [SettleProfiler.beginSettle] call and the next.
class SettleRecord {
  const SettleRecord({
    required this.index,
    required this.startedAtEpochMs,
    required this.sincePrevSettleMs,
    required this.zoom,
    required this.materializeSamples,
    required this.sceneRebuildSamples,
    required this.featureBuildSamples,
    required this.sourcePublishSamples,
    required this.compositionsStarted,
    required this.compositionMs,
    required this.pngEncodeMs,
    required this.thumbnailFetches,
    required this.frames,
    required this.modelMints,
    required this.modelMintsUnchanged,
    required this.pairingStepped,
    required this.pairingTracked,
    required this.pairingDropped,
    required this.pairingSamples,
  });

  /// Sequence number in settle order, starting at 0 for the run.
  final int index;

  /// Wall clock at settle open.
  final int startedAtEpochMs;

  /// Gap to the previous settle's open, on the same wall clock; null for
  /// the run's first settle.
  final int? sincePrevSettleMs;

  /// Camera zoom at settle open, from whoever called
  /// [SettleProfiler.beginSettle] with it; null for an implicitly opened
  /// settle (samples arriving before any explicit call), which has no pose
  /// to read a zoom off.
  final double? zoom;

  final List<MaterializeSample> materializeSamples;
  final List<SceneRebuildSample> sceneRebuildSamples;
  final List<FeatureBuildSample> featureBuildSamples;
  final List<SourcePublishSample> sourcePublishSamples;

  /// Every `_compose` call attempted, regardless of whether it completed —
  /// [compositionMs] alone would undercount a post whose inputs changed
  /// before its composition landed.
  final int compositionsStarted;
  final List<double> compositionMs;
  final List<double> pngEncodeMs;
  final int thumbnailFetches;
  final List<FrameSample> frames;

  /// Every fresh marker overlay model built in this settle, and how many of
  /// those carried a marker list identical to the one they replaced —
  /// [modelMintsUnchanged] is pure identity churn, minting a new points
  /// buffer that unpairs every publish in flight for no content change at
  /// all.
  final int modelMints;
  final int modelMintsUnchanged;

  /// Each [ProjectionPairing] outcome's count — read against
  /// [modelMintsUnchanged], since a churned mint is what turns a publish that
  /// would have stepped into one that drops.
  final int pairingStepped;
  final int pairingTracked;
  final int pairingDropped;

  /// Each pairing call's outcome and elapsed time on the settle's stopwatch
  /// — see [PairingSample]. Bounded like the other sample lists; the counts
  /// above are the ones a settle that overflows this can still trust.
  final List<PairingSample> pairingSamples;

  int get materializeInvocations => materializeSamples.length;
  int get sceneRebuilds => sceneRebuildSamples.length;
  int get pngEncodes => pngEncodeMs.length;

  /// Every sample in this settle folded to scalars. A device log line can
  /// only carry this shape — the raw sample lists serialise to several KB
  /// per settle, past the length an Android log line survives intact.
  ///
  /// Cull and cluster counts come from the settle's *last* rebuild rather
  /// than an average: a settle's earlier rebuilds run against half-arrived
  /// state, so the last one is the only one describing what the frame
  /// actually ended up drawing.
  SettleSummary get summary {
    var materializeMs = 0.0;
    var memoHits = 0;
    var maxPointsIn = 0;
    for (final sample in materializeSamples) {
      materializeMs += sample.durationMs;
      if (sample.memoHit) memoHits++;
      if (sample.pointsIn > maxPointsIn) maxPointsIn = sample.pointsIn;
    }

    var sortCullMs = 0.0;
    for (final sample in sceneRebuildSamples) {
      sortCullMs += sample.sortCullMs;
    }

    var featureBuildMs = 0.0;
    for (final sample in featureBuildSamples) {
      featureBuildMs += sample.durationMs;
    }

    var encodeMs = 0.0;
    var channelAwaitMs = 0.0;
    var publishBytes = 0;
    var publishFeatures = 0;
    for (final sample in sourcePublishSamples) {
      encodeMs += sample.encodeMs;
      channelAwaitMs += sample.channelAwaitMs;
      publishBytes += sample.bytes;
      publishFeatures += sample.featureCount;
    }

    return (
      index: index,
      sincePrevSettleMs: sincePrevSettleMs,
      zoom: zoom,
      materializeCount: materializeSamples.length,
      materializeMemoHits: memoHits,
      materializeMs: materializeMs,
      maxPointsIn: maxPointsIn,
      clustersOut: materializeSamples.isEmpty
          ? 0
          : materializeSamples.last.clustersOut,
      sceneRebuilds: sceneRebuildSamples.length,
      sortCullMs: sortCullMs,
      clustersBeforeCull: sceneRebuildSamples.isEmpty
          ? 0
          : sceneRebuildSamples.last.clustersBeforeCull,
      clustersAfterCull: sceneRebuildSamples.isEmpty
          ? 0
          : sceneRebuildSamples.last.clustersAfterCull,
      featureBuildMs: featureBuildMs,
      publishes: sourcePublishSamples.length,
      encodeMs: encodeMs,
      channelAwaitMs: channelAwaitMs,
      publishBytes: publishBytes,
      publishFeatures: publishFeatures,
      compositionsStarted: compositionsStarted,
      compositionsCompleted: compositionMs.length,
      compositionMs: compositionMs.fold(0.0, (a, b) => a + b),
      pngEncodes: pngEncodeMs.length,
      pngEncodeMs: pngEncodeMs.fold(0.0, (a, b) => a + b),
      thumbnailFetches: thumbnailFetches,
      frames: frames.length,
      modelMints: modelMints,
      modelMintsUnchanged: modelMintsUnchanged,
      pairingStepped: pairingStepped,
      pairingTracked: pairingTracked,
      pairingDropped: pairingDropped,
    );
  }

  /// Publish cost per source, each source's republishes within this settle
  /// folded together, heaviest payload first — which source dominates a
  /// settle's bridge traffic is the question this answers.
  List<SourceTotals> get sourceTotals {
    final byId = <String, SourceTotals>{};
    for (final sample in sourcePublishSamples) {
      final prior = byId[sample.sourceId];
      byId[sample.sourceId] = (
        sourceId: sample.sourceId,
        publishes: (prior?.publishes ?? 0) + 1,
        encodeMs: (prior?.encodeMs ?? 0) + sample.encodeMs,
        channelAwaitMs: (prior?.channelAwaitMs ?? 0) + sample.channelAwaitMs,
        bytes: (prior?.bytes ?? 0) + sample.bytes,
        featureCount: (prior?.featureCount ?? 0) + sample.featureCount,
      );
    }
    final totals = byId.values.toList();
    totals.sort((a, b) => b.bytes.compareTo(a.bytes));
    return totals;
  }

  Map<String, Object?> toJson() => {
    'index': index,
    'startedAtEpochMs': startedAtEpochMs,
    'sincePrevSettleMs': sincePrevSettleMs,
    'zoom': zoom,
    'materialize': [for (final m in materializeSamples) m.toJson()],
    'materializeInvocations': materializeInvocations,
    'sceneRebuild': [for (final s in sceneRebuildSamples) s.toJson()],
    'sceneRebuilds': sceneRebuilds,
    'featureBuild': [for (final f in featureBuildSamples) f.toJson()],
    'sourcePublish': [for (final s in sourcePublishSamples) s.toJson()],
    'compositionsStarted': compositionsStarted,
    'compositionMs': compositionMs,
    'pngEncodeMs': pngEncodeMs,
    'pngEncodes': pngEncodes,
    'thumbnailFetches': thumbnailFetches,
    'frames': [for (final f in frames) f.toJson()],
    'modelMints': modelMints,
    'modelMintsUnchanged': modelMintsUnchanged,
    'pairingStepped': pairingStepped,
    'pairingTracked': pairingTracked,
    'pairingDropped': pairingDropped,
    'pairing': [for (final p in pairingSamples) p.toJson()],
  };
}

/// Mutable counterpart to [SettleRecord] while its settle is still open —
/// [toRecord] freezes it into the immutable, JSON-able shape callers read.
class _SettleAccumulator {
  _SettleAccumulator(
    this.index, {
    required this.startedAtEpochMs,
    required this.sincePrevSettleMs,
    required this.zoom,
  }) : _stopwatch = Stopwatch()..start();

  final int index;
  final int startedAtEpochMs;
  final int? sincePrevSettleMs;
  final double? zoom;

  /// Common clock [FrameSample.atMs] and [PairingSample.atMs] are both
  /// stamped from — started here, at settle open.
  final Stopwatch _stopwatch;
  int get elapsedMs => _stopwatch.elapsedMilliseconds;

  final materialize = <MaterializeSample>[];
  final sceneRebuild = <SceneRebuildSample>[];
  final featureBuild = <FeatureBuildSample>[];
  final sourcePublish = <SourcePublishSample>[];
  int compositionsStarted = 0;
  final compositionMs = <double>[];
  final pngEncodeMs = <double>[];
  int thumbnailFetches = 0;
  final frames = <FrameSample>[];
  int modelMints = 0;
  int modelMintsUnchanged = 0;
  int pairingStepped = 0;
  int pairingTracked = 0;
  int pairingDropped = 0;
  final pairing = <PairingSample>[];

  SettleRecord toRecord() => SettleRecord(
    index: index,
    startedAtEpochMs: startedAtEpochMs,
    sincePrevSettleMs: sincePrevSettleMs,
    zoom: zoom,
    materializeSamples: List.unmodifiable(materialize),
    sceneRebuildSamples: List.unmodifiable(sceneRebuild),
    featureBuildSamples: List.unmodifiable(featureBuild),
    sourcePublishSamples: List.unmodifiable(sourcePublish),
    compositionsStarted: compositionsStarted,
    compositionMs: List.unmodifiable(compositionMs),
    pngEncodeMs: List.unmodifiable(pngEncodeMs),
    thumbnailFetches: thumbnailFetches,
    frames: List.unmodifiable(frames),
    modelMints: modelMints,
    modelMintsUnchanged: modelMintsUnchanged,
    pairingStepped: pairingStepped,
    pairingTracked: pairingTracked,
    pairingDropped: pairingDropped,
    pairingSamples: List.unmodifiable(pairing),
  );
}

// ── SettleProfiler ───────────────────────────────────────────────────────────

/// Numeric per-settle recorder. [beginSettle] opens a settle window; a
/// handful of `recordX` calls feed it from wherever each phase actually runs
/// (`clusters_provider.dart`, `map_scene_provider.dart`,
/// `map_scene_renderer.dart`, `map_screen.dart`,
/// `cluster_preview_images_provider.dart`, `cluster_preview_image.dart`,
/// `cluster_thumbnail_provider.dart`); [records]/[dump] read the accumulated
/// result back.
///
/// Every method no-ops when [enabled] is false, so instrumented call sites
/// never need their own guard beyond the one already needed around
/// genuinely extra work a call site does purely for measurement (an RSS
/// read, a throwaway re-encode) — those check [enabled] directly rather than
/// [kSettleProfiling], so a test can flip instrumentation on independent of
/// the compile-time define. Mirrors `ProfilingObserver`'s `enabled`
/// constructor parameter for the same reason.
class SettleProfiler {
  SettleProfiler({
    this.enabled = kSettleProfiling,
    this.maxHistory = kDefaultMaxSettleHistory,
    this.maxSamplesPerSettle = kDefaultMaxSamplesPerSettle,
  });

  final bool enabled;
  final int maxHistory;
  final int maxSamplesPerSettle;

  /// Log line prefix a driver script greps for — mirrors this codebase's
  /// other profiling markers (`[PROFILING]`, `[PROFILE]`).
  static const logPrefix = '[SETTLE_PROFILE]';

  /// Called from [_finalizeCurrent] with each settle's frozen record, after
  /// the summary line prints — the file channel's attach point (see
  /// `settle_log_file.dart`). Mutable like [settleProfiler] itself: bootstrap
  /// attaches it once, and a test that swaps in its own profiler instance is
  /// unaffected.
  void Function(SettleRecord)? onSettleClosed;

  final _history = <SettleRecord>[];
  _SettleAccumulator? _current;
  int _nextIndex = 0;
  int? _lastSettleOpenAtEpochMs;

  /// Finalizes whatever settle was open (if any) into [records] and starts a
  /// fresh one — the call `_onCameraIdle` makes at the top of every settle.
  /// The settle just closed is printed here, and only that one: a device run
  /// has no later moment to call [dump] at, and [dump]'s whole-history sweep
  /// would reprint every earlier settle on top of it. [zoom] is the camera
  /// zoom at settle open, when the caller has a pose in hand to read one off.
  void beginSettle({double? zoom}) {
    if (!enabled) return;
    final finalized = _finalizeCurrent();
    if (finalized != null) _emitSummary(finalized);
    _current = _openAccumulator(zoom: zoom);
  }

  void recordMaterialize({
    required int pointsIn,
    required int clustersOut,
    required double durationMs,
    required bool memoHit,
  }) {
    if (!enabled) return;
    _addBounded(
      _ensureCurrent().materialize,
      MaterializeSample(
        pointsIn: pointsIn,
        clustersOut: clustersOut,
        durationMs: durationMs,
        memoHit: memoHit,
      ),
    );
  }

  void recordSceneRebuild({
    required double sortCullMs,
    required int clustersBeforeCull,
    required int clustersAfterCull,
  }) {
    if (!enabled) return;
    _addBounded(
      _ensureCurrent().sceneRebuild,
      SceneRebuildSample(
        sortCullMs: sortCullMs,
        clustersBeforeCull: clustersBeforeCull,
        clustersAfterCull: clustersAfterCull,
      ),
    );
  }

  void recordFeatureBuild({
    required String sourceId,
    required double durationMs,
  }) {
    if (!enabled) return;
    _addBounded(
      _ensureCurrent().featureBuild,
      FeatureBuildSample(sourceId: sourceId, durationMs: durationMs),
    );
  }

  void recordSourcePublish({
    required String sourceId,
    required double encodeMs,
    required double channelAwaitMs,
    required int bytes,
    required int featureCount,
  }) {
    if (!enabled) return;
    _addBounded(
      _ensureCurrent().sourcePublish,
      SourcePublishSample(
        sourceId: sourceId,
        encodeMs: encodeMs,
        channelAwaitMs: channelAwaitMs,
        bytes: bytes,
        featureCount: featureCount,
      ),
    );
  }

  void recordCompositionStarted() {
    if (!enabled) return;
    _ensureCurrent().compositionsStarted++;
  }

  void recordComposition(double durationMs) {
    if (!enabled) return;
    _addBounded(_ensureCurrent().compositionMs, durationMs);
  }

  void recordPngEncode(double durationMs) {
    if (!enabled) return;
    _addBounded(_ensureCurrent().pngEncodeMs, durationMs);
  }

  void recordThumbnailFetch() {
    if (!enabled) return;
    _ensureCurrent().thumbnailFetches++;
  }

  void recordFrame({required double buildMs, required double rasterMs}) {
    if (!enabled) return;
    final current = _ensureCurrent();
    _addBounded(
      current.frames,
      FrameSample(
        buildMs: buildMs,
        rasterMs: rasterMs,
        atMs: current.elapsedMs,
      ),
    );
  }

  /// One fresh marker overlay model built from a scene. [markersChanged] is
  /// the caller's own content comparison of the scene's markers against the
  /// previous scene's — the profiler cannot make it, and a mint recorded
  /// with it wrong is worse than no mint at all.
  void recordMarkerModelMint({required bool markersChanged}) {
    if (!enabled) return;
    final current = _ensureCurrent();
    current.modelMints++;
    if (!markersChanged) current.modelMintsUnchanged++;
  }

  void recordProjectionPairing(ProjectionPairing outcome) {
    if (!enabled) return;
    final current = _ensureCurrent();
    _addBounded(
      current.pairing,
      PairingSample(outcome: outcome, atMs: current.elapsedMs),
    );
    switch (outcome) {
      case ProjectionPairing.stepped:
        current.pairingStepped++;
      case ProjectionPairing.tracked:
        current.pairingTracked++;
      case ProjectionPairing.dropped:
        current.pairingDropped++;
    }
  }

  /// Every finalized settle plus the one still open, if any — oldest first.
  List<SettleRecord> get records => [
    ..._history,
    if (_current != null) _current!.toRecord(),
  ];

  /// Prints one `[SETTLE_PROFILE] <json>` line per settle via [debugPrint] —
  /// the single call a driver script makes at the end of a run to get every
  /// accumulated settle back off the log.
  ///
  /// Deliberately the full [SettleRecord.toJson] shape, unlike the live
  /// per-settle line [beginSettle] prints: a `flutter drive` run pulls this
  /// over a channel with no per-line length limit, so it can afford the raw
  /// sample lists. Do not collapse the two onto one shape — the difference is
  /// the point. [onSettleClosed]'s file channel also carries this full shape,
  /// one settle at a time as each closes rather than the whole history at
  /// once — a third emission, not a replacement for either of the other two.
  void dump() {
    if (!enabled) return;
    for (final record in records) {
      debugPrint('$logPrefix ${jsonEncode(record.toJson())}');
    }
  }

  /// Clears every recorded settle and restarts indexing from zero — tests
  /// use this between scenarios rather than constructing a fresh instance
  /// when the same probe needs to stay wired to a container.
  void reset() {
    _history.clear();
    _current = null;
    _nextIndex = 0;
    _lastSettleOpenAtEpochMs = null;
  }

  _SettleAccumulator _ensureCurrent() => _current ??= _openAccumulator();

  /// A fresh accumulator stamped with the metadata that only settle open can
  /// see: wall clock, the gap since the previous settle's open, and whatever
  /// [zoom] the caller has in hand (null from [_ensureCurrent]'s implicit
  /// open, which has no pose to read one off).
  _SettleAccumulator _openAccumulator({double? zoom}) {
    final startedAt = DateTime.now().millisecondsSinceEpoch;
    final lastOpen = _lastSettleOpenAtEpochMs;
    _lastSettleOpenAtEpochMs = startedAt;
    return _SettleAccumulator(
      _nextIndex++,
      startedAtEpochMs: startedAt,
      sincePrevSettleMs: lastOpen == null ? null : startedAt - lastOpen,
      zoom: zoom,
    );
  }

  /// [record]'s scalars alone under the same prefix [dump] uses. An Android
  /// log line is truncated from the end past a few KB, and the raw sample
  /// lists reach that on a single settle's frames — taking the counters at
  /// the tail of the JSON with them.
  void _emitSummary(SettleRecord record) =>
      debugPrint('$logPrefix ${jsonEncode(record.summary.toJson())}');

  /// The record just frozen into [_history], or null when no settle was open.
  /// [onSettleClosed] fires here, after the record is immutable.
  SettleRecord? _finalizeCurrent() {
    final current = _current;
    if (current == null) return null;
    final record = current.toRecord();
    _history.add(record);
    if (_history.length > maxHistory) _history.removeAt(0);
    _current = null;
    onSettleClosed?.call(record);
    return record;
  }

  void _addBounded<T>(List<T> list, T item) {
    list.add(item);
    if (list.length > maxSamplesPerSettle) list.removeAt(0);
  }
}

/// Shared instance every instrumented call site feeds — one per process, so
/// every phase's samples land in the same per-settle record, whether the
/// call site holds a Riverpod `ref` or not (`MapSceneRenderer` and
/// `composeClusterPreviewImage` are plain Dart, no Riverpod in scope).
/// Deliberately mutable, like `debugPrint`: a test swaps in its own
/// `SettleProfiler(enabled: true)` for the call sites it can't inject one
/// into directly, then restores the original in `addTearDown`.
SettleProfiler settleProfiler = SettleProfiler();
