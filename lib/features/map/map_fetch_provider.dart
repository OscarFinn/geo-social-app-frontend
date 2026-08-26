/// `MapNotifier`/`mapDataProvider` — the unified replacement for
/// `detail_points_provider.dart` + `discovery_fetch_provider.dart` over the
/// binary `/map` (v4), `/map/delta` (v5) and `/map/stats` (v6) endpoints.
///
/// A GPS trigger runs an adaptive banded sweep: closest-first concentric
/// rings, each band's outer radius sized by [BandPlanner] from the previous
/// band's own measured cost, so a dense area shrinks its own bands instead
/// of blowing the round-trip budget. Every band paints on arrival — see
/// [MapState.isSweeping].
library;

import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:geolocator/geolocator.dart';

import 'package:geo_social/core/codec/wire_types.dart';
import 'package:geo_social/core/location/location_provider.dart';
import 'package:geo_social/core/models/far_cell.dart';
import 'package:geo_social/core/models/near_point.dart';
import 'package:geo_social/core/models/near_point_columns.dart';
import 'package:geo_social/core/network/app_failure.dart';
import 'package:geo_social/core/observability/fault_log.dart';
import './band_planner.dart';
import './map_api.dart';
import 'package:geo_social/core/network/health.dart';

// ── Constants ─────────────────────────────────────────────────────────────────

/// Minimum GPS movement before a delta sweep is triggered.
const kMovementThresholdMetres = 50.0;

/// Server-enforced readable radius around the user's position.
const kNearRadius = 500.0;

/// If the user jumps further than this the old and new readable discs barely
/// overlap, so a full sweep is cheaper and more payload-efficient than a
/// delta — backend benchmarking found a little past the radius is where a
/// full sweep starts winning.
const kNonOverlapDistanceMetres = kNearRadius * 1.1;

/// First band of a sweep targets a tight round-trip so the closest content
/// paints fast; every band after it relaxes the target since something is
/// already on screen.
const _kFirstBandTargetRttMs = 500;
const _kLaterBandTargetRttMs = 2000;

// ── State ─────────────────────────────────────────────────────────────────────

class MapState {
  const MapState({
    required this.near,
    required this.far,
    required this.isLoading,
    required this.isSweeping,
    this.lastFetchPosition,
    this.sweepPosition,
    this.lastFailure,
  });

  MapState.initial()
    : near = NearPointColumns.empty,
      far = const <FarCell>[],
      isLoading = true,
      isSweeping = false,
      lastFetchPosition = null,
      sweepPosition = null,
      lastFailure = null;

  /// Readable-disc posts, column-major.
  final NearPointColumns near;

  /// Far-cell pulse/patina grid. Band 1 of every full sweep replaces this
  /// wholesale; a delta sweep merges into it by `cellId`.
  final List<FarCell> far;

  /// True until the first band of the very first sweep has painted; never
  /// flips true again afterwards. Answers "is there anything to show", not
  /// "is a fetch in flight" — that's [isSweeping].
  final bool isLoading;

  /// True while the current sweep still has bands outstanding.
  final bool isSweeping;

  final Position? lastFetchPosition;

  /// The centre of the in-flight or most recent sweep — set when a sweep
  /// starts, with no completion guarantee. Exists so consumers that need a
  /// data-centre origin (e.g. clustering) don't couple to
  /// [lastFetchPosition]'s commit-on-success invariant.
  final Position? sweepPosition;

  /// The most recently classified network/decode failure, if the last sweep
  /// or score refresh hit one; null once a clean sweep has cleared it.
  /// Display is a separate task — this only captures the typed condition.
  final AppFailure? lastFailure;

  /// [lastFailure] is the one field that must be settable *back* to null — a
  /// transient blip that could never be cleared would strand the app
  /// reporting a failure forever. `??` cannot express that, so an explicit
  /// sentinel distinguishes "not passed" from "passed null".
  MapState copyWith({
    NearPointColumns? near,
    List<FarCell>? far,
    bool? isLoading,
    bool? isSweeping,
    Position? lastFetchPosition,
    Position? sweepPosition,
    Object? lastFailure = _unchanged,
  }) => MapState(
    near: near ?? this.near,
    far: far ?? this.far,
    isLoading: isLoading ?? this.isLoading,
    isSweeping: isSweeping ?? this.isSweeping,
    lastFetchPosition: lastFetchPosition ?? this.lastFetchPosition,
    sweepPosition: sweepPosition ?? this.sweepPosition,
    lastFailure: identical(lastFailure, _unchanged)
        ? this.lastFailure
        : lastFailure as AppFailure?,
  );
}

const _unchanged = Object();

// ── Providers ─────────────────────────────────────────────────────────────────

final mapApiProvider = Provider<MapApi>(
  (ref) => const HttpMapApi(),
  name: 'mapApi',
);

/// Overridable so tests can force deterministic banding via a lowered
/// [BandPlanner.coldStartOuter] instead of relying on emergent density
/// feedback.
final mapBandPlannerProvider = Provider<BandPlanner>(
  (ref) => BandPlanner(),
  name: 'mapBandPlanner',
);

// ── Notifier ──────────────────────────────────────────────────────────────────

/// Riverpod re-runs [build] on this same instance when the provider is
/// invalidated, so every field below outlives a build and is reset there.
class MapNotifier extends Notifier<MapState> {
  bool _disposed = false;
  late BandPlanner _planner;

  /// Delta-sweep cursor: the first call's `baseTime`, committed only once a
  /// sweep completes without being cancelled. `null` means "no committed
  /// sweep yet" — [_onPosition] treats that the same as a first GPS fix,
  /// since [MapState.lastFetchPosition] is only ever set alongside it.
  int? _since;

  /// Stats-poll cursor. Only ever advanced by a completed full sweep or by
  /// [refreshScores] itself — a delta sweep does not touch it, mirroring
  /// the old notifiers (a delta's content is disc membership, not scores).
  int? _statsSince;

  /// An aborted delta sweep can't be trusted to have covered the whole disc
  /// (a later delta only carries *changes*, it can't repair rings that were
  /// never swept), so it forces the next trigger to run a full sweep.
  bool _needsFullResync = false;

  /// Cancellation is a generation counter, not a `CancelToken`: a new
  /// trigger bumps this, and the in-flight loop notices right after its
  /// next await and stops silently. Bands already applied before the bump
  /// stay applied — no rollback.
  int _generation = 0;

  @override
  MapState build() {
    _disposed = false;
    _since = null;
    _statsSince = null;
    _needsFullResync = false;
    // Bumped rather than reset: the cancellation check compares generations by
    // inequality, so restarting the count would let the next sweep's increment
    // land back on an in-flight one's captured value and let its bands through.
    _generation++;

    ref.onDispose(() => _disposed = true);
    _planner = ref.read(mapBandPlannerProvider);
    ref.listen(locationProvider, (_, next) {
      next.whenData(_onPosition);
    });

    return MapState.initial();
  }

  void _onPosition(Position position) {
    final lastFetch = state.lastFetchPosition;

    if (lastFetch == null) {
      _fullSweep(position, teleport: false);
      return;
    }

    final dist = Geolocator.distanceBetween(
      lastFetch.latitude,
      lastFetch.longitude,
      position.latitude,
      position.longitude,
    );
    final teleport = dist > kNonOverlapDistanceMetres;

    if (_needsFullResync || teleport) {
      _fullSweep(position, teleport: teleport);
      return;
    }

    if (dist > kMovementThresholdMetres) {
      _deltaSweep(position, lastFetch);
      return;
    }

    // A sub-threshold move fires no sweep, so it can't ride a sweep's own
    // start-filter — trim the trailing edge immediately instead.
    final filtered = _filterToDisc(state.near, position);
    if (!identical(filtered, state.near)) {
      _set(state.copyWith(near: filtered));
    }
  }

  Future<void> _fullSweep(Position position, {required bool teleport}) {
    // Density/band-walk only carry stale meaning across a teleport — the
    // network/server estimators stay valid anywhere. See BandPlanner docs.
    if (teleport) _planner.resetDensity();
    _planner.startSweep();
    return _sweep(position: position, prevPosition: null);
  }

  Future<void> _deltaSweep(Position position, Position prevPosition) {
    _planner.startSweep();
    return _sweep(position: position, prevPosition: prevPosition);
  }

  /// Shared band loop for both `/map` and `/map/delta`: band 1 uses
  /// `inner: 0` (this is what makes the server include `FAR_CELLS`); each
  /// later band's `inner` is the previous band's `outer`. Once
  /// [BandPlanner.planNext] reaches [kNearRadius] the `outer` param is
  /// omitted (the server clamps there) and that band is the last — in
  /// production this makes the common, already-warm case a single call.
  /// [prevPosition] non-null selects the delta endpoint; null selects the
  /// full one.
  Future<void> _sweep({
    required Position position,
    required Position? prevPosition,
  }) async {
    final isDelta = prevPosition != null;
    final myGeneration = ++_generation;
    final api = ref.read(mapApiProvider);
    // Invariant: lastFetchPosition and _since are only ever committed
    // together (see the end of this method), so a delta sweep — only
    // triggered when lastFetchPosition is non-null — always has a cursor.
    final since = isDelta ? _since! : null;

    // Evicted here, once per sweep, ahead of the first band's await: a full
    // sweep's per-band ring-replace only reaches points inside some band's
    // own annulus, so a point past every band (the old city after a
    // teleport) would otherwise survive indefinitely. filterWhere returns
    // the same instance when nothing's out of range, so an in-disc sweep
    // leaves near untouched and never needlessly clears the cluster memo.
    _set(
      state.copyWith(
        isSweeping: true,
        sweepPosition: position,
        near: _filterToDisc(state.near, position),
      ),
    );

    var inner = 0.0;
    int? firstBaseTime;
    var aborted = false;
    AppFailure? failure;

    try {
      // seam: a sweep with no working health probe has no realistic chance
      // of landing anyway, so the first band waits on it rather than
      // guessing an rtt baseline.
      final healthRttMs = await ref
          .read(networkHealthProvider.notifier)
          .ensureFresh();
      if (_generation != myGeneration) {
        // A newer GPS trigger landed while the probe was in flight.
        aborted = true;
      } else {
        var bandIndex = 0;
        var lostPlannerFeedback = false;
        while (true) {
          final bool omitOuter;
          final double outer;
          if (lostPlannerFeedback) {
            // A band that came back without Server-Timing gave the planner
            // nothing to budget from, so adaptive banding can stall below
            // kNearRadius; fetch the whole remaining disc in one call.
            omitOuter = true;
            outer = kNearRadius;
          } else {
            final targetRttMs = bandIndex == 0
                ? _kFirstBandTargetRttMs
                : _kLaterBandTargetRttMs;
            final rawOuter = _planner.planNext(
              targetRttMs,
              healthRttMs: healthRttMs,
              isFirstBand: bandIndex == 0,
            );
            omitOuter = rawOuter >= kNearRadius;
            outer = min(rawOuter, kNearRadius);
          }

          final stopwatch = Stopwatch()..start();
          final _BandResult band;
          if (isDelta) {
            final result = await api.getMapDelta(
              lat: position.latitude,
              lng: position.longitude,
              prevLat: prevPosition.latitude,
              prevLng: prevPosition.longitude,
              since: DateTime.fromMillisecondsSinceEpoch(
                since! * 1000,
                isUtc: true,
              ),
              inner: inner,
              outer: omitOuter ? null : outer,
            );
            stopwatch.stop();
            if (_generation != myGeneration) {
              aborted = true;
              break;
            }
            band = _BandResult.fromDelta(result);
          } else {
            final result = await api.getMap(
              lat: position.latitude,
              lng: position.longitude,
              inner: inner,
              outer: omitOuter ? null : outer,
            );
            stopwatch.stop();
            if (_generation != myGeneration) {
              aborted = true;
              break;
            }
            band = _BandResult.fromFull(result);
          }

          firstBaseTime ??= band.baseTime;

          if (band.serverTimeMs != null) {
            final annulusArea = pi * (outer * outer - inner * inner);

            _planner.record(
              rttMs: stopwatch.elapsedMicroseconds / 1000,
              serverTimeMs: band.serverTimeMs!,
              payloadBytes: band.payloadBytes,
              areaFetchedM2: annulusArea,
              healthRttMs: healthRttMs,
              isFirstBand: bandIndex == 0,
            );
          }

          lostPlannerFeedback = band.serverTimeMs == null;

          if (isDelta) {
            _applyDeltaBand(band);
          } else {
            _applyFullBand(
              centre: position,
              inner: inner,
              outer: outer,
              band: band,
              isFirstBand: bandIndex == 0,
            );
          }

          if (omitOuter) break;
          inner = outer;
          bandIndex++;
        }
      }
    } catch (e, st) {
      // Network error mid-sweep: leave already-applied bands in place, no
      // cursor advance — same treatment as a cancellation.
      failure = AppFailure.from(e);
      faultLog.report(e, st, context: 'mapFetch.sweep');
      aborted = true;
    }

    if (aborted) {
      if (isDelta) _needsFullResync = true;
      // A newer sweep may already own `state` — only this generation may
      // touch it.
      if (_generation == myGeneration) {
        _set(state.copyWith(isSweeping: false, lastFailure: failure));
      }
      return;
    }

    _since = firstBaseTime;
    // Only a full sweep proves the whole disc is covered again — a
    // successful delta right after an aborted one doesn't retroactively
    // repair the rings the abort left unswept, so it must not clear the
    // resync request.
    if (!isDelta) {
      _statsSince = firstBaseTime;
      _needsFullResync = false;
    }
    _set(
      state.copyWith(
        isSweeping: false,
        lastFetchPosition: position,
        lastFailure: null,
      ),
    );
  }

  /// Ring-replace: drops held near points inside `[inner, outer]` of
  /// [centre] and inserts the band's; band 1's far section (present
  /// whenever `inner == 0`) replaces far state wholesale.
  void _applyFullBand({
    required Position centre,
    required double inner,
    required double outer,
    required _BandResult band,
    required bool isFirstBand,
  }) {
    final kept = state.near.filterWhere((i) {
      final d = Geolocator.distanceBetween(
        centre.latitude,
        centre.longitude,
        state.near.lats[i],
        state.near.lngs[i],
      );
      return d < inner || d > outer;
    });
    final updatedNear = kept.upsertAll(band.near);
    final updatedFar = (isFirstBand && band.far != null)
        ? band.far!
        : state.far;

    _set(state.copyWith(near: updatedNear, far: updatedFar, isLoading: false));
  }

  /// Applies a delta band strictly by section presence: `near` upserts by
  /// id, non-null `removedPoints`/`removedCells` remove, non-null `far`
  /// merges by `cellId`. A `null` section is a no-op, never "cleared".
  void _applyDeltaBand(_BandResult band) {
    var updatedNear = state.near.upsertAll(band.near);
    if (band.removedPoints != null) {
      updatedNear = updatedNear.removeIds(band.removedPoints!.toSet());
    }

    var updatedFar = state.far;
    if (band.far != null) {
      updatedFar = _mergeFar(updatedFar, band.far!);
    }
    if (band.removedCells != null) {
      final removed = band.removedCells!.toSet();
      updatedFar = [
        for (final c in updatedFar)
          if (!removed.contains(c.cellId)) c,
      ];
    }

    _set(state.copyWith(near: updatedNear, far: updatedFar, isLoading: false));
  }

  NearPointColumns _filterToDisc(NearPointColumns near, Position centre) =>
      near.filterWhere(
        (i) =>
            Geolocator.distanceBetween(
              centre.latitude,
              centre.longitude,
              near.lats[i],
              near.lngs[i],
            ) <=
            kNearRadius,
      );

  /// Polls `/map/stats` for score/far updates since the last committed full
  /// sweep or the previous poll. Unlike a delta sweep's sections, every
  /// section here is fully reconciled on every call, so `null` means
  /// "nothing changed", not "not resent".
  Future<void> refreshScores() async {
    final position = state.lastFetchPosition;
    final since = _statsSince;
    if (position == null || since == null) return;

    try {
      final result = await ref
          .read(mapApiProvider)
          .getMapStats(
            lat: position.latitude,
            lng: position.longitude,
            since: DateTime.fromMillisecondsSinceEpoch(
              since * 1000,
              isUtc: true,
            ),
          );

      _statsSince = result.baseTime;

      var near = state.near;
      final stats = result.pointStats;
      if (stats != null && stats.isNotEmpty) {
        near = _applyScores(near, stats);
      }

      var far = state.far;
      if (result.far != null) {
        far = _mergeFar(far, result.far!);
      }
      if (result.removedCells != null) {
        final removed = result.removedCells!.toSet();
        far = [
          for (final c in far)
            if (!removed.contains(c.cellId)) c,
        ];
      }

      if (!identical(near, state.near) || !identical(far, state.far)) {
        _set(state.copyWith(near: near, far: far));
      }
    } catch (e, st) {
      // Leave scores in place on network error.
      faultLog.report(e, st, context: 'mapFetch.refreshScores');
      _set(state.copyWith(lastFailure: AppFailure.from(e)));
    }
  }

  NearPointColumns _applyScores(
    NearPointColumns near,
    List<PointStatRow> stats,
  ) {
    final scoreById = {for (final s in stats) s.id: s.score};
    var changed = false;
    final newScores = Int32List.fromList(near.scores);
    for (var i = 0; i < near.length; i++) {
      final score = scoreById[near.ids[i]];
      if (score != null && score != newScores[i]) {
        newScores[i] = score;
        changed = true;
      }
    }
    if (!changed) return near;
    return NearPointColumns(
      ids: near.ids,
      lats: near.lats,
      lngs: near.lngs,
      scores: newScores,
      publishedAtTimestamps: near.publishedAtTimestamps,
      flags: near.flags,
    );
  }

  List<FarCell> _mergeFar(List<FarCell> existing, List<FarCell> incoming) {
    final byId = {for (final c in existing) c.cellId: c};
    for (final c in incoming) {
      byId[c.cellId] = c;
    }
    return byId.values.toList();
  }

  /// Applies a friend-resync patch under [_applyDeltaBand]'s section-presence
  /// rules. Out-of-band: it never represents disc coverage, so it must not
  /// touch `_since`, `_statsSince`, `_needsFullResync`, or `_generation`.
  void applyFriendResync(MapDeltaResult result) {
    _applyDeltaBand(_BandResult.fromDelta(result));
  }

  /// Inserts a just-created post directly into the readable disc — used by
  /// the create-post landing flow. The create response is already
  /// authoritative, so this does not trigger a fetch. Merges by id (never
  /// wipe-and-replace) so a later natural fetch reconciles it instead of
  /// transiently dropping it.
  void insertOptimistic(NearPoint point) {
    final single = NearPointColumns(
      ids: [point.id],
      lats: Float64List.fromList([point.lat]),
      lngs: Float64List.fromList([point.lng]),
      scores: Int32List.fromList([point.score]),
      publishedAtTimestamps: Int64List.fromList([
        point.publishedAt.millisecondsSinceEpoch ~/ 1000,
      ]),
      flags: Uint8List.fromList([_packFlags(point)]),
    );
    _set(state.copyWith(near: state.near.upsertAll(single)));
  }

  int _packFlags(NearPoint point) {
    var flags = 0;
    if (point.isFriend) flags |= 1 << 0;
    if (point.isOwn) flags |= 1 << 1;
    flags |= (point.visibility.index & 3) << 2;
    flags |= (point.postType.index & 3) << 4;
    return flags;
  }

  void _set(MapState next) {
    if (!_disposed) state = next;
  }
}

final mapDataProvider = NotifierProvider<MapNotifier, MapState>(
  MapNotifier.new,
  name: 'points',
);

/// One band's response, normalised across `/map` and `/map/delta` so the
/// sweep loop can apply either through the same code path.
class _BandResult {
  const _BandResult({
    required this.baseTime,
    required this.near,
    required this.far,
    required this.removedPoints,
    required this.removedCells,
    required this.payloadBytes,
    required this.serverTimeMs,
  });

  factory _BandResult.fromFull(MapResult r) => _BandResult(
    baseTime: r.header.baseTime,
    near: r.near,
    far: r.far,
    removedPoints: null,
    removedCells: null,
    payloadBytes: r.payloadBytes,
    serverTimeMs: r.serverTimeMs,
  );

  factory _BandResult.fromDelta(MapDeltaResult r) => _BandResult(
    baseTime: r.header.baseTime,
    near: r.near,
    far: r.far,
    removedPoints: r.removedPoints,
    removedCells: r.removedCells,
    payloadBytes: r.payloadBytes,
    serverTimeMs: r.serverTimeMs,
  );

  final int baseTime;
  final NearPointColumns near;
  final List<FarCell>? far;
  final List<String>? removedPoints;
  final List<String>? removedCells;
  final int payloadBytes;
  final double? serverTimeMs;
}
