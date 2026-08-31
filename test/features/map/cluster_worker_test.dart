import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:geo_social/core/engines/clustering/cluster_rows.dart';
import 'package:geo_social/core/engines/clustering/near_point_clusterer.dart';
import 'package:geo_social/core/engines/clustering/zoom_radius.dart';
import 'package:geo_social/core/engines/clustering/marker_cluster.dart';
import 'package:geo_social/core/models/near_point_columns.dart';
import 'package:geo_social/features/map/cluster_worker.dart';
import 'package:geo_social/features/map/cluster_worker_session.dart';

import '../../support/synthetic_near_points.dart';

// generateSyntheticNearPoints defaults to this centre; every request below
// uses it too, so cache-hit assertions mean what they say.
const _baseLat = 51.5;
const _baseLng = -0.12;

// Real isolate round trips are slower than in-process session calls, but a
// wiring bug (e.g. a message the client never replies to) must fail the
// test rather than hang the suite.
const _timeout = Duration(seconds: 10);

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
  List<MarkerCluster> actual,
  List<MarkerCluster> expected,
) {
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

/// Rows [ClusterRows] a direct, isolate-free [ClusterWorkerSession] produces
/// for the same requests — the reference the isolate-backed worker's replies
/// are checked against.
ClusterRows _directRows(
  NearPointColumns points,
  SetPointsRequest setReq,
  ClusterRequest clusterReq,
) {
  final session = ClusterWorkerSession();
  session.handle(setReq);
  return (session.handle(clusterReq) as ClusterReply).rows;
}

void main() {
  group('IsolateClusterWorker — round trip', () {
    test(
      'reply rows materialize the same clusters as a direct session run',
      () async {
        final points = generateSyntheticNearPoints(n: 2000, seed: 201);
        final worker = IsolateClusterWorker();
        addTearDown(worker.dispose);

        final setReq = _setPointsFrom(points, 1);
        final clusterReq = _clusterRequest(
          requestId: 1,
          generation: 1,
          radius: 40,
        );

        final reply = await worker
            .cluster(setReq, clusterReq)
            .timeout(_timeout);
        final expectedRows = _directRows(points, setReq, clusterReq);

        _expectSameClusters(
          materializeClusters(points, reply.rows, 40),
          materializeClusters(points, expectedRows, 40),
        );
      },
    );
  });

  group('IsolateClusterWorker — resident reuse', () {
    test(
      'second request, same generation → index/rank cache hits, no second SetPointsAck',
      () async {
        final points = generateSyntheticNearPoints(n: 2000, seed: 202);
        final worker = IsolateClusterWorker();
        addTearDown(worker.dispose);

        final setReq = _setPointsFrom(points, 1);

        final first = await worker
            .cluster(
              setReq,
              _clusterRequest(requestId: 1, generation: 1, radius: 40),
            )
            .timeout(_timeout);
        expect(first.timings.indexCacheHit, isFalse);
        expect(worker.setPointsAckCount, 1);

        final second = await worker
            .cluster(
              setReq,
              _clusterRequest(requestId: 2, generation: 1, radius: 40),
            )
            .timeout(_timeout);
        expect(second.timings.indexCacheHit, isTrue);
        expect(second.timings.rankCacheHit, isTrue);
        // The one wire-observable proof that the points send was actually
        // skipped, not just that resend-with-same-content happened to hit the
        // session's own content-equality cache too.
        expect(
          worker.setPointsAckCount,
          1,
          reason: 'unchanged generation must not resend points',
        );
      },
    );
  });

  group('IsolateClusterWorker — generation bump', () {
    test(
      'new points object under a new generation → resent, next reply consistent',
      () async {
        final pointsA = generateSyntheticNearPoints(n: 2000, seed: 203);
        final pointsB = generateSyntheticNearPoints(n: 2000, seed: 204);
        final worker = IsolateClusterWorker();
        addTearDown(worker.dispose);

        await worker
            .cluster(
              _setPointsFrom(pointsA, 1),
              _clusterRequest(requestId: 1, generation: 1, radius: 40),
            )
            .timeout(_timeout);
        expect(worker.setPointsAckCount, 1);

        final setReqB = _setPointsFrom(pointsB, 2);
        final clusterReqB = _clusterRequest(
          requestId: 2,
          generation: 2,
          radius: 40,
        );
        final reply = await worker
            .cluster(setReqB, clusterReqB)
            .timeout(_timeout);
        expect(
          worker.setPointsAckCount,
          2,
          reason: 'a new generation must resend points',
        );

        final expectedRows = _directRows(pointsB, setReqB, clusterReqB);
        _expectSameClusters(
          materializeClusters(pointsB, reply.rows, 40),
          materializeClusters(pointsB, expectedRows, 40),
        );
      },
    );
  });

  group('IsolateClusterWorker — rejection path', () {
    test(
      'mismatched generation between points and request → ClusterWorkerException',
      () async {
        // cluster() never asserts request.generation == points.generation —
        // those are two independent arguments the caller controls, so the
        // mismatch the session rejects is directly reachable through the
        // public API: send points under generation 1, then ask for a cluster
        // pass claiming generation 2. No bypass of the client's own tracking
        // is needed to reach ClusterWorkerSession's rejection branch.
        final points = generateSyntheticNearPoints(n: 500, seed: 205);
        final worker = IsolateClusterWorker();
        addTearDown(worker.dispose);

        final future = worker.cluster(
          _setPointsFrom(points, 1),
          _clusterRequest(requestId: 1, generation: 2, radius: 40),
        );

        await expectLater(
          future,
          throwsA(isA<ClusterWorkerException>()),
        ).timeout(_timeout);
      },
    );
  });

  group('IsolateClusterWorker — crash and recover', () {
    test(
      'an out-of-range scopeRows crashes the worker; the next call respawns and resends',
      () async {
        final points = generateSyntheticNearPoints(n: 2000, seed: 206);
        final worker = IsolateClusterWorker();
        addTearDown(worker.dispose);

        final setReq = _setPointsFrom(points, 1);
        await worker
            .cluster(
              setReq,
              _clusterRequest(requestId: 1, generation: 1, radius: 40),
            )
            .timeout(_timeout);
        expect(worker.setPointsAckCount, 1);

        // An out-of-range row index makes nearPointClusterRows's `claimed[i] =
        // false` throw inside the worker — uncaught, by sacred design, so it
        // escapes as an isolate crash rather than an error reply.
        final badRequest = _clusterRequest(
          requestId: 2,
          generation: 1,
          radius: 40,
          scope: Int32List.fromList([points.length + 1000]),
        );
        await expectLater(
          worker.cluster(setReq, badRequest),
          throwsA(isA<ClusterWorkerException>()),
        ).timeout(_timeout);

        // The crash forgot the resident generation, so even though this
        // call's generation number (1) is unchanged from before the crash,
        // the respawned worker has an empty heap and points must be re-sent.
        final recovered = await worker
            .cluster(
              setReq,
              _clusterRequest(requestId: 3, generation: 1, radius: 40),
            )
            .timeout(_timeout);
        expect(worker.setPointsAckCount, 2);

        final expectedRows = _directRows(
          points,
          setReq,
          _clusterRequest(requestId: 3, generation: 1, radius: 40),
        );
        _expectSameClusters(
          materializeClusters(points, recovered.rows, 40),
          materializeClusters(points, expectedRows, 40),
        );
      },
    );
  });

  group('IsolateClusterWorker — dispose', () {
    test(
      'dispose while idle: later calls throw without ever spawning',
      () async {
        final worker = IsolateClusterWorker();
        worker.dispose();

        final points = generateSyntheticNearPoints(n: 500, seed: 207);
        await expectLater(
          worker.cluster(
            _setPointsFrom(points, 1),
            _clusterRequest(requestId: 1, generation: 1, radius: 40),
          ),
          throwsA(isA<ClusterWorkerException>()),
        ).timeout(_timeout);
      },
    );

    test(
      'dispose mid-flight fails the in-flight call, and later calls throw',
      () async {
        final worker = IsolateClusterWorker();
        final points = generateSyntheticNearPoints(n: 2000, seed: 208);
        final setReq = _setPointsFrom(points, 1);
        final req = _clusterRequest(requestId: 1, generation: 1, radius: 40);

        final inFlight = worker.cluster(setReq, req);
        worker.dispose();

        await expectLater(
          inFlight,
          throwsA(isA<ClusterWorkerException>()),
        ).timeout(_timeout);
        await expectLater(
          worker.cluster(setReq, req),
          throwsA(isA<ClusterWorkerException>()),
        ).timeout(_timeout);
      },
    );
  });
}
