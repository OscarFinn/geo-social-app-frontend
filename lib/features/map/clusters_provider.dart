import 'dart:async';
import 'dart:collection';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:geo_social/core/auth/auth_provider.dart';
import 'package:geo_social/core/engines/clustering/cluster_rows.dart';
import 'package:geo_social/core/engines/clustering/near_point_clusterer.dart'
    show ClusterSort;
import 'package:geo_social/core/engines/clustering/marker_cluster.dart';
import 'package:geo_social/core/engines/clustering/zoom_radius.dart';
import 'package:geo_social/core/filter/filter_provider.dart';
import 'package:geo_social/core/filter/filter_scope.dart';
import 'package:geo_social/core/filter/filter_state.dart';
import 'package:geo_social/core/models/near_point_columns.dart';
import 'package:geo_social/core/observability/drill_profile.dart';
import 'package:geo_social/core/observability/fault_log.dart';
import 'package:geo_social/core/observability/instrumentation.dart';
import 'package:geo_social/core/observability/marker_profile.dart';
import 'package:geo_social/core/observability/memory_probe_provider.dart';
import 'package:geo_social/core/observability/settle_profile.dart';
import './cluster_bin_provider.dart';
import './cluster_worker.dart';
import './cluster_worker_session.dart';
import './map_director_provider.dart';
import './map_fetch_provider.dart';
import './map_sort_provider.dart';

// ── Clusters (flat fixed-radius clustering pass, off the UI isolate) ───────────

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
/// from the drilled cell's own sub-layer, not the camera bin, so a mid-drill
/// bin change keys identically and hits the memo. No real bin value reaches
/// this low, so it can't collide.
const _kDrillBinSentinel = -1;

/// One memoized clustering pass: the worker's row-index result plus the
/// radius it was computed at — cached together so a memo hit can
/// [materializeClusters] without re-deriving what the pass was run with.
typedef _MemoEntry = ({ClusterRows rows, double radiusMetres});

/// What a dispatched worker call is *for* — threaded through the dispatch
/// continuation to [ClustersNotifier._onReply]/`_onError`, which need it to
/// decide whether a landing counts as the displayed result and how a
/// failure is handled (see the "Ladder drain" plan section).
enum _Purpose {
  /// A ladder-drain background warm — never parks in `_pending`, and a
  /// failure only retries if it turns out to be the bin that's displayed.
  warm,

  /// The recompute behind what's currently on screen.
  displayed,
}

/// Cluster markers over the full readable disc — or, while a cluster drill
/// is active ([MapDirector.drillScope]), over just that cluster's members —
/// with a single fixed-radius clustering pass run on [clusterWorkerProvider]'s
/// worker isolate instead of the UI isolate. Browse radius comes from the
/// live [clusterBinProvider] bin; a drill instead assigns to the sub-cells
/// the pass above it already chose, at the radius they were chosen at, over
/// the drilled members (intersected with any active filter).
///
/// Stays a synchronous `List<MarkerCluster>` rather than an `AsyncValue`:
/// [build] always returns immediately, a memo hit with fresh data and a miss
/// with the last-good list plus a scheduled worker recompute that lands via a
/// direct `state =` write. Consumers see no loading state, only a lag between
/// an input change and the output catching up.
class ClustersNotifier extends Notifier<List<MarkerCluster>> {
  ClustersNotifier({
    int? maxMemoEntries,
    this.subdivisionDivisor = kSubdivisionDivisor,
    double? subdivisionFloorMetres,
  }) : maxMemoEntries =
           maxMemoEntries ?? kClusterBinBoundariesMetres.length + 2,
       subdivisionFloorMetres =
           subdivisionFloorMetres ?? kSubdivisionFloorMetres;

  /// Cap on cached [_MemoEntry]s per point-set generation, LRU-evicted on
  /// insert (a hit refreshes recency too). Defaults to the full bin ladder
  /// plus one drill slot ([kClusterBinBoundariesMetres]'s length + 2 —
  /// currently 14 browse bins + 1 drill), so a fully warmed ladder (see
  /// [warm]) never has to evict its own entries — never hand-pinned to a
  /// number the table can drift from. Tests that need eviction pin their
  /// own small explicit value instead.
  final int maxMemoEntries;

  /// A cell subdivides at its own reach divided by this — smaller ⇒ more,
  /// tighter cells one layer down. Forwarded to every request, so the whole
  /// hierarchy is built to one rule. Tunable.
  final double subdivisionDivisor;

  /// Floor under any subdivision radius, so a tight cell doesn't subdivide
  /// down to an unreadable grain. Defaults to the finest bin's absorption
  /// radius — the same floor browse clustering never goes below.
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

  /// Keys whose [_memo] entry is [prepareDrill]'s placeholder, not a real
  /// pass; cleared when any reply lands for the key.
  final Set<_ClusterKey> _placeholderKeys = {};

  List<MarkerCluster> _lastGood = const [];

  /// What [_lastGood] was built from, index-aligned with it — kept even for
  /// served-stale replies so a tap can still name their members.
  ServedClusterRows? _served;

  /// The drill a tap has lined up and the layer it will show, handed over by
  /// [prepareDrill] and folded into [_memo] the moment that drill becomes the
  /// active one — so the first paint of a drill is a memo hit.
  ClusterDrillScope? _preparedScope;
  _MemoEntry? _preparedEntry;

  /// The key [_lastGood] was materialized from. A rebuild that lands on the
  /// same key wants the same clusters, and the memo holds row indices rather
  /// than the clusters built from them — so without this a memo hit rebuilds
  /// every [MarkerCluster] and hands back a list Riverpod reads as new.
  _ClusterKey? _lastGoodKey;

  /// The key [build] most recently computed — read back by [_onReply] to
  /// decide whether an in-flight reply still answers what's currently
  /// wanted. `null` while there's nothing to want (empty near / no origin).
  _ClusterKey? _desired;

  _ClusterKey? _inFlightKey;

  /// The drill scope [drillProfiler] currently has a trip open for, so a
  /// rebuild that changes nothing about the drill doesn't restart its clock.
  ClusterDrillScope? _profiledDrillScope;

  ClusterDrillScope? _servedDrillScope;

  /// The drill scope the list currently on offer actually answers for — null
  /// at browse level. It trails [MapDirector.drillScope] for exactly as long
  /// as a scope change is in flight: [build] returns its last-good list on a
  /// memo miss, so from the director switching scope until the worker's reply
  /// lands, what everything downstream is deriving from belongs to the level
  /// being left. `MapEngineHost` reads the gap to hold the outgoing marker
  /// set across that window.
  ClusterDrillScope? get servedDrillScope => _servedDrillScope;

  /// What the current list was built from — captured by the ghost layer so
  /// it can keep answering for clusters this notifier has moved past.
  ServedClusterRows? get served => _served;

  /// Where [cluster] came from — the serve it was materialized from and its
  /// position in it — or null when it isn't one of the clusters currently
  /// served (a ghost from a level already left, or a list since replaced).
  ({ServedClusterRows rows, int index})? locate(MarkerCluster cluster) {
    final served = _served;
    if (served == null) return null;
    final index = _lastGood.indexOf(cluster);
    if (index == -1) return null;
    return (rows: served, index: index);
  }

  /// [cluster]'s member post ids, read from its own slice of the rows it was
  /// materialized from — null when [locate] can't place it.
  List<String>? memberIdsOf(MarkerCluster cluster) {
    final located = locate(cluster);
    if (located == null) return null;
    return memberIdsIn(located.rows, located.index);
  }

  /// Lines up the drill a tap on [cluster] is about to open, so its first
  /// paint comes from the layer the cell already carries instead of a worker
  /// round trip. [memberIds] must be the drill scope's own list. No-op
  /// unless [source] is the resident point set.
  void prepareDrill(
    ServedClusterRows source,
    int index,
    MarkerCluster cluster,
    List<String> memberIds,
  ) {
    _preparedScope = null;
    _preparedEntry = null;
    if (!identical(source.points, _lastNear)) return;
    final rows = source.subLayerRowsAt(index);
    if (rows == null) return;
    _preparedScope = ClusterDrillScope(
      leaderId: cluster.leader.id,
      memberIds: memberIds,
      leaderLat: cluster.leader.lat,
      leaderLng: cluster.leader.lng,
    );
    _preparedEntry = (
      rows: rows,
      radiusMetres: subLayerIn(source, index).radiusMetres,
    );
  }

  /// The sub-cells the cluster at [index] carries: site post ids, claimed
  /// reaches, selection radius. Ids rather than rows, because what this
  /// feeds outlives the generation the rows are numbered in.
  ({List<String> siteIds, List<double> claimSpreads, double radiusMetres})
  subLayerIn(ServedClusterRows source, int index) {
    final rows = source.rows;
    if (index >= rows.subOffsets.length - 1) {
      return (siteIds: const [], claimSpreads: const [], radiusMetres: 0);
    }
    final lo = rows.subOffsets[index];
    final hi = rows.subOffsets[index + 1];
    return (
      siteIds: [
        for (var i = lo; i < hi; i++) source.points.ids[rows.subSiteRows[i]],
      ],
      claimSpreads: [for (var i = lo; i < hi; i++) rows.subClaimSpreads[i]],
      radiusMetres: subdivisionRadiusMetres(
        rows.claimSpreads[index],
        divisor: subdivisionDivisor,
        floorMetres: subdivisionFloorMetres,
      ),
    );
  }

  /// The member post ids of [source]'s cluster at [index] — the one derive
  /// every caller goes through, so the tap path's cost has a single span
  /// whichever level the cluster came from.
  List<String> memberIdsIn(ServedClusterRows source, int index) {
    final stopwatch = markerProfiler.running ? (Stopwatch()..start()) : null;
    final ids = source.memberIdsAt(index);
    if (stopwatch != null) {
      markerProfiler.recordSpan(
        SpanName.tapMemberDerive,
        stopwatch.elapsedMicroseconds / 1000,
      );
    }
    return ids;
  }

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

  /// Maintained by `map_screen`: true whenever the camera is mid-gesture (or
  /// its state isn't yet known — see the default below), gating the ladder
  /// drain off. Defaults `true` rather than "idle" specifically so a
  /// provider-level test, which never touches the camera hooks at all,
  /// never trips background warming its dispatch-count assertions don't
  /// expect — the drain only ever wakes up after `map_screen`'s first real
  /// [markCameraIdle] call.
  bool _cameraBusy = true;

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
    final isAuthenticated = ref.watch(authSignedInProvider);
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
      _lastGoodKey = null;
      _served = null;
      _desired = null;
      // There is nothing for any scope to answer, so no scope change is
      // outstanding either -- an empty map here is the real result, not a
      // level in transit.
      _servedDrillScope = drillScope;
      return const [];
    }

    // Identity, not content equality: a same-content resend (e.g. a
    // coalesced band that turned out to change nothing) must not pay for a
    // wholesale memo clear — content-level dedup already happens off-thread,
    // worker-side (ClusterWorkerSession's own array comparison).
    if (!identical(near, _lastNear)) {
      _generation++;
      _memo.clear();
      _placeholderKeys.clear();
      _idToRow = null;
      _preparedScope = null;
      _preparedEntry = null;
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

    // Trip clock starts here rather than at the panel push: this is the first
    // moment the drill is a thing the cluster pipeline owes an answer for.
    if (drillScope != _profiledDrillScope) {
      _profiledDrillScope = drillScope;
      if (drillScope == null) {
        drillProfiler.abandonTrip();
      } else {
        drillProfiler.beginTrip(memberCount: drillScope.memberIds.length);
      }
    }

    // The tap that opened this drill already handed over the layer the cell
    // was carrying, so the first paint is a memo hit rather than a round trip.
    if (drillScope != null && _preparedScope == drillScope) {
      if (!_memo.containsKey(key)) {
        _memo[key] = _preparedEntry!;
        _placeholderKeys.add(key);
      }
      _preparedScope = null;
      _preparedEntry = null;
    }

    final cached = _memo.remove(key);
    markerProfiler.recordBinCache(
      warm: cached != null,
      bin: key.bin,
      drill: key.drillScope != null,
      generation: key.generation,
    );
    if (cached != null) {
      _memo[key] = cached; // reinsert refreshes LRU recency on hit too
      List<MarkerCluster> list;
      if (key == _lastGoodKey) {
        list = _lastGood;
      } else {
        // A memo hit still pays _materialize's full O(N) cost (see its own
        // doc) -- and unlike a worker reply landing, this one runs
        // synchronously inside build(), so it needs its own span rather than
        // folding into SpanName.clusterApply.
        final stopwatch = markerProfiler.running
            ? (Stopwatch()..start())
            : null;
        final memberIdsStopwatch = markerProfiler.running ? Stopwatch() : null;
        list = _materialize(
          near,
          cached.rows,
          cached.radiusMetres,
          memoHit: true,
          drill: key.drillScope != null,
          memberIdsStopwatch: memberIdsStopwatch,
        );
        if (stopwatch != null) {
          markerProfiler.recordSpan(
            SpanName.clusterMemoMaterialize,
            stopwatch.elapsedMicroseconds / 1000,
          );
          markerProfiler.recordSpan(
            SpanName.materializeMemberIds,
            memberIdsStopwatch!.elapsedMicroseconds / 1000,
          );
        }
      }
      if (drillScope != null) {
        drillProfiler.completeTrip(clustersOut: list.length, memoHit: true);
      }
      _lastGood = list;
      _lastGoodKey = key;
      _served = ServedClusterRows(
        rows: cached.rows,
        points: near,
        radiusMetres: cached.radiusMetres,
      );
      _servedDrillScope = key.drillScope;
      // A placeholder was served from the layer above; ask for this key's
      // own pass so the next tap down paints instantly too.
      if (_placeholderKeys.contains(key)) {
        _scheduleRecompute(key, near, drillScope);
      }
      // A memo hit dispatches nothing itself, so it's otherwise invisible
      // to the drain — without this kick, a combination that hits the memo
      // the moment it becomes desired (e.g. a filter toggled back to one
      // whose current-bin entry survived the LRU) would stay cold until
      // the next camera event.
      if (!_cameraBusy) _dispatchPendingOrSettle();
      return list;
    }

    _scheduleRecompute(key, near, drillScope);
    return _lastGood;
  }

  /// [materializeClusters], optionally timed and RSS-sampled for
  /// [settleProfiler] — a memo hit and a fresh worker reply both land here so
  /// the "memo hits re-pay the full O(N) materialize cost" finding shows up
  /// as two [MaterializeSample]s with the same [memoHit] split rather than
  /// being invisible to one call site.
  ///
  /// Only a [drill] list carries member ids; browse ids read back per
  /// tapped cluster from [_served].
  List<MarkerCluster> _materialize(
    NearPointColumns near,
    ClusterRows rows,
    double radiusMetres, {
    required bool memoHit,
    required bool drill,
    Stopwatch? memberIdsStopwatch,
  }) {
    // Reuse the caller's stopwatch so the memberIds loop is timed once.
    final sink =
        memberIdsStopwatch ?? (settleProfiler.enabled ? Stopwatch() : null);
    if (!settleProfiler.enabled) {
      return materializeClusters(
        near,
        rows,
        radiusMetres,
        memberIdsStopwatch: sink,
        includeMemberIds: drill,
      );
    }
    final probe = ref.read(memoryProbeProvider);
    final stopwatch = Stopwatch()..start();
    final list = probe.deltaSync(
      'materializeClusters',
      () => materializeClusters(
        near,
        rows,
        radiusMetres,
        memberIdsStopwatch: sink,
        includeMemberIds: drill,
      ),
    );
    stopwatch.stop();
    settleProfiler.recordMaterialize(
      pointsIn: near.lats.length,
      clustersOut: list.length,
      durationMs: stopwatch.elapsedMicroseconds / 1000,
      memberIdsMs: sink!.elapsedMicroseconds / 1000,
      memoHit: memoHit,
    );
    return list;
  }

  void _scheduleRecompute(
    _ClusterKey key,
    NearPointColumns near,
    ClusterDrillScope? drillScope,
  ) {
    // Idempotent: a reply already coming (in flight or parked in _pending)
    // for this exact key will serve it at landing, so a duplicate ask from
    // any call site — a rebuild, a crossing back into an in-flight warm's
    // bin — is absorbed here rather than dispatched again.
    if (key == _inFlightKey || key == _pending) return;
    if (_inFlightKey != null) {
      _pending = key;
      _pendingNear = near;
      _pendingDrillScope = drillScope;
      return;
    }
    _dispatch(key, near, drillScope, purpose: _Purpose.displayed);
  }

  void _dispatch(
    _ClusterKey key,
    NearPointColumns near,
    ClusterDrillScope? drillScope, {
    required _Purpose purpose,
  }) {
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
    Int32List? siteRows;
    Float64List? siteClaimSpreads;
    if (drillScope != null) {
      drillProfiler.beginDispatch();
      final rows = _resolveDrillRows(drillScope, near, filterRows);
      drillProfiler.recordRowsResolved();
      scopeRows = rows;
      // The cells this drill shows were already chosen by the pass above it,
      // so the request hands them over rather than picking a fresh set that
      // would only have to be reconciled with what the tap displayed.
      final sites = _resolveDrillSites(drillScope, rows);
      if (sites.rows.isNotEmpty) {
        siteRows = sites.rows;
        siteClaimSpreads = sites.claimSpreads;
      }
      radiusMetres = drillScope.subRadiusMetres > 0
          ? drillScope.subRadiusMetres
          // No sub-layer to inherit (a scope built before one existed): the
          // floor is the finest grain browse itself would ever show.
          : subdivisionFloorMetres;
      drillProfiler.recordDispatch(scopeRows: rows.length);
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
      subdivisionDivisor: subdivisionDivisor,
      subdivisionFloorMetres: subdivisionFloorMetres,
      siteRows: siteRows,
      siteClaimSpreads: siteClaimSpreads,
      scopeRows: scopeRows,
    );

    final roundTripStopwatch = markerProfiler.running
        ? (Stopwatch()..start())
        : null;
    spanAsync(
      'cluster.roundTrip',
      () => client.cluster(pointsRequest, clusterRequest),
    ).then(
      (reply) =>
          _onReply(key, near, radiusMetres, reply, purpose, roundTripStopwatch),
      onError: (Object error, StackTrace stack) =>
          _onError(error, stack, key, purpose),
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
    var rowForId = _idToRow;
    if (rowForId == null) {
      final stopwatch = Stopwatch()..start();
      rowForId = _idToRow = <String, int>{
        for (var i = 0; i < near.ids.length; i++) near.ids[i]: i,
      };
      drillProfiler.recordIdMapBuild(
        durationMs: stopwatch.elapsedMicroseconds / 1000,
        entries: near.ids.length,
      );
    }
    final resolveStopwatch = Stopwatch()..start();
    final rows = <int>[for (final id in scope.memberIds) ?rowForId[id]];
    final Int32List result;
    if (filterRows == null) {
      rows.sort();
      result = Int32List.fromList(rows);
    } else {
      final keep = filterRows.toSet();
      final intersected = rows.where(keep.contains).toList()..sort();
      result = Int32List.fromList(intersected);
    }
    resolveStopwatch.stop();
    drillProfiler.recordRowsResolveLoop(
      durationMs: resolveStopwatch.elapsedMicroseconds / 1000,
    );
    return result;
  }

  /// The rows in [near] of [scope]'s carried sub-sites, restricted to
  /// [scopeRows] — a site whose post has left the band or been filtered out
  /// takes its cell with it rather than leaving a cell nothing can land in.
  /// Empty when the scope carries no sub-layer, which sends the pass back to
  /// choosing its own sites.
  ({Int32List rows, Float64List claimSpreads}) _resolveDrillSites(
    ClusterDrillScope scope,
    Int32List scopeRows,
  ) {
    final rowForId = _idToRow;
    if (rowForId == null || scope.subSiteIds.isEmpty) {
      return (rows: Int32List(0), claimSpreads: Float64List(0));
    }
    final inScope = scopeRows.toSet();
    final rows = <int>[];
    final claimSpreads = <double>[];
    for (var i = 0; i < scope.subSiteIds.length; i++) {
      final row = rowForId[scope.subSiteIds[i]];
      if (row == null || !inScope.contains(row)) continue;
      rows.add(row);
      claimSpreads.add(
        i < scope.subClaimSpreads.length ? scope.subClaimSpreads[i] : 0,
      );
    }
    return (
      rows: Int32List.fromList(rows),
      claimSpreads: Float64List.fromList(claimSpreads),
    );
  }

  /// Whether [key] answers the intent currently on screen — every
  /// [_ClusterKey] field but [_ClusterKey.generation], so a reply whose
  /// data has since moved on can still be served (see [_onReply]) while one
  /// whose sort/bin/origin/filter/drill changed cannot.
  bool _matchesDesired(_ClusterKey key) {
    final desired = _desired;
    return desired != null &&
        desired.sort == key.sort &&
        desired.bin == key.bin &&
        desired.originLat == key.originLat &&
        desired.originLng == key.originLng &&
        desired.filter == key.filter &&
        desired.drillScope == key.drillScope;
  }

  /// Lands a worker reply — [purpose] distinguishes a background [warm]
  /// from a displayed recompute; both take this same path (see the "Ladder
  /// drain" plan section). Memoizing and serving are independent
  /// conditions: a reply is memoized whenever [requestKey]'s generation is
  /// still current — even a warm nobody asked to see, or a displayed reply
  /// whose intent has since moved on, because the *data* it answers for
  /// hasn't gone stale, only the current ask has — and it's served only
  /// when [requestKey] still [_matchesDesired] at landing, independent of
  /// generation, so a reply that's merely data-stale but intent-current is
  /// still the freshest answer available and worth painting.
  void _onReply(
    _ClusterKey requestKey,
    NearPointColumns requestNear,
    double radiusMetres,
    ClusterReply reply,
    _Purpose purpose,
    Stopwatch? roundTripStopwatch,
  ) {
    _inFlightKey = null;
    // Mirrors MapNotifier._set: a reply landing after disposal must not
    // write state or reach for a Ref whose provider is gone.
    if (_disposed) return;

    // Times the reply's own landing -- memoize, materialize, state write --
    // not the dispatch this same call tail may kick off next.
    final applyStopwatch = markerProfiler.running
        ? (Stopwatch()..start())
        : null;
    final matchesIntent = _matchesDesired(requestKey);
    final isCurrentGeneration = requestKey.generation == _generation;

    var disposition = 'dropped';
    if (isCurrentGeneration) {
      _memo[requestKey] = (rows: reply.rows, radiusMetres: radiusMetres);
      // A real pass answered for this key now, whatever its own sub-layer
      // turned out to hold — it is never the placeholder again.
      _placeholderKeys.remove(requestKey);
      if (_memo.length > maxMemoEntries) {
        _memo.remove(_memo.keys.first);
      }
      disposition = matchesIntent ? 'served+memoized' : 'memoized';
    } else if (matchesIntent) {
      disposition = 'served-stale';
    }

    if (requestKey.drillScope != null) {
      final t = reply.timings;
      // assignMs is deliberately absent: clusteringMs is already the two-sweep
      // total that contains it (see ClusterTimings), so adding it counts the
      // second sweep twice.
      drillProfiler.recordReply(
        projectTreeMs: t.projectTreeMs,
        sortMs: t.sortMs,
        clusteringMs: t.clusteringMs,
      );
    }

    // One record per successful reply; the warming ladder makes these the
    // selection-vs-radius curve for free.
    if (roundTripStopwatch != null) {
      final t = reply.timings;
      markerProfiler.recordClusterPass({
        'bin': requestKey.bin,
        'drill': requestKey.drillScope != null,
        'generation': requestKey.generation,
        'purpose': purpose == _Purpose.warm ? 'warming' : 'displayed',
        'project_tree_ms': t.projectTreeMs,
        'sort_ms': t.sortMs,
        'order_build_ms': t.orderBuildMs,
        'site_select_ms': t.siteSelectMs,
        'site_tree_build_ms': t.siteTreeBuildMs,
        'nearest_queries_ms': t.nearestQueriesMs,
        'cell_measure_ms': t.cellMeasureMs,
        'bucket_rank_sort_ms': t.bucketRankSortMs,
        'spread_centroid_ms': t.spreadCentroidMs,
        'hull_build_ms': t.hullBuildMs,
        'hull_sort_ms': t.hullSortMs,
        'output_pack_ms': t.outputPackMs,
        'sub_select_ms': t.subSelectMs,
        'sub_queries_ms': t.subQueriesMs,
        'deal_out_ms': t.dealOutMs,
        'sub_hull_build_ms': t.subHullBuildMs,
        'sub_hull_sort_ms': t.subHullSortMs,
        'assign_ms': t.assignMs,
        'points_in_scope': t.pointsInScope,
        'sites_out': t.sitesOut,
        'hull_calls': t.hullCalls,
        'hull_points': t.hullPoints,
        'hull_vertices_in': t.hullVerticesIn,
        'hull_vertices_out': t.hullVerticesOut,
        'hull_vertices_in_max': t.hullVerticesInMax,
        'hull_vertices_out_max': t.hullVerticesOutMax,
        'hull_simplified': t.hullSimplified,
        'sub_sites_out': t.subSitesOut,
        'sub_hull_calls': t.subHullCalls,
        'sub_hull_points': t.subHullPoints,
        'sub_hull_vertices_in': t.subHullVerticesIn,
        'sub_hull_vertices_out': t.subHullVerticesOut,
        'sub_hull_vertices_in_max': t.subHullVerticesInMax,
        'sub_hull_vertices_out_max': t.subHullVerticesOutMax,
        'sub_hull_simplified': t.subHullSimplified,
        'radius_metres': t.radiusMetres,
        'index_cache_hit': t.indexCacheHit,
        'rank_cache_hit': t.rankCacheHit,
        'round_trip_ms': roundTripStopwatch.elapsedMicroseconds / 1000,
      });
    }

    // Same landing, worker-side spans instead of the phase totals above —
    // converted onto the run's own ms axis here, next to markerProfiler's own
    // captured origin, so the profiler stays free of the worker's wire types.
    final timelineOriginUs = markerProfiler.timelineOriginUs;
    if (timelineOriginUs != null) {
      markerProfiler.recordWorkerSpans(
        purpose: purpose == _Purpose.warm ? 'warming' : 'displayed',
        spans: [
          for (final span in reply.spans)
            {
              'phase': span.phase.wireName,
              't0': (span.startUs - timelineOriginUs) / 1000,
              't1': (span.endUs - timelineOriginUs) / 1000,
            },
        ],
      );
    }

    if (matchesIntent) {
      final list = _materialize(
        requestNear,
        reply.rows,
        radiusMetres,
        memoHit: false,
        drill: requestKey.drillScope != null,
      );
      _lastGood = list;
      _lastGoodKey = requestKey;
      _served = ServedClusterRows(
        rows: reply.rows,
        points: requestNear,
        radiusMetres: radiusMetres,
      );
      _servedDrillScope = requestKey.drillScope;
      state = list;
      if (requestKey.drillScope != null) {
        drillProfiler.completeTrip(clustersOut: list.length, memoHit: false);
      }
    }

    if (applyStopwatch != null) {
      markerProfiler.recordSpan(
        SpanName.clusterApply,
        applyStopwatch.elapsedMicroseconds / 1000,
      );
    }

    if (kProfiling) {
      final t = reply.timings;
      debugPrint(
        '[PROFILING] cluster reply req=${reply.requestId} gen=${reply.generation} '
        'purpose=${purpose.name} '
        'n=${requestNear.lats.length} '
        'projectTree=${t.projectTreeMs.toStringAsFixed(1)}ms '
        'sort=${t.sortMs.toStringAsFixed(1)}ms '
        'clustering=${t.clusteringMs.toStringAsFixed(1)}ms '
        'assign=${t.assignMs.toStringAsFixed(1)}ms '
        'indexHit=${t.indexCacheHit} rankHit=${t.rankCacheHit} $disposition',
      );
    }

    _dispatchPendingOrSettle();
  }

  /// Lands a worker exception for [purpose], always bounded. A displayed
  /// failure never retries; the next input change re-requests. A warm failure
  /// whose key still [_matchesDesired] is re-dispatched once as displayed
  /// through [_scheduleRecompute], which its own no-retry rule then caps at
  /// two attempts. An unwanted warm failure stops the drain until the next
  /// idle kick, so a deterministic per-bin failure costs one pass per kick
  /// rather than a tight loop.
  void _onError(
    Object error,
    StackTrace stack,
    _ClusterKey failedKey,
    _Purpose purpose,
  ) {
    _inFlightKey = null;
    if (_disposed) return;
    faultLog.report(error, stack, context: 'clusterWorker');

    if (purpose == _Purpose.warm && !_matchesDesired(failedKey)) {
      // Unwanted warm failure: _warmNextMissingBin would just pick this
      // same still-unmemoized bin again, so the normal continuation would
      // tight-loop — dispatch whatever's coalesced in _pending (if
      // anything) and otherwise settle, leaving the bin for the next kick.
      if (!_dispatchPending()) {
        final settled = _settled;
        _settled = null;
        settled?.complete();
      }
      return;
    }

    if (purpose == _Purpose.warm) {
      // Matches what's on screen — retry once as displayed; that path's
      // own no-retry rule bounds it from here.
      final desired = _desired;
      final near = _lastNear;
      if (desired != null && near != null) {
        _scheduleRecompute(desired, near, desired.drillScope);
      }
    }
    // A displayed failure falls straight through: no retry, but the
    // ordinary continuation still runs so the drain can proceed if idle.
    _dispatchPendingOrSettle();
  }

  /// Dispatches whatever's parked in [_pending], if anything — the shared
  /// first step every landing continuation takes before deciding whether to
  /// warm the ladder or settle.
  bool _dispatchPending() {
    final pendingKey = _pending;
    final pendingNear = _pendingNear;
    if (pendingKey == null || pendingNear == null) return false;
    _pending = null;
    _pendingNear = null;
    final pendingDrillScope = _pendingDrillScope;
    _pendingDrillScope = null;
    _dispatch(
      pendingKey,
      pendingNear,
      pendingDrillScope,
      purpose: _Purpose.displayed,
    );
    return true;
  }

  /// Every landing's continuation, plus the drain's other two kicks (an
  /// idle event, a memo-hit rebuild — see [markCameraIdle] and [build]): a
  /// displayed ask coalesced in [_pending] always outranks warming, so it
  /// dispatches first; otherwise, while the camera is idle, warm the
  /// nearest missing ladder bin; otherwise there's nothing left to do —
  /// settle. No-ops outright while something is still in flight, so a
  /// caller never has to check that itself.
  void _dispatchPendingOrSettle() {
    if (_inFlightKey != null) return;
    if (_dispatchPending()) return;
    if (!_cameraBusy && _warmNextMissingBin()) return;
    final settled = _settled;
    _settled = null;
    settled?.complete();
  }

  /// Requests a background clustering pass for [bin] under the current
  /// browse inputs (see the "Ladder drain" plan section) — a memo warm-up,
  /// not a displayed change. No-op when there's nothing to want ([_desired]
  /// null), while a drill is active (no camera-bin concept to warm), when
  /// [bin]'s key is already memoized, or while anything is in flight or
  /// pending: warm only ever dispatches into a fully idle notifier.
  @visibleForTesting
  void warm(int bin) {
    final desired = _desired;
    final near = _lastNear;
    if (desired == null || near == null) return;
    if (desired.drillScope != null) return;
    if (_inFlightKey != null || _pending != null) return;
    final key = (
      generation: desired.generation,
      originLat: desired.originLat,
      originLng: desired.originLng,
      sort: desired.sort,
      bin: bin,
      filter: desired.filter,
      drillScope: null,
    );
    if (_memo.containsKey(key)) return;
    _dispatch(key, near, null, purpose: _Purpose.warm);
  }

  /// Bins the ladder drain visits, in order: [center] itself, then each
  /// neighbour outward one step at a time with both sides offered before
  /// widening further (the "Drain order" decision — the bins a gesture
  /// reaches soonest are warmed soonest), clipped to the valid
  /// [kMinZoomBin]–[kMaxZoomBin] range.
  Iterable<int> _binsOutwardFrom(int center) sync* {
    yield center;
    for (
      var step = 1;
      center - step >= kMinZoomBin || center + step <= kMaxZoomBin;
      step++
    ) {
      final lo = center - step;
      final hi = center + step;
      if (lo >= kMinZoomBin) yield lo;
      if (hi <= kMaxZoomBin) yield hi;
    }
  }

  /// Finds the nearest not-yet-memoized bin (see [_binsOutwardFrom]) for the
  /// current browse inputs and [warm]s it. Returns whether one was found —
  /// not whether [warm] actually dispatched, so callers rely on
  /// [_dispatchPendingOrSettle]'s own in-flight/pending guards rather than
  /// this return value to know whether a warm is now running.
  bool _warmNextMissingBin() {
    final desired = _desired;
    if (desired == null || desired.drillScope != null) return false;
    for (final bin in _binsOutwardFrom(desired.bin)) {
      final key = (
        generation: desired.generation,
        originLat: desired.originLat,
        originLng: desired.originLng,
        sort: desired.sort,
        bin: bin,
        filter: desired.filter,
        drillScope: null,
      );
      if (!_memo.containsKey(key)) {
        warm(bin);
        return true;
      }
    }
    return false;
  }

  /// Completes once no worker compute is in flight — warm or displayed —
  /// and none is queued in the coalescing slot — an escape hatch for
  /// imperative callers (and tests) that need to wait for a definitive
  /// result rather than accept whatever [state] currently shows.
  Future<void> whenSettled() {
    if (_inFlightKey == null && _pending == null) return Future.value();
    return (_settled ??= Completer<void>()).future;
  }

  /// Marks the camera mid-gesture — the ladder drain stays paused (see
  /// [markCameraIdle]) so a background warm never contends with a displayed
  /// recompute the gesture itself might trigger.
  void markCameraBusy() {
    _cameraBusy = true;
  }

  /// Marks the camera settled and kicks the ladder drain — the resume
  /// signal `map_screen` calls from `_onCameraIdle`.
  void markCameraIdle() {
    _cameraBusy = false;
    _dispatchPendingOrSettle();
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
