import 'package:flutter/foundation.dart';

enum TimePreset { allTime, today, thisWeek, thisMonth, thisYear }

class FilterState {
  const FilterState({
    this.sort = 'score',
    this.timePreset = TimePreset.allTime,
    this.months,
  });

  final String sort;
  final TimePreset timePreset;
  final List<int>? months;

  String? get from {
    final now = DateTime.now();
    return switch (timePreset) {
      TimePreset.allTime => null,
      TimePreset.today =>
        DateTime(now.year, now.month, now.day).toUtc().toIso8601String(),
      TimePreset.thisWeek =>
        now.subtract(const Duration(days: 7)).toUtc().toIso8601String(),
      TimePreset.thisMonth =>
        DateTime(now.year, now.month, 1).toUtc().toIso8601String(),
      TimePreset.thisYear =>
        DateTime(now.year, 1, 1).toUtc().toIso8601String(),
    };
  }

  bool get isDefault =>
      sort == 'score' && timePreset == TimePreset.allTime && months == null;

  @override
  bool operator ==(Object other) =>
      other is FilterState &&
      sort == other.sort &&
      timePreset == other.timePreset &&
      listEquals(months, other.months);

  @override
  int get hashCode => Object.hash(sort, timePreset, Object.hashAll(months ?? []));

  FilterState copyWith({
    String? sort,
    TimePreset? timePreset,
    Object? months = _unset,
  }) =>
      FilterState(
        sort: sort ?? this.sort,
        timePreset: timePreset ?? this.timePreset,
        months: identical(months, _unset) ? this.months : months as List<int>?,
      );
}

const _unset = Object();
