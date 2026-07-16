import 'package:flutter/material.dart';
import 'package:flutter_dotenv/flutter_dotenv.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:geolocator/geolocator.dart';
import 'package:integration_test/integration_test.dart';
import 'package:maplibre_gl/maplibre_gl.dart';

import 'package:geo_social/core/location/location_provider.dart';
import 'package:geo_social/features/map/ui/map_screen.dart';

/// A/B harness: mounts the real [MapScreen] against the live backend with GPS
/// pinned to London and drives the camera through the canonical cluster
/// poses, capturing each via the engine. Judged by eye.
///
/// [binding.takeScreenshot] only *records* bytes at call time — delivery to
/// the driver's `onScreenshot` is batched until end-of-test (see
/// `test_driver/integration_test.dart`). That means engine bytes for pose N
/// are frozen when pose N is captured, not when the batch is flushed at the
/// end, so a single run can visit every pose instead of one pose per run.
///
/// The engine capture also lags one composited frame behind the platform
/// view (native map): calling `takeScreenshot` right after a settle delay
/// captures the frame current *before* the settle's last redraw landed. So
/// each pose is captured twice — a throwaway `zwarm_<pose>` shot first
/// (forces the lagging composite to flush) and then the real `<pose>` shot
/// immediately after.
///
/// [POSE] and [RUNDIR] come from --dart-define. POSE=all (the default)
/// drives the full canonical sequence into one run; any other POSE value
/// captures that single pose only (the previous single-pose behaviour, kept
/// as a fallback). GPS is overridden in-code for reproducibility; data is
/// the real `/map` backend, so the clusters are the actual dataset.
void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  const london = LatLng(51.5074, -0.1278);
  const pose = String.fromEnvironment('POSE', defaultValue: 'all');
  final now = DateTime.now();
  final timestamp =
      '${now.year}-${now.month.toString().padLeft(2, '0')}-${now.day.toString().padLeft(2, '0')}_'
      '${now.hour.toString().padLeft(2, '0')}-${now.minute.toString().padLeft(2, '0')}-${now.second.toString().padLeft(2, '0')}';
  // Use it as the default directory name
  final runDir = String.fromEnvironment(
    'RUNDIR',
    defaultValue: 'pitch-clustering_$timestamp',
  );

  const poses = <String, ({double zoom, double tilt, double bearing})>{
    'pitch0': (zoom: 17, tilt: 0, bearing: 0),
    'pitch15': (zoom: 17, tilt: 15, bearing: 0),
    'pitch30': (zoom: 17, tilt: 30, bearing: 0),
    'pitch45': (zoom: 17, tilt: 45, bearing: 0),
    'pitch60': (zoom: 17, tilt: 60, bearing: 0),
    'bearing90': (zoom: 17, tilt: 60, bearing: 90),
    'bearing180': (zoom: 17, tilt: 60, bearing: 180),
    'bearing270': (zoom: 17, tilt: 60, bearing: 270),
  };

  const poseSequence = [
    'pitch0',
    'pitch15',
    'pitch30',
    'pitch45',
    'pitch60',
    'bearing90',
    'bearing180',
    'bearing270',
  ];

  // Uncaptured ease-in: a single big jump from the initial z13.5 straight to
  // z17 aborts the native map, so step the zoom up top-down first.
  const warmups = <({double zoom, double tilt})>[
    (zoom: 15, tilt: 0),
    (zoom: 17, tilt: 0),
  ];

  testWidgets('capture cluster poses ($pose)', (tester) async {
    await dotenv.load(fileName: '.env');

    MapLibreMapController? controller;

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          locationProvider.overrideWith((ref) => Stream.value(_londonPos)),
        ],
        child: MaterialApp(
          home: MapScreen(
            onMapReadyForTest: (c) => controller = c,
            showUserLocation: false,
          ),
        ),
      ),
    );

    // Real-time waits: the native map, its tiles, and the first banded `/map`
    // sweep all land over the network, which fake test time would skip.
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

    Future<void> goToPose(String name) async {
      final p = poses[name]!;
      debugPrint(
        'POSE $name: animating '
        'zoom=${p.zoom} tilt=${p.tilt} bearing=${p.bearing}',
      );
      await tester.runAsync(() async {
        await controller!.animateCamera(
          CameraUpdate.newCameraPosition(
            CameraPosition(
              target: london,
              zoom: p.zoom,
              tilt: p.tilt,
              bearing: p.bearing,
            ),
          ),
        );
        // Plain wait for the animation, on-idle recluster and native redraw.
        // Do NOT poll controller.cameraPosition here — reading it mid-animation
        // aborts the native map on the simulator.
        await Future<void>.delayed(const Duration(seconds: 8));
      });
      await tester.pump();
    }

    if (pose == 'all') {
      for (final name in poseSequence) {
        await goToPose(name);

        // Throwaway: the platform-view capture lags one composited frame,
        // so this shot is expected to still show the previous pose. Taking
        // it flushes that lag before the real capture immediately below.
        debugPrint('POSE $name: requesting warm-up capture');
        await binding.takeScreenshot('$runDir/zwarm_$name');

        debugPrint('POSE $name: requesting capture');
        await binding.takeScreenshot('$runDir/$name');
        debugPrint('POSE $name: capture requested OK');
      }
    } else {
      await goToPose(pose);
      debugPrint('POSE $pose: requesting capture');
      await binding.takeScreenshot('$runDir/$pose');
      debugPrint('POSE $pose: capture requested OK');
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
