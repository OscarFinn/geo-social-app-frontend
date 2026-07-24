import 'dart:math';

import 'package:flutter_test/flutter_test.dart';

import 'package:geo_social/core/engines/map_render/view_quad.dart';
import 'package:geo_social/core/engines/patina_render/cell_clip.dart';

/// The unit square `(0,0)-(1,0)-(1,1)-(0,1)`, CCW — the clip polygon every
/// hand-verified test below is worked out against.
const List<GroundPoint> _unitSquare = [
  (mx: 0.0, my: 0.0),
  (mx: 1.0, my: 0.0),
  (mx: 1.0, my: 1.0),
  (mx: 0.0, my: 1.0),
];

void main() {
  group('clipRingToConvex', () {
    test('ring fully inside the clip is returned unchanged', () {
      const subject = [
        (mx: 0.3, my: 0.3),
        (mx: 0.6, my: 0.3),
        (mx: 0.6, my: 0.6),
        (mx: 0.3, my: 0.6),
      ];
      final result = clipRingToConvex(subject, _unitSquare);
      expect(result, equals(subject));
    });

    test('ring fully outside the clip is empty', () {
      const subject = [
        (mx: 2.0, my: 2.0),
        (mx: 3.0, my: 2.0),
        (mx: 3.0, my: 3.0),
        (mx: 2.0, my: 3.0),
      ];
      expect(clipRingToConvex(subject, _unitSquare), isEmpty);
    });

    test('straddling ring is cut exactly at the clip boundary', () {
      // Apex pokes below y=0; the two cut points land exactly on that edge.
      const subject = [
        (mx: 0.2, my: 0.2),
        (mx: 0.5, my: -0.5),
        (mx: 0.8, my: 0.2),
      ];
      final result = clipRingToConvex(subject, _unitSquare);
      expect(result, hasLength(4));
      expect(result[0].mx, closeTo(0.2, 1e-12));
      expect(result[0].my, closeTo(0.2, 1e-12));
      expect(result[1].mx, closeTo(2 / 7, 1e-12));
      expect(result[1].my, closeTo(0.0, 1e-12));
      expect(result[2].mx, closeTo(5 / 7, 1e-12));
      expect(result[2].my, closeTo(0.0, 1e-12));
      expect(result[3].mx, closeTo(0.8, 1e-12));
      expect(result[3].my, closeTo(0.2, 1e-12));
    });

    test('a ring vertex exactly on the clip edge is deduped, not doubled', () {
      // V1=(1.5,0.2) sits outside the right edge; V2=(1.0,0.5) lands
      // exactly on it. The edge-walk both keeps V2 and cuts a coincident
      // point there — the dedupe must collapse that pair.
      const subject = [
        (mx: 0.2, my: 0.2),
        (mx: 1.5, my: 0.2),
        (mx: 1.0, my: 0.5),
        (mx: 0.2, my: 0.8),
      ];
      final result = clipRingToConvex(subject, _unitSquare);
      expect(result, hasLength(4));
      expect(result[0].mx, closeTo(0.2, 1e-12));
      expect(result[0].my, closeTo(0.2, 1e-12));
      expect(result[1].mx, closeTo(1.0, 1e-12));
      expect(result[1].my, closeTo(0.2, 1e-12));
      expect(result[2].mx, closeTo(1.0, 1e-12));
      expect(result[2].my, closeTo(0.5, 1e-12));
      expect(result[3].mx, closeTo(0.2, 1e-12));
      expect(result[3].my, closeTo(0.8, 1e-12));
      _expectNoConsecutiveDuplicates(result);
    });

    test('a clip landing entirely on one vertex leaves no consecutive '
        'duplicates (degenerates to empty, not a repeated point)', () {
      // Touches the right edge at exactly one vertex, outside on both
      // sides of it — every per-edge duplicate this produces must collapse
      // away, and the surviving <3 distinct points must resolve to empty.
      const subject = [
        (mx: 1.5, my: 0.2),
        (mx: 1.0, my: 0.5),
        (mx: 1.5, my: 0.8),
      ];
      final result = clipRingToConvex(subject, _unitSquare);
      _expectNoConsecutiveDuplicates(result);
      expect(result, isEmpty);
    });
  });

  group('clipPolylineToConvex', () {
    test('a chain crossing in and out produces separate stitched runs', () {
      const line = [
        (mx: -0.5, my: 0.3),
        (mx: 1.5, my: 0.3),
        (mx: 1.5, my: 1.3),
        (mx: 0.5, my: 0.5),
        (mx: 0.5, my: 1.5),
      ];
      final runs = clipPolylineToConvex(line, _unitSquare);
      expect(runs, hasLength(2));

      expect(runs[0], hasLength(2));
      expect(runs[0][0].mx, closeTo(0.0, 1e-12));
      expect(runs[0][0].my, closeTo(0.3, 1e-12));
      expect(runs[0][1].mx, closeTo(1.0, 1e-12));
      expect(runs[0][1].my, closeTo(0.3, 1e-12));

      // Two original segments (G2->G3, G3->G4) stitched into one run of
      // three points, since G3 is an unclipped shared vertex.
      expect(runs[1], hasLength(3));
      expect(runs[1][0].mx, closeTo(1.0, 1e-12));
      expect(runs[1][0].my, closeTo(0.9, 1e-12));
      expect(runs[1][1].mx, closeTo(0.5, 1e-12));
      expect(runs[1][1].my, closeTo(0.5, 1e-12));
      expect(runs[1][2].mx, closeTo(0.5, 1e-12));
      expect(runs[1][2].my, closeTo(1.0, 1e-12));
    });

    test('an endpoint exactly on the boundary stitches into one run', () {
      const line = [(mx: 0.0, my: 0.5), (mx: 0.5, my: 0.5), (mx: 1.5, my: 0.5)];
      final runs = clipPolylineToConvex(line, _unitSquare);
      expect(runs, hasLength(1));
      expect(runs.single, hasLength(3));
      expect(runs.single[0].mx, closeTo(0.0, 1e-12));
      expect(runs.single[0].my, closeTo(0.5, 1e-12));
      expect(runs.single[1].mx, closeTo(0.5, 1e-12));
      expect(runs.single[1].my, closeTo(0.5, 1e-12));
      expect(runs.single[2].mx, closeTo(1.0, 1e-12));
      expect(runs.single[2].my, closeTo(0.5, 1e-12));
    });

    test('a line entirely outside the clip yields no runs', () {
      const line = [(mx: 2.0, my: 2.0), (mx: 3.0, my: 2.0)];
      expect(clipPolylineToConvex(line, _unitSquare), isEmpty);
    });
  });

  group('tileBoundsRing', () {
    test('perimeter corners for a known zoom/x/y', () {
      final ring = tileBoundsRing(3, 2, 5);
      expect(ring, hasLength(4));
      expect(ring[0], (mx: 2 / 8, my: 5 / 8));
      expect(ring[1], (mx: 3 / 8, my: 5 / 8));
      expect(ring[2], (mx: 3 / 8, my: 6 / 8));
      expect(ring[3], (mx: 2 / 8, my: 6 / 8));
    });
  });

  group('property sweep against a fixed convex hex', () {
    final hex = _regularHex(center: (mx: 0.5, my: 0.5), radius: 0.25);

    test(
      'every output vertex is inside-or-on the hex, and area never grows',
      () {
        final rng = Random(20260724);
        for (var i = 0; i < 2000; i++) {
          final ring = _randomStarRing(rng);
          final clipped = clipRingToConvex(ring, hex);
          _expectNoConsecutiveDuplicates(clipped);
          for (final p in clipped) {
            expect(
              _isInsideOrOnConvex(p, hex, 1e-9),
              isTrue,
              reason: 'vertex $p escaped the hex (ring $i)',
            );
          }
          expect(
            _shoelaceArea(clipped),
            lessThanOrEqualTo(_shoelaceArea(ring) + 1e-9),
            reason: 'clip $i grew the area',
          );
        }
      },
    );
  });
}

void _expectNoConsecutiveDuplicates(List<GroundPoint> points) {
  for (var i = 0; i < points.length; i++) {
    final a = points[i];
    final b = points[(i + 1) % points.length];
    if (points.length < 2) continue;
    expect(
      a.mx != b.mx || a.my != b.my,
      isTrue,
      reason: 'consecutive duplicate at index $i: $a',
    );
  }
}

List<GroundPoint> _regularHex({
  required GroundPoint center,
  required double radius,
}) => [
  for (var i = 0; i < 6; i++)
    (
      mx: center.mx + radius * cos(i * pi / 3),
      my: center.my + radius * sin(i * pi / 3),
    ),
];

/// A random simple polygon: points at random radii around a random center,
/// one per equal angular sector with jitter capped well under half a
/// sector width. Monotonic angular order around a common center only rules
/// out self-intersection when every consecutive gap stays under a half
/// turn — with as few as 3 points, unconstrained random angles land past
/// that threshold often enough to hit it in a few hundred draws, so the
/// sector split (not a plain sorted uniform draw) is load-bearing here.
List<GroundPoint> _randomStarRing(Random rng) {
  final center = (
    mx: 0.3 + rng.nextDouble() * 0.6,
    my: 0.3 + rng.nextDouble() * 0.6,
  );
  final vertexCount = 3 + rng.nextInt(6);
  final sector = 2 * pi / vertexCount;
  return [
    for (var i = 0; i < vertexCount; i++)
      _polarPoint(
        center,
        radius: 0.05 + rng.nextDouble() * 0.4,
        angle: i * sector + (rng.nextDouble() * 2 - 1) * sector * 0.15,
      ),
  ];
}

GroundPoint _polarPoint(
  GroundPoint center, {
  required double radius,
  required double angle,
}) =>
    (mx: center.mx + radius * cos(angle), my: center.my + radius * sin(angle));

/// Inside-or-on test against convex [poly], signed consistently with
/// [poly]'s own winding so it works whichever way round the vertices run —
/// mirrors the half-plane test [clipRingToConvex] itself clips with.
bool _isInsideOrOnConvex(GroundPoint p, List<GroundPoint> poly, double eps) {
  var area2 = 0.0;
  for (var i = 0; i < poly.length; i++) {
    final a = poly[i];
    final b = poly[(i + 1) % poly.length];
    area2 += a.mx * b.my - b.mx * a.my;
  }
  final sign = area2 >= 0 ? 1.0 : -1.0;
  for (var i = 0; i < poly.length; i++) {
    final a = poly[i];
    final b = poly[(i + 1) % poly.length];
    final side =
        sign * ((b.mx - a.mx) * (p.my - a.my) - (b.my - a.my) * (p.mx - a.mx));
    if (side < -eps) return false;
  }
  return true;
}

double _shoelaceArea(List<GroundPoint> points) {
  if (points.length < 3) return 0.0;
  var area2 = 0.0;
  for (var i = 0; i < points.length; i++) {
    final a = points[i];
    final b = points[(i + 1) % points.length];
    area2 += a.mx * b.my - b.mx * a.my;
  }
  return area2.abs() / 2;
}
