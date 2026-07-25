import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:geo_social/core/observability/settle_profile.dart';

void main() {
  group('enabled gate', () {
    test('every record call is a no-op when disabled', () {
      final profiler = SettleProfiler(enabled: false);

      profiler.beginSettle();
      profiler.recordMaterialize(
        pointsIn: 100,
        clustersOut: 5,
        durationMs: 1.0,
        memoHit: false,
      );
      profiler.recordSceneRebuild(
        sortCullMs: 1.0,
        clustersBeforeCull: 5,
        clustersAfterCull: 3,
      );
      profiler.recordFeatureBuild(sourceId: 'clusters', durationMs: 1.0);
      profiler.recordSourcePublish(
        sourceId: 'clusters',
        encodeMs: 1.0,
        channelAwaitMs: 1.0,
        bytes: 10,
        featureCount: 5,
      );
      profiler.recordCompositionStarted();
      profiler.recordComposition(1.0);
      profiler.recordPngEncode(1.0);
      profiler.recordThumbnailFetch();
      profiler.recordFrame(buildMs: 1.0, rasterMs: 1.0);

      expect(profiler.records, isEmpty);
    });
  });

  group('beginSettle', () {
    test('finalizes the previous settle into records', () {
      final profiler = SettleProfiler(enabled: true);

      profiler.beginSettle();
      profiler.recordCompositionStarted();
      profiler.beginSettle();
      profiler.recordCompositionStarted();
      profiler.recordCompositionStarted();

      expect(profiler.records, hasLength(2));
      expect(profiler.records[0].compositionsStarted, 1);
      expect(profiler.records[1].compositionsStarted, 2);
    });

    test('assigns settles increasing indices in call order', () {
      final profiler = SettleProfiler(enabled: true);

      profiler.beginSettle();
      profiler.beginSettle();
      profiler.beginSettle();

      // The first two are finalized history; the third is still open — see
      // the "records" group for that inclusion.
      expect(profiler.records.map((r) => r.index), [0, 1, 2]);
    });

    test('a record call before any beginSettle lands in an implicit first '
        'settle rather than throwing', () {
      final profiler = SettleProfiler(enabled: true);

      profiler.recordThumbnailFetch();

      expect(profiler.records.single.thumbnailFetches, 1);
      expect(profiler.records.single.index, 0);
    });
  });

  group('recordMaterialize', () {
    test('accumulates samples in call order, distinguishing memo hits', () {
      final profiler = SettleProfiler(enabled: true)..beginSettle();

      profiler.recordMaterialize(
        pointsIn: 250000,
        clustersOut: 40,
        durationMs: 12.5,
        memoHit: false,
      );
      profiler.recordMaterialize(
        pointsIn: 250000,
        clustersOut: 40,
        durationMs: 11.9,
        memoHit: true,
      );

      final samples = profiler.records.single.materializeSamples;
      expect(samples, hasLength(2));
      expect(samples[0].pointsIn, 250000);
      expect(samples[0].clustersOut, 40);
      expect(samples[0].durationMs, 12.5);
      expect(samples[0].memoHit, isFalse);
      expect(samples[1].memoHit, isTrue);
    });

    test('materializeInvocations counts every sample', () {
      final profiler = SettleProfiler(enabled: true)..beginSettle();

      profiler.recordMaterialize(
        pointsIn: 1,
        clustersOut: 1,
        durationMs: 1,
        memoHit: false,
      );
      profiler.recordMaterialize(
        pointsIn: 1,
        clustersOut: 1,
        durationMs: 1,
        memoHit: true,
      );
      profiler.recordMaterialize(
        pointsIn: 1,
        clustersOut: 1,
        durationMs: 1,
        memoHit: true,
      );

      expect(profiler.records.single.materializeInvocations, 3);
    });
  });

  group('recordSceneRebuild', () {
    test('accumulates samples and sceneRebuilds counts them', () {
      final profiler = SettleProfiler(enabled: true)..beginSettle();

      profiler.recordSceneRebuild(
        sortCullMs: 3.0,
        clustersBeforeCull: 900,
        clustersAfterCull: 60,
      );
      profiler.recordSceneRebuild(
        sortCullMs: 2.5,
        clustersBeforeCull: 900,
        clustersAfterCull: 58,
      );

      final record = profiler.records.single;
      expect(record.sceneRebuilds, 2);
      expect(record.sceneRebuildSamples[1].clustersAfterCull, 58);
    });
  });

  group('recordFeatureBuild and recordSourcePublish', () {
    test('are kept as separate lists, each keyed by sourceId', () {
      final profiler = SettleProfiler(enabled: true)..beginSettle();

      profiler.recordFeatureBuild(sourceId: 'clusters', durationMs: 4.0);
      profiler.recordFeatureBuild(sourceId: 'clusterHulls', durationMs: 1.0);
      profiler.recordSourcePublish(
        sourceId: 'clusters',
        encodeMs: 2.0,
        channelAwaitMs: 30.0,
        bytes: 40000,
        featureCount: 60,
      );

      final record = profiler.records.single;
      expect(record.featureBuildSamples.map((s) => s.sourceId), [
        'clusters',
        'clusterHulls',
      ]);
      final publish = record.sourcePublishSamples.single;
      expect(publish.sourceId, 'clusters');
      expect(publish.encodeMs, 2.0);
      expect(publish.channelAwaitMs, 30.0);
      expect(publish.bytes, 40000);
      expect(publish.featureCount, 60);
    });
  });

  group('preview compositions', () {
    test(
      'recordCompositionStarted counts attempts independent of completion',
      () {
        final profiler = SettleProfiler(enabled: true)..beginSettle();

        profiler.recordCompositionStarted();
        profiler.recordCompositionStarted();
        profiler.recordComposition(5.0);

        final record = profiler.records.single;
        expect(record.compositionsStarted, 2);
        expect(record.compositionMs, [5.0]);
      },
    );

    test('pngEncodes counts recorded encodes', () {
      final profiler = SettleProfiler(enabled: true)..beginSettle();

      profiler.recordPngEncode(2.0);
      profiler.recordPngEncode(3.0);

      final record = profiler.records.single;
      expect(record.pngEncodes, 2);
      expect(record.pngEncodeMs, [2.0, 3.0]);
    });
  });

  group('recordThumbnailFetch', () {
    test('counts fetch attempts', () {
      final profiler = SettleProfiler(enabled: true)..beginSettle();

      profiler.recordThumbnailFetch();
      profiler.recordThumbnailFetch();
      profiler.recordThumbnailFetch();

      expect(profiler.records.single.thumbnailFetches, 3);
    });
  });

  group('recordFrame', () {
    test('keeps build and raster duration separate per frame', () {
      final profiler = SettleProfiler(enabled: true)..beginSettle();

      profiler.recordFrame(buildMs: 4.2, rasterMs: 9.8);

      final frame = profiler.records.single.frames.single;
      expect(frame.buildMs, 4.2);
      expect(frame.rasterMs, 9.8);
    });
  });

  group('records', () {
    test(
      'includes the still-open settle without needing another beginSettle',
      () {
        final profiler = SettleProfiler(enabled: true)..beginSettle();

        profiler.recordThumbnailFetch();

        expect(profiler.records, hasLength(1));
        expect(profiler.records.single.thumbnailFetches, 1);
      },
    );
  });

  group('bounding', () {
    test('maxHistory drops the oldest finalized settles', () {
      final profiler = SettleProfiler(enabled: true, maxHistory: 2);

      profiler.beginSettle();
      profiler.beginSettle();
      profiler.beginSettle();
      profiler.beginSettle(); // finalizes 3 settles, keeps only the last 2

      // Settle 0 is dropped from history; 1 and 2 are the retained history,
      // 3 is the still-open current settle.
      expect(profiler.records.map((r) => r.index), [1, 2, 3]);
    });

    test('maxSamplesPerSettle drops the oldest samples within a settle', () {
      final profiler = SettleProfiler(enabled: true, maxSamplesPerSettle: 2)
        ..beginSettle();

      for (var i = 0; i < 5; i++) {
        profiler.recordPngEncode(i.toDouble());
      }

      expect(profiler.records.single.pngEncodeMs, [3.0, 4.0]);
    });
  });

  group('reset', () {
    test('clears history and the open settle', () {
      final profiler = SettleProfiler(enabled: true)..beginSettle();
      profiler.recordThumbnailFetch();

      profiler.reset();

      expect(profiler.records, isEmpty);
    });

    test('restarts settle indices from zero', () {
      final profiler = SettleProfiler(enabled: true);
      profiler.beginSettle();
      profiler.beginSettle();

      profiler.reset();
      profiler.beginSettle();
      profiler.recordThumbnailFetch();

      expect(profiler.records.single.index, 0);
    });
  });

  group('SettleRecord.toJson', () {
    test('serializes every field, including derived counts', () {
      final profiler = SettleProfiler(enabled: true)..beginSettle();
      profiler.recordMaterialize(
        pointsIn: 10,
        clustersOut: 2,
        durationMs: 1.5,
        memoHit: false,
      );
      profiler.recordSceneRebuild(
        sortCullMs: 0.5,
        clustersBeforeCull: 2,
        clustersAfterCull: 2,
      );
      profiler.recordFeatureBuild(sourceId: 'clusters', durationMs: 0.2);
      profiler.recordSourcePublish(
        sourceId: 'clusters',
        encodeMs: 0.3,
        channelAwaitMs: 5.0,
        bytes: 128,
        featureCount: 2,
      );
      profiler.recordCompositionStarted();
      profiler.recordComposition(2.0);
      profiler.recordPngEncode(1.0);
      profiler.recordThumbnailFetch();
      profiler.recordFrame(buildMs: 3.0, rasterMs: 6.0);

      final json = profiler.records.single.toJson();

      expect(json['index'], 0);
      expect(json['materializeInvocations'], 1);
      expect(json['sceneRebuilds'], 1);
      expect(json['pngEncodes'], 1);
      expect(json['compositionsStarted'], 1);
      expect(json['thumbnailFetches'], 1);
      expect((json['materialize'] as List).single, {
        'pointsIn': 10,
        'clustersOut': 2,
        'durationMs': 1.5,
        'memoHit': false,
      });
      expect((json['frames'] as List).single, {
        'buildMs': 3.0,
        'rasterMs': 6.0,
      });
    });
  });

  group('dump', () {
    test('prints one [SETTLE_PROFILE] line per record, JSON-decodable', () {
      final profiler = SettleProfiler(enabled: true)..beginSettle();
      profiler.recordThumbnailFetch();
      profiler.beginSettle();
      profiler.recordThumbnailFetch();
      profiler.recordThumbnailFetch();

      final lines = <String>[];
      final spec = debugPrint;
      debugPrint = (String? message, {int? wrapWidth}) =>
          lines.add(message ?? '');
      addTearDown(() => debugPrint = spec);

      profiler.dump();

      expect(lines, hasLength(2));
      expect(lines[0], startsWith('${SettleProfiler.logPrefix} '));
      expect(lines[1], startsWith('${SettleProfiler.logPrefix} '));
    });

    test('does nothing when disabled', () {
      final profiler = SettleProfiler(enabled: false);

      final lines = <String>[];
      final spec = debugPrint;
      debugPrint = (String? message, {int? wrapWidth}) =>
          lines.add(message ?? '');
      addTearDown(() => debugPrint = spec);

      profiler.dump();

      expect(lines, isEmpty);
    });
  });

  group('SettleRecord.summary', () {
    test('totals durations and counts across every sample in the settle', () {
      final profiler = SettleProfiler(enabled: true)..beginSettle();
      profiler.recordMaterialize(
        pointsIn: 200000,
        clustersOut: 300,
        durationMs: 40,
        memoHit: false,
      );
      profiler.recordMaterialize(
        pointsIn: 250000,
        clustersOut: 280,
        durationMs: 35,
        memoHit: true,
      );
      profiler.recordSceneRebuild(
        sortCullMs: 4,
        clustersBeforeCull: 300,
        clustersAfterCull: 120,
      );
      profiler.recordSceneRebuild(
        sortCullMs: 6,
        clustersBeforeCull: 280,
        clustersAfterCull: 110,
      );
      profiler.recordFeatureBuild(sourceId: 'a', durationMs: 2);
      profiler.recordFeatureBuild(sourceId: 'b', durationMs: 3);

      final summary = profiler.records.single.summary;

      expect(summary.materializeCount, 2);
      expect(summary.materializeMemoHits, 1);
      expect(summary.materializeMs, 75);
      expect(summary.maxPointsIn, 250000);
      expect(summary.sceneRebuilds, 2);
      expect(summary.sortCullMs, 10);
      expect(summary.featureBuildMs, 5);
    });

    test('carries the latest cull counts, not the first', () {
      final profiler = SettleProfiler(enabled: true)..beginSettle();
      profiler.recordSceneRebuild(
        sortCullMs: 1,
        clustersBeforeCull: 900,
        clustersAfterCull: 400,
      );
      profiler.recordSceneRebuild(
        sortCullMs: 1,
        clustersBeforeCull: 850,
        clustersAfterCull: 380,
      );

      final summary = profiler.records.single.summary;

      expect(summary.clustersBeforeCull, 850);
      expect(summary.clustersAfterCull, 380);
    });

    test('sums publish cost and payload across every source', () {
      final profiler = SettleProfiler(enabled: true)..beginSettle();
      profiler.recordSourcePublish(
        sourceId: 'cluster',
        encodeMs: 8,
        channelAwaitMs: 20,
        bytes: 400000,
        featureCount: 300,
      );
      profiler.recordSourcePublish(
        sourceId: 'hull',
        encodeMs: 12,
        channelAwaitMs: 30,
        bytes: 900000,
        featureCount: 280,
      );

      final summary = profiler.records.single.summary;

      expect(summary.publishes, 2);
      expect(summary.encodeMs, 20);
      expect(summary.channelAwaitMs, 50);
      expect(summary.publishBytes, 1300000);
      expect(summary.publishFeatures, 580);
    });

    test('separates compositions started from those that completed', () {
      final profiler = SettleProfiler(enabled: true)..beginSettle();
      profiler.recordCompositionStarted();
      profiler.recordCompositionStarted();
      profiler.recordCompositionStarted();
      profiler.recordComposition(5);
      profiler.recordPngEncode(3);
      profiler.recordPngEncode(4);
      profiler.recordThumbnailFetch();

      final summary = profiler.records.single.summary;

      expect(summary.compositionsStarted, 3);
      expect(summary.compositionsCompleted, 1);
      expect(summary.compositionMs, 5);
      expect(summary.pngEncodes, 2);
      expect(summary.pngEncodeMs, 7);
      expect(summary.thumbnailFetches, 1);
    });

    test('an empty settle summarises to zeroes rather than throwing', () {
      final profiler = SettleProfiler(enabled: true)..beginSettle();

      final summary = profiler.records.single.summary;

      expect(summary.materializeCount, 0);
      expect(summary.materializeMs, 0);
      expect(summary.maxPointsIn, 0);
      expect(summary.clustersAfterCull, 0);
      expect(summary.publishBytes, 0);
    });
  });

  group('SettleRecord.sourceTotals', () {
    test('folds repeated publishes of one source into a single entry', () {
      final profiler = SettleProfiler(enabled: true)..beginSettle();
      profiler.recordSourcePublish(
        sourceId: 'hull',
        encodeMs: 5,
        channelAwaitMs: 10,
        bytes: 1000,
        featureCount: 40,
      );
      profiler.recordSourcePublish(
        sourceId: 'hull',
        encodeMs: 7,
        channelAwaitMs: 14,
        bytes: 1200,
        featureCount: 44,
      );
      profiler.recordSourcePublish(
        sourceId: 'dot',
        encodeMs: 1,
        channelAwaitMs: 2,
        bytes: 300,
        featureCount: 40,
      );

      final totals = profiler.records.single.sourceTotals;

      expect(totals, hasLength(2));
      final hull = totals.firstWhere((t) => t.sourceId == 'hull');
      expect(hull.publishes, 2);
      expect(hull.encodeMs, 12);
      expect(hull.channelAwaitMs, 24);
      expect(hull.bytes, 2200);
      expect(hull.featureCount, 84);
    });

    test('orders entries by total bytes so the costliest source reads '
        'first', () {
      final profiler = SettleProfiler(enabled: true)..beginSettle();
      profiler.recordSourcePublish(
        sourceId: 'small',
        encodeMs: 1,
        channelAwaitMs: 1,
        bytes: 100,
        featureCount: 1,
      );
      profiler.recordSourcePublish(
        sourceId: 'large',
        encodeMs: 1,
        channelAwaitMs: 1,
        bytes: 9000,
        featureCount: 1,
      );

      final totals = profiler.records.single.sourceTotals;

      expect(totals.map((t) => t.sourceId), ['large', 'small']);
    });
  });
}
