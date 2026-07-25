import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:geo_social/core/observability/memory_probe.dart';

void main() {
  group('delta', () {
    test('records before, after and delta bytes', () async {
      final values = [1000, 1500];
      var i = 0;
      final probe = MemoryProbe(rssBytes: () => values[i++]);

      await probe.delta('shard-publish', () async => null);

      final recorded = probe.deltas.single;
      expect(recorded.name, 'shard-publish');
      expect(recorded.beforeBytes, 1000);
      expect(recorded.afterBytes, 1500);
      expect(recorded.deltaBytes, 500);
    });

    test('deltaBytes is negative when rss shrinks', () async {
      final values = [2000, 1200];
      var i = 0;
      final probe = MemoryProbe(rssBytes: () => values[i++]);

      await probe.delta('eviction-sweep', () async => null);

      expect(probe.deltas.single.deltaBytes, -800);
    });

    test('returns the job\'s result and reads rss immediately before and '
        'after it settles', () async {
      final events = <String>[];
      var rss = 100;
      final probe = MemoryProbe(
        rssBytes: () {
          events.add('rss:$rss');
          return rss;
        },
      );

      final result = await probe.delta('job', () async {
        events.add('job:start');
        rss = 200;
        await Future<void>.delayed(Duration.zero);
        events.add('job:end');
        return 'done';
      });

      expect(result, 'done');
      expect(events, ['rss:100', 'job:start', 'job:end', 'rss:200']);
    });

    test('keeps only the most recent 64 deltas', () async {
      var rss = 0;
      final probe = MemoryProbe(rssBytes: () => rss++);

      for (var i = 0; i < 70; i++) {
        await probe.delta('d$i', () async => null);
      }

      expect(probe.deltas, hasLength(64));
      expect(probe.deltas.first.name, 'd6');
      expect(probe.deltas.last.name, 'd69');
    });
  });

  group('deltaSync', () {
    test('records before, after and delta bytes for a synchronous job', () {
      final values = [1000, 1500];
      var i = 0;
      final probe = MemoryProbe(rssBytes: () => values[i++]);

      probe.deltaSync('materializeClusters', () => null);

      final recorded = probe.deltas.single;
      expect(recorded.name, 'materializeClusters');
      expect(recorded.beforeBytes, 1000);
      expect(recorded.afterBytes, 1500);
      expect(recorded.deltaBytes, 500);
    });

    test('returns the job\'s result', () {
      final probe = MemoryProbe(rssBytes: () => 0);

      final result = probe.deltaSync('job', () => 'done');

      expect(result, 'done');
    });

    test('shares the same bounded history as delta', () async {
      var rss = 0;
      final probe = MemoryProbe(rssBytes: () => rss++);

      await probe.delta('async-job', () async => null);
      probe.deltaSync('sync-job', () => null);

      expect(probe.deltas.map((d) => d.name), ['async-job', 'sync-job']);
    });
  });

  group('gauges', () {
    test('a registered gauge appears in the snapshot', () {
      final probe = MemoryProbe(rssBytes: () => 0);
      probe.registerGauge('cache', () => 4096);

      expect(probe.snapshot().gauges, {'cache': 4096});
    });

    test('an unregistered gauge no longer appears', () {
      final probe = MemoryProbe(rssBytes: () => 0);
      probe.registerGauge('cache', () => 4096);
      probe.unregisterGauge('cache');

      expect(probe.snapshot().gauges, isEmpty);
    });

    test('a gauge is read live at snapshot time, not registration time', () {
      var bytes = 100;
      final probe = MemoryProbe(rssBytes: () => 0);
      probe.registerGauge('cache', () => bytes);

      bytes = 500;

      expect(probe.snapshot().gauges['cache'], 500);
    });

    test('multiple gauges are tracked independently by name', () {
      final probe = MemoryProbe(rssBytes: () => 0);
      probe.registerGauge('cacheA', () => 111);
      probe.registerGauge('cacheB', () => 222);

      expect(probe.snapshot().gauges, {'cacheA': 111, 'cacheB': 222});
    });
  });

  group('snapshot', () {
    test('carries current rss, live gauges and recorded deltas', () async {
      final values = [10, 20, 30];
      var i = 0;
      final probe = MemoryProbe(rssBytes: () => values[i++]);
      probe.registerGauge('cache', () => 999);

      await probe.delta('warmup', () async => null);
      final snap = probe.snapshot();

      expect(snap.rssBytes, 30);
      expect(snap.gauges, {'cache': 999});
      expect(snap.deltas, hasLength(1));
      expect(snap.deltas.single.name, 'warmup');
    });
  });

  group('describe', () {
    test('formats every byte value in KB, one line per entry', () {
      final probe = MemoryProbe(rssBytes: () => 0);
      const snapshot = MemorySnapshot(
        rssBytes: 512000,
        gauges: {'cache': 2048000},
        deltas: [
          MemoryDelta(name: 'shard', beforeBytes: 1024000, afterBytes: 1536000),
        ],
      );

      final text = probe.describe(snapshot);
      final lines = text.split('\n');

      expect(lines, hasLength(3));
      expect(lines, contains('rss=500KB'));
      expect(lines, contains('gauge:cache=2000KB'));
      expect(
        lines,
        contains('delta:shard before=1000KB after=1500KB delta=500KB'),
      );
    });

    test('never prints on its own', () {
      final probe = MemoryProbe(rssBytes: () => 0);
      const snapshot = MemorySnapshot(rssBytes: 0, gauges: {}, deltas: []);

      final log = <String>[];
      final spec = debugPrint;
      debugPrint = (String? message, {int? wrapWidth}) =>
          log.add(message ?? '');
      addTearDown(() => debugPrint = spec);

      probe.describe(snapshot);

      expect(log, isEmpty);
    });
  });
}
