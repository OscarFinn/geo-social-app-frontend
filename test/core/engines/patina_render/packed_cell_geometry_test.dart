import 'dart:math';

import 'package:flutter_test/flutter_test.dart';

import 'package:geo_social/core/engines/patina_render/packed_cell_geometry.dart';

/// Half a grid step, widened by a tiny relative margin: quantising then
/// dequantising a coordinate that lands exactly on a rounding tie carries
/// its own double-precision rounding error on top of the exact half-step
/// bound (a few parts in 1e16 of [scale] — nowhere near the step itself).
double _halfStepTolerance(double scale) => scale / 2 * (1 + 1e-6);

void main() {
  group('PackedPolygons.fromFeatures', () {
    test('round-trips ringStarts/featureRingStarts/classIds exactly, in '
        'vertex units, and decodes coords back within half a grid step', () {
      const outer = [
        (mx: 0.0, my: 0.0),
        (mx: 1.0, my: 0.0),
        (mx: 1.0, my: 1.0),
      ];
      const hole = [(mx: 0.2, my: 0.2), (mx: 0.3, my: 0.2), (mx: 0.3, my: 0.3)];
      const secondFeature = [
        (mx: 5.0, my: 5.0),
        (mx: 6.0, my: 5.0),
        (mx: 6.0, my: 6.0),
        (mx: 5.0, my: 6.0),
      ];
      const bbox = (minX: 0.0, minY: 0.0, maxX: 6.0, maxY: 6.0);

      final packed = PackedPolygons.fromFeatures([
        (classId: 10, rings: [outer, hole]),
        (classId: 20, rings: [secondFeature]),
      ], bbox: bbox);

      expect(packed.ringStarts, equals(const [0, 3, 6]));
      expect(packed.featureRingStarts, equals(const [0, 2]));
      expect(packed.classIds, equals(const [10, 20]));
      expect(packed.isEmpty, isFalse);

      final expected = [
        for (final p in [...outer, ...hole, ...secondFeature]) ...[p.mx, p.my],
      ];
      final decoded = packed.decodeCoords();
      final toleranceX = _halfStepTolerance(packed.scaleX);
      final toleranceY = _halfStepTolerance(packed.scaleY);
      expect(decoded.length, expected.length);
      for (var i = 0; i < expected.length; i += 2) {
        expect(decoded[i], closeTo(expected[i], toleranceX));
        expect(decoded[i + 1], closeTo(expected[i + 1], toleranceY));
      }
    });

    test('coordAt decodes the same vertex decodeCoords places at that '
        'index', () {
      const bbox = (minX: 0.0, minY: 0.0, maxX: 1.0, maxY: 1.0);
      final packed = PackedPolygons.fromFeatures([
        (
          classId: 1,
          rings: [
            const [(mx: 0.1, my: 0.9), (mx: 0.4, my: 0.6), (mx: 0.7, my: 0.3)],
          ],
        ),
      ], bbox: bbox);

      final decoded = packed.decodeCoords();
      for (var v = 0; v < 3; v++) {
        final atIndex = packed.coordAt(v);
        expect(atIndex.x, decoded[v * 2]);
        expect(atIndex.y, decoded[v * 2 + 1]);
      }
    });

    test('byteSizeBytes is the buffers plus the 32-byte quantisation '
        'header', () {
      const bbox = (minX: 0.0, minY: 0.0, maxX: 1.0, maxY: 1.0);
      final packed = PackedPolygons.fromFeatures([
        (
          classId: 1,
          rings: [
            const [(mx: 0.0, my: 0.0), (mx: 1.0, my: 0.0), (mx: 1.0, my: 1.0)],
          ],
        ),
      ], bbox: bbox);
      expect(
        packed.byteSizeBytes,
        packed.coords.lengthInBytes +
            packed.ringStarts.lengthInBytes +
            packed.featureRingStarts.lengthInBytes +
            packed.classIds.lengthInBytes +
            32,
      );
      // coords: 3 points * 2 * 2 bytes (Uint16) = 12; ringStarts: 1*4=4;
      // featureRingStarts: 1*4=4; classIds: 1*4=4; header: 4 doubles*8=32.
      expect(packed.byteSizeBytes, 56);
    });

    test('an empty feature list packs to empty, zero-byte buffers plus the '
        'header', () {
      const bbox = (minX: 0.0, minY: 0.0, maxX: 1.0, maxY: 1.0);
      final packed = PackedPolygons.fromFeatures(const [], bbox: bbox);
      expect(packed.coords, isEmpty);
      expect(packed.ringStarts, isEmpty);
      expect(packed.featureRingStarts, isEmpty);
      expect(packed.classIds, isEmpty);
      expect(packed.isEmpty, isTrue);
      expect(packed.byteSizeBytes, 32);
    });

    test('a zero-extent axis quantises every vertex to grid index 0 and '
        'decodes back to the origin exactly', () {
      const bbox = (minX: 0.5, minY: 0.5, maxX: 0.5, maxY: 0.6);
      final packed = PackedPolygons.fromFeatures([
        (
          classId: 0,
          rings: [
            const [
              (mx: 0.5, my: 0.55),
              (mx: 0.5, my: 0.58),
              (mx: 0.5, my: 0.52),
            ],
          ],
        ),
      ], bbox: bbox);

      expect(packed.originX, 0.5);
      expect(packed.scaleX, 0.0);
      for (var i = 0; i < 3; i++) {
        expect(packed.coords[i * 2], 0);
        expect(packed.coordAt(i).x, 0.5);
      }
    });

    test('decoded vertices land within half a grid step of seeded random '
        'input rings inside a realistic res-9-sized cell bbox', () {
      final random = Random(20260724);
      const bbox = (
        minX: 0.512340,
        minY: 0.331200,
        maxX: 0.512344,
        maxY: 0.331204,
      ); // ~0.000004 mercator fraction extent per axis.
      final extentX = bbox.maxX - bbox.minX;
      final extentY = bbox.maxY - bbox.minY;

      List<({double mx, double my})> randomRing() => [
        for (var i = 0; i < 6; i++)
          (
            mx: bbox.minX + random.nextDouble() * extentX,
            my: bbox.minY + random.nextDouble() * extentY,
          ),
      ];

      final rings = [for (var r = 0; r < 8; r++) randomRing()];
      final packed = PackedPolygons.fromFeatures([
        for (final ring in rings) (classId: 0, rings: [ring]),
      ], bbox: bbox);

      final toleranceX = _halfStepTolerance(packed.scaleX);
      final toleranceY = _halfStepTolerance(packed.scaleY);
      var vertexIndex = 0;
      for (final ring in rings) {
        for (final point in ring) {
          final decoded = packed.coordAt(vertexIndex);
          expect(decoded.x, closeTo(point.mx, toleranceX));
          expect(decoded.y, closeTo(point.my, toleranceY));
          vertexIndex++;
        }
      }
    });
  });

  group('PackedLines.fromLines', () {
    test('round-trips lineStarts/classIds exactly, in vertex units, and '
        'decodes coords back within half a grid step', () {
      const line0 = [(mx: 0.0, my: 0.0), (mx: 1.0, my: 1.0)];
      const line1 = [
        (mx: 2.0, my: 2.0),
        (mx: 3.0, my: 3.0),
        (mx: 4.0, my: 4.0),
      ];
      const line2 = [(mx: 5.0, my: 5.0), (mx: 6.0, my: 6.0)];
      const bbox = (minX: 0.0, minY: 0.0, maxX: 6.0, maxY: 6.0);

      final packed = PackedLines.fromLines([
        (classId: 1, points: line0),
        (classId: 2, points: line1),
        (classId: 3, points: line2),
      ], bbox: bbox);

      expect(packed.lineStarts, equals(const [0, 2, 5]));
      expect(packed.classIds, equals(const [1, 2, 3]));
      expect(packed.isEmpty, isFalse);

      final expected = [
        for (final p in [...line0, ...line1, ...line2]) ...[p.mx, p.my],
      ];
      final decoded = packed.decodeCoords();
      final toleranceX = _halfStepTolerance(packed.scaleX);
      final toleranceY = _halfStepTolerance(packed.scaleY);
      expect(decoded.length, expected.length);
      for (var i = 0; i < expected.length; i += 2) {
        expect(decoded[i], closeTo(expected[i], toleranceX));
        expect(decoded[i + 1], closeTo(expected[i + 1], toleranceY));
      }
    });

    test('byteSizeBytes is the buffers plus the 32-byte quantisation '
        'header', () {
      const bbox = (minX: 0.0, minY: 0.0, maxX: 1.0, maxY: 1.0);
      final packed = PackedLines.fromLines([
        (classId: 7, points: const [(mx: 0.0, my: 0.0), (mx: 1.0, my: 1.0)]),
      ], bbox: bbox);
      expect(
        packed.byteSizeBytes,
        packed.coords.lengthInBytes +
            packed.lineStarts.lengthInBytes +
            packed.classIds.lengthInBytes +
            32,
      );
      // coords: 2 points * 2 * 2 bytes (Uint16) = 8; lineStarts: 1*4=4;
      // classIds: 1*4=4; header: 4 doubles*8=32.
      expect(packed.byteSizeBytes, 48);
    });

    test('an empty line list packs to empty, zero-byte buffers plus the '
        'header', () {
      const bbox = (minX: 0.0, minY: 0.0, maxX: 1.0, maxY: 1.0);
      final packed = PackedLines.fromLines(const [], bbox: bbox);
      expect(packed.coords, isEmpty);
      expect(packed.lineStarts, isEmpty);
      expect(packed.classIds, isEmpty);
      expect(packed.isEmpty, isTrue);
      expect(packed.byteSizeBytes, 32);
    });

    test('a zero-extent axis quantises every vertex to grid index 0 and '
        'decodes back to the origin exactly', () {
      const bbox = (minX: 0.2, minY: 0.4, maxX: 0.3, maxY: 0.4);
      final packed = PackedLines.fromLines([
        (classId: 0, points: const [(mx: 0.22, my: 0.4), (mx: 0.28, my: 0.4)]),
      ], bbox: bbox);

      expect(packed.originY, 0.4);
      expect(packed.scaleY, 0.0);
      for (var i = 0; i < 2; i++) {
        expect(packed.coords[i * 2 + 1], 0);
        expect(packed.coordAt(i).y, 0.4);
      }
    });
  });
}
