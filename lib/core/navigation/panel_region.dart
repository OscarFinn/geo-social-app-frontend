import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:geo_social/core/navigation/panel_stack_provider.dart';
import 'package:geo_social/core/navigation/panel_ux_policy.dart';

/// Renders the panel stack over the map — the **top** entry only, with
/// system-back forwarded to [panelStackProvider].
///
/// The provider is the single source of truth for the stack; this widget just
/// reflects its top. Empty stack → nothing (browse). Deliberately **no nested
/// `Navigator`**: rendering only the top means there is no second stack to
/// keep in sync, so back handling is a single `PopScope` → `pop()` with no
/// dual-state ambiguity. Per-entry state that must survive a return — e.g. a
/// list's scroll position — is reconstructed from providers, not preserved
/// off-screen.

/// Padding above the grabber pill glyph itself.
const _kGrabberTopPadding = 8.0;

/// The grabber pill glyph's own height.
const _kGrabberPillHeight = 4.0;

/// Total vertical footprint of the floating pull tab, top edge to bottom
/// edge — chrome that must clear the tab (e.g. the post stepper's landing
/// alignment) reads this instead of duplicating the tab's own padding/height.
const kGrabberPillFootprint = _kGrabberTopPadding + _kGrabberPillHeight;

class PanelRegion extends ConsumerWidget {
  const PanelRegion({
    super.key,
    required this.builder,
    this.scrollController,
    this.onGrabberDragUpdate,
    this.onGrabberDragEnd,
  });

  final Widget Function(
    BuildContext context,
    PanelEntry entry,
    ScrollController? scrollController,
  )
  builder;

  /// The [ScrollController] from the enclosing [DraggableScrollableSheet],
  /// threaded through to each panel's scrollable so that dragging the list
  /// also drags the sheet.
  final ScrollController? scrollController;

  /// Fires with each frame's vertical drag delta (screen px, +down) while the
  /// pull tab is being dragged — null when the host doesn't wire the tab to a
  /// sheet (e.g. this widget's own tests, which only assert the pill's
  /// presence).
  final void Function(double deltaDy)? onGrabberDragUpdate;

  /// Fires once a pull-tab drag ends — the host snaps the sheet to its
  /// nearest detent, the same landing a direct sheet drag gets.
  final VoidCallback? onGrabberDragEnd;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final top = ref.watch(
      panelStackProvider.select((s) => s.isEmpty ? null : s.last),
    );
    if (top == null) return const SizedBox.shrink();

    final showGrabber = ref.watch(
      panelUxPolicyProvider.select((p) => p.showGrabber),
    );

    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) return;
        ref.read(panelStackProvider.notifier).pop();
      },
      // The Stack sits outside the KeyedSubtree: the grabber is chrome, not
      // panel content, so it has no stake in the per-entry identity keying
      // below — it floats over whichever entry happens to be on top.
      child: Stack(
        children: [
          // Keyed by the entry's own value: entries compare equal by
          // identity-carrying fields (ClusterEntry by seedId, UserProfileEntry
          // by userId), so a *different* entry of the same runtimeType gets a
          // fresh Element/State instead of silently reusing the outgoing one —
          // the mechanism behind the stale-cluster-list bug.
          KeyedSubtree(
            key: ValueKey(top),
            child: builder(context, top, scrollController),
          ),
          if (showGrabber)
            _GrabberPill(
              onDragUpdate: onGrabberDragUpdate,
              onDragEnd: onGrabberDragEnd,
            ),
        ],
      ),
    );
  }
}

/// Floating grip affordance at a sheet's top edge — chrome layered over
/// whatever the panel renders, never a structural header row that would
/// displace content. A real drag surface for the sheet (see
/// [PanelRegion.onGrabberDragUpdate]/[onGrabberDragEnd]): unlike the list's
/// own scroll-edge handoff, it drives the sheet from any list scroll
/// position. Drag only — deliberately wires no tap handler.
class _GrabberPill extends StatelessWidget {
  const _GrabberPill({this.onDragUpdate, this.onDragEnd});

  final void Function(double deltaDy)? onDragUpdate;
  final VoidCallback? onDragEnd;

  @override
  Widget build(BuildContext context) {
    return Positioned(
      top: 0,
      left: 0,
      right: 0,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onVerticalDragUpdate: (details) => onDragUpdate?.call(details.delta.dy),
        onVerticalDragEnd: (_) => onDragEnd?.call(),
        child: Padding(
          padding: const EdgeInsets.only(top: _kGrabberTopPadding),
          child: Center(
            child: Container(
              key: const Key('panel-grabber'),
              width: 36,
              height: _kGrabberPillHeight,
              decoration: BoxDecoration(
                color: Theme.of(
                  context,
                ).colorScheme.onSurfaceVariant.withValues(alpha: 0.4),
                borderRadius: BorderRadius.circular(2),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
