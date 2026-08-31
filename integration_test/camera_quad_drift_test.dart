/// Device-only drift regression for the quad-derived camera solver
/// (`core/engines/map_render/view_quad.dart`'s `GroundToScreen`): while the
/// camera is actively moving (pitched, rotating), the Dart-side homography
/// fitted from the engine's own per-tick view quad must answer the same
/// screen position the native engine's own marker pipeline does for the
/// same ground point.
///
/// This is the guarantee a fading "leaver" depends on: it has no index left
/// in the engine's positions buffer once its marker leaves the model, so it
/// can only track the ground by reprojecting through this exact Dart path
/// (`marker_overlay.dart`'s `liveProjectionFor`/`LeavingMarker.cardAnchorAt`).
/// A still-live sibling sharing its ground point is projected natively by
/// the engine instead -- if the two paths ever disagree, a leaver drifts off
/// the ground it left from precisely while the camera moves, which is the
/// bug this guards against.
///
/// Read-only by construction: nothing here publishes, saves or deletes.
///
/// Drive with:
///   `flutter test integration_test/camera_quad_drift_test.dart -d <id>`
library;

import 'package:flutter/material.dart';
import 'package:flutter_dotenv/flutter_dotenv.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:map_patina/map_patina.dart' show MapPatina;

import 'package:geo_social/core/engines/map_render/view_quad.dart';
import 'package:geo_social/core/engines/mercator.dart';
import 'package:geo_social/features/map/cluster_preview_selection_provider.dart';
import 'package:geo_social/features/map/ui/map_screen/marker_overlay.dart'
    show kMarkerCardFloatPx;

import './scheduling_probe.dart';

/// How long the driven move eases over -- long enough to land several
/// distinct mid-flight samples inside it.
const _kMoveEase = Duration(milliseconds: 900);

/// Real time let elapse between samples -- short enough that several land
/// inside [_kMoveEase], long enough for the engine to have actually ticked.
const _kSampleGap = Duration(milliseconds: 120);

/// Sample count taken during the one driven move.
const _kSamples = 5;

/// Screen positions this far apart, in logical px, count as the same point
/// -- both sides are plain doubles fed by the same corner data, so the only
/// slack is floating-point, never rendering.
const _kTolerancePx = 0.5;

void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  // The engine texture mounts via the app's own setState after the engine
  // handshake; the default frame policy renders only pumped frames, so
  // app-scheduled ones (the driven camera ease) must be honoured or the
  // move never actually happens between samples.
  binding.framePolicy = LiveTestWidgetsFlutterBindingFramePolicy.fullyLive;

  testWidgets(
    'a live card tracks the engine exactly through a pitched, rotating move',
    (tester) async {
      await dotenv.load(fileName: '.env');
      final probe = FaultProbe('DRIFT');
      probe.installErrorHook();

      final (:container, :hooks) = await bootMapScreen(tester, probe: probe);
      await settleToBrowsePose(tester, hooks, container, zoom: 17.0);

      // The highest-count selected cluster -- likeliest to survive live
      // reselection's stickiness through a modest bearing/pitch move with no
      // pan, so the same marker stays on screen for every sample below.
      final selection = container.read(clusterPreviewSelectionProvider);
      expect(
        selection,
        isNotEmpty,
        reason: 'the browse pose served no marker to track',
      );
      final marker = selection.reduce((a, b) => a.count >= b.count ? a : b);
      final finder = find.byKey(ValueKey(marker.leader.id));
      expect(
        finder,
        findsOneWidget,
        reason: 'the chosen marker must already be on screen',
      );
      final mapSize = tester.getSize(find.byType(MapPatina));

      // Pitched and rotating -- the exact regime the deleted CameraProjection
      // got wrong (its FOV cancelled out at zero pitch, so a flat move could
      // never have caught it). No pan: lat/lng/zoom stay wherever
      // settleToBrowsePose left them.
      hooks.setCamera(bearing: 35, pitch: 55, ease: _kMoveEase);

      for (var i = 0; i < _kSamples; i++) {
        await tester.runAsync(() => Future<void>.delayed(_kSampleGap));
        await tester.pump();

        final view = hooks.view;
        if (view == null) continue;
        final quad = view.quad;
        final solver = GroundToScreen.fromViewQuad(
          [
            (
              mx: mercatorXFraction(quad.topLeftLng),
              my: mercatorYFraction(quad.topLeftLat),
            ),
            (
              mx: mercatorXFraction(quad.topRightLng),
              my: mercatorYFraction(quad.topRightLat),
            ),
            (
              mx: mercatorXFraction(quad.bottomLeftLng),
              my: mercatorYFraction(quad.bottomLeftLat),
            ),
            (
              mx: mercatorXFraction(quad.bottomRightLng),
              my: mercatorYFraction(quad.bottomRightLat),
            ),
          ],
          width: mapSize.width,
          height: mapSize.height,
        );
        expect(solver, isNotNull, reason: 'sample $i: degenerate quad');
        final dart = solver!.project(
          mercatorXFraction(marker.centroid.lng),
          mercatorYFraction(marker.centroid.lat),
        );
        expect(dart, isNotNull, reason: 'sample $i: past the fitted horizon');

        expect(finder, findsOneWidget, reason: 'sample $i: marker left screen');
        final topLeft = tester.getTopLeft(finder);
        final size = tester.getSize(finder);
        // The exact inverse of MarkerFlowDelegate.paintChildren's own rect:
        // recovers the engine-projected, float-lifted centroid anchor from
        // what it actually painted.
        final engineAnchor = Offset(
          topLeft.dx + size.width / 2,
          topLeft.dy + size.height + kMarkerCardFloatPx,
        );

        expect(
          dart!.sx,
          closeTo(engineAnchor.dx, _kTolerancePx),
          reason: 'sample $i sx',
        );
        expect(
          dart.sy,
          closeTo(engineAnchor.dy, _kTolerancePx),
          reason: 'sample $i sy',
        );
      }

      probe.failIfFaulted('the drift regression');
    },
  );
}
