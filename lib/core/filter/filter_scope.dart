/// Evaluates a [FilterState] over [NearPointColumns] into the row-index
/// scope `ClustersNotifier` hands the clustering worker as
/// `ClusterRequest.scopeRows`.
library;

import 'dart:typed_data';

import 'package:geo_social/core/filter/filter_state.dart';
import 'package:geo_social/core/filter/local_time_columns.dart';
import 'package:geo_social/core/models/near_point_columns.dart';

/// Inclusive arc membership on a circular domain: a normal closed interval
/// when the arc doesn't cross the domain's seam ([from] <= [to]), or the
/// two-sided union when it does (`v >= from || v <= to`) — e.g. Dec 20..Jan
/// 5, or 23:30..00:30.
bool arcContains(int v, int from, int to) =>
    from <= to ? v >= from && v <= to : v >= from || v <= to;

/// The ascending row indices of [near] matching [filter], or `null` when
/// [filter] is inactive — the caller's signal to skip scoping and cluster
/// every resident row exactly as before filtering existed. An empty
/// (non-null) result is valid: it means the filter matched nothing, and the
/// caller clusters nothing.
///
/// [localTime] lets tests inject fixed [LocalTimeColumns] for the two
/// circular lenses; production omits it and falls back to
/// [localTimeColumnsFor], derived lazily only when [filter.lens] actually
/// needs it.
Int32List? scopeRowsFor(
  NearPointColumns near,
  FilterState filter, {
  LocalTimeColumns? localTime,
}) {
  if (!filter.isActive) return null;

  final lens = filter.lens;
  final needsLocalTime = lens is TimeOfYearLens || lens is TimeOfDayLens;
  final local = needsLocalTime
      ? (localTime ?? localTimeColumnsFor(near))
      : null;

  bool matchesLens(int i) => switch (lens) {
    null => true,
    DateRangeLens(:final fromSeconds, :final toSeconds) =>
      near.publishedAtTimestamps[i] >= fromSeconds &&
          near.publishedAtTimestamps[i] <= toSeconds,
    TimeOfYearLens(:final fromDoy, :final toDoy) => arcContains(
      local!.doy366[i],
      fromDoy,
      toDoy,
    ),
    TimeOfDayLens(:final fromMinute, :final toMinute) => arcContains(
      local!.minutesOfDay[i],
      fromMinute,
      toMinute,
    ),
  };

  bool matchesPeople(int i) => switch (filter.people) {
    PeopleScope.everyone => true,
    PeopleScope.mine => near.isOwn(i),
    // Own posts stay visible under a friends filter — narrowing to your
    // circle must not make your own posts vanish.
    PeopleScope.friends => near.isFriend(i) || near.isOwn(i),
  };

  bool matchesPostType(int i) =>
      filter.postType == null || near.postType(i) == filter.postType;

  final rows = <int>[];
  for (var i = 0; i < near.length; i++) {
    if (matchesLens(i) && matchesPeople(i) && matchesPostType(i)) {
      rows.add(i);
    }
  }
  return Int32List.fromList(rows);
}
