import 'dart:math';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:geo_social/core/engines/clustering/zoom_radius.dart';
import 'package:geo_social/core/navigation/panel_stack_provider.dart';
import 'package:geo_social/features/posts/create_post_provider.dart';
import './map_focus_provider.dart';

/// Resolves how the map should behave for whatever surface is active — derived
/// from the pin state, the panel stack, and the active panel's focus. Pure: it
/// decides and never touches the controller, the gestures, or the scene. The
/// camera listener, the gesture lock, and the scene each read this instead of
/// re-deriving the same answer from the same three inputs.
class MapDirector {
  const MapDirector({
    this.locked = false,
    this.contentVisible = true,
    this.focalLat,
    this.focalLng,
    this.pinLat,
    this.pinLng,
    this.primaryId,
    this.highlightIds = const {},
    this.returnOnClose = false,
    this.clusterRenderBin,
  });

  /// Map gestures are disabled — any panel open, or the create-post surface active.
  final bool locked;

  /// Clusters and discovery are drawn. False while the create-post surface is
  /// active (placement or compose), where the map shows only the pin.
  final bool contentVisible;

  final double? focalLat;
  final double? focalLng;

  /// Committed pin coordinate, exposed only while composing (active && panel
  /// open) so the scene can render it as a map feature. Null during placement,
  /// where the pixel overlay owns the pin rendering.
  final double? pinLat;
  final double? pinLng;

  final String? primaryId;
  final Set<String> highlightIds;

  /// On dismiss, the camera returns to where it was before this surface opened.
  /// True for the create-post surface (cancel/save-draft); other surfaces stay.
  final bool returnOnClose;

  /// When a cluster panel is open, the scene renders clusters at this bin
  /// (openBin + 1) instead of the live camera bin. Null otherwise.
  final int? clusterRenderBin;

  @override
  bool operator ==(Object other) =>
      other is MapDirector &&
      other.locked == locked &&
      other.contentVisible == contentVisible &&
      other.focalLat == focalLat &&
      other.focalLng == focalLng &&
      other.pinLat == pinLat &&
      other.pinLng == pinLng &&
      other.primaryId == primaryId &&
      other.returnOnClose == returnOnClose &&
      other.clusterRenderBin == clusterRenderBin &&
      _setsEqual(other.highlightIds, highlightIds);

  @override
  int get hashCode => Object.hash(locked, contentVisible, focalLat, focalLng,
      pinLat, pinLng, primaryId, returnOnClose, clusterRenderBin,
      Object.hashAllUnordered(highlightIds));

  static bool _setsEqual(Set<String> a, Set<String> b) =>
      a.length == b.length && a.containsAll(b);
}

final mapDirectorProvider = Provider<MapDirector>(
  (ref) {
    final createPost = ref.watch(createPostProvider);
    final active = createPost.active;
    final top = ref.watch(
        panelStackProvider.select((s) => s.isEmpty ? null : s.last));
    final panelOpen = top != null;
    final focus = ref.watch(mapFocusProvider);

    // Focal point: suppressed during placement (active && no panel, since the
    // camera is owned by the pixel overlay); honoured during compose.
    final composing = active && panelOpen;
    final placing = active && !panelOpen;

    return MapDirector(
      locked: panelOpen || active,
      contentVisible: !active,
      focalLat: placing ? null : (composing ? createPost.lat : focus.lat),
      focalLng: placing ? null : (composing ? createPost.lng : focus.lng),
      // Pin shown as a map feature only while the compose panel is open;
      // during placement the pixel overlay handles it.
      pinLat: composing ? createPost.lat : null,
      pinLng: composing ? createPost.lng : null,
      primaryId: active ? null : focus.primaryId,
      highlightIds: active ? const {} : focus.highlightIds,
      returnOnClose: active,
      clusterRenderBin: top is ClusterEntry
          ? min(top.openBin + 1, kMaxZoomBin)
          : null,
    );
  },
  name: 'mapDirector',
);
