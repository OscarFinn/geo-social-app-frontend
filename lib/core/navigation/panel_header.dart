import 'package:flutter/material.dart';

/// Consistent header bar for panel-stack screens (no Scaffold/AppBar).
///
/// Pass [onBack] for drill-in screens (shows arrow_back).
/// Pass [onClose] for root screens (shows close).
/// [title] is optional — omit it for screens whose identity sits in the body.
/// [trailing] slots extra actions between the title and the close/back button.
class PanelHeader extends StatelessWidget {
  const PanelHeader({
    super.key,
    this.title,
    this.onBack,
    this.onClose,
    this.trailing,
  });

  final String? title;
  final VoidCallback? onBack;
  final VoidCallback? onClose;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      height: 56,
      child: Row(
        children: [
          if (onBack != null)
            IconButton(
              icon: const Icon(Icons.arrow_back),
              onPressed: onBack,
            )
          else
            const SizedBox(width: 16),
          if (title != null)
            Expanded(
              child: Text(
                title!,
                style: Theme.of(context).textTheme.titleMedium,
              ),
            )
          else
            const Spacer(),
          ?trailing,
          if (onClose != null)
            IconButton(
              icon: const Icon(Icons.close),
              onPressed: onClose,
            ),
        ],
      ),
    );
  }
}
