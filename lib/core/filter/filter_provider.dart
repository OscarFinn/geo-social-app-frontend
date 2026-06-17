import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:geo_social/core/filter/filter_state.dart';

class FilterNotifier extends Notifier<FilterState> {
  @override
  FilterState build() => const FilterState();

  void setSort(String sort) => state = state.copyWith(sort: sort);

  void setTimePreset(TimePreset preset) =>
      state = state.copyWith(timePreset: preset);

  void setMonths(List<int>? months) =>
      state = state.copyWith(months: months);

  void reset() => state = const FilterState();
}

final filterProvider = NotifierProvider<FilterNotifier, FilterState>(
  FilterNotifier.new,
  name: 'filter',
);
