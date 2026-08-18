import 'package:flutter/material.dart';

import 'package:geo_social/core/models/visibility.dart' as model;

String _label(model.Visibility v) => switch (v) {
  model.Visibility.public => 'Public',
  model.Visibility.friends => 'Friends',
  model.Visibility.private => 'Private',
};

/// The compose panel's visibility control: a single button showing the
/// current setting, which on tap stacks the three choices vertically above
/// it, sharing its left edge. The stack floats over whatever is behind it —
/// an [OverlayEntry], not a layout sibling — so nothing below moves and the
/// panel never resizes.
///
/// Icon-then-name is the target design, but the icons don't exist yet — every
/// choice (and the collapsed button) shows its name alone until they do.
class ComposeVisibilityControl extends StatefulWidget {
  const ComposeVisibilityControl({
    super.key,
    required this.value,
    required this.onChanged,
  });

  final model.Visibility value;
  final ValueChanged<model.Visibility> onChanged;

  @override
  State<ComposeVisibilityControl> createState() =>
      _ComposeVisibilityControlState();
}

class _ComposeVisibilityControlState extends State<ComposeVisibilityControl> {
  final _layerLink = LayerLink();
  OverlayEntry? _entry;

  @override
  void dispose() {
    _closeStack();
    super.dispose();
  }

  void _closeStack() {
    _entry?.remove();
    _entry = null;
  }

  void _pick(model.Visibility v) {
    _closeStack();
    widget.onChanged(v);
  }

  void _openStack() {
    _entry = OverlayEntry(
      builder: (context) => Stack(
        children: [
          // Consumes the first tap outside the stack to close it, without
          // dimming or otherwise touching what's behind it.
          Positioned.fill(
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: _closeStack,
            ),
          ),
          CompositedTransformFollower(
            link: _layerLink,
            targetAnchor: Alignment.topLeft,
            followerAnchor: Alignment.bottomLeft,
            child: Material(
              color: Theme.of(context).colorScheme.surface,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  for (final v in model.Visibility.values)
                    TextButton(
                      onPressed: () => _pick(v),
                      child: Text(_label(v)),
                    ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
    Overlay.of(context).insert(_entry!);
  }

  void _toggle() {
    if (_entry != null) {
      _closeStack();
    } else {
      _openStack();
    }
  }

  @override
  Widget build(BuildContext context) {
    return CompositedTransformTarget(
      link: _layerLink,
      child: TextButton(
        onPressed: _toggle,
        child: Text(_label(widget.value)),
      ),
    );
  }
}
