import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:geo_social/core/engines/clustering/cluster_rows.dart';
import 'package:geo_social/core/engines/clustering/greedy_clusterer.dart';
import 'package:geo_social/core/engines/clustering/marker_cluster.dart';
import 'package:geo_social/core/models/near_point_columns.dart';
import 'package:geo_social/features/map/cluster_worker_session.dart';

import '../../support/synthetic_near_points.dart';

// generateSyntheticNearPoints defaults to this centre; every request below
// uses it too, so origin-cache assertions mean what they say.
const _baseLat = 51.5;
const _baseLng = -0.12;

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
    expect(actual[i].seed.id, expected[i].seed.id, reason: 'cluster $i seed');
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
    test('assignMs measures a real sub-part of the total greedyMs sweep', () {
      final points = generateSyntheticNearPoints(n: 3000, seed: 17);
      final session = ClusterWorkerSession();
      session.handle(_setPointsFrom(points, 1));

      final reply =
          session.handle(
                _clusterRequest(requestId: 1, generation: 1, radius: 40),
              )
              as ClusterReply;

      // greedyMs is the whole two-sweep total (site selection + nearest-site
      // assignment); assignMs isolates just the second sweep, so it can
      // never exceed the total it's part of.
      expect(reply.timings.assignMs, greaterThanOrEqualTo(0));
      expect(
        reply.timings.greedyMs,
        greaterThanOrEqualTo(reply.timings.assignMs),
      );
    });

    test('siteSelectMs is recorded explicitly, so it plus assignMs equals '
        'greedyMs exactly — not a value derived by subtracting one from '
        'the other', () {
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
      expect(t.siteSelectMs + t.assignMs, closeTo(t.greedyMs, 1e-9));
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
      expect(t.sitesOut, reply.rows.seedRows.length);
      expect(t.radiusMetres, radius);
      expect(t.siteTreeBuildMs, greaterThanOrEqualTo(0));
      expect(t.nearestQueriesMs, greaterThanOrEqualTo(0));
      expect(t.bucketRankSortMs, greaterThanOrEqualTo(0));
      expect(t.spreadCentroidMs, greaterThanOrEqualTo(0));
      expect(t.hullBuildMs, greaterThanOrEqualTo(0));
      expect(t.outputPackMs, greaterThanOrEqualTo(0));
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
                  scopeRows: scope,
                ),
              )
              as ClusterReply;

      expect(reply.timings.pointsInScope, scope.length);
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
      'matches greedyClusterRows(scope:) run directly on the same index/rankOrder',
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
        final expectedRows = greedyClusterRows(
          index: index,
          rankOrder: order,
          radiusMetres: 60,
          scope: scope,
        );

        expect(reply.rows.seedRows, expectedRows.seedRows);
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
      expect(reply.rows.seedRows, isEmpty);
      expect(
        materializeClusters(NearPointColumns.empty, reply.rows, 40),
        isEmpty,
      );
    });
  });
}
