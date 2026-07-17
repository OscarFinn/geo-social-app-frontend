import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:geo_social/core/navigation/panel_stack_provider.dart';
import 'package:geo_social/core/navigation/panel_ux_policy.dart';

/// Renders the panel stack over the map — the **top** entry only, with
/// system-back forwarded to [panelStackProvider].
///
/// The provider is the single source of truth for the stack; this widget just
/// reflects its top. Empty stack → nothing (browse). Deliberately **no nested
/// `Navigator`**: rendering only the top means there is no second stack to keep
/// in sync, so back handling is a single `PopScope` → `pop()` with no
/// dual-state ambiguity. (Per-entry state that must survive a return — e.g. a
/// list's scroll position — is reconstructed from providers, not preserved
/// off-screen; see §12 of docs/panels_and_screens_plan.md.)
class PanelRegion extends ConsumerWidget {
  const PanelRegion({
    super.key,
    required this.builder,
    this.scrollController,
  });

  final Widget Function(
    BuildContext context,
    PanelEntry entry,
    ScrollController? scrollController,
  ) builder;

  /// The [ScrollController] from the enclosing [DraggableScrollableSheet],
  /// threaded through to each panel's scrollable so that dragging the list
  /// also drags the sheet.
  final ScrollController? scrollController;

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
          // Keyed by the entry's own value (docs/ux-guidelines.md §9): entries
          // compare equal by identity-carrying fields (ClusterEntry by seedId,
          // UserProfileEntry by userId), so a *different* entry of the same
          // runtimeType gets a fresh Element/State instead of silently reusing
          // the outgoing one — the mechanism behind the stale-cluster-list bug.
          KeyedSubtree(
            key: ValueKey(top),
            child: builder(context, top, scrollController),
          ),
          if (showGrabber) const _GrabberPill(),
        ],
      ),
    );
  }
}

/// Floating grip affordance at a sheet's top edge (docs/ux-guidelines.md §6)
/// — chrome layered over whatever the panel renders, never a structural
/// header row that would displace content.
class _GrabberPill extends StatelessWidget {
  const _GrabberPill();

  @override
  Widget build(BuildContext context) {
    return Positioned(
      top: 0,
      left: 0,
      right: 0,
      // Purely visual: the scroll-edge handoff owns dragging, so the pill
      // must never intercept the gestures meant for the sheet beneath it.
      child: IgnorePointer(
        child: Padding(
          padding: const EdgeInsets.only(top: 8),
          child: Center(
            child: Container(
              key: const Key('panel-grabber'),
              width: 36,
              height: 4,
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
