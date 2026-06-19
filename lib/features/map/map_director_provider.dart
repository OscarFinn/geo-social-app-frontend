import 'dart:math';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:geo_social/core/engines/clustering/zoom_radius.dart';
import 'package:geo_social/core/navigation/panel_stack_provider.dart';
import 'package:geo_social/features/posts/pin_capture_provider.dart';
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
    this.primaryId,
    this.highlightIds = const {},
    this.returnOnClose = false,
    this.clusterRenderBin,
  });

  /// Map gestures are disabled — any panel open, or a pin being placed.
  final bool locked;

  /// Clusters and discovery are drawn. False during pin placement, where the
  /// map clears to the pin + ring alone.
  final bool contentVisible;

  final double? focalLat;
  final double? focalLng;
  final String? primaryId;
  final Set<String> highlightIds;

  /// On dismiss, the camera returns to where it was before this surface opened.
  /// True for pin placement (cancel/save-draft); other surfaces stay put.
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
      other.primaryId == primaryId &&
      other.returnOnClose == returnOnClose &&
      other.clusterRenderBin == clusterRenderBin &&
      _setsEqual(other.highlightIds, highlightIds);

  @override
  int get hashCode => Object.hash(locked, contentVisible, focalLat, focalLng,
      primaryId, returnOnClose, clusterRenderBin,
      Object.hashAllUnordered(highlightIds));

  static bool _setsEqual(Set<String> a, Set<String> b) =>
      a.length == b.length && a.containsAll(b);
}

final mapDirectorProvider = Provider<MapDirector>(
  (ref) {
    final pinActive = ref.watch(pinCaptureProvider.select((p) => p.active));
    final top = ref.watch(
        panelStackProvider.select((s) => s.isEmpty ? null : s.last));
    final panelOpen = top != null;
    final focus = ref.watch(mapFocusProvider);

    return MapDirector(
      locked: panelOpen || pinActive,
      contentVisible: !pinActive,
      focalLat: pinActive ? null : focus.lat,
      focalLng: pinActive ? null : focus.lng,
      primaryId: pinActive ? null : focus.primaryId,
      highlightIds: pinActive ? const {} : focus.highlightIds,
      returnOnClose: pinActive,
      clusterRenderBin: top is ClusterEntry
          ? min(top.openBin + 1, kMaxZoomBin)
          : null,
    );
  },
  name: 'mapDirector',
);
