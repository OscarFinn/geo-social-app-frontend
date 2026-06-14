import 'package:flutter/material.dart';

/// Consistent header bar for panel-stack screens (no Scaffold/AppBar).
///
/// Pass [onBack] for drill-in screens (shows arrow_back).
/// Pass [onClose] for root screens (shows close).
/// [trailing] slots extra actions between the title and the close/back button.
class PanelHeader extends StatelessWidget {
  const PanelHeader({
    super.key,
    required this.title,
    this.onBack,
    this.onClose,
    this.trailing,
  });

  final String title;
  final VoidCallback? onBack;
  final VoidCallback? onClose;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    return SafeArea(
      bottom: false,
      child: SizedBox(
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
            Expanded(
              child: Text(
                title,
                style: Theme.of(context).textTheme.titleMedium,
              ),
            ),
            ?trailing,
            if (onClose != null)
              IconButton(
                icon: const Icon(Icons.close),
                onPressed: onClose,
              ),
          ],
        ),
      ),
    );
  }
}
