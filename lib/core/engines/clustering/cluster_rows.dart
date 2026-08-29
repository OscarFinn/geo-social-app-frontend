import 'dart:typed_data';

import 'package:geo_social/core/models/near_point.dart';
import 'package:geo_social/core/models/near_point_columns.dart';
import 'package:geo_social/core/engines/clustering/marker_cluster.dart';

/// The greedy pass's result as dense typed arrays instead of an object
/// graph — the shape a clustering worker isolate can hand back to the UI
/// isolate as a handful of buffer copies rather than a `MarkerCluster` tree.
/// A "row" is an index into the point columns (`NearPointColumns`) the pass
/// was run over, not a cluster id.
///
/// Cluster `c`'s members are the slice `memberRows[memberOffsets[c] ..
/// memberOffsets[c + 1]]`, in the order the greedy pass produced them —
/// seed first, so `seedRows[c] == memberRows[memberOffsets[c]]` always
/// holds.
class ClusterRows {
  const ClusterRows({
    required this.seedRows,
    required this.memberRows,
    required this.memberOffsets,
    required this.spreads,
    required this.hullLats,
    required this.hullLngs,
    required this.hullOffsets,
    required this.centroidLats,
    required this.centroidLngs,
  });

  /// Row index of each cluster's seed, cluster order.
  final Int32List seedRows;

  /// Every cluster's member rows concatenated, seed first within each
  /// cluster's own slice — sliced per-cluster by [memberOffsets].
  final Int32List memberRows;

  /// Length `seedRows.length + 1`; `memberOffsets[c]..memberOffsets[c + 1]`
  /// bounds cluster `c`'s slice of [memberRows].
  final Int32List memberOffsets;

  /// Metres from each cluster's seed to its farthest member, cluster order.
  final Float64List spreads;

  /// Every cluster's hull vertex lats concatenated, CCW, in `convexHull`
  /// order — sliced per-cluster by [hullOffsets]. Unprojected (lat/lng), not
  /// member row indices — see `assignToNearestSite` for why.
  final Float64List hullLats;

  /// Parallel lngs to [hullLats].
  final Float64List hullLngs;

  /// Length `seedRows.length + 1`; `hullOffsets[c]..hullOffsets[c + 1]`
  /// bounds cluster `c`'s slice of [hullLats]/[hullLngs] — always ≥ 1 vertex,
  /// exactly [convexHull]'s raw output for that cell's members. What shape a
  /// vertex count of 1/2/≥3 draws as is a render-side decision
  /// (`hulls_binding.dart`), not this pass's.
  final Int32List hullOffsets;

  /// Each cluster's marker-label anchor: its hull's area centroid, or the
  /// mean of member coordinates when its hull has fewer than 3 vertices.
  final Float64List centroidLats;

  /// Parallel lngs to [centroidLats].
  final Float64List centroidLngs;
}

/// Rebuilds the finished cluster list a worker reply describes — reads
/// fields off [points] by row index, no re-clustering. The memberIds build
/// is the only expensive part; [memberIdsStopwatch] times it when passed.
List<MarkerCluster> materializeClusters(
  NearPointColumns points,
  ClusterRows rows,
  double radiusMetres, {
  Stopwatch? memberIdsStopwatch,
}) {
  final c = rows.seedRows.length;
  final clusters = <MarkerCluster>[];
  for (var i = 0; i < c; i++) {
    memberIdsStopwatch?.start();
    final memberIds = [
      for (var j = rows.memberOffsets[i]; j < rows.memberOffsets[i + 1]; j++)
        points.ids[rows.memberRows[j]],
    ];
    memberIdsStopwatch?.stop();
    clusters.add(
      MarkerCluster(
        seed: NearPoint.fromColumns(points, rows.seedRows[i]),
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
