import 'package:geo_social/core/engines/clustering/near_point_clusterer.dart'
    show ClusterSort;
import 'package:geo_social/core/engines/clustering/marker_cluster.dart';
import 'package:geo_social/core/models/near_point.dart';

/// The cluster whose [MarkerCluster.leader] ranks highest under [sort], or
/// `null` for an empty [clusters]. Mirrors [buildRankOrderTyped]'s comparator
/// exactly — score desc then `publishedAt` desc then id asc for
/// [ClusterSort.score]; `publishedAt` desc then id asc for
/// [ClusterSort.recency] — so "top of the sort" means the same thing whether
/// site selection is ranking a candidate or a caller is picking a cluster to
/// act on (e.g. the drill-in test seam).
MarkerCluster? topRankedCluster(
  List<MarkerCluster> clusters,
  ClusterSort sort,
) {
  if (clusters.isEmpty) return null;
  var top = clusters.first;
  for (final c in clusters.skip(1)) {
    if (_ranksHigher(c.leader, top.leader, sort)) top = c;
  }
  return top;
}

/// True if [a] ranks strictly ahead of [b] under [sort].
bool _ranksHigher(NearPoint a, NearPoint b, ClusterSort sort) {
  switch (sort) {
    case ClusterSort.score:
      if (a.score != b.score) return a.score > b.score;
      if (a.publishedAt != b.publishedAt) {
        return a.publishedAt.isAfter(b.publishedAt);
      }
    case ClusterSort.recency:
      if (a.publishedAt != b.publishedAt) {
        return a.publishedAt.isAfter(b.publishedAt);
      }
  }
  return a.id.compareTo(b.id) < 0;
}

/// Up to [count] clusters sampled at evenly-spaced rank positions across the
/// [clusters] that have at least [minMembers] members — highest-ranked first
/// (index 0) to lowest. [clusters] is assumed in rank order, as
/// `clustersProvider` emits it. The harness drills these to show shape quality
/// across the rank order: top-ranked cells seed first and take clean discs,
/// low-ranked cells inherit the bitten crescents, so a spread puts a clean
/// cell and a gerrymandered one in the same run. Singletons and tiny clusters
/// are excluded — they have no shape to judge. Returns all qualifying clusters
/// when fewer than [count] qualify.
List<MarkerCluster> rankSpreadClusters(
  List<MarkerCluster> clusters, {
  int count = 4,
  int minMembers = 10,
}) {
  final qualifying = [
    for (final c in clusters)
      if (c.count >= minMembers) c,
  ];
  if (qualifying.length <= count) return qualifying;
  final picked = <MarkerCluster>[];
  final seen = <int>{};
  for (var i = 0; i < count; i++) {
    final pos = (i * (qualifying.length - 1) / (count - 1)).round();
    if (seen.add(pos)) picked.add(qualifying[pos]);
  }
  return picked;
}
