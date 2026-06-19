import 'package:flutter_test/flutter_test.dart';
import 'package:geo_social/core/filter/filter_state.dart';

void main() {
  group('FilterState.from', () {
    test('allTime returns null', () {
      const f = FilterState(timePreset: TimePreset.allTime);
      expect(f.from, isNull);
    });

    test('today returns start of today in UTC', () {
      const f = FilterState(timePreset: TimePreset.today);
      final now = DateTime.now();
      final result = DateTime.parse(f.from!).toLocal();
      expect(result.year, now.year);
      expect(result.month, now.month);
      expect(result.day, now.day);
      expect(result.hour, 0);
      expect(result.minute, 0);
    });

    test('thisWeek returns a date 7 days ago', () {
      const f = FilterState(timePreset: TimePreset.thisWeek);
      final result = DateTime.parse(f.from!);
      final diff = DateTime.now().difference(result);
      expect(diff.inDays, closeTo(7, 1));
    });

    test('thisMonth returns first day of current month', () {
      const f = FilterState(timePreset: TimePreset.thisMonth);
      final now = DateTime.now();
      final result = DateTime.parse(f.from!).toLocal();
      expect(result.year, now.year);
      expect(result.month, now.month);
      expect(result.day, 1);
    });

    test('thisYear returns first day of current year', () {
      const f = FilterState(timePreset: TimePreset.thisYear);
      final now = DateTime.now();
      final result = DateTime.parse(f.from!);
      expect(result.year, now.year);
      expect(result.month, 1);
      expect(result.day, 1);
    });
  });

  group('FilterState.isDefault', () {
    test('default state is default', () {
      expect(const FilterState().isDefault, isTrue);
    });

    test('non-default sort is not default', () {
      expect(const FilterState(sort: 'new').isDefault, isFalse);
    });

    test('non-default time preset is not default', () {
      expect(const FilterState(timePreset: TimePreset.thisWeek).isDefault, isFalse);
    });

    test('months set is not default', () {
      expect(const FilterState(months: [6, 7, 8]).isDefault, isFalse);
    });
  });
}
