import 'package:geo_social/core/models/post_type.dart';

/// One time constraint a [FilterState] can apply — exactly one at a time
/// (a single nullable field on [FilterState], not a set of active lenses).
sealed class TimeLens {
  const TimeLens();
}

/// Inclusive UTC epoch-second range; no wraparound — a calendar range has a
/// genuine start and end, unlike the two circular lenses below.
class DateRangeLens extends TimeLens {
  const DateRangeLens(this.fromSeconds, this.toSeconds)
    : assert(fromSeconds <= toSeconds, 'fromSeconds must be <= toSeconds');

  final int fromSeconds;
  final int toSeconds;

  @override
  bool operator ==(Object other) =>
      other is DateRangeLens &&
      fromSeconds == other.fromSeconds &&
      toSeconds == other.toSeconds;

  @override
  int get hashCode => Object.hash(fromSeconds, toSeconds);
}

/// Leap-normalized day-of-year arc (1..366, see `local_time_columns.dart`).
/// [fromDoy] > [toDoy] crosses the Dec 31 → Jan 1 seam rather than being
/// invalid — a range spanning midwinter is exactly what that represents.
class TimeOfYearLens extends TimeLens {
  const TimeOfYearLens(this.fromDoy, this.toDoy);

  final int fromDoy;
  final int toDoy;

  @override
  bool operator ==(Object other) =>
      other is TimeOfYearLens &&
      fromDoy == other.fromDoy &&
      toDoy == other.toDoy;

  @override
  int get hashCode => Object.hash(fromDoy, toDoy);
}

/// Minutes-since-local-midnight arc (0..1439); [fromMinute] > [toMinute]
/// crosses local midnight the same way [TimeOfYearLens] crosses new year.
class TimeOfDayLens extends TimeLens {
  const TimeOfDayLens(this.fromMinute, this.toMinute);

  final int fromMinute;
  final int toMinute;

  @override
  bool operator ==(Object other) =>
      other is TimeOfDayLens &&
      fromMinute == other.fromMinute &&
      toMinute == other.toMinute;

  @override
  int get hashCode => Object.hash(fromMinute, toMinute);
}

/// Who a filter narrows visible posts down to. Composes with [TimeLens] and
/// [FilterState.postType] rather than being a lens itself.
enum PeopleScope { everyone, mine, friends }

/// The map/feed filter: at most one [TimeLens], a [PeopleScope], and an
/// optional [PostType] — all optional constraints that AND together (see
/// `filter_scope.dart` for the evaluator).
class FilterState {
  const FilterState({
    this.lens,
    this.people = PeopleScope.everyone,
    this.postType,
  });

  final TimeLens? lens;
  final PeopleScope people;
  final PostType? postType;

  /// True iff any constraint narrows the readable set below "everything" —
  /// callers (e.g. the clusters provider) use this to skip scope evaluation
  /// entirely on the common unfiltered path.
  bool get isActive =>
      lens != null || people != PeopleScope.everyone || postType != null;

  @override
  bool operator ==(Object other) =>
      other is FilterState &&
      lens == other.lens &&
      people == other.people &&
      postType == other.postType;

  @override
  int get hashCode => Object.hash(lens, people, postType);

  /// [lens] and [postType] default to a sentinel rather than `null` so that
  /// passing an explicit `null` clears the field, while omitting the
  /// argument keeps it — an ordinary `?? this.x` can't tell those apart.
  FilterState copyWith({
    Object? lens = _unset,
    PeopleScope? people,
    Object? postType = _unset,
  }) => FilterState(
    lens: identical(lens, _unset) ? this.lens : lens as TimeLens?,
    people: people ?? this.people,
    postType: identical(postType, _unset)
        ? this.postType
        : postType as PostType?,
  );
}

const _unset = Object();
