import 'dart:math';

import 'package:geo_social/core/engines/mercator.dart';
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
  MarkerCluster({
    required this.seed,
    required this.count,
    required this.radiusMetres,
    required this.spread,
    required this.memberIds,
    required this.hull,
    required this.centroid,
  });

  /// Highest-ranked member; the drill/thumbnail anchor (the marker itself is
  /// drawn at [centroid]).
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

  /// The cell's convex-hull ring (CCW, not closed), in lat/lng — always ≥ 1
  /// vertex: `convexHull`'s raw output for the cell's members (1 for a
  /// standalone marker, 2 for a pair or any collinear run, ≥3 otherwise).
  /// What shape a given vertex count draws as is a render-side decision, not
  /// this field's.
  final List<({double lat, double lng})> hull;

  /// Where the marker (count + post-type label) is drawn — [hull]'s area
  /// centroid when it has ≥ 3 vertices, otherwise the plain mean of member
  /// coordinates.
  final ({double lat, double lng}) centroid;

  /// [centroid]'s mercator x fraction, cached: the centroid never changes
  /// after construction, but every cull/partition pass reads this, so
  /// computing it once per instance beats recomputing it once per read.
  late final double centroidMx = mercatorXFraction(centroid.lng);

  /// [centroid]'s mercator y fraction — see [centroidMx].
  late final double centroidMy = mercatorYFraction(centroid.lat);

  double get density => count / (pi * radiusMetres * radiusMetres);
}
