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

/// Spike-throwaway harness for the production patina pipeline: mounts the
/// real [MapScreen] with the overlay pre-enabled, lets real far cells and
/// camera settles drive [patinaOverlayProvider], and captures poses for the
/// by-eye check that crust, gated strata, and seed palette render over the
/// live London dataset. Remove with the spike harnesses.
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
      : 'patina-pipe_$timestamp';

  const poses = <String, ({double zoom, double tilt, double bearing})>{
    'pat_z15': (zoom: 15, tilt: 0, bearing: 0),
    'pat_z16_pitch45': (zoom: 16, tilt: 45, bearing: 0),
    'pat_z17': (zoom: 17, tilt: 0, bearing: 0),
  };

  const poseSequence = ['pat_z15', 'pat_z16_pitch45', 'pat_z17'];

  // Uncaptured ease-in: a single big jump from the initial z13.5 straight to
  // z17 aborts the native map, so step the zoom up top-down first.
  const warmups = <({double zoom, double tilt})>[
    (zoom: 15, tilt: 0),
    (zoom: 16, tilt: 0),
  ];

  testWidgets('patina overlay pipeline renders real far cells', (
    tester,
  ) async {
    await dotenv.load(fileName: '.env');

    MapLibreMapController? controller;

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          locationProvider.overrideWith((ref) => Stream.value(_londonPos)),
          patinaOverlayEnabledProvider.overrideWith(_AlwaysOnNotifier.new),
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

    for (final name in poseSequence) {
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
        // the native map on the simulator. The wait also covers the settle
        // pipeline: map_screen forwards the idle pose to the provider, and
        // the composed frame lands via updateImageSource.
        await Future<void>.delayed(const Duration(seconds: 10));
      });
      await tester.pump();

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

/// Pre-enables the overlay so the pipeline runs without tapping the debug
/// toggle (real feature taps don't route reliably through the platform
/// view).
class _AlwaysOnNotifier extends PatinaOverlayEnabledNotifier {
  @override
  bool build() => true;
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
