import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:geo_social/core/auth/auth_provider.dart';
import 'package:geo_social/core/engines/clustering/greedy_clusterer.dart'
    show ClusterSort;
import 'package:geo_social/core/filter/filter_provider.dart';
import 'package:geo_social/core/filter/filter_state.dart';
import 'package:geo_social/core/models/post_type.dart';
import 'package:geo_social/features/map/map_sort_provider.dart';

enum _LensKind { none, dateRange, timeOfYear, timeOfDay }

_LensKind _kindOf(TimeLens? lens) => switch (lens) {
  null => _LensKind.none,
  DateRangeLens() => _LensKind.dateRange,
  TimeOfYearLens() => _LensKind.timeOfYear,
  TimeOfDayLens() => _LensKind.timeOfDay,
};

TimeLens? _defaultLensFor(_LensKind kind) => switch (kind) {
  _LensKind.none => null,
  _LensKind.dateRange => DateRangeLens(
    _secondsForDaysBack(7),
    _secondsForDaysBack(0),
  ),
  _LensKind.timeOfYear => const TimeOfYearLens(1, 366),
  _LensKind.timeOfDay => const TimeOfDayLens(0, 1439),
};

int _secondsForDaysBack(int daysBack) =>
    DateTime.now()
        .subtract(Duration(days: daysBack))
        .toUtc()
        .millisecondsSinceEpoch ~/
    1000;

double _daysBack(int seconds) => DateTime.now()
    .difference(DateTime.fromMillisecondsSinceEpoch(seconds * 1000))
    .inDays
    .toDouble()
    .clamp(0, 365);

// DateRangeLens asserts from <= to; two independent sliders can't guarantee
// that ordering themselves, so every write normalizes it here instead.
DateRangeLens _normalizedDateRange(int a, int b) =>
    a <= b ? DateRangeLens(a, b) : DateRangeLens(b, a);

/// Throwaway dev controls for on-map feel-testing of the filter substrate —
/// plain Material, zero styling effort, ahead of the real carousel-of-lenses
/// design (`core/filter/context.md`).
class FilterSheet extends ConsumerWidget {
  const FilterSheet({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final filter = ref.watch(filterProvider);
    final filterNotifier = ref.read(filterProvider.notifier);
    final sort = ref.watch(mapSortProvider);
    final sortNotifier = ref.read(mapSortProvider.notifier);
    final kind = _kindOf(filter.lens);

    return SafeArea(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Text('Filters', style: Theme.of(context).textTheme.titleLarge),
                const Spacer(),
                if (filter.isActive || sort != ClusterSort.score)
                  TextButton(
                    onPressed: () {
                      filterNotifier.reset();
                      sortNotifier.setSort(ClusterSort.score);
                    },
                    child: const Text('Reset'),
                  ),
              ],
            ),
            const SizedBox(height: 16),

            Text('Sort', style: Theme.of(context).textTheme.labelLarge),
            const SizedBox(height: 8),
            SegmentedButton<ClusterSort>(
              segments: const [
                ButtonSegment(value: ClusterSort.score, label: Text('Top')),
                ButtonSegment(value: ClusterSort.recency, label: Text('New')),
              ],
              selected: {sort},
              onSelectionChanged: (v) => sortNotifier.setSort(v.first),
            ),
            const SizedBox(height: 24),

            Text('Lens', style: Theme.of(context).textTheme.labelLarge),
            const SizedBox(height: 8),
            SegmentedButton<_LensKind>(
              segments: const [
                ButtonSegment(value: _LensKind.none, label: Text('None')),
                ButtonSegment(
                  value: _LensKind.dateRange,
                  label: Text('Date range'),
                ),
                ButtonSegment(
                  value: _LensKind.timeOfYear,
                  label: Text('Time of year'),
                ),
                ButtonSegment(
                  value: _LensKind.timeOfDay,
                  label: Text('Time of day'),
                ),
              ],
              selected: {kind},
              onSelectionChanged: (v) =>
                  filterNotifier.setLens(_defaultLensFor(v.first)),
            ),
            const SizedBox(height: 8),
            ..._lensControls(filter.lens, filterNotifier),
            const SizedBox(height: 24),

            // Guests have no identity to scope by; evaluation ignores the
            // people scope while logged out (see ClustersNotifier), so the
            // control hides rather than presenting a dead switch.
            if (ref.watch(isAuthenticatedProvider)) ...[
              Text('People', style: Theme.of(context).textTheme.labelLarge),
              const SizedBox(height: 8),
              SegmentedButton<PeopleScope>(
                segments: const [
                  ButtonSegment(
                    value: PeopleScope.everyone,
                    label: Text('Everyone'),
                  ),
                  ButtonSegment(value: PeopleScope.mine, label: Text('Mine')),
                  ButtonSegment(
                    value: PeopleScope.friends,
                    label: Text('Friends'),
                  ),
                ],
                selected: {filter.people},
                onSelectionChanged: (v) => filterNotifier.setPeople(v.first),
              ),
              const SizedBox(height: 24),
            ],

            Text('Post type', style: Theme.of(context).textTheme.labelLarge),
            const SizedBox(height: 8),
            SegmentedButton<PostType?>(
              segments: [
                const ButtonSegment(value: null, label: Text('Any')),
                for (final t in PostType.values)
                  ButtonSegment(value: t, label: Text(t.name)),
              ],
              selected: {filter.postType},
              onSelectionChanged: (v) => filterNotifier.setPostType(v.first),
            ),
            const SizedBox(height: 8),
          ],
        ),
      ),
    );
  }

  List<Widget> _lensControls(TimeLens? lens, FilterNotifier notifier) {
    return switch (lens) {
      null => const [],
      DateRangeLens(:final fromSeconds, :final toSeconds) => [
        _cursorSlider(
          label: 'From (days back)',
          value: _daysBack(fromSeconds),
          min: 0,
          max: 365,
          onChanged: (v) => notifier.setLens(
            _normalizedDateRange(_secondsForDaysBack(v.round()), toSeconds),
          ),
        ),
        _cursorSlider(
          label: 'To (days back)',
          value: _daysBack(toSeconds),
          min: 0,
          max: 365,
          onChanged: (v) => notifier.setLens(
            _normalizedDateRange(fromSeconds, _secondsForDaysBack(v.round())),
          ),
        ),
      ],
      TimeOfYearLens(:final fromDoy, :final toDoy) => [
        _cursorSlider(
          label: 'From (day of year)',
          value: fromDoy.toDouble(),
          min: 1,
          max: 366,
          onChanged: (v) => notifier.setLens(TimeOfYearLens(v.round(), toDoy)),
        ),
        _cursorSlider(
          label: 'To (day of year)',
          value: toDoy.toDouble(),
          min: 1,
          max: 366,
          onChanged: (v) =>
              notifier.setLens(TimeOfYearLens(fromDoy, v.round())),
        ),
      ],
      TimeOfDayLens(:final fromMinute, :final toMinute) => [
        _cursorSlider(
          label: 'From (minute of day)',
          value: fromMinute.toDouble(),
          min: 0,
          max: 1439,
          onChanged: (v) =>
              notifier.setLens(TimeOfDayLens(v.round(), toMinute)),
        ),
        _cursorSlider(
          label: 'To (minute of day)',
          value: toMinute.toDouble(),
          min: 0,
          max: 1439,
          onChanged: (v) =>
              notifier.setLens(TimeOfDayLens(fromMinute, v.round())),
        ),
      ],
    };
  }

  Widget _cursorSlider({
    required String label,
    required double value,
    required double min,
    required double max,
    required ValueChanged<double> onChanged,
  }) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text('$label: ${value.round()}'),
        Slider(
          value: value.clamp(min, max),
          min: min,
          max: max,
          onChanged: onChanged,
        ),
      ],
    );
  }
}
