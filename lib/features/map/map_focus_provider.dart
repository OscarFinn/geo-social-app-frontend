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
    this.primaryId,
    this.highlightIds = const {},
  });

  /// Camera target in card mode; null means "do nothing / return to default".
  final double? lat;
  final double? lng;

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
      other.primaryId == primaryId &&
      _setsEqual(other.highlightIds, highlightIds);

  @override
  int get hashCode =>
      Object.hash(lat, lng, primaryId, Object.hashAllUnordered(highlightIds));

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

  /// Pan-only: move camera to [lat]/[lng] without changing highlight state.
  /// Used by profile and cluster panels.
  void centreOnPosition(double lat, double lng) {
    state = MapFocus(lat: lat, lng: lng);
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
