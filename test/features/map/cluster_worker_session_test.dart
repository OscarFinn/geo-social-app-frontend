import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:geo_social/core/engines/clustering/cluster_rows.dart';
import 'package:geo_social/core/engines/clustering/near_point_clusterer.dart';
import 'package:geo_social/core/engines/clustering/zoom_radius.dart';
import 'package:geo_social/core/engines/clustering/marker_cluster.dart';
import 'package:geo_social/core/models/near_point_columns.dart';
import 'package:geo_social/features/map/cluster_worker_session.dart';

import '../../support/synthetic_near_points.dart';

// generateSyntheticNearPoints defaults to this centre; every request below
// uses it too, so origin-cache assertions mean what they say.
const _baseLat = 51.5;
const _baseLng = -0.12;

// Same conversion generateSyntheticNearPoints and the equivalence suite use,
// so a point placed [east]/[north] metres from the origin round-trips
// through buildClusterIndex's projection at the precision hand-placed
// fixtures below need.
const _kEarthRadiusMetres = 6378137.0;
final double _mPerDegLat = _kEarthRadiusMetres * pi / 180;
final double _mPerDegLng = _mPerDegLat * cos(_baseLat * pi / 180);

/// A single hand-placed row, [east]/[north] metres from ([_baseLat],
/// [_baseLng]) — the fixture builder the sizing/floor tests below use to
/// control exact inter-point distances, unlike [generateSyntheticNearPoints]'s
/// random scatter.
NearPointColumns _placedColumns(
  List<({String id, double east, double north, int score})> rows,
) {
  final n = rows.length;
  return NearPointColumns(
    ids: [for (final r in rows) r.id],
    lats: Float64List.fromList([
      for (final r in rows) _baseLat + r.north / _mPerDegLat,
    ]),
    lngs: Float64List.fromList([
      for (final r in rows) _baseLng + r.east / _mPerDegLng,
    ]),
    scores: Int32List.fromList([for (final r in rows) r.score]),
    publishedAtTimestamps: Int64List.fromList([
      for (final _ in rows) DateTime(2026, 1, 1).millisecondsSinceEpoch ~/ 1000,
    ]),
    flags: Uint8List(n),
  );
}

SetPointsRequest _setPointsFrom(NearPointColumns points, int generation) {
  return SetPointsRequest(
    generation: generation,
    ids: points.ids,
    lats: points.lats,
    lngs: points.lngs,
    scores: points.scores,
    publishedAtSeconds: points.publishedAtTimestamps,
  );
}

/// Fresh typed-array copies of [points]' columns — deliberately not
/// `identical()` to the source arrays, so cache-survival assertions exercise
/// the element-wise comparison path rather than the `identical()` fast path.
SetPointsRequest _copiedSetPointsFrom(NearPointColumns points, int generation) {
  return SetPointsRequest(
    generation: generation,
    ids: List<String>.of(points.ids),
    lats: Float64List.fromList(points.lats),
    lngs: Float64List.fromList(points.lngs),
    scores: Int32List.fromList(points.scores),
    publishedAtSeconds: Int64List.fromList(points.publishedAtTimestamps),
  );
}

ClusterRequest _clusterRequest({
  required int requestId,
  required int generation,
  required double radius,
  double lat = _baseLat,
  double lng = _baseLng,
  ClusterSort sort = ClusterSort.score,
  Int32List? scope,
}) {
  return ClusterRequest(
    requestId: requestId,
    generation: generation,
    originLat: lat,
    originLng: lng,
    sort: sort,
    radiusMetres: radius,
    subdivisionDivisor: kSubdivisionDivisor,
    subdivisionFloorMetres: kSubdivisionFloorMetres,
    scopeRows: scope,
  );
}

void _expectSameClusters(
  NearPointColumns points,
  ClusterRows rows,
  double radius,
  List<MarkerCluster> expected,
) {
  final actual = materializeClusters(points, rows, radius);
  expect(actual.length, expected.length);
  for (var i = 0; i < actual.length; i++) {
    expect(
      actual[i].leader.id,
      expected[i].leader.id,
      reason: 'cluster $i seed',
    );
    expect(
      actual[i].memberIds,
      expected[i].memberIds,
      reason: 'cluster $i memberIds',
    );
    expect(actual[i].count, expected[i].count, reason: 'cluster $i count');
    expect(
      actual[i].spread,
      closeTo(expected[i].spread, 1e-9),
      reason: 'cluster $i spread',
    );
  }
}

void main() {
  group('ClusterWorkerSession — matches the direct pipeline', () {
    test(
      'reply rows materialize to the same clusters clusterPoints produces',
      () {
        final points = generateSyntheticNearPoints(n: 5000, seed: 21);
        final session = ClusterWorkerSession();
        final ack = session.handle(_setPointsFrom(points, 1)) as SetPointsAck;
        expect(ack.generation, 1);

        var requestId = 0;
        for (final sort in ClusterSort.values) {
          for (final radius in [40.0, 120.0]) {
            final reply =
                session.handle(
                      _clusterRequest(
                        requestId: requestId++,
                        generation: 1,
                        radius: radius,
                        sort: sort,
                      ),
                    )
                    as ClusterReply;

            final expected = clusterPoints(
              points: points,
              centerLat: _baseLat,
              centerLng: _baseLng,
              radiusMetres: radius,
              sort: sort,
            );
            _expectSameClusters(points, reply.rows, radius, expected);
          }
        }
      },
    );
  });

  group('ClusterWorkerSession — assign timing', () {
    test('assignMs measures a real sub-part of the total clusteringMs sweep', () {
      final points = generateSyntheticNearPoints(n: 3000, seed: 17);
      final session = ClusterWorkerSession();
      session.handle(_setPointsFrom(points, 1));

      final reply =
          session.handle(
                _clusterRequest(requestId: 1, generation: 1, radius: 40),
              )
              as ClusterReply;

      // clusteringMs is the whole two-sweep total (site selection + nearest-site
      // assignment); assignMs isolates just the second sweep, so it can
      // never exceed the total it's part of.
      expect(reply.timings.assignMs, greaterThanOrEqualTo(0));
      expect(
        reply.timings.clusteringMs,
        greaterThanOrEqualTo(reply.timings.assignMs),
      );
    });

    test('every sweep is recorded explicitly, so the three of them sum to '
        'clusteringMs exactly — not a value derived by subtracting one from '
        'the others', () {
      final points = generateSyntheticNearPoints(n: 3000, seed: 17);
      final session = ClusterWorkerSession();
      session.handle(_setPointsFrom(points, 1));

      final reply =
          session.handle(
                _clusterRequest(requestId: 1, generation: 1, radius: 40),
              )
              as ClusterReply;
      final t = reply.timings;

      expect(t.siteSelectMs, greaterThanOrEqualTo(0));
      expect(t.subSelectMs, greaterThanOrEqualTo(0));
      expect(
        t.siteSelectMs + t.subSelectMs + t.assignMs,
        closeTo(t.clusteringMs, 1e-9),
      );
    });

    test('the assignment breakdown reports sane counts, matching the rows '
        'the same reply carries', () {
      final points = generateSyntheticNearPoints(n: 3000, seed: 17);
      final session = ClusterWorkerSession();
      session.handle(_setPointsFrom(points, 1));

      const radius = 40.0;
      final reply =
          session.handle(
                _clusterRequest(requestId: 1, generation: 1, radius: radius),
              )
              as ClusterReply;
      final t = reply.timings;

      expect(t.pointsInScope, points.ids.length);
      expect(t.sitesOut, reply.rows.leaderRows.length);
      expect(t.radiusMetres, radius);
      expect(t.siteTreeBuildMs, greaterThanOrEqualTo(0));
      expect(t.nearestQueriesMs, greaterThanOrEqualTo(0));
      expect(t.cellMeasureMs, greaterThanOrEqualTo(0));
      expect(t.bucketRankSortMs, greaterThanOrEqualTo(0));
      expect(t.spreadCentroidMs, greaterThanOrEqualTo(0));
      expect(t.hullBuildMs, greaterThanOrEqualTo(0));
      expect(t.outputPackMs, greaterThanOrEqualTo(0));

      // The main layer always builds a real hull per cell over every
      // in-scope point: convexHull's input arrives pre-sorted now, so it
      // never times a sort, and the call/point counts match the cell count
      // and the full resident point set.
      expect(t.hullSortMs, 0);
      expect(t.hullCalls, t.sitesOut);
      expect(t.hullPoints, t.pointsInScope);

      // A cell at the subdivision floor gets no sub-sites at all, so unlike
      // the main layer, sub-hull points can fall short of pointsInScope —
      // re-derived from the reply's own per-sub-cell counts rather than
      // assumed equal to it.
      final subHullPointsFromRows = reply.rows.subCounts.fold<int>(
        0,
        (sum, count) => sum + count,
      );
      expect(t.subHullBuildMs, greaterThanOrEqualTo(0));
      expect(t.subHullSortMs, 0);
      expect(t.subHullCalls, t.subSitesOut);
      expect(t.subHullPoints, subHullPointsFromRows);
      expect(t.subHullPoints, lessThanOrEqualTo(t.pointsInScope));

      expect(t.dealOutMs, greaterThanOrEqualTo(0));
    });

    test('a scoped request reports pointsInScope as the scope length', () {
      final points = generateSyntheticNearPoints(n: 200, seed: 5);
      final session = ClusterWorkerSession();
      session.handle(_setPointsFrom(points, 1));
      final scope = Int32List.fromList([0, 1, 2, 3, 4]);

      final reply =
          session.handle(
                ClusterRequest(
                  requestId: 1,
                  generation: 1,
                  originLat: _baseLat,
                  originLng: _baseLng,
                  sort: ClusterSort.score,
                  radiusMetres: 40,
                  subdivisionDivisor: kSubdivisionDivisor,
                  subdivisionFloorMetres: kSubdivisionFloorMetres,
                  scopeRows: scope,
                ),
              )
              as ClusterReply;

      expect(reply.timings.pointsInScope, scope.length);
    });
  });

  group('ClusterWorkerSession — sweep order', () {
    test(
      'built on the first request after new positions, reused after that',
      () {
        final points = generateSyntheticNearPoints(n: 2000, seed: 11);
        final session = ClusterWorkerSession();
        session.handle(_setPointsFrom(points, 1));

        final first =
            session.handle(
                  _clusterRequest(requestId: 1, generation: 1, radius: 40),
                )
                as ClusterReply;
        expect(first.timings.orderBuildMs, greaterThan(0));

        final second =
            session.handle(
                  _clusterRequest(requestId: 2, generation: 1, radius: 90),
                )
                as ClusterReply;
        expect(second.timings.orderBuildMs, 0);
      },
    );

    test('positions changing rebuilds it; a score-only refresh does not', () {
      final points = generateSyntheticNearPoints(n: 500, seed: 19);
      final session = ClusterWorkerSession();
      session.handle(_setPointsFrom(points, 1));
      session.handle(
        _clusterRequest(requestId: 1, generation: 1, radius: 40),
      ); // builds the sweep order

      final refreshedScores = Int32List.fromList([
        for (final s in points.scores) s + 1,
      ]);
      session.handle(
        SetPointsRequest(
          generation: 2,
          ids: points.ids,
          lats: points.lats,
          lngs: points.lngs,
          scores: refreshedScores,
          publishedAtSeconds: points.publishedAtTimestamps,
        ),
      );
      final scoreRefresh =
          session.handle(
                _clusterRequest(requestId: 2, generation: 2, radius: 40),
              )
              as ClusterReply;
      expect(scoreRefresh.timings.orderBuildMs, 0);

      final movedLats = Float64List.fromList([
        for (final lat in points.lats) lat + 0.01,
      ]);
      session.handle(
        SetPointsRequest(
          generation: 3,
          ids: points.ids,
          lats: movedLats,
          lngs: points.lngs,
          scores: refreshedScores,
          publishedAtSeconds: points.publishedAtTimestamps,
        ),
      );
      final afterMove =
          session.handle(
                _clusterRequest(requestId: 3, generation: 3, radius: 40),
              )
              as ClusterReply;
      expect(afterMove.timings.orderBuildMs, greaterThan(0));
    });
  });

  group('ClusterWorkerSession — index cache', () {
    test(
      'same origin, different radius on the second request → index cache hit',
      () {
        final points = generateSyntheticNearPoints(n: 2000, seed: 3);
        final session = ClusterWorkerSession();
        session.handle(_setPointsFrom(points, 1));

        final first =
            session.handle(
                  _clusterRequest(requestId: 1, generation: 1, radius: 40),
                )
                as ClusterReply;
        expect(first.timings.indexCacheHit, isFalse);

        final second =
            session.handle(
                  _clusterRequest(requestId: 2, generation: 1, radius: 90),
                )
                as ClusterReply;
        expect(second.timings.indexCacheHit, isTrue);

        final expected = clusterPoints(
          points: points,
          centerLat: _baseLat,
          centerLng: _baseLng,
          radiusMetres: 90,
          sort: ClusterSort.score,
        );
        _expectSameClusters(points, second.rows, 90, expected);
      },
    );

    test('origin moved → index cache miss', () {
      final points = generateSyntheticNearPoints(n: 2000, seed: 4);
      final session = ClusterWorkerSession();
      session.handle(_setPointsFrom(points, 1));

      session.handle(_clusterRequest(requestId: 1, generation: 1, radius: 40));
      final moved =
          session.handle(
                _clusterRequest(
                  requestId: 2,
                  generation: 1,
                  radius: 40,
                  lat: _baseLat + 0.01,
                ),
              )
              as ClusterReply;
      expect(moved.timings.indexCacheHit, isFalse);
    });
  });

  group('ClusterWorkerSession — generation vs. content', () {
    test(
      'identical content under a new generation keeps both caches, reply carries the new generation',
      () {
        final points = generateSyntheticNearPoints(n: 2000, seed: 5);
        final session = ClusterWorkerSession();
        session.handle(_setPointsFrom(points, 1));
        session.handle(
          _clusterRequest(requestId: 1, generation: 1, radius: 40),
        ); // warms both caches

        final ack =
            session.handle(_copiedSetPointsFrom(points, 2)) as SetPointsAck;
        expect(ack.generation, 2);

        final reply =
            session.handle(
                  _clusterRequest(requestId: 2, generation: 2, radius: 40),
                )
                as ClusterReply;
        expect(reply.generation, 2);
        expect(reply.timings.indexCacheHit, isTrue);
        expect(reply.timings.rankCacheHit, isTrue);
      },
    );

    test(
      'score refresh (new scores only) survives the index cache but invalidates rank caches',
      () {
        final points = generateSyntheticNearPoints(n: 2000, seed: 9);
        final session = ClusterWorkerSession();
        session.handle(_setPointsFrom(points, 1));
        session.handle(
          _clusterRequest(requestId: 1, generation: 1, radius: 40),
        ); // warms both caches

        final refreshedScores = Int32List.fromList([
          for (final s in points.scores) s + 1,
        ]);
        session.handle(
          SetPointsRequest(
            generation: 2,
            ids: points.ids,
            lats: points.lats,
            lngs: points.lngs,
            scores: refreshedScores,
            publishedAtSeconds: points.publishedAtTimestamps,
          ),
        );

        final reply =
            session.handle(
                  _clusterRequest(requestId: 2, generation: 2, radius: 40),
                )
                as ClusterReply;
        expect(reply.timings.indexCacheHit, isTrue);
        expect(reply.timings.rankCacheHit, isFalse);
      },
    );
  });

  group('ClusterWorkerSession — rank cache per sort', () {
    test('sort flip builds its own rank cache; flipping back hits', () {
      final points = generateSyntheticNearPoints(n: 2000, seed: 13);
      final session = ClusterWorkerSession();
      session.handle(_setPointsFrom(points, 1));

      final scoreFirst =
          session.handle(
                _clusterRequest(
                  requestId: 1,
                  generation: 1,
                  radius: 40,
                  sort: ClusterSort.score,
                ),
              )
              as ClusterReply;
      expect(scoreFirst.timings.rankCacheHit, isFalse);

      final recencyFirst =
          session.handle(
                _clusterRequest(
                  requestId: 2,
                  generation: 1,
                  radius: 40,
                  sort: ClusterSort.recency,
                ),
              )
              as ClusterReply;
      expect(recencyFirst.timings.rankCacheHit, isFalse);

      final scoreAgain =
          session.handle(
                _clusterRequest(
                  requestId: 3,
                  generation: 1,
                  radius: 40,
                  sort: ClusterSort.score,
                ),
              )
              as ClusterReply;
      expect(scoreAgain.timings.rankCacheHit, isTrue);

      final recencyAgain =
          session.handle(
                _clusterRequest(
                  requestId: 4,
                  generation: 1,
                  radius: 40,
                  sort: ClusterSort.recency,
                ),
              )
              as ClusterReply;
      expect(recencyAgain.timings.rankCacheHit, isTrue);
    });
  });

  group('ClusterWorkerSession — rank cache bound', () {
    ClusterTimings timingsFor(
      ClusterWorkerSession session,
      int requestId,
      ClusterSort sort,
    ) {
      final reply =
          session.handle(
                _clusterRequest(
                  requestId: requestId,
                  generation: 1,
                  radius: 40,
                  sort: sort,
                ),
              )
              as ClusterReply;
      return reply.timings;
    }

    test('maxRankOrders: 1 — every sort flip evicts the other sort', () {
      final points = generateSyntheticNearPoints(n: 500, seed: 31);
      final session = ClusterWorkerSession(maxRankOrders: 1);
      session.handle(_setPointsFrom(points, 1));

      expect(timingsFor(session, 1, ClusterSort.score).rankCacheHit, isFalse);
      expect(timingsFor(session, 2, ClusterSort.recency).rankCacheHit, isFalse);
      // Score was evicted by the recency insert, so this is a miss again —
      // and this insert in turn evicts recency, so the fourth call misses too.
      expect(timingsFor(session, 3, ClusterSort.score).rankCacheHit, isFalse);
      expect(timingsFor(session, 4, ClusterSort.recency).rankCacheHit, isFalse);

      // An evicted-and-rebuilt rank order must still produce correct output.
      final rebuilt =
          session.handle(
                _clusterRequest(requestId: 5, generation: 1, radius: 40),
              )
              as ClusterReply;
      final expected = clusterPoints(
        points: points,
        centerLat: _baseLat,
        centerLng: _baseLng,
        radiusMetres: 40,
        sort: ClusterSort.score,
      );
      _expectSameClusters(points, rebuilt.rows, 40, expected);
    });

    test('maxRankOrders: 1 — a hit keeps the entry resident', () {
      // What this test CANNOT pin: use-order vs insert-order eviction.
      // Distinguishing LRU from FIFO needs a cache holding >= 2 entries plus
      // a third key to force an eviction, and ClusterSort has only two
      // values — at cap 1 any insert of the other sort evicts the sole entry
      // under both policies, and at cap 2 eviction never happens. What it
      // CAN pin: a hit neither evicts nor corrupts the resident entry.
      final points = generateSyntheticNearPoints(n: 500, seed: 37);
      final session = ClusterWorkerSession(maxRankOrders: 1);
      session.handle(_setPointsFrom(points, 1));

      expect(timingsFor(session, 1, ClusterSort.score).rankCacheHit, isFalse);
      expect(timingsFor(session, 2, ClusterSort.score).rankCacheHit, isTrue);
      expect(timingsFor(session, 3, ClusterSort.score).rankCacheHit, isTrue);
      expect(timingsFor(session, 4, ClusterSort.recency).rankCacheHit, isFalse);
    });

    test('default cap holds both sorts simultaneously — no eviction ever', () {
      final points = generateSyntheticNearPoints(n: 500, seed: 41);
      final session = ClusterWorkerSession();
      session.handle(_setPointsFrom(points, 1));

      expect(timingsFor(session, 1, ClusterSort.score).rankCacheHit, isFalse);
      expect(timingsFor(session, 2, ClusterSort.recency).rankCacheHit, isFalse);
      for (var i = 0; i < 3; i++) {
        expect(
          timingsFor(session, 3 + 2 * i, ClusterSort.score).rankCacheHit,
          isTrue,
        );
        expect(
          timingsFor(session, 4 + 2 * i, ClusterSort.recency).rankCacheHit,
          isTrue,
        );
      }
    });
  });

  group('ClusterWorkerSession — worker spans', () {
    test('spans are ordered, non-overlapping phase-to-phase, each t0 <= t1, '
        'named from the phase enum, and the whole-request span encloses '
        'every phase span', () {
      final points = generateSyntheticNearPoints(n: 2000, seed: 51);
      final session = ClusterWorkerSession();
      session.handle(_setPointsFrom(points, 1));

      final reply =
          session.handle(
                _clusterRequest(requestId: 1, generation: 1, radius: 40),
              )
              as ClusterReply;

      for (final span in reply.spans) {
        expect(WorkerPhase.values, contains(span.phase));
        expect(span.startUs, lessThanOrEqualTo(span.endUs));
      }

      final request = reply.spans.singleWhere(
        (s) => s.phase == WorkerPhase.request,
      );
      final phaseSpans = reply.spans
          .where((s) => s.phase != WorkerPhase.request)
          .toList();
      // One span per non-request phase, no repeats, none dropped.
      expect(phaseSpans.length, WorkerPhase.values.length - 1);
      expect(
        phaseSpans.map((s) => s.phase).toSet(),
        WorkerPhase.values.toSet()..remove(WorkerPhase.request),
      );

      for (final span in phaseSpans) {
        expect(span.startUs, greaterThanOrEqualTo(request.startUs));
        expect(span.endUs, lessThanOrEqualTo(request.endUs));
      }

      // The list itself is already in chronological order -- sorting it
      // by start time must be a no-op.
      final sortedByStart = [...phaseSpans]
        ..sort((a, b) => a.startUs.compareTo(b.startUs));
      expect(phaseSpans.map((s) => s.phase), sortedByStart.map((s) => s.phase));
      for (var i = 1; i < sortedByStart.length; i++) {
        expect(
          sortedByStart[i].startUs,
          greaterThanOrEqualTo(sortedByStart[i - 1].endUs),
          reason: 'sequential phases must not overlap',
        );
      }
    });
  });

  group('ClusterWorkerSession — rejected requests', () {
    test('cluster requested before any points were set → error reply', () {
      final session = ClusterWorkerSession();
      final reply = session.handle(
        _clusterRequest(requestId: 1, generation: 1, radius: 40),
      );
      expect(reply, isA<ClusterErrorReply>());
    });

    test('generation mismatch → error reply', () {
      final points = generateSyntheticNearPoints(n: 500, seed: 17);
      final session = ClusterWorkerSession();
      session.handle(_setPointsFrom(points, 1));
      final reply = session.handle(
        _clusterRequest(requestId: 1, generation: 2, radius: 40),
      );
      expect(reply, isA<ClusterErrorReply>());
    });
  });

  group('ClusterWorkerSession — scopeRows passthrough', () {
    test(
      'matches nearPointClusterRows(scope:) run directly on the same index/rankOrder',
      () {
        final points = generateSyntheticNearPoints(n: 500, seed: 23);
        final session = ClusterWorkerSession();
        session.handle(_setPointsFrom(points, 1));

        final scope = Int32List.fromList([
          for (var i = 0; i < points.length; i += 3) i,
        ]);
        final reply =
            session.handle(
                  _clusterRequest(
                    requestId: 1,
                    generation: 1,
                    radius: 60,
                    scope: scope,
                  ),
                )
                as ClusterReply;

        final index = buildClusterIndex(points, _baseLat, _baseLng);
        final order = buildRankOrder(points, ClusterSort.score);
        final expectedRows = nearPointClusterRows(
          index: index,
          rankOrder: order,
          radiusMetres: 60,
          scope: scope,
        );

        expect(reply.rows.leaderRows, expectedRows.leaderRows);
        expect(reply.rows.memberRows, expectedRows.memberRows);
        expect(reply.rows.memberOffsets, expectedRows.memberOffsets);
        expect(reply.rows.spreads, expectedRows.spreads);
      },
    );
  });

  group('ClusterWorkerSession — empty point set', () {
    test('empty resident points → empty rows reply, no crash', () {
      final session = ClusterWorkerSession();
      final ack =
          session.handle(
                SetPointsRequest(
                  generation: 1,
                  ids: const [],
                  lats: Float64List(0),
                  lngs: Float64List(0),
                  scores: Int32List(0),
                  publishedAtSeconds: Int64List(0),
                ),
              )
              as SetPointsAck;
      expect(ack.generation, 1);

      final reply =
          session.handle(
                _clusterRequest(requestId: 1, generation: 1, radius: 40),
              )
              as ClusterReply;
      expect(reply.rows.leaderRows, isEmpty);
      expect(
        materializeClusters(NearPointColumns.empty, reply.rows, 40),
        isEmpty,
      );
    });
  });

  group('ClusterWorkerSession — sub-cluster sizing', () {
    test(
      'sub-radii come from a cell\'s real assembled extent, not the '
      'narrower claim-time width a nearest-centre stray falls outside of',
      () {
        // X seeds first and claims Q and P within its wide claim reach, so
        // neither is left for A when A seeds next -- A's own claim spread is
        // 0. The final nearest-site pass reassigns both to A anyway, since
        // both sit closer to A than to X: real cell members the claim walk
        // never saw.
        final points = _placedColumns([
          (id: 'X', east: 0, north: 0, score: 1000),
          (id: 'A', east: 260, north: 0, score: 500),
          (id: 'Q', east: 140, north: 0, score: 50),
          (id: 'P', east: 240, north: 0, score: 10),
        ]);
        final session = ClusterWorkerSession();
        session.handle(_setPointsFrom(points, 1));
        const radius = 250.0;
        final reply =
            session.handle(
                  _clusterRequest(requestId: 1, generation: 1, radius: radius),
                )
                as ClusterReply;

        final rows = reply.rows;
        final c = rows.leaderRows.indexWhere((row) => points.ids[row] == 'A');
        expect(c, isNot(-1), reason: 'A must lead its own cell');
        expect(
          rows.claimSpreads[c],
          0,
          reason: "A's own claim reached nothing",
        );

        final members = [
          for (
            var j = rows.memberOffsets[c];
            j < rows.memberOffsets[c + 1];
            j++
          )
            rows.memberRows[j],
        ];
        expect(
          members.map((m) => points.ids[m]).toSet(),
          {'A', 'Q', 'P'},
          reason: 'the nearest-centre pass must have pulled Q and P into A',
        );

        // Re-derive the cell's real extent from the reply's own member rows —
        // the fix's own measure, redone independently here — rather than
        // trusting a constant-by-value expectation.
        final index = buildClusterIndex(points, _baseLat, _baseLng);
        var sumX = 0.0, sumY = 0.0;
        for (final m in members) {
          sumX += index.coords[2 * m];
          sumY += index.coords[2 * m + 1];
        }
        final meanX = sumX / members.length;
        final meanY = sumY / members.length;
        var maxSq = 0.0;
        for (final m in members) {
          final dx = index.coords[2 * m] - meanX;
          final dy = index.coords[2 * m + 1] - meanY;
          final dSq = dx * dx + dy * dy;
          if (dSq > maxSq) maxSq = dSq;
        }
        final measuredExtent = sqrt(maxSq);
        final expectedSubRadius = subdivisionRadiusMetres(
          measuredExtent,
          divisor: kSubdivisionDivisor,
          floorMetres: kSubdivisionFloorMetres,
        );
        final claimBasedRadius = subdivisionRadiusMetres(
          rows.claimSpreads[c],
          divisor: kSubdivisionDivisor,
          floorMetres: kSubdivisionFloorMetres,
        );
        // The fixture only proves what it claims to if the two formulas
        // actually disagree.
        expect(expectedSubRadius, greaterThan(claimBasedRadius));

        // Whichever members the measured (not claim) radius reaches from A get
        // absorbed into A's own sub-site; the rest seed their own.
        final aRow = rows.leaderRows[c];
        final reach = <String, bool>{};
        for (final m in members) {
          final id = points.ids[m];
          if (id == 'A') continue;
          final dx = index.coords[2 * m] - index.coords[2 * aRow];
          final dy = index.coords[2 * m + 1] - index.coords[2 * aRow + 1];
          reach[id] = sqrt(dx * dx + dy * dy) <= expectedSubRadius;
        }
        expect(reach['P'], isTrue, reason: 'P sits inside the measured radius');
        expect(
          reach['Q'],
          isFalse,
          reason: 'Q sits outside the measured radius',
        );

        final subCellCount = rows.subOffsets[c + 1] - rows.subOffsets[c];
        expect(
          subCellCount,
          2,
          reason: 'A merges with P under the measured radius; Q stays apart',
        );
      },
    );
  });

  group('ClusterWorkerSession — sub-cluster floor', () {
    test('a single-member cell (extent 0) gets no sub-cells', () {
      final points = _placedColumns([
        (id: 'solo', east: 0, north: 0, score: 100),
        (id: 'far', east: 100000, north: 0, score: 90),
      ]);
      final session = ClusterWorkerSession();
      session.handle(_setPointsFrom(points, 1));
      final reply =
          session.handle(
                _clusterRequest(requestId: 1, generation: 1, radius: 50),
              )
              as ClusterReply;

      final rows = reply.rows;
      final c = rows.leaderRows.indexWhere((row) => points.ids[row] == 'solo');
      expect(c, isNot(-1));
      expect(rows.memberOffsets[c + 1] - rows.memberOffsets[c], 1);
      expect(rows.subOffsets[c + 1] - rows.subOffsets[c], 0);
    });

    test('a cell whose measured radius clears the floor by a safe margin '
        'gets at least one sub-cell; one that clearly does not gets none — '
        'both thresholds derived from the live constants', () {
      // Symmetric two-point cells: mean is the midpoint, so the measured
      // extent is half the pair's own separation. Picking that separation
      // as a multiple of floorMetres * divisor keeps each case clear of the
      // boundary in either direction, whatever the constants are tuned to.
      final divisor = kSubdivisionDivisor;
      final floor = kSubdivisionFloorMetres;
      final belowSeparation = divisor * floor; // extent/divisor = floor/2
      final aboveSeparation = 4 * divisor * floor; // extent/divisor = 2*floor

      final points = _placedColumns([
        (id: 'below-a', east: 0, north: 0, score: 100),
        (id: 'below-b', east: belowSeparation, north: 0, score: 10),
        (id: 'above-a', east: 0, north: 10000, score: 100),
        (id: 'above-b', east: aboveSeparation, north: 10000, score: 10),
      ]);
      final session = ClusterWorkerSession();
      session.handle(_setPointsFrom(points, 1));
      // Wide enough to keep each pair in one cell without merging the two
      // pairs together (they sit 10 km apart in north).
      final radius = aboveSeparation * 3;
      final reply =
          session.handle(
                _clusterRequest(requestId: 1, generation: 1, radius: radius),
              )
              as ClusterReply;

      final rows = reply.rows;
      final below = rows.leaderRows.indexWhere(
        (row) => points.ids[row] == 'below-a',
      );
      final above = rows.leaderRows.indexWhere(
        (row) => points.ids[row] == 'above-a',
      );
      expect(below, isNot(-1));
      expect(above, isNot(-1));
      expect(rows.memberOffsets[below + 1] - rows.memberOffsets[below], 2);
      expect(rows.memberOffsets[above + 1] - rows.memberOffsets[above], 2);

      expect(
        rows.subOffsets[below + 1] - rows.subOffsets[below],
        0,
        reason: 'below the floor: no sub-cells',
      );
      expect(
        rows.subOffsets[above + 1] - rows.subOffsets[above],
        greaterThanOrEqualTo(1),
        reason: 'above the floor: at least one sub-cell',
      );
    });
  });
}
