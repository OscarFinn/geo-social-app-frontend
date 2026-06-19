import 'package:flutter/material.dart';

import 'package:geo_social/core/models/visibility.dart' as post_visibility;

class VisibilitySelector extends StatelessWidget {
  const VisibilitySelector({
    super.key,
    required this.value,
    required this.onChanged,
  });

  final post_visibility.Visibility value;
  final void Function(post_visibility.Visibility) onChanged;

  @override
  Widget build(BuildContext context) {
    return SegmentedButton<post_visibility.Visibility>(
      key: const Key('visibility-selector'),
      segments: const [
        ButtonSegment(
          value: post_visibility.Visibility.public,
          label: Text('Public'),
          icon: Icon(Icons.public),
        ),
        ButtonSegment(
          value: post_visibility.Visibility.friends,
          label: Text('Friends'),
          icon: Icon(Icons.group),
        ),
        ButtonSegment(
          value: post_visibility.Visibility.private,
          label: Text('Private'),
          icon: Icon(Icons.lock),
        ),
      ],
      selected: {value},
      onSelectionChanged: (selection) => onChanged(selection.first),
    );
  }
}
