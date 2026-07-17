import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:geo_social/core/navigation/panel_header.dart';
import 'package:geo_social/core/navigation/panel_stack_provider.dart';
import 'package:geo_social/core/navigation/panel_ux_policy.dart';

/// Shared scaffold for panel-stack screens.
///
/// Derives its own chrome (docs/ux-guidelines.md §5, "Enforcement" —
/// centralised chrome wiring) so screens never wire X/back themselves: X
/// always collapses the whole stack to browse, and back (pop one level)
/// appears only once [PanelUxPolicy.showsBack] says the current depth
/// warrants it. Screens pass [title]/[trailing] content only; [onClose] is
/// an escape hatch for a screen that must intercept close for its own
/// teardown (e.g. a discard-confirmation guard) — even then, the navigation
/// action it eventually takes should still clear the whole surface.
///
/// Renders a single [CustomScrollView] driven by [scrollController] (the DSS
/// controller threaded in via the panel entry). The header is pinned via
/// [SliverPersistentHeader] so it stays on screen as the list scrolls.
/// [slivers] are the screen's content.
///
/// [AlwaysScrollableScrollPhysics] ensures the sheet is draggable even when
/// content doesn't overflow — short lists and empty states can still be swiped
/// to dismiss. All drag logic lives here; screens never touch the controller.
class PanelScaffold extends ConsumerWidget {
  const PanelScaffold({
    super.key,
    this.title,
    this.trailing,
    this.onClose,
    required this.slivers,
    this.scrollController,
  });

  final String? title;
  final Widget? trailing;
  final VoidCallback? onClose;
  final List<Widget> slivers;
  final ScrollController? scrollController;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final depth = ref.watch(panelStackProvider.select((s) => s.length));
    final policy = ref.watch(panelUxPolicyProvider);
    final stack = ref.read(panelStackProvider.notifier);

    final header = PanelHeader(
      title: title,
      trailing: trailing,
      onBack: policy.showsBack(depth) ? stack.pop : null,
      onClose: onClose ?? stack.collapse,
    );

    return Material(
      color: Theme.of(context).colorScheme.surface,
      child: CustomScrollView(
        controller: scrollController,
        physics: const AlwaysScrollableScrollPhysics(),
        slivers: [
          SliverPersistentHeader(
            pinned: true,
            delegate: _HeaderDelegate(
              child: header,
              height: 56.0,
              color: Theme.of(context).colorScheme.surface,
            ),
          ),
          ...slivers,
        ],
      ),
    );
  }
}

class _HeaderDelegate extends SliverPersistentHeaderDelegate {
  const _HeaderDelegate({
    required this.child,
    required this.height,
    required this.color,
  });

  final Widget child;
  final double height;
  final Color color;

  @override
  double get minExtent => height;

  @override
  double get maxExtent => height;

  @override
  Widget build(
    BuildContext context,
    double shrinkOffset,
    bool overlapsContent,
  ) {
    return SizedBox.expand(child: ColoredBox(color: color, child: child));
  }

  @override
  bool shouldRebuild(_HeaderDelegate old) =>
      old.child != child || old.height != height || old.color != color;
}
