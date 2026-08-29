import 'package:flutter_test/flutter_test.dart';
import 'package:geo_social/core/observability/drill_profile.dart';

void main() {
  group('enabled gate', () {
    test('every record call is a no-op when disabled', () {
      final profiler = DrillProfiler(enabled: false);

      profiler.beginTrip(memberCount: 12);
      profiler.beginDispatch();
      profiler.recordIdMapBuild(durationMs: 5.0, entries: 100);
      profiler.recordRowsResolved();
      profiler.recordRowsResolveLoop(durationMs: 1.2);
      profiler.recordRadiusWalk(durationMs: 0.4);
      profiler.recordDispatch(scopeRows: 12);
      profiler.recordReply(projectTreeMs: 1.0, sortMs: 1.0, greedyMs: 1.0);
      profiler.completeTrip(clustersOut: 4, memoHit: false);

      expect(profiler.records, isEmpty);
    });
  });

  group('trip lifecycle', () {
    test('a completed worker trip records every phase', () {
      final profiler = DrillProfiler(enabled: true);

      profiler.beginTrip(memberCount: 12);
      profiler.beginDispatch();
      profiler.recordIdMapBuild(durationMs: 5.0, entries: 100);
      profiler.recordRowsResolved();
      profiler.recordRowsResolveLoop(durationMs: 1.2);
      profiler.recordRadiusWalk(durationMs: 0.4);
      profiler.recordDispatch(scopeRows: 9);
      profiler.recordReply(projectTreeMs: 1.0, sortMs: 0.5, greedyMs: 2.0);
      profiler.completeTrip(clustersOut: 4, memoHit: false);

      expect(profiler.records, hasLength(1));
      final sample = profiler.records.single;
      expect(sample.index, 0);
      expect(sample.memberCount, 12);
      expect(sample.scopeRows, 9);
      expect(sample.idMapMs, 5.0);
      expect(sample.idMapEntries, 100);
      expect(sample.workerComputeMs, 3.5);
      expect(sample.clustersOut, 4);
      expect(sample.memoHit, isFalse);
      expect(sample.queueWaitMs, isNotNull);
      expect(sample.resolveRowsMs, isNotNull);
      expect(sample.resolveLoopMs, 1.2);
      expect(sample.radiusMs, isNotNull);
      expect(sample.radiusWalkMs, 0.4);
      expect(sample.dispatchMs, isNotNull);
      expect(sample.workerMs, isNotNull);
    });

    test('resolveLoopMs/radiusWalkMs stay null on a memo hit — the trip '
        'never reaches either call site', () {
      final profiler = DrillProfiler(enabled: true);

      profiler.beginTrip(memberCount: 12);
      profiler.completeTrip(clustersOut: 4, memoHit: true);

      final sample = profiler.records.single;
      expect(sample.resolveLoopMs, isNull);
      expect(sample.radiusWalkMs, isNull);
    });

    test('the dispatch phases sum to dispatchMs', () {
      final profiler = DrillProfiler(enabled: true);

      profiler.beginTrip(memberCount: 3);
      profiler.beginDispatch();
      profiler.recordIdMapBuild(durationMs: 5.0, entries: 100);
      profiler.recordRowsResolved();
      profiler.recordDispatch(scopeRows: 3);
      profiler.completeTrip(clustersOut: 1, memoHit: false);

      final sample = profiler.records.single;
      final summed =
          sample.queueWaitMs! +
          sample.idMapMs! +
          sample.resolveRowsMs! +
          sample.radiusMs!;
      expect(summed, closeTo(sample.dispatchMs!, 1e-9));
    });

    test('idMapMs is zero when no index build happened', () {
      final profiler = DrillProfiler(enabled: true);

      profiler.beginTrip(memberCount: 3);
      profiler.beginDispatch();
      profiler.recordRowsResolved();
      profiler.recordDispatch(scopeRows: 3);
      profiler.completeTrip(clustersOut: 1, memoHit: false);

      final sample = profiler.records.single;
      expect(sample.idMapMs, 0.0);
      expect(sample.idMapEntries, isNull);
    });

    test('readyMs covers the whole trip, dispatch and worker included', () {
      final profiler = DrillProfiler(enabled: true);

      profiler.beginTrip(memberCount: 3);
      profiler.beginDispatch();
      profiler.recordRowsResolved();
      profiler.recordDispatch(scopeRows: 3);
      profiler.recordReply(projectTreeMs: 0.5, sortMs: 0.25, greedyMs: 0.25);
      profiler.completeTrip(clustersOut: 1, memoHit: false);

      final sample = profiler.records.single;
      expect(sample.readyMs, greaterThanOrEqualTo(sample.dispatchMs!));
      expect(
        sample.readyMs,
        greaterThanOrEqualTo(sample.dispatchMs! + sample.workerMs!),
      );
    });

    test('a memo hit completes with no dispatch or worker phase', () {
      final profiler = DrillProfiler(enabled: true);

      profiler.beginTrip(memberCount: 12);
      profiler.completeTrip(clustersOut: 4, memoHit: true);

      final sample = profiler.records.single;
      expect(sample.memoHit, isTrue);
      expect(sample.scopeRows, isNull);
      expect(sample.queueWaitMs, isNull);
      expect(sample.idMapMs, isNull);
      expect(sample.resolveRowsMs, isNull);
      expect(sample.radiusMs, isNull);
      expect(sample.dispatchMs, isNull);
      expect(sample.workerMs, isNull);
      expect(sample.workerComputeMs, isNull);
    });

    test('trip indices increment across trips', () {
      final profiler = DrillProfiler(enabled: true);

      profiler.beginTrip(memberCount: 1);
      profiler.completeTrip(clustersOut: 1, memoHit: true);
      profiler.beginTrip(memberCount: 2);
      profiler.completeTrip(clustersOut: 2, memoHit: true);

      expect([for (final s in profiler.records) s.index], [0, 1]);
    });
  });

  group('trips that never land', () {
    test('a superseded trip is dropped, not recorded', () {
      final profiler = DrillProfiler(enabled: true);

      profiler.beginTrip(memberCount: 12);
      profiler.beginDispatch();
      profiler.recordDispatch(scopeRows: 12);
      profiler.beginTrip(memberCount: 5);
      profiler.completeTrip(clustersOut: 2, memoHit: false);

      expect(profiler.records, hasLength(1));
      expect(profiler.records.single.memberCount, 5);
    });

    test('abandonTrip records nothing', () {
      final profiler = DrillProfiler(enabled: true);

      profiler.beginTrip(memberCount: 12);
      profiler.beginDispatch();
      profiler.recordDispatch(scopeRows: 12);
      profiler.abandonTrip();
      profiler.completeTrip(clustersOut: 4, memoHit: false);

      expect(profiler.records, isEmpty);
    });

    test('a reply with no dispatch behind it is ignored', () {
      final profiler = DrillProfiler(enabled: true);

      profiler.beginTrip(memberCount: 12);
      profiler.recordReply(projectTreeMs: 1.0, sortMs: 1.0, greedyMs: 1.0);
      profiler.completeTrip(clustersOut: 4, memoHit: true);

      final sample = profiler.records.single;
      expect(sample.workerMs, isNull);
      expect(sample.workerComputeMs, isNull);
    });

    test('a record call with no trip open is ignored', () {
      final profiler = DrillProfiler(enabled: true);

      profiler.beginDispatch();
      profiler.recordDispatch(scopeRows: 12);
      profiler.recordReply(projectTreeMs: 1.0, sortMs: 1.0, greedyMs: 1.0);
      profiler.completeTrip(clustersOut: 4, memoHit: false);

      expect(profiler.records, isEmpty);
    });
  });

  group('re-sent requests', () {
    test('a second dispatch never restamps the first', () {
      final profiler = DrillProfiler(enabled: true);

      profiler.beginTrip(memberCount: 12);
      profiler.beginDispatch();
      profiler.recordIdMapBuild(durationMs: 5.0, entries: 100);
      profiler.recordRowsResolved();
      profiler.recordDispatch(scopeRows: 9);

      // The coalescing drain re-sends the same drill key.
      profiler.beginDispatch();
      profiler.recordIdMapBuild(durationMs: 99.0, entries: 999);
      profiler.recordRowsResolved();
      profiler.recordDispatch(scopeRows: 999);
      profiler.recordReply(projectTreeMs: 1.0, sortMs: 0.5, greedyMs: 2.0);
      profiler.completeTrip(clustersOut: 4, memoHit: false);

      final sample = profiler.records.single;
      expect(sample.scopeRows, 9);
      expect(sample.idMapMs, 5.0);
      expect(sample.idMapEntries, 100);
    });

    test('workerMs is never less than the compute the worker reported', () {
      final profiler = DrillProfiler(enabled: true);

      profiler.beginTrip(memberCount: 12);
      profiler.beginDispatch();
      profiler.recordRowsResolved();
      profiler.recordDispatch(scopeRows: 9);
      profiler.beginDispatch();
      profiler.recordDispatch(scopeRows: 9);
      profiler.recordReply(projectTreeMs: 0.0, sortMs: 0.0, greedyMs: 0.0);
      profiler.completeTrip(clustersOut: 4, memoHit: false);

      final sample = profiler.records.single;
      expect(sample.workerMs, greaterThanOrEqualTo(sample.workerComputeMs!));
    });

    test('a second reply never overwrites the first', () {
      final profiler = DrillProfiler(enabled: true);

      profiler.beginTrip(memberCount: 12);
      profiler.beginDispatch();
      profiler.recordRowsResolved();
      profiler.recordDispatch(scopeRows: 9);
      profiler.recordReply(projectTreeMs: 1.0, sortMs: 0.5, greedyMs: 2.0);
      profiler.recordReply(projectTreeMs: 33.0, sortMs: 33.0, greedyMs: 33.0);
      profiler.completeTrip(clustersOut: 4, memoHit: false);

      expect(profiler.records.single.workerComputeMs, 3.5);
    });
  });

  group('history', () {
    test('drops the oldest trip past maxHistory', () {
      const maxHistory = 3;
      final profiler = DrillProfiler(enabled: true, maxHistory: maxHistory);

      for (var i = 0; i < maxHistory + 2; i++) {
        profiler.beginTrip(memberCount: i);
        profiler.completeTrip(clustersOut: i, memoHit: true);
      }

      expect(profiler.records, hasLength(maxHistory));
      expect(profiler.records.first.index, 2);
    });

    test('reset clears history and restarts indexing', () {
      final profiler = DrillProfiler(enabled: true);

      profiler.beginTrip(memberCount: 1);
      profiler.completeTrip(clustersOut: 1, memoHit: true);
      profiler.reset();
      profiler.beginTrip(memberCount: 1);
      profiler.completeTrip(clustersOut: 1, memoHit: true);

      expect(profiler.records.single.index, 0);
    });
  });

  group('file channel', () {
    test('onTripClosed fires once per completed trip', () {
      final profiler = DrillProfiler(enabled: true);
      final received = <DrillTripSample>[];
      profiler.onTripClosed = received.add;

      profiler.beginTrip(memberCount: 1);
      profiler.completeTrip(clustersOut: 1, memoHit: true);
      profiler.beginTrip(memberCount: 2);
      profiler.abandonTrip();

      expect(received, hasLength(1));
      expect(received.single.memberCount, 1);
    });

    test('toJson carries every field the log line needs', () {
      final profiler = DrillProfiler(enabled: true);

      profiler.beginTrip(memberCount: 12);
      profiler.beginDispatch();
      profiler.recordIdMapBuild(durationMs: 5.0, entries: 100);
      profiler.recordRowsResolved();
      profiler.recordDispatch(scopeRows: 9);
      profiler.recordReply(projectTreeMs: 1.0, sortMs: 0.5, greedyMs: 2.0);
      profiler.completeTrip(clustersOut: 4, memoHit: false);

      expect(profiler.records.single.toJson().keys, [
        'index',
        'startedAtEpochMs',
        'memberCount',
        'scopeRows',
        'queueWaitMs',
        'idMapMs',
        'idMapEntries',
        'resolveRowsMs',
        'resolveLoopMs',
        'radiusMs',
        'radiusWalkMs',
        'dispatchMs',
        'workerMs',
        'workerComputeMs',
        'projectTreeMs',
        'sortMs',
        'greedyMs',
        'readyMs',
        'clustersOut',
        'memoHit',
      ]);
    });
  });
}
