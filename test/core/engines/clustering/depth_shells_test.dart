import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:geo_social/core/engines/clustering/depth_shells.dart';
import 'package:geo_social/core/engines/clustering/zoom_radius.dart';

void main() {
  group('buildDepthPlan — flat (pitch 0)', () {
    test(
      'forward vector points straight down, camera altitude equals D, depth is '
      'constant across ground points, cull depth equals D, and the uniform '
      'radius is kClusterPx·mpp (identity with a top-down pass)',
      () {
        const zoom = 16.0;
        const lat = 51.5;
        final plan = buildDepthPlan(
          zoom: zoom,
          pitchRad: 0,
          bearingRad: 0,
          targetX: 0,
          targetY: 0,
          viewportHeightPx: 800,
          latDeg: lat,
        );

        expect(plan.pose.fx, closeTo(0, 1e-9));
        expect(plan.pose.fy, closeTo(0, 1e-9));
        expect(plan.pose.fz, closeTo(-1, 1e-9));
        expect(plan.pose.cz, closeTo(plan.d, 1e-6));

        for (final (x, y) in [
          (0.0, 0.0),
          (100.0, 0.0),
          (0.0, -200.0),
          (300.0, 400.0),
        ]) {
          expect(plan.pose.depthOf(x, y), closeTo(plan.d, 1e-6));
        }

        expect(plan.cullDepth, closeTo(plan.d, 1e-6));
        expect(
          plan.radiusForDepth(plan.d),
          closeTo(kClusterPx * metresPerPixel(zoom, lat), 1e-6),
        );
      },
    );
  });

  group('buildDepthPlan — pitched', () {
    test(
      'a point offset along +bearing (farther) has greater depth than one '
      'along -bearing (nearer); its radius is correspondingly larger',
      () {
        final plan = buildDepthPlan(
          zoom: 16.0,
          pitchRad: pi / 4,
          bearingRad: 0,
          targetX: 0,
          targetY: 0,
          viewportHeightPx: 800,
          latDeg: 51.5,
        );

        final farDepth = plan.pose.depthOf(0, 200);
        final nearDepth = plan.pose.depthOf(0, -200);
        expect(nearDepth, greaterThan(plan.cullDepth));
        expect(farDepth, greaterThan(nearDepth));
        expect(
          plan.radiusForDepth(farDepth),
          greaterThan(plan.radiusForDepth(nearDepth)),
        );
      },
    );

    test(
      'iso-depth: equal along-bearing offset, different perpendicular offset '
      '→ equal depth (straight iso-Z lines)',
      () {
        final plan = buildDepthPlan(
          zoom: 16.0,
          pitchRad: pi / 6,
          bearingRad: 0,
          targetX: 0,
          targetY: 0,
          viewportHeightPx: 800,
          latDeg: 51.5,
        );

        final z1 = plan.pose.depthOf(-150, 100);
        final z2 = plan.pose.depthOf(300, 100);
        expect(z1, closeTo(z2, 1e-6));
      },
    );

    test('cull depth is below D when pitched', () {
      final plan = buildDepthPlan(
        zoom: 16.0,
        pitchRad: pi / 4,
        bearingRad: 0,
        targetX: 0,
        targetY: 0,
        viewportHeightPx: 800,
        latDeg: 51.5,
      );
      expect(plan.cullDepth, lessThan(plan.d));
    });
  });

  group('DepthPlan.radiusForDepth', () {
    test('radius grows with depth (farther points cluster wider)', () {
      final plan = buildDepthPlan(
        zoom: 16.0,
        pitchRad: 0,
        bearingRad: 0,
        targetX: 0,
        targetY: 0,
        viewportHeightPx: 800,
        latDeg: 51.5,
      );
      expect(
        plan.radiusForDepth(2 * plan.d),
        greaterThan(plan.radiusForDepth(plan.d)),
      );
    });
  });

  group('buildDepthPlan — known values', () {
    test('D and f̂ match a hand computation from the stated geometry', () {
      const zoom = 15.0;
      const pitchRad = pi / 6; // 30°
      const bearingRad = pi / 4; // 45°
      const viewportHeightPx = 900.0;
      const latDeg = 40.0;

      final plan = buildDepthPlan(
        zoom: zoom,
        pitchRad: pitchRad,
        bearingRad: bearingRad,
        targetX: 500,
        targetY: -300,
        viewportHeightPx: viewportHeightPx,
        latDeg: latDeg,
      );

      final expectedD =
          kCameraToCenterFactor * viewportHeightPx * metresPerPixel(zoom, latDeg);
      expect(plan.d, closeTo(expectedD, 1e-6));

      expect(plan.pose.fx, closeTo(sin(pitchRad) * sin(bearingRad), 1e-9));
      expect(plan.pose.fy, closeTo(sin(pitchRad) * cos(bearingRad), 1e-9));
      expect(plan.pose.fz, closeTo(-cos(pitchRad), 1e-9));
    });
  });
}
