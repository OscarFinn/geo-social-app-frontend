import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:geo_social/core/models/near_point_columns.dart';

import 'synthetic_near_points.dart';

const _earthRadiusMetres = 6378137.0;

/// Independent re-derivation of the generator's own projection (plain
/// equirectangular, same as [LocalProjection]) — checks the *output*
/// satisfies the disc constraint rather than trusting the generator's
/// internal math.
double _metresFromCenter(
  double lat,
  double lng, {
  required double centerLat,
  required double centerLng,
}) {
  final mPerDegLat = _earthRadiusMetres * pi / 180;
  final mPerDegLng = mPerDegLat * cos(centerLat * pi / 180);
  final north = (lat - centerLat) * mPerDegLat;
  final east = (lng - centerLng) * mPerDegLng;
  return sqrt(east * east + north * north);
}

void main() {
  group('generateSyntheticNearPoints', () {
    test('produces exactly n rows', () {
      final points = generateSyntheticNearPoints(n: 500, seed: 1);
      expect(points.length, 500);
      expect(points.ids, hasLength(500));
      expect(points.lats, hasLength(500));
      expect(points.lngs, hasLength(500));
      expect(points.scores, hasLength(500));
      expect(points.publishedAtTimestamps, hasLength(500));
      expect(points.flags, hasLength(500));
    });

    test('n=0 returns empty columns without crashing', () {
      final points = generateSyntheticNearPoints(n: 0, seed: 1);
      expect(points.isEmpty, isTrue);
    });

    test('ids are unique', () {
      final points = generateSyntheticNearPoints(n: 2000, seed: 7);
      expect(points.ids.toSet(), hasLength(2000));
    });

    test('every point lies within radiusMetres of the centre', () {
      const centerLat = 51.5;
      const centerLng = -0.12;
      const radius = 500.0;
      final points = generateSyntheticNearPoints(
        n: 3000,
        seed: 3,
        centerLat: centerLat,
        centerLng: centerLng,
        radiusMetres: radius,
      );
      for (var i = 0; i < points.length; i++) {
        final d = _metresFromCenter(
          points.lats[i],
          points.lngs[i],
          centerLat: centerLat,
          centerLng: centerLng,
        );
        // Small slack for the flat-earth projection's own approximation error.
        expect(d, lessThanOrEqualTo(radius + 0.5));
      }
    });

    test('scores and publishedAt land in the declared plausible ranges', () {
      final now = DateTime.utc(2026, 6, 1);
      final points = generateSyntheticNearPoints(n: 2000, seed: 4, now: now);
      final nowUnix = now.millisecondsSinceEpoch ~/ 1000;
      for (var i = 0; i < points.length; i++) {
        expect(points.scores[i], inInclusiveRange(-200, 200));
        expect(points.publishedAtTimestamps[i], lessThanOrEqualTo(nowUnix));
        expect(
          points.publishedAtTimestamps[i],
          greaterThan(nowUnix - 31 * 24 * 3600),
        );
      }
    });

    test('same seed and params produce byte-identical output', () {
      final a = generateSyntheticNearPoints(n: 1000, seed: 42);
      final b = generateSyntheticNearPoints(n: 1000, seed: 42);
      expect(a.ids, equals(b.ids));
      expect(a.lats, equals(b.lats));
      expect(a.lngs, equals(b.lngs));
      expect(a.scores, equals(b.scores));
      expect(a.publishedAtTimestamps, equals(b.publishedAtTimestamps));
    });

    test('a different seed produces different output', () {
      final a = generateSyntheticNearPoints(n: 1000, seed: 1);
      final b = generateSyntheticNearPoints(n: 1000, seed: 2);
      expect(a.lats, isNot(equals(b.lats)));
    });

    test('returns a NearPointColumns usable by NearPointColumns methods', () {
      final points = generateSyntheticNearPoints(n: 100, seed: 1);
      expect(points, isA<NearPointColumns>());
      expect(points.isFriend(0), isFalse);
      expect(points.isOwn(0), isFalse);
    });
  });
}
