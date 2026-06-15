import 'package:flutter/material.dart';

/// Shared scaffold for panel-stack screens.
///
/// Renders a single [CustomScrollView] driven by [scrollController] (the DSS
/// controller threaded in via [_panelEntry]). [header] is pinned via
/// [SliverPersistentHeader] so the close/back actions stay on screen as the
/// list scrolls. [slivers] are the screen's content.
///
/// [AlwaysScrollableScrollPhysics] ensures the sheet is draggable even when
/// content doesn't overflow — short lists and empty states can still be swiped
/// to dismiss. All drag logic lives here; screens never touch the controller.
class PanelScaffold extends StatelessWidget {
  const PanelScaffold({
    super.key,
    required this.header,
    required this.slivers,
    this.scrollController,
  });

  final Widget header;
  final List<Widget> slivers;
  final ScrollController? scrollController;

  @override
  Widget build(BuildContext context) {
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
