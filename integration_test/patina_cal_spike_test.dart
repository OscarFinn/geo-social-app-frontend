import 'package:flutter/material.dart';
import 'package:flutter_dotenv/flutter_dotenv.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:geolocator/geolocator.dart';
import 'package:integration_test/integration_test.dart';
import 'package:maplibre_gl/maplibre_gl.dart';

import 'package:geo_social/core/location/location_provider.dart';
import 'package:geo_social/features/map/ui/map_screen.dart';
import 'package:geo_social/features/map/ui/patina_spike.dart';

/// Spike harness verifying [PatinaSpike]'s image-source anchoring: for each
/// pose, the bitmap's gridline crossings should sit centred under the
/// engine-drawn green dots at the same coordinates. Judged by eye from the
/// captured screenshots. Throwaway: no assertions, remove with the spike.
void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  const london = LatLng(51.5074, -0.1278);
  // RUNDIR must be read in a const context to pick up --dart-define; a
  // non-const String.fromEnvironment silently ignores it and always takes the
  // default. The runtime default stamps the clock so it can't be const —
  // hence a separate const override read here, with the timestamped default
  // applied afterwards.
  const rundirOverride = String.fromEnvironment('RUNDIR', defaultValue: '');
  final now = DateTime.now();
  final timestamp =
      '${now.year}-${now.month.toString().padLeft(2, '0')}-${now.day.toString().padLeft(2, '0')}_'
      '${now.hour.toString().padLeft(2, '0')}-${now.minute.toString().padLeft(2, '0')}-${now.second.toString().padLeft(2, '0')}';
  final runDir = rundirOverride.isNotEmpty
      ? rundirOverride
      : 'patina-cal_$timestamp';

  const poses = <String, ({double zoom, double tilt, double bearing})>{
    'cal_pitch0': (zoom: 17, tilt: 0, bearing: 0),
    'cal_pitch45': (zoom: 17, tilt: 45, bearing: 0),
    'cal_bearing90': (zoom: 17, tilt: 45, bearing: 90),
    'cal_zoom15': (zoom: 15, tilt: 0, bearing: 0),
  };

  const poseSequence = [
    'cal_pitch0',
    'cal_pitch45',
    'cal_bearing90',
    'cal_zoom15',
  ];

  // Uncaptured ease-in: a single big jump from the initial z13.5 straight to
  // z17 aborts the native map, so step the zoom up top-down first.
  const warmups = <({double zoom, double tilt})>[
    (zoom: 15, tilt: 0),
    (zoom: 17, tilt: 0),
  ];

  testWidgets('calibrate patina spike anchoring', (tester) async {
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

    final spike = PatinaSpike(controller!);
    await tester.runAsync(() async {
      await spike.enable();
      await Future<void>.delayed(const Duration(seconds: 3));
    });
    await tester.pump();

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
        // Plain wait for the animation and native redraw. Do NOT poll
        // controller.cameraPosition here — reading it mid-animation aborts
        // the native map on the simulator.
        await Future<void>.delayed(const Duration(seconds: 8));
      });
      await tester.pump();

      await tester.runAsync(() async {
        await spike.onCameraIdle();
        // Settle wait for updateImageSource's upload/redraw, mirroring the
        // app's own on-idle settle hook.
        await Future<void>.delayed(const Duration(seconds: 3));
      });
      await tester.pump();
    }

    for (final name in poseSequence) {
      await goToPose(name);

      // Throwaway: the platform-view capture lags one composited frame, so
      // this shot is expected to still show the previous pose. Taking it
      // flushes that lag before the real capture immediately below.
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
