import 'package:flutter/material.dart';
import 'package:flutter_dotenv/flutter_dotenv.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:geolocator/geolocator.dart';
import 'package:integration_test/integration_test.dart';
import 'package:maplibre_gl/maplibre_gl.dart';

import 'package:geo_social/core/location/location_provider.dart';
import 'package:geo_social/features/map/patina_overlay_provider.dart';
import 'package:geo_social/features/map/ui/map_screen.dart';

/// A/B harness for the true-quad LoD cover (docs/patina-encode-perf-plan.md
/// item 0): mounts the real [MapScreen] with [patinaOverlayProvider]
/// overridden to fixed tunables from `--dart-define`s, then steps through
/// the waste-case poses so each settle's `[PATINA] need` summary — printed
/// by the provider itself, unchanged by this harness — reports this run's
/// config's tile-count win on stdout. `PATINA_QUAD=off` is the control arm:
/// the same poses through the axis-aligned bbox coverage, in the
/// same build. Screenshots are the quality side of the same run — sharpness
/// at the LoD boundary is judged by eye, not measured here.
void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  const london = LatLng(51.5074, -0.1278);

  // Every dart-define below must stay in a const context to actually pick
  // it up — a non-const read silently falls back to its default regardless
  // of what --dart-define passed (see the pipeline harness's own RUNDIR
  // note). double.fromEnvironment doesn't exist, hence T arriving as an int.
  const lodSplitThresholdPxInt = int.fromEnvironment(
    'PATINA_LOD_T',
    defaultValue: 1024,
  );
  const maxLodDrop = int.fromEnvironment('PATINA_LOD_DROP', defaultValue: 1);
  // Lowering this below production's floor makes the whole view serve
  // coarse — a smoke test that the LoD swap is visibly real, not a tuning
  // arm. Each zoom below the data zoom (14) quadruples MVT fetches per
  // compose, so 12 (16 fetches) is the practical floor.
  const minComposeZoom = int.fromEnvironment(
    'PATINA_MIN_ZC',
    defaultValue: kDefaultPatinaMinComposeZoom,
  );
  const quadMode = String.fromEnvironment('PATINA_QUAD', defaultValue: 'on');
  const rundirOverride = String.fromEnvironment('RUNDIR', defaultValue: '');

  final now = DateTime.now();
  final timestamp =
      '${now.year}-${now.month.toString().padLeft(2, '0')}-${now.day.toString().padLeft(2, '0')}_'
      '${now.hour.toString().padLeft(2, '0')}-${now.minute.toString().padLeft(2, '0')}-${now.second.toString().padLeft(2, '0')}';
  final runDir = rundirOverride.isNotEmpty
      ? rundirOverride
      : 'patina-lod-ab_$timestamp';

  const zoom = 16.5;
  const poses = <String, ({double tilt, double bearing})>{
    'pitch0_b0': (tilt: 0, bearing: 0),
    'pitch45_b0': (tilt: 45, bearing: 0),
    'pitch60_b0': (tilt: 60, bearing: 0),
    'pitch0_b45': (tilt: 0, bearing: 45),
    'pitch60_b45': (tilt: 60, bearing: 45),
    'pitch60_b338': (tilt: 60, bearing: 338),
  };
  const poseSequence = [
    'pitch0_b0',
    'pitch45_b0',
    'pitch60_b0',
    'pitch0_b45',
    'pitch60_b45',
    'pitch60_b338',
  ];

  // Uncaptured ease-in: a single big jump from the initial z13.5 straight to
  // z16.5 aborts the native map, so step the zoom up top-down first.
  const warmups = <({double zoom, double tilt})>[
    (zoom: 15, tilt: 0),
    (zoom: 16, tilt: 0),
  ];

  testWidgets('patina LoD A/B: quad=$quadMode T=$lodSplitThresholdPxInt '
      'drop=$maxLodDrop', (tester) async {
    await dotenv.load(fileName: '.env');

    MapLibreMapController? controller;

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          locationProvider.overrideWith((ref) => Stream.value(_londonPos)),
          patinaOverlayProvider.overrideWith(
            () => PatinaOverlayNotifier(
              maxLodDrop: maxLodDrop,
              splitThresholdPx: lodSplitThresholdPxInt.toDouble(),
              minComposeZoom: minComposeZoom,
              forceAxisAlignedCoverage: quadMode == 'off',
            ),
          ),
        ],
        child: MaterialApp(
          home: MapScreen(
            onMapReadyForTest: (c) => controller = c,
            showUserLocation: false,
          ),
        ),
      ),
    );

    // Real-time waits: the native map, its tiles, and the first banded
    // `/map` sweep all land over the network, which fake test time skips.
    await tester.runAsync(() async {
      while (controller == null) {
        await Future<void>.delayed(const Duration(milliseconds: 200));
      }
      await Future<void>.delayed(const Duration(seconds: 8));
    });
    await tester.pump();

    for (final w in warmups) {
      await tester.runAsync(() async {
        await controller!.animateCamera(
          CameraUpdate.newCameraPosition(
            CameraPosition(target: london, zoom: w.zoom, tilt: w.tilt),
          ),
        );
        await Future<void>.delayed(const Duration(seconds: 3));
      });
      await tester.pump();
    }

    for (final name in poseSequence) {
      final p = poses[name]!;
      debugPrint(
        'POSE $name: animating '
        'zoom=$zoom tilt=${p.tilt} bearing=${p.bearing}',
      );
      await tester.runAsync(() async {
        await controller!.animateCamera(
          CameraUpdate.newCameraPosition(
            CameraPosition(
              target: london,
              zoom: zoom,
              tilt: p.tilt,
              bearing: p.bearing,
            ),
          ),
        );
        // Plain wait for the animation and native redraw, covering the
        // settle pipeline too — map_screen forwards the idle pose to the
        // provider, whose `[PATINA] need` line lands on stdout from here.
        await Future<void>.delayed(const Duration(seconds: 10));
      });
      await tester.pump();

      // Throwaway: the platform-view capture lags one composited frame,
      // so this shot is expected to still show the previous pose. Taking
      // it flushes that lag before the real capture immediately below.
      debugPrint('POSE $name: requesting warm-up capture');
      await binding.takeScreenshot('$runDir/zwarm_$name');

      debugPrint('POSE $name: requesting capture');
      await binding.takeScreenshot('$runDir/$name');
      debugPrint('POSE $name: capture requested OK');
    }
  });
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
