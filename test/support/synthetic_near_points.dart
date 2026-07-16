/// Deterministic synthetic [NearPointColumns] generator for clustering
/// benchmarks and future perf tests — same [seed] and params always produce
/// byte-identical output, so separate runs (e.g. before/after an isolate
/// rewrite) are measuring the same input.
library;

import 'dart:math';
import 'dart:typed_data';

import 'package:geo_social/core/models/near_point_columns.dart';

const _kEarthRadiusMetres = 6378137.0;

/// Generates [n] points scattered uniformly by area inside a disc of
/// [radiusMetres] around ([centerLat], [centerLng]) — the shape of the real
/// readable disc (`kNearRadius` in `map_fetch_provider.dart`). Scores are
/// net-vote-shaped integers in `[-200, 200]`; `publishedAt` timestamps spread
/// over the 30 days before [now] (defaults to a fixed instant, not
/// `DateTime.now()`, so output stays reproducible across runs). Every row is
/// public/not-friend/not-own/text-only (all-zero flags) — irrelevant to the
/// clustering pipeline, which never reads them.
NearPointColumns generateSyntheticNearPoints({
  int n = 250000,
  int seed = 1,
  double centerLat = 51.5,
  double centerLng = -0.12,
  double radiusMetres = 500,
  DateTime? now,
}) {
  final random = Random(seed);
  final ids = List<String>.filled(n, '');
  final lats = Float64List(n);
  final lngs = Float64List(n);
  final scores = Int32List(n);
  final published = Int64List(n);
  final flags = Uint8List(n);

  final mPerDegLat = _kEarthRadiusMetres * pi / 180;
  final mPerDegLng = mPerDegLat * cos(centerLat * pi / 180);
  final nowUnix =
      (now ?? DateTime.utc(2026)).millisecondsSinceEpoch ~/ 1000;

  for (var i = 0; i < n; i++) {
    // sqrt(random) radius keeps the scatter uniform by area rather than
    // bunched toward the centre (naive r = random*radius over-samples r≈0).
    final r = radiusMetres * sqrt(random.nextDouble());
    final theta = random.nextDouble() * 2 * pi;
    final north = r * sin(theta);
    final east = r * cos(theta);

    ids[i] = 'synthetic-$i';
    lats[i] = centerLat + north / mPerDegLat;
    lngs[i] = centerLng + east / mPerDegLng;
    scores[i] = random.nextInt(401) - 200;
    published[i] = nowUnix - random.nextInt(30 * 24 * 3600);
  }

  return NearPointColumns(
    ids: ids,
    lats: lats,
    lngs: lngs,
    scores: scores,
    publishedAtTimestamps: published,
    flags: flags,
  );
}
