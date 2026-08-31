import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:geo_social/core/navigation/panel_detent_provider.dart';
import 'package:geo_social/core/navigation/panel_stack_provider.dart';
import 'package:geo_social/core/navigation/panel_ux_policy.dart';
// seam: map→posts — the compose lifecycle drives map presentation.
import 'package:geo_social/features/posts/create_post_provider.dart';
import './map_focus_provider.dart';

/// How strongly the map's own content draws while the create-post surface is
/// open. Low enough to sit behind the pin, high enough to still show what is
/// around the spot being pinned. Tunable.
const double kPlacementContentOpacity = 0.15;

/// What tapping bare map (not a rendered feature) does for the active surface.
enum EmptyMapTap {
  /// Default — bare-map taps are ignored.
  none,

  /// Compose surface — a bare-map tap returns to pin placement.
  adjustPin,

  /// A free/anchored surface at a detent where map gestures aren't live — the
  /// yielding law: the tap steps the sheet down to
  /// [PanelUxPolicy.mapTapYield]'s target instead of being ignored.
  yieldDetent,

  /// A cluster drill scene on top: a tap outside the drilled scope drills out
  /// one level.
  drillOut,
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
    this.contentOpacity = 1.0,
    this.focalLat,
    this.focalLng,
    this.focalExtentMetres,
    this.composing = false,
    this.primaryId,
    this.highlightIds = const {},
    this.returnOnClose = false,
    this.drillScope,
    this.tapPolicy = const MapTapPolicy(),
  });

  /// Map gestures are disabled — any panel open, or the create-post surface active.
  final bool locked;

  /// How strongly clusters and discovery are drawn. Drops to
  /// [kPlacementContentOpacity] while the create-post surface is active, so
  /// the ground the pin is being placed on still reads without competing with
  /// it. Never zero: removing the content instead of fading it leaves the
  /// last markers frozen wherever they were, since the camera then has
  /// nothing to carry off screen.
  final double contentOpacity;

  final double? focalLat;
  final double? focalLng;

  /// Fit radius (metres) for the focal point — a cluster drill's spread, so
  /// the camera zooms to frame the drilled scope instead of just panning to
  /// it. Null for every other focal (post detail, profile, compose pin),
  /// which stay at whatever zoom the camera already has.
  final double? focalExtentMetres;

  /// Whether the create-post surface is active with its panel open (as
  /// opposed to still placing, panel not yet open) — the two live sites that
  /// key off this transition (`pin_placement_surface.dart`'s director
  /// listener, `camera.dart`'s compose-settle gate) only need to know which
  /// side of it they're on.
  final bool composing;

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
      other.contentOpacity == contentOpacity &&
      other.focalLat == focalLat &&
      other.focalLng == focalLng &&
      other.focalExtentMetres == focalExtentMetres &&
      other.composing == composing &&
      other.primaryId == primaryId &&
      other.returnOnClose == returnOnClose &&
      other.drillScope == drillScope &&
      other.tapPolicy == tapPolicy &&
      _setsEqual(other.highlightIds, highlightIds);

  @override
  int get hashCode => Object.hash(
    locked,
    contentOpacity,
    focalLat,
    focalLng,
    focalExtentMetres,
    composing,
    primaryId,
    returnOnClose,
    drillScope,
    tapPolicy,
    Object.hashAllUnordered(highlightIds),
  );

  static bool _setsEqual(Set<String> a, Set<String> b) =>
      a.length == b.length && a.containsAll(b);
}

/// The active cluster drill's spatial scope, derived from a [ClusterEntry]
/// — the seed and members clustering subdivides within instead of the whole
/// disc. Identity mirrors [ClusterEntry]'s own: leaderId plus element-wise
/// members — a deeper drill often inherits its parent's seed id (the clustering
/// pass seeds by rank), so seed alone cannot tell parent from same-seed
/// child, and the selects that carry this scope to clustering would swallow
/// the deeper drill as a no-change.
class ClusterDrillScope {
  const ClusterDrillScope({
    required this.leaderId,
    required this.memberIds,
    required this.leaderLat,
    required this.leaderLng,
    this.subSiteIds = const [],
    this.subClaimSpreads = const [],
    this.subRadiusMetres = 0,
  });

  final String leaderId;
  final List<String> memberIds;
  final double leaderLat;
  final double leaderLng;

  /// Copied from [ClusterEntry.subSiteIds]; excluded from identity.
  final List<String> subSiteIds;
  final List<double> subClaimSpreads;
  final double subRadiusMetres;

  @override
  bool operator ==(Object other) =>
      other is ClusterDrillScope &&
      other.leaderId == leaderId &&
      _listsEqual(other.memberIds, memberIds);

  // The hash must not iterate memberIds (~100k ids for a mega cluster, and
  // hashes recompute far more often than == runs): length discriminates, a
  // same-seed same-length collision falls through to ==.
  @override
  int get hashCode => Object.hash(runtimeType, leaderId, memberIds.length);

  static bool _listsEqual(List<String> a, List<String> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }
}

/// Walks [stack] from the top down for the nearest [ClusterEntry] — a
/// post-detail entry pushed over a drill doesn't clear it, but a second,
/// shallower [ClusterEntry] further down the stack loses to a topmost one.
ClusterDrillScope? _drillScopeFor(List<PanelEntry> stack) {
  for (final entry in stack.reversed) {
    if (entry is ClusterEntry) {
      return ClusterDrillScope(
        leaderId: entry.leaderId,
        memberIds: entry.memberIds,
        leaderLat: entry.leaderLat,
        leaderLng: entry.leaderLng,
        subSiteIds: entry.subSiteIds,
        subClaimSpreads: entry.subClaimSpreads,
        subRadiusMetres: entry.subRadiusMetres,
      );
    }
  }
  return null;
}

final mapDirectorProvider = Provider<MapDirector>((ref) {
  final createPost = ref.watch(composeProvider);
  final active = createPost.active;
  final top = ref.watch(
    panelStackProvider.select((s) => s.isEmpty ? null : s.last),
  );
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
  // Scene tap routing governs only when the scene surface itself is on
  // top — a post-detail entry pushed over a drill keeps the drill scoped
  // (via drillScope below) but reads bare-map taps under its own anchored
  // yield rules, not drillOut.
  final topIsDrill = top is ClusterEntry;
  final yieldTarget = (!freshComposeAdjust && top != null)
      ? policy.mapTapYield(top.anchorMode, detent)
      : null;

  return MapDirector(
    locked:
        active ||
        (top != null && !policy.mapGesturesLive(top.anchorMode, detent)),
    contentOpacity: active ? kPlacementContentOpacity : 1.0,
    focalLat: placing ? null : (composing ? createPost.lat : focus.lat),
    focalLng: placing ? null : (composing ? createPost.lng : focus.lng),
    // Compose has no extent concept — never a drill focal — so it stays
    // null even if a stale drill extent is still sitting in mapFocus.
    focalExtentMetres: placing ? null : (composing ? null : focus.extentMetres),
    composing: composing,
    primaryId: active ? null : focus.primaryId,
    highlightIds: active ? const {} : focus.highlightIds,
    returnOnClose: active,
    drillScope: drillScope,
    // Fresh-create compose overrides tap behaviour (tap map → adjust pin)
    // and always wins. Next, a drilled cluster on top routes bare-map taps
    // to drill-out instead of the yielding law (scene taps are scene
    // actions). Otherwise a bare-map tap is a yield bid whenever the top
    // entry's gestures aren't live at this detent; every other surface (or
    // a live-gesture detent) gets the default no-op policy.
    tapPolicy: freshComposeAdjust
        ? const MapTapPolicy(onEmptyMap: EmptyMapTap.adjustPin)
        : topIsDrill
        ? const MapTapPolicy(onEmptyMap: EmptyMapTap.drillOut)
        : (yieldTarget != null
              ? const MapTapPolicy(onEmptyMap: EmptyMapTap.yieldDetent)
              : const MapTapPolicy()),
  );
}, name: 'mapDirector');
