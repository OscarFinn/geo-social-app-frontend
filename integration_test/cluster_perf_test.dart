/// Scripted on-sim performance run for the clustering pipeline: mounts the
/// real [MapScreen] exactly like `screenshot_spike_test.dart`, gates the GPS
/// fix so the initial banded sweep starts on the test's signal (making it a
/// measured window rather than something that races the mount/warm-up), then
/// walks the camera down through cluster bins and back up. Every window —
/// initial sweep included — records wall-clock, frame stats, provider
/// fire-count deltas, and the dataset size it ended on, into
/// `binding.reportData` for `test_driver/integration_test.dart` to write to
/// `perf_results/<label>.json`.
///
/// Frame timings need help to see the recluster: the map is a `Texture`
/// backed by the patina engine's own render loop, and the clustering pass
/// runs in provider listeners *between* frames — a static tree schedules no
/// frame for the stall to delay, so `addTimingsCallback` records nothing.
/// [_FrameDriver] therefore animates a 1 px transform continuously (with
/// [LiveTestWidgetsFlutterBindingFramePolicy.fullyLive] so its
/// engine-scheduled frames are honoured during `runAsync` waits), making the
/// engine attempt ~refresh-rate frames for the whole scenario; a blocked UI
/// thread then surfaces as missed and long frames.
///
/// Not run as part of building this rig — sim jobs run on the coordinator.
/// Drive with:
///   flutter drive --driver=test_driver/integration_test.dart \
///     --target=integration_test/cluster_perf_test.dart \
///     --dart-define=RUNLABEL=<label>
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter_dotenv/flutter_dotenv.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:geolocator/geolocator.dart';
import 'package:integration_test/integration_test.dart';

import 'package:geo_social/core/location/location_provider.dart';
import 'package:geo_social/core/observability/instrumentation.dart';
import 'package:geo_social/features/map/clusters_provider.dart';
import 'package:geo_social/features/map/map_fetch_provider.dart';
import 'package:geo_social/features/map/ui/map_screen/map_screen.dart';
import 'package:geo_social/features/map/ui/map_screen/test_hooks.dart';

import '../test/support/frame_stats.dart';

const _londonLat = 51.5074;
const _londonLng = -0.1278;

/// Names this run in the printed steps and in `perf_results/<label>.json`
/// (see `test_driver/integration_test.dart`).
const _runLabel = String.fromEnvironment(
  'RUNLABEL',
  defaultValue: 'cluster-perf',
);

/// Every driven camera move's ease -- long enough to read as a real move,
/// short enough to leave [_kStepSettle] room to measure the recluster it
/// triggers.
const _kPoseEase = Duration(milliseconds: 500);

/// Camera settle time after each step's move. This IS the measured window
/// (frame stats and provider fire-counts are pulled from exactly this span),
/// not a wait for the camera to arrive -- the pose settles well inside it,
/// and the rest of the span is what gives the recluster room to jank if it's
/// going to.
const _kStepSettle = Duration(seconds: 6);

/// Generous ceiling on the initial sweep — 250k points over a real backend,
/// not the synthetic pipeline benchmark's in-memory data.
const _kSweepTimeout = Duration(seconds: 120);

/// Generous ceiling on the first settle after mount -- tiles and the first
/// banded `/map` sweep still land over the network, so this can't be tight.
const _kReadyTimeout = Duration(seconds: 30);

/// Tail of the initial-sweep window after `isSweeping` flips false: the
/// recluster over the final band lands right after the flip, and the frame
/// timings batch needs to flush.
const _kPostSweepSettle = Duration(seconds: 2);

/// Display refresh assumption behind `expectedFrames` (see
/// `missedFrameEstimate`); recorded in the JSON so a run on a different
/// refresh rate is visibly not comparable.
const _kAssumedRefreshHz = 60.0;

void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  // The default fadePointers policy only paints on pumps, which would starve
  // _FrameDriver's ticker (tickers only advance when a frame actually
  // begins) — fullyLive honours every framework scheduleFrame request, so
  // the animation drives real engine frames during runAsync waits.
  binding.framePolicy = LiveTestWidgetsFlutterBindingFramePolicy.fullyLive;

  testWidgets('cluster bin step perf ($_runLabel)', (tester) async {
    await dotenv.load(fileName: '.env');

    final perfObserver = ProfilingObserver(enabled: true);

    // The sweep fires the moment the location override delivers, so the
    // first emission is gated on a test-controlled completer — the sweep
    // cannot start before its measured window opens, however slow or fast
    // mount and map warm-up turn out to be.
    final locationGate = Completer<void>();
    final container = ProviderContainer(
      overrides: [
        locationProvider.overrideWith((ref) async* {
          await locationGate.future;
          yield _londonPos;
        }),
      ],
      observers: [perfObserver],
    );
    addTearDown(container.dispose);

    // One clock for every window and for the sweep transitions, so the
    // listener-captured sweep wall-clock and the window maths share a time
    // base.
    final scenarioClock = Stopwatch()..start();
    double? sweepStartMs;
    double? sweepEndMs;
    final sweepDone = Completer<void>();
    container.listen<MapState>(mapDataProvider, (previous, next) {
      if (next.isSweeping && sweepStartMs == null) {
        sweepStartMs = scenarioClock.elapsedMicroseconds / 1000;
      }
      if (sweepStartMs != null && !next.isSweeping && !sweepDone.isCompleted) {
        sweepEndMs = scenarioClock.elapsedMicroseconds / 1000;
        sweepDone.complete();
      }
    }, fireImmediately: true);

    final frameTimings = <FrameTiming>[];
    void onTimings(List<FrameTiming> timings) => frameTimings.addAll(timings);
    binding.addTimingsCallback(onTimings);
    addTearDown(() => binding.removeTimingsCallback(onTimings));

    MapScreenTestHooks? hooks;

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          home: Stack(
            children: [
              MapScreen(
                onTestHooksReady: (h) => hooks = h,
                showUserLocation: false,
              ),
              const Positioned(left: 0, top: 0, child: _FrameDriver()),
            ],
          ),
        ),
      ),
    );

    await tester.runAsync(() async {
      while (hooks == null) {
        await Future<void>.delayed(const Duration(milliseconds: 200));
      }
      await hooks!.nextSettle(timeout: _kReadyTimeout);
    });
    await tester.pump();

    /// Runs [act] as one measured window: frame slice (by arrival index —
    /// the engine batches timings ~1s, so up to a second of boundary frames
    /// can land in the neighbouring window; every window here is several
    /// seconds long and ends on a settle, which absorbs it), provider
    /// fire-count deltas, wall-clock, and the dataset size the window ended
    /// on — near count and served clusters prove before/after runs hit the
    /// same backend dataset.
    Future<Map<String, dynamic>> measureWindow({
      required String window,
      double? zoom,
      required Future<void> Function() act,
    }) async {
      final frameStart = frameTimings.length;
      final countsBefore = perfObserver.counts;
      final startMs = scenarioClock.elapsedMicroseconds / 1000;

      await act();

      final windowMs = scenarioClock.elapsedMicroseconds / 1000 - startMs;
      final windowFrames = frameTimings.sublist(frameStart);
      final buildMs = [
        for (final f in windowFrames) f.buildDuration.inMicroseconds / 1000.0,
      ];
      final rasterMs = [
        for (final f in windowFrames) f.rasterDuration.inMicroseconds / 1000.0,
      ];
      final totalSpanMs = [
        for (final f in windowFrames) f.totalSpan.inMicroseconds / 1000.0,
      ];

      final countsAfter = perfObserver.counts;
      final fireCounts = <String, int>{
        for (final key in countsAfter.keys)
          key: countsAfter[key]! - (countsBefore[key] ?? 0),
      };

      final missed = missedFrameEstimate(
        windowMs: windowMs,
        frameCount: windowFrames.length,
        refreshHz: _kAssumedRefreshHz,
      );

      return {
        'window': window,
        'zoom': ?zoom,
        'windowMs': windowMs,
        'frameCount': windowFrames.length,
        'expectedFrames': missed.expectedFrames,
        'missedFrameEstimate': missed.missedFrames,
        'buildMs': buildMs,
        'rasterMs': rasterMs,
        'totalSpanMs': totalSpanMs,
        if (buildMs.isNotEmpty) 'buildStats': _statsJson(summarizeMs(buildMs)),
        if (rasterMs.isNotEmpty)
          'rasterStats': _statsJson(summarizeMs(rasterMs)),
        if (totalSpanMs.isNotEmpty) 'jank': _jankJson(jankCounts(totalSpanMs)),
        'providerFireCounts': fireCounts,
        'nearPointCount': container.read(mapDataProvider).near.length,
        'clusterCount': container.read(clustersProvider).length,
      };
    }

    final windows = <Map<String, dynamic>>[];

    // The sweep runs at the initial z13.5 camera, before any zoom warm-up —
    // deterministic and identical across runs, unlike racing it against
    // camera moves.
    windows.add(
      await measureWindow(
        window: 'initialSweep',
        act: () async {
          locationGate.complete();
          await tester.runAsync(() async {
            await sweepDone.future.timeout(_kSweepTimeout);
            await Future<void>.delayed(_kPostSweepSettle);
          });
          await tester.pump();
        },
      ),
    );

    // Stepwise warm-up: climbs from the initial z13.5 in two hops before
    // touching anything measured, each hop event-driven off the engine's own
    // settle rather than a blind sleep.
    for (final z in [15.0, 17.0]) {
      await tester.runAsync(() async {
        hooks!.setCamera(
          lat: _londonLat,
          lng: _londonLng,
          zoom: z,
          ease: _kPoseEase,
        );
        await hooks!.nextSettle(timeout: _kReadyTimeout);
      });
      await tester.pump();
    }

    // The return trip's 14->17 climb is split into two measured hops rather
    // than one wide jump, so the recluster cost at z16 is visible on its own
    // instead of folded into the z17 window.
    for (final step in const [
      ('z17->z16', 16.0),
      ('z16->z15', 15.0),
      ('z15->z14', 14.0),
      ('z14->z16', 16.0),
      ('z16->z17(return)', 17.0),
    ]) {
      windows.add(
        await measureWindow(
          window: step.$1,
          zoom: step.$2,
          act: () async {
            await tester.runAsync(() async {
              hooks!.setCamera(
                lat: _londonLat,
                lng: _londonLng,
                zoom: step.$2,
                ease: _kPoseEase,
              );
              await Future<void>.delayed(_kStepSettle);
            });
            await tester.pump();
          },
        ),
      );
    }

    binding.reportData = {
      'clusterPerf': {
        'runLabel': _runLabel,
        'assumedRefreshHz': _kAssumedRefreshHz,
        // Pure isSweeping true->false span off the provider listener — the
        // initialSweep window's windowMs additionally contains the gate
        // hand-off and the post-sweep settle.
        'sweepWallClockMs': sweepEndMs! - sweepStartMs!,
        'windows': windows,
      },
      'clusterPerfLabel': _runLabel,
    };
  });
}

Map<String, double> _statsJson(FrameStatSummary s) => {
  'p50': s.p50,
  'p90': s.p90,
  'p99': s.p99,
  'max': s.max,
};

Map<String, int> _jankJson(({int over16ms, int over32ms}) j) => {
  'over16ms': j.over16ms,
  'over32ms': j.over32ms,
};

/// Forces the engine to attempt a frame every vsync for the whole scenario:
/// a repeating 1 px transform inside its own [RepaintBoundary], parked in a
/// screen corner. Without it the timings callback is blind to the recluster
/// cost — see the library doc above.
class _FrameDriver extends StatefulWidget {
  const _FrameDriver();

  @override
  State<_FrameDriver> createState() => _FrameDriverState();
}

class _FrameDriverState extends State<_FrameDriver>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: const Duration(seconds: 1),
  )..repeat();

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => RepaintBoundary(
    child: AnimatedBuilder(
      animation: _controller,
      builder: (context, child) => Transform.translate(
        offset: Offset(_controller.value, 0),
        child: child,
      ),
      // Near-transparent so the driver pixel can't visually contaminate any
      // future screenshot comparison, while still forcing a real paint.
      child: const SizedBox(
        width: 1,
        height: 1,
        child: ColoredBox(color: Color(0x01000000)),
      ),
    ),
  );
}

final _londonPos = Position(
  latitude: _londonLat,
  longitude: _londonLng,
  timestamp: DateTime.now(),
  accuracy: 5,
  altitude: 0,
  altitudeAccuracy: 0,
  heading: 0,
  headingAccuracy: 0,
  speed: 0,
  speedAccuracy: 0,
);
