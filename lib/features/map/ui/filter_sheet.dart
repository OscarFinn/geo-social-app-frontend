import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:geo_social/core/filter/filter_state.dart';
import 'package:geo_social/core/filter/filter_provider.dart';

class FilterSheet extends ConsumerWidget {
  const FilterSheet({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final filter = ref.watch(filterProvider);
    final notifier = ref.read(filterProvider.notifier);

    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Text('Filters', style: Theme.of(context).textTheme.titleLarge),
                const Spacer(),
                if (!filter.isDefault)
                  TextButton(
                    onPressed: notifier.reset,
                    child: const Text('Reset'),
                  ),
              ],
            ),
            const SizedBox(height: 16),

            // Sort
            Text('Sort', style: Theme.of(context).textTheme.labelLarge),
            const SizedBox(height: 8),
            SegmentedButton<String>(
              segments: const [
                ButtonSegment(value: 'score', label: Text('Top')),
                ButtonSegment(value: 'new', label: Text('New')),
              ],
              selected: {filter.sort},
              onSelectionChanged: (v) => notifier.setSort(v.first),
            ),
            const SizedBox(height: 24),

            // Time
            Text('Time', style: Theme.of(context).textTheme.labelLarge),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              children: [
                for (final preset in TimePreset.values)
                  ChoiceChip(
                    label: Text(_presetLabel(preset)),
                    selected: filter.timePreset == preset,
                    onSelected: (_) => notifier.setTimePreset(preset),
                  ),
              ],
            ),
            const SizedBox(height: 24),

            // Months
            Text('Season', style: Theme.of(context).textTheme.labelLarge),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              children: [
                for (var m = 1; m <= 12; m++)
                  FilterChip(
                    label: Text(_monthLabel(m)),
                    selected: filter.months?.contains(m) ?? false,
                    onSelected: (selected) {
                      final current = List<int>.from(filter.months ?? []);
                      selected ? current.add(m) : current.remove(m);
                      notifier.setMonths(current.isEmpty ? null : current);
                    },
                  ),
              ],
            ),
            const SizedBox(height: 8),
          ],
        ),
      ),
    );
  }

  String _presetLabel(TimePreset preset) => switch (preset) {
        TimePreset.allTime => 'All time',
        TimePreset.today => 'Today',
        TimePreset.thisWeek => 'This week',
        TimePreset.thisMonth => 'This month',
        TimePreset.thisYear => 'This year',
      };

  String _monthLabel(int month) => [
        'Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun',
        'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec',
      ][month - 1];
}
