/// The clustering worker's protocol messages and its brain
/// ([ClusterWorkerSession]) — deliberately plain Dart, no `dart:isolate` and
/// no Riverpod. A later step spawns one [ClusterWorkerSession] inside a
/// worker isolate behind a thin request/reply transport, but nothing about
/// clustering correctness or caching lives in that transport: it all lives
/// here, where it can be constructed and driven synchronously by a test (or
/// read by a person building a mental model of the worker) with no isolate
/// machinery in the way.
library;

import 'dart:typed_data';

import 'package:geo_social/core/engines/clustering/cluster_rows.dart';
import 'package:geo_social/core/engines/clustering/greedy_clusterer.dart';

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
/// `greedyClusterRows`'s own `scope` parameter does (reserved for future
/// drill-in/filter use); `null` sweeps every resident row.
class ClusterRequest extends ClusterWorkerRequest {
  const ClusterRequest({
    required this.requestId,
    required this.generation,
    required this.originLat,
    required this.originLng,
    required this.sort,
    required this.radiusMetres,
    this.scopeRows,
  });

  final int requestId;
  final int generation;
  final double originLat;
  final double originLng;
  final ClusterSort sort;
  final double radiusMetres;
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
/// `span`s are gated.
class ClusterReply extends ClusterWorkerReply {
  const ClusterReply({
    required this.requestId,
    required this.generation,
    required this.rows,
    required this.timings,
  });

  final int requestId;
  final int generation;
  final ClusterRows rows;
  final ClusterTimings timings;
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

/// Per-phase cost of one [ClusterRequest]. [projectTreeMs] and [sortMs] read
/// `0` on a cache hit (the phase didn't run); [greedyMs] always reflects
/// real work because the greedy pass itself is never cached — a request's
/// radius or [ClusterRequest.scopeRows] can differ from the last call even
/// when its index/rank inputs didn't. [greedyMs] is the full two-sweep
/// total (site selection + nearest-site assignment, see
/// [greedyClusterRows]); [assignMs] isolates just the second sweep — site
/// kd-tree build, nearest-site query, leader selection, and emit — so the
/// nearest-site rework's added cost is visible apart from the (unchanged)
/// site-selection sweep it's layered on top of.
class ClusterTimings {
  const ClusterTimings({
    required this.projectTreeMs,
    required this.sortMs,
    required this.greedyMs,
    required this.assignMs,
    required this.siteSelectMs,
    required this.siteTreeBuildMs,
    required this.nearestQueriesMs,
    required this.bucketRankSortMs,
    required this.spreadCentroidMs,
    required this.hullBuildMs,
    required this.outputPackMs,
    required this.pointsInScope,
    required this.sitesOut,
    required this.radiusMetres,
    required this.indexCacheHit,
    required this.rankCacheHit,
  });

  final double projectTreeMs;
  final double sortMs;
  final double greedyMs;
  final double assignMs;

  /// Site selection on its own; `siteSelectMs + assignMs == greedyMs`.
  final double siteSelectMs;

  /// One-off prep: building the site kd-tree and rank array.
  final double siteTreeBuildMs;

  /// The nearest-site query, one per point.
  final double nearestQueriesMs;

  /// Sorting each cell's bucket into rank order.
  final double bucketRankSortMs;

  /// Each cell's spread walk and centroid.
  final double spreadCentroidMs;

  /// Each cell's convex-hull build.
  final double hullBuildMs;

  /// Unprojecting and packing the output arrays.
  final double outputPackMs;

  /// Points the sweep walked.
  final int pointsInScope;

  /// Sites [selectSites] produced — cells [assignToNearestSite] emitted.
  final int sitesOut;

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

    // Called as two separate sweeps rather than through greedyClusterRows, so
    // assignMs measures the second alone while greedyMs reports the sum.
    final selectStopwatch = Stopwatch()..start();
    final siteRows = selectSites(
      index: index,
      rankOrder: rankOrder,
      radiusMetres: request.radiusMetres,
      scope: request.scopeRows,
    );
    selectStopwatch.stop();

    final assignStopwatch = Stopwatch()..start();
    final assignResult = assignToNearestSite(
      index: index,
      rankOrder: rankOrder,
      siteRows: siteRows,
      radiusMetres: request.radiusMetres,
      scope: request.scopeRows,
    );
    assignStopwatch.stop();
    final assignBreakdown = assignResult.timings;

    return ClusterReply(
      requestId: request.requestId,
      generation: request.generation,
      rows: assignResult.rows,
      timings: ClusterTimings(
        projectTreeMs: indexStopwatch.elapsedMicroseconds / 1000,
        sortMs: sortStopwatch.elapsedMicroseconds / 1000,
        greedyMs:
            (selectStopwatch.elapsedMicroseconds +
                assignStopwatch.elapsedMicroseconds) /
            1000,
        assignMs: assignStopwatch.elapsedMicroseconds / 1000,
        siteSelectMs: selectStopwatch.elapsedMicroseconds / 1000,
        siteTreeBuildMs: assignBreakdown.siteTreeBuildMs,
        nearestQueriesMs: assignBreakdown.nearestQueriesMs,
        bucketRankSortMs: assignBreakdown.bucketRankSortMs,
        spreadCentroidMs: assignBreakdown.spreadCentroidMs,
        hullBuildMs: assignBreakdown.hullBuildMs,
        outputPackMs: assignBreakdown.outputPackMs,
        pointsInScope: assignBreakdown.pointsInScope,
        sitesOut: assignBreakdown.sitesOut,
        radiusMetres: request.radiusMetres,
        indexCacheHit: indexCacheHit,
        rankCacheHit: rankCacheHit,
      ),
    );
  }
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
