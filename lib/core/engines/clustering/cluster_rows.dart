import 'dart:typed_data';

import 'package:geo_social/core/models/near_point.dart';
import 'package:geo_social/core/models/near_point_columns.dart';
import 'package:geo_social/core/engines/clustering/marker_cluster.dart';
import 'package:geo_social/core/engines/clustering/projection.dart';

/// A clustering pass's result as flat typed arrays, cheap to hand across
/// the isolate boundary. A "row" is an index into the point columns the
/// pass ran over. Cluster `c`'s members are `memberRows[memberOffsets[c] ..
/// memberOffsets[c + 1]]`, seed first. The `sub*` arrays carry the layer
/// below, sliced per cluster by [subOffsets].
class ClusterRows {
  const ClusterRows({
    required this.leaderRows,
    required this.memberRows,
    required this.memberOffsets,
    required this.spreads,
    required this.claimSpreads,
    required this.hullLats,
    required this.hullLngs,
    required this.hullOffsets,
    required this.centroidLats,
    required this.centroidLngs,
    required this.subOffsets,
    required this.subSiteRows,
    required this.subLeaderRows,
    required this.subCounts,
    required this.subSpreads,
    required this.subClaimSpreads,
    required this.subCentroidLats,
    required this.subCentroidLngs,
    required this.subHullLats,
    required this.subHullLngs,
    required this.subHullOffsets,
  });

  /// Row index of each cluster's seed, cluster order.
  final Int32List leaderRows;

  /// Every cluster's member rows concatenated, seed first within each
  /// cluster's own slice — sliced per-cluster by [memberOffsets].
  final Int32List memberRows;

  /// Length `leaderRows.length + 1`; `memberOffsets[c]..memberOffsets[c + 1]`
  /// bounds cluster `c`'s slice of [memberRows].
  final Int32List memberOffsets;

  /// Metres from each cluster's seed to its farthest member, cluster order.
  final Float64List spreads;

  /// Metres from each cluster's site to the farthest point it claimed
  /// during site selection. Distinct from [spreads], which measures the
  /// finished membership.
  final Float64List claimSpreads;

  /// Every cluster's hull vertex lats concatenated, CCW, sliced by
  /// [hullOffsets].
  final Float64List hullLats;

  /// Parallel lngs to [hullLats].
  final Float64List hullLngs;

  /// Length `leaderRows.length + 1`, bounding each cluster's slice of
  /// [hullLats]/[hullLngs]; always ≥ 1 vertex per cluster.
  final Int32List hullOffsets;

  /// Each cluster's marker-label anchor: its hull's area centroid, or the
  /// mean of member coordinates when its hull has fewer than 3 vertices.
  final Float64List centroidLats;

  /// Parallel lngs to [centroidLats].
  final Float64List centroidLngs;

  // ── The layer below ────────────────────────────────────────────────────

  /// Length `leaderRows.length + 1`; `subOffsets[c]..subOffsets[c + 1]` bounds
  /// cluster `c`'s slice of every `sub*` array. The slice is in rank order,
  /// so any prefix of it is that cluster's top-k sub-cells.
  final Int32List subOffsets;

  /// Row each sub-cell was selected around.
  final Int32List subSiteRows;

  /// Row of each sub-cell's leader — its highest-ranked member, which is not
  /// always its site.
  final Int32List subLeaderRows;

  /// Member count per sub-cell.
  final Int32List subCounts;

  /// Metres from each sub-cell's leader to its farthest member.
  final Float64List subSpreads;

  /// Metres from each sub-cell's site to the farthest point it claimed —
  /// [claimSpreads] one layer down.
  final Float64List subClaimSpreads;

  /// Each sub-cell's marker-label anchor, same rule as [centroidLats].
  final Float64List subCentroidLats;

  /// Parallel lngs to [subCentroidLats].
  final Float64List subCentroidLngs;

  /// Every sub-cell's hull vertex lats concatenated, sliced by
  /// [subHullOffsets] — same contract as [hullLats].
  final Float64List subHullLats;

  /// Parallel lngs to [subHullLats].
  final Float64List subHullLngs;

  /// Length `subSiteRows.length + 1`, bounding each sub-cell's slice of
  /// [subHullLats]/[subHullLngs].
  final Int32List subHullOffsets;
}

/// Builds the cluster list a worker reply describes — field reads by row
/// index, no re-clustering. [includeMemberIds] skips the one expensive
/// part; ids read back from [ServedClusterRows] instead.
List<MarkerCluster> materializeClusters(
  NearPointColumns points,
  ClusterRows rows,
  double radiusMetres, {
  Stopwatch? memberIdsStopwatch,
  bool includeMemberIds = true,
}) {
  final c = rows.leaderRows.length;
  final clusters = <MarkerCluster>[];
  for (var i = 0; i < c; i++) {
    List<String> memberIds = const [];
    if (includeMemberIds) {
      memberIdsStopwatch?.start();
      memberIds = [
        for (var j = rows.memberOffsets[i]; j < rows.memberOffsets[i + 1]; j++)
          points.ids[rows.memberRows[j]],
      ];
      memberIdsStopwatch?.stop();
    }
    clusters.add(
      MarkerCluster(
        leader: NearPoint.fromColumns(points, rows.leaderRows[i]),
        count: rows.memberOffsets[i + 1] - rows.memberOffsets[i],
        radiusMetres: radiusMetres,
        spread: rows.spreads[i],
        memberIds: memberIds,
        hull: [
          for (var j = rows.hullOffsets[i]; j < rows.hullOffsets[i + 1]; j++)
            (lat: rows.hullLats[j], lng: rows.hullLngs[j]),
        ],
        centroid: (lat: rows.centroidLats[i], lng: rows.centroidLngs[i]),
      ),
    );
  }
  return clusters;
}

/// One clustering result in the form it was served: rows, the point columns
/// they index, and the radius. Member ids read back per cluster on demand,
/// instead of every cluster's list being built for the one that gets tapped.
class ServedClusterRows {
  const ServedClusterRows({
    required this.rows,
    required this.points,
    required this.radiusMetres,
  });

  final ClusterRows rows;
  final NearPointColumns points;

  /// The absorption radius these rows were clustered at.
  final double radiusMetres;

  /// Member post ids of the cluster at [index], seed first in sort order —
  /// the same list [materializeClusters] would have produced.
  List<String> memberIdsAt(int index) => [
    for (
      var j = rows.memberOffsets[index];
      j < rows.memberOffsets[index + 1];
      j++
    )
      points.ids[rows.memberRows[j]],
  ];

  /// The cluster at [index]'s stored sub-cells as a servable result — what
  /// drilling into it paints first. Null with no sub-layer, or when a
  /// sub-cell comes out empty (stale layer; a real pass has to run).
  ClusterRows? subLayerRowsAt(int index) {
    final lo = rows.subOffsets[index];
    final subCount = rows.subOffsets[index + 1] - lo;
    if (subCount == 0) return null;

    // A plane about the cluster's own centroid: these distances only ever
    // get compared with each other, inside one cell.
    final projection = LocalProjection(
      rows.centroidLats[index],
      rows.centroidLngs[index],
    );
    final siteX = Float64List(subCount);
    final siteY = Float64List(subCount);
    for (var i = 0; i < subCount; i++) {
      final row = rows.subSiteRows[lo + i];
      final p = projection.project(points.lats[row], points.lngs[row]);
      siteX[i] = p.x;
      siteY[i] = p.y;
    }

    final buckets = List.generate(subCount, (_) => <int>[]);
    for (
      var j = rows.memberOffsets[index];
      j < rows.memberOffsets[index + 1];
      j++
    ) {
      final row = rows.memberRows[j];
      final p = projection.project(points.lats[row], points.lngs[row]);
      var best = 0;
      var bestSq = double.infinity;
      for (var i = 0; i < subCount; i++) {
        final dx = p.x - siteX[i];
        final dy = p.y - siteY[i];
        final dSq = dx * dx + dy * dy;
        if (dSq < bestSq) {
          bestSq = dSq;
          best = i;
        }
      }
      buckets[best].add(row);
    }

    final leaderRows = Int32List(subCount);
    final memberRows = <int>[];
    final memberOffsets = Int32List(subCount + 1);
    final hullLats = <double>[];
    final hullLngs = <double>[];
    final hullOffsets = Int32List(subCount + 1);
    for (var i = 0; i < subCount; i++) {
      final members = buckets[i];
      if (members.isEmpty) return null;
      // Members arrive in the parent's own slice order, which is rank order,
      // so the first to land is the leader.
      leaderRows[i] = members.first;
      memberRows.addAll(members);
      memberOffsets[i + 1] = memberRows.length;
      for (
        var v = rows.subHullOffsets[lo + i];
        v < rows.subHullOffsets[lo + i + 1];
        v++
      ) {
        hullLats.add(rows.subHullLats[v]);
        hullLngs.add(rows.subHullLngs[v]);
      }
      hullOffsets[i + 1] = hullLats.length;
    }

    return ClusterRows(
      leaderRows: leaderRows,
      memberRows: Int32List.fromList(memberRows),
      memberOffsets: memberOffsets,
      spreads: Float64List.sublistView(rows.subSpreads, lo, lo + subCount),
      claimSpreads: Float64List.sublistView(
        rows.subClaimSpreads,
        lo,
        lo + subCount,
      ),
      hullLats: Float64List.fromList(hullLats),
      hullLngs: Float64List.fromList(hullLngs),
      hullOffsets: hullOffsets,
      centroidLats: Float64List.sublistView(
        rows.subCentroidLats,
        lo,
        lo + subCount,
      ),
      centroidLngs: Float64List.sublistView(
        rows.subCentroidLngs,
        lo,
        lo + subCount,
      ),
      // No layer of its own yet — the pass that computes one is the request
      // this serve fires off behind itself.
      subOffsets: Int32List(subCount + 1),
      subSiteRows: Int32List(0),
      subLeaderRows: Int32List(0),
      subCounts: Int32List(0),
      subSpreads: Float64List(0),
      subClaimSpreads: Float64List(0),
      subCentroidLats: Float64List(0),
      subCentroidLngs: Float64List(0),
      subHullLats: Float64List(0),
      subHullLngs: Float64List(0),
      subHullOffsets: Int32List(1),
    );
  }
}
