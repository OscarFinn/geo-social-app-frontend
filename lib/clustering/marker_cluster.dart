import '../models/post_point.dart';

/// One rendered cluster marker emitted by the greedy pass.
///
/// A cluster always has a [seed] (the highest-ranked post it was built around,
/// drawn as the marker's thumbnail) and a [count] of members. [spread] is the
/// distance in metres from the seed to its farthest member — used to size the
/// marker (dense clusters draw small, sparse ones large). A standalone marker
/// (a post that absorbed no neighbours) has `count == 1` and `spread == 0`.
class MarkerCluster {
  const MarkerCluster({
    required this.seed,
    required this.count,
    required this.spread,
    required this.memberIds,
  });

  /// Highest-ranked member; the marker is drawn at its location.
  final PostPoint seed;

  /// Number of members, including the seed.
  final int count;

  /// Metres from the seed to its farthest member; 0 for a standalone marker.
  final double spread;

  /// Member post ids in sort order (seed first); kept for future drill-in.
  final List<String> memberIds;
}
