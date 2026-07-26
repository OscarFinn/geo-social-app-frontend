import 'package:flutter_test/flutter_test.dart';
import 'package:geo_social/core/engines/map_render/camera_projection.dart';

import 'connector_probe_translate_fixtures.dart';

void main() {
  _unprojectRoundTrip();
  _groundTranslatedProjectMatchesProbes();
  CameraProjection projectionAt({
    double bearing = 0,
    double tilt = 0,
    double zoom = 16,
    double insetTop = 0,
    double insetBottom = 0,
  }) => CameraProjection(
    targetLat: 51.5,
    targetLng: -0.12,
    zoom: zoom,
    bearingDegrees: bearing,
    tiltDegrees: tilt,
    viewportWidth: 400,
    viewportHeight: 800,
    insetTop: insetTop,
    insetBottom: insetBottom,
  );

  group('top-down', () {
    test('the camera target lands at the viewport centre', () {
      final p = projectionAt().project(51.5, -0.12)!;
      expect(p.sx, closeTo(200, 0.001));
      expect(p.sy, closeTo(400, 0.001));
    });

    test('north of the target draws above centre', () {
      final p = projectionAt().project(51.501, -0.12)!;
      expect(p.sx, closeTo(200, 0.001));
      expect(p.sy, lessThan(400));
    });

    test('east of the target draws right of centre', () {
      final p = projectionAt().project(51.5, -0.119)!;
      expect(p.sx, greaterThan(200));
      expect(p.sy, closeTo(400, 0.001));
    });

    test('points equidistant either side land symmetrically', () {
      final west = projectionAt().project(51.5, -0.121)!;
      final east = projectionAt().project(51.5, -0.119)!;
      expect(200 - west.sx, closeTo(east.sx - 200, 0.001));
    });

    test('a zoom step doubles the screen distance from centre', () {
      final near = projectionAt(zoom: 15).project(51.501, -0.12)!;
      final far = projectionAt(zoom: 16).project(51.501, -0.12)!;
      expect(400 - far.sy, closeTo((400 - near.sy) * 2, 0.01));
    });
  });

  group('bearing', () {
    test('at bearing 90 the point due east is the one drawn above centre', () {
      final p = projectionAt(bearing: 90).project(51.5, -0.119)!;
      expect(p.sy, lessThan(400));
      expect(p.sx, closeTo(200, 0.001));
    });

    test('at bearing 180 north draws below centre', () {
      final p = projectionAt(bearing: 180).project(51.501, -0.12)!;
      expect(p.sy, greaterThan(400));
    });

    test('rotating a full turn returns a point to where it started', () {
      final at0 = projectionAt(bearing: 0).project(51.501, -0.119)!;
      final at360 = projectionAt(bearing: 360).project(51.501, -0.119)!;
      expect(at360.sx, closeTo(at0.sx, 0.001));
      expect(at360.sy, closeTo(at0.sy, 0.001));
    });
  });

  group('pitch', () {
    test('the target stays at the centre whatever the tilt', () {
      final p = projectionAt(tilt: 60).project(51.5, -0.12)!;
      expect(p.sx, closeTo(200, 0.001));
      expect(p.sy, closeTo(400, 0.001));
    });

    test('a point beyond the target is pulled toward the centre', () {
      // Foreshortening: the further half of the view compresses.
      final flat = projectionAt().project(51.501, -0.12)!;
      final tilted = projectionAt(tilt: 60).project(51.501, -0.12)!;
      expect(400 - tilted.sy, lessThan(400 - flat.sy));
    });

    test('near and far compress by different amounts, breaking symmetry', () {
      // Tilt compresses the whole plane vertically, the far half more than
      // the near. Flat, two points equidistant north and south land
      // symmetrically; tilted, the near one sits further from centre.
      final flatNear = projectionAt().project(51.499, -0.12)!;
      final flatFar = projectionAt().project(51.501, -0.12)!;
      expect(flatNear.sy - 400, closeTo(400 - flatFar.sy, 0.5));

      final near = projectionAt(tilt: 60).project(51.499, -0.12)!;
      final far = projectionAt(tilt: 60).project(51.501, -0.12)!;
      expect(near.sy - 400, greaterThan(400 - far.sy));
    });

    test('lateral spread widens in the near field under tilt', () {
      final flat = projectionAt().project(51.499, -0.119)!;
      final tilted = projectionAt(tilt: 60).project(51.499, -0.119)!;
      expect(tilted.sx - 200, greaterThan(flat.sx - 200));
    });

    test('a point behind the camera has no screen position', () {
      // Depth crosses zero in the near field, not at the horizon: up-screen
      // points get deeper and converge on the horizon line, while points far
      // enough toward the camera pass behind it. Past that the perspective
      // divide is meaningless, so the caller gets null rather than a
      // plausible-looking coordinate.
      expect(projectionAt(tilt: 60).project(51.45, -0.12), isNull);
    });

    test('distant points converge on the horizon rather than diverging', () {
      // An arbitrarily far point up-screen still projects; successive ones
      // crowd toward a finite line instead of running away.
      final far = projectionAt(tilt: 60).project(52.6, -0.12);
      final further = projectionAt(tilt: 60).project(53.6, -0.12);
      expect(far, isNotNull);
      expect(further, isNotNull);
      expect(further!.sy, lessThan(far!.sy));
      expect(
        further.sy - projectionAt(tilt: 60).horizonScreenY(tilt: 60),
        lessThan(10),
      );
    });

    test('at the 60° cap the horizon sits above the viewport', () {
      // Which is why screen corners always unproject at any tilt the app
      // permits, and a live view quad is always well defined.
      expect(projectionAt(tilt: 60).horizonScreenY(tilt: 60), lessThan(0));
      expect(projectionAt(tilt: 71).horizonScreenY(tilt: 71), lessThan(0));
      expect(projectionAt(tilt: 73).horizonScreenY(tilt: 73), greaterThan(0));
    });
  });

  group('content insets', () {
    test('a bottom inset lifts the projection centre', () {
      final p = projectionAt(insetBottom: 200).project(51.5, -0.12)!;
      expect(p.sy, closeTo(300, 0.001));
    });

    test('a top inset pushes the projection centre down', () {
      final p = projectionAt(insetTop: 100).project(51.5, -0.12)!;
      expect(p.sy, closeTo(450, 0.001));
    });

    test('insets that balance leave the centre alone', () {
      final p = projectionAt(
        insetTop: 120,
        insetBottom: 120,
      ).project(51.5, -0.12)!;
      expect(p.sy, closeTo(400, 0.001));
    });
  });

  group('containment', () {
    test('a marker is on screen when its own rect overlaps the viewport', () {
      // The card floats above its anchor, so the test has to be against the
      // drawn extent — testing the anchor alone drops markers whose card is
      // fully visible just past the bottom edge.
      final projection = projectionAt();
      expect(
        projection.rectVisible(
          projection.project(51.5, -0.12)!,
          width: 176,
          height: 56,
          offsetY: -60,
        ),
        isTrue,
      );
    });

    test('an anchor below the viewport still counts while its card shows', () {
      final projection = projectionAt();
      const belowEdge = (sx: 200.0, sy: 830.0);
      expect(
        projection.rectVisible(belowEdge, width: 176, height: 56, offsetY: -60),
        isTrue,
      );
    });

    test('a marker far past the edge is not visible', () {
      final projection = projectionAt();
      const wellBelow = (sx: 200.0, sy: 1200.0);
      expect(
        projection.rectVisible(wellBelow, width: 176, height: 56, offsetY: -60),
        isFalse,
      );
    });
  });
}

void _unprojectRoundTrip() {
  group('unproject', () {
    // Anything drawn at a screen position it computed itself has to be able to
    // name the ground coordinate under that position exactly, or it needs a
    // large icon-offset to make up the difference — and a large offset is what
    // the renderer's perspective distorts under pitch.
    for (final tilt in [0.0, 20.0, 45.0, 60.0]) {
      for (final bearing in [0.0, 37.0, 180.0, 305.0]) {
        test(
          'is the exact inverse of project at tilt $tilt bearing $bearing',
          () {
            final projection = CameraProjection(
              targetLat: 51.5074,
              targetLng: -0.1278,
              zoom: 17,
              bearingDegrees: bearing,
              tiltDegrees: tilt,
              viewportWidth: 390,
              viewportHeight: 844,
            );
            for (final point in [
              const (sx: 195.0, sy: 422.0),
              const (sx: 20.0, sy: 60.0),
              const (sx: 370.0, sy: 800.0),
              const (sx: 40.0, sy: 780.0),
              const (sx: 350.0, sy: 90.0),
            ]) {
              final ground = projection.unproject(point.sx, point.sy);
              expect(ground, isNotNull, reason: 'no ground under $point');
              final back = projection.project(ground!.lat, ground.lng);
              expect(back, isNotNull);
              expect(back!.sx, closeTo(point.sx, 0.01), reason: 'x for $point');
              expect(back.sy, closeTo(point.sy, 0.01), reason: 'y for $point');
            }
          },
        );
      }
    }
  });
}

void _groundTranslatedProjectMatchesProbes() {
  group('groundTranslatedProject', () {
    // Reproduces the measured on-device "translate" probe
    // (connector-arrow-offset-spec.md §1): a viewport-anchored icon-translate
    // is applied on the ground before projection, so it foreshortens under
    // tilt instead of reading at the commanded pixel count. A wrong Mercator
    // scale factor misses these fixtures by tens of pixels, not fractions of
    // one, so 0.5px is a tight bound rather than a loose one.
    for (final entry in {
      'iOS': kIosTranslateProbe,
      'Android': kAndroidTranslateProbe,
    }.entries) {
      test('matches the ${entry.key} probe within a logical pixel', () {
        final fixture = entry.value;
        final pose = fixture.pose;
        final projection = CameraProjection(
          targetLat: pose.targetLat,
          targetLng: pose.targetLng,
          zoom: pose.zoom,
          bearingDegrees: pose.bearingDegrees,
          tiltDegrees: pose.tiltDegrees,
          viewportWidth: pose.viewportWidth,
          viewportHeight: pose.viewportHeight,
        );

        for (final anchor in fixture.anchors) {
          final ratio = fixture.verticalRatioByRow[anchor.row];
          final displacement = fixture.horizontalDisplacementByRow[anchor.row];
          final signedDisplacement = switch (anchor.col) {
            0 => displacement,
            2 => -displacement,
            _ => 0.0,
          };
          final expectedSx = anchor.sx + signedDisplacement;
          final expectedSy = anchor.sy - ratio * 120;

          final drawn = projection.groundTranslatedProject(
            anchor.lat,
            anchor.lng,
            dxViewportPx: 0,
            dyViewportPx: -120,
          );

          expect(drawn, isNotNull, reason: 'anchor ${anchor.index}');
          expect(
            drawn!.sx,
            closeTo(expectedSx, 0.5),
            reason: 'anchor ${anchor.index} x',
          );
          expect(
            drawn.sy,
            closeTo(expectedSy, 0.5),
            reason: 'anchor ${anchor.index} y',
          );
        }
      });
    }
  });
}
