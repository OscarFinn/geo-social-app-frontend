import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:geo_social/core/engines/map_render/camera_projection.dart';
import 'package:geo_social/core/engines/map_render/frame_solver.dart';

CameraProjection _projectionAt({
  double bearing = 0,
  double tilt = 0,
  double zoom = 16,
}) => CameraProjection(
  targetLat: 51.5,
  targetLng: -0.12,
  zoom: zoom,
  bearingDegrees: bearing,
  tiltDegrees: tilt,
  viewportWidth: 400,
  viewportHeight: 800,
);

void main() {
  group('solveFrameGeometry', () {
    test('the rect is anchored at the ground-translated card foot, sized by '
        'the frame scaled by its own depth', () {
      final projection = _projectionAt();
      final geometry = solveFrameGeometry(
        projection: projection,
        centroidLat: 51.5,
        centroidLng: -0.12,
        frameSize: const ui.Size(80, 60),
        cardFloatPx: 32,
      )!;

      // Directly reproduces what `groundTranslatedProject` +
      // `symbolPerspectiveScale` compute for the same inputs — the frame
      // solver must not diverge from the projection it is built on.
      final expectedCardScreen = projection.groundTranslatedProject(
        51.5,
        -0.12,
        dxViewportPx: 0,
        dyViewportPx: -32,
      )!;
      final expectedScale = projection.symbolPerspectiveScale(
        expectedCardScreen.sy,
      );

      expect(geometry.cardScreen.sx, closeTo(expectedCardScreen.sx, 1e-9));
      expect(geometry.cardScreen.sy, closeTo(expectedCardScreen.sy, 1e-9));
      expect(geometry.depthScale, closeTo(expectedScale, 1e-9));
      expect(geometry.rect.width, closeTo(80 * expectedScale, 1e-9));
      expect(geometry.rect.height, closeTo(60 * expectedScale, 1e-9));
      // Bottom-anchored: the foot stays at the card's screen position and
      // the frame grows upward and outward from it.
      expect(geometry.rect.bottom, closeTo(expectedCardScreen.sy, 1e-9));
      expect(geometry.rect.center.dx, closeTo(expectedCardScreen.sx, 1e-9));
    });

    test('a marker whose ground-translated position falls behind the '
        'camera solves to null rather than a meaningless rect', () {
      // Mirrors camera_projection_test.dart's own near-field cutoff fixture:
      // steep tilt, a target well up-screen of the camera.
      final projection = _projectionAt(tilt: 60);
      final geometry = solveFrameGeometry(
        projection: projection,
        centroidLat: 51.45,
        centroidLng: -0.12,
        frameSize: const ui.Size(80, 60),
        cardFloatPx: 32,
      );
      expect(geometry, isNull);
    });
  });
}
