import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:geo_social/core/engines/clustering/projection.dart';

void main() {
  group('LocalProjection', () {
    // London-ish centre; results are checked against the equirectangular
    // ground-distance these offsets correspond to.
    const centerLat = 51.5;
    const centerLng = -0.12;

    group('given a point at the centre', () {
      test('when projected, then it maps to the origin', () {
        final p = LocalProjection(
          centerLat,
          centerLng,
        ).project(centerLat, centerLng);
        expect(p.x, closeTo(0, 1e-9));
        expect(p.y, closeTo(0, 1e-9));
      });
    });

    group('given a point due north of the centre', () {
      test('when projected, then y is the north distance and x is ~0', () {
        // 0.001° latitude ≈ 111.32 m north.
        final p = LocalProjection(
          centerLat,
          centerLng,
        ).project(centerLat + 0.001, centerLng);
        expect(p.x, closeTo(0, 1e-6));
        expect(p.y, closeTo(111.32, 0.1));
      });
    });

    group('given a point due east of the centre', () {
      test(
        'when projected, then x is the east distance scaled by cos(lat)',
        () {
          // 0.001° longitude ≈ 111.32 m * cos(51.5°) ≈ 69.3 m east.
          final p = LocalProjection(
            centerLat,
            centerLng,
          ).project(centerLat, centerLng + 0.001);
          expect(p.x, closeTo(69.3, 0.5));
          expect(p.y, closeTo(0, 1e-6));
        },
      );
    });

    group('given two nearby points', () {
      test(
        'when projected, then their planar distance matches the haversine distance',
        () {
          final proj = LocalProjection(centerLat, centerLng);
          final a = proj.project(51.5012, -0.1203);
          final b = proj.project(51.4994, -0.1185);
          final planar = sqrt(pow(a.x - b.x, 2) + pow(a.y - b.y, 2));
          // Haversine for the same pair, for reference.
          final haversine = _haversineMetres(
            51.5012,
            -0.1203,
            51.4994,
            -0.1185,
          );
          expect(planar, closeTo(haversine, haversine * 0.001));
        },
      );
    });

    group('given a projected point', () {
      test('when unprojected, then it round-trips to the original lat/lng', () {
        final proj = LocalProjection(centerLat, centerLng);
        final p = proj.project(51.5031, -0.1147);
        final back = proj.unproject(p.x, p.y);
        expect(back.lat, closeTo(51.5031, 1e-9));
        expect(back.lng, closeTo(-0.1147, 1e-9));
      });
    });
  });
}

double _haversineMetres(double lat1, double lng1, double lat2, double lng2) {
  const r = 6378137.0;
  double rad(double d) => d * pi / 180;
  final dLat = rad(lat2 - lat1);
  final dLng = rad(lng2 - lng1);
  final a =
      pow(sin(dLat / 2), 2) +
      cos(rad(lat1)) * cos(rad(lat2)) * pow(sin(dLng / 2), 2);
  return r * 2 * atan2(sqrt(a), sqrt(1 - a));
}
