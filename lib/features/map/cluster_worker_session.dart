/// The clustering worker's protocol messages and its brain
/// ([ClusterWorkerSession]) — deliberately plain Dart, no `dart:isolate` and
/// no Riverpod. A later step spawns one [ClusterWorkerSession] inside a
/// worker isolate behind a thin request/reply transport, but nothing about
/// clustering correctness or caching lives in that transport: it all lives
/// here, where it can be constructed and driven synchronously by a test (or
/// read by a person building a mental model of the worker) with no isolate
/// machinery in the way.
library;

import 'dart:developer' show Timeline;
import 'dart:typed_data';

import 'package:geo_social/core/engines/clustering/cluster_rows.dart';
import 'package:geo_social/core/engines/clustering/near_point_clusterer.dart';

// ── Requests ─────────────────────────────────────────────────────────────────

/// One request sent to [ClusterWorkerSession.handle] — either new resident
/// point data ([SetPointsRequest]) or a clustering pass over data already
/// resident ([ClusterRequest]). Sealed so `handle` dispatches by pattern
/// match, and every field across both cases is a type an isolate boundary
/// can carry without touching an object graph clustering itself never needs
/// (typed arrays, strings, ints, doubles, enums).
sealed class ClusterWorkerRequest {
  const ClusterWorkerRequest();
}

/// Replaces the session's resident point columns wholesale — the flattened,
/// isolate-safe counterpart of a `NearPointColumns` snapshot. [ids] rides
/// along even though clustering's output only ever needs to speak row
/// indices: within an isolate group Dart shares immutable strings, so this
/// is a pointer-array copy, not a string copy, and keeping [ids] here is
/// what lets [buildRankOrderTyped]'s id tiebreak stay byte-identical to the
/// non-worker path.
///
/// [generation] is an opaque ticket, not a content fingerprint — two
/// [SetPointsRequest]s with element-wise identical arrays but different
/// [generation]s still let [ClusterWorkerSession] keep every cache it built
/// from the first one (see [ClusterWorkerSession.handle]). Only a
/// [ClusterRequest] whose [ClusterRequest.generation] doesn't match the
/// resident one is rejected — [generation] exists for the UI-side caller to
/// tell "stale" apart from "unchanged", not for this session to reason
/// about content.
class SetPointsRequest extends ClusterWorkerRequest {
  const SetPointsRequest({
    required this.generation,
    required this.ids,
    required this.lats,
    required this.lngs,
    required this.scores,
    required this.publishedAtSeconds,
  });

  final int generation;
  final List<String> ids;
  final Float64List lats;
  final Float64List lngs;
  final Int32List scores;
  final Int64List publishedAtSeconds;
}

/// Requests a clustering pass over the currently resident points.
/// [generation] must match the resident [SetPointsRequest.generation] the
/// session is holding — a mismatch means this request was built against
/// points the session has since replaced, and is rejected with
/// [ClusterErrorReply] rather than silently clustering the wrong data.
/// [scopeRows] narrows the sweep to a subset of resident rows exactly as
/// `nearPointClusterRows`'s own `scope` parameter does (reserved for future
/// drill-in/filter use); `null` sweeps every resident row.
class ClusterRequest extends ClusterWorkerRequest {
  const ClusterRequest({
    required this.requestId,
    required this.generation,
    required this.originLat,
    required this.originLng,
    required this.sort,
    required this.radiusMetres,
    required this.subdivisionDivisor,
    required this.subdivisionFloorMetres,
    this.siteRows,
    this.siteClaimSpreads,
    this.scopeRows,
  });

  final int requestId;
  final int generation;
  final double originLat;
  final double originLng;
  final ClusterSort sort;
  final double radiusMetres;

  /// The subdivision rule for this pass's second layer (see
  /// `subdivisionRadiusMetres`) — carried per request so the tunables stay
  /// one caller-side decision.
  final double subdivisionDivisor;
  final double subdivisionFloorMetres;

  /// Sites this pass assigns to instead of choosing its own, with each one's
  /// claimed reach. A drill hands over its parent's stored sub-sites, so tap
  /// and drill share one set of cells. Every row given must be inside
  /// [scopeRows]. Null selects sites at [radiusMetres] as usual.
  final Int32List? siteRows;
  final Float64List? siteClaimSpreads;

  final Int32List? scopeRows;
}

// ── Replies ──────────────────────────────────────────────────────────────────

/// One reply from [ClusterWorkerSession.handle] — [SetPointsAck]
/// acknowledges adopted points, [ClusterReply] carries a completed pass,
/// [ClusterErrorReply] carries a rejected [ClusterRequest]. Sealed for the
/// same reason as [ClusterWorkerRequest]: exhaustive handling on the
/// transport side, isolate-safe fields only.
sealed class ClusterWorkerReply {
  const ClusterWorkerReply();
}

/// Acknowledges that a [SetPointsRequest] was adopted as resident under
/// [generation]. `handle` always replies rather than returning `null`, so an
/// isolate transport can correlate replies with requests uniformly and
/// distinguish adoption from a lost message.
class SetPointsAck extends ClusterWorkerReply {
  const SetPointsAck({required this.generation});

  final int generation;
}

/// A completed clustering pass. [rows] is the row-index result —
/// `materializeClusters` turns it into `MarkerCluster`s on the UI side,
/// off this session entirely. [timings] is always populated; the
/// `Stopwatch` cost is negligible next to the pass itself, so there's no
/// reason to gate it behind a flag the way the engine's own profiling
/// `span`s are gated. [spans] is likewise always populated, unconditionally
/// — a UI-side profiler discards them when it has no run open to attribute
/// them to.
class ClusterReply extends ClusterWorkerReply {
  const ClusterReply({
    required this.requestId,
    required this.generation,
    required this.rows,
    required this.timings,
    required this.spans,
  });

  final int requestId;
  final int generation;
  final ClusterRows rows;
  final ClusterTimings timings;
  final List<WorkerSpan> spans;
}

/// The fixed phase vocabulary a [WorkerSpan.phase] comes from: one entry per
/// contiguous, already-stopwatched block in [ClusterWorkerSession._cluster],
/// plus [request] for the pass as a whole (open to reply-built, enclosing
/// every other span). Rides as an enum index on the wire; a UI-side
/// profiler resolves [wireName] at serialisation, the convention `SpanName`
/// uses for the UI thread's own span vocabulary.
enum WorkerPhase {
  indexBuild('index_build'),
  rankSort('rank_sort'),
  sweepOrderBuild('sweep_order_build'),
  siteSelect('site_select'),
  mainCellMap('main_cell_map'),
  cellMeasure('cell_measure'),
  subSelect('sub_select'),
  assign('assign'),
  request('request');

  const WorkerPhase(this.wireName);

  final String wireName;
}

/// One phase's [Timeline.now] window from a [ClusterWorkerSession._cluster]
/// pass — [ClusterReply.spans]' element type. [startUs]/[endUs] are raw
/// [Timeline.now] microseconds: comparable across isolates on the shared
/// clock, but not yet run-relative until a profiler converts them against
/// its own captured origin.
class WorkerSpan {
  const WorkerSpan({
    required this.phase,
    required this.startUs,
    required this.endUs,
  });

  final WorkerPhase phase;
  final int startUs;
  final int endUs;
}

/// A [ClusterRequest] the session refused: stale [ClusterRequest.generation],
/// or a request arriving before any [SetPointsRequest] has landed.
/// [stackTrace] is captured as text rather than kept as a live [StackTrace]
/// object, so every field on this reply is the same kind of plain,
/// self-contained data as the rest of the protocol.
class ClusterErrorReply extends ClusterWorkerReply {
  const ClusterErrorReply({
    required this.requestId,
    required this.error,
    required this.stackTrace,
  });

  final int requestId;
  final String error;
  final String stackTrace;
}

/// Per-phase cost of one [ClusterRequest]. [projectTreeMs], [sortMs] and
/// [orderBuildMs] read `0` on a cache hit (the phase didn't run); [clusteringMs]
/// always reflects real work because the clustering pass itself is never
/// cached — a request's radius or [ClusterRequest.scopeRows] can differ from
/// the last call even when its index/rank inputs didn't. [clusteringMs] is the
/// whole pass (site selection, sub-site selection, assignment);
/// [siteSelectMs], [subSelectMs] and [assignMs] are the three sweeps it
/// splits into, and the remaining fields break the assignment sweep down
/// further.
class ClusterTimings {
  const ClusterTimings({
    required this.projectTreeMs,
    required this.sortMs,
    required this.orderBuildMs,
    required this.clusteringMs,
    required this.assignMs,
    required this.siteSelectMs,
    required this.subSelectMs,
    required this.siteTreeBuildMs,
    required this.nearestQueriesMs,
    required this.cellMeasureMs,
    required this.bucketRankSortMs,
    required this.spreadCentroidMs,
    required this.hullBuildMs,
    required this.hullSortMs,
    required this.outputPackMs,
    required this.subQueriesMs,
    required this.dealOutMs,
    required this.subHullBuildMs,
    required this.subHullSortMs,
    required this.pointsInScope,
    required this.sitesOut,
    required this.subSitesOut,
    required this.hullCalls,
    required this.hullPoints,
    required this.subHullCalls,
    required this.subHullPoints,
    required this.hullVerticesIn,
    required this.hullVerticesOut,
    required this.hullVerticesInMax,
    required this.hullVerticesOutMax,
    required this.hullSimplified,
    required this.subHullVerticesIn,
    required this.subHullVerticesOut,
    required this.subHullVerticesInMax,
    required this.subHullVerticesOutMax,
    required this.subHullSimplified,
    required this.radiusMetres,
    required this.indexCacheHit,
    required this.rankCacheHit,
  });

  final double projectTreeMs;
  final double sortMs;

  /// Building the cached point order for hull builds; `0` when it was
  /// already cached.
  final double orderBuildMs;

  final double clusteringMs;
  final double assignMs;

  /// Site selection on its own;
  /// `siteSelectMs + subSelectMs + assignMs == clusteringMs`.
  final double siteSelectMs;

  /// Sub-site selection on its own — the second layer's own sweep, sitting
  /// between site selection and assignment.
  final double subSelectMs;

  /// One-off prep: building the site kd-tree and rank array.
  final double siteTreeBuildMs;

  /// The nearest-site query, one per point, plus the leader and running
  /// spread each arrival updates.
  final double nearestQueriesMs;

  /// Measuring each cell's extent, the sub-radius input.
  final double cellMeasureMs;

  /// Sorting each cell's bucket into rank order — always zero now that the
  /// assignment walk arrives in rank order and buckets are born sorted. Kept
  /// so runs from either side of that change compare field for field.
  final double bucketRankSortMs;

  /// Each cell's spread walk and centroid, both layers.
  final double spreadCentroidMs;

  /// Each cell's convex-hull build.
  final double hullBuildMs;

  /// The sort step alone, inside [hullBuildMs] — never larger than it.
  final double hullSortMs;

  /// Unprojecting and packing the output arrays, both layers.
  final double outputPackMs;

  /// The nearest-sub-site query, one per point, plus the sub-cell leader and
  /// running spread each arrival updates — [nearestQueriesMs]'s counterpart
  /// one layer down.
  final double subQueriesMs;

  /// Dealing points into per-cell hull-input lists, both layers.
  final double dealOutMs;

  /// Each sub-cell's convex-hull build.
  final double subHullBuildMs;

  /// [hullSortMs]'s counterpart one layer down.
  final double subHullSortMs;

  /// Points the sweep walked.
  final int pointsInScope;

  /// Sites [selectSites] produced — cells [assignToNearestSite] emitted.
  final int sitesOut;

  /// Sub-sites [selectSubSites] produced — sub-cells the assignment emitted.
  final int subSitesOut;

  /// Convex-hull calls made building every cell's hull.
  final int hullCalls;

  /// Input points handed to every convex-hull call building a cell's hull.
  final int hullPoints;

  /// [hullCalls]'s counterpart one layer down.
  final int subHullCalls;

  /// [hullPoints]'s counterpart one layer down.
  final int subHullPoints;

  /// Hull vertices the convex-hull builds produced, before simplification.
  final int hullVerticesIn;

  /// Hull vertices actually emitted, after simplification.
  final int hullVerticesOut;

  /// The largest single hull, before and after simplification — what the
  /// summed [hullVerticesIn]/[hullVerticesOut] hide.
  final int hullVerticesInMax;
  final int hullVerticesOutMax;

  /// Hulls that came out over the simplification target and went through it.
  final int hullSimplified;

  /// [hullVerticesIn]'s counterpart one layer down.
  final int subHullVerticesIn;

  /// [hullVerticesOut]'s counterpart one layer down.
  final int subHullVerticesOut;

  /// [hullVerticesInMax]'s and [hullVerticesOutMax]'s counterparts one layer
  /// down.
  final int subHullVerticesInMax;
  final int subHullVerticesOutMax;

  /// [hullSimplified]'s counterpart one layer down.
  final int subHullSimplified;

  /// The radius this request clustered at.
  final double radiusMetres;

  final bool indexCacheHit;
  final bool rankCacheHit;
}

// ── Session ──────────────────────────────────────────────────────────────────

/// The clustering worker's brain, isolate-free by construction. Holds one
/// resident point set (the last [SetPointsRequest] adopted) plus two caches
/// derived from it: a [ClusterIndex] (projection + kd-tree), rebuilt only
/// when the request origin moves or point positions change, and a
/// [RankOrder] per [ClusterSort] (capped at [maxRankOrders],
/// least-recently-used evicted first), rebuilt only when scores, timestamps,
/// or ids change. [handle] is the entire surface: feed it a
/// [ClusterWorkerRequest], get back a [ClusterWorkerReply].
///
/// Cache survival keys on content equality, not object identity: a
/// [SetPointsRequest] whose arrays are element-wise unchanged from the
/// resident ones keeps both caches even under a new
/// [SetPointsRequest.generation], so a resend or a coalesced update carrying
/// the same near-points pays no rebuild.
class ClusterWorkerSession {
  ClusterWorkerSession({this.maxRankOrders = 2})
    : assert(maxRankOrders >= 1, 'the rank cache must hold at least one entry');

  /// Upper bound on cached [RankOrder]s; inserting beyond it evicts the
  /// least-recently-used entry (a cache hit counts as use). Each entry is
  /// two N-length int lists — roughly 4 MB at 250k points — so this cap
  /// makes resident rank-cache memory an explicit decision rather than a
  /// side effect of how many values [ClusterSort] happens to have. The
  /// default keeps today's whole enum resident, unchanged behaviour.
  final int maxRankOrders;

  SetPointsRequest? _resident;

  ClusterIndex? _index;
  ({double lat, double lng})? _indexOrigin;

  /// Cached point order for hull builds. Sorted on raw lat/lng, so origin
  /// changes never invalidate it — only position changes clear it.
  Int32List? _sweepOrder;

  /// A map literal is a `LinkedHashMap`, so iteration follows insertion
  /// order; [_cluster] removes and re-inserts an entry on every use, which
  /// makes that insertion order double as use order — `keys.first` is
  /// always the least-recently-used entry, with no separate recency list.
  final Map<ClusterSort, RankOrder> _rankOrders = {};

  /// Dispatches [request] to the matching handler. Exhaustive over
  /// [ClusterWorkerRequest]'s two cases, so a third request type added
  /// later fails to compile here until handled.
  ClusterWorkerReply handle(ClusterWorkerRequest request) {
    return switch (request) {
      SetPointsRequest() => _setPoints(request),
      ClusterRequest() => _cluster(request),
    };
  }

  SetPointsAck _setPoints(SetPointsRequest request) {
    final prior = _resident;
    final positionsChanged =
        prior == null ||
        !_sameElements(request.lats, prior.lats) ||
        !_sameElements(request.lngs, prior.lngs);
    final rankInputsChanged =
        prior == null ||
        !_sameElements(request.scores, prior.scores) ||
        !_sameElements(request.publishedAtSeconds, prior.publishedAtSeconds) ||
        !_sameElements(request.ids, prior.ids);

    // Drop only the cache(s) whose inputs actually moved — a score refresh,
    // the common case, keeps the kd-tree and pays only for a re-sort.
    if (positionsChanged) {
      _index = null;
      _indexOrigin = null;
      _sweepOrder = null;
    }
    if (rankInputsChanged) {
      _rankOrders.clear();
    }

    _resident = request;
    return SetPointsAck(generation: request.generation);
  }

  ClusterWorkerReply _cluster(ClusterRequest request) {
    final resident = _resident;
    if (resident == null) {
      return ClusterErrorReply(
        requestId: request.requestId,
        error: 'cluster requested before any points were set',
        stackTrace: StackTrace.current.toString(),
      );
    }
    if (resident.generation != request.generation) {
      return ClusterErrorReply(
        requestId: request.requestId,
        error:
            'generation mismatch: resident ${resident.generation}, '
            'requested ${request.generation}',
        stackTrace: StackTrace.current.toString(),
      );
    }

    final requestStartUs = Timeline.now;

    final indexBuildStartUs = Timeline.now;
    final indexStopwatch = Stopwatch();
    final cachedOrigin = _indexOrigin;
    final indexCacheHit =
        _index != null &&
        cachedOrigin != null &&
        cachedOrigin.lat == request.originLat &&
        cachedOrigin.lng == request.originLng;
    final ClusterIndex index;
    if (indexCacheHit) {
      index = _index!;
    } else {
      indexStopwatch.start();
      index = buildClusterIndexXY(
        lats: resident.lats,
        lngs: resident.lngs,
        centerLat: request.originLat,
        centerLng: request.originLng,
      );
      indexStopwatch.stop();
      _index = index;
      _indexOrigin = (lat: request.originLat, lng: request.originLng);
    }
    final indexBuildEndUs = Timeline.now;

    final rankSortStartUs = Timeline.now;
    final sortStopwatch = Stopwatch();
    // Removed here and re-inserted below, on hit and miss alike — the
    // re-insert is what refreshes a hit entry's recency (see _rankOrders).
    final cachedRankOrder = _rankOrders.remove(request.sort);
    final rankCacheHit = cachedRankOrder != null;
    final RankOrder rankOrder;
    if (rankCacheHit) {
      rankOrder = cachedRankOrder;
    } else {
      sortStopwatch.start();
      rankOrder = buildRankOrderTyped(
        ids: resident.ids,
        scores: resident.scores,
        publishedAtSeconds: resident.publishedAtSeconds,
        sort: request.sort,
      );
      sortStopwatch.stop();
      if (_rankOrders.length >= maxRankOrders) {
        _rankOrders.remove(_rankOrders.keys.first);
      }
    }
    _rankOrders[request.sort] = rankOrder;
    final rankSortEndUs = Timeline.now;

    final sweepOrderBuildStartUs = Timeline.now;
    final orderBuildStopwatch = Stopwatch();
    final cachedSweepOrder = _sweepOrder;
    final Int32List sweepOrder;
    if (cachedSweepOrder != null) {
      sweepOrder = cachedSweepOrder;
    } else {
      orderBuildStopwatch.start();
      sweepOrder = _buildSweepOrder(resident.lats, resident.lngs);
      orderBuildStopwatch.stop();
      _sweepOrder = sweepOrder;
    }
    final sweepOrderBuildEndUs = Timeline.now;

    // Called as separate sweeps rather than through nearPointClusterRows, so
    // each one's cost is reported on its own while clusteringMs reports the sum.
    final givenSites = request.siteRows;
    final siteSelectStartUs = Timeline.now;
    final selectStopwatch = Stopwatch();
    final SiteSelection selection;
    if (givenSites != null && givenSites.isNotEmpty) {
      selection = (
        siteRows: givenSites,
        claimSpreads:
            request.siteClaimSpreads ?? Float64List(givenSites.length),
      );
    } else {
      selectStopwatch.start();
      selection = selectSites(
        index: index,
        rankOrder: rankOrder,
        radiusMetres: request.radiusMetres,
        scope: request.scopeRows,
      );
      selectStopwatch.stop();
    }
    final siteSelectEndUs = Timeline.now;

    // The cell map is the expensive half of assignment and the sub-site
    // sweep's own precondition, so it is asked for once here and handed to
    // both. Its cost is reported inside assignMs, where the work belongs.
    //
    // Given sites carry no radius the caller can vouch for, so the query
    // runs unbounded — a handful of sites per cell keeps it cheap anyway.
    final mainCellMapStartUs = Timeline.now;
    final mainCellStopwatch = Stopwatch()..start();
    final mainCells = assignMainCells(
      index: index,
      rankOrder: rankOrder,
      siteRows: selection.siteRows,
      radiusMetres: givenSites != null && givenSites.isNotEmpty
          ? double.infinity
          : request.radiusMetres,
      scope: request.scopeRows,
    );
    mainCellStopwatch.stop();
    final mainCellMapEndUs = Timeline.now;

    // Sized from what assignMainCells actually assembled, not from
    // selection.claimSpreads's narrower claim-time reach — honest input for
    // the same subdivisionRadiusMetres rule, on every request alike
    // (browse or given-sites drill).
    final cellMeasureStartUs = Timeline.now;
    final cellMeasureStopwatch = Stopwatch()..start();
    final subRadii = measureCellExtents(
      index: index,
      cellOf: mainCells.cellOf,
      cellCount: selection.siteRows.length,
      divisor: request.subdivisionDivisor,
      floorMetres: request.subdivisionFloorMetres,
    );
    cellMeasureStopwatch.stop();
    final cellMeasureEndUs = Timeline.now;

    final subSelectStartUs = Timeline.now;
    final subSelectStopwatch = Stopwatch()..start();
    final subSites = selectSubSites(
      index: index,
      rankOrder: rankOrder,
      cellOf: mainCells.cellOf,
      subRadii: subRadii,
    );
    subSelectStopwatch.stop();
    final subSelectEndUs = Timeline.now;

    final assignStartUs = Timeline.now;
    final assignStopwatch = Stopwatch()..start();
    final assignResult = assignToNearestSite(
      index: index,
      rankOrder: rankOrder,
      siteRows: selection.siteRows,
      radiusMetres: request.radiusMetres,
      sweepOrder: sweepOrder,
      scope: request.scopeRows,
      mainCells: mainCells,
      claimSpreads: selection.claimSpreads,
      subSites: subSites,
      cellMeasureMs: cellMeasureStopwatch.elapsedMicroseconds / 1000,
    );
    assignStopwatch.stop();
    final assignEndUs = Timeline.now;
    final assignBreakdown = assignResult.timings;
    final assignMs =
        (mainCellStopwatch.elapsedMicroseconds +
            cellMeasureStopwatch.elapsedMicroseconds +
            assignStopwatch.elapsedMicroseconds) /
        1000;

    final requestEndUs = Timeline.now;
    final spans = <WorkerSpan>[
      WorkerSpan(
        phase: WorkerPhase.request,
        startUs: requestStartUs,
        endUs: requestEndUs,
      ),
      WorkerSpan(
        phase: WorkerPhase.indexBuild,
        startUs: indexBuildStartUs,
        endUs: indexBuildEndUs,
      ),
      WorkerSpan(
        phase: WorkerPhase.rankSort,
        startUs: rankSortStartUs,
        endUs: rankSortEndUs,
      ),
      WorkerSpan(
        phase: WorkerPhase.sweepOrderBuild,
        startUs: sweepOrderBuildStartUs,
        endUs: sweepOrderBuildEndUs,
      ),
      WorkerSpan(
        phase: WorkerPhase.siteSelect,
        startUs: siteSelectStartUs,
        endUs: siteSelectEndUs,
      ),
      WorkerSpan(
        phase: WorkerPhase.mainCellMap,
        startUs: mainCellMapStartUs,
        endUs: mainCellMapEndUs,
      ),
      WorkerSpan(
        phase: WorkerPhase.cellMeasure,
        startUs: cellMeasureStartUs,
        endUs: cellMeasureEndUs,
      ),
      WorkerSpan(
        phase: WorkerPhase.subSelect,
        startUs: subSelectStartUs,
        endUs: subSelectEndUs,
      ),
      WorkerSpan(
        phase: WorkerPhase.assign,
        startUs: assignStartUs,
        endUs: assignEndUs,
      ),
    ];

    return ClusterReply(
      requestId: request.requestId,
      generation: request.generation,
      rows: assignResult.rows,
      spans: spans,
      timings: ClusterTimings(
        projectTreeMs: indexStopwatch.elapsedMicroseconds / 1000,
        sortMs: sortStopwatch.elapsedMicroseconds / 1000,
        orderBuildMs: orderBuildStopwatch.elapsedMicroseconds / 1000,
        clusteringMs:
            (selectStopwatch.elapsedMicroseconds +
                    subSelectStopwatch.elapsedMicroseconds) /
                1000 +
            assignMs,
        assignMs: assignMs,
        siteSelectMs: selectStopwatch.elapsedMicroseconds / 1000,
        subSelectMs: subSelectStopwatch.elapsedMicroseconds / 1000,
        siteTreeBuildMs: assignBreakdown.siteTreeBuildMs,
        nearestQueriesMs: assignBreakdown.nearestQueriesMs,
        cellMeasureMs: assignBreakdown.cellMeasureMs,
        bucketRankSortMs: assignBreakdown.bucketRankSortMs,
        spreadCentroidMs: assignBreakdown.spreadCentroidMs,
        hullBuildMs: assignBreakdown.hullBuildMs,
        hullSortMs: assignBreakdown.hullSortMs,
        outputPackMs: assignBreakdown.outputPackMs,
        subQueriesMs: assignBreakdown.subQueriesMs,
        dealOutMs: assignBreakdown.dealOutMs,
        subHullBuildMs: assignBreakdown.subHullBuildMs,
        subHullSortMs: assignBreakdown.subHullSortMs,
        pointsInScope: assignBreakdown.pointsInScope,
        sitesOut: assignBreakdown.sitesOut,
        subSitesOut: assignBreakdown.subSitesOut,
        hullCalls: assignBreakdown.hullCalls,
        hullPoints: assignBreakdown.hullPoints,
        subHullCalls: assignBreakdown.subHullCalls,
        subHullPoints: assignBreakdown.subHullPoints,
        hullVerticesIn: assignBreakdown.hullVerticesIn,
        hullVerticesOut: assignBreakdown.hullVerticesOut,
        hullVerticesInMax: assignBreakdown.hullVerticesInMax,
        hullVerticesOutMax: assignBreakdown.hullVerticesOutMax,
        hullSimplified: assignBreakdown.hullSimplified,
        subHullVerticesIn: assignBreakdown.subHullVerticesIn,
        subHullVerticesOut: assignBreakdown.subHullVerticesOut,
        subHullVerticesInMax: assignBreakdown.subHullVerticesInMax,
        subHullVerticesOutMax: assignBreakdown.subHullVerticesOutMax,
        subHullSimplified: assignBreakdown.subHullSimplified,
        radiusMetres: request.radiusMetres,
        indexCacheHit: indexCacheHit,
        rankCacheHit: rankCacheHit,
      ),
    );
  }
}

/// Points ordered by lng/lat for convex hull builds.
Int32List _buildSweepOrder(Float64List lats, Float64List lngs) {
  final n = lats.length;
  final order = List<int>.generate(n, (i) => i)
    ..sort((a, b) {
      final byLng = lngs[a].compareTo(lngs[b]);
      if (byLng != 0) return byLng;
      final byLat = lats[a].compareTo(lats[b]);
      if (byLat != 0) return byLat;
      return a.compareTo(b);
    });
  return Int32List.fromList(order);
}

/// Element-wise equality with an `identical()` fast path — the shared
/// comparator behind every resident-array staleness check in [_setPoints].
/// Works across [Float64List]/[Int32List]/[Int64List]/`List<String>`
/// because Dart's typed lists all implement `List<T>` for their element
/// type, so one generic body covers every column [SetPointsRequest] carries.
bool _sameElements<T>(List<T> a, List<T> b) {
  if (identical(a, b)) return true;
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}
