/// Connector renderer probes (`docs/connector-probe-spec.md`): puts a known
/// quantity on screen at a grid of ground anchors and prints what
/// `CameraProjection` predicts for each one, so a screenshot can be checked
/// against the prediction instead of reasoned about. Rides
/// `screenshot_spike_test.dart`'s host, pose, and capture workflow — no
/// production wiring, one pose and one probe family per run.
///
/// Probe selection is `--dart-define=CONNECTOR_PROBE=ratio|translate|anchor`
/// (default `ratio`). `RUNDIR` overrides the screenshot folder the same way
/// it does there; must be read in a const context to pick up the
/// `--dart-define`.
///
/// Prints one `PROBE_DATA <json>` line per anchor plus a header line —
/// `tool/connector_probe_analysis.py` turns a run's `--png`/`--log` pair into
/// a measured/expected/delta table.
library;

import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_dotenv/flutter_dotenv.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:geolocator/geolocator.dart';
import 'package:integration_test/integration_test.dart';
import 'package:maplibre_gl/maplibre_gl.dart';

import 'package:geo_social/core/engines/map_render/camera_projection.dart';
import 'package:geo_social/core/location/location_provider.dart';
import 'package:geo_social/features/map/ui/map_screen.dart';

import 'support/connector_probe_images.dart';

const _london = LatLng(51.5074, -0.1278);

/// The rig's standard zoom — `screenshot_spike_test.dart`'s own canonical
/// poses all use it. A follow-up run at bearing 135 only changes
/// [_kPoseBearing].
const double _kRigZoom = 17;
const double _kPoseTilt = 55;
const double _kPoseBearing = 0;

/// Anchor row positions, shared by every probe — fractions of viewport
/// height.
const List<double> _kRowYFractions = [0.25, 0.45, 0.65, 0.85];

/// Anchor column positions, per probe — fractions of viewport width. Depth
/// varies with x as well as y under tilt and connectors live at the screen
/// edges, so every probe samples off-centre columns instead of one centre
/// line.
const Map<String, List<double>> _kColumnXFractionsByProbe = {
  'ratio': [0.28, 0.72],
  'translate': [0.2, 0.5, 0.8],
  'anchor': [0.3, 0.7],
};

void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  const probe = String.fromEnvironment(
    'CONNECTOR_PROBE',
    defaultValue: 'ratio',
  );
  const rundirOverride = String.fromEnvironment('RUNDIR', defaultValue: '');
  // Android's takeScreenshot cannot see the platform view the probe layers
  // render in, so a non-zero hold keeps the settled frame on screen while
  // the host captures it itself (adb exec-out screencap) instead.
  const holdSeconds = int.fromEnvironment(
    'PROBE_HOLD_SECONDS',
    defaultValue: 0,
  );
  final now = DateTime.now();
  final timestamp =
      '${now.year}-${now.month.toString().padLeft(2, '0')}-${now.day.toString().padLeft(2, '0')}_'
      '${now.hour.toString().padLeft(2, '0')}-${now.minute.toString().padLeft(2, '0')}-${now.second.toString().padLeft(2, '0')}';
  final runDir = rundirOverride.isNotEmpty
      ? rundirOverride
      : 'connector-probe_${probe}_$timestamp';

  // Uncaptured ease-in, matching screenshot_spike_test.dart: a single big
  // jump from the initial zoom straight to the rig's standard zoom aborts
  // the native map, so step it up top-down first.
  const warmups = <({double zoom, double tilt})>[
    (zoom: 15, tilt: 0),
    (zoom: _kRigZoom, tilt: 0),
  ];

  testWidgets('connector probe ($probe)', (tester) async {
    await dotenv.load(fileName: '.env');

    final columnFractions = _kColumnXFractionsByProbe[probe];
    if (columnFractions == null) {
      throw ArgumentError('Unknown CONNECTOR_PROBE=$probe');
    }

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
            CameraPosition(target: _london, zoom: w.zoom, tilt: w.tilt),
          ),
        );
        await Future<void>.delayed(const Duration(seconds: 3));
      });
      await tester.pump();
    }

    debugPrint(
      'CONNECTOR_PROBE $probe: settling pose zoom=$_kRigZoom '
      'tilt=$_kPoseTilt bearing=$_kPoseBearing',
    );
    await tester.runAsync(() async {
      await controller!.animateCamera(
        CameraUpdate.newCameraPosition(
          const CameraPosition(
            target: _london,
            zoom: _kRigZoom,
            tilt: _kPoseTilt,
            bearing: _kPoseBearing,
          ),
        ),
      );
      // Plain wait for the animation and native redraw — see
      // screenshot_spike_test.dart's goToPose on why this doesn't poll
      // controller.cameraPosition mid-animation.
      await Future<void>.delayed(const Duration(seconds: 8));
    });
    await tester.pump();

    final mediaQuery = MediaQuery.of(tester.element(find.byType(MapScreen)));
    final viewportSize = mediaQuery.size;
    final devicePixelRatio = mediaQuery.devicePixelRatio;

    // The commanded pose is a request, not a guarantee: animateCamera may
    // not have converged on it within the fixed delay, so the projection is
    // built from the controller's own tracked position — the same read
    // map_screen's _onCameraIdle does. Null (no camera callback yet) falls
    // back to the commanded constants.
    final settledPose = controller!.cameraPosition;
    final poseTarget = settledPose?.target ?? _london;
    final poseZoom = settledPose?.zoom ?? _kRigZoom;
    final poseTilt = settledPose?.tilt ?? _kPoseTilt;
    final poseBearing = settledPose?.bearing ?? _kPoseBearing;
    debugPrint(
      'CONNECTOR_PROBE $probe: commanded zoom=$_kRigZoom tilt=$_kPoseTilt '
      'bearing=$_kPoseBearing vs settled zoom=$poseZoom tilt=$poseTilt '
      'bearing=$poseBearing',
    );

    // No panel is ever pushed in this run, so panelStackProvider never
    // changes from its initial empty state — the ref.listen in map_screen
    // that would apply a non-zero top inset never fires, and content insets
    // stay at their zero default. This projection can therefore skip insets
    // entirely and still match the live camera exactly.
    final projection = CameraProjection(
      targetLat: poseTarget.latitude,
      targetLng: poseTarget.longitude,
      zoom: poseZoom,
      bearingDegrees: poseBearing,
      tiltDegrees: poseTilt,
      viewportWidth: viewportSize.width,
      viewportHeight: viewportSize.height,
    );

    final anchors = [
      for (var row = 0; row < _kRowYFractions.length; row++)
        for (var col = 0; col < columnFractions.length; col++)
          _anchorAt(
            projection,
            viewportSize,
            row: row,
            col: col,
            xFraction: columnFractions[col],
            yFraction: _kRowYFractions[row],
          ),
    ];

    _printProbeData({
      'kind': 'header',
      'probe': probe,
      'pose': {
        'targetLat': poseTarget.latitude,
        'targetLng': poseTarget.longitude,
        'zoom': poseZoom,
        'tilt': poseTilt,
        'bearing': poseBearing,
      },
      'viewport': {'width': viewportSize.width, 'height': viewportSize.height},
      'devicePixelRatio': devicePixelRatio,
    });
    for (var i = 0; i < anchors.length; i++) {
      final a = anchors[i];
      _printProbeData({
        'kind': 'anchor',
        'index': i,
        'row': a.row,
        'col': a.col,
        'lat': a.lat,
        'lng': a.lng,
        'sx': a.sx,
        'sy': a.sy,
        'scale': a.scale,
      });
    }

    final groundAnchors = [
      for (final a in anchors) (lat: a.lat, lng: a.lng, row: a.row, col: a.col),
    ];

    await tester.runAsync(() async {
      switch (probe) {
        case 'ratio':
          await addRatioProbeLayers(
            controller!,
            groundAnchors,
            imageScale: devicePixelRatio,
          );
        case 'translate':
          await addTranslateProbeLayers(
            controller!,
            groundAnchors,
            imageScale: devicePixelRatio,
          );
        case 'anchor':
          await addAnchorProbeLayers(
            controller!,
            groundAnchors,
            imageScale: devicePixelRatio,
          );
        default:
          throw ArgumentError('Unknown CONNECTOR_PROBE=$probe');
      }
      await Future<void>.delayed(const Duration(seconds: 3));
    });
    await tester.pump();

    if (holdSeconds > 0) {
      debugPrint(
        'CONNECTOR_PROBE $probe: holding ${holdSeconds}s for host capture',
      );
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(seconds: holdSeconds)),
      );
      debugPrint('CONNECTOR_PROBE $probe: hold complete');
      return;
    }

    // Android refuses takeScreenshot until the surface has been converted
    // to a static image; a no-op on iOS.
    await binding.convertFlutterSurfaceToImage();
    await tester.pump();

    // Throwaway: the platform-view capture lags one composited frame, so
    // this shot is expected to still show the pose without the probe
    // layers. Taking it flushes that lag before the real capture below —
    // see screenshot_spike_test.dart's own doc comment.
    debugPrint('CONNECTOR_PROBE $probe: requesting warm-up capture');
    await binding.takeScreenshot('$runDir/zwarm_$probe');
    debugPrint('CONNECTOR_PROBE $probe: requesting capture');
    await binding.takeScreenshot('$runDir/$probe');
    debugPrint('CONNECTOR_PROBE $probe: capture requested OK');
  });
}

typedef _Anchor = ({
  int row,
  int col,
  double lat,
  double lng,
  double sx,
  double sy,
  double scale,
});

_Anchor _anchorAt(
  CameraProjection projection,
  Size viewport, {
  required int row,
  required int col,
  required double xFraction,
  required double yFraction,
}) {
  final sx = viewport.width * xFraction;
  final sy = viewport.height * yFraction;
  final ground = projection.unproject(sx, sy);
  if (ground == null) {
    throw StateError('anchor row=$row col=$col unprojects past the horizon');
  }
  return (
    row: row,
    col: col,
    lat: ground.lat,
    lng: ground.lng,
    sx: sx,
    sy: sy,
    scale: projection.symbolPerspectiveScale(sy),
  );
}

void _printProbeData(Map<String, dynamic> data) {
  debugPrint('PROBE_DATA ${jsonEncode(data)}');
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
