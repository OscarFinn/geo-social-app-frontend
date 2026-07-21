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
    required this.hullScales,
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
  /// bounds cluster `c`'s slice of [hullLats]/[hullLngs]. An empty slice
  /// means a degenerate/fallback cell — too few members, fully collinear, or
  /// a hull that failed a shape gate in `assignToNearestSite`.
  final Int32List hullOffsets;

  /// Each cluster's display-only hull inflation, cluster order — `1.0` when
  /// the hull is shown at its real size or the cell has no hull to inflate.
  /// Applied about the centroid, never baked into [hullLats]/[hullLngs]
  /// themselves, so drill framing keeps sizing off the hull's real extent.
  final Float64List hullScales;

  /// Each cluster's marker-label anchor: its hull's area centroid, or the
  /// mean of member coordinates when the cell has no drawable hull.
  final Float64List centroidLats;

  /// Parallel lngs to [centroidLats].
  final Float64List centroidLngs;
}

/// Rebuilds the [MarkerCluster] list [rows] describes over [points] — O(C)
/// in cluster count plus one O(N) pass over member ids, reading seed and
/// member fields straight off [points]' columns by row index rather than
/// re-clustering. Reproduces exactly what the flat `greedyCluster` builds
/// for the same rows.
List<MarkerCluster> materializeClusters(
  NearPointColumns points,
  ClusterRows rows,
  double radiusMetres,
) {
  final c = rows.seedRows.length;
  return [
    for (var i = 0; i < c; i++)
      MarkerCluster(
        seed: NearPoint.fromColumns(points, rows.seedRows[i]),
        count: rows.memberOffsets[i + 1] - rows.memberOffsets[i],
        radiusMetres: radiusMetres,
        spread: rows.spreads[i],
        memberIds: [
          for (
            var j = rows.memberOffsets[i];
            j < rows.memberOffsets[i + 1];
            j++
          )
            points.ids[rows.memberRows[j]],
        ],
        hull: [
          for (var j = rows.hullOffsets[i]; j < rows.hullOffsets[i + 1]; j++)
            (lat: rows.hullLats[j], lng: rows.hullLngs[j]),
        ],
        hullScale: rows.hullScales[i],
        centroid: (lat: rows.centroidLats[i], lng: rows.centroidLngs[i]),
      ),
  ];
}
