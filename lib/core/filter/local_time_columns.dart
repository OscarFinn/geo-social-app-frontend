/// Per-row local calendar-day and time-of-day columns, derived from each
/// near point's UTC publish instant — the input to [TimeOfYearLens] and
/// [TimeOfDayLens] arc matching in `filter_scope.dart`.
library;

import 'dart:typed_data';

import 'package:geo_social/core/models/near_point_columns.dart';

/// One entry per near-point row: [doy366] is the leap-normalized day of year
/// (1..366, see [deriveLocalTimeColumns]), [minutesOfDay] is minutes since
/// local midnight (0..1439).
class LocalTimeColumns {
  const LocalTimeColumns({required this.doy366, required this.minutesOfDay});

  final Uint16List doy366;
  final Uint16List minutesOfDay;
}

/// Cumulative day count before each month in a leap year (Jan=0, Feb=31,
/// Mar=60, ...) — the fixed basis [_leapDoy] reads off, independent of which
/// year a given post actually falls in.
const _cumulativeDaysBeforeMonth = [
  0,
  31,
  60,
  91,
  121,
  152,
  182,
  213,
  244,
  274,
  305,
  335,
];

int _leapDoy(int month, int day) => _cumulativeDaysBeforeMonth[month - 1] + day;

DateTime _defaultLocalize(int seconds) =>
    DateTime.fromMillisecondsSinceEpoch(seconds * 1000, isUtc: true).toLocal();

/// Derives [LocalTimeColumns] from raw UTC epoch-second [seconds]. [localize]
/// is an injectable seam converting a UTC instant to its local wall-clock
/// `DateTime` — tests pin fixed offsets through it instead of depending on
/// the host machine's timezone; the default is the real `toLocal()`
/// conversion.
///
/// A post's local time is the wall-clock time in effect *at the instant it
/// was posted*, not a conversion using whatever offset applies when this
/// runs. Readers stand within 500m of the pin, so device tz at read time and
/// pin tz at write time coincide; a post made at 8pm during daylight savings
/// must stay an 8pm post regardless of the reader's current DST state.
///
/// [doy366] encodes the calendar date as if every year were a leap year —
/// Feb 28 is always 59, Feb 29 always 60, Mar 1 always 61 — so the same
/// calendar day gets the same number every year, rather than shifting by one
/// after a leap day depending on which year a post happens to fall in.
LocalTimeColumns deriveLocalTimeColumns(
  Int64List seconds, {
  DateTime Function(int seconds)? localize,
}) {
  final toLocal = localize ?? _defaultLocalize;
  final n = seconds.length;
  final doy366 = Uint16List(n);
  final minutesOfDay = Uint16List(n);
  for (var i = 0; i < n; i++) {
    final local = toLocal(seconds[i]);
    doy366[i] = _leapDoy(local.month, local.day);
    minutesOfDay[i] = local.hour * 60 + local.minute;
  }
  return LocalTimeColumns(doy366: doy366, minutesOfDay: minutesOfDay);
}

final _cache = Expando<LocalTimeColumns>();

/// [near]'s [LocalTimeColumns], derived once per instance and cached — the
/// production entry point `filter_scope.dart` falls back to when a circular
/// lens is active and no test double was injected. Derivation is lazy
/// because most filter states never touch it, and near-point sets can run
/// into six figures of rows.
LocalTimeColumns localTimeColumnsFor(NearPointColumns near) {
  return _cache[near] ??= deriveLocalTimeColumns(near.publishedAtTimestamps);
}
