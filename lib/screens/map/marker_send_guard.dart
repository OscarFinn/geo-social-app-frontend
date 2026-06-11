import '../../clustering/marker_cluster.dart';
import '../../models/discovery_cluster.dart';

/// Returns true when [a] and [b] carry identical marker payloads — same seed
/// id, count, and spread at every position. Returns false when [b] is null so
/// the first send is never skipped.
bool clustersSame(List<MarkerCluster> a, List<MarkerCluster>? b) {
  if (b == null || a.length != b.length) return false;
  if (identical(a, b)) return true;
  for (var i = 0; i < a.length; i++) {
    final ca = a[i], cb = b[i];
    if (ca.seed.id != cb.seed.id || ca.count != cb.count || ca.spread != cb.spread) {
      return false;
    }
  }
  return true;
}

/// Returns true when [a] and [b] carry identical discovery payloads — same
/// cellId and postCount at every position.
bool discoverySame(List<DiscoveryCluster> a, List<DiscoveryCluster>? b) {
  if (b == null || a.length != b.length) return false;
  if (identical(a, b)) return true;
  for (var i = 0; i < a.length; i++) {
    final ca = a[i], cb = b[i];
    if (ca.cellId != cb.cellId || ca.postCount != cb.postCount) return false;
  }
  return true;
}
