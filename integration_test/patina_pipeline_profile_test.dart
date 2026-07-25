/// Vector patina profiling harness (`docs/patina-vector-plan.md` lot 8):
/// mounts the real [MapScreen] — same full-app mount and settle mechanics
/// as `patina_overlay_pipeline_test.dart` — and drives it through one of
/// four scenarios at identical poses. `PROFILE_SCENARIO`
/// (`cold|local|roam|steady|pose`) selects the scenario below. One scenario per
/// process. Scenario lines are prefixed `[PROFILE]` so a drive log greps
/// straight into the evidence table; numbers are honest wall time off real
/// network/isolate work, not a synthetic stand-in.
///
/// Building with `--dart-define=SETTLE_PROFILING=true` additionally emits the
/// cluster settle profile — `[SETTLE]`, `[SETTLE_FRAMES]`, `[SETTLE_SRC]` and
/// `[SETTLE_MEM]` lines — after whichever scenario ran. `pose` settles at
/// `_coldPose` — a full crust wait — then holds for `PROFILE_HOLD_SECONDS`
/// seconds (default 240) so an external `adb shell dumpsys meminfo` can
/// sample the settled process.
library;

import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter_dotenv/flutter_dotenv.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:geolocator/geolocator.dart';
import 'package:integration_test/integration_test.dart';
import 'package:maplibre_gl/maplibre_gl.dart';

import 'package:geo_social/core/location/location_provider.dart';
import 'package:geo_social/core/observability/memory_probe_provider.dart';
import 'package:geo_social/core/observability/settle_profile.dart';
import 'package:geo_social/features/map/cluster_preview_images_provider.dart';
import 'package:geo_social/features/map/patina_vector_overlay_provider.dart';
import 'package:geo_social/features/map/ui/map_screen.dart';

import '../test/support/frame_stats.dart';

const _london = LatLng(51.5074, -0.1278);

/// z14.5 — [kInitialZoom]/`kMinZoom` itself, so reaching it needs no warm-up
/// climb (only tilt/bearing change from the boot camera) — pitch 60,
/// bearing 45: the LoD A/B harness's own worst-case pose, reused here so
/// "cold" measures the same ground truth that harness already characterised.
const _coldPose = CameraPosition(
  target: _london,
  zoom: 14.5,
  tilt: 60,
  bearing: 45,
);

/// Same pan/zoom/bearing wobble `patina_vector_spike_test.dart`'s `steady`
/// arm used for its bare-map baseline — reused verbatim (not re-derived) so
/// this harness's overlay-live frame stats stay comparable against that
/// already-recorded baseline instead of establishing a new, incomparable one.
const _kSteadySweepSteps = <({double zoom, double tilt, double bearing})>[
  (zoom: 14.5, tilt: 60, bearing: 90),
  (zoom: 15.0, tilt: 55, bearing: 60),
  (zoom: 14.5, tilt: 60, bearing: 45),
  (zoom: 14.0, tilt: 50, bearing: 20),
  (zoom: 14.5, tilt: 60, bearing: 45),
];

/// Sweep that never leaves the 500 m readable disc: zoom in past drill-in
/// depth and back out, with ~100 m pans and bearing changes at the tighter
/// zooms.
///
/// The `roam` waypoints below pan kilometres, which walks the camera off the
/// disc entirely — past 500 m from the pinned location nothing is readable,
/// so every cluster culls away and the run measures far cells only. Offsets
/// here are ~100 m (0.0009° lat; 0.00144° lng at this latitude), small
/// enough that the disc stays under the camera the whole way. Tilt is held
/// at the pose whose marker distribution is in question; bearing rotates in
/// place so a stop re-runs selection against the same points seen from a
/// different heading.
const _localWaypoints =
    <
      ({
        String name,
        double lat,
        double lng,
        double zoom,
        double tilt,
        double bearing,
      })
    >[
      (
        name: 'centre',
        lat: 51.5074,
        lng: -0.1278,
        zoom: 15.5,
        tilt: 60,
        bearing: 45,
      ),
      (
        name: 'zoom-17',
        lat: 51.5074,
        lng: -0.1278,
        zoom: 17.0,
        tilt: 60,
        bearing: 45,
      ),
      (
        name: 'zoom-18',
        lat: 51.5074,
        lng: -0.1278,
        zoom: 18.0,
        tilt: 60,
        bearing: 45,
      ),
      (
        name: 'bearing-135',
        lat: 51.5074,
        lng: -0.1278,
        zoom: 18.0,
        tilt: 60,
        bearing: 135,
      ),
      (
        name: 'pan-east-100m',
        lat: 51.5074,
        lng: -0.12636,
        zoom: 18.0,
        tilt: 60,
        bearing: 135,
      ),
      (
        name: 'zoom-19',
        lat: 51.5074,
        lng: -0.12636,
        zoom: 19.0,
        tilt: 60,
        bearing: 135,
      ),
      (
        name: 'bearing-225',
        lat: 51.5074,
        lng: -0.12636,
        zoom: 19.0,
        tilt: 60,
        bearing: 225,
      ),
      (
        name: 'pan-north-100m',
        lat: 51.50830,
        lng: -0.12636,
        zoom: 19.0,
        tilt: 60,
        bearing: 225,
      ),
      (
        name: 'zoom-20',
        lat: 51.50830,
        lng: -0.12636,
        zoom: 20.0,
        tilt: 60,
        bearing: 225,
      ),
      (
        name: 'zoom-21',
        lat: 51.50830,
        lng: -0.12636,
        zoom: 21.0,
        tilt: 60,
        bearing: 225,
      ),
      (
        name: 'bearing-315-z21',
        lat: 51.50830,
        lng: -0.12636,
        zoom: 21.0,
        tilt: 60,
        bearing: 315,
      ),
      (
        name: 'pan-east-100m-z21',
        lat: 51.50830,
        lng: -0.1278,
        zoom: 21.0,
        tilt: 60,
        bearing: 315,
      ),
      (
        name: 'zoom-out-16',
        lat: 51.5074,
        lng: -0.1278,
        zoom: 16.0,
        tilt: 60,
        bearing: 45,
      ),
    ];

/// Six-stop roam over the same London area: three ~viewport-wide pans (a
/// flat ~1.8km lat/lng delta held constant across zoom changes — a
/// simplification, not a precise per-zoom viewport measurement) and two
/// zoom changes (in, then out past the start), identical for both arms.
const _roamWaypoints =
    <
      ({
        String name,
        double lat,
        double lng,
        double zoom,
        double tilt,
        double bearing,
      })
    >[
      (
        name: 'start',
        lat: 51.5074,
        lng: -0.1278,
        zoom: 14.5,
        tilt: 60,
        bearing: 45,
      ),
      (
        name: 'pan-east',
        lat: 51.5074,
        lng: -0.1018,
        zoom: 14.5,
        tilt: 60,
        bearing: 45,
      ),
      (
        name: 'pan-north',
        lat: 51.5236,
        lng: -0.1018,
        zoom: 14.5,
        tilt: 60,
        bearing: 45,
      ),
      (
        name: 'zoom-in',
        lat: 51.5236,
        lng: -0.1018,
        zoom: 16.0,
        tilt: 60,
        bearing: 45,
      ),
      (
        name: 'pan-east-2',
        lat: 51.5236,
        lng: -0.0758,
        zoom: 16.0,
        tilt: 60,
        bearing: 45,
      ),
      (
        name: 'zoom-out',
        lat: 51.5236,
        lng: -0.0758,
        zoom: 13.0,
        tilt: 60,
        bearing: 45,
      ),
    ];

void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  // Forces a real vsync attempt every frame so `addTimingsCallback` sees
  // UI-thread stalls even while the screen is otherwise a static platform
  // view — same technique as `cluster_perf_test.dart`/`patina_vector_spike_test.dart`'s
  // own `_FrameDriver`, duplicated here for the same reason they duplicated
  // it from each other (private to each file).
  binding.framePolicy = LiveTestWidgetsFlutterBindingFramePolicy.fullyLive;

  const scenario = String.fromEnvironment(
    'PROFILE_SCENARIO',
    defaultValue: 'cold',
  );

  testWidgets('patina pipeline profile: scenario=$scenario', (tester) async {
    await dotenv.load(fileName: '.env');

    final container = ProviderContainer(
      overrides: [
        locationProvider.overrideWith((ref) => Stream.value(_londonPos)),
      ],
    );
    addTearDown(container.dispose);
    debugPrint('[PROFILE] starting scenario=$scenario');

    final frameTimings = <FrameTiming>[];
    void onTimings(List<FrameTiming> timings) => frameTimings.addAll(timings);
    binding.addTimingsCallback(onTimings);
    addTearDown(() => binding.removeTimingsCallback(onTimings));

    MapLibreMapController? controller;
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          home: Stack(
            children: [
              MapScreen(
                onMapReadyForTest: (c) => controller = c,
                showUserLocation: false,
              ),
              const Positioned(left: 0, top: 0, child: _FrameDriver()),
            ],
          ),
        ),
      ),
    );

    // Real-time wait: the native map, its tiles, and the first banded `/map`
    // sweep all land over the network, which fake test time skips — same
    // wait every other full-app patina harness in this directory uses.
    await tester.runAsync(() async {
      while (controller == null) {
        await Future<void>.delayed(const Duration(milliseconds: 200));
      }
      await Future<void>.delayed(const Duration(seconds: 8));
    });
    await tester.pump();

    switch (scenario) {
      case 'cold':
        await _runCold(
          tester: tester,
          container: container,
          controller: controller!,
          frameTimings: frameTimings,
        );
      case 'pose':
        await _runPose(
          tester: tester,
          container: container,
          controller: controller!,
        );
      case 'local':
        await _runLocal(
          tester: tester,
          container: container,
          controller: controller!,
        );
      case 'roam':
        await _runRoam(
          tester: tester,
          container: container,
          controller: controller!,
          frameTimings: frameTimings,
        );
      case 'steady':
        await _runSteady(
          tester: tester,
          container: container,
          controller: controller!,
          frameTimings: frameTimings,
        );
      default:
        throw ArgumentError('Unknown PROFILE_SCENARIO=$scenario');
    }

    _emitSettleProfile(container);
  });
}

/// Writes the cluster settle profile out as aggregate lines — one per settle,
/// one per settle's frame percentiles, one per source published.
///
/// Aggregates rather than [SettleProfiler.dump]'s raw JSON because a settle
/// holds every frame sample taken until the next camera idle: several KB
/// serialised, past the length one Android log line survives, so the raw form
/// would reach the drive log truncated and unparseable.
void _emitSettleProfile(ProviderContainer container) {
  final records = settleProfiler.records;
  if (records.isEmpty) {
    debugPrint(
      '[SETTLE] no records — SETTLE_PROFILING was not enabled for this build',
    );
    return;
  }

  for (final record in records) {
    final s = record.summary;
    debugPrint(
      '[SETTLE] i=${s.index} '
      'materialize=${s.materializeCount} memoHits=${s.materializeMemoHits} '
      'materializeMs=${s.materializeMs.toStringAsFixed(1)} '
      'maxPointsIn=${s.maxPointsIn} clustersOut=${s.clustersOut} '
      'sceneRebuilds=${s.sceneRebuilds} '
      'sortCullMs=${s.sortCullMs.toStringAsFixed(1)} '
      'cull=${s.clustersBeforeCull}->${s.clustersAfterCull} '
      'featureBuildMs=${s.featureBuildMs.toStringAsFixed(1)} '
      'publishes=${s.publishes} '
      'encodeMs=${s.encodeMs.toStringAsFixed(1)} '
      'channelMs=${s.channelAwaitMs.toStringAsFixed(1)} '
      'publishKB=${s.publishBytes ~/ 1024} features=${s.publishFeatures} '
      'compositions=${s.compositionsCompleted}/${s.compositionsStarted} '
      'compositionMs=${s.compositionMs.toStringAsFixed(1)} '
      'pngEncodes=${s.pngEncodes} '
      'pngEncodeMs=${s.pngEncodeMs.toStringAsFixed(1)} '
      'thumbnailFetches=${s.thumbnailFetches} frames=${s.frames}',
    );

    if (record.frames.isNotEmpty) {
      final build = summarizeMs([for (final f in record.frames) f.buildMs]);
      final raster = summarizeMs([for (final f in record.frames) f.rasterMs]);
      debugPrint(
        '[SETTLE_FRAMES] i=${s.index} '
        'buildP50=${build.p50.toStringAsFixed(1)} '
        'buildP90=${build.p90.toStringAsFixed(1)} '
        'buildMax=${build.max.toStringAsFixed(1)} '
        'rasterP50=${raster.p50.toStringAsFixed(1)} '
        'rasterP90=${raster.p90.toStringAsFixed(1)} '
        'rasterMax=${raster.max.toStringAsFixed(1)}',
      );
    }

    for (final t in record.sourceTotals) {
      debugPrint(
        '[SETTLE_SRC] i=${s.index} source=${t.sourceId} '
        'publishes=${t.publishes} '
        'encodeMs=${t.encodeMs.toStringAsFixed(1)} '
        'channelMs=${t.channelAwaitMs.toStringAsFixed(1)} '
        'KB=${t.bytes ~/ 1024} features=${t.featureCount}',
      );
    }
  }

  final snapshot = container.read(memoryProbeProvider).snapshot();
  final thumbnailKB =
      (snapshot.gauges['clusterThumbnailCacheBytes'] ?? 0) ~/ 1024;
  debugPrint(
    '[SETTLE_MEM] settles=${records.length} '
    'rssKB=${snapshot.rssBytes ~/ 1024} thumbnailCacheKB=$thumbnailKB',
  );
}

Future<void> Function() _whenIdleFn(ProviderContainer container) =>
    () => container.read(patinaVectorOverlayProvider.notifier).whenIdle();

int _publishedUnitCount(ProviderContainer container) =>
    container.read(patinaVectorOverlayProvider).length;

// ── Settle + idle timing ────────────────────────────────────────────────

/// Animates to [pose] and measures the wall time from issuing that settle
/// to [whenIdleFn] reporting idle.
///
/// `whenIdle()` resolves immediately whenever nothing is in flight, which is
/// indistinguishable from "hasn't started yet" in the instant right after
/// `animateCamera` returns — native camera-idle detection plus
/// `map_screen`'s own async corner-pair capture haven't necessarily reached
/// the notifier yet. So this polls every 100ms rather than trusting the
/// first call, and only calls the settle "confirmed idle" once five
/// consecutive polls resolved instantly — reporting the wall time as of the
/// *last* poll that actually caught real work in flight, not the
/// confirmation tail. A pose that turns out to need no work at all (e.g. an
/// already-built waypoint) correctly reports `0`.
Future<int> _settleAndMeasureIdle({
  required WidgetTester tester,
  required MapLibreMapController controller,
  required CameraPosition pose,
  required Future<void> Function() whenIdleFn,
}) async {
  late int ms;
  await tester.runAsync(() async {
    final sw = Stopwatch()..start();
    await controller.animateCamera(CameraUpdate.newCameraPosition(pose));
    var lastRealMs = 0;
    var consecutiveInstant = 0;
    while (consecutiveInstant < 5) {
      final before = sw.elapsedMilliseconds;
      await whenIdleFn();
      final after = sw.elapsedMilliseconds;
      if (after - before > 20) {
        lastRealMs = after;
        consecutiveInstant = 0;
      } else {
        consecutiveInstant++;
      }
      if (consecutiveInstant < 5) {
        await Future<void>.delayed(const Duration(milliseconds: 100));
      }
    }
    ms = lastRealMs;
  });
  await tester.pump();
  return ms;
}

({int over16ms, int over32ms}) _jankSince(
  List<FrameTiming> all,
  int startIndex,
) {
  if (startIndex >= all.length) return (over16ms: 0, over32ms: 0);
  final spans = [
    for (final f in all.sublist(startIndex))
      f.totalSpan.inMicroseconds / 1000.0,
  ];
  if (spans.isEmpty) return (over16ms: 0, over32ms: 0);
  return jankCounts(spans);
}

// ── Scenarios ────────────────────────────────────────────────────────────

Future<void> _runCold({
  required WidgetTester tester,
  required ProviderContainer container,
  required MapLibreMapController controller,
  required List<FrameTiming> frameTimings,
}) async {
  final whenIdleFn = _whenIdleFn(container);
  final frameStart = frameTimings.length;
  final timeToCrustMs = await _settleAndMeasureIdle(
    tester: tester,
    controller: controller,
    pose: _coldPose,
    whenIdleFn: whenIdleFn,
  );
  final jank = _jankSince(frameTimings, frameStart);
  final units = _publishedUnitCount(container);
  debugPrint(
    '[PROFILE] scenario=cold timeToCrustMs=$timeToCrustMs '
    'units=$units over16ms=${jank.over16ms} over32ms=${jank.over32ms}',
  );
}

/// Settles at [_coldPose] — the same full-crust wait `_runCold` uses — then
/// holds real wall-clock time for an external `adb shell dumpsys meminfo`
/// sample to land against a settled, otherwise-idle process.
Future<void> _runPose({
  required WidgetTester tester,
  required ProviderContainer container,
  required MapLibreMapController controller,
}) async {
  final whenIdleFn = _whenIdleFn(container);
  final timeToReadyMs = await _settleAndMeasureIdle(
    tester: tester,
    controller: controller,
    pose: _coldPose,
    whenIdleFn: whenIdleFn,
  );
  final units = _publishedUnitCount(container);
  debugPrint(
    '[PROFILE] scenario=pose timeToReadyMs=$timeToReadyMs units=$units',
  );

  const holdSeconds = int.fromEnvironment(
    'PROFILE_HOLD_SECONDS',
    defaultValue: 240,
  );
  debugPrint('[PROFILE] hold-start seconds=$holdSeconds');
  await tester.runAsync(
    () => Future<void>.delayed(Duration(seconds: holdSeconds)),
  );
  debugPrint('[PROFILE] hold-done');
  await tester.pump();
}

/// Blocks until preview composition stops generating work, or [timeoutMs]
/// elapses. Returns the wall time waited.
///
/// One `whenIdle()` is not enough: it awaits only the compositions in flight
/// when it was called, and each landing bitmap rebuilds the scene and can
/// queue the next wave, so the first call returns mid-cascade. Polls until
/// [settleRounds] consecutive calls find nothing to wait on. The timeout is
/// the point — a pose whose composition backlog cannot drain is itself the
/// measurement, and without a cap the run would never reach the next stop.
Future<int> _awaitCompositionIdle(
  WidgetTester tester,
  ProviderContainer container, {
  int settleRounds = 3,
  int timeoutMs = 45000,
}) async {
  late int waitedMs;
  await tester.runAsync(() async {
    final sw = Stopwatch()..start();
    var consecutiveInstant = 0;
    while (consecutiveInstant < settleRounds &&
        sw.elapsedMilliseconds < timeoutMs) {
      final before = sw.elapsedMilliseconds;
      await container.read(clusterPreviewImagesProvider.notifier).whenIdle();
      if (sw.elapsedMilliseconds - before > 20) {
        consecutiveInstant = 0;
      } else {
        consecutiveInstant++;
      }
      await Future<void>.delayed(const Duration(milliseconds: 200));
    }
    waitedMs = sw.elapsedMilliseconds;
  });
  await tester.pump();
  return waitedMs;
}

/// Drives [_localWaypoints], holding at each stop until both the patina
/// pipeline and preview composition have gone quiet, then dwelling
/// `PROFILE_DWELL_SECONDS` longer.
///
/// Each stop reports the settle index it produced so a `[SETTLE]` line reads
/// back against the pose that caused it, and `compositionWaitMs` separately
/// from `timeToIdleMs` — the patina pipeline reaching idle says nothing
/// about whether marker bitmaps are still being composed.
Future<void> _runLocal({
  required WidgetTester tester,
  required ProviderContainer container,
  required MapLibreMapController controller,
}) async {
  const dwellSeconds = int.fromEnvironment(
    'PROFILE_DWELL_SECONDS',
    defaultValue: 6,
  );
  final whenIdleFn = _whenIdleFn(container);
  final probe = container.read(memoryProbeProvider);

  for (final wp in _localWaypoints) {
    final pose = CameraPosition(
      target: LatLng(wp.lat, wp.lng),
      zoom: wp.zoom,
      tilt: wp.tilt,
      bearing: wp.bearing,
    );
    final timeToIdleMs = await _settleAndMeasureIdle(
      tester: tester,
      controller: controller,
      pose: pose,
      whenIdleFn: whenIdleFn,
    );
    final compositionWaitMs = await _awaitCompositionIdle(tester, container);
    await tester.runAsync(
      () => Future<void>.delayed(Duration(seconds: dwellSeconds)),
    );
    await tester.pump();

    final snapshot = probe.snapshot();
    debugPrint(
      '[PROFILE] scenario=local waypoint=${wp.name} zoom=${wp.zoom} '
      'bearing=${wp.bearing} settle=${settleProfiler.records.length - 1} '
      'timeToIdleMs=$timeToIdleMs compositionWaitMs=$compositionWaitMs '
      'units=${_publishedUnitCount(container)} '
      'rssKB=${snapshot.rssBytes ~/ 1024}',
    );
  }
}

Future<void> _runRoam({
  required WidgetTester tester,
  required ProviderContainer container,
  required MapLibreMapController controller,
  required List<FrameTiming> frameTimings,
}) async {
  final whenIdleFn = _whenIdleFn(container);
  final probe = container.read(memoryProbeProvider);

  var peakRssBytes = 0;
  for (final wp in _roamWaypoints) {
    final pose = CameraPosition(
      target: LatLng(wp.lat, wp.lng),
      zoom: wp.zoom,
      tilt: wp.tilt,
      bearing: wp.bearing,
    );
    final timeToIdleMs = await _settleAndMeasureIdle(
      tester: tester,
      controller: controller,
      pose: pose,
      whenIdleFn: whenIdleFn,
    );
    final units = _publishedUnitCount(container);
    final snapshot = probe.snapshot();
    if (snapshot.rssBytes > peakRssBytes) peakRssBytes = snapshot.rssBytes;

    final cacheBytesKB =
        (snapshot.gauges['patinaVectorCacheBytes'] ?? 0) ~/ 1024;
    final liveShards = snapshot.gauges['patinaVectorShardCount'] ?? 0;
    debugPrint(
      '[PROFILE] scenario=roam waypoint=${wp.name} '
      'timeToIdleMs=$timeToIdleMs units=$units rssKB=${snapshot.rssBytes ~/ 1024} '
      'cacheBytesKB=$cacheBytesKB liveShards=$liveShards',
    );
  }

  debugPrint(
    '[PROFILE] scenario=roam totals '
    'waypoints=${_roamWaypoints.length} peakRssKB=${peakRssBytes ~/ 1024}',
  );
}

Future<void> _runSteady({
  required WidgetTester tester,
  required ProviderContainer container,
  required MapLibreMapController controller,
  required List<FrameTiming> frameTimings,
}) async {
  final whenIdleFn = _whenIdleFn(container);
  await _settleAndMeasureIdle(
    tester: tester,
    controller: controller,
    pose: _coldPose,
    whenIdleFn: whenIdleFn,
  );

  final frameStart = frameTimings.length;
  for (final step in _kSteadySweepSteps) {
    await tester.runAsync(() async {
      await controller.animateCamera(
        CameraUpdate.newCameraPosition(
          CameraPosition(
            target: _london,
            zoom: step.zoom,
            tilt: step.tilt,
            bearing: step.bearing,
          ),
        ),
      );
      await Future<void>.delayed(const Duration(seconds: 4));
    });
    await tester.pump();
  }

  final spans = [
    for (final f in frameTimings.sublist(frameStart))
      f.totalSpan.inMicroseconds / 1000.0,
  ];
  final units = _publishedUnitCount(container);
  if (spans.isEmpty) {
    debugPrint(
      '[PROFILE] scenario=steady frames=0 units=$units (no frames captured)',
    );
    return;
  }
  final summary = summarizeMs(spans);
  final jank = jankCounts(spans);
  debugPrint(
    '[PROFILE] scenario=steady frames=${spans.length} '
    'units=$units p50=${summary.p50.toStringAsFixed(1)}ms '
    'p90=${summary.p90.toStringAsFixed(1)}ms p99=${summary.p99.toStringAsFixed(1)}ms '
    'max=${summary.max.toStringAsFixed(1)}ms over16ms=${jank.over16ms} '
    'over32ms=${jank.over32ms}',
  );
}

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
      child: const SizedBox(
        width: 1,
        height: 1,
        child: ColoredBox(color: Color(0x01000000)),
      ),
    ),
  );
}

final _londonPos = Position(
  latitude: 51.5074,
  longitude: -0.1278,
  timestamp: DateTime.now(),
  accuracy: 5,
  altitude: 0,
  altitudeAccuracy: 0,
  heading: 0,
  headingAccuracy: 0,
  speed: 0,
  speedAccuracy: 0,
);
