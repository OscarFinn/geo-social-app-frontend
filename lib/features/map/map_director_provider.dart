import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:geo_social/core/navigation/panel_detent_provider.dart';
import 'package:geo_social/core/navigation/panel_stack_provider.dart';
import 'package:geo_social/core/navigation/panel_ux_policy.dart';
import 'package:geo_social/features/posts/create_post_provider.dart';
import './map_focus_provider.dart';

/// What tapping bare map (not a rendered feature) does for the active surface.
enum EmptyMapTap {
  /// Default — bare-map taps are ignored.
  none,

  /// Compose surface — a bare-map tap returns to pin placement.
  adjustPin,

  /// A free/anchored surface at a detent where map gestures aren't live — the
  /// yielding law (docs/ux-guidelines.md §4): the tap steps the sheet down to
  /// [PanelUxPolicy.mapTapYield]'s target instead of being ignored.
  yieldDetent,
}

/// How the active surface handles map taps. Defaults to today's behaviour
/// (feature taps keep their built-in routing; bare-map taps do nothing); a
/// surface overrides only what differs. Deliberately a class, not an enum, so it
/// can grow per-layer rules later (e.g. a cluster view: drill clusters, select
/// posts, ignore discovery) as additive fields, without reshaping callers.
class MapTapPolicy {
  const MapTapPolicy({this.onEmptyMap = EmptyMapTap.none});

  /// What a tap on bare map (not a feature) triggers.
  final EmptyMapTap onEmptyMap;

  @override
  bool operator ==(Object other) =>
      other is MapTapPolicy && other.onEmptyMap == onEmptyMap;

  @override
  int get hashCode => onEmptyMap.hashCode;
}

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
    this.drillScope,
    this.tapPolicy = const MapTapPolicy(),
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

  /// The active cluster drill, if any — the nearest [ClusterEntry] walking
  /// the panel stack from the top down, so a post-detail entry pushed over a
  /// drill keeps it active. Null when no [ClusterEntry] is in the stack.
  final ClusterDrillScope? drillScope;

  /// How the active surface handles map taps. Default is today's behaviour;
  /// only specific surfaces override it (currently: compose → adjust pin).
  final MapTapPolicy tapPolicy;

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
      other.drillScope == drillScope &&
      other.tapPolicy == tapPolicy &&
      _setsEqual(other.highlightIds, highlightIds);

  @override
  int get hashCode => Object.hash(locked, contentVisible, focalLat, focalLng,
      pinLat, pinLng, primaryId, returnOnClose, drillScope, tapPolicy,
      Object.hashAllUnordered(highlightIds));

  static bool _setsEqual(Set<String> a, Set<String> b) =>
      a.length == b.length && a.containsAll(b);
}

/// The active cluster drill's spatial scope, derived from a [ClusterEntry]
/// — the seed and members clustering subdivides within instead of the whole
/// disc. Identity mirrors [ClusterEntry]'s own: seedId-only, since a given
/// seed's member list and position are fixed for as long as it's in the
/// stack.
class ClusterDrillScope {
  const ClusterDrillScope({
    required this.seedId,
    required this.memberIds,
    required this.seedLat,
    required this.seedLng,
  });

  final String seedId;
  final List<String> memberIds;
  final double seedLat;
  final double seedLng;

  @override
  bool operator ==(Object other) =>
      other is ClusterDrillScope && other.seedId == seedId;

  @override
  int get hashCode => Object.hash(runtimeType, seedId);
}

/// Walks [stack] from the top down for the nearest [ClusterEntry] — a
/// post-detail entry pushed over a drill doesn't clear it, but a second,
/// shallower [ClusterEntry] further down the stack loses to a topmost one.
ClusterDrillScope? _drillScopeFor(List<PanelEntry> stack) {
  for (final entry in stack.reversed) {
    if (entry is ClusterEntry) {
      return ClusterDrillScope(
        seedId: entry.seedId,
        memberIds: entry.memberIds,
        seedLat: entry.seedLat,
        seedLng: entry.seedLng,
      );
    }
  }
  return null;
}

final mapDirectorProvider = Provider<MapDirector>(
  (ref) {
    final createPost = ref.watch(createPostProvider);
    final active = createPost.active;
    final top = ref.watch(
        panelStackProvider.select((s) => s.isEmpty ? null : s.last));
    final panelOpen = top != null;
    final drillScope = ref.watch(panelStackProvider.select(_drillScopeFor));
    final focus = ref.watch(mapFocusProvider);
    final detent = ref.watch(panelDetentProvider);
    final policy = ref.watch(panelUxPolicyProvider);

    // Focal point: suppressed during placement (active && no panel, since the
    // camera is owned by the pixel overlay); honoured during compose.
    final composing = active && panelOpen;
    final placing = active && !panelOpen;

    // Fresh-create compose keeps absolute precedence over the yielding law —
    // its adjust-pin override is the surface's own tap contract, not a bid
    // for attention the panel policy should arbitrate.
    final freshComposeAdjust = composing && createPost.draftId == null;
    final yieldTarget = (!freshComposeAdjust && top != null)
        ? policy.mapTapYield(top.anchorMode, detent)
        : null;

    return MapDirector(
      locked: active ||
          (top != null && !policy.mapGesturesLive(top.anchorMode, detent)),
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
      drillScope: drillScope,
      // Fresh-create compose overrides tap behaviour (tap map → adjust pin)
      // and always wins. Otherwise a bare-map tap is a yield bid whenever the
      // top entry's gestures aren't live at this detent; every other surface
      // (or a live-gesture detent) gets the default no-op policy.
      tapPolicy: freshComposeAdjust
          ? const MapTapPolicy(onEmptyMap: EmptyMapTap.adjustPin)
          : (yieldTarget != null
              ? const MapTapPolicy(onEmptyMap: EmptyMapTap.yieldDetent)
              : const MapTapPolicy()),
    );
  },
  name: 'mapDirector',
);
