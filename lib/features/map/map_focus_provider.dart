import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:geo_social/core/models/post.dart';

// ── MapFocus ────────────────────────────────────────────────────────────────
//
// Published by whichever panel entry is active (ClusterPanel, CellPanel, …).
// Consumed by map_screen to animate the camera and highlight markers.
//
// Pure Dart — no maplibre types. Coordinates are raw doubles so this layer
// stays testable without native plugins (per architecture rules).

class MapFocus {
  const MapFocus({
    this.lat,
    this.lng,
    this.extentMetres,
    this.primaryId,
    this.highlightIds = const {},
  });

  /// Camera target in card mode; null means "do nothing / return to default".
  final double? lat;
  final double? lng;

  /// Fit radius (metres) for a drill-in focal — null means a plain pan-only
  /// focal, where the camera keeps whatever zoom it's already at. Set only by
  /// cluster drill framing (see [MapFocusNotifier.centreOnPosition]); every
  /// other focal (post detail, profile) stays extent-less.
  final double? extentMetres;

  /// Post id for the single highlighted marker in card mode (hl = 2).
  final String? primaryId;

  /// Post ids visible in the list in list mode (hl = 1).
  final Set<String> highlightIds;

  static const empty = MapFocus();

  @override
  bool operator ==(Object other) =>
      other is MapFocus &&
      other.lat == lat &&
      other.lng == lng &&
      other.extentMetres == extentMetres &&
      other.primaryId == primaryId &&
      _setsEqual(other.highlightIds, highlightIds);

  @override
  int get hashCode => Object.hash(
        lat,
        lng,
        extentMetres,
        primaryId,
        Object.hashAllUnordered(highlightIds),
      );

  static bool _setsEqual(Set<String> a, Set<String> b) {
    if (a.length != b.length) return false;
    return a.containsAll(b);
  }
}

// ── MapFocusNotifier ──────────────────────────────────────────────────────

class MapFocusNotifier extends Notifier<MapFocus> {
  @override
  MapFocus build() => MapFocus.empty;

  /// Card mode: move camera to [post] and mark it as primary.
  void centreOnPost(Post post) {
    state = MapFocus(
      lat: post.lat,
      lng: post.lng,
      primaryId: post.id,
    );
  }

  /// Move camera to [lat]/[lng] without changing highlight state. Used by
  /// profile and cluster panels. [extentMetres], when given, asks the camera
  /// to zoom so a circle of that radius around [lat]/[lng] fits the visible
  /// band — a cluster drill framing its scope; omitted, this is a plain pan
  /// at whatever zoom the camera already has. [postId], when given, is
  /// carried as [MapFocus.primaryId] — post detail keeps this in sync with
  /// whichever sibling is on screen so a pop back to the list beneath it can
  /// restore scroll position to the same post (see [setPrimaryId]).
  void centreOnPosition(
    double lat,
    double lng, {
    double? extentMetres,
    String? postId,
  }) {
    state = MapFocus(lat: lat, lng: lng, extentMetres: extentMetres, primaryId: postId);
  }

  /// Overwrites [MapFocus.primaryId] only, leaving camera/highlight state
  /// untouched — used to hand a just-closed post detail's last-viewed post
  /// id to the list revealed beneath it, without re-deriving a fresh focus.
  void setPrimaryId(String? postId) {
    state = MapFocus(
      lat: state.lat,
      lng: state.lng,
      extentMetres: state.extentMetres,
      primaryId: postId,
      highlightIds: state.highlightIds,
    );
  }

  /// List mode: record which post ids are visible in the viewport.
  void setHighlight(Set<String> visible) {
    state = MapFocus(highlightIds: visible);
  }

  /// Return to default map state (no centre override, no highlight).
  void clear() {
    if (state == MapFocus.empty) return;
    state = MapFocus.empty;
  }
}

final mapFocusProvider =
    NotifierProvider<MapFocusNotifier, MapFocus>(
  MapFocusNotifier.new,
  name: 'focusChannel',
);
