import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:geo_social/core/filter/local_time_columns.dart';
import 'package:geo_social/core/models/near_point_columns.dart';

DateTime _identityLocalize(int seconds) =>
    DateTime.fromMillisecondsSinceEpoch(seconds * 1000, isUtc: true);

int _utcSeconds(int y, int m, int d, [int hh = 0, int mm = 0]) =>
    DateTime.utc(y, m, d, hh, mm).millisecondsSinceEpoch ~/ 1000;

void main() {
  group('deriveLocalTimeColumns — wall clock at write', () {
    test(
      'each instant keeps the wall-clock offset in effect at its own write '
      'time, not a single shared offset',
      () {
        // A post written under a +1h ("summer") offset and one written under
        // a +0h ("winter") offset both land on 20:00 local — proof the
        // offset applied is the one in effect at that instant, not whatever
        // offset is "current" when the columns are derived.
        final summerSeconds = _utcSeconds(2026, 7, 15, 19, 0);
        final winterSeconds = _utcSeconds(2026, 1, 15, 20, 0);

        DateTime localize(int seconds) {
          final offsetHours = seconds == summerSeconds ? 1 : 0;
          return DateTime.fromMillisecondsSinceEpoch(
            seconds * 1000,
            isUtc: true,
          ).add(Duration(hours: offsetHours));
        }

        final cols = deriveLocalTimeColumns(
          Int64List.fromList([summerSeconds, winterSeconds]),
          localize: localize,
        );

        expect(cols.minutesOfDay[0], 20 * 60);
        expect(cols.minutesOfDay[1], 20 * 60);
      },
    );
  });

  group('deriveLocalTimeColumns — leap-normalized day of year', () {
    test('Feb 28 / Mar 1 map to 59/61 in both a leap and a non-leap year', () {
      for (final year in [2026, 2028]) {
        final cols = deriveLocalTimeColumns(
          Int64List.fromList([_utcSeconds(year, 2, 28), _utcSeconds(year, 3, 1)]),
          localize: _identityLocalize,
        );
        expect(cols.doy366[0], 59, reason: 'Feb 28, $year');
        expect(cols.doy366[1], 61, reason: 'Mar 1, $year');
      }
    });

    test('Feb 29 maps to 60 in a leap year', () {
      final cols = deriveLocalTimeColumns(
        Int64List.fromList([_utcSeconds(2028, 2, 29)]),
        localize: _identityLocalize,
      );
      expect(cols.doy366[0], 60);
    });

    test('Dec 31 maps to 366', () {
      final cols = deriveLocalTimeColumns(
        Int64List.fromList([_utcSeconds(2026, 12, 31)]),
        localize: _identityLocalize,
      );
      expect(cols.doy366[0], 366);
    });
  });

  group('deriveLocalTimeColumns — minute bounds', () {
    test('midnight is minute 0', () {
      final cols = deriveLocalTimeColumns(
        Int64List.fromList([_utcSeconds(2026, 6, 1, 0, 0)]),
        localize: _identityLocalize,
      );
      expect(cols.minutesOfDay[0], 0);
    });

    test('23:59 is minute 1439', () {
      final cols = deriveLocalTimeColumns(
        Int64List.fromList([_utcSeconds(2026, 6, 1, 23, 59)]),
        localize: _identityLocalize,
      );
      expect(cols.minutesOfDay[0], 1439);
    });
  });

  group('localTimeColumnsFor', () {
    test('caches per NearPointColumns instance', () {
      final near = NearPointColumns(
        ids: const ['a'],
        lats: Float64List.fromList([0]),
        lngs: Float64List.fromList([0]),
        scores: Int32List.fromList([0]),
        publishedAtTimestamps: Int64List.fromList([_utcSeconds(2026, 6, 1)]),
        flags: Uint8List(1),
      );

      final first = localTimeColumnsFor(near);
      final second = localTimeColumnsFor(near);
      expect(identical(first, second), isTrue);
    });

    test('two different instances derive independently', () {
      final nearA = NearPointColumns(
        ids: const ['a'],
        lats: Float64List.fromList([0]),
        lngs: Float64List.fromList([0]),
        scores: Int32List.fromList([0]),
        publishedAtTimestamps: Int64List.fromList([_utcSeconds(2026, 6, 1)]),
        flags: Uint8List(1),
      );
      final nearB = NearPointColumns(
        ids: const ['b'],
        lats: Float64List.fromList([0]),
        lngs: Float64List.fromList([0]),
        scores: Int32List.fromList([0]),
        publishedAtTimestamps: Int64List.fromList([_utcSeconds(2026, 12, 31)]),
        flags: Uint8List(1),
      );

      expect(
        identical(localTimeColumnsFor(nearA), localTimeColumnsFor(nearB)),
        isFalse,
      );
    });
  });
}
