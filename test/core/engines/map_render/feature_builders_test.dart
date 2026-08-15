import 'dart:math';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:geo_social/core/engines/map_render/feature_builders.dart';
import 'package:geo_social/core/engines/mercator.dart';

void main() {
  group('viewQuadFeature', () {
    test('closes the ring back to the first corner, in lng/lat order', () {
      final quad = [
        (mx: 0.50, my: 0.30),
        (mx: 0.51, my: 0.30),
        (mx: 0.51, my: 0.31),
        (mx: 0.50, my: 0.31),
      ];

      final ring =
          (viewQuadFeature(quad)['geometry']
                  as Map<String, dynamic>)['coordinates']
              as List<List<List<double>>>;

      expect(ring.single.length, 5);
      expect(ring.single.first, ring.single.last);
      expect(
        ring.single[0][0],
        closeTo(lngDegFromMercatorXFraction(0.50), 1e-9),
      );
      expect(
        ring.single[0][1],
        closeTo(latDegFromMercatorYFraction(0.30), 1e-9),
      );
    });
  });

  group('viewQuadBandFeatures', () {
    final quad = [
      (mx: 0.0, my: 0.0),
      (mx: 1.0, my: 0.0),
      (mx: 1.0, my: 1.0),
      (mx: 0.0, my: 1.0),
    ];
    const near = ui.Color(0xFF00FF00);
    const far = ui.Color(0xFF0000FF);

    test('one closed polygon per band, nearest first', () {
      final features = viewQuadBandFeatures(
        quad,
        bands: 10,
        nearColor: near,
        farColor: far,
      );

      expect(features.length, 10);
      for (final f in features) {
        final ring =
            ((f['geometry'] as Map<String, dynamic>)['coordinates']
                    as List<List<List<double>>>)
                .single;
        expect(ring.length, 5);
        expect(ring.first, ring.last);
      }
      expect(features.first['properties']['band'], 0);
      expect(features.last['properties']['band'], 9);
    });

    test('walks the ramp near to far, a distinct colour per band', () {
      final features = viewQuadBandFeatures(
        quad,
        bands: 10,
        nearColor: near,
        farColor: far,
      );
      final colours = [
        for (final f in features) f['properties']['bandColor'] as String,
      ];

      // Endpoints aren't asserted exactly: a saturated colour doesn't survive
      // the OKLCH round-trip unchanged (gamut clamp), so the contract is the
      // direction of travel, not the literal hex.
      expect(colours.toSet().length, 10);
      expect(
        _channelDistance(colours.first, near),
        lessThan(_channelDistance(colours.last, near)),
      );
    });
  });
}

/// Straight-line RGB distance between a `#RRGGBB` string and a colour — used
/// to assert which end of a ramp a band sits nearer, without pinning a hex
/// that the OKLCH round-trip is free to nudge.
double _channelDistance(String hex, ui.Color colour) {
  final value = int.parse(hex.substring(1), radix: 16);
  final dr = ((value >> 16) & 0xFF) - (colour.r * 255).round();
  final dg = ((value >> 8) & 0xFF) - (colour.g * 255).round();
  final db = (value & 0xFF) - (colour.b * 255).round();
  return sqrt((dr * dr + dg * dg + db * db).toDouble());
}
