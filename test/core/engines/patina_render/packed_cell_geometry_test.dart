import 'package:flutter_test/flutter_test.dart';

import 'package:geo_social/core/engines/patina_render/packed_cell_geometry.dart';

void main() {
  group('PackedPolygons.fromFeatures', () {
    test('round-trips coords/ringStarts/featureRingStarts/classIds exactly '
        'for a multi-ring, multi-feature input', () {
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

      final packed = PackedPolygons.fromFeatures([
        (classId: 10, rings: [outer, hole]),
        (classId: 20, rings: [secondFeature]),
      ]);

      expect(
        packed.coords,
        equals(const [
          0.0, 0.0, 1.0, 0.0, 1.0, 1.0, //
          0.2, 0.2, 0.3, 0.2, 0.3, 0.3, //
          5.0, 5.0, 6.0, 5.0, 6.0, 6.0, 5.0, 6.0,
        ]),
      );
      expect(packed.ringStarts, equals(const [0, 6, 12]));
      expect(packed.featureRingStarts, equals(const [0, 2]));
      expect(packed.classIds, equals(const [10, 20]));
      expect(packed.isEmpty, isFalse);
    });

    test('byteSizeBytes is the sum of every underlying buffer\'s bytes', () {
      final packed = PackedPolygons.fromFeatures([
        (
          classId: 1,
          rings: [
            const [(mx: 0.0, my: 0.0), (mx: 1.0, my: 0.0), (mx: 1.0, my: 1.0)],
          ],
        ),
      ]);
      expect(
        packed.byteSizeBytes,
        packed.coords.lengthInBytes +
            packed.ringStarts.lengthInBytes +
            packed.featureRingStarts.lengthInBytes +
            packed.classIds.lengthInBytes,
      );
      // coords: 3 points * 2 * 8 bytes = 48; ringStarts: 1 * 4 = 4;
      // featureRingStarts: 1 * 4 = 4; classIds: 1 * 4 = 4.
      expect(packed.byteSizeBytes, 60);
    });

    test('an empty feature list packs to empty, zero-byte arrays', () {
      final packed = PackedPolygons.fromFeatures(const []);
      expect(packed.coords, isEmpty);
      expect(packed.ringStarts, isEmpty);
      expect(packed.featureRingStarts, isEmpty);
      expect(packed.classIds, isEmpty);
      expect(packed.isEmpty, isTrue);
      expect(packed.byteSizeBytes, 0);
    });
  });

  group('PackedLines.fromLines', () {
    test(
      'round-trips coords/lineStarts/classIds exactly for a multi-line input',
      () {
        const line0 = [(mx: 0.0, my: 0.0), (mx: 1.0, my: 1.0)];
        const line1 = [
          (mx: 2.0, my: 2.0),
          (mx: 3.0, my: 3.0),
          (mx: 4.0, my: 4.0),
        ];
        const line2 = [(mx: 5.0, my: 5.0), (mx: 6.0, my: 6.0)];

        final packed = PackedLines.fromLines([
          (classId: 1, points: line0),
          (classId: 2, points: line1),
          (classId: 3, points: line2),
        ]);

        expect(
          packed.coords,
          equals(const [
            0.0, 0.0, 1.0, 1.0, //
            2.0, 2.0, 3.0, 3.0, 4.0, 4.0, //
            5.0, 5.0, 6.0, 6.0,
          ]),
        );
        expect(packed.lineStarts, equals(const [0, 4, 10]));
        expect(packed.classIds, equals(const [1, 2, 3]));
        expect(packed.isEmpty, isFalse);
      },
    );

    test('byteSizeBytes is the sum of every underlying buffer\'s bytes', () {
      final packed = PackedLines.fromLines([
        (classId: 7, points: const [(mx: 0.0, my: 0.0), (mx: 1.0, my: 1.0)]),
      ]);
      expect(
        packed.byteSizeBytes,
        packed.coords.lengthInBytes +
            packed.lineStarts.lengthInBytes +
            packed.classIds.lengthInBytes,
      );
      // coords: 2 points * 2 * 8 bytes = 32; lineStarts: 1 * 4 = 4;
      // classIds: 1 * 4 = 4.
      expect(packed.byteSizeBytes, 40);
    });

    test('an empty line list packs to empty, zero-byte arrays', () {
      final packed = PackedLines.fromLines(const []);
      expect(packed.coords, isEmpty);
      expect(packed.lineStarts, isEmpty);
      expect(packed.classIds, isEmpty);
      expect(packed.isEmpty, isTrue);
      expect(packed.byteSizeBytes, 0);
    });
  });
}
