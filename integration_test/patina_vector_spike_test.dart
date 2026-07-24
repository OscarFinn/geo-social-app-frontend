/// Vector patina spike (docs/patina-encode-perf-plan.md, "Vector patina
/// spike — ratified 2026-07-24"): mounts the real [MapScreen] at a fixed
/// worst-case pose, synthesises a crusted H3 cover over the settled view
/// quad, and runs the fetch/decode/clip/colour/publish pipeline
/// (`integration_test/support/vector_spike_pipeline.dart`) instead of the
/// bitmap compositor, answering whether the vector path can hit the
/// baseline's span budget on device. One arm per process, selected by
/// `--dart-define=SPIKE_ARM=cold|recolour|steady|baseline` (plus `RUNDIR`
/// for screenshot naming, unused by this rig beyond that convention).
///
/// Throwaway: no assertions, nothing here or in `support/` lands in `lib/`.
library;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter_dotenv/flutter_dotenv.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:geolocator/geolocator.dart';
import 'package:integration_test/integration_test.dart';
import 'package:maplibre_gl/maplibre_gl.dart';

import 'package:geo_social/core/engines/map_render/view_quad.dart';
import 'package:geo_social/core/engines/patina_render/oklch.dart';
import 'package:geo_social/core/location/location_provider.dart';
import 'package:geo_social/features/map/patina_overlay_provider.dart';
import 'package:geo_social/features/map/patina_style_palette.dart';
import 'package:geo_social/features/map/ui/map_screen.dart';

import '../test/support/frame_stats.dart';
import 'support/vector_spike_cells.dart';
import 'support/vector_spike_pipeline.dart';

const _london = LatLng(51.5074, -0.1278);
const _pose = CameraPosition(
  target: _london,
  zoom: kSpikePoseZoom,
  tilt: 60,
  bearing: 45,
);

/// z14.5 — maximal cells in view per the ratified pose, and coincidentally
/// the app's own [kInitialZoom], so no zoom warm-up climb is needed: only
/// tilt/bearing change from the app's boot camera.
const double kSpikePoseZoom = 14.5;

void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  // _FrameDriver's ticker only advances on an honoured engine frame — see
  // its own doc.
  binding.framePolicy = LiveTestWidgetsFlutterBindingFramePolicy.fullyLive;

  const arm = String.fromEnvironment('SPIKE_ARM', defaultValue: 'cold');
  const rundirOverride = String.fromEnvironment('RUNDIR', defaultValue: '');
  final now = DateTime.now();
  final timestamp =
      '${now.year}-${now.month.toString().padLeft(2, '0')}-${now.day.toString().padLeft(2, '0')}_'
      '${now.hour.toString().padLeft(2, '0')}-${now.minute.toString().padLeft(2, '0')}-${now.second.toString().padLeft(2, '0')}';
  final runDir = rundirOverride.isNotEmpty ? rundirOverride : 'vector-spike_$timestamp';

  testWidgets('patina vector spike ($arm)', (tester) async {
    await dotenv.load(fileName: '.env');
    debugPrint('[PATINA-SPIKE] run=$runDir arm=$arm');

    final container = ProviderContainer(
      overrides: [locationProvider.overrideWith((ref) => Stream.value(_londonPos))],
    );
    addTearDown(container.dispose);
    // The baseline arm is the only one that wants the real bitmap pipeline
    // live; every other arm bypasses it so nothing composes/encodes/uploads
    // while the vector path is being measured.
    if (arm != 'baseline') {
      container.read(patinaOverlayEnabledProvider.notifier).set(false);
    }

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
              MapScreen(onMapReadyForTest: (c) => controller = c, showUserLocation: false),
              const Positioned(left: 0, top: 0, child: _FrameDriver()),
            ],
          ),
        ),
      ),
    );

    await tester.runAsync(() async {
      while (controller == null) {
        await Future<void>.delayed(const Duration(milliseconds: 200));
      }
      await Future<void>.delayed(const Duration(seconds: 8));
    });
    await tester.pump();

    // No zoom warm-up climb — kSpikePoseZoom equals the boot camera's own
    // zoom (see its doc), so only tilt/bearing change here.
    debugPrint(
      '[PATINA-SPIKE] settling pose zoom=${_pose.zoom} tilt=${_pose.tilt} '
      'bearing=${_pose.bearing}',
    );
    final settleFrameStart = frameTimings.length;
    await tester.runAsync(() async {
      await controller!.animateCamera(CameraUpdate.newCameraPosition(_pose));
      await Future<void>.delayed(const Duration(seconds: 10));
    });
    await tester.pump();

    final viewportSize = MediaQuery.of(tester.element(find.byType(MapScreen))).size;
    final devicePixelRatio =
        MediaQuery.of(tester.element(find.byType(MapScreen))).devicePixelRatio;

    switch (arm) {
      case 'cold':
        await _runCold(
          tester: tester,
          container: container,
          controller: controller!,
          viewportSize: viewportSize,
          devicePixelRatio: devicePixelRatio,
          frameTimings: frameTimings,
        );
      case 'recolour':
        await _runRecolour(
          tester: tester,
          container: container,
          controller: controller!,
          viewportSize: viewportSize,
          devicePixelRatio: devicePixelRatio,
          frameTimings: frameTimings,
        );
      case 'steady':
        await _runSteady(
          tester: tester,
          container: container,
          controller: controller!,
          viewportSize: viewportSize,
          devicePixelRatio: devicePixelRatio,
          frameTimings: frameTimings,
        );
      case 'baseline':
        await _runBaseline(frameTimings: frameTimings, settleFrameStart: settleFrameStart);
      default:
        throw ArgumentError('Unknown SPIKE_ARM=$arm');
    }
  });
}

// ── Per-cell/context setup, shared by cold/recolour/steady ─────────────

class _SpikeContext {
  const _SpikeContext({
    required this.cells,
    required this.quad,
    required this.fit,
    required this.originals,
    required this.referenceHueDeg,
    required this.roadWidths,
  });
  final List<SpikeCell> cells;
  final List<GroundPoint> quad;
  final GroundToScreen fit;
  final Map<String, Color> originals;
  final double referenceHueDeg;
  final Map<String, double> roadWidths;
}

Future<_SpikeContext> _buildSpikeContext({
  required WidgetTester tester,
  required ProviderContainer container,
  required MapLibreMapController controller,
  required Size viewportSize,
  required double devicePixelRatio,
}) async {
  late final _SpikeContext ctx;
  await tester.runAsync(() async {
    final originals = await container.read(patinaStylePaletteProvider.future);
    final referenceHueDeg = srgbToOklch(originals['background']!).h;
    final region = await controller.getVisibleRegion();
    final pairs = await capturePatinaCornerPairs(
      controller,
      region,
      viewportSize,
      devicePixelRatio,
      platform: defaultTargetPlatform,
    );
    final fit = GroundToScreen.fromPairs(pairs);
    if (fit == null) {
      throw StateError('patina vector spike: degenerate corner fit — cannot build a view quad.');
    }
    final quad = cornerPairsToQuad(pairs);
    final cells = synthesizeCrustedCells(quad);
    debugPrint('[PATINA-SPIKE] cells=${cells.length} quad synthesised');
    ctx = _SpikeContext(
      cells: cells,
      quad: quad,
      fit: fit,
      originals: originals,
      referenceHueDeg: referenceHueDeg,
      roadWidths: roadWidthPxByClass(),
    );
  });
  await tester.pump();
  return ctx;
}

// ── Publish (fetch -> decode -> clip -> colour -> channel) ─────────────

class _Published {
  const _Published({
    required this.geometry,
    required this.colour,
    required this.fetchMs,
    required this.channelMs,
    required this.backgroundRings,
  });
  final SpikeClippedGeometry geometry;
  final SpikeColourResult colour;
  final int fetchMs;
  final int channelMs;
  final Map<String, Float64List> backgroundRings;
}

Future<_Published> _publishInitial({
  required WidgetTester tester,
  required ProviderContainer container,
  required MapLibreMapController controller,
  required _SpikeContext ctx,
}) async {
  final tiles = zoomTilesForQuad(ctx.quad, ctx.fit, kSpikeDataTileZoom);
  late final List<Uint8List> bytesList;
  late final int fetchMs;
  await tester.runAsync(() async {
    final fetcher = container.read(patinaTileFetcherProvider);
    final apiKey = dotenv.env['MAPTILER_API_KEY']!;
    final fetchWatch = Stopwatch()..start();
    bytesList = await Future.wait([
      for (final t in tiles) fetcher.tileBytes(kSpikeDataTileZoom, t.x, t.y, apiKey: apiKey),
    ]);
    fetchWatch.stop();
    fetchMs = fetchWatch.elapsedMilliseconds;
  });
  await tester.pump();

  final backgroundRings = {
    for (final cell in ctx.cells) cell.cellId: cellBoundaryFlat(cell),
  };

  // computeClippedGeometryIsolated/colourAndAssembleIsolated wrap
  // Isolate.run themselves in a minimal-scope top-level function — see
  // their doc: a closure written inline in this function would share a
  // compiler-allocated capture context with the runAsync callbacks above
  // (which close over controller/container/tester), and Isolate.run's
  // sendability check walks that whole shared context.
  final clipInput = SpikeClipInput(
    tiles: [
      for (var i = 0; i < tiles.length; i++)
        SpikeTileBytes(x: tiles[i].x, y: tiles[i].y, bytes: bytesList[i]),
    ],
    tileZoom: kSpikeDataTileZoom,
    cellBoundaries: backgroundRings,
  );
  final geometry = await computeClippedGeometryIsolated(clipInput);

  final colourInput = SpikeColourInput(
    clipped: geometry,
    cellPatinaById: {for (final c in ctx.cells) c.cellId: c.patina},
    cellBackgroundRingById: backgroundRings,
    originals: ctx.originals,
    referenceHueDeg: ctx.referenceHueDeg,
    roadWidthPxByClass: ctx.roadWidths,
  );
  final colour = await colourAndAssembleIsolated(colourInput);

  late final int channelMs;
  await tester.runAsync(() async {
    channelMs = await publishSpikeSourcesInitial(
      controller,
      groundFc: colour.groundFc,
      buildingFc: colour.buildingFc,
      roadFc: colour.roadFc,
    );
  });
  await tester.pump();

  return _Published(
    geometry: geometry,
    colour: colour,
    fetchMs: fetchMs,
    channelMs: channelMs,
    backgroundRings: backgroundRings,
  );
}

({int over16ms, int over32ms}) _jankSince(List<FrameTiming> all, int startIndex) {
  if (startIndex >= all.length) return (over16ms: 0, over32ms: 0);
  final spans = [
    for (final f in all.sublist(startIndex)) f.totalSpan.inMicroseconds / 1000.0,
  ];
  if (spans.isEmpty) return (over16ms: 0, over32ms: 0);
  return jankCounts(spans);
}

// ── Arms ─────────────────────────────────────────────────────────────

Future<void> _runCold({
  required WidgetTester tester,
  required ProviderContainer container,
  required MapLibreMapController controller,
  required Size viewportSize,
  required double devicePixelRatio,
  required List<FrameTiming> frameTimings,
}) async {
  final ctx = await _buildSpikeContext(
    tester: tester,
    container: container,
    controller: controller,
    viewportSize: viewportSize,
    devicePixelRatio: devicePixelRatio,
  );
  final frameStart = frameTimings.length;
  final published = await _publishInitial(
    tester: tester,
    container: container,
    controller: controller,
    ctx: ctx,
  );
  final jank = _jankSince(frameTimings, frameStart);
  printSpikeSpan(
    arm: 'cold',
    fetchMs: published.fetchMs,
    decodeMs: published.geometry.decodeMs,
    clipMs: published.geometry.clipMs,
    colourMs: published.colour.colourMs,
    jsonMs: published.colour.jsonMs,
    channelMs: published.channelMs,
    cells: ctx.cells.length,
    features: published.colour.featureCount,
    bytes: published.colour.totalBytes,
    over16ms: jank.over16ms,
    over32ms: jank.over32ms,
  );
}

Future<void> _runRecolour({
  required WidgetTester tester,
  required ProviderContainer container,
  required MapLibreMapController controller,
  required Size viewportSize,
  required double devicePixelRatio,
  required List<FrameTiming> frameTimings,
}) async {
  final ctx = await _buildSpikeContext(
    tester: tester,
    container: container,
    controller: controller,
    viewportSize: viewportSize,
    devicePixelRatio: devicePixelRatio,
  );

  final initialFrameStart = frameTimings.length;
  final published = await _publishInitial(
    tester: tester,
    container: container,
    controller: controller,
    ctx: ctx,
  );
  final initialJank = _jankSince(frameTimings, initialFrameStart);
  printSpikeSpan(
    arm: 'recolour-initial',
    fetchMs: published.fetchMs,
    decodeMs: published.geometry.decodeMs,
    clipMs: published.geometry.clipMs,
    colourMs: published.colour.colourMs,
    jsonMs: published.colour.jsonMs,
    channelMs: published.channelMs,
    cells: ctx.cells.length,
    features: published.colour.featureCount,
    bytes: published.colour.totalBytes,
    over16ms: initialJank.over16ms,
    over32ms: initialJank.over32ms,
  );

  // The republish itself: identical clipped geometry, freshly shifted
  // strengths — the server-response worst case, so fetch/decode/clip are
  // legitimately zero here rather than omitted.
  final shifted = reshuffledStrengths(ctx.cells);
  final frameStart = frameTimings.length;
  final colourInput = SpikeColourInput(
    clipped: published.geometry,
    cellPatinaById: {for (final c in shifted) c.cellId: c.patina},
    cellBackgroundRingById: published.backgroundRings,
    originals: ctx.originals,
    referenceHueDeg: ctx.referenceHueDeg,
    roadWidthPxByClass: ctx.roadWidths,
  );
  final recoloured = await colourAndAssembleIsolated(colourInput);

  late final int channelMs;
  await tester.runAsync(() async {
    channelMs = await republishSpikeSources(
      controller,
      groundFc: recoloured.groundFc,
      buildingFc: recoloured.buildingFc,
      roadFc: recoloured.roadFc,
    );
  });
  await tester.pump();
  final jank = _jankSince(frameTimings, frameStart);

  printSpikeSpan(
    arm: 'recolour',
    fetchMs: 0,
    decodeMs: 0,
    clipMs: 0,
    colourMs: recoloured.colourMs,
    jsonMs: recoloured.jsonMs,
    channelMs: channelMs,
    cells: ctx.cells.length,
    features: recoloured.featureCount,
    bytes: recoloured.totalBytes,
    over16ms: jank.over16ms,
    over32ms: jank.over32ms,
  );
}

/// Small pose wobble around [_pose] — pan/zoom/bearing, not a scripted
/// route — run identically bare and overlay-live so the two frame-stat
/// windows are otherwise comparable. Returns to [_pose] so both sweeps
/// start and end at the same camera state.
const _kSteadySweepSteps = <({double zoom, double tilt, double bearing})>[
  (zoom: 14.5, tilt: 60, bearing: 90),
  (zoom: 15.0, tilt: 55, bearing: 60),
  (zoom: 14.5, tilt: 60, bearing: 45),
  (zoom: 14.0, tilt: 50, bearing: 20),
  (zoom: 14.5, tilt: 60, bearing: 45),
];

Future<void> _runSteady({
  required WidgetTester tester,
  required ProviderContainer container,
  required MapLibreMapController controller,
  required Size viewportSize,
  required double devicePixelRatio,
  required List<FrameTiming> frameTimings,
}) async {
  final ctx = await _buildSpikeContext(
    tester: tester,
    container: container,
    controller: controller,
    viewportSize: viewportSize,
    devicePixelRatio: devicePixelRatio,
  );

  Future<void> sweep(String phase) async {
    final start = frameTimings.length;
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
    final jank = _jankSince(frameTimings, start);
    debugPrint(
      '[PATINA-SPIKE] arm=steady phase=$phase frames=${frameTimings.length - start} '
      'over16ms=${jank.over16ms} over32ms=${jank.over32ms}',
    );
  }

  await sweep('bare');

  final published = await _publishInitial(
    tester: tester,
    container: container,
    controller: controller,
    ctx: ctx,
  );
  printSpikeSpan(
    arm: 'steady-publish',
    fetchMs: published.fetchMs,
    decodeMs: published.geometry.decodeMs,
    clipMs: published.geometry.clipMs,
    colourMs: published.colour.colourMs,
    jsonMs: published.colour.jsonMs,
    channelMs: published.channelMs,
    cells: ctx.cells.length,
    features: published.colour.featureCount,
    bytes: published.colour.totalBytes,
    over16ms: 0,
    over32ms: 0,
  );

  await sweep('overlay');
}

/// Bitmap pipeline at the identical pose: `patinaOverlayEnabledProvider`
/// stays at its default (on), so `map_screen.dart`'s own settle handler has
/// already driven a real compose/publish by the time this runs, printing
/// its own `[PATINA] tile=` spans. This only adds the frame-stat window
/// around that settle for comparison against the vector arms.
Future<void> _runBaseline({
  required List<FrameTiming> frameTimings,
  required int settleFrameStart,
}) async {
  final jank = _jankSince(frameTimings, settleFrameStart);
  debugPrint(
    '[PATINA-SPIKE] arm=baseline frames=${frameTimings.length - settleFrameStart} '
    'over16ms=${jank.over16ms} over32ms=${jank.over32ms}',
  );
}

/// Forces the engine to attempt a frame every vsync so `addTimingsCallback`
/// can see UI-thread stalls even while the screen is otherwise a static
/// platform view — same technique and rationale as `cluster_perf_test.dart`'s
/// own `_FrameDriver`, duplicated here since that one's private to its file.
class _FrameDriver extends StatefulWidget {
  const _FrameDriver();

  @override
  State<_FrameDriver> createState() => _FrameDriverState();
}

class _FrameDriverState extends State<_FrameDriver> with SingleTickerProviderStateMixin {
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
