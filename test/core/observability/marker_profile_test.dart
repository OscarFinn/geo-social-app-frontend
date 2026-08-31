import 'dart:convert';
import 'dart:ui' show FrameTiming;

import 'package:flutter_test/flutter_test.dart';
import 'package:geo_social/core/observability/marker_profile.dart';
import 'package:geo_social/features/map/cluster_media_cache_provider.dart'
    show kPreviewImageCacheCap;

/// Builds one plausible timing. Only the four phase stamps the profiler
/// reads are meaningful; the rest are filled so the constructor is satisfied.
FrameTiming _timing({
  required int startUs,
  required int buildUs,
  required int rasterUs,
}) => FrameTiming(
  vsyncStart: startUs,
  buildStart: startUs,
  buildFinish: startUs + buildUs,
  rasterStart: startUs + buildUs,
  rasterFinish: startUs + buildUs + rasterUs,
  rasterFinishWallTime: startUs + buildUs + rasterUs,
);

/// What `_started` feeds every profiler's RSS reader by default, so a test
/// that never calls [MarkerProfiler.moveStart] -- and so never samples
/// memory -- also never depends on the real process's actual RSS.
int _fakeRssBytes() => 123456789;

MarkerProfiler _started({
  int frameCapacity = 16,
  int eventCapacity = 16,
  Duration paritySampleInterval = kParitySampleInterval,
  int Function() rssBytes = _fakeRssBytes,
}) {
  final profiler =
      MarkerProfiler(
        enabled: true,
        frameCapacity: frameCapacity,
        eventCapacity: eventCapacity,
        paritySampleInterval: paritySampleInterval,
        rssBytes: rssBytes,
      )..startRun(
        device: 'test device',
        mode: 'debug',
        refreshHz: 60,
        frontendSha: 'abc1234',
        frontendDirty: false,
        mapPatinaSha: 'def5678',
        mapPatinaDirty: true,
        tunables: const {'kDefaultPreviewBudget': 48},
        date: '2026-08-28',
        label: 'unit',
        speed: 2.0,
        moves: const ['rotations'],
      );
  addTearDown(profiler.endRun);
  return profiler;
}

List<Map<String, Object?>> _lines(MarkerProfiler profiler) => [
  for (final line in const LineSplitter().convert(profiler.toJsonl()))
    jsonDecode(line) as Map<String, Object?>,
];

void main() {
  // startRun/endRun subscribe to the scheduler's timings callback, which
  // needs a binding even though these tests feed the timings by hand.
  TestWidgetsFlutterBinding.ensureInitialized();

  group('MarkerProfiler', () {
    test('records nothing at all while disabled', () {
      final profiler = MarkerProfiler(enabled: false)
        ..startRun(
          device: 'd',
          mode: 'debug',
          refreshHz: 60,
          frontendSha: 's',
          frontendDirty: false,
          mapPatinaSha: 's',
          mapPatinaDirty: false,
          tunables: const {},
          date: '2026-08-28',
          label: 'off',
          speed: 1,
          moves: const [],
        );
      profiler.recordPublish(fired: true);

      expect(profiler.running, isFalse);
      expect(profiler.toJsonl().trim(), isEmpty);
    });

    test('the header is the first line and carries the run parameters', () {
      final lines = _lines(_started());

      expect(lines.first['kind'], 'run_header');
      expect(lines.first['t'], 0);
      expect(lines.first['refresh_hz'], 60);
      expect(lines.first['map_patina_dirty'], isTrue);
      expect(lines.first['speed'], 2.0);
      expect(lines.first['moves'], ['rotations']);
      expect((lines.first['tunables'] as Map)['kDefaultPreviewBudget'], 48);
    });

    test('sections and moves nest by id and enclose their frames', () {
      final profiler = _started();
      final section = profiler.sectionStart('rotations');
      final move = profiler.moveStart(
        section: section,
        desc: 'rotate bearing 0→90',
        params: const {'type': 'rotate', 'duration_ms': 1500},
      );
      profiler.debugRecordTimings([
        _timing(startUs: 1000, buildUs: 4000, rasterUs: 5000),
      ]);
      profiler.moveEnd(move);
      profiler.sectionEnd(section);

      final kinds = [for (final line in _lines(profiler)) line['kind']];
      expect(kinds, [
        'run_header',
        'section_start',
        'move_start',
        'frame',
        'move_end',
        'section_end',
      ]);

      final lines = _lines(profiler);
      expect(lines[1]['id'], section);
      expect(lines[2]['section'], section);
      expect(lines[2]['id'], move);
      expect(lines[4]['id'], move);
      expect(lines[5]['id'], section);
      expect(section, isNot(move));
    });

    test('recordClusterPass lands attributed to the frame it precedes, '
        'carrying its params through verbatim', () {
      final profiler = _started();
      profiler.debugRecordTimings([
        _timing(startUs: 0, buildUs: 1000, rasterUs: 1000),
      ]);
      profiler.recordClusterPass(const {
        'bin': 5,
        'drill': false,
        'generation': 3,
        'purpose': 'displayed',
        'site_select_ms': 1.5,
        'round_trip_ms': 4.0,
      });
      profiler.debugRecordTimings([
        _timing(startUs: 20000, buildUs: 1000, rasterUs: 1000),
      ]);

      final kinds = [for (final line in _lines(profiler)) line['kind']];
      // Positioned like a section/move boundary: right before the frame it
      // landed on, not folded into that frame's own event list.
      expect(kinds, ['run_header', 'frame', 'cluster_pass', 'frame']);

      final clusterPass = _lines(
        profiler,
      ).firstWhere((l) => l['kind'] == 'cluster_pass');
      expect(clusterPass['params'], {
        'bin': 5,
        'drill': false,
        'generation': 3,
        'purpose': 'displayed',
        'site_select_ms': 1.5,
        'round_trip_ms': 4.0,
      });
    });

    test('recordClusterPass is a no-op outside a run', () {
      final profiler = MarkerProfiler(enabled: true);
      profiler.recordClusterPass(const {'bin': 1});
      expect(profiler.toJsonl(), isEmpty);
    });

    test('timelineOriginUs is null before a run and set once one starts', () {
      final fresh = MarkerProfiler(enabled: true);
      expect(fresh.timelineOriginUs, isNull);
      expect(_started().timelineOriginUs, isNotNull);
    });

    test('worker_spans records serialise with times converted against the '
        "profiler's own captured origin, plus the purpose", () {
      final profiler = _started();
      final originUs = profiler.timelineOriginUs!;

      profiler.debugRecordTimings([
        _timing(startUs: 0, buildUs: 1000, rasterUs: 1000),
      ]);
      // Raw Timeline.now stamps expressed relative to the profiler's own
      // captured origin -- exactly what a caller computes from a real
      // WorkerSpan before calling recordWorkerSpans.
      final startUs = originUs + 2000;
      final endUs = originUs + 7500;
      profiler.recordWorkerSpans(
        purpose: 'warming',
        spans: [
          {
            'phase': 'assign',
            't0': (startUs - originUs) / 1000,
            't1': (endUs - originUs) / 1000,
          },
        ],
      );
      profiler.debugRecordTimings([
        _timing(startUs: 20000, buildUs: 1000, rasterUs: 1000),
      ]);

      final kinds = [for (final line in _lines(profiler)) line['kind']];
      // Same positional convention as cluster_pass: right before the frame
      // it landed on.
      expect(kinds, ['run_header', 'frame', 'worker_spans', 'frame']);

      final workerSpans = _lines(
        profiler,
      ).firstWhere((l) => l['kind'] == 'worker_spans');
      expect(workerSpans['params'], {
        'purpose': 'warming',
        'spans': [
          {'phase': 'assign', 't0': 2.0, 't1': 7.5},
        ],
      });
    });

    test('recordWorkerSpans is a no-op outside a run', () {
      final profiler = MarkerProfiler(enabled: true);
      profiler.recordWorkerSpans(purpose: 'displayed', spans: const []);
      expect(profiler.toJsonl(), isEmpty);
    });

    test('a frame carries its own phase durations', () {
      final profiler = _started();
      profiler.debugRecordTimings([
        _timing(startUs: 0, buildUs: 4500, rasterUs: 5500),
      ]);

      final frame = _lines(profiler).last;
      expect(frame['n'], 0);
      expect(frame['build_ms'], 4.5);
      expect(frame['raster_ms'], 5.5);
      expect(frame['total_ms'], 10.0);
      expect(frame['events'], isEmpty);
    });

    test('events land on the frame that closes after them', () {
      final profiler = _started();
      profiler.recordPublish(fired: false);
      profiler.debugRecordTimings([
        _timing(startUs: 0, buildUs: 1000, rasterUs: 1000),
      ]);
      profiler.recordGate(0.42);
      profiler.debugRecordTimings([
        _timing(startUs: 20000, buildUs: 1000, rasterUs: 1000),
      ]);

      final frames = [
        for (final line in _lines(profiler))
          if (line['kind'] == 'frame') line,
      ];
      expect(frames, hasLength(2));
      expect(frames.first['events'], [
        {'type': 'publish', 'status': 'suppressed'},
      ]);
      expect(frames.last['events'], [
        {'type': 'gate', 'escape': 0.42},
      ]);
    });

    test('every event type serialises to its documented fields', () {
      final profiler = _started(eventCapacity: ProfileEvent.values.length);
      profiler
        ..recordReselect(solveMs: 0.08, added: 3, removed: 1)
        ..recordPublish(fired: true)
        ..recordEngineList(added: 2, removed: 5)
        ..recordPairing(tracked: false, dropped: true)
        ..recordMediaRequest(MediaPhase.done, bytes: 4096)
        ..recordDecode(1.25)
        ..recordLeavers(7)
        ..recordNullGroundLeaver('seed-1')
        ..recordGate(0.15)
        ..recordOccupancy(used: 41, cap: 48)
        ..recordLeases(0)
        ..recordParity(0.37)
        ..recordMediaCache(hit: true)
        ..recordBinCache(warm: false, bin: 4, drill: false, generation: 2)
        ..recordSpan(SpanName.clusterApply, 12.5)
        ..recordMediaCacheSize(
          entries: kPreviewImageCacheCap,
          bytes: 4096,
          cause: MediaCacheSizeCause.insert,
        )
        ..recordMemory(204800000);
      profiler.debugRecordTimings([
        _timing(startUs: 0, buildUs: 1000, rasterUs: 1000),
      ]);

      final events = _lines(profiler).last['events']! as List;
      expect(events, hasLength(ProfileEvent.values.length));
      expect(events, [
        {'type': 'reselect', 'solve_ms': 0.08, 'added': 3, 'removed': 1},
        {'type': 'publish', 'status': 'fired'},
        {'type': 'engine_list', 'added': 2, 'removed': 5},
        {'type': 'pairing', 'tracked': 0, 'dropped': 1},
        {'type': 'media_req', 'phase': 'done', 'bytes': 4096},
        {'type': 'decode', 'ms': 1.25},
        {'type': 'leavers', 'count': 7},
        {'type': 'null_ground_leaver', 'id': 'seed-1'},
        {'type': 'gate', 'escape': 0.15},
        {'type': 'occupancy', 'used': 41, 'cap': 48},
        {'type': 'leases', 'count': 0},
        {'type': 'parity', 'worst_px': 0.37},
        {'type': 'media_cache', 'result': 'hit'},
        {
          'type': 'bin_cache',
          'result': 'fresh',
          'bin': 4,
          'drill': false,
          'generation': 2,
        },
        {'type': 'span', 'name': 'cluster_apply', 'ms': 12.5},
        {
          'type': 'media_cache_size',
          'entries': kPreviewImageCacheCap,
          'bytes': 4096,
          'cause': 'insert',
        },
        {'type': 'memory', 'rss': 204800000},
      ]);
    });

    test('bin_cache carries a warm/drilled result and a negative drill '
        'sentinel bin the same as any other int', () {
      final profiler = _started(eventCapacity: 1);
      profiler.recordBinCache(warm: true, bin: -1, drill: true, generation: 7);
      profiler.debugRecordTimings([
        _timing(startUs: 0, buildUs: 1000, rasterUs: 1000),
      ]);

      expect(_lines(profiler).last['events'], [
        {
          'type': 'bin_cache',
          'result': 'warm',
          'bin': -1,
          'drill': true,
          'generation': 7,
        },
      ]);
    });

    group('span', () {
      test('records name and duration once it clears the floor', () {
        final profiler = _started();
        profiler.recordSpan(SpanName.hullsBuild, kSpanRecordFloorMs);
        profiler.debugRecordTimings([
          _timing(startUs: 0, buildUs: 1000, rasterUs: 1000),
        ]);

        final frame = _lines(profiler).last;
        expect(frame['events'], [
          {'type': 'span', 'name': 'hulls_build', 'ms': kSpanRecordFloorMs},
        ]);
      });

      test('is dropped below the record floor', () {
        final profiler = _started();
        profiler.recordSpan(SpanName.sceneBuild, kSpanRecordFloorMs - 0.01);
        profiler.debugRecordTimings([
          _timing(startUs: 0, buildUs: 1000, rasterUs: 1000),
        ]);

        expect(_lines(profiler).last['events'], isEmpty);
      });

      test('carries each span name at its own index', () {
        final profiler = _started(eventCapacity: SpanName.values.length);
        for (final name in SpanName.values) {
          profiler.recordSpan(name, kSpanRecordFloorMs);
        }
        profiler.debugRecordTimings([
          _timing(startUs: 0, buildUs: 1000, rasterUs: 1000),
        ]);

        final events = _lines(profiler).last['events']! as List;
        expect(
          events.map((e) => (e as Map)['name']),
          SpanName.values.map((n) => n.wireName),
        );
      });

      test('the gap-attribution spans added for the drill-stall pass carry '
          'their own wire names', () {
        final profiler = _started(eventCapacity: 3);
        profiler
          ..recordSpan(SpanName.clusterMemoMaterialize, kSpanRecordFloorMs)
          ..recordSpan(SpanName.overlayReconcile, kSpanRecordFloorMs)
          ..recordSpan(SpanName.viewportUnproject, kSpanRecordFloorMs);
        profiler.debugRecordTimings([
          _timing(startUs: 0, buildUs: 1000, rasterUs: 1000),
        ]);

        final events = _lines(profiler).last['events']! as List;
        expect(events, [
          {
            'type': 'span',
            'name': 'cluster_memo_materialize',
            'ms': kSpanRecordFloorMs,
          },
          {
            'type': 'span',
            'name': 'overlay_reconcile',
            'ms': kSpanRecordFloorMs,
          },
          {
            'type': 'span',
            'name': 'viewport_unproject',
            'ms': kSpanRecordFloorMs,
          },
        ]);
      });

      test('records nothing while disabled, even above the floor', () {
        final profiler = MarkerProfiler(enabled: false)
          ..startRun(
            device: 'd',
            mode: 'debug',
            refreshHz: 60,
            frontendSha: 's',
            frontendDirty: false,
            mapPatinaSha: 's',
            mapPatinaDirty: false,
            tunables: const {},
            date: '2026-08-28',
            label: 'off',
            speed: 1,
            moves: const [],
          );
        profiler.recordSpan(SpanName.drillChoreo, 999);

        expect(profiler.toJsonl().trim(), isEmpty);
      });
    });

    group('media_cache_size', () {
      test('reports entries, bytes and cause after a cache mutation', () {
        final profiler = _started();
        profiler.recordMediaCacheSize(
          entries: kPreviewImageCacheCap - 1,
          bytes: 12345,
          cause: MediaCacheSizeCause.evict,
        );
        profiler.debugRecordTimings([
          _timing(startUs: 0, buildUs: 1000, rasterUs: 1000),
        ]);

        final frame = _lines(profiler).last;
        expect(frame['events'], [
          {
            'type': 'media_cache_size',
            'entries': kPreviewImageCacheCap - 1,
            'bytes': 12345,
            'cause': 'evict',
          },
        ]);
      });

      test('carries each cause at its own stable index', () {
        final profiler = _started(
          eventCapacity: MediaCacheSizeCause.values.length,
        );
        for (final cause in MediaCacheSizeCause.values) {
          profiler.recordMediaCacheSize(entries: 0, bytes: 0, cause: cause);
        }
        profiler.debugRecordTimings([
          _timing(startUs: 0, buildUs: 1000, rasterUs: 1000),
        ]);

        final events = _lines(profiler).last['events']! as List;
        expect(
          events.map((e) => (e as Map)['cause']),
          MediaCacheSizeCause.values.map((c) => c.name),
        );
      });
    });

    group('memory', () {
      test('recordMemory reports the rss field directly', () {
        final profiler = _started();
        profiler.recordMemory(204800000);
        profiler.debugRecordTimings([
          _timing(startUs: 0, buildUs: 1000, rasterUs: 1000),
        ]);

        final frame = _lines(profiler).last;
        expect(frame['events'], [
          {'type': 'memory', 'rss': 204800000},
        ]);
      });

      test('moveStart samples exactly one reading, from the injected reader, '
          'not once per frame', () {
        const rss = 150 * 1024 * 1024;
        final profiler = _started(
          frameCapacity: 4,
          eventCapacity: 4,
          rssBytes: () => rss,
        );
        final section = profiler.sectionStart('pan_zoom');
        profiler.moveStart(
          section: section,
          desc: 'pan',
          params: const {'type': 'pan'},
        );
        profiler.debugRecordTimings([
          _timing(startUs: 0, buildUs: 1000, rasterUs: 1000),
          _timing(startUs: 20000, buildUs: 1000, rasterUs: 1000),
          _timing(startUs: 40000, buildUs: 1000, rasterUs: 1000),
        ]);

        final memoryEvents = [
          for (final line in _lines(profiler))
            if (line['kind'] == 'frame')
              for (final event in line['events']! as List)
                if ((event as Map)['type'] == 'memory') event,
        ];
        expect(memoryEvents, [
          {'type': 'memory', 'rss': rss},
        ]);
      });

      test('does not read rss when the profiler is not running', () {
        var reads = 0;
        final profiler =
            MarkerProfiler(
              enabled: false,
              rssBytes: () {
                reads++;
                return 0;
              },
            )..startRun(
              device: 'd',
              mode: 'debug',
              refreshHz: 60,
              frontendSha: 's',
              frontendDirty: false,
              mapPatinaSha: 's',
              mapPatinaDirty: false,
              tunables: const {},
              date: '2026-08-28',
              label: 'off',
              speed: 1,
              moves: const [],
            );

        profiler.moveStart(section: -1, desc: 'x', params: const {});

        expect(reads, 0);
      });
    });

    test('overflow past the capacities is dropped and reported', () {
      const frames = 2;
      const events = 2;
      final profiler = _started(frameCapacity: frames, eventCapacity: events);
      for (var i = 0; i < events + 1; i++) {
        profiler.recordPublish(fired: true);
      }
      for (var i = 0; i < frames + 1; i++) {
        profiler.debugRecordTimings([
          _timing(startUs: i * 16000, buildUs: 1000, rasterUs: 1000),
        ]);
      }

      final lines = _lines(profiler);
      expect(lines.where((line) => line['kind'] == 'frame'), hasLength(frames));
      final note = lines.last;
      expect(note['kind'], 'profiler_note');
      expect(note['frames_dropped'], 1);
      expect(note['events_dropped'], 1);
    });

    test('a parity sample is due only inside a run, once per interval', () {
      final closed = MarkerProfiler(
        enabled: true,
        paritySampleInterval: Duration.zero,
      );
      expect(closed.parityDue(), isFalse, reason: 'no run is open');

      final open = _started(paritySampleInterval: Duration.zero);
      expect(open.parityDue(), isTrue);

      final gated = _started();
      expect(
        gated.parityDue(),
        isFalse,
        reason: 'the sampling interval has not elapsed since the run opened',
      );
    });
  });
}
