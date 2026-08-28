import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:geo_social/core/engines/map_render/frame_solver.dart';
import 'package:geo_social/core/engines/map_render/view_quad.dart';
import 'package:geo_social/core/engines/mercator.dart';

import '../../../support/synthetic_camera.dart';

/// A fitted solver over a plain 400x800 viewport, tilted by [tilt].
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
    test('the rect is anchored at the plain projected point, lifted flat by '
        'cardFloatPx -- not foreshortened by depth', () {
      final solver = _solverAt(tilt: 40);
      const centroidLat = 51.505;
      const centroidLng = -0.10;
      const frameSize = ui.Size(80, 60);
      const cardFloatPx = 32.0;

      final geometry = solveFrameGeometry(
        solver: solver,
        centroidLat: centroidLat,
        centroidLng: centroidLng,
        frameSize: frameSize,
        cardFloatPx: cardFloatPx,
      )!;

      // The solver's own plain projection is the one ground truth every
      // expectation below is derived from -- never a hardcoded screen point.
      final anchor = solver.project(
        mercatorXFraction(centroidLng),
        mercatorYFraction(centroidLat),
      )!;

      expect(geometry.cardScreen.sx, closeTo(anchor.sx, 1e-9));
      expect(geometry.cardScreen.sy, closeTo(anchor.sy - cardFloatPx, 1e-9));

      // Sized exactly at frameSize -- no depth scaling.
      expect(geometry.rect.width, frameSize.width);
      expect(geometry.rect.height, frameSize.height);

      // Bottom-anchored and horizontally centred on the card foot.
      expect(geometry.rect.bottom, closeTo(geometry.cardScreen.sy, 1e-9));
      expect(geometry.rect.center.dx, closeTo(geometry.cardScreen.sx, 1e-9));
    });

    test('the same centroid solves to the same rect regardless of tilt, since '
        'nothing scales with depth any more', () {
      const centroidLat = 51.505;
      const centroidLng = -0.10;
      const frameSize = ui.Size(80, 60);
      const cardFloatPx = 32.0;

      for (final tilt in [0.0, 25.0, 55.0]) {
        final solver = _solverAt(tilt: tilt);
        final geometry = solveFrameGeometry(
          solver: solver,
          centroidLat: centroidLat,
          centroidLng: centroidLng,
          frameSize: frameSize,
          cardFloatPx: cardFloatPx,
        )!;
        expect(geometry.rect.width, frameSize.width, reason: 'tilt $tilt');
        expect(geometry.rect.height, frameSize.height, reason: 'tilt $tilt');
      }
    });

    test('a marker past the horizon solves to null rather than a '
        'meaningless rect', () {
      // The synthetic camera pivots straight above its own target (see
      // SyntheticCamera's doc), so "behind the camera" is the far side of
      // the tilt-tipped horizon line through that target -- well north of
      // it here, under a bearing-0, steep-tilt pose. Comfortably past that
      // line regardless of field of view, which plays no part in where it
      // falls.
      final solver = _solverAt(tilt: 60);
      final geometry = solveFrameGeometry(
        solver: solver,
        centroidLat: 51.6,
        centroidLng: -0.12,
        frameSize: const ui.Size(80, 60),
        cardFloatPx: 32,
      );
      expect(geometry, isNull);
    });
  });
}
