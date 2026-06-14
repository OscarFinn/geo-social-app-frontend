import '../clustering/marker_cluster.dart';
import '../models/discovery_cell.dart';
import '../models/post.dart';

bool clustersSame(List<MarkerCluster> a, List<MarkerCluster>? b) {
  if (b == null || a.length != b.length) return false;
  if (identical(a, b)) return true;
  for (var i = 0; i < a.length; i++) {
    final ca = a[i], cb = b[i];
    if (ca.seed.id != cb.seed.id ||
        ca.count != cb.count ||
        ca.radiusMetres != cb.radiusMetres) {
      return false;
    }
  }
  return true;
}

bool discoverySame(List<DiscoveryCell> a, List<DiscoveryCell>? b) {
  if (b == null || a.length != b.length) return false;
  if (identical(a, b)) return true;
  for (var i = 0; i < a.length; i++) {
    final ca = a[i], cb = b[i];
    if (ca.cellId != cb.cellId || ca.postCount != cb.postCount) return false;
  }
  return true;
}

bool feedSame(List<Post> a, List<Post>? b, String? activeA, String? activeB) {
  if (b == null) return false;
  if (activeA != activeB) return false;
  if (identical(a, b)) return true;
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i].id != b[i].id) return false;
  }
  return true;
}

/// Returns true if the highlight state (primaryId + highlightIds) is unchanged.
bool highlightSame(
  String? primaryA,
  String? primaryB,
  Set<String> hlA,
  Set<String> hlB,
) {
  if (primaryA != primaryB) return false;
  if (hlA.length != hlB.length) return false;
  if (identical(hlA, hlB)) return true;
  return hlA.containsAll(hlB);
}
