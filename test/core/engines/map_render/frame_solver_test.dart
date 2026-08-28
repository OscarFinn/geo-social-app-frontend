import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:geo_social/core/engines/map_render/frame_solver.dart';
import 'package:geo_social/core/engines/map_render/view_quad.dart';
import 'package:geo_social/core/engines/mercator.dart';

import '../../../support/synthetic_camera.dart';

/// A fitted solver whose camera target is [targetLat]/[targetLng] -- the
/// card-scale curve's own depth reference -- over a plain 400x800 viewport.
GroundToScreen _solverAt({
  double targetLat = 51.5,
  double targetLng = -0.12,
  double bearing = 0,
  double tilt = 0,
  double fovDeg = 50,
}) {
  final cam = SyntheticCamera(
    groundX: mercatorXFraction(targetLng),
    groundY: mercatorYFraction(targetLat),
    height: 4e-5,
    pitchDeg: tilt,
    bearingDeg: bearing,
    fovDeg: fovDeg,
    screenW: 400,
    screenH: 800,
  );
  return GroundToScreen.fromPairs(cam.cornerPairs())!;
}

void main() {
  group('solveFrameGeometry', () {
    test('the rect is anchored at the ground-translated card foot, sized by '
        'the frame scaled by its own depth', () {
      final solver = _solverAt();
      final geometry = solveFrameGeometry(
        solver: solver,
        targetLat: 51.5,
        targetLng: -0.12,
        centroidLat: 51.5,
        centroidLng: -0.12,
        frameSize: const ui.Size(80, 60),
        cardFloatPx: 32,
      )!;

      // Directly reproduces what `groundTranslatedProject` + `depthRatio`
      // compute for the same inputs — the frame solver must not diverge
      // from the solver it is built on.
      final targetMx = mercatorXFraction(-0.12);
      final targetMy = mercatorYFraction(51.5);
      final expectedCardScreen = solver.groundTranslatedProject(
        targetMx,
        targetMy,
        dxPx: 0,
        dyPx: -32,
      )!;
      final expectedRatio = solver.depthRatio(
        targetMx: targetMx,
        targetMy: targetMy,
        mx: expectedCardScreen.ground.mx,
        my: expectedCardScreen.ground.my,
      );
      final expectedScale =
          (kMarkerDepthScaleFloor + kMarkerDepthScaleFloor * expectedRatio)
              .clamp(kMarkerDepthScaleFloor, kMarkerDepthScaleCeiling);

      expect(
        geometry.cardScreen.sx,
        closeTo(expectedCardScreen.screen.sx, 1e-9),
      );
      expect(
        geometry.cardScreen.sy,
        closeTo(expectedCardScreen.screen.sy, 1e-9),
      );
      expect(geometry.depthScale, closeTo(expectedScale, 1e-9));
      expect(geometry.rect.width, closeTo(80 * expectedScale, 1e-9));
      expect(geometry.rect.height, closeTo(60 * expectedScale, 1e-9));
      // Bottom-anchored: the foot stays at the card's screen position and
      // the frame grows upward and outward from it.
      expect(geometry.rect.bottom, closeTo(expectedCardScreen.screen.sy, 1e-9));
      expect(
        geometry.rect.center.dx,
        closeTo(expectedCardScreen.screen.sx, 1e-9),
      );
    });

    test('a marker whose ground-translated position falls behind the '
        'camera solves to null rather than a meaningless rect', () {
      // The synthetic camera pivots straight above its own target (see
      // SyntheticCamera's doc), so "behind the camera" is the far side of
      // the tilt-tipped horizon line through that target -- well north of
      // it here, under a bearing-0, steep-tilt pose. Comfortably past that
      // line regardless of field of view, which plays no part in where it
      // falls.
      final solver = _solverAt(tilt: 60);
      final geometry = solveFrameGeometry(
        solver: solver,
        targetLat: 51.5,
        targetLng: -0.12,
        centroidLat: 51.6,
        centroidLng: -0.12,
        frameSize: const ui.Size(80, 60),
        cardFloatPx: 32,
      );
      expect(geometry, isNull);
    });
  });
}
