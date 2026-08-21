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

/// Generous ceiling on the first settle after mount, and on every driven
/// pose's settle -- tiles and reclusters still land over the network, so
/// none of these can be tight.
const _kSettleTimeout = Duration(seconds: 30);

/// Every driven camera move's ease.
const _kPoseEase = Duration(milliseconds: 500);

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
/// [POSE] and [RUNDIR] come from --dart-define. POSE=all (the default)
/// drives the full canonical sequence into one run; POSE=drill instead warms
/// to a browse pose then drives a drill-in via [MapScreenTestHooks] (real
/// feature taps don't route reliably through the Flutter tester against the
/// engine's own hit-testing); any other POSE value captures that single pose
/// only (single-pose fallback). GPS is
/// overridden in-code for reproducibility; data is the real `/map` backend,
/// so the clusters are the actual dataset.
void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  // The engine texture mounts via the app's own setState after the engine
  // handshake; the default frame policy renders only pumped frames, so
  // app-scheduled ones must be honoured or the map never appears.
  binding.framePolicy = LiveTestWidgetsFlutterBindingFramePolicy.fullyLive;

  const pose = String.fromEnvironment('POSE', defaultValue: 'all');
  // Labels the run by clustering system (e.g. greedy | voronoi) so an A/B's
  // screenshots self-identify without touching the debug HUD — only the
  // folder name changes, the on-map overlay stays identical between passes.
  const style = String.fromEnvironment('STYLE', defaultValue: '');
  // RUNDIR must be read in a const context to pick up --dart-define; a
  // non-const String.fromEnvironment silently ignores it and always takes the
  // default (which is why POSE/STYLE, declared const above, work). The runtime
  // default stamps the clock so it can't be const — hence a separate const
  // override read here, with the timestamped default applied afterwards.
  const rundirOverride = String.fromEnvironment('RUNDIR', defaultValue: '');
  final now = DateTime.now();
  final timestamp =
      '${now.year}-${now.month.toString().padLeft(2, '0')}-${now.day.toString().padLeft(2, '0')}_'
      '${now.hour.toString().padLeft(2, '0')}-${now.minute.toString().padLeft(2, '0')}-${now.second.toString().padLeft(2, '0')}';
  final runDir = rundirOverride.isNotEmpty
      ? rundirOverride
      : (style.isEmpty
            ? 'pitch-clustering_$timestamp'
            : '$style-$pose-$timestamp');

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

  // Climbs the zoom in two steps rather than jumping straight from the
  // initial z13.5 to the sequence's range, giving tiles at each level a
  // chance to load before the first captured pose.
  const warmups = <({double zoom, double tilt})>[
    (zoom: 15, tilt: 0),
    (zoom: 17, tilt: 0),
  ];

  testWidgets('capture cluster poses ($pose)', (tester) async {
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
      await hooks!.nextSettle(timeout: _kSettleTimeout);
      // Captures are judged on content, so the initial banded sweep must
      // have fully landed before the first pose fires.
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
        await hooks!.nextSettle(timeout: _kSettleTimeout);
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
        hooks!.setCamera(
          lat: _londonLat,
          lng: _londonLng,
          zoom: p.zoom,
          pitch: p.tilt,
          // seam: engine bearing is opposite-signed vs the table's compass values.
          bearing: -p.bearing,
          ease: _kPoseEase,
        );
        await hooks!.nextSettle(timeout: _kSettleTimeout);
      });
      await tester.pump();
    }

    if (pose == 'all') {
      for (final name in poseSequence) {
        await goToPose(name);
        debugPrint('POSE $name: requesting capture');
        await binding.takeScreenshot('$runDir/$name');
        debugPrint('POSE $name: capture requested OK');
      }
    } else if (pose == 'drill') {
      // Warm to a browse pose, then drill a spread of clusters across the rank
      // order (see rankSpreadClusters): the top cell seeds first and stays
      // clean, low-ranked cells inherit the bitten crescents, so one run shows
      // the shape degrade from round to gerrymandered. Index 0 is highest rank.
      await goToPose('pitch0');

      final spreadIds = hooks!.rankSpreadSeedIds();
      for (var i = 0; i < spreadIds.length; i++) {
        await tester.runAsync(() async {
          // The first is a fresh drill; the rest transfer the drill root to a
          // sibling ghost — the other spread cells are all in the ghost level.
          if (i == 0) {
            await hooks!.drillIntoCluster(spreadIds[i]);
          } else {
            await hooks!.transferToGhost(spreadIds[i]);
          }
          await hooks!.nextSettle(timeout: _kSettleTimeout);
        });
        await tester.pump();

        // Frame the drill scene at the medium detent so the map (sub-clusters
        // and ghosts) shows above the sheet.
        await tester.runAsync(() async {
          await hooks!.settleToMedium();
          await hooks!.nextSettle(timeout: _kSettleTimeout);
        });
        await tester.pump();

        debugPrint('DRILL rank $i: requesting capture');
        await binding.takeScreenshot('$runDir/drill_$i');
        debugPrint('DRILL rank $i: capture requested OK');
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
