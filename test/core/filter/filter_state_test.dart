import 'package:flutter_test/flutter_test.dart';
import 'package:geo_social/core/filter/filter_state.dart';
import 'package:geo_social/core/models/post_type.dart';

void main() {
  group('TimeLens value equality', () {
    test('DateRangeLens compares by from/to', () {
      expect(const DateRangeLens(1, 2), const DateRangeLens(1, 2));
      expect(const DateRangeLens(1, 2), isNot(const DateRangeLens(1, 3)));
      expect(
        const DateRangeLens(1, 2).hashCode,
        const DateRangeLens(1, 2).hashCode,
      );
    });

    test('DateRangeLens asserts from <= to', () {
      expect(() => DateRangeLens(5, 4), throwsA(isA<AssertionError>()));
      expect(() => DateRangeLens(4, 4), returnsNormally);
    });

    test(
      'TimeOfYearLens allows from > to (wraparound) and compares by value',
      () {
        expect(const TimeOfYearLens(350, 10), const TimeOfYearLens(350, 10));
        expect(
          const TimeOfYearLens(350, 10),
          isNot(const TimeOfYearLens(10, 350)),
        );
      },
    );

    test(
      'TimeOfDayLens allows from > to (wraparound) and compares by value',
      () {
        expect(const TimeOfDayLens(1380, 60), const TimeOfDayLens(1380, 60));
        expect(
          const TimeOfDayLens(1380, 60),
          isNot(const TimeOfDayLens(60, 1380)),
        );
      },
    );

    test('different lens kinds with the same numbers are not equal', () {
      expect(const DateRangeLens(1, 2), isNot(const TimeOfYearLens(1, 2)));
    });
  });

  group('FilterState.isActive', () {
    test('default state is inactive', () {
      expect(const FilterState().isActive, isFalse);
    });

    test('a lens makes it active', () {
      expect(const FilterState(lens: TimeOfDayLens(0, 60)).isActive, isTrue);
    });

    test('a non-everyone people scope makes it active', () {
      expect(const FilterState(people: PeopleScope.mine).isActive, isTrue);
    });

    test('a post type makes it active', () {
      expect(const FilterState(postType: PostType.camera).isActive, isTrue);
    });
  });

  group('FilterState equality', () {
    test('equal field values compare equal and hash equal', () {
      const a = FilterState(
        lens: TimeOfYearLens(1, 60),
        people: PeopleScope.friends,
        postType: PostType.album,
      );
      const b = FilterState(
        lens: TimeOfYearLens(1, 60),
        people: PeopleScope.friends,
        postType: PostType.album,
      );
      expect(a, b);
      expect(a.hashCode, b.hashCode);
    });

    test('a different lens makes two states unequal', () {
      const a = FilterState(lens: TimeOfYearLens(1, 60));
      const b = FilterState(lens: TimeOfYearLens(1, 61));
      expect(a, isNot(b));
    });

    test('a different people scope makes two states unequal', () {
      const a = FilterState(people: PeopleScope.mine);
      const b = FilterState(people: PeopleScope.friends);
      expect(a, isNot(b));
    });

    test('a different post type makes two states unequal', () {
      const a = FilterState(postType: PostType.camera);
      const b = FilterState(postType: PostType.album);
      expect(a, isNot(b));
    });

    test('used as a record field, equal FilterStates make equal records', () {
      const a = FilterState(people: PeopleScope.mine);
      const b = FilterState(people: PeopleScope.mine);
      expect((sort: 1, filter: a), (sort: 1, filter: b));
    });
  });

  group('FilterState.copyWith', () {
    test('copyWith with no arguments returns an equal state', () {
      const original = FilterState(
        lens: TimeOfDayLens(0, 60),
        people: PeopleScope.mine,
        postType: PostType.textOnly,
      );
      expect(original.copyWith(), original);
    });

    test('copyWith(lens: ...) replaces an existing lens', () {
      const original = FilterState(lens: TimeOfDayLens(0, 60));
      final updated = original.copyWith(lens: const TimeOfYearLens(1, 2));
      expect(updated.lens, const TimeOfYearLens(1, 2));
    });

    test('copyWith(lens: null) clears an existing lens', () {
      const original = FilterState(lens: TimeOfDayLens(0, 60));
      expect(original.copyWith(lens: null).lens, isNull);
    });

    test('copyWith(postType: null) clears an existing post type', () {
      const original = FilterState(postType: PostType.camera);
      expect(original.copyWith(postType: null).postType, isNull);
    });

    test('copyWith replaces people', () {
      const original = FilterState();
      expect(
        original.copyWith(people: PeopleScope.friends).people,
        PeopleScope.friends,
      );
    });
  });
}
