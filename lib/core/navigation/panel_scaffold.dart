import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:geo_social/core/navigation/panel_stack_provider.dart';
import 'package:geo_social/core/navigation/panel_ux_policy.dart';

/// Shared scaffold for panel-stack screens.
///
/// Derives its own chrome centrally so screens never wire X/back themselves: X
/// always collapses the whole stack to browse, and back (pop one level)
/// appears only once [PanelUxPolicy.showsBack] says the current depth warrants
/// it. Screens pass [title]/[trailing] content only; [onClose] is an escape
/// hatch for a screen that must intercept close for its own teardown (e.g. a
/// discard-confirmation guard) — even then, the navigation action it
/// eventually takes should still clear the whole surface.
///
/// No structural header bar: content bleeds flush to the sheet edges in a
/// single [CustomScrollView] driven by [scrollController] (the DSS controller
/// threaded in via the panel entry), and chrome floats over it as a separate
/// layer — back/close are scrim circles, not a pinned bar. [title], when
/// given, is content: it is prepended as the first sliver with top padding
/// that clears the floating chrome row, and scrolls away with the rest of
/// [slivers] like any other content.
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
    final stack = ref.read(panelStackProvider.notifier);
    final policy = ref.watch(panelUxPolicyProvider);
    final showsBack = policy.showsBack(depth);
    final close = onClose ?? stack.collapse;

    return Material(
      color: Theme.of(context).colorScheme.surface,
      child: Stack(
        children: [
          CustomScrollView(
            controller: scrollController,
            physics: const AlwaysScrollableScrollPhysics(),
            slivers: [
              if (title != null)
                SliverToBoxAdapter(
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(16, 56, 16, 8),
                    child: Text(
                      title!,
                      style: Theme.of(context).textTheme.titleLarge,
                    ),
                  ),
                ),
              ...slivers,
            ],
          ),
          if (showsBack)
            Positioned(
              top: 8,
              left: 8,
              child: PanelChromeButton(
                key: const Key('panel-chrome-back'),
                icon: Icons.arrow_back,
                onPressed: stack.pop,
              ),
            ),
          Positioned(
            top: 8,
            right: 8,
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                ?trailing,
                PanelChromeButton(
                  key: const Key('panel-chrome-close'),
                  icon: Icons.close,
                  onPressed: close,
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// Opacity a disabled [PanelChromeButton] renders at — dimmed rather than
/// removed, since the control (e.g. the post stepper at the end of the list)
/// stays in place as a stable landmark even with nothing to advance to.
const kChromeButtonDisabledOpacity = 0.4;

/// The floating scrim-circle chrome vocabulary: a translucent circle over
/// content, standing in for the structural header bars this app doesn't use.
/// Shared by non-scaffold panels (cluster/detail reuse it next).
class PanelChromeButton extends ConsumerWidget {
  const PanelChromeButton({
    super.key,
    required this.icon,
    required this.onPressed,
    this.tooltip,
    this.enabled = true,
  });

  final IconData icon;
  final VoidCallback onPressed;
  final String? tooltip;

  /// False renders the same circle dimmed and inert (see
  /// [kChromeButtonDisabledOpacity]) instead of hiding it.
  final bool enabled;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final policy = ref.watch(panelUxPolicyProvider);
    final button = Material(
      color: Colors.black.withValues(alpha: policy.chromeScrimOpacity),
      shape: const CircleBorder(),
      child: Opacity(
        opacity: enabled ? 1.0 : kChromeButtonDisabledOpacity,
        child: InkWell(
          customBorder: const CircleBorder(),
          onTap: enabled ? onPressed : null,
          child: SizedBox(
            width: 40,
            height: 40,
            child: Icon(icon, color: Colors.white),
          ),
        ),
      ),
    );
    return tooltip == null ? button : Tooltip(message: tooltip!, child: button);
  }
}
