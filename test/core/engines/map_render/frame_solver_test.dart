import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:geo_social/core/engines/map_render/camera_projection.dart';
import 'package:geo_social/core/engines/map_render/connector_geometry.dart';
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

const _style = ConnectorGeometryStyle(
  cornerRadiusPx: 8,
  connectorCornerClearancePx: 2,
  connectorAlignmentEpsilonPx: 2,
  connectorTightCornerRadiusPx: 4,
  connectorMinRunPx: 4,
  connectorCornerRadiusPx: 10,
  connectorPointerProtrusionPx: 4,
  connectorRunBucketsPx: [8, 16, 24, 32, 320],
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

  group('solveConnectorFeatures', () {
    test('combines every marker whose geometry solves, in list order', () {
      final projection = _projectionAt();
      final features = solveConnectorFeatures(
        projection: projection,
        cardFloatPx: 32,
        style: _style,
        markers: [
          (
            seedId: 'a',
            groundLat: 51.499,
            groundLng: -0.121,
            centroidLat: 51.5005,
            centroidLng: -0.1198,
            frameSize: const ui.Size(80, 60),
          ),
          (
            seedId: 'b',
            groundLat: 51.501,
            groundLng: -0.119,
            centroidLat: 51.4995,
            centroidLng: -0.1202,
            frameSize: const ui.Size(176, 56),
          ),
        ],
      );

      expect(features, isNotEmpty);
      final seedIds = features.map((f) => f['properties']['seedId']).toSet();
      expect(seedIds, {'a', 'b'});
      // 'a''s pieces all precede 'b''s: markers are assembled in input order.
      final firstBIndex = features.indexWhere(
        (f) => f['properties']['seedId'] == 'b',
      );
      final lastAIndex = features.lastIndexWhere(
        (f) => f['properties']['seedId'] == 'a',
      );
      expect(lastAIndex, lessThan(firstBIndex));
    });

    test('a marker whose card sits exactly over its own ground point '
        'contributes no features', () {
      final projection = _projectionAt();
      const frameSize = ui.Size(80, 60);
      final frame = solveFrameGeometry(
        projection: projection,
        centroidLat: 51.5,
        centroidLng: -0.12,
        frameSize: frameSize,
        cardFloatPx: 32,
      )!;
      final ground = projection.unproject(
        frame.rect.center.dx,
        frame.rect.center.dy,
      )!;
      final features = solveConnectorFeatures(
        projection: projection,
        cardFloatPx: 32,
        style: _style,
        markers: [
          (
            seedId: 'coincident',
            groundLat: ground.lat,
            groundLng: ground.lng,
            centroidLat: 51.5,
            centroidLng: -0.12,
            frameSize: frameSize,
          ),
        ],
      );
      expect(features, isEmpty);
    });
  });

  group('solveCalibrationFeatures', () {
    test('appends four corner ticks per marker after the given connectors', () {
      final projection = _projectionAt();
      final connectors = [
        {'type': 'Feature', 'id': 'existing'},
      ];
      final result = solveCalibrationFeatures(
        projection: projection,
        connectors: connectors,
        cardFloatPx: 32,
        connectorRunBucketsPx: _style.connectorRunBucketsPx,
        markers: [
          (
            seedId: 'a',
            groundLat: 51.499,
            groundLng: -0.121,
            centroidLat: 51.5,
            centroidLng: -0.12,
            frameSize: const ui.Size(80, 60),
          ),
        ],
      );

      expect(result.first, connectors.first);
      final ticks = result.skip(1).toList();
      expect(ticks, hasLength(4));
      for (final tick in ticks) {
        expect(tick['properties']['seedId'], 'calibration');
      }
    });
  });
}
