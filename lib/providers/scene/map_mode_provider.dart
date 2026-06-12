import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../clustering/zoom_radius.dart';
import '../sources/feed_provider.dart';

// ── MapMode ───────────────────────────────────────────────────────────────────

sealed class MapMode {
  const MapMode();
}

class BrowseMode extends MapMode {
  const BrowseMode();

  @override
  bool operator ==(Object other) => other is BrowseMode;

  @override
  int get hashCode => runtimeType.hashCode;
}

class CellPanelMode extends MapMode {
  const CellPanelMode({
    required this.feedKey,
    this.activePostId,
    this.openInCardMode = false,
  });

  final FeedKey feedKey;
  final String? activePostId;
  final bool openInCardMode;

  @override
  bool operator ==(Object other) =>
      other is CellPanelMode &&
      other.feedKey == feedKey &&
      other.activePostId == activePostId &&
      other.openInCardMode == openInCardMode;

  @override
  int get hashCode => Object.hash(feedKey, activePostId, openInCardMode);
}

class ProfilePanelMode extends MapMode {
  const ProfilePanelMode({this.activePostId});

  final String? activePostId;

  @override
  bool operator ==(Object other) =>
      other is ProfilePanelMode && other.activePostId == activePostId;

  @override
  int get hashCode => Object.hash(runtimeType, activePostId);
}

// ── MapModeNotifier ───────────────────────────────────────────────────────────

class MapModeNotifier extends Notifier<MapMode> {
  @override
  MapMode build() => const BrowseMode();

  void toBrowse() => state = const BrowseMode();
  void toProfile() => state = const ProfilePanelMode();

  void toCell({
    required FeedKey feedKey,
    String? activePostId,
    bool openInCardMode = false,
  }) =>
      state = CellPanelMode(
        feedKey: feedKey,
        activePostId: activePostId,
        openInCardMode: openInCardMode,
      );

  void setActivePost(String? id) {
    final current = state;
    if (current is CellPanelMode) {
      state = CellPanelMode(
        feedKey: current.feedKey,
        activePostId: id,
        openInCardMode: current.openInCardMode,
      );
    } else if (current is ProfilePanelMode) {
      state = ProfilePanelMode(activePostId: id);
    }
  }
}

final mapModeProvider =
    NotifierProvider<MapModeNotifier, MapMode>(MapModeNotifier.new,
        name: 'mapMode');

// ── ZoomBinNotifier ───────────────────────────────────────────────────────────

class ZoomBinNotifier extends Notifier<int> {
  @override
  int build() => zoomBin(kInitialZoom);

  void update(int newBin) {
    if (newBin != state) state = newBin;
  }
}

final zoomBinProvider =
    NotifierProvider<ZoomBinNotifier, int>(ZoomBinNotifier.new,
        name: 'zoomBin');
