import 'package:geo_social/core/models/near_point.dart';

/// One rendered cluster marker emitted by the greedy pass.
///
/// A cluster always has a [seed] (the highest-ranked post it was built around,
/// drawn as the marker's thumbnail) and a [count] of members. [radiusMetres] is
/// the catchment radius the cluster was built with — the disc of ground the seed
/// represents, used to size the marker so it covers map area. [spread] is the
/// distance in metres from the seed to its farthest member, retained for future
/// drill-in / hull work. A standalone marker (a post that absorbed no
/// neighbours) has `count == 1` and `spread == 0`.
class MarkerCluster {
  const MarkerCluster({
    required this.seed,
    required this.count,
    required this.radiusMetres,
    required this.spread,
    required this.memberIds,
  });

  /// Highest-ranked member; the marker is drawn at its location.
  final NearPoint seed;

  /// Number of members, including the seed.
  final int count;

  /// Catchment radius in metres the cluster was built with (bin absorption
  /// radius); the ground footprint the marker is drawn to cover.
  final double radiusMetres;

  /// Metres from the seed to its farthest member; 0 for a standalone marker.
  final double spread;

  /// Member post ids in sort order (seed first); kept for future drill-in.
  final List<String> memberIds;
}
