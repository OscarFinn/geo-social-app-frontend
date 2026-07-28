import 'package:geo_social/core/engines/clustering/marker_cluster.dart';
import 'package:geo_social/core/engines/map_render/scene_marker.dart';
import 'package:geo_social/core/models/far_cell.dart';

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

bool farSame(List<FarCell> a, List<FarCell>? b) {
  if (b == null || a.length != b.length) return false;
  if (identical(a, b)) return true;
  for (var i = 0; i < a.length; i++) {
    final ca = a[i], cb = b[i];
    if (ca.cellId != cb.cellId ||
        ca.patina != cb.patina ||
        ca.pulse != cb.pulse) {
      return false;
    }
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

/// True if a marker list is unchanged, element-wise — same markers, same
/// order (order is draw-order-relevant, so a reorder counts as a change).
bool markersSame(List<SceneMarker> a, List<SceneMarker> b) {
  if (identical(a, b)) return true;
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}
