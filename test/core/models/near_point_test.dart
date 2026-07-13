import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:geo_social/core/models/near_point.dart';
import 'package:geo_social/core/models/near_point_columns.dart';

void main() {
  group('NearPoint.fromColumns', () {
    test('decodes publishedAt from unix seconds, not a year', () {
      // 2024-01-01T00:00:00Z.
      const publishedAtUnix = 1704067200;
      final cols = NearPointColumns(
        ids: const ['a'],
        lats: Float64List.fromList([51.5]),
        lngs: Float64List.fromList([-0.1]),
        scores: Int32List.fromList([1]),
        publishedAtTimestamps: Int64List.fromList([publishedAtUnix]),
        flags: Uint8List.fromList([0]),
      );

      final point = NearPoint.fromColumns(cols, 0);

      expect(point.publishedAt, DateTime.utc(2024, 1, 1));
    });
  });
}
