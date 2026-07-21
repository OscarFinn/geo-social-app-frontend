import 'package:flutter_test/flutter_test.dart';
import 'package:geo_social/core/utils/time_utils.dart';

void main() {
  group('formatRelative', () {
    group('given a post created less than a minute ago', () {
      test('when formatted, then returns "just now"', () {
        final now = DateTime(2026, 5, 23, 14, 0);
        expect(
          formatRelative(now.subtract(const Duration(seconds: 30)), now: now),
          'just now',
        );
      });
    });

    group('given a post created minutes ago', () {
      test('when formatted, then returns minutes', () {
        final now = DateTime(2026, 5, 23, 14, 0);
        expect(
          formatRelative(DateTime(2026, 5, 23, 13, 55), now: now),
          '5m ago',
        );
      });

      test('when formatted at 59 minutes, then still returns minutes', () {
        final now = DateTime(2026, 5, 23, 14, 0);
        expect(
          formatRelative(DateTime(2026, 5, 23, 13, 1), now: now),
          '59m ago',
        );
      });

      test('when formatted at exactly 60 minutes, then switches to hours', () {
        final now = DateTime(2026, 5, 23, 14, 0);
        expect(
          formatRelative(DateTime(2026, 5, 23, 13, 0), now: now),
          '1h ago',
        );
      });
    });

    group('given a post created hours ago', () {
      test('when formatted, then returns hours', () {
        final now = DateTime(2026, 5, 23, 14, 0);
        expect(
          formatRelative(DateTime(2026, 5, 23, 11, 0), now: now),
          '3h ago',
        );
      });

      test('when formatted at 23 hours, then still returns hours', () {
        final now = DateTime(2026, 5, 23, 14, 0);
        expect(
          formatRelative(DateTime(2026, 5, 22, 15, 0), now: now),
          '23h ago',
        );
      });

      test('when formatted at exactly 24 hours, then switches to days', () {
        final now = DateTime(2026, 5, 23, 14, 0);
        expect(
          formatRelative(DateTime(2026, 5, 22, 14, 0), now: now),
          '1d ago',
        );
      });
    });

    group('given a post created days ago', () {
      test('when formatted, then returns days', () {
        final now = DateTime(2026, 5, 23, 14, 0);
        expect(
          formatRelative(DateTime(2026, 5, 13, 14, 0), now: now),
          '10d ago',
        );
      });

      test('when formatted at 56 days, then still returns days', () {
        final now = DateTime(2026, 5, 23, 14, 0);
        expect(
          formatRelative(DateTime(2026, 3, 28, 14, 0), now: now),
          '56d ago',
        );
      });
    });

    group('given a post created just under a year ago', () {
      test(
        'when formatted one minute before the anniversary, then returns days',
        () {
          final post = DateTime(2025, 5, 23, 14, 0);
          final now = DateTime(2026, 5, 23, 13, 59);
          expect(formatRelative(post, now: now), '364d ago');
        },
      );
    });

    group('given a post created exactly a year ago', () {
      test('when formatted at the anniversary moment, then returns years', () {
        final post = DateTime(2025, 5, 23, 14, 0);
        final now = DateTime(2026, 5, 23, 14, 0);
        expect(formatRelative(post, now: now), '1y ago');
      });
    });

    group('given a post created on the next day past the anniversary', () {
      test('when formatted any time that day, then returns years', () {
        final post = DateTime(2025, 5, 23, 14, 0);
        final now = DateTime(2026, 5, 24, 0, 1);
        expect(formatRelative(post, now: now), '1y ago');
      });
    });

    group('given a post created over a year ago', () {
      test('when formatted, then returns years', () {
        final post = DateTime(2024, 1, 1, 12, 0);
        final now = DateTime(2026, 5, 23, 14, 0);
        expect(formatRelative(post, now: now), '2y ago');
      });
    });

    group('given a post created on a leap day', () {
      test(
        'when formatted any time on Mar 1 the following year, then returns years',
        () {
          final post = DateTime(2028, 2, 29, 20, 0);
          final now = DateTime(2029, 3, 1, 4, 6);
          expect(formatRelative(post, now: now), '1y ago');
        },
      );

      test(
        'when formatted on Feb 28 the following year, then returns days',
        () {
          final post = DateTime(2028, 2, 29, 8, 0);
          final now = DateTime(2029, 2, 28, 23, 59);
          expect(formatRelative(post, now: now), contains('d ago'));
        },
      );
    });

    group('given a post spanning a leap day in the count', () {
      test(
        'when formatted across Feb 29 in a leap year, then counts 29 days for February',
        () {
          // 2028 is a leap year — Feb has 29 days
          // Jan 15 → March 15 = 16 (rest of Jan) + 29 (Feb) + 15 (Mar) = 60 days
          final post = DateTime(2028, 1, 15, 10, 0);
          final now = DateTime(2028, 3, 15, 10, 0);
          expect(formatRelative(post, now: now), '60d ago');
        },
      );

      test(
        'when formatted across February in a non-leap year, then counts 28 days for February',
        () {
          // 2026 is not a leap year — Feb has 28 days
          // Jan 15 → March 15 = 16 + 28 + 15 = 59 days
          final post = DateTime(2026, 1, 15, 10, 0);
          final now = DateTime(2026, 3, 15, 10, 0);
          expect(formatRelative(post, now: now), '59d ago');
        },
      );
    });

    group('given a post spanning a BST daylight savings boundary', () {
      test(
        'when formatted after spring forward at the same time of day, then returns calendar days',
        () {
          // UK clocks spring forward on March 29 2026 — that day is 23 elapsed hours
          // March 28 → May 23 = 3 (rest of Mar) + 30 (Apr) + 23 (May) = 56 calendar days
          // A naive elapsed-hours count would give 55 due to the lost hour
          final post = DateTime(2026, 3, 28, 14, 0);
          final now = DateTime(2026, 5, 23, 14, 0);
          expect(formatRelative(post, now: now), '56d ago');
        },
      );
    });

    group('given a post spanning a US Eastern daylight savings boundary', () {
      test(
        'when formatted after spring forward at the same time of day, then returns calendar days',
        () {
          // US Eastern springs forward second Sunday of March (March 8 2026)
          // March 7 → May 23 = 24 (rest of Mar) + 30 (Apr) + 23 (May) = 77 calendar days
          final post = DateTime(2026, 3, 7, 14, 0);
          final now = DateTime(2026, 5, 23, 14, 0);
          expect(formatRelative(post, now: now), '77d ago');
        },
      );
    });
  });

  group('formatAbsolute', () {
    test('when formatted, then returns day month year and time', () {
      expect(
        formatAbsolute(DateTime(2025, 3, 14, 10, 30)),
        '14 Mar 2025 10:30',
      );
    });

    test('when minutes are single digit, then zero-pads the minutes', () {
      expect(formatAbsolute(DateTime(2025, 3, 14, 9, 5)), '14 Mar 2025 09:05');
    });

    test('when hours are single digit, then zero-pads the hours', () {
      expect(formatAbsolute(DateTime(2025, 3, 14, 8, 0)), '14 Mar 2025 08:00');
    });
  });
}
