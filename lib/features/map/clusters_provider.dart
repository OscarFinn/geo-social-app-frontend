import 'dart:async';
import 'dart:collection';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:geo_social/core/auth/auth_provider.dart';
import 'package:geo_social/core/engines/clustering/cluster_rows.dart';
import 'package:geo_social/core/engines/clustering/greedy_clusterer.dart'
    show ClusterSort;
import 'package:geo_social/core/engines/clustering/marker_cluster.dart';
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
/// with equal [sort]/[bin]/origin/[filter] but different [generation]s
/// describe the same query intent over data that has since moved on — the
/// distinction [ClustersNotifier]'s stale-reply handling keys off of.
typedef _ClusterKey = ({
  int generation,
  double originLat,
  double originLng,
  ClusterSort sort,
  int bin,
  FilterState filter,
});

/// Cluster markers over the full readable disc with a single fixed-radius
/// greedy pass, run on [clusterWorkerProvider]'s worker isolate instead of
/// the UI isolate. The radius comes from the cluster bin — [MapDirector
/// .clusterRenderBin] when a cluster panel has frozen it, otherwise the live
/// bin from [clusterBinProvider] — so one clustering path serves both browse
/// and drill-in.
///
/// Stays a synchronous `List<MarkerCluster>` on the outside, not an
/// `AsyncValue`: [build] always returns immediately — a memo hit
/// materializes and returns fresh data, a miss returns the last-good list
/// and schedules a worker recompute that lands later via a direct `state =`
/// write. Consumers never see a loading state, only a lag between an input
/// change and the output catching up, which the last-good list papers over.
class ClustersNotifier extends Notifier<List<MarkerCluster>> {
  ClustersNotifier({this.maxMemoEntries = 4});

  /// Cap on cached [ClusterRows] per point-set generation, LRU-evicted on
  /// insert (a hit refreshes recency too). Bounds worker-result memory to a
  /// predictable size instead of growing with however many `(sort, bin)`
  /// combinations get visited before the point set next changes.
  final int maxMemoEntries;

  NearPointColumns? _lastNear;
  int _generation = 0;

  /// A `LinkedHashMap`'s iteration follows insertion order, and every use
  /// (hit or fresh insert) removes-then-reinserts its entry — so insertion
  /// order doubles as recency order and `keys.first` is always
  /// least-recently-used, with no separate recency list to maintain.
  final LinkedHashMap<_ClusterKey, ClusterRows> _memo = LinkedHashMap();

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
    final frozenBin = ref.watch(
      mapDirectorProvider.select((d) => d.clusterRenderBin),
    );
    final liveBin = ref.watch(clusterBinProvider);
    final bin = frozenBin ?? liveBin;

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
      _lastNear = near;
    }

    final key = (
      generation: _generation,
      originLat: sweepPosition.latitude,
      originLng: sweepPosition.longitude,
      sort: sort,
      bin: bin,
      filter: filter,
    );
    _desired = key;

    final cachedRows = _memo.remove(key);
    if (cachedRows != null) {
      _memo[key] = cachedRows; // reinsert refreshes LRU recency on hit too
      final list = materializeClusters(
        near,
        cachedRows,
        absorptionRadiusForBin(bin),
      );
      _lastGood = list;
      return list;
    }

    _scheduleRecompute(key, near);
    return _lastGood;
  }

  void _scheduleRecompute(_ClusterKey key, NearPointColumns near) {
    if (_inFlightKey != null) {
      _pending = key;
      _pendingNear = near;
      return;
    }
    _dispatch(key, near);
  }

  void _dispatch(_ClusterKey key, NearPointColumns near) {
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
    final clusterRequest = ClusterRequest(
      requestId: requestId,
      generation: key.generation,
      originLat: key.originLat,
      originLng: key.originLng,
      sort: key.sort,
      radiusMetres: absorptionRadiusForBin(key.bin),
      scopeRows: scopeRowsFor(near, key.filter),
    );

    spanAsync(
      'cluster.roundTrip',
      () => client.cluster(pointsRequest, clusterRequest),
    ).then(
      (reply) => _onReply(key, near, reply),
      onError: (Object error, StackTrace stack) => _onError(error, stack),
    );
  }

  void _onReply(
    _ClusterKey requestKey,
    NearPointColumns requestNear,
    ClusterReply reply,
  ) {
    _inFlightKey = null;
    // Mirrors MapNotifier._set: a reply landing after disposal must not
    // write state or reach for a Ref whose provider is gone.
    if (_disposed) return;

    // a reply whose generation trails the current
    // desired one is still served — not dropped — as long as sort/bin/
    // origin/filter still match, because only the data moved on (a fresher
    // band landed) while the query intent itself did not; that's strictly
    // closer to correct than whatever _lastGood is currently showing, and
    // free progressive paint. It is never memoized under a generation it
    // isn't the true answer for. A reply whose sort/bin/origin/filter no
    // longer match is dropped outright — the intent itself moved on, not
    // just the data.
    final desired = _desired;
    final matchesIntent =
        desired != null &&
        desired.sort == requestKey.sort &&
        desired.bin == requestKey.bin &&
        desired.originLat == requestKey.originLat &&
        desired.originLng == requestKey.originLng &&
        desired.filter == requestKey.filter;

    var disposition = 'dropped';
    if (matchesIntent) {
      final radius = absorptionRadiusForBin(requestKey.bin);
      final list = materializeClusters(requestNear, reply.rows, radius);
      if (requestKey.generation == desired.generation) {
        _memo[requestKey] = reply.rows;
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
      _dispatch(pendingKey, pendingNear);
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
