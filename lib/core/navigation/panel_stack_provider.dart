import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:geo_social/core/models/post.dart';
import 'package:geo_social/core/navigation/panel_ux_policy.dart';

// ── PanelEntry ──────────────────────────────────────────────────────────────
//
// One screen on the panel stack — the *navigational* history rendered over the
// persistent map. Spatial view-state (zoom bin, pan, card swipe) is NOT
// modelled here; it lives inside each entry's widget. Only discrete drills
// (open a post, open a profile) are stack entries.

sealed class PanelEntry {
  const PanelEntry();

  /// What this entry is about, spatially — every entry declares its own; there
  /// is no sensible cross-surface default.
  AnchorMode get anchorMode;

  /// The detents this entry snaps to, ordered small→large. The DSS uses these
  /// as snap points; swiping down steps through them before dismissing.
  /// Override to opt into a narrower or different set (e.g. [large] only).
  List<PanelDetent> get supportedDetents => const [
    PanelDetent.medium,
    PanelDetent.large,
  ];

  /// The detent to open at when there's no remembered detent to honour.
  /// Defaults to the largest supported detent; override when an entry must
  /// always open at a specific step regardless of where the last panel
  /// settled.
  PanelDetent get initialDetent => supportedDetents.last;

  /// Whether a fresh push should reopen at the user's last-remembered detent
  /// (if supported) rather than always starting at [initialDetent]. False
  /// for entries whose opening detent is a fixed contract rather than an
  /// adaptive one — e.g. [AuthGateEntry] always opens at medium regardless
  /// of where the user last left a panel.
  bool get honoursRememberedDetent => true;
}

/// The current user's own profile.
class ProfileEntry extends PanelEntry {
  const ProfileEntry();

  @override
  AnchorMode get anchorMode => AnchorMode.anchored;

  @override
  bool operator ==(Object other) => other is ProfileEntry;

  @override
  int get hashCode => runtimeType.hashCode;
}

/// Another user's profile.
class UserProfileEntry extends PanelEntry {
  const UserProfileEntry(this.userId);

  final String userId;

  @override
  AnchorMode get anchorMode => AnchorMode.anchored;

  @override
  bool operator ==(Object other) =>
      other is UserProfileEntry && other.userId == userId;

  @override
  int get hashCode => Object.hash(runtimeType, userId);
}

/// The friends list (friends + requests).
class FriendsEntry extends PanelEntry {
  const FriendsEntry();

  @override
  AnchorMode get anchorMode => AnchorMode.free;

  @override
  bool operator ==(Object other) => other is FriendsEntry;

  @override
  int get hashCode => runtimeType.hashCode;
}

/// The current user's drafts.
class DraftsEntry extends PanelEntry {
  const DraftsEntry();

  @override
  AnchorMode get anchorMode => AnchorMode.free;

  @override
  bool operator ==(Object other) => other is DraftsEntry;

  @override
  int get hashCode => runtimeType.hashCode;
}

/// The current user's recently-deleted posts.
class RecentlyDeletedEntry extends PanelEntry {
  const RecentlyDeletedEntry();

  @override
  AnchorMode get anchorMode => AnchorMode.free;

  @override
  bool operator ==(Object other) => other is RecentlyDeletedEntry;

  @override
  int get hashCode => runtimeType.hashCode;
}

/// Edit the current user's profile.
class EditProfileEntry extends PanelEntry {
  const EditProfileEntry();

  @override
  AnchorMode get anchorMode => AnchorMode.free;

  @override
  bool operator ==(Object other) => other is EditProfileEntry;

  @override
  int get hashCode => runtimeType.hashCode;
}

/// User search for sending friend requests.
class UserSearchEntry extends PanelEntry {
  const UserSearchEntry();

  @override
  AnchorMode get anchorMode => AnchorMode.free;

  @override
  bool operator ==(Object other) => other is UserSearchEntry;

  @override
  int get hashCode => runtimeType.hashCode;
}

/// A drilled-into cluster's member posts (list ↔ card). [memberIds] + [lat]/[lng]
/// are the load arguments, carried so the panel can fetch the posts on mount.
class ClusterEntry extends PanelEntry {
  const ClusterEntry({
    required this.leaderId,
    required this.memberIds,
    required this.lat,
    required this.lng,
    required this.leaderLat,
    required this.leaderLng,
    this.centroidLat,
    this.centroidLng,
    this.extentMetres = 0,
    this.subSiteIds = const [],
    this.subClaimSpreads = const [],
    this.subRadiusMetres = 0,
  });

  final String leaderId;
  final List<String> memberIds;

  /// User's position — passed to [postsPagedProvider] for distance ordering.
  final double lat;
  final double lng;

  /// Leader (seed) pin — the drill-scope projection origin, and the camera
  /// focus fallback when [centroidLat]/[centroidLng] are absent.
  final double leaderLat;
  final double leaderLng;

  /// Hull centroid the camera centres on when this drill opens — the marker
  /// sits here, so the drilled scope frames on it rather than the off-centre
  /// leader pin. Null for a lone post (its seed is its centre) and in tests
  /// that don't exercise framing, both of which fall back to [leaderLat]/
  /// [leaderLng]. A snapshot of the member set at push time, like [extentMetres];
  /// excluded from [==]/[hashCode] for the same reason (identity is
  /// leaderId + members).
  final double? centroidLat;
  final double? centroidLng;

  /// The cell's radius in metres from its centroid to its farthest member at
  /// the moment this entry was pushed — the camera fits this around
  /// [centroidLat]/[centroidLng] to frame the whole drilled scope. Excluded
  /// from [==]/[hashCode]: it's a fact of the member set, which identity
  /// already covers, not part of the entry's own identity.
  final double extentMetres;

  /// The sub-cells this cluster carried when tapped — drilling assigns to
  /// exactly these. Ids, since entries outlive a generation; excluded from
  /// [==] like [extentMetres].
  final List<String> subSiteIds;

  /// Parallel to [subSiteIds] — see it.
  final List<double> subClaimSpreads;

  /// The radius [subSiteIds] were selected at — see [subSiteIds].
  final double subRadiusMetres;

  @override
  AnchorMode get anchorMode => AnchorMode.scene;

  // Large is the eventual detent for a drill, but its behaviour there is
  // still incomplete — medium is the entry contract until that lands, fixed
  // rather than adaptive to whatever detent the previous panel remembered.
  @override
  PanelDetent get initialDetent => PanelDetent.medium;

  @override
  bool get honoursRememberedDetent => false;

  // Identity is leaderId plus the member set: re-tapping the same subdivision
  // (same seed, same members) is still a no-op, but the clustering pass seeds by
  // rank, so the sub-cluster a drill subdivides into often inherits its own
  // parent's seed id — leaderId alone would make that sub-cluster compare equal
  // to the drill it's nested inside and silently no-op the push. A different
  // member set under the same seed is a genuinely deeper drill. Order-
  // sensitive is fine: member order is deterministic per clustering result.
  @override
  bool operator ==(Object other) =>
      other is ClusterEntry &&
      other.leaderId == leaderId &&
      _listsEqual(other.memberIds, memberIds);

  // The hash must not iterate memberIds — it recomputes during widget builds
  // (ValueKey(entry) reconciliation) and the list can be ~100k ids: length
  // discriminates, a same-seed same-length collision falls through to ==.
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

/// Auth gate — shown over the current surface when a guest triggers a
/// write action or tries to reach an auth-only destination. Opens at the
/// medium detent; the host draws a scrim behind it to hold focus. Dismiss
/// is `panelStackProvider.pop()` and leaves whatever was underneath intact.
///
/// All [AuthGateEntry] instances are equal so re-raising the gate while it's
/// already on top is a no-op (panelStackProvider.push guards this).
class AuthGateEntry extends PanelEntry {
  const AuthGateEntry({required this.reason, this.isSessionExpired = false});

  final String reason;

  /// When true the gate's copy changes to "session expired" and the primary
  /// action goes to the log-in tab rather than sign-up.
  final bool isSessionExpired;

  @override
  AnchorMode get anchorMode => AnchorMode.free;

  @override
  List<PanelDetent> get supportedDetents => const [PanelDetent.medium];

  @override
  bool get honoursRememberedDetent => false;

  @override
  bool operator ==(Object other) => other is AuthGateEntry;

  @override
  int get hashCode => runtimeType.hashCode;
}

/// The create-post compose panel. Always opens at large — the caption fills
/// whatever the photo leaves, so a shorter detent buys nothing. [draft] null
/// = fresh create; non-null = edit that draft in the same compose UI.
class CreatePostEntry extends PanelEntry {
  const CreatePostEntry({this.draft});

  final Post? draft;

  @override
  AnchorMode get anchorMode => AnchorMode.scene;

  @override
  List<PanelDetent> get supportedDetents => const [PanelDetent.large];

  @override
  bool get honoursRememberedDetent => false;

  @override
  bool operator ==(Object other) =>
      other is CreatePostEntry && other.draft?.id == draft?.id;

  @override
  int get hashCode => Object.hash(runtimeType, draft?.id);
}

/// A single post opened from a cluster, list ↔ full read. Identity is the
/// post id — paging to a sibling (see [siblingIds]) replaces this entry with
/// a new one via [PanelStackNotifier.replaceTop] rather than mutating it, so
/// a different post id always gets a fresh load and fresh scroll.
class PostDetailEntry extends PanelEntry {
  const PostDetailEntry({
    required this.postId,
    required this.siblingIds,
    required this.lat,
    required this.lng,
    required this.hasPhoto,
  });

  final String postId;

  /// The enclosing cluster's member ordering — carried so paging to the
  /// next/previous post doesn't need to re-fetch the cluster.
  final List<String> siblingIds;

  /// The post's pin — the anchored focal point.
  final double lat;
  final double lng;

  /// Whether the post has a photo — decides which medium content-mode window
  /// the host frames (the photo's fixed aspect vs. a text post's measured
  /// body height). Set at every construction site because the [Post] is already
  /// in hand there; excluded from [==]/[hashCode] like [ClusterEntry]'s
  /// `extentMetres` — it's a fact of the post, not part of this entry's
  /// identity.
  final bool hasPhoto;

  @override
  AnchorMode get anchorMode => AnchorMode.anchored;

  // Identity is postId-only: paging swaps in a new entry rather than
  // mutating this one, mirroring ClusterEntry's leaderId-only keying.
  @override
  bool operator ==(Object other) =>
      other is PostDetailEntry && other.postId == postId;

  @override
  int get hashCode => Object.hash(runtimeType, postId);
}

// ── PanelStackNotifier ──────────────────────────────────────────────────────
//
// The single source of truth for what is shown over the map. Empty = browse
// (no panel). All push/pop logic is pure so it's unit-testable without widgets;
// the declarative Navigator and the map-screen PopScope are dumb reflectors of
// this state.

class PanelStackNotifier extends Notifier<List<PanelEntry>> {
  @override
  List<PanelEntry> build() => const [];

  /// Drill into a new screen. Re-pushing the current top is a no-op; pushing
  /// an entry equal to a *deeper* one is allowed, giving A → B → A history.
  void push(PanelEntry entry) {
    if (state.isNotEmpty && state.last == entry) return;
    state = [...state, entry];
  }

  /// Back one level. No-op on an empty stack.
  void pop() {
    if (state.isEmpty) return;
    state = state.sublist(0, state.length - 1);
  }

  /// Swap the top entry for a new one without changing stack depth — sibling
  /// paging (e.g. PostDetailEntry) uses this so moving to the next post reads
  /// as a fresh panel, not a push. No-op on an empty stack.
  void replaceTop(PanelEntry entry) {
    if (state.isEmpty) return;
    state = [...state.sublist(0, state.length - 1), entry];
  }

  /// Transfers an open drill to a new root — a ghost-sibling tap: finds the
  /// topmost [ClusterEntry], replaces it with [entry], and drops anything
  /// stacked above it (a post detail open over the old drill belongs to the
  /// old drill, not the new one). No-op on a stack with no [ClusterEntry], or
  /// when the topmost one already equals [entry].
  void replaceDrillRoot(ClusterEntry entry) {
    final index = state.lastIndexWhere((e) => e is ClusterEntry);
    if (index == -1 || state[index] == entry) return;
    state = [...state.sublist(0, index), entry];
  }

  /// Close the panel entirely (back to browse).
  void collapse() {
    if (state.isEmpty) return;
    state = const [];
  }
}

final panelStackProvider =
    NotifierProvider<PanelStackNotifier, List<PanelEntry>>(
      PanelStackNotifier.new,
      name: 'panelStack',
    );
