import 'package:flutter/material.dart';
import 'package:flutter_dotenv/flutter_dotenv.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:geolocator/geolocator.dart';
import 'package:integration_test/integration_test.dart';

import 'package:geo_social/core/location/location_provider.dart';
import 'package:geo_social/features/map/ui/map_screen/map_screen.dart';
import 'package:geo_social/features/map/ui/map_screen/test_hooks.dart';

const _londonLat = 51.5074;
const _londonLng = -0.1278;

/// Generous ceiling on the first settle after mount -- tiles and the first
/// banded `/map` sweep still land over the network, so this can't be tight.
const _kReadyTimeout = Duration(seconds: 30);

/// Every driven camera move's ease.
const _kPoseEase = Duration(milliseconds: 500);

/// Production screenshot harness for the patina pipeline: mounts the real
/// [MapScreen] (the overlay is on by default), lets real far cells and
/// camera settles drive it, and captures poses for the by-eye check that
/// crust, gated strata, and seed palette render over the live London
/// dataset.
void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  // The engine texture mounts via the app's own setState after the engine
  // handshake; the default frame policy renders only pumped frames, so
  // app-scheduled ones must be honoured or the map never appears.
  binding.framePolicy = LiveTestWidgetsFlutterBindingFramePolicy.fullyLive;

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

  // Climbs the zoom in two steps rather than jumping straight from the
  // initial z13.5 to the sequence's range, giving tiles at each level a
  // chance to load before the first captured pose.
  const warmups = <({double zoom, double tilt})>[
    (zoom: 15, tilt: 0),
    (zoom: 16, tilt: 0),
  ];

  testWidgets('patina overlay pipeline renders real far cells', (tester) async {
    await dotenv.load(fileName: '.env');

    MapScreenTestHooks? hooks;

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          locationProvider.overrideWith((ref) => Stream.value(_londonPos)),
        ],
        child: MaterialApp(
          home: MapScreen(
            onTestHooksReady: (h) => hooks = h,
            showUserLocation: false,
          ),
        ),
      ),
    );

    await tester.runAsync(() async {
      while (hooks == null) {
        await Future<void>.delayed(const Duration(milliseconds: 200));
      }
      await hooks!.nextSettle(timeout: _kReadyTimeout);
      // The patina strata render from the sweep's far cells, so the initial
      // banded sweep must have fully landed before the first capture.
      await hooks!.waitForInitialMapLoad();
    });
    await tester.pump();

    for (final w in warmups) {
      await tester.runAsync(() async {
        hooks!.setCamera(
          lat: _londonLat,
          lng: _londonLng,
          zoom: w.zoom,
          pitch: w.tilt,
          ease: _kPoseEase,
        );
        await hooks!.nextSettle(timeout: _kReadyTimeout);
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
        hooks!.setCamera(
          lat: _londonLat,
          lng: _londonLng,
          zoom: p.zoom,
          pitch: p.tilt,
          bearing: p.bearing,
          ease: _kPoseEase,
        );
        await hooks!.nextSettle(timeout: _kReadyTimeout);
      });
      await tester.pump();

      debugPrint('POSE $name: requesting capture');
      await binding.takeScreenshot('$runDir/$name');
      debugPrint('POSE $name: capture requested OK');
    }
  });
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
