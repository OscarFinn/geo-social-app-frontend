import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:geo_social/core/filter/filter_scope.dart';
import 'package:geo_social/core/filter/filter_state.dart';
import 'package:geo_social/core/filter/local_time_columns.dart';
import 'package:geo_social/core/models/near_point_columns.dart';
import 'package:geo_social/core/models/post_type.dart';

typedef _Row = ({
  String id,
  int publishedAt,
  bool isFriend,
  bool isOwn,
  PostType postType,
});

_Row _row(
  String id, {
  int publishedAt = 0,
  bool isFriend = false,
  bool isOwn = false,
  PostType postType = PostType.camera,
}) => (
  id: id,
  publishedAt: publishedAt,
  isFriend: isFriend,
  isOwn: isOwn,
  postType: postType,
);

NearPointColumns _columns(List<_Row> rows) {
  final n = rows.length;
  final flags = Uint8List(n);
  for (var i = 0; i < n; i++) {
    final r = rows[i];
    var f = 0;
    if (r.isFriend) f |= 1 << 0;
    if (r.isOwn) f |= 1 << 1;
    f |= (r.postType.index & 3) << 4;
    flags[i] = f;
  }
  return NearPointColumns(
    ids: [for (final r in rows) r.id],
    lats: Float64List(n),
    lngs: Float64List(n),
    scores: Int32List(n),
    publishedAtTimestamps: Int64List.fromList([
      for (final r in rows) r.publishedAt,
    ]),
    flags: flags,
  );
}

void main() {
  group('arcContains', () {
    test('non-wrapping arc matches the closed interval', () {
      expect(arcContains(5, 1, 10), isTrue);
      expect(arcContains(1, 1, 10), isTrue);
      expect(arcContains(10, 1, 10), isTrue);
      expect(arcContains(11, 1, 10), isFalse);
      expect(arcContains(0, 1, 10), isFalse);
    });

    test('wrapping arc matches both sides of the seam', () {
      expect(arcContains(365, 350, 10), isTrue);
      expect(arcContains(5, 350, 10), isTrue);
      expect(arcContains(180, 350, 10), isFalse);
    });

    test('a single-value arc (from == to) matches only that value', () {
      expect(arcContains(7, 7, 7), isTrue);
      expect(arcContains(6, 7, 7), isFalse);
      expect(arcContains(8, 7, 7), isFalse);
    });
  });

  group('scopeRowsFor — inactive filter', () {
    test('returns null for the default (inactive) filter', () {
      final near = _columns([_row('a')]);
      expect(scopeRowsFor(near, const FilterState()), isNull);
    });
  });

  group('scopeRowsFor — DateRangeLens', () {
    test('keeps rows with publishedAt inside the inclusive range', () {
      final near = _columns([
        _row('early', publishedAt: 100),
        _row('inRange', publishedAt: 150),
        _row('late', publishedAt: 300),
      ]);
      final filter = FilterState(lens: const DateRangeLens(120, 200));

      expect(scopeRowsFor(near, filter), [1]);
    });

    test('can return an empty scope when nothing matches', () {
      final near = _columns([_row('a', publishedAt: 100)]);
      final filter = FilterState(lens: const DateRangeLens(200, 300));

      final rows = scopeRowsFor(near, filter);

      expect(rows, isNotNull);
      expect(rows, isEmpty);
    });

    test('ignores an injected localTime entirely', () {
      final near = _columns([
        _row('a', publishedAt: 100),
        _row('b', publishedAt: 200),
      ]);
      // Deliberately mismatched length: indexing into this would throw a
      // RangeError, so a passing result proves DateRangeLens never touches it.
      final poisoned = LocalTimeColumns(
        doy366: Uint16List(0),
        minutesOfDay: Uint16List(0),
      );
      final filter = FilterState(lens: const DateRangeLens(150, 250));

      expect(scopeRowsFor(near, filter, localTime: poisoned), [1]);
    });
  });

  group('scopeRowsFor — TimeOfYearLens', () {
    test('matches an injected doy366 arc, including wraparound', () {
      final near = _columns([_row('a'), _row('b'), _row('c')]);
      final localTime = LocalTimeColumns(
        doy366: Uint16List.fromList([10, 200, 360]),
        minutesOfDay: Uint16List(3),
      );
      final filter = FilterState(lens: const TimeOfYearLens(350, 20));

      expect(scopeRowsFor(near, filter, localTime: localTime), [0, 2]);
    });

    test(
      'falls back to the production local-time derivation when none is injected',
      () {
        final near = _columns([_row('a', publishedAt: 0)]);
        // A full-year arc matches regardless of which zone toLocal() picks.
        final filter = FilterState(lens: const TimeOfYearLens(1, 366));

        expect(scopeRowsFor(near, filter), [0]);
      },
    );

    test('an arc covering only day 59 does not match a Feb-29 post', () {
      final near = _columns([_row('leap')]);
      final localTime = LocalTimeColumns(
        doy366: Uint16List.fromList([60]),
        minutesOfDay: Uint16List(1),
      );
      final filter = FilterState(lens: const TimeOfYearLens(59, 59));

      expect(scopeRowsFor(near, filter, localTime: localTime), isEmpty);
    });

    test('a wider arc (55..65) does match the Feb-29 post', () {
      final near = _columns([_row('leap')]);
      final localTime = LocalTimeColumns(
        doy366: Uint16List.fromList([60]),
        minutesOfDay: Uint16List(1),
      );
      final filter = FilterState(lens: const TimeOfYearLens(55, 65));

      expect(scopeRowsFor(near, filter, localTime: localTime), [0]);
    });
  });

  group('scopeRowsFor — TimeOfDayLens', () {
    test('matches an injected minutesOfDay arc, including wraparound', () {
      final near = _columns([_row('a'), _row('b'), _row('c')]);
      final localTime = LocalTimeColumns(
        doy366: Uint16List(3),
        minutesOfDay: Uint16List.fromList([1380, 30, 700]),
      );
      final filter = FilterState(lens: const TimeOfDayLens(1350, 60));

      expect(scopeRowsFor(near, filter, localTime: localTime), [0, 1]);
    });
  });

  group('scopeRowsFor — people modifier', () {
    test('mine keeps only own posts', () {
      final near = _columns([_row('own', isOwn: true), _row('other')]);
      final filter = const FilterState(people: PeopleScope.mine);

      expect(scopeRowsFor(near, filter), [0]);
    });

    test('friends keeps friend posts and own posts (own never disappears)', () {
      final near = _columns([
        _row('friend', isFriend: true),
        _row('own', isOwn: true),
        _row('stranger'),
      ]);
      final filter = const FilterState(people: PeopleScope.friends);

      expect(scopeRowsFor(near, filter), [0, 1]);
    });
  });

  group('scopeRowsFor — post type modifier', () {
    test('keeps only the matching post type', () {
      final near = _columns([
        _row('cam', postType: PostType.camera),
        _row('txt', postType: PostType.textOnly),
      ]);
      final filter = const FilterState(postType: PostType.textOnly);

      expect(scopeRowsFor(near, filter), [1]);
    });
  });

  group('scopeRowsFor — composition', () {
    test('lens and modifiers combine with AND', () {
      final near = _columns([
        _row('a', publishedAt: 100, isOwn: true, postType: PostType.camera),
        _row('b', publishedAt: 100, isOwn: false, postType: PostType.camera),
        _row('c', publishedAt: 999, isOwn: true, postType: PostType.camera),
        _row('d', publishedAt: 100, isOwn: true, postType: PostType.textOnly),
      ]);
      final filter = FilterState(
        lens: const DateRangeLens(50, 150),
        people: PeopleScope.mine,
        postType: PostType.camera,
      );

      expect(scopeRowsFor(near, filter), [0]);
    });
  });
}
