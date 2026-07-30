import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:geo_social/core/engines/map_render/preview_budget.dart';
import 'package:geo_social/core/engines/map_render/viewport_cull.dart';
import './camera_viewport_provider.dart';
import './clusters_provider.dart';

/// The current preview selection (see [selectPreviewSlots]), re-derived from
/// [clustersProvider] and [cameraViewportProvider] on every camera move or
/// recluster. Owns the stickiness memory [selectPreviewSlots] needs across
/// reselections — each call's slot map feeds the next one — so this is the
/// one place both the preview symbol layer and the thumbnail fetch provider
/// read, rather than each keeping its own copy that could drift out of sync.
class PreviewSelectionNotifier extends Notifier<PreviewSlotAssignment> {
  PreviewSelectionNotifier({
    this.budget = kDefaultPreviewBudget,
    this.stickinessMargin = kDefaultStickinessMargin,
  });

  final int budget;
  final int stickinessMargin;

  Map<String, int> _previousSlots = const {};

  @override
  PreviewSlotAssignment build() {
    final clusters = ref.watch(clustersProvider);
    final viewport = ref.watch(cameraViewportProvider);
    final visible = viewport == null
        ? clusters
        : cullClustersToBounds(clusters, viewport);

    // Tier ranking needs each cluster's drawn-frame rect, which takes a
    // settled camera pose no provider publishes yet; with no tiers passed,
    // every candidate ranks as inside and selection carries no screen
    // preference.
    final result = selectPreviewSlots(
      clusters: visible,
      previousSlots: _previousSlots,
      budget: budget,
      stickinessMargin: stickinessMargin,
    );
    _previousSlots = result.slots;
    return result;
  }
}

final previewSelectionProvider =
    NotifierProvider<PreviewSelectionNotifier, PreviewSlotAssignment>(
      PreviewSelectionNotifier.new,
      name: 'previewSelection',
    );
