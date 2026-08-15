import 'package:geo_social/core/models/far_cell.dart';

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
