import 'dart:async';
import 'dart:collection';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:geo_social/core/auth/auth_provider.dart';
import 'package:geo_social/core/engines/clustering/cluster_rows.dart';
import 'package:geo_social/core/engines/clustering/greedy_clusterer.dart'
    show ClusterSort;
import 'package:geo_social/core/engines/clustering/marker_cluster.dart';
import 'package:geo_social/core/engines/clustering/projection.dart';
import 'package:geo_social/core/engines/clustering/zoom_radius.dart';
import 'package:geo_social/core/filter/filter_provider.dart';
import 'package:geo_social/core/filter/filter_scope.dart';
import 'package:geo_social/core/filter/filter_state.dart';
import 'package:geo_social/core/models/near_point_columns.dart';
import 'package:geo_social/core/observability/fault_log.dart';
import 'package:geo_social/core/observability/instrumentation.dart';
import './cluster_bin_provider.dart';
import './cluster_worker.dart';
import './cluster_worker_session.dart';
import './map_director_provider.dart';
import './map_fetch_provider.dart';
import './map_sort_provider.dart';

// ── Clusters (flat fixed-radius greedy pass, off the UI isolate) ───────────

/// Identifies "what clustering result is wanted right now" — a memo key and
/// the shape of a worker request alike. [generation] is bumped only when
/// [ClustersNotifier] sees a new `near` instance (see its doc), so two keys
/// with equal [sort]/[bin]/origin/[filter]/[drillScope] but different
/// [generation]s describe the same query intent over data that has since
/// moved on — the distinction [ClustersNotifier]'s stale-reply handling keys
/// off of. [drillScope] carries the drill's full identity (seed + member
/// set, per [ClusterDrillScope.==]) — a deeper drill can inherit its
/// parent's seed id, so seed alone would memo-hit the parent's rows; the
/// radius that identity implies still depends on `near`'s content, which
/// [generation] already covers.
typedef _ClusterKey = ({
  int generation,
  double originLat,
  double originLng,
  ClusterSort sort,
  int bin,
  FilterState filter,
  ClusterDrillScope? drillScope,
});

/// `_ClusterKey.bin` while a drill is active — the subdivision radius comes
/// from the scope's spread ([ClustersNotifier._drillRadiusMetres]), not the
/// camera bin, so a bin change mid-drill (e.g. panning while a post detail
/// sits over the drill) must key identically to before it and hit the memo
/// rather than reading as a new query intent. No real bin value reaches this
/// low ([kMinZoomBin] is the floor), so it can't collide.
const _kDrillBinSentinel = -1;

/// One memoized clustering pass: the worker's row-index result plus the
/// radius it was computed at — cached together so a memo hit can
/// [materializeClusters] without re-deriving the drill radius (see
/// [ClustersNotifier._drillRadiusMetres]).
typedef _MemoEntry = ({ClusterRows rows, double radiusMetres});

/// Cluster markers over the full readable disc — or, while a cluster drill
/// is active ([MapDirector.drillScope]), over just that cluster's members —
/// with a single fixed-radius greedy pass run on [clusterWorkerProvider]'s
/// worker isolate instead of the UI isolate. Browse radius comes from the
/// live [clusterBinProvider] bin; a drill instead subdivides at a radius
/// derived from the scope's own spread (see [_drillRadiusMetres]) and scopes
/// the sweep to the drilled members (intersected with any active filter).
///
/// Stays a synchronous `List<MarkerCluster>` on the outside, not an
/// `AsyncValue`: [build] always returns immediately — a memo hit
/// materializes and returns fresh data, a miss returns the last-good list
/// and schedules a worker recompute that lands later via a direct `state =`
/// write. Consumers never see a loading state, only a lag between an input
/// change and the output catching up, which the last-good list papers over.
class ClustersNotifier extends Notifier<List<MarkerCluster>> {
  ClustersNotifier({
    this.maxMemoEntries = 4,
    this.subdivisionDivisor = 3.0,
    double? subdivisionFloorMetres,
  }) : subdivisionFloorMetres =
           subdivisionFloorMetres ?? absorptionRadiusForBin(kMaxZoomBin);

  /// Cap on cached [_MemoEntry]s per point-set generation, LRU-evicted on
  /// insert (a hit refreshes recency too). Bounds worker-result memory to a
  /// predictable size instead of growing with however many `(sort, bin,
  /// filter, drill)` combinations get visited before the point set next
  /// changes.
  final int maxMemoEntries;

  /// A drill's subdivision radius is its scope's spread (seed to farthest
  /// member) divided by this — smaller ⇒ more, tighter clusters within the
  /// drilled cluster. Tunable.
  final double subdivisionDivisor;

  /// Floor under a drill's subdivision radius, so a tight cluster (small
  /// spread) doesn't subdivide down to an unreadable radius. Defaults to the
  /// finest bin's absorption radius — the same floor browse clustering never
  /// goes below.
  final double subdivisionFloorMetres;

  NearPointColumns? _lastNear;
  int _generation = 0;

  /// Lazy id→row index for [_lastNear], built once per generation instead of
  /// on every drill dispatch. Invalidated alongside [_memo] wherever
  /// [_generation] bumps.
  Map<String, int>? _idToRow;

  /// A `LinkedHashMap`'s iteration follows insertion order, and every use
  /// (hit or fresh insert) removes-then-reinserts its entry — so insertion
  /// order doubles as recency order and `keys.first` is always
  /// least-recently-used, with no separate recency list to maintain.
  final LinkedHashMap<_ClusterKey, _MemoEntry> _memo = LinkedHashMap();

  List<MarkerCluster> _lastGood = const [];

  /// The key [build] most recently computed — read back by [_onReply] to
  /// decide whether an in-flight reply still answers what's currently
  /// wanted. `null` while there's nothing to want (empty near / no origin).
  _ClusterKey? _desired;

  _ClusterKey? _inFlightKey;

  /// The single coalescing slot: at most one worker call is ever in flight,
  /// so a desired key that arrives while busy overwrites whatever was
  /// waiting here rather than queuing — a burst of rapid input changes
  /// costs the call already running plus one (the newest ask), never one
  /// per change.
  _ClusterKey? _pending;
  NearPointColumns? _pendingNear;
  ClusterDrillScope? _pendingDrillScope;

  int _nextRequestId = 0;
  bool _disposed = false;
  Completer<void>? _settled;

  @override
  List<MarkerCluster> build() {
    // ref.onDispose fires before every REBUILD, not only at final teardown,
    // so the flag must flip back here: a rebuild re-enters build right after
    // the callback runs, while a true disposal leaves _disposed permanently
    // true — exactly the "no state writes after dispose" guard _onReply and
    // _onError need (mirroring MapNotifier._set, whose build never rebuilds
    // and so never needed this reset).
    _disposed = false;
    ref.onDispose(() => _disposed = true);

    final near = ref.watch(mapDataProvider.select((s) => s.near));
    final sweepPosition = ref.watch(
      mapDataProvider.select((s) => s.sweepPosition),
    );
    // Watching the whole state, not a select: any filter change (including a
    // reset back to the same-looking default) must recluster.
    final rawFilter = ref.watch(filterProvider);
    // Derived, not mutated: a guest payload carries no own/friend flag bits,
    // so honouring a people scope while logged out would silently empty the
    // map. The stored preference stays intact for the next login.
    final isAuthenticated = ref.watch(isAuthenticatedProvider);
    final filter = !isAuthenticated && rawFilter.people != PeopleScope.everyone
        ? rawFilter.copyWith(people: PeopleScope.everyone)
        : rawFilter;
    final sort = ref.watch(mapSortProvider);
    final bin = ref.watch(clusterBinProvider);
    final drillScope = ref.watch(
      mapDirectorProvider.select((d) => d.drillScope),
    );

    if (near.isEmpty || sweepPosition == null) {
      _lastGood = const [];
      _desired = null;
      return const [];
    }

    // Identity, not content equality: a same-content resend (e.g. a
    // coalesced band that turned out to change nothing) must not pay for a
    // wholesale memo clear — content-level dedup already happens off-thread,
    // worker-side (ClusterWorkerSession's own array comparison).
    if (!identical(near, _lastNear)) {
      _generation++;
      _memo.clear();
      _idToRow = null;
      _lastNear = near;
    }

    final key = (
      generation: _generation,
      originLat: sweepPosition.latitude,
      originLng: sweepPosition.longitude,
      sort: sort,
      // Normalized while drilled — see _kDrillBinSentinel.
      bin: drillScope != null ? _kDrillBinSentinel : bin,
      filter: filter,
      drillScope: drillScope,
    );
    _desired = key;

    final cached = _memo.remove(key);
    if (cached != null) {
      _memo[key] = cached; // reinsert refreshes LRU recency on hit too
      final list = materializeClusters(near, cached.rows, cached.radiusMetres);
      _lastGood = list;
      return list;
    }

    _scheduleRecompute(key, near, drillScope);
    return _lastGood;
  }

  void _scheduleRecompute(
    _ClusterKey key,
    NearPointColumns near,
    ClusterDrillScope? drillScope,
  ) {
    if (_inFlightKey != null) {
      _pending = key;
      _pendingNear = near;
      _pendingDrillScope = drillScope;
      return;
    }
    _dispatch(key, near, drillScope);
  }

  void _dispatch(
    _ClusterKey key,
    NearPointColumns near,
    ClusterDrillScope? drillScope,
  ) {
    _inFlightKey = key;
    final client = ref.read(clusterWorkerProvider);
    final requestId = _nextRequestId++;

    final pointsRequest = SetPointsRequest(
      generation: key.generation,
      ids: near.ids,
      lats: near.lats,
      lngs: near.lngs,
      scores: near.scores,
      // The wire already stores seconds (see near_point_columns.dart), so
      // this is a direct pass-through, not a units conversion.
      publishedAtSeconds: near.publishedAtTimestamps,
    );

    final filterRows = scopeRowsFor(near, key.filter);
    final Int32List? scopeRows;
    final double radiusMetres;
    if (drillScope != null) {
      final rows = _resolveDrillRows(drillScope, near, filterRows);
      scopeRows = rows;
      radiusMetres = _drillRadiusMetres(drillScope, near, rows);
    } else {
      scopeRows = filterRows;
      radiusMetres = absorptionRadiusForBin(key.bin);
    }

    final clusterRequest = ClusterRequest(
      requestId: requestId,
      generation: key.generation,
      originLat: key.originLat,
      originLng: key.originLng,
      sort: key.sort,
      radiusMetres: radiusMetres,
      scopeRows: scopeRows,
    );

    spanAsync(
      'cluster.roundTrip',
      () => client.cluster(pointsRequest, clusterRequest),
    ).then(
      (reply) => _onReply(key, near, radiusMetres, reply),
      onError: (Object error, StackTrace stack) => _onError(error, stack),
    );
  }

  /// Row indices in [near] for [scope]'s members, intersected with
  /// [filterRows] when a filter is active. A member id absent from [near]
  /// (a band moved on since the drill was opened) is skipped rather than
  /// erroring.
  Int32List _resolveDrillRows(
    ClusterDrillScope scope,
    NearPointColumns near,
    Int32List? filterRows,
  ) {
    final rowForId = _idToRow ??= <String, int>{
      for (var i = 0; i < near.ids.length; i++) near.ids[i]: i,
    };
    final rows = <int>[
      for (final id in scope.memberIds) ?rowForId[id],
    ];
    if (filterRows == null) {
      rows.sort();
      return Int32List.fromList(rows);
    }
    final keep = filterRows.toSet();
    final intersected = rows.where(keep.contains).toList()..sort();
    return Int32List.fromList(intersected);
  }

  /// The drill's subdivision radius: the farthest [rows] member from
  /// [scope]'s seed, divided by [subdivisionDivisor] and floored at
  /// [subdivisionFloorMetres]. Distance is planar-projected about the seed
  /// (see [LocalProjection]) — accurate at the drill's sub-500 m scale, and
  /// the same metres math the rest of clustering uses.
  double _drillRadiusMetres(
    ClusterDrillScope scope,
    NearPointColumns near,
    Int32List rows,
  ) {
    final projection = LocalProjection(scope.seedLat, scope.seedLng);
    var maxSq = 0.0;
    for (final row in rows) {
      final p = projection.project(near.lats[row], near.lngs[row]);
      final dSq = p.x * p.x + p.y * p.y;
      if (dSq > maxSq) maxSq = dSq;
    }
    final spread = maxSq == 0 ? 0.0 : sqrt(maxSq);
    return max(spread / subdivisionDivisor, subdivisionFloorMetres);
  }

  void _onReply(
    _ClusterKey requestKey,
    NearPointColumns requestNear,
    double radiusMetres,
    ClusterReply reply,
  ) {
    _inFlightKey = null;
    // Mirrors MapNotifier._set: a reply landing after disposal must not
    // write state or reach for a Ref whose provider is gone.
    if (_disposed) return;

    // a reply whose generation trails the current
    // desired one is still served — not dropped — as long as sort/bin/
    // origin/filter/drill still match, because only the data moved on (a
    // fresher band landed) while the query intent itself did not; that's
    // strictly closer to correct than whatever _lastGood is currently
    // showing, and free progressive paint. It is never memoized under a
    // generation it isn't the true answer for. A reply whose sort/bin/
    // origin/filter/drill no longer match is dropped outright — the intent
    // itself moved on, not just the data.
    final desired = _desired;
    final matchesIntent =
        desired != null &&
        desired.sort == requestKey.sort &&
        desired.bin == requestKey.bin &&
        desired.originLat == requestKey.originLat &&
        desired.originLng == requestKey.originLng &&
        desired.filter == requestKey.filter &&
        desired.drillScope == requestKey.drillScope;

    var disposition = 'dropped';
    if (matchesIntent) {
      final list = materializeClusters(requestNear, reply.rows, radiusMetres);
      if (requestKey.generation == desired.generation) {
        _memo[requestKey] = (rows: reply.rows, radiusMetres: radiusMetres);
        if (_memo.length > maxMemoEntries) {
          _memo.remove(_memo.keys.first);
        }
        disposition = 'served+memoized';
      } else {
        disposition = 'served-stale';
      }
      _lastGood = list;
      state = list;
    }

    if (kProfiling) {
      final t = reply.timings;
      debugPrint(
        '[PROFILING] cluster reply req=${reply.requestId} gen=${reply.generation} '
        'n=${requestNear.lats.length} '
        'projectTree=${t.projectTreeMs.toStringAsFixed(1)}ms '
        'sort=${t.sortMs.toStringAsFixed(1)}ms '
        'greedy=${t.greedyMs.toStringAsFixed(1)}ms '
        'assign=${t.assignMs.toStringAsFixed(1)}ms '
        'indexHit=${t.indexCacheHit} rankHit=${t.rankCacheHit} $disposition',
      );
    }

    _dispatchPendingOrSettle();
  }

  void _onError(Object error, StackTrace stack) {
    _inFlightKey = null;
    if (_disposed) return;
    faultLog.report(error, stack, context: 'clusterWorker');
    // No retry loop — the next input change (near/sort/bin/origin) naturally
    // re-requests; _lastGood, and therefore state, stay exactly as they were.
    _dispatchPendingOrSettle();
  }

  void _dispatchPendingOrSettle() {
    final pendingKey = _pending;
    final pendingNear = _pendingNear;
    if (pendingKey != null && pendingNear != null) {
      _pending = null;
      _pendingNear = null;
      final pendingDrillScope = _pendingDrillScope;
      _pendingDrillScope = null;
      _dispatch(pendingKey, pendingNear, pendingDrillScope);
      return;
    }
    final settled = _settled;
    _settled = null;
    settled?.complete();
  }

  /// Completes once no worker compute is in flight and none is queued in the
  /// coalescing slot — an escape hatch for imperative callers (and tests)
  /// that need to wait for a definitive result rather than accept whatever
  /// [state] currently shows.
  Future<void> whenSettled() {
    if (_inFlightKey == null && _pending == null) return Future.value();
    return (_settled ??= Completer<void>()).future;
  }

  /// Test-only: current memo size. The direct, implementation-observable way
  /// to prove a stale-but-served reply was *not* written into the memo — a
  /// generation-stale key never recurs, so a call-count assertion alone
  /// can't distinguish "not memoized" from "memoized but never hit again".
  @visibleForTesting
  int get debugMemoLength => _memo.length;
}

final clustersProvider =
    NotifierProvider<ClustersNotifier, List<MarkerCluster>>(
      ClustersNotifier.new,
      name: 'clusters',
    );
