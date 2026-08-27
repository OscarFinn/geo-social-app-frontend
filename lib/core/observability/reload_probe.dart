/// Debug-only counters for marker content churn and screen tracking: how
/// much marker content the preview pipeline throws away and rebuilds while
/// nothing the user did changed, and whether painted cards track the ground
/// under a moving camera. A test reads them back through
/// [ReloadProbe.snapshot]; [ReloadProbe.beginWindow] zeroes them so one
/// measurement span never carries the previous span's numbers in.
///
/// Gated on [kDebugMode] alone rather than a `--dart-define` like
/// [settleProfiler]'s: every guarded call site folds away in a release build,
/// and a plain debug run is measurable with no launch flag to remember. The
/// per-call work is a handful of counter bumps, so unlike the profiler this
/// costs nothing worth switching off.
library;

import 'dart:ui' show Rect;

import 'package:flutter/foundation.dart' show kDebugMode;

import './fault_log.dart';
import './settle_profile.dart' show ProjectionPairing;

/// Screen-px slack inside which two of a card's frames count as the same
/// position. A card tracking the ground under a moving camera shifts several
/// px per frame, so this only has to exclude float noise. Tunable.
const double kStuckCardEpsilonPx = 0.5;

/// Consecutive pose-moved frames a card must hold one screen rect before it
/// is reported as pinned. Six is about 100 ms at 60 Hz — half a marker
/// appearance fade — so a card that sits still for a whole fade clears it
/// comfortably while ordinary float jitter never does. Tunable.
const int kStuckCardMinPinnedFrames = 6;

/// Per-field slack below which a pose reading counts as unchanged: about a
/// centimetre of ground, and rotations/zooms far finer than one frame of any
/// real camera move. Tunable.
const double kPoseMovedDegreesEpsilon = 1e-7;
const double kPoseMovedZoomEpsilon = 1e-4;
const double kPoseMovedAngleEpsilon = 1e-3;

/// Why a preview bitmap's cached input had gone by the time its post came
/// round in the selection again — that is, why the post's card dropped back
/// through its loading skeleton. [pointSetChurn] is the one this
/// investigation is aimed at: a fresh `NearPointColumns` instance carrying
/// exactly the ids the bitmaps were already composed against.
enum RecomposeCause {
  /// Nothing had been composed for this post yet this session — the only
  /// cause that is not a reload.
  first,
  pointSetChurn,
  pointSetChange,
  lruEvict,

  /// The post's thumbnail bytes themselves were replaced.
  bytesChanged,
}

/// One card as the overlay's [Flow] delegate actually painted it this frame
/// — the sample [ReloadProbe.recordPaintedCards] tests for pinning.
/// [leaving] marks a card the overlay is fading out, which is positioned by
/// the overlay's own Dart projection rather than by the engine's, and so
/// answers for a different mechanism when it pins.
typedef PaintedCardSample = ({
  String clusterId,
  String postId,
  bool isText,
  Rect rect,
  bool leaving,
});

/// One card caught holding a fixed screen rect across
/// [kStuckCardMinPinnedFrames] or more frames in which the camera pose moved
/// — the literal "stuck to the screen while the map slides under it" symptom.
/// [pinnedFrames] is the longest such run this window; [leaving] is true if
/// the card was in the overlay's fading-out set for any frame of it.
///
/// [peerMedianPx] is what separates a genuinely stuck card from one that only
/// looks stuck: the median screen movement of every *other* card painted on
/// the frame the run reached its longest. A pose can move without moving a
/// given card — a marker sitting on the zoom pivot holds still through a pure
/// zoom, quite correctly — so a near-zero peer median means the whole overlay
/// held still and the hit proves nothing, while a large one means every other
/// card tracked the ground and this one alone did not.
typedef StuckCardHit = ({
  String clusterId,
  String postId,
  String form,
  int pinnedFrames,
  bool leaving,
  double peerMedianPx,
  int peerCount,
});

/// One `wake`/`sleep`/`sleep_veto`/`projection_publish` diagnostics event as
/// forwarded from the engine, in the order it arrived. [elapsedMs] is
/// measured from the window's own [ReloadProbe.beginWindow], not wall-clock.
/// [fields] is the engine's own map verbatim — route/source and any
/// generation bookkeeping it carries, printed by [ReloadProbe.describeTrail].
typedef EngineEventTrailEntry = ({
  String event,
  int elapsedMs,
  Map<String, Object?> fields,
});

/// A window's samples of one repeated cost, folded to the four figures a
/// cadence decision is made on. [count] and [meanMs]/[maxMs] are exact over
/// every sample; [p95Ms] is read off the retained tail once a window overruns
/// [ReloadProbe._kMaxSolveSamples].
typedef SampledCostMs = ({
  int count,
  double meanMs,
  double p95Ms,
  double maxMs,
});

/// One window's counters, frozen. [recomposes] carries one entry per
/// [RecomposeCause] that fired; [imagesForgottenByEqualSwap] is how many
/// bitmaps a content-identical point-set swap actually dropped, which is what
/// separates "the churn happened" from "the churn cost something".
/// [sceneInputChurn] names which scene input handed back a new value on each
/// republish that produced an identical marker list — the attribution
/// [markerModelMintsUnchanged] on its own can't give.
typedef ReloadCounts = ({
  String window,
  int pointSetSwaps,
  int pointSetSwapsContentEqual,
  int imagesForgottenByEqualSwap,
  Map<RecomposeCause, int> recomposes,
  int recomposesTotal,
  int thumbnailFetches,
  int thumbnailRefetches,
  int markerModelMints,
  int markerModelMintsUnchanged,
  Map<String, int> sceneInputChurn,
  int cardContentRegressions,
  int markersJoined,
  int markersLeft,
  int markerRejoins,
  int markerRejoinsWhileFading,
  int markerHoldsInTransition,
  SampledCostMs selectionSolve,
  Map<ProjectionPairing, int> pairings,
  Map<String, int> publishPaths,
  Map<String, int> unpairedPublishPaths,
  int publishTurnoverSum,
  int publishTurnoverMax,
  int nullPublishes,
  int poseTicks,
  int paintSamples,
  int paintSamplesPoseMoved,
  List<StuckCardHit> stuckCards,
  List<EngineEventTrailEntry> engineEventTrail,
  int engineEventTrailDropped,
  int sleepWithPendingMarkers,
  int strandedAtWindowEnd,
});

class ReloadProbe {
  /// Every recorder below no-ops when this is false, so a call site needs its
  /// own guard only around work it does purely to feed one (a content
  /// comparison, a set membership test).
  bool get enabled => kDebugMode;

  String _window = 'boot';
  final _recomposes = <RecomposeCause, int>{};
  final _crumbed = <String>{};
  int _pointSetSwaps = 0;
  int _pointSetSwapsContentEqual = 0;
  int _imagesForgottenByEqualSwap = 0;
  int _thumbnailFetches = 0;
  int _thumbnailRefetches = 0;
  int _markerModelMints = 0;
  int _markerModelMintsUnchanged = 0;
  int _cardContentRegressions = 0;
  int _markersJoined = 0;
  int _markersLeft = 0;
  int _markerRejoins = 0;
  int _markerRejoinsWhileFading = 0;
  int _markerHoldsInTransition = 0;

  /// Every preview-selection solve this window, as running totals plus a
  /// bounded tail for the percentile — see [recordSelectionSolve].
  int _selectionSolveCount = 0;
  double _selectionSolveSumMs = 0;
  double _selectionSolveMaxMs = 0;
  final _selectionSolveSamples = <double>[];

  /// Per-window cap on [_selectionSolveSamples]. A solve can run per pose
  /// tick, so a long window's raw list would grow without bound; the totals
  /// above stay exact past it and only the percentile reads the tail.
  static const _kMaxSolveSamples = 5000;

  /// Each scene input as the last scene rebuild saw it, which of them Riverpod
  /// would have called changed, and how often each was the one that changed on
  /// a republish that produced nothing new. The identities outlive a window —
  /// the first build after [beginWindow] compares against the build before it,
  /// not against nothing.
  final _sceneInputs = <String, Object?>{};
  final _sceneInputsChanged = <String>{};
  final _sceneInputChurn = <String, int>{};

  /// When each marker id was last seen leaving the scene, for the rejoin
  /// split. Deliberately not cleared by [beginWindow] — a marker that left
  /// just before a window opened and came back just after it is the same flap
  /// either way — and pruned to the caller's own recency window instead.
  final _leftAt = <String, DateTime>{};

  // ── Stuck-card detector ──────────────────────────────────────────────
  double? _poseLng;
  double? _poseLat;
  double? _poseZoom;
  double? _poseBearing;
  double? _posePitch;

  /// Whether a pose reading has moved since the last painted-cards sample —
  /// a frame the camera sat still through says nothing about whether a card
  /// is tracking the ground, so the detector skips it entirely.
  bool _poseMovedSincePaint = false;

  final _lastCardRects = <String, Rect>{};
  final _pinnedFrames = <String, int>{};
  final _stuckHits = <String, StuckCardHit>{};
  final _pairings = <ProjectionPairing, int>{};

  /// Publishes the engine emitted this window, by the route it took, and the
  /// subset that carried no positions the overlay could pair with. Fed from
  /// `MapPatinaState.onDiagnostics`, so these are the source-side counterpart
  /// of [_pairings] — the gap between the two is publishes that were emitted
  /// but never reached a pairing decision.
  final _publishPaths = <String, int>{};
  final _unpairedPublishPaths = <String, int>{};

  /// Marker lists that arrived between a deferred publish being built and
  /// delivered, summed and peaked over the window.
  int _publishTurnoverSum = 0;
  int _publishTurnoverMax = 0;
  int _nullPublishes = 0;

  /// Engine pose ticks, overlay paint passes, and the subset of paint passes
  /// the pose had moved before — together these say whether cards simply
  /// repaint less often than the camera moves, which would pin a card's rect
  /// for reasons that have nothing to do with what it is bound to.
  int _poseTicks = 0;
  int _paintSamples = 0;
  int _paintSamplesPoseMoved = 0;

  // ── Sleep-stranding detector ─────────────────────────────────────────

  /// Identity of the marker model's points list (see [MarkerOverlayModel]
  /// in `marker_overlay_model.dart`) the overlay last actually painted
  /// positions for — the "successfully paired" side of [recordSleep]'s
  /// check. Not cleared by [beginWindow]: a model painted before a window
  /// opened is still the model on screen when the next one closes.
  Object? _lastPairedMarkerToken;
  int _sleepWithPendingMarkers = 0;

  /// Whether the engine's ticker is running, per the last wake/sleep event
  /// [recordEngineEvent] saw — `sleep_veto` leaves this alone, since the
  /// ticker never actually stopped for it. Starts false: no wake has fired
  /// yet in a fresh session, so the engine is unstarted, not ticking. Not
  /// cleared by [beginWindow] for the same reason [_lastPairedMarkerToken]
  /// isn't: whether the engine is asleep is real state, not per-window.
  bool _engineTicking = false;

  /// The marker model `MapEngineHost` holds right now, pushed by
  /// [recordModelMinted] at every mint. Read alongside [_engineTicking] and
  /// [_lastPairedMarkerToken] to answer [_strandedNow] -- the probe has no
  /// way to pull this on demand, since a window can close between mints
  /// with no fresh sleep event to read it off. Not cleared by [beginWindow].
  Object? _currentModelToken;
  bool _currentModelEmpty = true;

  /// Whether, right now, the engine is asleep while the newest non-empty
  /// marker model has never been paired -- [ReloadCounts.strandedAtWindowEnd]
  /// samples this the instant a window closes, rather than latching the
  /// first time it goes true, so a strand rescued mid-window doesn't count.
  bool get _strandedNow =>
      !_engineTicking &&
      !_currentModelEmpty &&
      !identical(_lastPairedMarkerToken, _currentModelToken);

  /// Every forwarded engine event this window, in arrival order, and how
  /// many were dropped once [_kMaxTrailEntries] was reached.
  final _trail = <EngineEventTrailEntry>[];
  int _trailDropped = 0;
  DateTime _windowStartedAt = DateTime.now();

  /// Per-window cap on [_trail]'s length, so a pathological run can't grow
  /// this unboundedly — a hold window is a handful of events, not thousands.
  static const _kMaxTrailEntries = 5000;

  /// Opens a fresh measurement span named [name]: counters back to zero and
  /// the one-crumb-per-counter budget re-armed.
  void beginWindow(String name) {
    if (!enabled) return;
    _window = name;
    _windowStartedAt = DateTime.now();
    _trail.clear();
    _trailDropped = 0;
    _sleepWithPendingMarkers = 0;
    _recomposes.clear();
    _crumbed.clear();
    _pointSetSwaps = 0;
    _pointSetSwapsContentEqual = 0;
    _imagesForgottenByEqualSwap = 0;
    _thumbnailFetches = 0;
    _thumbnailRefetches = 0;
    _markerModelMints = 0;
    _markerModelMintsUnchanged = 0;
    _cardContentRegressions = 0;
    _markersJoined = 0;
    _markersLeft = 0;
    _markerRejoins = 0;
    _markerRejoinsWhileFading = 0;
    _markerHoldsInTransition = 0;
    _selectionSolveCount = 0;
    _selectionSolveSumMs = 0;
    _selectionSolveMaxMs = 0;
    _selectionSolveSamples.clear();
    _sceneInputChurn.clear();
    _stuckHits.clear();
    _pinnedFrames.clear();
    _pairings.clear();
    _publishPaths.clear();
    _unpairedPublishPaths.clear();
    _publishTurnoverSum = 0;
    _publishTurnoverMax = 0;
    _nullPublishes = 0;
    _poseTicks = 0;
    _paintSamples = 0;
    _paintSamplesPoseMoved = 0;
  }

  /// One `projection_publish` diagnostics event from the engine, as its
  /// `fields` map. Records which route emitted it, whether it carried
  /// positions, and — for a deferred publish — how many marker lists arrived
  /// between building and delivering it. The engine owns the field names;
  /// anything missing is simply not counted rather than assumed.
  void recordEnginePublish(Map<String, Object?> fields) {
    if (!enabled) return;
    final path = fields['path'];
    if (path is! String) return;
    _publishPaths[path] = (_publishPaths[path] ?? 0) + 1;
    if (fields['paired'] == false) {
      _unpairedPublishPaths[path] = (_unpairedPublishPaths[path] ?? 0) + 1;
      _crumbOnce('publishUnpaired:$path', 'engine emitted nothing pairable');
    }
    final turnover = fields['turnover'];
    if (turnover is! int) return;
    _publishTurnoverSum += turnover;
    if (turnover > _publishTurnoverMax) _publishTurnoverMax = turnover;
    if (turnover > 0) {
      _crumbOnce('publishTurnover', '$path delivered $turnover list(s) behind');
    }
  }

  /// A publish that carried no projection at all. Counted separately from
  /// [ProjectionPairing] because it never reaches a pairing decision: the
  /// engine is saying "no markers now", which the overlay treats as content
  /// and steps its painted model to empty on, rather than as the unpairable
  /// publish it holds through.
  void recordNullPublish() {
    if (!enabled) return;
    _nullPublishes++;
    _crumbOnce('nullPublish', 'engine published no projection; overlay clear');
  }

  /// One projections publish's pairing outcome — see [ProjectionPairing].
  /// Mirrors [SettleProfiler.recordProjectionPairing] because that one is off
  /// unless `MAP_LOG` was defined at launch, and this is what says whether a
  /// frozen overlay is the app dropping publishes it cannot pair or the
  /// engine republishing positions that never changed.
  void recordPairing(ProjectionPairing outcome) {
    if (!enabled) return;
    _pairings[outcome] = (_pairings[outcome] ?? 0) + 1;
    if (outcome != ProjectionPairing.dropped) return;
    _crumbOnce('projectionDropped', 'a publish paired with neither model');
  }

  /// One preview bitmap decode kicked off for [id], attributed to whatever
  /// left its cached input missing.
  void recordRecompose(RecomposeCause cause, String id) {
    if (!enabled) return;
    _recomposes[cause] = (_recomposes[cause] ?? 0) + 1;
    _crumbOnce('recompose:${cause.name}', 'post $id');
  }

  /// One point-set instance swap seen by the preview-image stage.
  /// [contentEqual] is the caller's own id-sequence comparison — the probe
  /// cannot make it — and [forgotten] is how many bitmaps the swap dropped.
  void recordPointSetSwap({
    required bool contentEqual,
    required int forgotten,
  }) {
    if (!enabled) return;
    _pointSetSwaps++;
    if (!contentEqual) return;
    _pointSetSwapsContentEqual++;
    _imagesForgottenByEqualSwap += forgotten;
    _crumbOnce('pointSetChurn', 'dropped $forgotten bitmap(s)');
  }

  /// One thumbnail fetch issued for [key]. [refetch] means bytes for that key
  /// had already been fetched earlier in this session.
  void recordThumbnailFetch(String key, {required bool refetch}) {
    if (!enabled) return;
    _thumbnailFetches++;
    if (!refetch) return;
    _thumbnailRefetches++;
    _crumbOnce('thumbnailRefetch', 'key $key');
  }

  /// One scene rebuild's inputs, keyed by the provider each came from.
  /// Comparison is `==`, the same test Riverpod's own change detection makes,
  /// so an input reads as changed here exactly when it was capable of
  /// triggering this rebuild. Nothing is counted yet — whether the rebuild
  /// was worth anything is [recordMarkerModelMint]'s answer.
  void recordSceneInputs(Map<String, Object?> inputs) {
    if (!enabled) return;
    _sceneInputsChanged.clear();
    for (final entry in inputs.entries) {
      final previous = _sceneInputs[entry.key];
      _sceneInputs[entry.key] = entry.value;
      if (previous != entry.value) _sceneInputsChanged.add(entry.key);
    }
  }

  /// One fresh marker overlay model built from a scene — see
  /// [SettleProfiler.recordMarkerModelMint], whose [markersChanged] this
  /// shares. Duplicated here rather than read off the profiler because the
  /// profiler is off unless `MAP_LOG` was defined at launch.
  void recordMarkerModelMint({required bool markersChanged}) {
    if (!enabled) return;
    _markerModelMints++;
    if (markersChanged) return;
    _markerModelMintsUnchanged++;
    for (final name in _sceneInputsChanged) {
      _sceneInputChurn[name] = (_sceneInputChurn[name] ?? 0) + 1;
    }
    _crumbOnce(
      'markerModelMintUnchanged',
      'scene republished, marker list identical '
          '(inputs ${_sceneInputsChanged.join(",")})',
    );
  }

  /// What one scene republish did to the cards already on screen.
  /// [regressed] markers kept their id but lost the content they were
  /// drawing, so their card drops back to its loading state in place.
  /// [joined]/[left] are the ids that entered and left the marker list; a
  /// join of an id that left inside [rejoinWindow] is counted as a rejoin —
  /// the same marker flapping — rather than as turnover, which is the split
  /// that says whether the leave/join traffic is real level changes or one
  /// set of markers cycling. The caller owns [rejoinWindow] because it is
  /// derived from the overlay's own fade duration, which this library cannot
  /// import.
  void recordSceneMarkerChurn({
    required int regressed,
    required Set<String> joined,
    required Set<String> left,
    required Duration rejoinWindow,
  }) {
    if (!enabled) return;
    _cardContentRegressions += regressed;
    _markersJoined += joined.length;
    _markersLeft += left.length;

    final now = DateTime.now();
    _leftAt.removeWhere((_, at) => now.difference(at) > rejoinWindow);
    for (final id in joined) {
      if (_leftAt.remove(id) == null) continue;
      _markerRejoins++;
      _crumbOnce('markerRejoin', 'marker $id came back inside $rejoinWindow');
    }
    for (final id in left) {
      _leftAt[id] = now;
    }

    if (regressed > 0) {
      _crumbOnce('cardContentRegression', '$regressed card(s) lost content');
    }
    if (joined.isNotEmpty || left.isNotEmpty) {
      _crumbOnce('markerChurn', '${joined.length} joined, ${left.length} left');
    }
  }

  /// One scene republish whose empty marker list was refused because a drill
  /// scope change had not finished landing — `MapEngineHost`'s hold. Zero
  /// across a window that churned drills means the empties in it opened
  /// somewhere other than the worker-latency gap the hold covers.
  void recordMarkerHoldInTransition() {
    if (!enabled) return;
    _markerHoldsInTransition++;
    _crumbOnce('markerHoldInTransition', 'empty marker list refused mid-drill');
  }

  /// One full preview-selection solve, [durationMs] on the caller's own
  /// stopwatch. Selection now re-runs during camera movement, so the shape of
  /// this distribution — not any single reading — is what says whether the
  /// solve can afford to run per pose tick.
  void recordSelectionSolve(double durationMs) {
    if (!enabled) return;
    _selectionSolveCount++;
    _selectionSolveSumMs += durationMs;
    if (durationMs > _selectionSolveMaxMs) _selectionSolveMaxMs = durationMs;
    _selectionSolveSamples.add(durationMs);
    if (_selectionSolveSamples.length > _kMaxSolveSamples) {
      _selectionSolveSamples.removeAt(0);
    }
  }

  /// [_selectionSolveSamples] folded with the exact running totals — see
  /// [SampledCostMs].
  SampledCostMs get _selectionSolveCost {
    if (_selectionSolveCount == 0) {
      return (count: 0, meanMs: 0, p95Ms: 0, maxMs: 0);
    }
    final sorted = [..._selectionSolveSamples]..sort();
    final index = ((sorted.length - 1) * 0.95).round();
    return (
      count: _selectionSolveCount,
      meanMs: _selectionSolveSumMs / _selectionSolveCount,
      p95Ms: sorted[index],
      maxMs: _selectionSolveMaxMs,
    );
  }

  /// Markers that rejoined the painted model while still in the overlay's
  /// fading-out set — the tightest form of a flap, and the one that cancels a
  /// leave animation partway through.
  void recordRejoinsWhileFading(int count) {
    if (!enabled) return;
    if (count <= 0) return;
    _markerRejoinsWhileFading += count;
    _crumbOnce('markerRejoinWhileFading', '$count still-fading marker(s) back');
  }

  /// One `wake`/`sleep`/`sleep_veto`/`projection_publish` event forwarded
  /// from `MapPatinaState.onDiagnostics`, appended to this window's trail
  /// verbatim. Separate from [recordEnginePublish]: that one only tallies
  /// `projection_publish`'s own counters, this is every forwarded event in
  /// the order it fired.
  void recordEngineEvent(String event, Map<String, Object?> fields) {
    if (!enabled) return;
    switch (event) {
      case 'wake':
        _engineTicking = true;
      case 'sleep':
        _engineTicking = false;
    }
    if (_trail.length >= _kMaxTrailEntries) {
      _trailDropped++;
      return;
    }
    _trail.add((
      event: event,
      elapsedMs: DateTime.now().difference(_windowStartedAt).inMilliseconds,
      fields: Map.unmodifiable(fields),
    ));
  }

  /// The marker model whose points [modelPointsToken] identifies just had
  /// its projections actually delivered and painted — the overlay's
  /// `stepped` pairing outcome. Read back by [recordSleep] to tell a model
  /// that has been painted from one still waiting on its first publish.
  void recordModelPaired(Object modelPointsToken) {
    if (!enabled) return;
    _lastPairedMarkerToken = modelPointsToken;
  }

  /// The marker model `MapEngineHost` just minted -- [token] is its own
  /// points-list identity, [isEmpty] whether that list carries any markers.
  /// Feeds [_strandedNow]: the "newest model" side of that check.
  void recordModelMinted({required Object token, required bool isEmpty}) {
    if (!enabled) return;
    _currentModelToken = token;
    _currentModelEmpty = isEmpty;
  }

  /// One `sleep` event, read against the marker model `MapEngineHost` holds
  /// at that instant. [hasMarkers] is that model's own points list being
  /// non-empty; [modelToken] is its points-list identity, the same token a
  /// projection publish pairs against. A sleep while [hasMarkers] is true
  /// but [modelToken] has never reached [recordModelPaired] is the
  /// suppressed-ticking stall this probe was added to catch: positions were
  /// computed for that model but never delivered before the engine slept.
  void recordSleep({required bool hasMarkers, required Object modelToken}) {
    if (!enabled) return;
    if (!hasMarkers) return;
    if (identical(_lastPairedMarkerToken, modelToken)) return;
    _sleepWithPendingMarkers++;
    _crumbOnce(
      'sleepWithPendingMarkers',
      'engine slept with an unpaired marker model on screen',
    );
  }

  /// One camera pose reading. Only used to decide whether the frames between
  /// two painted-card samples were frames the map actually moved through.
  void recordPose({
    required double lng,
    required double lat,
    required double zoom,
    required double bearing,
    required double pitch,
  }) {
    if (!enabled) return;
    _poseTicks++;
    final moved =
        _movedBy(_poseLng, lng, kPoseMovedDegreesEpsilon) ||
        _movedBy(_poseLat, lat, kPoseMovedDegreesEpsilon) ||
        _movedBy(_poseZoom, zoom, kPoseMovedZoomEpsilon) ||
        _movedBy(_poseBearing, bearing, kPoseMovedAngleEpsilon) ||
        _movedBy(_posePitch, pitch, kPoseMovedAngleEpsilon);
    _poseLng = lng;
    _poseLat = lat;
    _poseZoom = zoom;
    _poseBearing = bearing;
    _posePitch = pitch;
    if (moved) _poseMovedSincePaint = true;
  }

  /// One frame's painted card rects. A card whose rect is unchanged across
  /// [kStuckCardMinPinnedFrames] consecutive frames the pose moved through is
  /// not tracking the ground, and lands in [ReloadCounts.stuckCards]. A frame
  /// the camera sat still through proves nothing either way and is skipped.
  void recordPaintedCards(List<PaintedCardSample> cards) {
    if (!enabled) return;
    final moved = _poseMovedSincePaint;
    _poseMovedSincePaint = false;
    _paintSamples++;
    if (moved) _paintSamplesPoseMoved++;

    // How far each card travelled since the last sample, so a pinned card can
    // be read against what every other card did on the same frame.
    final travelled = <String, double>{};
    for (final card in cards) {
      final previous = _lastCardRects[card.clusterId];
      if (previous == null) continue;
      travelled[card.clusterId] =
          (card.rect.topLeft - previous.topLeft).distance;
    }

    final seen = <String>{};
    for (final card in cards) {
      seen.add(card.clusterId);
      final previous = _lastCardRects[card.clusterId];
      _lastCardRects[card.clusterId] = card.rect;
      if (!moved) continue;
      if (previous == null || !_sameRect(previous, card.rect)) {
        _pinnedFrames[card.clusterId] = 0;
        continue;
      }
      final frames = (_pinnedFrames[card.clusterId] ?? 0) + 1;
      _pinnedFrames[card.clusterId] = frames;
      if (frames < kStuckCardMinPinnedFrames) continue;
      final form = card.isText ? 'text' : 'photo';
      final peers = _medianExcluding(travelled, card.clusterId);
      _stuckHits[card.clusterId] = (
        clusterId: card.clusterId,
        postId: card.postId,
        form: form,
        pinnedFrames: frames,
        leaving: (_stuckHits[card.clusterId]?.leaving ?? false) || card.leaving,
        peerMedianPx: peers,
        peerCount:
            travelled.length - (travelled.containsKey(card.clusterId) ? 1 : 0),
      );
      _crumbOnce(
        'stuckCard',
        '$form ${card.clusterId} held one rect for $frames moved frames '
            '(leaving ${card.leaving}, peers moved '
            '${peers.toStringAsFixed(1)}px)',
      );
    }
    _lastCardRects.removeWhere((id, _) => !seen.contains(id));
    _pinnedFrames.removeWhere((id, _) => !seen.contains(id));
  }

  /// Median of [values] with [excluded]'s own entry left out — zero when no
  /// other card was painted to compare against.
  double _medianExcluding(Map<String, double> values, String excluded) {
    final others = [
      for (final entry in values.entries)
        if (entry.key != excluded) entry.value,
    ]..sort();
    if (others.isEmpty) return 0;
    final mid = others.length ~/ 2;
    return others.length.isOdd
        ? others[mid]
        : (others[mid - 1] + others[mid]) / 2;
  }

  /// `a=1 b=2` for a counter map, or `none` when it is empty — the engine
  /// owns these key names, so they are printed as they arrive rather than
  /// mapped onto a fixed set here.
  String _describeCounts(Map<String, int> counts) => counts.isEmpty
      ? 'none'
      : [for (final e in counts.entries) '${e.key}=${e.value}'].join(' ');

  bool _movedBy(double? previous, double next, double epsilon) =>
      previous != null && (next - previous).abs() > epsilon;

  bool _sameRect(Rect a, Rect b) =>
      (a.left - b.left).abs() <= kStuckCardEpsilonPx &&
      (a.top - b.top).abs() <= kStuckCardEpsilonPx &&
      (a.right - b.right).abs() <= kStuckCardEpsilonPx &&
      (a.bottom - b.bottom).abs() <= kStuckCardEpsilonPx;

  ReloadCounts snapshot() => (
    window: _window,
    pointSetSwaps: _pointSetSwaps,
    pointSetSwapsContentEqual: _pointSetSwapsContentEqual,
    imagesForgottenByEqualSwap: _imagesForgottenByEqualSwap,
    recomposes: Map.unmodifiable(_recomposes),
    recomposesTotal: _recomposes.values.fold(0, (a, b) => a + b),
    thumbnailFetches: _thumbnailFetches,
    thumbnailRefetches: _thumbnailRefetches,
    markerModelMints: _markerModelMints,
    markerModelMintsUnchanged: _markerModelMintsUnchanged,
    sceneInputChurn: Map.unmodifiable(_sceneInputChurn),
    cardContentRegressions: _cardContentRegressions,
    markersJoined: _markersJoined,
    markersLeft: _markersLeft,
    markerRejoins: _markerRejoins,
    markerRejoinsWhileFading: _markerRejoinsWhileFading,
    markerHoldsInTransition: _markerHoldsInTransition,
    selectionSolve: _selectionSolveCost,
    pairings: Map.unmodifiable(_pairings),
    publishPaths: Map.unmodifiable(_publishPaths),
    unpairedPublishPaths: Map.unmodifiable(_unpairedPublishPaths),
    publishTurnoverSum: _publishTurnoverSum,
    publishTurnoverMax: _publishTurnoverMax,
    nullPublishes: _nullPublishes,
    poseTicks: _poseTicks,
    paintSamples: _paintSamples,
    paintSamplesPoseMoved: _paintSamplesPoseMoved,
    stuckCards: List.unmodifiable(_stuckHits.values),
    engineEventTrail: List.unmodifiable(_trail),
    engineEventTrailDropped: _trailDropped,
    sleepWithPendingMarkers: _sleepWithPendingMarkers,
    strandedAtWindowEnd: _strandedNow ? 1 : 0,
  );

  /// [counts] as one log line — the shape a device run's output is read off.
  String describe(ReloadCounts counts) {
    final byCause = [
      for (final cause in RecomposeCause.values)
        '${cause.name}=${counts.recomposes[cause] ?? 0}',
    ].join(' ');
    final pairing = [
      for (final outcome in ProjectionPairing.values)
        '${outcome.name}=${counts.pairings[outcome] ?? 0}',
    ].join(' ');
    final publishes = _describeCounts(counts.publishPaths);
    final unpaired = _describeCounts(counts.unpairedPublishPaths);
    return 'window=${counts.window} '
        'recomposes=${counts.recomposesTotal} [$byCause] '
        'pointSetSwaps=${counts.pointSetSwaps} '
        '(contentEqual ${counts.pointSetSwapsContentEqual}, '
        'dropped ${counts.imagesForgottenByEqualSwap}) '
        'thumbFetches=${counts.thumbnailFetches} '
        '(refetch ${counts.thumbnailRefetches}) '
        'markerMints=${counts.markerModelMints} '
        '(unchanged ${counts.markerModelMintsUnchanged}) '
        'sceneInputChurn[${_describeCounts(counts.sceneInputChurn)}] '
        'cardRegressions=${counts.cardContentRegressions} '
        'markersJoined=${counts.markersJoined} '
        'markersLeft=${counts.markersLeft} '
        'rejoins=${counts.markerRejoins} '
        '(whileFading ${counts.markerRejoinsWhileFading}) '
        'markerHolds=${counts.markerHoldsInTransition} '
        'selectionSolves=${counts.selectionSolve.count} '
        '(meanMs ${counts.selectionSolve.meanMs.toStringAsFixed(3)}, '
        'p95Ms ${counts.selectionSolve.p95Ms.toStringAsFixed(3)}, '
        'maxMs ${counts.selectionSolve.maxMs.toStringAsFixed(3)}) '
        'pairing[$pairing] '
        'publishes[$publishes] '
        'unpaired[$unpaired] '
        'turnover=${counts.publishTurnoverSum} '
        '(max ${counts.publishTurnoverMax}) '
        'nullPublishes=${counts.nullPublishes} '
        'poseTicks=${counts.poseTicks} '
        'paints=${counts.paintSamples} '
        '(poseMoved ${counts.paintSamplesPoseMoved}) '
        'stuckCards=${counts.stuckCards.length} '
        'sleepWithPendingMarkers=${counts.sleepWithPendingMarkers} '
        'strandedAtWindowEnd=${counts.strandedAtWindowEnd}';
  }

  /// One line per [ReloadCounts.stuckCards] entry — the detail a summary line
  /// cannot carry, for a caller to print alongside [describe].
  List<String> describeStuckCards(ReloadCounts counts) => [
    for (final hit in counts.stuckCards)
      'stuck ${hit.form} cluster=${hit.clusterId} post=${hit.postId} '
          'pinnedFrames=${hit.pinnedFrames} leaving=${hit.leaving} '
          'peersMoved=${hit.peerMedianPx.toStringAsFixed(1)}px '
          'peers=${hit.peerCount}',
  ];

  /// One line per [ReloadCounts.engineEventTrail] entry, in arrival order,
  /// plus a final line naming how many more were dropped once the trail's
  /// cap was reached — never a silent truncation.
  List<String> describeEngineEventTrail(ReloadCounts counts) => [
    for (final entry in counts.engineEventTrail)
      '+${entry.elapsedMs}ms ${entry.event}'
          '${_describeTrailFields(entry.fields)}',
    if (counts.engineEventTrailDropped > 0)
      '…${counts.engineEventTrailDropped} more event(s) dropped '
          '(trail cap reached)',
  ];

  /// [fields] as trailing ` key=value` text, [path]/[source] first under the
  /// shared name `route` since they name the same thing for their own
  /// events — the rest (generation, turnover, ...) follow as the engine
  /// supplied them.
  String _describeTrailFields(Map<String, Object?> fields) {
    if (fields.isEmpty) return '';
    final route = fields['path'] ?? fields['source'];
    final parts = [
      if (route != null) 'route=$route',
      for (final e in fields.entries)
        if (e.key != 'path' && e.key != 'source') '${e.key}=${e.value}',
    ];
    return parts.isEmpty ? '' : ' ${parts.join(' ')}';
  }

  /// Records what the first occurrence of [counter] in this window was, and
  /// nothing after it — a counter that fires every frame must not put a line
  /// per frame on the trail.
  void _crumbOnce(String counter, String detail) {
    if (!_crumbed.add(counter)) return;
    faultLog.crumb('reload', '$_window/$counter: $detail');
  }
}

/// Shared instance every instrumented call site feeds, for the same reason
/// [settleProfiler] is one: the call sites span Riverpod notifiers and plain
/// widget state, with no one owner to thread an instance down from.
final reloadProbe = ReloadProbe();
