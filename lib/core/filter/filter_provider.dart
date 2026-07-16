import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:geo_social/core/filter/filter_state.dart';
import 'package:geo_social/core/models/post_type.dart';

class FilterNotifier extends Notifier<FilterState> {
  @override
  FilterState build() => const FilterState();

  void setLens(TimeLens? lens) => state = state.copyWith(lens: lens);

  void setPeople(PeopleScope people) => state = state.copyWith(people: people);

  void setPostType(PostType? postType) =>
      state = state.copyWith(postType: postType);

  void reset() => state = const FilterState();
}

final filterProvider = NotifierProvider<FilterNotifier, FilterState>(
  FilterNotifier.new,
  name: 'filter',
);
