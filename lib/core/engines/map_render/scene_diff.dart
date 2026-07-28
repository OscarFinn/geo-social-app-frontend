import 'package:geo_social/core/engines/clustering/marker_cluster.dart';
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

/// True if the seed id → slot map is unchanged (same seeds, same slots).
bool previewSlotsSame(Map<String, int> a, Map<String, int> b) {
  if (identical(a, b)) return true;
  if (a.length != b.length) return false;
  for (final entry in a.entries) {
    if (b[entry.key] != entry.value) return false;
  }
  return true;
}

/// True if a set of seed ids is unchanged — the text-marker set, the
/// offscreen set, or any other per-seed flag a source republish gates on.
bool seedSetSame(Set<String> a, Set<String> b) {
  if (identical(a, b)) return true;
  if (a.length != b.length) return false;
  return a.containsAll(b);
}

/// True if the seed id → broken body text map is unchanged.
bool seedSnippetsSame(Map<String, String> a, Map<String, String> b) {
  if (identical(a, b)) return true;
  if (a.length != b.length) return false;
  for (final entry in a.entries) {
    if (b[entry.key] != entry.value) return false;
  }
  return true;
}
